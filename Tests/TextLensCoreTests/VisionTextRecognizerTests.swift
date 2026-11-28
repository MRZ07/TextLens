import CoreGraphics
import XCTest
@testable import TextLensCore

final class VisionTextRecognizerTests: XCTestCase {
    func testPreferredLanguageMatchesSupportedRegionOrFallsBack() {
        XCTAssertEqual(VisionTextRecognizer.preferredLanguage(in: ["de-AT", "en-US"]), "de-DE")
        XCTAssertEqual(VisionTextRecognizer.preferredLanguage(in: ["zz-ZZ"]), "en-US")
    }

    func testAConfidentFirstLineDoesNotMakeAnUncertainPassReliable() {
        let result = VisionOCRResult(lines: [
            line("Recognized heading", confidence: 0.98, y: 0.7),
            line("Unclear detail", confidence: 0.6, y: 0.5),
        ])

        XCTAssertFalse(result.isReliable)
    }

    func testRetryAddsMissingLinesAndKeepsOriginalReadingOrder() {
        let primary = VisionOCRResult(lines: [
            line("Heading", confidence: 0.99, y: 0.7),
            line("Footer", confidence: 0.96, y: 0.3),
        ])
        let retry = VisionOCRResult(lines: [
            line("Heading", confidence: 0.91, y: 0.69),
            line("Small middle line", confidence: 0.88, y: 0.5),
            line("A low-confidence guess", confidence: 0.2, y: 0.1),
        ])

        XCTAssertEqual(primary.merging(retry).text, "Heading\nSmall middle line\nFooter")
    }

    func testRetryCorrectsAWholeLineWithoutReplacingItWithAFragment() {
        let primary = VisionOCRResult(lines: [line("Invoice 4B27", confidence: 0.65, y: 0.5)])
        let fragment = VisionOCRResult(lines: [line("4827", confidence: 0.99, y: 0.5, width: 0.25)])
        let complete = VisionOCRResult(lines: [line("Invoice 4827", confidence: 0.97, y: 0.5)])

        XCTAssertEqual(primary.merging(fragment).text, primary.text)
        XCTAssertEqual(primary.merging(complete).text, complete.text)
    }

    func testRetryDoesNotRemoveRepeatedTextOnDifferentRows() {
        let primary = VisionOCRResult(lines: [line("Ready", confidence: 0.98, y: 0.7)])
        let retry = VisionOCRResult(lines: [line("Ready", confidence: 0.95, y: 0.5)])

        XCTAssertEqual(primary.merging(retry).text, "Ready\nReady")
    }

    func testFramedLabelsAreReadLeftToRightAndMustMatchTheDetectedCount() {
        let result = VisionOCRResult(lines: [
            .init(text: "E R", confidence: 0.99, bounds: CGRect(x: 0.6, y: 0.2, width: 0.3, height: 0.5)),
            .init(text: "Q W", confidence: 0.98, bounds: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.5)),
        ])

        XCTAssertEqual(result.labelText(expectedCount: 4), "QWER")
        XCTAssertNil(result.labelText(expectedCount: 5))
    }

    private func line(_ text: String, confidence: Float, y: CGFloat, width: CGFloat = 0.6) -> VisionOCRResult.Line {
        .init(text: text, confidence: confidence, bounds: CGRect(x: 0.1, y: y, width: width, height: 0.08))
    }

    func testFormattingTrimsLinesAndDropsWhitespaceOnlyResults() {
        let formatted = VisionTextRecognizer.formatRecognizedLines([
            "  first line  ",
            " \n ",
            "second line\t",
        ])

        XCTAssertEqual(formatted, "first line\nsecond line")
    }
}
