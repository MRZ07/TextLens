import CoreML
import CoreText
import Foundation
import ImageIO
import Vision

public struct VisionTextRecognizer: TextRecognizing {
    public enum Mode: String, CaseIterable, Sendable {
        case accurate
        case fast
    }

    public static let supportedLanguages = supportedLanguages(for: .accurate)
    private static let fastLanguages = supportedLanguages(for: .fast)

    private let mode: Mode
    private let language: String?
    private let correctsLanguage: Bool

    public init(mode: Mode = .accurate, language: String? = nil, correctsLanguage: Bool = false) {
        self.mode = mode
        self.language = language
        self.correctsLanguage = correctsLanguage
    }

    public var usesFastPass: Bool {
        guard mode == .fast, let language else { return false }
        return Self.fastLanguages.contains(language)
    }

    public static func preferredLanguage(in languages: [String] = Locale.preferredLanguages) -> String {
        for identifier in languages {
            let language = Locale.Language(identifier: Locale.Language(identifier: identifier).maximalIdentifier)
            if let match = supportedLanguages.first(where: {
                Locale.Language(identifier: $0).maximalIdentifier == language.maximalIdentifier
            }) ?? supportedLanguages.first(where: {
                let candidate = Locale.Language(identifier: Locale.Language(identifier: $0).maximalIdentifier)
                return candidate.languageCode == language.languageCode && candidate.script == language.script
            }) {
                return match
            }
        }
        return "en-US"
    }

