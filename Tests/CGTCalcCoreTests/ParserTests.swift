@testable import CGTCalcCore
import Synchronization
import XCTest

/// Tests for InputParser
final class ParserTests: XCTestCase {
  private final class FailureBox: Sendable {
    private let failures = Mutex<[String]>([])

    func append(_ value: String) {
      self.failures.withLock { messages in
        messages.append(value)
      }
    }

    func snapshot() -> [String] {
      self.failures.withLock { $0 }
    }
  }

  func testParseTransactions() throws {
    let input = """
    BUY 01/01/2020 TEST 100 10.0 5
    SELL 01/02/2020 TEST 50 12.0 3
    """

    let data = try InputParser.parse(content: input)
    XCTAssertEqual(data.count, 2)

    if case .transaction(let t) = data[0] {
      XCTAssertEqual(t.type, .buy)
      XCTAssertEqual(t.asset, "TEST")
      XCTAssertEqual(t.quantity, 100)
      XCTAssertEqual(t.sourceOrder, 0)
    } else {
      XCTFail("Expected transaction")
    }

    if case .transaction(let t) = data[1] {
      XCTAssertEqual(t.type, .sell)
      XCTAssertEqual(t.quantity, 50)
      XCTAssertEqual(t.sourceOrder, 1)
    } else {
      XCTFail("Expected transaction")
    }
  }

  func testParseSpouseTransferTransactions() throws {
    let input = """
    SPOUSEIN 01/01/2020 TEST 100 10.0
    SPOUSEOUT 01/02/2020 TEST 50
    """

    let data = try InputParser.parse(content: input)
    XCTAssertEqual(data.count, 2)

    if case .transaction(let t) = data[0] {
      XCTAssertEqual(t.type, .spouseIn)
      XCTAssertEqual(t.asset, "TEST")
      XCTAssertEqual(t.quantity, 100)
      XCTAssertEqual(t.price, 10)
      XCTAssertEqual(t.sourceOrder, 0)
    } else {
      XCTFail("Expected transaction")
    }

    if case .transaction(let t) = data[1] {
      XCTAssertEqual(t.type, .spouseOut)
      XCTAssertEqual(t.quantity, 50)
      XCTAssertEqual(t.price, 0)
      XCTAssertEqual(t.expenses, 0)
      XCTAssertEqual(t.sourceOrder, 1)
    } else {
      XCTFail("Expected transaction")
    }
  }

  func testParseSpouseInWithExactTotalCost() throws {
    let data = try InputParser.parse(content: "SPOUSEIN 01/06/2020 TEST 100000000 TOTALCOST 12345678.9")

    guard case .transaction(let transaction) = data.first else {
      return XCTFail("Expected transaction")
    }
    XCTAssertEqual(transaction.type, .spouseIn)
    XCTAssertEqual(transaction.quantity, 100000000)
    XCTAssertEqual(transaction.explicitTotalCost, Decimal.parse("12345678.9"))
    XCTAssertEqual(transaction.totalCost, Decimal.parse("12345678.9"))
  }

  func testTruncatedRecipientRowIdentifiesMissingTotal() {
    XCTAssertThrowsError(try InputParser.parse(content: "SPOUSEIN 01/02/2024 A 1 TOTALCOST\n12.34")) {
      XCTAssertTrue($0.localizedDescription.contains("missing amount after TOTALCOST"))
    }
  }

  func testParseRejectsUnknownSpouseInBasisKeyword() {
    XCTAssertThrowsError(try InputParser.parse(
      content: "SPOUSEIN 01/06/2020 TEST 100 TOTAL 1234"))
    { error in
      guard case ParserError.invalidField(_, let field, _) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(field, "spouse transfer basis")
    }
  }

