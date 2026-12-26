import CGTCalcCore
import XCTest

final class PublicAPIAssetCaseWarningTests: XCTestCase {
  func testWarningsGroupUniqueSpellingsAcrossRowsAndRetainFirstPhysicalLines() throws {
    let parsed = try InputParser.parseWithWarnings(content: """
    # two possible mistakes
    BUY 01/01/2024 xyz 1 1 0

    BUY 01/01/2024 Café 1 2 0
    BUY 01/01/2024 xyz 1 1 0
    SPLIT 02/01/2024 XYZ 2
    DIVIDEND 02/01/2024 CAFÉ 1 3
    BUY 02/01/2024 Xyz 1 1 0
    """)
    let expected = [["CAFÉ", "Café"], ["XYZ", "Xyz", "xyz"]]
    XCTAssertEqual(parsed.warnings.map(\.identifiers), expected)
    XCTAssertEqual(parsed.warnings.map(\.firstLines), [["CAFÉ": 7, "Café": 4], ["XYZ": 6, "Xyz": 8, "xyz": 2]])
    let reversed = CalculationInputValidator.assetCaseWarnings(in: parsed.rows.reversed())
    XCTAssertEqual(reversed.map(\.identifiers), expected)
    XCTAssertTrue(reversed.allSatisfy(\.firstLines.isEmpty))
  }

  func testDirectWarningChecksPreserveUnicodeAndDoNotMergeHoldings() throws {
    let day = try DateParser.parse("01/01/2024")
    let trades = ["A", "a", "Á", "A.1", "Σ", "ς", "東京", "Café", "Cafe\u{301}"].map {
      Transaction(type: .buy, date: day, asset: $0, quantity: 1, price: 5, expenses: 0)
    }
    let event = AssetEvent(date: day.addingTimeInterval(86400), asset: "a.1", kind: .split(multiplier: 2))
    let warnings = CalculationInputValidator.assetCaseWarnings(transactions: trades, assetEvents: [event])
    XCTAssertEqual(warnings.map(\.identifiers), [["A", "a"], ["A.1", "a.1"], ["Σ", "ς"]])
    let result = try CGTEngine.calculate(transactions: trades, assetEvents: [])
    XCTAssertEqual(result.holdings["A"]?.quantity, 1)
    XCTAssertEqual(result.holdings["a"]?.quantity, 1)
    XCTAssertEqual(result.holdings["Á"]?.quantity, 1)
    XCTAssertEqual(result.holdings["Café"]?.quantity, 2)
  }
}
