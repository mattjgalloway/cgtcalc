#if os(macOS)
  @testable import CGTCalcCore
  import CoreText
  import Foundation
  import XCTest

  final class PDFTextPlanTests: XCTestCase {
    func testMeasuredLinesKeepLongIdentifiersAndCalculationsIntact() {
      let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
      for text in [String(repeating: "WWWW", count: 45), String(repeating: "(1 * 10 + 0) ", count: 80) + "= 800"] {
        let lines = PDFTextPlan.lines(text, width: 120, font: font)
        XCTAssertGreaterThan(lines.count, 1)
        XCTAssertEqual(lines.joined(), text)
        for line in lines {
          let string = NSAttributedString(string: line, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font
          ])
          let measured = CTLineCreateWithAttributedString(string)
          let width = CTLineGetTypographicBounds(measured, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(measured)
          XCTAssertLessThanOrEqual(width, 120)
        }
      }
    }

    func testLastLineCanTouchTheMarginButCannotCrossIt() {
      XCTAssertTrue(PDFTextPlan.fits(at: 78, height: 12, pageHeight: 100, margin: 10))
      XCTAssertFalse(PDFTextPlan.fits(at: 79, height: 12, pageHeight: 100, margin: 10))
    }
  }
#endif