  func testParseAssetEvents() throws {
    let input = """
    CAPRETURN 01/01/2020 TEST 100 50.0
    DIVIDEND 01/02/2020 TEST 50 25.0
    SPLIT 01/03/2020 TEST 2
    UNSPLIT 01/04/2020 TEST 0.5
    RESTRUCT 01/05/2020 TEST 3:7
    """

    let data = try InputParser.parse(content: input)
    XCTAssertEqual(data.count, 5)

    if case .assetEvent(let e) = data[0] {
      if case .capitalReturn(let amount, let value) = e.kind {
        XCTAssertEqual(amount, 100)
        XCTAssertEqual(value, 50)
      } else {
        XCTFail("Expected capital return")
      }
      XCTAssertEqual(e.sourceOrder, 0)
    } else {
      XCTFail("Expected asset event")
    }

    if case .assetEvent(let e) = data[1] {
      if case .dividend(let amount, let value) = e.kind {
        XCTAssertEqual(amount, 50)
        XCTAssertEqual(value, 25)
      } else {
        XCTFail("Expected dividend")
      }
      XCTAssertEqual(e.sourceOrder, 1)
    } else {
      XCTFail("Expected asset event")
    }

    if case .assetEvent(let e) = data[2] {
      if case .split(let multiplier) = e.kind {
        XCTAssertEqual(multiplier, 2)
      } else {
        XCTFail("Expected split")
      }
    } else {
      XCTFail("Expected asset event")
    }

    if case .assetEvent(let e) = data[3] {
      if case .unsplit(let multiplier) = e.kind {
        XCTAssertEqual(multiplier, Decimal(string: "0.5"))
      } else {
        XCTFail("Expected unsplit")
      }
    } else {
      XCTFail("Expected asset event")
    }

    if case .assetEvent(let e) = data[4] {
      if case .restruct(let oldUnits, let newUnits) = e.kind {
        XCTAssertEqual(oldUnits, 3)
        XCTAssertEqual(newUnits, 7)
      } else {
        XCTFail("Expected restruct")
      }
    } else {
      XCTFail("Expected asset event")
    }
  }

  func testParseCommentsAndEmptyLines() throws {
    let input = """
    # This is a comment
    BUY 01/01/2020 TEST 100 10.0 5

    SELL 01/02/2020 TEST 50 12.0 3
    """

    let data = try InputParser.parse(content: input)
    XCTAssertEqual(data.count, 2)
  }

  func testParseInvalidDate() {
    let input = """
    BUY invalid_date TEST 100 10.0 5
    """

    XCTAssertThrowsError(try InputParser.parse(content: input))
  }

