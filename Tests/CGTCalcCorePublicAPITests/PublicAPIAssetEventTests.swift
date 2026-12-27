import CGTCalcCore
import Foundation
import XCTest

final class PublicAPIAssetEventTests: XCTestCase {
  private func date(_ value: String) throws -> Date {
    try DateParser.parse(value)
  }

  func testPeriodEndRateAndResolvedIncomeFromPublicAPI() throws {
    let trade = try Transaction(
      type: .buy,
      date: self.date("01/01/2024"),
      asset: "F",
      quantity: 8,
      price: 2,
      expenses: 0)
    let day = try self.date("31/12/2024")
    let event = AssetEvent(date: day, asset: "F", kind: .eri(perUnit: Decimal(1) / 8))
    let result = try CGTEngine.calculate(transactions: [trade], assetEvents: [event])
    let item = try XCTUnwrap(result.eriAdjustments[event.id])
    XCTAssertEqual(item.eligibleUnits, 8)
    XCTAssertEqual(item.amount, 1)
    XCTAssertEqual(item.distributionDate, try self.date("30/06/2025"))
    XCTAssertEqual(result.holdings["F"]?.costBasis, 17)
    XCTAssertEqual(result.groupedAssetEvents.first?.id, event.id)
    XCTAssertEqual(AssetEventType(rawValue: "ERI"), .eri)
    for rate in [Decimal.nan, -1] {
      let invalid = AssetEvent(date: day, asset: "F", kind: .eri(perUnit: rate))
      XCTAssertThrowsError(try CGTEngine.calculate(transactions: [trade], assetEvents: [invalid])) { error in
        guard case CalculationInputError.invalidValue("ERI", "F", _, "ERI per unit", _) = error else {
          return XCTFail("Unexpected ERI rate error: \(error)")
        }
      }
    }
    let duplicate = AssetEvent(date: day.addingTimeInterval(60), asset: "F", kind: .eri(perUnit: 2))
    XCTAssertThrowsError(try CGTEngine.calculate(transactions: [trade], assetEvents: [event, duplicate])) { error in
      guard case CalculationInputError.invalidValue("ERI", "F", let date, "reporting period end", _) = error else {
        return XCTFail("Unexpected duplicate ERI error: \(error)")
      }
      XCTAssertEqual(date, duplicate.date)
    }
  }

  func testCanConstructAndInspectAssetEventsFromPublicAPI() throws {
    let split = try AssetEvent(
      type: .split,
      date: self.date("01/03/2020"),
      asset: "TEST",
      multiplier: 2)
    switch split.kind {
    case .split(let multiplier):
      XCTAssertEqual(multiplier, 2)
    default:
      XCTFail("Expected split event")
    }

    let dividend = try AssetEvent(
      type: .dividend,
      date: self.date("01/04/2020"),
      asset: "TEST",
      distributionAmount: 100,
      distributionValue: 25)
    switch dividend.kind {
    case .dividend(let amount, let value):
      XCTAssertEqual(amount, 100)
      XCTAssertEqual(value, 25)
    default:
      XCTFail("Expected dividend event")
    }
  }

  func testSmallerCapitalReturnSuggestsCheckingForAMissingDistribution() throws {
    let purchases = try [
      Transaction(type: .buy, date: self.date("01/01/2024"), asset: "INC", quantity: 100, price: 10, expenses: 0),
      Transaction(type: .buy, date: self.date("01/04/2024"), asset: "INC", quantity: 20, price: 12, expenses: 0)
    ]
    let june = try self.date("01/06/2024")
    let voucher = AssetEvent(date: june, asset: "INC", kind: .capitalReturn(amount: 20, value: 5))
    XCTAssertThrowsError(try CGTEngine.calculate(transactions: purchases, assetEvents: [voucher])) { error in
      guard case CalculationError.invalidAssetEventAmount("INC", let date, .capitalReturn,
                                                          let expected, let actual) = error
      else {
        return XCTFail("Expected a capital return quantity error")
      }
      XCTAssertEqual(date, june)
      XCTAssertEqual(expected, 120)
      XCTAssertEqual(actual, 20)
      XCTAssertTrue(error.localizedDescription.contains("earlier distribution"))
      XCTAssertTrue(error.localizedDescription.contains("income-only"))
    }

    let march = try AssetEvent(date: self.date("01/03/2024"), asset: "INC", kind: .dividend(amount: 100, value: 0))
    let result = try CGTEngine.calculate(transactions: purchases, assetEvents: [march, voucher])
    XCTAssertEqual(result.holdings["INC"]?.quantity, 120)
    XCTAssertEqual(result.holdings["INC"]?.costBasis, 1235)
  }

