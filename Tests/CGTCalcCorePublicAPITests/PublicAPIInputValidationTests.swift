import CGTCalcCore
import Foundation
import XCTest

final class PublicAPIInputValidationTests: XCTestCase {
  private let date = try! DateParser.parse("01/01/2020")

  func testRejectsInvalidTransactionValues() {
    let invalidTransactions = [
      Transaction(type: .buy, date: self.date, asset: "TEST", quantity: 0, price: 1, expenses: 0),
      Transaction(type: .buy, date: self.date, asset: "TEST", quantity: -1, price: 1, expenses: 0),
      Transaction(type: .buy, date: self.date, asset: "TEST", quantity: 1, price: -1, expenses: 0),
      Transaction(type: .buy, date: self.date, asset: "TEST", quantity: 1, price: 1, expenses: -1),
      Transaction(
        type: .spouseIn,
        date: self.date,
        asset: "TEST",
        quantity: 1,
        price: 0,
        expenses: 0,
        explicitTotalCost: -1),
      Transaction(
        type: .sell,
        date: self.date,
        asset: "TEST",
        quantity: 1,
        price: 0,
        expenses: 0,
        explicitTotalValue: -1),
      Transaction(type: .buy, date: self.date, asset: "", quantity: 1, price: 1, expenses: 0),
      Transaction(type: .buy, date: self.date, asset: "   ", quantity: 1, price: 1, expenses: 0)
    ]

    for transaction in invalidTransactions {
      self.assertInvalid(transactions: [transaction], assetEvents: [])
    }
  }

  func testRejectsInvalidDistributionValues() {
    let invalidEvents = [
      AssetEvent(date: self.date, asset: "TEST", kind: .dividend(amount: 0, value: 1)),
      AssetEvent(date: self.date, asset: "TEST", kind: .capitalReturn(amount: -1, value: 1)),
      AssetEvent(date: self.date, asset: "TEST", kind: .dividend(amount: 1, value: -1)),
      AssetEvent(date: self.date, asset: "", kind: .dividend(amount: 1, value: 0))
    ]

    for event in invalidEvents {
      self.assertInvalid(transactions: [], assetEvents: [event])
    }
  }

  func testRejectsInvalidRestructureValues() {
    let invalidEvents = [
      AssetEvent(date: self.date, asset: "TEST", kind: .split(multiplier: 0)),
      AssetEvent(date: self.date, asset: "TEST", kind: .unsplit(multiplier: -1)),
      AssetEvent(date: self.date, asset: "TEST", kind: .restruct(oldUnits: 0, newUnits: 1)),
      AssetEvent(date: self.date, asset: "TEST", kind: .restruct(oldUnits: 1, newUnits: -1))
    ]

    for event in invalidEvents {
      self.assertInvalid(transactions: [], assetEvents: [event])
    }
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

  private func assertInvalid(transactions: [Transaction], assetEvents: [AssetEvent]) {
    XCTAssertThrowsError(try CGTEngine.calculate(transactions: transactions, assetEvents: assetEvents)) { error in
      guard error is CalculationInputError else {
        return XCTFail("Unexpected error: \(error)")
      }
    }
  }

  func testDuplicateLedgerIDsAreRejectedBeforeMatching() {
    let buy = Transaction(type: .buy, date: self.date, asset: "A", quantity: 10, price: 5, expenses: 0)
    let out = Transaction(type: .spouseOut, date: self.date, asset: "A", quantity: 1, price: 0, expenses: 0)
    let event = AssetEvent(date: self.date, asset: "A", kind: .split(multiplier: 2))
    self.assertInvalid(transactions: [buy, buy], assetEvents: [])
    self.assertInvalid(transactions: [buy, out, out], assetEvents: [])
    self.assertInvalid(transactions: [], assetEvents: [event, event])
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
    XCTAssertThrowsError(try CGTEngine.calculate(transactions: [buy, other], assetEvents: []))
    XCTAssertThrowsError(try CGTEngine.calculate(transactions: [], assetEvents: [split, second]))
    XCTAssertNoThrow(try CGTEngine.calculate(transactions: [buy], assetEvents: [second]))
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
      XCTAssertThrowsError(try CGTEngine.calculate(transactions: [good], assetEvents: [split]))
    }
  }

  func testTransferAssetIdentifiersMustRoundTripAsOneToken() throws {
    for asset in ["Two Words", " A", "A ", "A\nB", "A\tB"] {
      let row = Transaction(type: .spouseOut, date: self.date, asset: asset, quantity: 1, price: 0, expenses: 0)
      self.assertInvalid(transactions: [row], assetEvents: [])
    }
    let rows = try InputParser.parse(content: "BUY 01/01/2020 LON:A 3 0.11 1\nSPOUSEOUT 02/01/2020 LON:A 1")
    let result = try CGTEngine.calculate(inputData: rows)
    let prefix = "Recipient input: "
    let report = TextReportFormatter().format(result)
    let line = try XCTUnwrap(report.split(separator: "\n").first { $0.hasPrefix(prefix) })
    let recipient = try CGTEngine.calculate(inputData: InputParser.parse(content: String(line.dropFirst(prefix.count))))
    XCTAssertEqual(recipient.holdings["LON:A"]?.costBasis, result.spouseTransfersOut.first?.costBasis)
  }
}
