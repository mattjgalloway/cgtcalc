@testable import CGTCalcCore
import Foundation
import XCTest

final class BedAndBreakfastMatcherTests: XCTestCase {
  func testIdentificationWindowRejectsNonfiniteDates() throws {
    let window = try IdentificationWindow(startingOn: TestSupport.date("01/06/2024"))
    for interval in [TimeInterval.nan, .infinity, -.infinity] {
      let date = Date(timeIntervalSinceReferenceDate: interval)
      XCTAssertFalse(window.contains(date))
      XCTAssertThrowsError(try IdentificationWindow(startingOn: date)) {
        XCTAssertTrue($0 is ArithmeticRangeError)
      }
    }
  }

  func testUnrepresentableConversionsCannotSilentlyFallBackToThePool() {
    let tiny = Decimal(sign: .plus, exponent: -70, significand: 1)
    let date = TestSupport.date("02/06/2024")
    // Inverse conversion can lose the repurchase, forward conversion can lose the sale.
    for (sold, bought, old, new) in [(Decimal(1), tiny, tiny, Decimal(1)), (tiny, 1, 1, tiny)] {
      let sale = TestSupport.sell("01/06/2024", "F", sold, 1, 0)
      let buy = TestSupport.buy("03/06/2024", "F", bought, 1, 0)
      let event = AssetEvent(date: date, asset: "F", oldUnits: old, newUnits: new)
      XCTAssertThrowsError(try BedAndBreakfastMatcher.findMatches(
        for: sale, from: [buy], usedByDay: [:], sortedEvents: [event], allOutbounds: [sale]))
      {
        XCTAssertTrue($0 is ArithmeticRangeError)
      }
    }
  }

  func testTracksCapitalReturnAllocatedToMatchedRebuy() throws {
    let sell = TestSupport.sell("01/06/2020", "TEST", 50, 20, 0)
    let buy = TestSupport.buy("10/06/2020", "TEST", 50, 12, 0)
    let event = TestSupport.capReturn("15/06/2020", "TEST", 100, 100)
    let laterSell = TestSupport.sell("20/06/2020", "TEST", 50, 25, 0)
    var allocatedCapitalReturns: [UUID: CapitalReturnAllocation] = [:]

    _ = try BedAndBreakfastMatcher.findMatches(
      for: sell,
      from: [buy],
      usedByDay: [:],
      sortedEvents: [event],
      allOutbounds: [sell, laterSell],
      allocatedCapitalReturns: &allocatedCapitalReturns)

    XCTAssertEqual(allocatedCapitalReturns[event.id]?.attributedValue, 50)
    XCTAssertEqual(allocatedCapitalReturns[event.id]?.matchedCostReduction, 50)
  }

  func testMatchesSameDayBuyFirst() throws {
    let sell = TestSupport.sell("01/06/2019", "TEST", 50, 12, 0)
    let sameDayBuy = TestSupport.buy("01/06/2019", "TEST", 50, 10, 0)

    let (matches, quantityUsed) = try BedAndBreakfastMatcher.findMatches(
      for: sell,
      from: [sameDayBuy],
      usedByDay: [:],
      sortedEvents: [],
      allOutbounds: [sell])

    XCTAssertEqual(matches.count, 1)
    XCTAssertEqual(quantityUsed, 50)
    XCTAssertEqual(matches[0].buyTransaction.id, sameDayBuy.id)
    XCTAssertEqual(matches[0].quantity, 50)
    XCTAssertEqual(matches[0].cost, 500)
  }

  func testMatchesBuyWithin30DayWindow() throws {
    let sell = TestSupport.sell("01/06/2019", "TEST", 50, 12, 0)
    let rebuy = TestSupport.buy("08/06/2019", "TEST", 50, 11, 0)

    let (matches, quantityUsed) = try BedAndBreakfastMatcher.findMatches(
      for: sell,
      from: [rebuy],
      usedByDay: [:],
      sortedEvents: [],
      allOutbounds: [sell])

    XCTAssertEqual(matches.count, 1)
    XCTAssertEqual(quantityUsed, 50)
    XCTAssertEqual(matches[0].buyTransaction.id, rebuy.id)
    XCTAssertEqual(matches[0].cost, 550)
  }

