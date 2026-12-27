import CGTCalcCore
import Foundation
import XCTest

final class PublicAPIInputValidationTests: XCTestCase {
  private let date = try! DateParser.parse("01/01/2020")

  func testGroupedDistributionOverflowFailsBeforeEntitlementOrManualAssembly() throws {
    let huge = Decimal.greatestFiniteMagnitude
    let day = self.date.addingTimeInterval(86400)
    let buy = Transaction(type: .buy, date: self.date, asset: "A", quantity: 2, price: 0, expenses: 0)
    for type in [AssetEventType.dividend, .capitalReturn] {
      for (amount, value) in [(huge, Decimal(1)), (1, huge)] {
        let events = try (0 ..< 2).map { _ in
          try AssetEvent(type: type, date: day, asset: "A", distributionAmount: amount, distributionValue: value)
        }
        for mode in [RoundingMode.perDisposal, .aggregate] {
          XCTAssertThrowsError(try CGTEngine.calculate(transactions: [buy], assetEvents: events, roundingMode: mode)) {
            XCTAssertTrue($0 is ArithmeticRangeError)
          }
          XCTAssertThrowsError(try CalculationResult(validating: [], roundingMode: mode,
                                                     transactions: [buy], assetEvents: events))
          {
            XCTAssertTrue($0 is ArithmeticRangeError)
          }
        }
      }
    }
    let single = AssetEvent(date: day, asset: "A", kind: .dividend(amount: 2, value: huge))
    let result = try CGTEngine.calculate(transactions: [buy], assetEvents: [single])
    XCTAssertEqual(result.holdings["A"]?.costBasis, huge)
  }

  func testDirectInputRejectsInvalidExplicitValuesAndBlankAssets() {
    let sale = Transaction(type: .sell, date: self.date, asset: "TEST", quantity: 1, price: 0,
                           expenses: 0, explicitTotalValue: -1)
    let buy = Transaction(type: .buy, date: self.date, asset: "   ", quantity: 1, price: 1, expenses: 0)
    let event = AssetEvent(date: self.date, asset: "", kind: .dividend(amount: 1, value: 0))
    self.assertInvalid("explicit total value", transactions: [sale])
    self.assertInvalid("asset", transactions: [buy])
    self.assertInvalid("asset", assetEvents: [event])
  }

  func testEmptyAssetDiagnosticIdentifiesTheTrade() {
    let buy = Transaction(type: .buy, date: self.date, asset: "", quantity: 1, price: 1, expenses: 0)
    XCTAssertThrowsError(try CGTEngine.calculate(transactions: [buy], assetEvents: [])) { error in
      XCTAssertTrue(error is CalculationInputError)
      XCTAssertTrue(error.localizedDescription.contains("BUY input for <empty asset> on 01/01/2020"))
    }
  }

  func testAssetEventsRespectTheFirstSupportedDay() throws {
    let firstDay = try DateParser.parse("06/04/2008")
    let previousDay = try DateParser.parse("05/04/2008")
    let supported = AssetEvent(date: firstDay, asset: "A", kind: .split(multiplier: 2))
    let early = AssetEvent(date: previousDay, asset: "A", kind: .split(multiplier: 2))
    XCTAssertNoThrow(try CGTEngine.calculate(transactions: [], assetEvents: [supported]))
    XCTAssertThrowsError(try CGTEngine.calculate(transactions: [], assetEvents: [supported, early])) { error in
      guard case CalculationError.unsupportedInputDate(let date, let minimum) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(date, previousDay)
      XCTAssertEqual(minimum, firstDay)
    }
  }

