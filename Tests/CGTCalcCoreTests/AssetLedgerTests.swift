@testable import CGTCalcCore
import XCTest

final class AssetLedgerTests: XCTestCase {
  func testScheduleReusesOneOrderedDayForMatchingAndReplay() throws {
    let first = TestSupport.buy("01/03/2019", "TEST", 100, 10, 0, sourceOrder: 2)
    let second = TestSupport.buy("01/03/2019", "TEST", 100, 12, 0, sourceOrder: 1)
    let income = AssetEvent(sourceOrder: 0, date: first.date, asset: "TEST", kind: .eri(perUnit: 1))
    let schedule = AssetSchedule(buys: [first, second], outbounds: [], events: [income])
    XCTAssertEqual(schedule.actions.count, 2)
    guard case .purchase(let purchase) = schedule.actions.first,
          case .event(let event) = schedule.actions.last else { return XCTFail("Expected purchase then income") }
    XCTAssertEqual(purchase.day.buys.map(\.id), [second.id, first.id])
    XCTAssertEqual(purchase.day.pricing.cost, 2200)
    XCTAssertEqual(event.id, income.id)
    var ledger = AssetLedger(schedule: schedule, distributions: DistributionPlan())
    let closing = try ledger.finish()
    XCTAssertEqual(closing.adjustments[income.id]?.amount, 200)
    XCTAssertEqual(closing.holding.costBasis, 2400)
  }

  func testScheduleAppliesDividendBeforeReturnWithStableTies() throws {
    let date = TestSupport.date("01/03/2019")
    let firstID = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let secondID = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    let a = AssetEvent(id: secondID, date: date, asset: "TEST", kind: .dividend(amount: 1, value: 10))
    let b = AssetEvent(id: firstID, date: date, asset: "TEST", kind: .dividend(amount: 1, value: 20))
    let capital = TestSupport.capReturn("01/03/2019", "TEST", 2, 1, sourceOrder: 0)
    let schedule = AssetSchedule(buys: [], outbounds: [], events: [capital, a, b])
    XCTAssertEqual(schedule.events.map(\.id), [firstID, secondID, capital.id])
    XCTAssertEqual(schedule.actions.compactMap { action -> UUID? in
      guard case .event(let event) = action else { return nil }
      return event.id
    }, schedule.events.map(\.id))
  }

  func testPositiveDividendCannotDisappearIntoAnEmptyPool() throws {
    for value: Decimal in [100, 0] {
      let dividend = TestSupport.dividend("01/03/2020", "TEST", 100, value)
      let schedule = AssetSchedule(buys: [], outbounds: [], events: [dividend])
      var ledger = AssetLedger(schedule: schedule, distributions: DistributionPlan())
      if value > 0 {
        XCTAssertThrowsError(try ledger.finish()) { error in
          guard case CalculationError.invalidAssetEventAmount("TEST", dividend.date, .dividend, 0, 100) = error else {
            return XCTFail("Expected a dividend on an empty pool, got \(error)")
          }
        }
      } else {
        let holding = try ledger.finish().holding
        XCTAssertEqual(holding.quantity, 0)
        XCTAssertEqual(holding.costBasis, 0)
      }
    }
  }

  func testCapitalReturnRequiresValidatedEntitlement() throws {
    let buy = TestSupport.buy("01/01/2019", "TEST", 100, 10, 0)
    let event = TestSupport.capReturn("01/03/2019", "TEST", 100, 50)
    let schedule = AssetSchedule(buys: [buy], outbounds: [], events: [event])
    var missing = AssetLedger(schedule: schedule, distributions: DistributionPlan())
    XCTAssertThrowsError(try missing.finish()) { error in
      XCTAssertEqual(error as? CapitalReturnAllocation.SettlementError, .missingEntitlement)
    }
    let plan = try AssetEventValidator.plan(transactions: [buy], assetEvents: [event])
    var ledger = AssetLedger(schedule: schedule, distributions: plan)
    let holding = try ledger.finish().holding
    XCTAssertEqual(holding.quantity, 100)
    XCTAssertEqual(holding.costBasis, 950)
    XCTAssertEqual(holding.pool.count, 1)
  }

  func testSameDayAndLaterPurchaseDepositOnlyTheUnmatchedRemainder() throws {
    for (date, units, price, used) in [("15/08/2016", 100, Decimal(10), 40), ("10/08/2016", 107, 96.28, 106)] {
      let buy = TestSupport.buy("15/08/2016", "TEST", Decimal(units), price, 0)
      let sell = TestSupport.sell(date, "TEST", Decimal(used), price, 0)
      let schedule = AssetSchedule(buys: [buy], outbounds: [sell], events: [])
      var ledger = AssetLedger(schedule: schedule, distributions: DistributionPlan())
      let (_, draw) = try ledger.identify(asset: sell.asset, on: sell.date, quantity: sell.quantity)
      XCTAssertEqual(draw.quantity, 0)
      let holding = try ledger.finish().holding
      let remaining = Decimal(units - used)
      XCTAssertEqual(holding.quantity, remaining)
      XCTAssertEqual(holding.costBasis, remaining * price)
      XCTAssertEqual(holding.pool.map(\.quantity), [remaining])
    }
  }
}