  func testOtherQuantityMismatchesDoNotSuggestAMissingPeriod() throws {
    let day = try self.date("01/06/2024")
    for (type, amount) in [(AssetEventType.capitalReturn, 121), (.dividend, 20)] {
      let error = CalculationError.invalidAssetEventAmount(asset: "INC", date: day, type: type,
                                                           expected: 120, actual: Decimal(amount))
      XCTAssertEqual(error.localizedDescription,
                     "Invalid \(type.rawValue) amount for INC on 01/06/2024: expected 120, got \(amount)")
    }
  }

  func testCanUseCoreEngineWithoutInputParser() throws {
    let transactions = try [
      Transaction(
        type: .buy,
        date: self.date("01/01/2020"),
        asset: "TEST",
        quantity: 100,
        price: 10,
        expenses: 0),
      Transaction(
        type: .sell,
        date: self.date("01/06/2020"),
        asset: "TEST",
        quantity: 100,
        price: 12,
        expenses: 0)
    ]
    let assetEvents = try [
      AssetEvent(
        type: .capitalReturn,
        date: self.date("01/03/2020"),
        asset: "TEST",
        distributionAmount: 100,
        distributionValue: 50)
    ]

    let result = try CGTEngine.calculate(transactions: transactions, assetEvents: assetEvents)
    XCTAssertEqual(result.taxYearSummaries.count, 1)
    XCTAssertEqual(result.assetEvents.count, 1)
    switch try XCTUnwrap(result.assetEvents.first).kind {
    case .capitalReturn(let amount, let value):
      XCTAssertEqual(amount, 100)
      XCTAssertEqual(value, 50)
    default:
      XCTFail("Expected capital return event")
    }
  }

  func testPublicTransactionPreservesExplicitSpouseTransferTotalCost() throws {
    let transaction = try Transaction(
      type: .spouseIn,
      date: self.date("01/06/2020"),
      asset: "TEST",
      quantity: 3,
      price: 0,
      expenses: 0,
      explicitTotalCost: 10)

    XCTAssertEqual(transaction.explicitTotalCost, 10)
    XCTAssertEqual(transaction.totalCost, 10)
  }

  func testConvenienceInitializersThrowForMismatchedType() throws {
    XCTAssertThrowsError(try AssetEvent(
      type: .dividend,
      date: self.date("01/03/2020"),
      asset: "TEST",
      multiplier: 2))
    { error in
      guard case AssetEvent.InitializationError.invalidRestructureType(let type) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(type, .dividend)
      XCTAssertEqual(error.localizedDescription,
                     "Invalid restructure initializer type: DIVIDEND. Expected SPLIT or UNSPLIT.")
    }

    XCTAssertThrowsError(try AssetEvent(
      type: .split,
      date: self.date("01/03/2020"),
      asset: "TEST",
      distributionAmount: 100,
      distributionValue: 50))
    { error in
      guard case AssetEvent.InitializationError.invalidDistributionType(let type) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(type, .split)
      XCTAssertEqual(error.localizedDescription,
                     "Invalid distribution initializer type: SPLIT. Expected CAPRETURN or DIVIDEND.")
    }
  }