  func testOutgoingTransferRejectsCallerSuppliedPricing() throws {
    let buy = Transaction(type: .buy, date: self.date, asset: "A", quantity: 2, price: 20, expenses: 2)
    func transfer(price: Decimal = 0, fees: Decimal = 0, cost: Decimal? = nil, value: Decimal? = nil) -> Transaction {
      Transaction(type: .spouseOut, date: self.date.addingTimeInterval(86400), asset: "A", quantity: 1,
                  price: price, expenses: fees, explicitTotalCost: cost, explicitTotalValue: value)
    }
    for (row, field) in [
      (transfer(price: 1), "price"), (transfer(fees: 0.01), "expenses"),
      (transfer(cost: 21), "explicit total cost"), (transfer(value: 21), "explicit total value"),
      (transfer(cost: 0), "explicit total cost"), (transfer(value: 0), "explicit total value")
    ] {
      XCTAssertThrowsError(try CGTEngine.calculate(transactions: [buy, row], assetEvents: [])) { error in
        guard case CalculationInputError.invalidValue("SPOUSEOUT", "A", _, let rejected, _) = error else {
          return XCTFail("Expected a structured transfer pricing error")
        }
        XCTAssertEqual(rejected, field)
        XCTAssertTrue(error.localizedDescription.contains("matching"))
      }
    }
    let valid = try CGTEngine.calculate(transactions: [buy, transfer()], assetEvents: [])
    XCTAssertEqual(valid.spouseTransfersOut.first?.costBasis, 21)
    XCTAssertEqual(valid.holdings["A"]?.costBasis, 21)

    let free = Transaction(type: .buy, date: self.date, asset: "A", quantity: 1, price: 0, expenses: 0)
    let zero = try CGTEngine.calculate(transactions: [free, transfer()], assetEvents: [])
    XCTAssertEqual(zero.spouseTransfersOut.first?.costBasis, 0)
  }