  func testDoesNotMatchBuyOutside30DayWindow() throws {
    let sell = TestSupport.sell("01/06/2019", "TEST", 50, 12, 0)
    let rebuy = TestSupport.buy("06/07/2019", "TEST", 50, 11, 0)

    let (matches, quantityUsed) = try BedAndBreakfastMatcher.findMatches(
      for: sell,
      from: [rebuy],
      usedByDay: [:],
      sortedEvents: [],
      allOutbounds: [sell])

    XCTAssertTrue(matches.isEmpty)
    XCTAssertEqual(quantityUsed, 0)
  }

  func testAdjustsRebuyQuantityAcrossSplit() throws {
    let sellDate = TestSupport.date("01/06/2019")
    let rebuy = TestSupport.buy("10/06/2019", "TEST", 200, 5, 0)
    let split = try AssetEvent(type: .split, date: TestSupport.date("05/06/2019"), asset: "TEST", multiplier: 2)

    let adjustedQuantity = BedAndBreakfastMatcher.converted(
      UnitBalance(rebuy.quantity), from: rebuy.date, to: sellDate,
      sortedEvents: [split])

    XCTAssertEqual(adjustedQuantity.value, 100)
  }

  func testOnlyEqualisationOffsetsMatchedCost() throws {
    let sell = TestSupport.sell("05/11/2019", "TEST", 20, 20, 0)
    let rebuy = TestSupport.buy("10/11/2019", "TEST", 20, 19, 2)
    let events = [
      TestSupport.dividend("30/11/2019", "TEST", 20, 110.93),
      TestSupport.capReturn("30/11/2019", "TEST", 20, 95.12)
    ]

    let (matches, quantityUsed) = try BedAndBreakfastMatcher.findMatches(
      for: sell,
      from: [rebuy],
      usedByDay: [:],
      sortedEvents: events,
      allOutbounds: [sell])

    XCTAssertEqual(matches.count, 1)
    XCTAssertEqual(quantityUsed, 20)
    XCTAssertEqual(matches[0].eventAdjustment, -95.12, accuracy: 0.00001)
    XCTAssertEqual(matches[0].cost, 286.88, accuracy: 0.00001)
  }

  func testUsesEventAmountWhenAllocatingPostBuyEventOffset() throws {
    let sell = TestSupport.sell("05/11/2019", "TEST", 20, 20, 0)
    let rebuy = TestSupport.buy("10/11/2019", "TEST", 20, 19, 2)
    let events = [
      TestSupport.capReturn("30/11/2019", "TEST", 40, 100)
    ]

    let (matches, quantityUsed) = try BedAndBreakfastMatcher.findMatches(
      for: sell,
      from: [rebuy],
      usedByDay: [:],
      sortedEvents: events,
      allOutbounds: [sell])

    XCTAssertEqual(quantityUsed, 20)
    XCTAssertEqual(matches.count, 1)
    XCTAssertEqual(matches[0].eventAdjustment, -50, accuracy: 0.00001)
    XCTAssertEqual(matches[0].cost, 332, accuracy: 0.00001)
  }

  func testEventAdjustmentScalesMatchedQuantityAcrossSplitBeforeCapitalReturn() throws {
    let buy = TestSupport.buy("10/06/2020", "TEST", 100, 10, 0)
    let events: [AssetEvent] = try [
      AssetEvent(type: .split, date: TestSupport.date("20/06/2020"), asset: "TEST", multiplier: 2),
      TestSupport.capReturn("30/06/2020", "TEST", 200, 100)
    ]

    let sale = TestSupport.sell("01/06/2020", "TEST", 100, 12, 0)
    let (matches, _) = try BedAndBreakfastMatcher.findMatches(
      for: sale, from: [buy], usedByDay: [:], sortedEvents: events, allOutbounds: [sale])
    XCTAssertEqual(matches.map(\.eventAdjustment), [-100])
  }