  func testRemainingPoolEntriesUseTheClosingAverageCost() throws {
    let trades = """
    BUY 01/01/2024 A 100 10 0
    SELL 01/03/2024 A 25 12 0
    """
    let partial = try CGTEngine.calculate(inputData: InputParser.parse(content: trades))
    let entry = try XCTUnwrap(partial.holdings["A"]?.pool.first)
    XCTAssertEqual(entry.quantity, 75)
    XCTAssertEqual(entry.cost, 750)
    XCTAssertEqual(entry.unitCost, 10)

    let input = try InputParser.parse(content: trades + "\n" + """
    BUY 01/05/2024 A 25 18 0
    DIVIDEND 01/07/2024 A 100 100
    """)
    let result = try CGTEngine.calculate(inputData: input)
    let holding = try XCTUnwrap(result.holdings["A"])
    XCTAssertEqual(holding.pool.map(\.cost), [975, 325])
    XCTAssertEqual(holding.pool.reduce(0) { $0 + $1.cost }, holding.costBasis)
    XCTAssertTrue(holding.pool.allSatisfy { $0.poolQuantity == 100 && $0.poolCost == 1300 })
    XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.section104Matches.first?.poolCost, 1000)
  }

  func testAuthoritativeTotalsDriveSaleAndAcquisitionWorkings() throws {
    let day = try self.date("01/06/2020")
    let recipient = Transaction(
      type: .spouseIn,
      date: day,
      asset: "A",
      quantity: 5,
      price: 0,
      expenses: 0,
      explicitTotalCost: 10)
    let sell = Transaction(
      type: .sell,
      date: day,
      asset: "A",
      quantity: 5,
      price: 9,
      expenses: 0,
      explicitTotalValue: 50)
    let direct = try CGTEngine.calculate(transactions: [recipient, sell], assetEvents: [])
    let parsed = try CGTEngine
      .calculate(inputData: InputParser
        .parse(content: "SPOUSEIN 01/06/2020 A 5 TOTALCOST 10\nSELL 01/06/2020 A 5 10 0"))
    let text = TextReportFormatter()
    XCTAssertEqual(text.format(direct), text.format(parsed))
    XCTAssertTrue(text.format(direct).contains("(5 * 10 - 0) - ( (5 * 2 + 0) ) = 40"))
    let buy = Transaction(
      type: .buy,
      date: day,
      asset: "A",
      quantity: 10,
      price: 0,
      expenses: 1,
      explicitTotalValue: 30)
    let partial = try CGTEngine.calculate(transactions: [buy, sell], assetEvents: [])
    XCTAssertTrue(text.format(partial).contains("(5 * 3 + 0.5) ) = 34.5"))
  }

  func testGroupedTradesAndDistributionsRetainOriginalIDs() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2020 A 10 1 0
    DIVIDEND 02/01/2020 A 6 1
    CAPRETURN 02/01/2020 A 10 1
    DIVIDEND 02/01/2020 A 4 1
    SELL 01/02/2020 A 1 2 0
    SPOUSEOUT 01/02/2020 A 1
    SELL 01/02/2020 A 2 3 0
    SPOUSEOUT 01/02/2020 A 1
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    var transactions: [Transaction] = []
    var events: [AssetEvent] = []
    for row in rows {
      switch row {
      case .transaction(let trade): transactions.append(trade)
      case .assetEvent(let event): events.append(event)
      }
    }
    XCTAssertEqual(result.transactions.map(\.id), transactions.map(\.id))
    XCTAssertEqual(result.assetEvents.map(\.id), events.map(\.id))
    guard transactions.count == 5, events.count == 3 else {
      return XCTFail("Expected five trades and three events, got \(transactions.count) and \(events.count)")
    }
    let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
    XCTAssertEqual(sale.sellTransaction.sourceIDs, [transactions[1].id, transactions[3].id])
    XCTAssertEqual(result.spouseTransfersOut.map(\.transaction.id), [transactions[2].id, transactions[4].id])
    XCTAssertEqual(result.groupedAssetEvents.map(\.sourceIDs), [[events[0].id, events[2].id], [events[1].id]])
    XCTAssertEqual(sale.rawProceeds, 8)

    // Passing already grouped rows through preparation must preserve the original identities.
    let replay = try CGTEngine.calculate(
      transactions: [transactions[0], sale.sellTransaction, transactions[2], transactions[4]],
      assetEvents: result.groupedAssetEvents)
    XCTAssertEqual(replay.groupedAssetEvents.map(\.sourceIDs), result.groupedAssetEvents.map(\.sourceIDs))
    let repeated = try XCTUnwrap(replay.taxYearSummaries.first?.disposals.first)
    XCTAssertEqual(repeated.sellTransaction.sourceIDs, sale.sellTransaction.sourceIDs)
    XCTAssertEqual(repeated.rawProceeds, sale.rawProceeds)
  }
}