  func testParseRejectsNonPaddedDate() {
    let input = """
    BUY 1/1/2020 TEST 100 10.0 5
    """

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.invalidDate(let invalidDate) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(invalidDate, "1/1/2020")
    }
  }

  func testDatesRequireAnExactASCIIShapeAndARealCalendarDay() throws {
    for token in [
      "02/01/20244", "02/01/024", "01/1/2024", "01-01-2024", "01/01/202４", "٠١/٠١/٢٠٢٤",
      "01/01/2024\n", "31/04/2024", "29/02/2023", "29/02/2100"
    ] {
      XCTAssertThrowsError(try DateParser.parse(token), token) { error in
        guard case ParserError.invalidDate(let rejected) = error else {
          return XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(rejected, token)
      }
    }
    for token in ["29/02/2000", "29/02/2024", "31/12/9999"] {
      XCTAssertEqual(try DateParser.format(DateParser.parse(token)), token)
    }
  }

  func testInvisibleAssetCharactersAreRejectedDuringParsing() {
    for (row, code) in [
      ("BUY 01/01/2024 VWRL\u{200B} 1 10 0", "U+200B"),
      ("BUY 01/01/2024 \u{200D}VWRL 1 10 0", "U+200D"),
      ("SPOUSEIN 01/01/2024 \u{FEFF}VWRL 1 TOTALCOST 10", "U+FEFF"),
      ("SPLIT 01/01/2024 VW\u{0000}RL 2", "U+0000"),
      ("DIVIDEND 01/01/2024 VW\u{202E}RL 1 10", "U+202E")
    ] {
      XCTAssertThrowsError(try InputParser.parse(content: "# trades\n\n" + row), code) { error in
        guard case ParserError.invalidField(3, "asset", let reason) = error else {
          return XCTFail("Unexpected error for \(code)")
        }
        XCTAssertTrue(reason.contains(code))
      }
    }
  }

  func testParseInvalidNumber() {
    let input = """
    BUY 01/01/2020 TEST not_a_number 10.0 5
    """

    XCTAssertThrowsError(try InputParser.parse(content: input))
  }

  func testParseRejectsMalformedCommaNumbers() {
    let malformedTokens = ["1,0", "12,34", "1,,000", ",1000", "1000,", "1,23,456"]

    for token in malformedTokens {
      let input = "BUY 01/01/2020 TEST \(token) 10 0"
      XCTAssertThrowsError(try InputParser.parse(content: input), "Expected invalid number for token \(token)") {
        error in
        guard case ParserError.invalidNumber(let value) = error else {
          return XCTFail("Unexpected error for token \(token): \(error)")
        }
        XCTAssertEqual(value, token)
      }
    }
  }

  func testParseAcceptsValidGroupedNumberFormats() throws {
    let input = """
    BUY 01/01/2020 TEST £1,000 2,500.75 0
    """

    let data = try InputParser.parse(content: input)
    guard case .transaction(let tx) = try XCTUnwrap(data.first) else {
      return XCTFail("Expected transaction")
    }

    XCTAssertEqual(tx.quantity, 1000)
    XCTAssertEqual(tx.price, Decimal(string: "2500.75"))
  }

  func testParseRejectsScientificNotationNumber() {
    let token = "1.047e-7"
    let input = "BUY 01/01/2020 TEST \(token) 10 0"

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.invalidNumber(let value) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(value, token)
    }
  }

  func testParseRejectsZeroTransactionQuantity() {
    let input = """
    BUY 01/01/2020 TEST 0 10.0 5
    """

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.invalidField(let line, let field, let reason) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(line, 1)
      XCTAssertEqual(field, "quantity")
      XCTAssertEqual(reason, "must be greater than zero")
    }
  }

  func testParseRejectsNegativeExpenses() {
    let input = """
    BUY 01/01/2020 TEST 100 10.0 -5
    """

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.invalidField(let line, let field, let reason) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(line, 1)
      XCTAssertEqual(field, "expenses")
      XCTAssertEqual(reason, "must not be negative")
    }
  }

  func testParseRejectsInsufficientFieldsForSpouseIn() {
    let input = """
    SPOUSEIN 01/01/2020 TEST 100
    """

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.insufficientFields(let line, let expected, let got) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(line, 1)
      XCTAssertEqual(expected, 5)
      XCTAssertEqual(got, 4)
    }
  }

  func testParseRejectsInsufficientFieldsForSpouseOut() {
    let input = """
    SPOUSEOUT 01/01/2020 TEST
    """

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.insufficientFields(let line, let expected, let got) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(line, 1)
      XCTAssertEqual(expected, 4)
      XCTAssertEqual(got, 3)
    }
  }

  func testParseRejectsZeroSplitMultiplier() {
    let input = """
    SPLIT 01/03/2020 TEST 0
    """

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.invalidField(let line, let field, let reason) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(line, 1)
      XCTAssertEqual(field, "multiplier")
      XCTAssertEqual(reason, "must be greater than zero")
    }
  }

  func testParseRejectsInvalidRestructureRatio() {
    let input = """
    RESTRUCT 01/03/2020 TEST 3-7
    """

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.invalidField(let line, let field, let reason) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(line, 1)
      XCTAssertEqual(field, "ratio")
      XCTAssertEqual(reason, "must be in OLD:NEW format")
    }
  }

  func testParseRejectsNegativeAssetEventValue() {
    let input = """
    DIVIDEND 01/02/2020 TEST 50 -25.0
    """

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.invalidField(let line, let field, let reason) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(line, 1)
      XCTAssertEqual(field, "value")
      XCTAssertEqual(reason, "must not be negative")
    }
  }

  func testParseInvalidTransactionType() {
    let input = """
    INVALID 01/01/2020 TEST 100 10.0 5
    """

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.unknownLineType(let line) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(line, 1)
    }
  }

  func testParseInsufficientFields() {
    let input = """
    BUY 01/01/2020 TEST
    """

    XCTAssertThrowsError(try InputParser.parse(content: input))
  }

  func testParseRejectsExtraFieldsForBuySell() {
    let input = """
    BUY 01/01/2020 TEST 100 10.0 5 EXTRA
    """

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.insufficientFields(let line, let expected, let got) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(line, 1)
      XCTAssertEqual(expected, 6)
      XCTAssertEqual(got, 7)
    }
  }

  func testParseRejectsExtraFieldsForSpouseOut() {
    let input = """
    SPOUSEOUT 01/02/2020 TEST 50 EXTRA
    """

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.insufficientFields(let line, let expected, let got) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(line, 1)
      XCTAssertEqual(expected, 4)
      XCTAssertEqual(got, 5)
    }
  }

  func testParseRejectsExtraFieldsForAssetEvent() {
    let input = """
    DIVIDEND 01/02/2020 TEST 50 25.0 EXTRA
    """

    XCTAssertThrowsError(try InputParser.parse(content: input)) { error in
      guard case ParserError.insufficientFields(let line, let expected, let got) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(line, 1)
      XCTAssertEqual(expected, 5)
      XCTAssertEqual(got, 6)
    }
  }

  func testParseWithPoundSymbol() throws {
    let input = """
    BUY 01/01/2020 TEST 100 10.50 5.00
    """

    let data = try InputParser.parse(content: input)
    XCTAssertEqual(data.count, 1)

    if case .transaction(let t) = data[0] {
      XCTAssertEqual(t.price, 10.50)
      XCTAssertEqual(t.expenses, 5.00)
    }
  }

  func testParseAssignsSourceOrderIgnoringCommentsAndBlankLines() throws {
    let input = """
    # comment

    BUY 01/01/2020 TEST 100 10.0 5
    DIVIDEND 01/02/2020 TEST 100 25.0
    """

    let data = try InputParser.parse(content: input)
    XCTAssertEqual(data.count, 2)

    if case .transaction(let transaction) = data[0] {
      XCTAssertEqual(transaction.sourceOrder, 0)
    } else {
      XCTFail("Expected transaction")
    }

    if case .assetEvent(let event) = data[1] {
      XCTAssertEqual(event.sourceOrder, 1)
    } else {
      XCTFail("Expected asset event")
    }
  }

  func testParseFileURL() throws {
    let content = "BUY 01/01/2020 TEST 10 2.5 1"
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("cgtcalc_parser_test_\(UUID().uuidString).txt")
    try content.write(to: fileURL, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: fileURL) }

    let data = try InputParser.parse(fileURL: fileURL)
    XCTAssertEqual(data.count, 1)
    guard case .transaction(let transaction) = data[0] else {
      return XCTFail("Expected transaction")
    }
    XCTAssertEqual(transaction.type, .buy)
    XCTAssertEqual(transaction.asset, "TEST")
  }

  func testParserErrorDescriptions() {
    XCTAssertEqual(ParserError.invalidDate("x").errorDescription, "Invalid date: x")
    XCTAssertEqual(ParserError.invalidDate("20\u{2060}24").errorDescription, "Invalid date: 20<U+2060>24")
    XCTAssertEqual(ParserError.invalidNumber("x").errorDescription, "Invalid number: x")
    XCTAssertEqual(ParserError.invalidNumber("1\u{1B}0").errorDescription, "Invalid number: 1<U+001B>0")
    XCTAssertEqual(
      ParserError.invalidField(line: 2, field: "quantity", reason: "must be greater than zero").errorDescription,
      "Line 2: Invalid quantity: must be greater than zero")
    XCTAssertEqual(
      ParserError.insufficientFields(line: 3, expected: 6, got: 4).errorDescription,
      "Line 3: Expected 6 fields, got 4")
    XCTAssertEqual(ParserError.unknownLineType(line: 9).errorDescription, "Line 9: Unknown line type")
  }

  func testDateParserIsThreadSafeUnderConcurrentParseAndFormatLoad() {
    let queue = DispatchQueue(label: "DateParserConcurrency", attributes: .concurrent)
    let group = DispatchGroup()
    let failures = FailureBox()

    for index in 0 ..< 2000 {
      group.enter()
      queue.async {
        defer { group.leave() }
        let input = index.isMultiple(of: 2) ? "01/01/2020" : "29/02/2024"

        do {
          let parsed = try DateParser.parse(input)
          let formatted = DateParser.format(parsed)
          if formatted != input {
            failures.append("Round-trip mismatch: \(input) -> \(formatted)")
          }
        } catch {
          failures.append("Unexpected error for \(input): \(error)")
        }
      }
    }

    group.wait()
    let allFailures = failures.snapshot()
    XCTAssertTrue(allFailures.isEmpty, allFailures.prefix(10).joined(separator: "\n"))
  }

  func testMixedUnicodeDigitsCannotSilentlyTruncatePrice() {
    XCTAssertThrowsError(try InputParser.parse(content: "BUY 01/01/2025 A 1 1０ 0"))
  }

  func testInputDecimalsMustRoundTripWithoutLosingDigits() throws {
    let exact = "0.12345678901234567890123456789012345678"
    XCTAssertNoThrow(try InputParser.parse(content: "BUY 01/01/2020 A 1 +£00\(exact)000 -0.00"))
    for value in [
      exact + "912345",
      "1" + String(repeating: "0", count: 180),
      "0." + String(repeating: "0", count: 150) + "1"
    ] {
      XCTAssertThrowsError(try InputParser.parse(content: "BUY 01/01/2020 A 1 \(value) 0"))
    }
  }
}