  func testEventAdjustmentScalesMatchedQuantityAcrossUnsplitBeforeCapitalReturn() throws {
    let buy = TestSupport.buy("10/06/2020", "TEST", 100, 10, 0)
    let events: [AssetEvent] = try [
      AssetEvent(type: .unsplit, date: TestSupport.date("20/06/2020"), asset: "TEST", multiplier: 2),
      TestSupport.capReturn("30/06/2020", "TEST", 50, 100)
    ]

    let sale = TestSupport.sell("01/06/2020", "TEST", 50, 12, 0)
    let (matches, _) = try BedAndBreakfastMatcher.findMatches(
      for: sale, from: [buy], usedByDay: [:], sortedEvents: events, allOutbounds: [sale])
    XCTAssertEqual(matches.map(\.eventAdjustment), [-50])
  }

  func testAllowsPartialReuseOfSingleRebuyAcrossMultipleEarlierSells() throws {
    let firstSell = TestSupport.sell("29/07/2016", "NASDAQ:META", 106, 94.71, 6.99)
    let secondSell = TestSupport.sell("10/08/2016", "NASDAQ:META", 1, 95.00, 0)
    let rebuy = TestSupport.buy("15/08/2016", "NASDAQ:META", 107, 96.28, 0)

    let (firstMatches, firstQuantityUsed) = try BedAndBreakfastMatcher.findMatches(
      for: firstSell,
      from: [rebuy],
      usedByDay: [:],
      sortedEvents: [],
      allOutbounds: [firstSell, secondSell])

    XCTAssertEqual(firstQuantityUsed, 106)
    XCTAssertEqual(firstMatches.count, 1)
    XCTAssertEqual(firstMatches[0].buyDateQuantity, 106)

    let (secondMatches, secondQuantityUsed) = try BedAndBreakfastMatcher.findMatches(
      for: secondSell,
      from: [rebuy],
      usedByDay: [rebuy.date: .init(units: UnitBalance(firstMatches[0].buyDateQuantity), cost: firstMatches[0].cost)],
      sortedEvents: [],
      allOutbounds: [firstSell, secondSell])

    XCTAssertEqual(secondQuantityUsed, 1)
    XCTAssertEqual(secondMatches.count, 1)
    XCTAssertEqual(secondMatches[0].buyDateQuantity, 1)
  }

  func testAggregatesSameDayBuysForPartialMatchCosting() throws {
    let sell = TestSupport.sell("01/01/2020", "TEST", 10, 100, 0)
    let cheapBuy = TestSupport.buy("01/01/2020", "TEST", 10, 1, 100, sourceOrder: 0)
    let expensiveBuy = TestSupport.buy("01/01/2020", "TEST", 10, 100, 0, sourceOrder: 1)

    let (matches, quantityUsed) = try BedAndBreakfastMatcher.findMatches(
      for: sell,
      from: [cheapBuy, expensiveBuy],
      usedByDay: [:],
      sortedEvents: [],
      allOutbounds: [sell])

    XCTAssertEqual(quantityUsed, 10, accuracy: 0.00001)
    XCTAssertEqual(matches.count, 2)
    XCTAssertEqual(matches.reduce(Decimal(0)) { $0 + $1.quantity }, 10, accuracy: 0.00001)
    XCTAssertEqual(matches.reduce(Decimal(0)) { $0 + $1.cost }, 555, accuracy: 0.00001)
    XCTAssertEqual(matches[0].quantity, 5, accuracy: 0.00001)
    XCTAssertEqual(matches[1].quantity, 5, accuracy: 0.00001)
  }

