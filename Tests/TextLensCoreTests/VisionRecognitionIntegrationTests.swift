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

    func testBlankImageDoesNotProduceText() async throws {
        let imageData = try renderedCoreTextImage("", width: 240, height: 90)

        let recognizedText = try await VisionTextRecognizer().recognize(imageData: imageData)

        XCTAssertTrue(recognizedText.isEmpty)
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
        context.textPosition = CGPoint(x: fontSize / 2, y: (CGFloat(height) - fontSize) / 2)
        CTLineDraw(line, context)

        guard let cgImage = context.makeImage() else {
            throw ImageRenderError.couldNotCreatePNG
        }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw ImageRenderError.couldNotCreatePNG
        }
        return png
    }
}

private enum ImageRenderError: Error {
    case couldNotCreatePNG
}
