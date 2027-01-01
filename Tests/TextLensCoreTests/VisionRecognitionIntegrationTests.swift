import AppKit
import CoreText
import ImageIO
import XCTest
@testable import TextLensCore

final class VisionRecognitionIntegrationTests: XCTestCase {
    func testRecognizesControlledEnglishTextRenderedWithCoreText() async throws {
        let expectedText = "TextLens OCR Check 4827"
        let imageData = try renderedCoreTextImage(expectedText)

        let recognizedText = try await VisionTextRecognizer().recognize(imageData: imageData)

        XCTAssertTrue(
            recognizedText.localizedCaseInsensitiveContains(expectedText),
            "Vision did not recognize the controlled upright CoreText image"
        )
    }

    func testRecognizesTightDarkCropInFastMode() async throws {
        let expectedText = "Build 4827"
        let imageData = try renderedCoreTextImage(
            expectedText,
            width: 162,
            height: 34,
            fontSize: 22,
            background: 0.10,
            foreground: 0.83
        )

        let recognizedText = try await VisionTextRecognizer(mode: .fast, language: "en-US")
            .recognize(imageData: imageData)

        XCTAssertTrue(recognizedText.localizedCaseInsensitiveContains(expectedText), recognizedText)
    }

    func testRecognizesLowContrastGermanTextWithoutExtraCharacters() async throws {
        let expected = "Rechnung 2874"
        let image = try renderedCoreTextImage(
            expected, width: 160, height: 22, fontSize: 14, background: 0.16, foreground: 0.20
        )
        let text = try await VisionTextRecognizer().recognize(imageData: image)
        XCTAssertEqual(text, expected)
    }

    func testRecognizesTinyTextInDarkSelection() async throws {
        let image = try renderedCoreTextImage(
            "Build 4827", width: 80, height: 13, fontSize: 9, background: 0.15, foreground: 0.8
        )
        let text = try await VisionTextRecognizer().recognize(imageData: image)
        XCTAssertEqual(text, "Build 4827")
    }

    func testRecognizesFaintTextOnLightBackground() async throws {
        let image = try renderedCoreTextImage(
            "Build 4827", width: 112, height: 21, fontSize: 14, background: 0.97, foreground: 0.94
        )
        let text = try await VisionTextRecognizer().recognize(imageData: image)
        XCTAssertEqual(text, "Build 4827")
    }

    func testBlankImageDoesNotProduceText() async throws {
        let imageData = try renderedCoreTextImage("", width: 240, height: 90)

        let recognizedText = try await VisionTextRecognizer().recognize(imageData: imageData)

        XCTAssertTrue(recognizedText.isEmpty)
    }

    func testRecognizesFramedKeyLabelsAsOneLine() async throws {
        let image = try renderedKeyRow(["Q", "W", "E", "R"])
        let bitmap = NSBitmapImageRep(cgImage: image)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))

        let text = try await VisionTextRecognizer(language: "en-US").recognize(imageData: png)

        XCTAssertEqual(text, "QWER")
    }

    func testPreparesFramedRowAndIgnoresSmallerKeyLegend() throws {
        let image = try renderedKeyRow(["Q", "W", "E", "R"])
        let prepared = try XCTUnwrap(OCRLabelRow(image: image)?.prepared())

        XCTAssertEqual(prepared.labelCount, 4)
        XCTAssertLessThan(prepared.image.width, image.width)
    }

    func testDoesNotFlattenAFramedRowWithMultipleFullSizeCharactersPerCell() throws {
        let image = try renderedKeyRow(["Q", "WX", "E", "R"])

        XCTAssertNil(OCRLabelRow(image: image)?.prepared())
    }

    func testPreparedCaptureUpscalesAndMapsPaddedBoundsBackToOriginal() throws {
        let imageData = try renderedCoreTextImage("Build 4827", width: 164, height: 36, fontSize: 22)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(imageData as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let input = VisionOCRImage(image: image, orientation: .right)

        let prepared = try XCTUnwrap(input.prepared(enhanceContrast: false))
        XCTAssertEqual(prepared.image.width, 36 * 3 + 24)
        XCTAssertEqual(prepared.image.height, 164 * 3 + 24)
        XCTAssertEqual(prepared.orientation, .up)

        let width = CGFloat(prepared.image.width)
        let height = CGFloat(prepared.image.height)
        let textRegion = CGRect(x: 12 / width, y: 12 / height, width: 108 / width, height: 492 / height)
        let original = try XCTUnwrap(prepared.originalBounds(for: textRegion))
        XCTAssertEqual(original.minX, 0, accuracy: 0.001)
        XCTAssertEqual(original.minY, 0, accuracy: 0.001)
        XCTAssertEqual(original.width, 1, accuracy: 0.001)
        XCTAssertEqual(original.height, 1, accuracy: 0.001)
        XCTAssertNil(prepared.originalBounds(for: CGRect(x: 0, y: 0, width: 0.01, height: 0.01)))
    }

    func testPreparedCaptureKeepsDarkPaddingAndIncreasesForegroundContrast() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        context.setFillColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1)
        context.fill(CGRect(x: 10, y: 5, width: 20, height: 10))
        let image = try XCTUnwrap(context.makeImage())
        let prepared = try XCTUnwrap(VisionOCRImage(image: image).prepared(enhanceContrast: true))

        let data = try XCTUnwrap(prepared.image.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        let center = prepared.image.height / 2 * prepared.image.bytesPerRow + prepared.image.width / 2 * 4
        XCTAssertEqual(Int(bytes[1]), 51, accuracy: 2)
        XCTAssertGreaterThan(Int(bytes[center + 1]) - Int(bytes[1]), 65)
    }

    private func renderedCoreTextImage(
        _ text: String,
        width: Int = 1000,
        height: Int = 180,
        fontSize: CGFloat = 54,
        background: CGFloat = 1,
        foreground: CGFloat = 0
    ) throws -> Data {
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            throw ImageRenderError.couldNotCreatePNG
        }
        context.setFillColor(gray: background, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        drawText(
            text, in: context, at: CGPoint(x: fontSize / 2, y: (CGFloat(height) - fontSize) / 2),
            fontSize: fontSize, foreground: foreground
        )

        let cgImage = try XCTUnwrap(context.makeImage())
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    private func renderedKeyRow(_ labels: [String]) throws -> CGImage {
        let keyWidth = 100
        let height = 60
        let width = keyWidth * labels.count
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.setFillColor(gray: 0.76, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 0.18, alpha: 1)
        context.fill(CGRect(x: 0, y: height - 9, width: width, height: 9))
        for (index, label) in labels.enumerated() {
            let x = index * keyWidth
            context.setFillColor(gray: 0.18, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 5, height: height))
            drawText(label, in: context, at: CGPoint(x: x + 13, y: 13), fontSize: 32, foreground: 0.3)
        }
        drawText("3", in: context, at: CGPoint(x: 245, y: 3), fontSize: 11, foreground: 0.3)
        return try XCTUnwrap(context.makeImage())
    }

    private func drawText(
        _ text: String, in context: CGContext, at origin: CGPoint, fontSize: CGFloat, foreground: CGFloat
    ) {
        let systemFont = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        let font = CTFontCreateWithName(systemFont.fontName as CFString, fontSize, nil)
        let color = CGColor(gray: foreground, alpha: 1)
        let attributedText = NSAttributedString(
            string: text,
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ]
        )
        let line = CTLineCreateWithAttributedString(attributedText)
        context.textPosition = origin
        CTLineDraw(line, context)
    }
}

private enum ImageRenderError: Error {
    case couldNotCreatePNG
}