  func testReservesFutureBuyDayForItsOwnSameDayDisposalBeforeEarlier30DayMatching() throws {
    let earlySell = TestSupport.sell("16/12/2013", "BTC", 30, 10, 0)
    let sameDayBuyForEarlySell = TestSupport.buy("16/12/2013", "BTC", 10, 8, 0)
    let buyOnFutureSellDay = TestSupport.buy("18/12/2013", "BTC", 25, 9, 0)
    let futureSell = TestSupport.sell("18/12/2013", "BTC", 20, 11, 0)

    let (matches, quantityUsed) = try BedAndBreakfastMatcher.findMatches(
      for: earlySell,
      from: [sameDayBuyForEarlySell, buyOnFutureSellDay],
      usedByDay: [:],
      sortedEvents: [],
      allOutbounds: [earlySell, futureSell])

    XCTAssertEqual(quantityUsed, 15, accuracy: 0.00001)
    XCTAssertEqual(matches.count, 2)
    XCTAssertEqual(matches[0].buyTransaction.id, sameDayBuyForEarlySell.id)
    XCTAssertEqual(matches[0].buyDateQuantity, 10, accuracy: 0.00001)
    XCTAssertEqual(matches[1].buyTransaction.id, buyOnFutureSellDay.id)
    XCTAssertEqual(matches[1].buyDateQuantity, 5, accuracy: 0.00001)
  }

  func testReservesFutureDayBuysProRataAcrossMultipleLots() throws {
    let earlySell = TestSupport.sell("10/01/2020", "TEST", 40, 10, 0)
    let futureDayBuyA = TestSupport.buy("20/01/2020", "TEST", 30, 2, 0, sourceOrder: 0)
    let futureDayBuyB = TestSupport.buy("20/01/2020", "TEST", 70, 4, 0, sourceOrder: 1)
    let futureSell = TestSupport.sell("20/01/2020", "TEST", 60, 11, 0)

    let (matches, quantityUsed) = try BedAndBreakfastMatcher.findMatches(
      for: earlySell,
      from: [futureDayBuyA, futureDayBuyB],
      usedByDay: [:],
      sortedEvents: [],
      allOutbounds: [earlySell, futureSell])

    XCTAssertEqual(quantityUsed, 40, accuracy: 0.00001)
    XCTAssertEqual(matches.count, 2)
    XCTAssertEqual(matches[0].buyTransaction.id, futureDayBuyA.id)
    XCTAssertEqual(matches[0].buyDateQuantity, 12, accuracy: 0.00001)
    XCTAssertEqual(matches[0].cost, 24, accuracy: 0.00001)
    XCTAssertEqual(matches[1].buyTransaction.id, futureDayBuyB.id)
    XCTAssertEqual(matches[1].buyDateQuantity, 28, accuracy: 0.00001)
    XCTAssertEqual(matches[1].cost, 112, accuracy: 0.00001)
  }

  func testAdjustedQuantityIgnoresNonRestructureEvents() {
    let sellDate = TestSupport.date("01/06/2019")
    let rebuy = TestSupport.buy("10/06/2019", "TEST", 200, 5, 0)
    let events = [
      TestSupport.capReturn("05/06/2019", "TEST", 200, 10),
      TestSupport.dividend("06/06/2019", "TEST", 200, 10)
    ]

    let adjustedQuantity = BedAndBreakfastMatcher.converted(
      UnitBalance(rebuy.quantity), from: rebuy.date, to: sellDate,
      sortedEvents: events)

    XCTAssertEqual(adjustedQuantity.value, 200)
  }

  func testAdjustedQuantityAcrossRestructRatio() {
    let sellDate = TestSupport.date("01/06/2019")
    let rebuy = TestSupport.buy("10/06/2019", "TEST", 70, 5, 0)
    let restruct = AssetEvent(
      date: TestSupport.date("05/06/2019"),
      asset: "TEST",
      oldUnits: 3,
      newUnits: 7)

    let adjustedQuantity = BedAndBreakfastMatcher.converted(
      UnitBalance(rebuy.quantity), from: rebuy.date, to: sellDate,
      sortedEvents: [restruct])

    XCTAssertEqual(adjustedQuantity.value, 30, accuracy: 0.00001)
  }

