import CoreML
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

    public func recognize(imageData: Data) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try recognizeSynchronously(imageData: imageData)
        }.value
    }

    static func formatRecognizedLines(_ lines: [String]) -> String {
        lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private func recognizeSynchronously(imageData: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw VisionTextRecognitionError.invalidImage
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up

        let input = VisionOCRImage(image: image, orientation: orientation)
        let configuredLanguage = language.flatMap { Self.supportedLanguages.contains($0) ? $0 : nil }
        return try recognizeWithRecovery(input, language: configuredLanguage)
    }

    private func recognizeWithRecovery(_ input: VisionOCRImage, language: String?) throws -> String {
        if input.orientation == .up,
           let row = OCRLabelRow(image: input.image)?.prepared(),
           let labels = try? recognize(
               VisionOCRImage(image: row.image), language: language ?? Self.preferredLanguage(), languageCorrection: false
           ),
           let text = labels.labelText(expectedCount: row.labelCount) {
            return text
        }

        var fastResult: VisionOCRResult?
        if mode == .fast, let language, Self.fastLanguages.contains(language) {
            fastResult = try? recognize(input, level: .fast, language: language)
            if let fastResult, fastResult.isReliable, !input.needsLargerText(fastResult) { return fastResult.text }
        }

        let primary: VisionOCRResult
        do {
            primary = try recognize(input, language: language)
        } catch {
            return try recoverUsingVision(input, language: language, fastResult: fastResult, error: error)
        }
        if primary.isReliable, !input.needsLargerText(primary) { return primary.text }

        var result = fastResult.map { primary.merging($0) } ?? primary
        if let prepared = input.prepared(enhanceContrast: !primary.isReliable),
           let retry = try? recognize(prepared, language: language) {
            result = result.merging(retry)
        }

        if !result.isReliable {
            let alternateLanguage: String? = language == nil ? Self.preferredLanguage() : nil
            if let retry = try? recognize(input, language: alternateLanguage) {
                result = result.merging(retry)
            }
        }
        return result.text
    }

    private func recoverUsingVision(
        _ input: VisionOCRImage,
        language: String?,
        fastResult: VisionOCRResult?,
        error: Error
    ) throws -> String {
        let cpuResult = try? recognize(input, language: language, onCPU: true)
        if let cpuResult, cpuResult.isReliable { return cpuResult.text }

        var result = cpuResult ?? fastResult
        if let cpuResult, let fastResult { result = cpuResult.merging(fastResult) }
        if let prepared = input.prepared(enhanceContrast: true),
           let normalized = try? recognize(prepared, language: language) {
            result = result?.merging(normalized) ?? normalized
        }
        if let result { return result.text }
        throw VisionTextRecognitionError.failed(error.localizedDescription)
    }

    private func recognize(
        _ input: VisionOCRImage,
        level: VNRequestTextRecognitionLevel = .accurate,
        language: String?,
        onCPU: Bool = false,
        languageCorrection: Bool? = nil
    ) throws -> VisionOCRResult {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = languageCorrection ?? correctsLanguage
        if let language {
            request.recognitionLanguages = [language]
        } else {
            request.automaticallyDetectsLanguage = true
        }
        if onCPU {
            for (stage, devices) in try request.supportedComputeStageDevices {
                if let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) {
                    request.setComputeDevice(cpu, for: stage)
                }
            }
        }

        try VNImageRequestHandler(cgImage: input.image, orientation: input.orientation).perform([request])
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