    private static func supportedLanguages(for level: VNRequestTextRecognitionLevel) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        return (try? request.supportedRecognitionLanguages()) ?? []
    }

    /// Load Vision's accurate model off the main thread using only a synthetic image.
    public static func warmUp() async {
        guard let context = CGContext(
            data: nil, width: 160, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return }
        // A blank image only exercises detection, leaving the text reader cold.
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.setFillColor(gray: 0, alpha: 1)
        context.textPosition = CGPoint(x: 12, y: 20)
        let text = NSAttributedString(string: "TextLens", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 30, nil)
        ])
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        guard let image = context.makeImage() else { return }
        _ = try? VisionTextRecognizer().recognize(
            VisionOCRImage(image: image), language: nil, execution: VisionRecognitionExecution()
        )
    }

    public func recognize(imageData: Data) async throws -> String {
        let execution = VisionRecognitionExecution()
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try recognizeSynchronously(imageData: imageData, execution: execution)
            }.value
        } onCancel: {
            execution.cancel()
        }
    }

    static func formatRecognizedLines(_ lines: [String]) -> String {
        lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private func recognizeSynchronously(imageData: Data, execution: VisionRecognitionExecution) throws -> String {
        try execution.checkCancellation()
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw VisionTextRecognitionError.invalidImage
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up

        let input = VisionOCRImage(image: image, orientation: orientation)
        let configuredLanguage = language.flatMap { Self.supportedLanguages.contains($0) ? $0 : nil }
        return try recognizeWithRecovery(input, language: configuredLanguage, execution: execution)
    }

    private func recognizeWithRecovery(
        _ input: VisionOCRImage, language: String?, execution: VisionRecognitionExecution
    ) throws -> String {
        if input.orientation == .up,
           let row = OCRLabelRow(image: input.image)?.prepared(),
           let labels = try? recognize(
               VisionOCRImage(image: row.image), language: language ?? Self.preferredLanguage(),
               languageCorrection: false, execution: execution
           ),
           let text = labels.labelText(expectedCount: row.labelCount) {
            return text
        }

        var fastResult: VisionOCRResult?
        if let language, usesFastPass {
            fastResult = try? recognize(input, level: .fast, language: language, execution: execution)
            if let fastResult, fastResult.isReliable, !input.hasSmallText(fastResult) { return fastResult.text }
        }

        // On shallow selections, read the enlarged glyphs first. Even a misread tiny
        // glyph can score 1.0, leaving no way for a later pass to correct it.
        try execution.checkCancellation()
        let enlarged = input.isTightCrop ? input.prepared(enhanceContrast: true) : nil
        let primary: VisionOCRResult
        do {
            primary = try recognize(enlarged ?? input, language: language, execution: execution)
        } catch {
            try execution.checkCancellation()
            return try recoverUsingVision(
                input, language: language, fastResult: fastResult, error: error, execution: execution
            )
        }
        if primary.isReliable, enlarged != nil || !input.needsLargerText(primary) { return primary.text }

        try execution.checkCancellation()
        var result = fastResult.map { primary.merging($0) } ?? primary
        let alternateImage = enlarged == nil ? input.prepared(enhanceContrast: !primary.isReliable) : input
        if let alternateImage,
           let retry = try? recognize(alternateImage, language: language, execution: execution) {
            result = result.merging(retry)
        }

        if !result.isReliable {
            let alternateLanguage: String? = language == nil ? Self.preferredLanguage() : nil
            if let retry = try? recognize(input, language: alternateLanguage, execution: execution) {
                result = result.merging(retry)
            }
        }
        try execution.checkCancellation()
        return result.text
    }

    private func recoverUsingVision(
        _ input: VisionOCRImage,
        language: String?,
        fastResult: VisionOCRResult?,
        error: Error,
        execution: VisionRecognitionExecution
    ) throws -> String {
        let cpuResult = try? recognize(input, language: language, onCPU: true, execution: execution)
        if let cpuResult, cpuResult.isReliable { return cpuResult.text }

        var result = cpuResult ?? fastResult
        if let cpuResult, let fastResult { result = cpuResult.merging(fastResult) }
        if let prepared = input.prepared(enhanceContrast: true),
           let normalized = try? recognize(prepared, language: language, execution: execution) {
            result = result?.merging(normalized) ?? normalized
        }
        try execution.checkCancellation()
        if let result { return result.text }
        throw VisionTextRecognitionError.failed(error.localizedDescription)
    }

    private func recognize(
        _ input: VisionOCRImage,
        level: VNRequestTextRecognitionLevel = .accurate,
        language: String?,
        onCPU: Bool = false,
        languageCorrection: Bool? = nil,
        execution: VisionRecognitionExecution
    ) throws -> VisionOCRResult {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = languageCorrection ?? correctsLanguage
        if let language {
            request.recognitionLanguages = [language]
        } else {
            request.automaticallyDetectsLanguage = true
        }
        if level == .accurate, let stages = try? request.supportedComputeStageDevices {
            // Vision's default Neural Engine request can spend tens of seconds compiling at first use.
            for (stage, devices) in stages {
                if !onCPU, let gpu = devices.first(where: { if case .gpu = $0 { return true }; return false }) {
                    request.setComputeDevice(gpu, for: stage)
                } else if onCPU, let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) {
                    request.setComputeDevice(cpu, for: stage)
                }
            }
        }

        let handler = VNImageRequestHandler(cgImage: input.image, orientation: input.orientation)
        try execution.perform(request, with: handler)
        let lines = (request.results ?? []).compactMap { observation -> VisionOCRResult.Line? in
            guard let candidate = observation.topCandidates(1).first,
                  let bounds = input.originalBounds(for: observation.boundingBox) else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return VisionOCRResult.Line(text: text, confidence: candidate.confidence, bounds: bounds)
        }
        return VisionOCRResult(lines: lines)
    }
}

private final class VisionRecognitionExecution: @unchecked Sendable {
    private let lock = NSLock()
    private var isCancelled = false
    private var activeRequest: VNRequest?

    func checkCancellation() throws {
        if lock.withLock({ isCancelled }) { throw CancellationError() }
    }

    func perform(_ request: VNRequest, with handler: VNImageRequestHandler) throws {
        try lock.withLock {
            guard !isCancelled else { throw CancellationError() }
            activeRequest = request
        }
        defer { lock.withLock { activeRequest = nil } }
        try handler.perform([request])
        try checkCancellation()
    }

    func cancel() {
        let request = lock.withLock {
            isCancelled = true
            return activeRequest
        }
        request?.cancel()
    }
}

private enum VisionTextRecognitionError: LocalizedError {
    case invalidImage
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .invalidImage: "The image could not be opened. Try a PNG, JPEG, or another format macOS can read."
        case .failed(let details): "The macOS text recognition engine could not process this image. \(details)"
        }
    }
}