  func testEventAdjustmentExcludesEventsAfterEndDate() throws {
    let buy = TestSupport.buy("01/06/2019", "TEST", 100, 10, 0)
    let sale = TestSupport.sell("30/05/2019", "TEST", 100, 12, 0)
    let later = TestSupport.sell("15/06/2019", "TEST", 10, 10, 0)
    let event = TestSupport.capReturn("20/06/2019", "TEST", 100, 10)
    var allocated: [UUID: CapitalReturnAllocation] = [:]
    let (matches, _) = try BedAndBreakfastMatcher.findMatches(
      for: sale, from: [buy], usedByDay: [:], sortedEvents: [event],
      allOutbounds: [sale, later], allocatedCapitalReturns: &allocated)
    XCTAssertEqual(matches.map(\.eventAdjustment), [0])
    XCTAssertTrue(allocated.isEmpty)
  }

  func testSameDayBuyOrderingUsesTimestampBeforeSourceOrder() throws {
    let sell = TestSupport.sell("01/06/2019", "TEST", 100, 12, 0)
    let dayStart = TestSupport.date("01/06/2019")
    let earlierTime = dayStart
    let laterTime = try XCTUnwrap(UTC.calendar.date(byAdding: .hour, value: 1, to: dayStart))

    let buyLater = Transaction(
      sourceOrder: 0,
      type: .buy,
      date: laterTime,
      asset: "TEST",
      quantity: 50,
      price: 10,
      expenses: 0)
    let buyEarlier = Transaction(
      sourceOrder: 1,
      type: .buy,
      date: earlierTime,
      asset: "TEST",
      quantity: 50,
      price: 10,
      expenses: 0)

    let (matches, quantityUsed) = try BedAndBreakfastMatcher.findMatches(
      for: sell,
      from: [buyLater, buyEarlier],
      usedByDay: [:],
      sortedEvents: [],
      allOutbounds: [sell])

    XCTAssertEqual(quantityUsed, 100, accuracy: 0.00001)
    XCTAssertEqual(matches.count, 2)
    XCTAssertEqual(matches[0].buyTransaction.id, buyEarlier.id)
    XCTAssertEqual(matches[1].buyTransaction.id, buyLater.id)
  }
}

private extension BedAndBreakfastMatcher {
  static func findMatches(for sell: Transaction, from buys: [Transaction], usedByDay: [Date: AcquisitionDay.Debit],
                          sortedEvents: [AssetEvent],
                          allOutbounds: [Transaction]) throws -> ([BedAndBreakfastMatch], Decimal)
  {
    var allocated: [UUID: CapitalReturnAllocation] = [:]
    return try self.findMatches(for: sell, from: buys, usedByDay: usedByDay, sortedEvents: sortedEvents,
                                allOutbounds: allOutbounds, allocatedCapitalReturns: &allocated)
  }

  static func findMatches(
    for sell: Transaction,
    from buys: [Transaction],
    usedByDay: [Date: AcquisitionDay.Debit],
    sortedEvents: [AssetEvent],
    allOutbounds: [Transaction],
    allocatedCapitalReturns: inout [UUID: CapitalReturnAllocation]) throws -> ([BedAndBreakfastMatch], Decimal)
  {
    let schedule = AssetSchedule(
      buys: buys.filter { $0.asset == sell.asset },
      outbounds: allOutbounds,
      events: sortedEvents)
    var used = usedByDay
    let result = try self.findMatches(
      in: IdentificationWindow(startingOn: sell.date),
      quantity: sell.quantity,
      schedule: schedule,
      usedByDay: &used,
      allocatedCapitalReturns: &allocatedCapitalReturns,
      distributions: DistributionPlan())
    return (result.matches, sell.quantity - result.remaining.value)
  }
}