  func testExplicitTotalsStillApplyToOtherTransactionKinds() throws {
    let buy = Transaction(type: .buy, date: self.date, asset: "A", quantity: 1, price: 0, expenses: 1,
                          explicitTotalValue: 40)
    let sale = Transaction(type: .sell, date: self.date, asset: "A", quantity: 1, price: 0, expenses: 2,
                           explicitTotalValue: 50)
    let received = Transaction(type: .spouseIn, date: self.date, asset: "B", quantity: 1, price: 0,
                               expenses: 0, explicitTotalCost: 21)
    let result = try CGTEngine.calculate(transactions: [buy, sale, received], assetEvents: [])
    XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawGain, 7)
    XCTAssertEqual(result.holdings["B"]?.costBasis, 21)
  }

  func testValidDirectInputStillCalculates() throws {
    let transactions = try [
      Transaction(type: .buy, date: self.date, asset: "TEST", quantity: 10, price: 2, expenses: 1),
      Transaction(
        type: .sell,
        date: DateParser.parse("01/06/2020"),
        asset: "TEST",
        quantity: 10,
        price: 3,
        expenses: 1)
    ]

    let result = try CGTEngine.calculate(transactions: transactions, assetEvents: [])

    XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawGain, 8)
  }

  private func assertInvalid(_ field: String, transactions: [Transaction] = [], assetEvents: [AssetEvent] = [],
                             file: StaticString = #filePath, line: UInt = #line)
  {
    XCTAssertThrowsError(try CGTEngine.calculate(transactions: transactions, assetEvents: assetEvents),
                         file: file, line: line)
    { error in
      guard case CalculationInputError.invalidValue(_, _, _, let rejected, _) = error else {
        return XCTFail("Unexpected error: \(error)", file: file, line: line)
      }
      XCTAssertEqual(rejected, field, file: file, line: line)
    }
  }

  func testDuplicateLedgerIDsAreRejectedBeforeMatching() {
    let buy = Transaction(type: .buy, date: self.date, asset: "A", quantity: 10, price: 5, expenses: 0)
    let out = Transaction(type: .spouseOut, date: self.date, asset: "A", quantity: 1, price: 0, expenses: 0)
    let event = AssetEvent(date: self.date, asset: "A", kind: .split(multiplier: 2))
    self.assertInvalid("id", transactions: [buy, buy])
    self.assertInvalid("id", transactions: [buy, out, out])
    XCTAssertThrowsError(try CGTEngine.calculate(transactions: [], assetEvents: [event, event])) {
      XCTAssertEqual($0 as? CalculationInputError, .invalidValue(
        rowType: "SPLIT", asset: "A", date: self.date,
        field: "id", reason: "must be unique among asset events"))
    }
  }

  func testMergedSalesCannotBeReplayedWithTheirSourcesOrOverlappingGroups() throws {
    let buy = Transaction(type: .buy, date: self.date, asset: "A", quantity: 10, price: 10, expenses: 0)
    let fills = (0 ..< 3).map { _ in
      Transaction(type: .sell, date: self.date, asset: "A", quantity: 1, price: 21, expenses: 0)
    }
    func sale(_ rows: [Transaction]) throws -> Disposal {
      let result = try CGTEngine.calculate(transactions: [buy] + rows, assetEvents: [])
      return try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
    }
    let merged = try sale([fills[0], fills[1]]).sellTransaction
    let other = try sale([fills[1], fills[2]]).sellTransaction
    XCTAssertEqual(try sale([merged]).rawGain, 22)
    XCTAssertEqual(try sale([merged, fills[2]]).rawGain, 33)
    for overlap in [fills[0], fills[1], other] {
      self.assertInvalid("id", transactions: [buy, merged, overlap])
      self.assertInvalid("id", transactions: [buy, overlap, merged])
    }
  }

  func testGroupedDistributionCannotBeReplayedWithANonLeadingSource() throws {
    let buy = Transaction(type: .buy, date: self.date, asset: "A", quantity: 2, price: 10, expenses: 0)
    let day = self.date.addingTimeInterval(86400)
    let first = AssetEvent(id: buy.id, date: day, asset: "A", kind: .dividend(amount: 1, value: 2))
    let second = AssetEvent(date: day, asset: "A", kind: .dividend(amount: 1, value: 2))
    let result = try CGTEngine.calculate(transactions: [buy], assetEvents: [first, second])
    let group = try XCTUnwrap(result.groupedAssetEvents.first)
    let replay = try CGTEngine.calculate(transactions: [buy], assetEvents: [group])
    XCTAssertEqual(replay.holdings["A"]?.costBasis, 24)
    self.assertInvalid("id", transactions: [buy], assetEvents: [group, second])
    self.assertInvalid("id", transactions: [buy], assetEvents: [second, group])
  }

  func testMissingOrdersFollowExplicitOnesWithoutReorderingTheInput() throws {
    let today = self.date.addingTimeInterval(43200)
    let later = today.addingTimeInterval(86400)
    let trades = [
      Transaction(type: .buy, date: later, asset: "A", quantity: 1, price: 2, expenses: 0),
      Transaction(sourceOrder: 7, type: .buy, date: today, asset: "A", quantity: 1, price: 3, expenses: 0),
      Transaction(type: .buy, date: today, asset: "B", quantity: 2, price: 4, expenses: 0)
    ]
    let events = [
      AssetEvent(date: later, asset: "B", kind: .split(multiplier: 2)),
      AssetEvent(date: today, asset: "C", kind: .split(multiplier: 3))
    ]
    let result = try CGTEngine.calculate(transactions: trades, assetEvents: events)
    XCTAssertEqual(result.transactions.map(\.id), trades.map(\.id))
    XCTAssertEqual(result.transactions.map(\.sourceOrder), [8, 7, 9])
    XCTAssertEqual(result.assetEvents.map(\.id), events.map(\.id))
    XCTAssertEqual(result.assetEvents.map(\.sourceOrder), [0, 1])
    XCTAssertEqual(result.transactions.map(\.date), [self.date.addingTimeInterval(86400), self.date, self.date])
    XCTAssertEqual(result.assetEvents.map(\.date), [self.date.addingTimeInterval(86400), self.date])
    XCTAssertEqual(result.holdings["B"]?.quantity, 4)
  }

  func testSourceOrderRangeMustFitBeforeFillingMissingRows() {
    let buy = Transaction(
      sourceOrder: Int.max - 1,
      type: .buy,
      date: self.date,
      asset: "A",
      quantity: 1,
      price: 1,
      expenses: 0)
    let other = Transaction(type: .buy, date: self.date, asset: "A", quantity: 1, price: 1, expenses: 0)
    let split = AssetEvent(sourceOrder: Int.max - 1, date: self.date, asset: "A", kind: .split(multiplier: 2))
    let second = AssetEvent(date: self.date, asset: "B", kind: .split(multiplier: 2))
    XCTAssertThrowsError(try CGTEngine.calculate(transactions: [buy, other], assetEvents: [])) { error in
      guard case CalculationError.sourceOrderOverflow("transactions") = error else {
        return XCTFail("Unexpected transaction order error: \(error)")
      }
    }
    XCTAssertThrowsError(try CGTEngine.calculate(transactions: [], assetEvents: [split, second])) { error in
      guard case CalculationError.sourceOrderOverflow("asset events") = error else {
        return XCTFail("Unexpected event order error: \(error)")
      }
    }
    XCTAssertNoThrow(try CGTEngine.calculate(transactions: [buy], assetEvents: [second]))
  }

  func testRejectsNonfiniteInstantsBeforeCalendarProcessing() {
    for seconds in [Double.nan, .infinity, -.infinity] {
      let date = Date(timeIntervalSince1970: seconds)
      let buy = Transaction(type: .buy, date: date, asset: "A", quantity: 1, price: 10, expenses: 0)
      let split = AssetEvent(date: date, asset: "A", kind: .split(multiplier: 2))
      for row in [InputData.transaction(buy), .assetEvent(split)] {
        XCTAssertThrowsError(try CGTEngine.calculate(inputData: [row])) { error in
          guard case CalculationInputError.invalidValue(_, "A", let rejected, "date", "must be finite") = error else {
            return XCTFail("Expected a structured date error")
          }
          XCTAssertFalse(rejected.timeIntervalSinceReferenceDate.isFinite)
          XCTAssertTrue(error.localizedDescription.hasSuffix("for A: date must be finite"))
        }
      }
    }
  }

  func testTimestampedBuysAppearOnceAndIncludeTheEntireThirtiethDay() throws {
    let saleDay = try DateParser.parse("01/03/2020")
    let buy = Transaction(type: .buy, date: self.date, asset: "A", quantity: 100, price: 10, expenses: 0)
    let sell = Transaction(
      type: .sell,
      date: saleDay.addingTimeInterval(36000),
      asset: "A",
      quantity: 100,
      price: 30,
      expenses: 0)
    for day in [0, 30, 31] {
      let later = Transaction(type: .buy, date: saleDay.addingTimeInterval(Double(day * 86400 + 54000)),
                              asset: "A", quantity: 50, price: 20, expenses: 0)
      let result = try CGTEngine.calculate(transactions: [buy, sell, later], assetEvents: [])
      let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
      XCTAssertEqual(sale.rawGain, day == 31 ? 2000 : 1500)
      XCTAssertEqual(sale.bedAndBreakfastMatches.count, day == 31 ? 0 : 1)
      XCTAssertEqual(result.holdings["A"]?.quantity, 50)
    }
  }

  func testUnrepresentableTradeAndRestructureFailInsteadOfProducingZeroCost() throws {
    let big = Decimal(sign: .plus, exponent: 100, significand: 1)
    let tiny = Decimal(sign: .plus, exponent: -100, significand: 1)
    for amount in [big, tiny] {
      let bad = Transaction(type: .buy, date: self.date, asset: "A", quantity: amount, price: amount, expenses: 0)
      XCTAssertThrowsError(try CGTEngine.calculate(transactions: [bad], assetEvents: [])) {
        XCTAssertTrue($0 is ArithmeticRangeError)
      }
      let good = Transaction(type: .buy, date: self.date, asset: "A", quantity: amount, price: 1, expenses: 0)
      let split = AssetEvent(date: self.date.addingTimeInterval(86400), asset: "A", kind: .split(multiplier: amount))
      let result = try CGTEngine.calculate(transactions: [good], assetEvents: [])
      XCTAssertEqual(result.holdings["A"]?.quantity, amount)
      XCTAssertEqual(result.holdings["A"]?.costBasis, amount)
      XCTAssertThrowsError(try CGTEngine.calculate(transactions: [good], assetEvents: [split])) {
        XCTAssertTrue($0 is ArithmeticRangeError)
      }
    }
  }

  func testTransferAssetIdentifiersMustRoundTripAsOneToken() throws {
    for asset in ["Two Words", " A", "A ", "A\nB", "A\tB"] {
      let row = Transaction(type: .spouseOut, date: self.date, asset: asset, quantity: 1, price: 0, expenses: 0)
      self.assertInvalid("asset", transactions: [row])
    }
    let rows = try InputParser.parse(content: "BUY 01/01/2020 LON:A 3 0.11 1\nSPOUSEOUT 02/01/2020 LON:A 1")
    let result = try CGTEngine.calculate(inputData: rows)
    let prefix = "Recipient input: "
    let report = TextReportFormatter().format(result)
    let line = try XCTUnwrap(report.split(separator: "\n").first { $0.hasPrefix(prefix) })
    let recipient = try CGTEngine.calculate(inputData: InputParser.parse(content: String(line.dropFirst(prefix.count))))
    XCTAssertEqual(recipient.holdings["LON:A"]?.costBasis, result.spouseTransfersOut.first?.costBasis)
  }

  func testDirectTradesAndEventsRejectHiddenScalarsWithoutPrintingThem() {
    let cases: [(Unicode.Scalar, String)] = [
      ("\u{200B}", "U+200B"), ("\u{200D}", "U+200D"), ("\u{FEFF}", "U+FEFF"),
      ("\u{001B}", "U+001B"), ("\u{2060}", "U+2060"), ("\u{E0001}", "U+E0001")
    ]
    for (scalar, code) in cases {
      let asset = "VW\(scalar)RL"
      let buy = Transaction(type: .buy, date: self.date, asset: asset, quantity: 1, price: 10, expenses: 0)
      let split = AssetEvent(date: self.date, asset: asset, kind: .split(multiplier: 2))
      for row in [InputData.transaction(buy), .assetEvent(split)] {
        XCTAssertThrowsError(try CGTEngine.calculate(inputData: [row]), code) { error in
          guard case CalculationInputError.invalidValue(_, let rejected, _, "asset", let reason) = error else {
            return XCTFail("Unexpected error for \(code)")
          }
          XCTAssertEqual(rejected, asset)
          XCTAssertTrue(reason.contains(code))
          XCTAssertFalse(error.localizedDescription.unicodeScalars.contains(scalar))
        }
      }
    }
  }

  func testVisibleUnicodePunctuationAndCaseSurviveParsingAndCalculation() throws {
    let asset = "LON:Cafe\u{301}-東京.1"
    let input = try InputParser.parse(content: """
    BUY 29/02/2024 \(asset) 1 10 0
    BUY 29/02/2024 \(asset.lowercased()) 2 11 0
    SPLIT 01/03/2024 \(asset) 3
    """)
    let result = try CGTEngine.calculate(inputData: input)
    XCTAssertEqual(result.holdings[asset]?.quantity, 3)
    XCTAssertEqual(result.holdings[asset.lowercased()]?.quantity, 2)
    let transaction = try XCTUnwrap(result.transactions.first)
    let event = try XCTUnwrap(result.assetEvents.first)
    XCTAssertEqual(Array(transaction.asset.utf8), Array(asset.utf8))
    XCTAssertEqual(Array(event.asset.utf8), Array(asset.utf8))
  }

  func testParserAndDirectInputAgreeOnInvalidNumericFields() {
    func trade(_ type: TransactionType, quantity: Decimal = 1, price: Decimal = 1,
               expenses: Decimal = 0, totalCost: Decimal? = nil) -> InputData
    {
      .transaction(Transaction(type: type, date: self.date, asset: "A", quantity: quantity,
                               price: price, expenses: expenses, explicitTotalCost: totalCost))
    }
    func event(_ kind: AssetEvent.Kind) -> InputData {
      .assetEvent(AssetEvent(date: self.date, asset: "A", kind: kind))
    }

    let cases: [(String, InputData, String)] = [
      ("BUY 01/01/2020 A 0 1 0", trade(.buy, quantity: 0), "quantity"),
      ("BUY 01/01/2020 A -1 1 0", trade(.buy, quantity: -1), "quantity"),
      ("BUY 01/01/2020 A 1 -1 0", trade(.buy, price: -1), "price"),
      ("SELL 01/01/2020 A 1 -1 0", trade(.sell, price: -1), "price"),
      ("BUY 01/01/2020 A 1 1 -1", trade(.buy, expenses: -1), "expenses"),
      ("SPOUSEIN 01/01/2020 A 1 TOTALCOST -1", trade(.spouseIn, totalCost: -1), "total cost"),
      ("SPOUSEOUT 01/01/2020 A -1", trade(.spouseOut, quantity: -1), "quantity"),
      ("DIVIDEND 01/01/2020 A 0 1", event(.dividend(amount: 0, value: 1)), "amount"),
      ("DIVIDEND 01/01/2020 A 1 -1", event(.dividend(amount: 1, value: -1)), "value"),
      ("CAPRETURN 01/01/2020 A -1 1", event(.capitalReturn(amount: -1, value: 1)), "amount"),
      ("ERI 01/01/2020 A -1", event(.eri(perUnit: -1)), "ERI per unit"),
      ("CAPRETURN 01/01/2020 A 1 -1", event(.capitalReturn(amount: 1, value: -1)), "value"),
      ("SPLIT 01/01/2020 A 0", event(.split(multiplier: 0)), "multiplier"),
      ("UNSPLIT 01/01/2020 A -1", event(.unsplit(multiplier: -1)), "multiplier"),
      ("RESTRUCT 01/01/2020 A 0:1", event(.restruct(oldUnits: 0, newUnits: 1)), "ratio old units"),
      ("RESTRUCT 01/01/2020 A 1:-1", event(.restruct(oldUnits: 1, newUnits: -1)), "ratio new units"),
      ("RESTRUCT 01/01/2020 A 1:0", event(.restruct(oldUnits: 1, newUnits: 0)), "ratio new units")
    ]

    for (line, row, field) in cases {
      var parserReason: String?
      XCTAssertThrowsError(try InputParser.parse(content: "# heading\r\n\r\n" + line), line) { error in
        guard case ParserError.invalidField(3, field, let reason) = error else {
          return XCTFail("Wrong parser error for \(line): \(error)")
        }
        parserReason = reason
      }
      XCTAssertThrowsError(try CGTEngine.calculate(inputData: [row]), line) { error in
        guard case CalculationInputError.invalidValue(_, _, _, let name, let message) = error else {
          return XCTFail("Wrong validation error for \(line): \(error)")
        }
        XCTAssertEqual(name, field == "total cost" ? "explicit total cost" : field)
        XCTAssertEqual(message, parserReason)
      }
    }
  }

  func testZeroQuantityIsRejectedBeforeCalculatingASpouseUnitPrice() {
    XCTAssertThrowsError(try InputParser.parse(content: "SPOUSEIN 01/01/2020 A 0 TOTALCOST 10")) { error in
      guard case ParserError.invalidField(1, "quantity", "must be greater than zero") = error else {
        return XCTFail("Unexpected parser error \(error)")
      }
    }
  }
}
