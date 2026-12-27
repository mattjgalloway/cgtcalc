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

  func testTradesAndTransfersRetainTheirOwnQuantitiesAndFees() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 £10.50 £5.00
    SELL 01/02/2020 TEST 50 12 3
    SPOUSEIN 01/03/2020 FUND 20 9.75
    SPOUSEOUT 01/04/2020 FUND 5
    """)

    let trades = rows.compactMap { row -> Transaction? in
      guard case .transaction(let trade) = row else { return nil }
      return trade
    }
    XCTAssertEqual(rows.count, 4)
    XCTAssertEqual(trades.map(\.type), [.buy, .sell, .spouseIn, .spouseOut])
    XCTAssertEqual(trades.map(\.sourceOrder), [0, 1, 2, 3])
    XCTAssertEqual(trades.map(\.asset), ["TEST", "TEST", "FUND", "FUND"])
    XCTAssertEqual(trades.map(\.quantity), [100, 50, 20, 5])
    XCTAssertEqual(trades.map(\.price), [10.50, 12, 9.75, 0])
    XCTAssertEqual(trades.map(\.expenses), [5, 3, 0, 0])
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
    let rows = try InputParser.parse(content: """
    CAPRETURN 01/01/2020 TEST 100 50
    DIVIDEND 01/02/2020 TEST 50 25
    SPLIT 01/03/2020 TEST 2
    UNSPLIT 01/04/2020 TEST 0.5
    RESTRUCT 01/05/2020 TEST 3:7
    ERI 30/06/2020 TEST 0.125
    """)
    let events = rows.compactMap { row -> AssetEvent? in
      guard case .assetEvent(let event) = row else { return nil }
      return event
    }
    XCTAssertEqual(rows.count, 6)
    XCTAssertEqual(events.map(\.sourceOrder), [0, 1, 2, 3, 4, 5])
    XCTAssertEqual(events.map(\.type), [.capitalReturn, .dividend, .split, .unsplit, .restruct, .eri])
    guard events.count == 6,
          case .capitalReturn(100, 50) = events[0].kind,
          case .dividend(50, 25) = events[1].kind,
          case .split(2) = events[2].kind,
          case .unsplit(0.5) = events[3].kind,
          case .restruct(3, 7) = events[4].kind,
          case .eri(0.125) = events[5].kind
    else {
      return XCTFail("Unexpected event values: \(events.map(\.kind))")
    }
  }

  func testInvalidDatesPreserveTheOriginalToken() {
    for (row, token) in [
      ("BUY invalid_date TEST 100 10 5", "invalid_date"),
      ("BUY 1/1/2020 TEST 100 10 5", "1/1/2020"),
      ("ERI 31/09/2024 F 1", "31/09/2024")
    ] {
      XCTAssertThrowsError(try InputParser.parse(content: row), row) { error in
        guard case ParserError.invalidDate(let invalidDate) = error else {
          return XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(invalidDate, token)
      }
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

  func testInvalidNumbersPreserveTheWholeToken() {
    let tokens = [
      "not_a_number", "1.047e-7", "1０", "1,0", "12,34", "1,,000", ",1000", "1000,", "1,23,456", "1000,000",
      "££10", "£-10", "1£0", "1.2.3", "1.", ".25", "10p", "NaN", "1e-4"
    ]
    for token in tokens {
      for input in [
        "BUY 01/01/2020 TEST \(token) 10 0", "BUY 01/01/2020 TEST 1 \(token) 0", "ERI 30/09/2024 F \(token)"
      ] {
        XCTAssertThrowsError(try InputParser.parse(content: input), input) { error in
          guard case ParserError.invalidNumber(let value) = error else {
            return XCTFail("Unexpected error for \(input): \(error)")
          }
          XCTAssertEqual(value, token)
        }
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

  func testInvalidFieldsIdentifyTheLineFieldAndReason() {
    let cases = [
      ("BUY 01/01/2020 TEST 0 10 5", "quantity", "must be greater than zero"),
      ("BUY 01/01/2020 TEST 100 10 -5", "expenses", "must not be negative"),
      ("ERI 30/09/2024 F -1", "ERI per unit", "must not be negative"),
      ("SPLIT 01/03/2020 TEST 0", "multiplier", "must be greater than zero"),
      ("RESTRUCT 01/03/2020 TEST 3-7", "ratio", "must be in OLD:NEW format"),
      ("RESTRUCT 01/03/2020 TEST 3::7", "ratio", "must be in OLD:NEW format"),
      ("DIVIDEND 01/02/2020 TEST 50 -25", "value", "must not be negative")
    ]
    for (row, field, reason) in cases {
      XCTAssertThrowsError(try InputParser.parse(content: "# trades\n\n" + row), row) { error in
        guard case ParserError.invalidField(3, field, reason) = error else {
          return XCTFail("Unexpected error for \(row): \(error)")
        }
      }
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

  func testMissingAndExtraFieldsReportTheExpectedRowShape() {
    let cases = [
      ("BUY 01/01/2020 TEST", 6, 3),
      ("BUY 01/01/2020 TEST 100 10 5 EXTRA", 6, 7),
      ("SELL 01/01/2020 TEST 100 10", 6, 5),
      ("SPOUSEIN 01/01/2020 TEST 100", 5, 4),
      ("SPOUSEOUT 01/01/2020 TEST", 4, 3),
      ("SPOUSEOUT 01/02/2020 TEST 50 EXTRA", 4, 5),
      ("DIVIDEND 01/02/2020 TEST 50 25 EXTRA", 5, 6),
      ("CAPRETURN 01/02/2020 TEST 50", 5, 4),
      ("ERI 30/09/2024 F", 4, 3),
      ("ERI 30/09/2024 F 100 1", 4, 5),
      ("RESTRUCT 01/02/2020 TEST 2:3 EXTRA", 4, 5)
    ]
    for (row, expected, actual) in cases {
      XCTAssertThrowsError(try InputParser.parse(content: row), row) { error in
        guard case ParserError.insufficientFields(1, expected, actual) = error else {
          return XCTFail("Unexpected error for \(row): \(error)")
        }
      }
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

    guard case .transaction(let trade) = data.first, case .assetEvent(let event) = data.last else {
      return XCTFail("Expected a trade followed by a dividend")
    }
    XCTAssertEqual(trade.sourceOrder, 0)
    XCTAssertEqual(event.sourceOrder, 1)
  }

  func testParseFileURL() throws {
    let content = "BUY 01/01/2020 TEST 10 2.5 1"
    let fileURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("cgtcalc_parser_test_\(UUID().uuidString).txt")
    try content.write(to: fileURL, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: fileURL) }

    let data = try InputParser.parse(fileURL: fileURL)
    XCTAssertEqual(data.count, 1)
    guard case .transaction(let transaction) = data.first else {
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

  func testInputDecimalsMustRoundTripWithoutLosingDigits() throws {
    let exact = "0.12345678901234567890123456789012345678"
    XCTAssertNoThrow(try InputParser.parse(content: "BUY 01/01/2020 A 1 +£00\(exact)000 -0.00"))
    for value in [
      exact + "912345",
      "1" + String(repeating: "0", count: 180),
      "0." + String(repeating: "0", count: 150) + "1"
    ] {
      XCTAssertThrowsError(try InputParser.parse(content: "BUY 01/01/2020 A 1 \(value) 0")) { error in
        guard case ParserError.invalidNumber(value) = error else {
          return XCTFail("Expected the unrepresentable number \(value), got \(error)")
        }
      }
    }
  }
}
