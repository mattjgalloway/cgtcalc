#if os(macOS)
  @testable import CGTCalcCore
  import CoreText
  import Foundation
  import XCTest

  final class PDFTextPlanTests: XCTestCase {
    func testNarrowLinesPreserveComposedCharacters() {
      let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
      let lines = PDFTextPlan.lines("A\u{301}B", width: 1, font: font)
      XCTAssertEqual(lines, ["A\u{301}", "B"])
    }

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

    func testNumericCellsWrapWhenTheLabelColumnHasNoSpaceToGive() throws {
      let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
      let amount = "£123456789012345678901234567890123456"
      let plan = PDFTablePlan(header: ["Tax year", "Gain"], rows: [["2023/2024", amount], ["2024/2025", "£2"]],
                              widths: [70, 66], font: font, headerFont: font)
      XCTAssertEqual(plan.rows.map(\.cells.count), [2, 2])
      let lines = try XCTUnwrap(plan.rows.first?.cells.last)
      XCTAssertEqual(lines.joined(), amount)
      XCTAssertGreaterThan(lines.count, 1)
      for line in lines {
        XCTAssertLessThanOrEqual(PDFTextPlan.width(line, font: font), 66 - 2 * PDFTablePlan.insetX)
      }
      let wrappedHeight = CGFloat(lines.count) * PDFTablePlan.lineHeight + 2 * PDFTablePlan.insetY
      XCTAssertEqual(plan.rows.map(\.height), [wrappedHeight, 20])
    }

    func testListingsOnlyUseTheCompactFontWhenItAvoidsWrapping() {
      let normal = CTFontCreateWithName("Menlo-Regular" as CFString, 9.5, nil)
      let compact = CTFontCreateWithName("Menlo-Regular" as CFString, 9, nil)
      for (length, expectedSize, lines) in [(80, 9.5, 1), (95, 9.0, 1), (120, 9.5, 2)] {
        let text = String(repeating: "W", count: length)
        let plan = PDFTextPlan(text, width: 523, lineHeight: 11.5, font: normal, compactFont: compact)
        XCTAssertEqual(CTFontGetSize(plan.font), CGFloat(expectedSize))
        XCTAssertEqual(plan.lines.count, lines)
        XCTAssertEqual(plan.lines.joined(), text)
        XCTAssertEqual(plan.height, CGFloat(lines) * 11.5)
        for line in plan.lines {
          XCTAssertLessThanOrEqual(PDFTextPlan.width(line, font: plan.font), 523)
        }
      }
    }

    func testLastLineCanTouchTheMarginButCannotCrossIt() {
      XCTAssertTrue(PDFTextPlan.fits(at: 78, height: 12, pageHeight: 100, margin: 10))
      XCTAssertFalse(PDFTextPlan.fits(at: 79, height: 12, pageHeight: 100, margin: 10))
    }
  }
#endif
