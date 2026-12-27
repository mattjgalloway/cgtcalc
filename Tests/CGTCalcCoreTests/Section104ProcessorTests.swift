@testable import CGTCalcCore
import XCTest

final class Section104ProcessorTests: XCTestCase {
  private var processor = Section104Processor()

  func testPositiveDividendCannotDisappearIntoAnEmptyPool() throws {
    let dividend = TestSupport.dividend("01/03/2020", "TEST", 100, 100)
    XCTAssertThrowsError(try self.processor.applyAssetEvent(dividend, to: Section104Pool()))
    let marker = TestSupport.dividend("01/03/2020", "TEST", 100, 0)
    let holding = try self.processor.applyAssetEvent(marker, to: Section104Pool())
    XCTAssertEqual(holding.quantity, 0)
    XCTAssertEqual(holding.costBasis, 0)
  }

  private let tolerance = QuantityMaths.arithmeticDustTolerance

  func testSellingEntireRepeatingAveragePoolConsumesExactCost() throws {
    let buys = [
      TestSupport.buy("01/01/2020", "TEST", 1, 10, 0),
      TestSupport.buy("02/01/2020", "TEST", 2, 45, 0)
    ]
    let holding = try self.processor.processActions(
      Section104Processor.actions(buys: buys, events: [], after: .distantPast, through: nil),
      into: Section104Pool(),
      usedByDay: [:], allocatedCapitalReturns: [:], groupIICost: [:])

    let draw = Section104Processor.draw(quantityNeeded: UnitBalance(3), holding: holding)
    let remaining = Section104Processor.applying(draw, to: holding)

    XCTAssertEqual(draw.matches.reduce(Decimal(0)) { $0 + $1.cost }, 100)
    XCTAssertEqual(remaining.costBasis, 0)
  }

  func testMakeMatchesReconcilesDifferenceExactlyAtTolerance() throws {
    let holding = try self.makeHolding(quantity: 10, price: 10)
    let draw = Section104Processor.draw(
      quantityNeeded: UnitBalance(10 + self.tolerance),
      holding: holding)

    XCTAssertEqual(draw.matches.reduce(0) { $0 + $1.quantity }, 10 + self.tolerance)
    XCTAssertEqual(draw.matches.reduce(0) { $0 + $1.cost }, holding.costBasis)
  }

  func testMakeMatchesDoesNotReconcileDifferenceBeyondTolerance() throws {
    let beyondTolerance = try XCTUnwrap(Decimal.parse("0.0000000100000001"))
    let holding = try self.makeHolding(quantity: 10, price: 10)
    let draw = Section104Processor.draw(
      quantityNeeded: UnitBalance(10 + beyondTolerance),
      holding: holding)

    XCTAssertEqual(draw.matches.reduce(0) { $0 + $1.quantity }, 10)
  }

  func testMakeMatchesReconcilesPoolSlightlyBelowRequestedQuantity() throws {
    let available = 10 - self.tolerance
    let holding = try self.makeHolding(quantity: available, price: 10)
    let draw = Section104Processor.draw(quantityNeeded: UnitBalance(10), holding: holding)
    let remaining = Section104Processor.applying(draw, to: holding)

    XCTAssertEqual(draw.matches.reduce(0) { $0 + $1.quantity }, 10)
    XCTAssertEqual(draw.matches.reduce(0) { $0 + $1.cost }, holding.costBasis)
    XCTAssertEqual(remaining.quantity, 0)
    XCTAssertEqual(remaining.costBasis, 0)
    XCTAssertTrue(remaining.pool.isEmpty)
  }

  func testMakeMatchesReconcilesPoolSlightlyAboveRequestedQuantity() throws {
    let available = 10 + self.tolerance
    let holding = try self.makeHolding(quantity: available, price: 10)
    let draw = Section104Processor.draw(quantityNeeded: UnitBalance(10), holding: holding)
    let remaining = Section104Processor.applying(draw, to: holding)

    XCTAssertEqual(draw.matches.reduce(0) { $0 + $1.quantity }, 10)
    XCTAssertEqual(draw.matches.reduce(0) { $0 + $1.cost }, holding.costBasis)
    XCTAssertEqual(remaining.quantity, 0)
    XCTAssertEqual(remaining.costBasis, 0)
    XCTAssertTrue(remaining.pool.isEmpty)
  }

  func testMakeMatchesDoesNotMatchToleranceSizedRequestAgainstEmptyPool() {
    let draw = Section104Processor.draw(
      quantityNeeded: UnitBalance(self.tolerance),
      holding: Section104Pool())

    XCTAssertTrue(draw.matches.isEmpty)
  }

  func testPartialDisposalDoesNotConsumeCompletePoolCostBasis() throws {
    let holding = try self.makeHolding(quantity: 10, price: 10)
    let draw = Section104Processor.draw(quantityNeeded: UnitBalance(4), holding: holding)
    let remaining = Section104Processor.applying(draw, to: holding)

    XCTAssertEqual(draw.matches.reduce(0) { $0 + $1.cost }, 40)
    XCTAssertEqual(remaining.quantity, 6)
    XCTAssertEqual(remaining.costBasis, 60)
  }

  func testFullPoolReconciliationAdjustsOnlyFinalProvenanceLot() throws {
    let firstBuy = TestSupport.buy("01/01/2020", "TEST", 4, 10, 0, sourceOrder: 0)
    let secondBuy = TestSupport.buy("02/01/2020", "TEST", 6, 10, 0, sourceOrder: 1)
    let holding = try self.processor.processActions(
      Section104Processor.actions(
        buys: [firstBuy, secondBuy],
        events: [],
        after: .distantPast,
        through: nil),
      into: Section104Pool(),
      usedByDay: [:], allocatedCapitalReturns: [:], groupIICost: [:])
    let draw = Section104Processor.draw(
      quantityNeeded: UnitBalance(10 + self.tolerance),
      holding: holding)
    let remaining = Section104Processor.applying(draw, to: holding)

    XCTAssertEqual(draw.matches.count, 2)
    XCTAssertEqual(draw.matches[0].quantity, 4)
    XCTAssertEqual(draw.matches[1].quantity, 6 + self.tolerance)
    XCTAssertEqual(draw.matches.reduce(0) { $0 + $1.cost }, 100)
    XCTAssertEqual(remaining.quantity, 0)
    XCTAssertEqual(remaining.costBasis, 0)
    XCTAssertTrue(remaining.pool.isEmpty)
  }

  func testActionsSortBuysBeforeEventsOnSameDate() {
    let buy = TestSupport.buy("01/03/2019", "TEST", 100, 10, 0, sourceOrder: 1)
    let event = TestSupport.capReturn("01/03/2019", "TEST", 100, 50, sourceOrder: 0)

    let actions = Section104Processor.actions(
      buys: [buy],
      events: [event],
      after: Date.distantPast,
      through: TestSupport.date("01/03/2019"))

    XCTAssertEqual(actions.count, 2)
    guard case .buy = actions[0] else { return XCTFail("Expected buy first") }
    guard case .event = actions[1] else { return XCTFail("Expected event second") }
  }

  func testActionsUseCanonicalDistributionOrderBeforeSourceOrder() {
    let buy1 = TestSupport.buy("01/03/2019", "TEST", 100, 10, 0, sourceOrder: 2)
    let buy2 = TestSupport.buy("01/03/2019", "TEST", 100, 12, 0, sourceOrder: 1)
    let event1 = TestSupport.capReturn("01/03/2019", "TEST", 100, 50, sourceOrder: 4)
    let event2 = TestSupport.dividend("01/03/2019", "TEST", 100, 25, sourceOrder: 3)

    let actions = Section104Processor.actions(
      buys: [buy1, buy2],
      events: [event1, event2],
      after: Date.distantPast,
      through: TestSupport.date("01/03/2019"))

    XCTAssertEqual(actions.count, 4)

    guard case .buy(let firstBuy) = actions[0] else { return XCTFail("Expected buy first") }
    guard case .buy(let secondBuy) = actions[1] else { return XCTFail("Expected buy second") }
    guard case .event(let firstEvent) = actions[2] else { return XCTFail("Expected event third") }
    guard case .event(let secondEvent) = actions[3] else { return XCTFail("Expected event fourth") }

    XCTAssertEqual(firstBuy.sourceOrder, 1)
    XCTAssertEqual(secondBuy.sourceOrder, 2)
    XCTAssertEqual(firstEvent.distribution?.category, .dividend)
    XCTAssertEqual(secondEvent.distribution?.category, .capitalReturn)
  }

  func testProcessActionsBuildsHoldingAndAppliesCapitalReturn() throws {
    let buy = TestSupport.buy("01/01/2019", "TEST", 100, 10, 0)
    let event = TestSupport.capReturn("01/03/2019", "TEST", 100, 50)
    let actions = Section104Processor.actions(
      buys: [buy],
      events: [event],
      after: Date.distantPast,
      through: TestSupport.date("01/03/2019"))

    XCTAssertThrowsError(try self.processor.processActions(
      actions,
      into: Section104Pool(),
      usedByDay: [:],
      allocatedCapitalReturns: [:],
      groupIICost: [:]))
    { error in
      XCTAssertEqual(error as? CapitalReturnAllocation.SettlementError, .missingEntitlement)
    }
    let plan = try AssetEventValidator.plan(transactions: [buy], assetEvents: [event])
    let holding = try self.processor.processActions(actions, into: Section104Pool(), usedByDay: [:],
                                                    allocatedCapitalReturns: [:], groupIICost: plan.groupIICost)

    XCTAssertEqual(holding.quantity, 100)
    XCTAssertEqual(holding.costBasis, 950)
    XCTAssertEqual(holding.pool.count, 1)
  }

  func testProcessActionsDoesNotUseSameDayBuyToPriceDisposalButKeepsRemainder() throws {
    let buy = TestSupport.buy("01/06/2019", "TEST", 100, 10, 0)
    let actions = Section104Processor.actions(
      buys: [buy],
      events: [],
      after: Date.distantPast,
      through: TestSupport.date("01/06/2019"))

    let holding = try self.processor.processActions(
      actions,
      into: Section104Pool(),
      usedByDay: [buy.date: UnitBalance(40)], allocatedCapitalReturns: [:], groupIICost: [:])

    XCTAssertEqual(holding.quantity, 60)
    XCTAssertEqual(holding.costBasis, 600, accuracy: 0.00001)
  }

  func testProcessActionsAddsUnmatchedRemainderOfSameDayBuyAfterDisposal() throws {
    let buy = TestSupport.buy("01/06/2019", "TEST", 100, 10, 0)
    let actions = Section104Processor.actions(
      buys: [buy],
      events: [],
      after: Date.distantPast,
      through: TestSupport.date("01/06/2019"))

    let holding = try self.processor.processActions(
      actions,
      into: Section104Pool(),
      usedByDay: [buy.date: UnitBalance(40)], allocatedCapitalReturns: [:], groupIICost: [:])

    XCTAssertEqual(holding.quantity, 60)
    XCTAssertEqual(holding.costBasis, 600, accuracy: 0.00001)
    XCTAssertEqual(holding.pool.count, 1)
    XCTAssertEqual(holding.pool[0].quantity, 60)
  }

  func testMakeMatchesUsesPoolAverageCost() throws {
    let buy1 = TestSupport.buy("01/01/2019", "TEST", 100, 10, 0, sourceOrder: 0)
    let buy2 = TestSupport.buy("01/02/2019", "TEST", 100, 12, 0, sourceOrder: 1)
    let holding = try self.processor.processActions(
      Section104Processor.actions(
        buys: [buy1, buy2],
        events: [],
        after: Date.distantPast,
        through: TestSupport.date("01/02/2019")),
      into: Section104Pool(),
      usedByDay: [:], allocatedCapitalReturns: [:], groupIICost: [:])

    let draw = Section104Processor.draw(quantityNeeded: UnitBalance(50), holding: holding)

    XCTAssertEqual(draw.matches.count, 1)
    XCTAssertEqual(draw.matches[0].quantity, 50)
    XCTAssertEqual(draw.matches[0].cost, 550, accuracy: 0.00001)
  }

  func testApplyMatchesReducesHoldingQuantityCostAndPool() throws {
    let buy1 = TestSupport.buy("01/01/2019", "TEST", 100, 10, 0, sourceOrder: 0)
    let buy2 = TestSupport.buy("01/02/2019", "TEST", 100, 12, 0, sourceOrder: 1)
    let holding = try self.processor.processActions(
      Section104Processor.actions(
        buys: [buy1, buy2],
        events: [],
        after: Date.distantPast,
        through: TestSupport.date("01/02/2019")),
      into: Section104Pool(),
      usedByDay: [:], allocatedCapitalReturns: [:], groupIICost: [:])

    let draw = Section104Processor.draw(quantityNeeded: UnitBalance(150), holding: holding)
    let updatedHolding = Section104Processor.applying(draw, to: holding)

    XCTAssertEqual(updatedHolding.quantity, 50)
    XCTAssertEqual(updatedHolding.costBasis, 550, accuracy: 0.00001)
    XCTAssertEqual(updatedHolding.pool[0].quantity, 0)
    XCTAssertEqual(updatedHolding.pool[1].quantity, 50)
  }

  func testMakeMatchesUsesSourceOrderForSameDateBuys() throws {
    let buy1 = TestSupport.buy("01/01/2019", "TEST", 100, 10, 0, sourceOrder: 1)
    let buy2 = TestSupport.buy("01/01/2019", "TEST", 100, 12, 0, sourceOrder: 0)
    let holding = try self.processor.processActions(
      Section104Processor.actions(
        buys: [buy1, buy2],
        events: [],
        after: Date.distantPast,
        through: TestSupport.date("01/01/2019")),
      into: Section104Pool(),
      usedByDay: [:], allocatedCapitalReturns: [:], groupIICost: [:])

    let draw = Section104Processor.draw(quantityNeeded: UnitBalance(150), holding: holding)

    XCTAssertEqual(draw.matches.count, 2)
    XCTAssertEqual(draw.matches[0].sourceOrder, 0)
    XCTAssertEqual(draw.matches[0].quantity, 100)
    XCTAssertEqual(draw.matches[1].sourceOrder, 1)
    XCTAssertEqual(draw.matches[1].quantity, 50)
  }

  func testProcessActionsAddsOnlyUnmatchedRemainderOfPartlyUsedBuy() throws {
    let buy = TestSupport.buy("15/08/2016", "NASDAQ:META", 107, 96.28, 0)
    let actions = Section104Processor.actions(
      buys: [buy],
      events: [],
      after: Date.distantPast,
      through: nil)

    let holding = try self.processor.processActions(
      actions,
      into: Section104Pool(),
      usedByDay: [buy.date: UnitBalance(106)], allocatedCapitalReturns: [:], groupIICost: [:])

    XCTAssertEqual(holding.quantity, 1)
    XCTAssertEqual(holding.costBasis, 96.28, accuracy: 0.00001)
    XCTAssertEqual(holding.pool.count, 1)
    XCTAssertEqual(holding.pool[0].quantity, 1)
  }

  private func makeHolding(quantity: Decimal, price: Decimal) throws -> Section104Pool {
    let buy = TestSupport.buy("01/01/2020", "TEST", quantity, price, 0)
    return try self.processor.processActions(
      Section104Processor.actions(buys: [buy], events: [], after: .distantPast, through: nil),
      into: Section104Pool(),
      usedByDay: [:], allocatedCapitalReturns: [:], groupIICost: [:])
  }

  func testApplyRestructureEventsIgnoresNonRestructureEventTypes() {
    let initialHolding = Section104Pool(
      units: UnitBalance(100),
      costBasis: 500,
      pool: [
        Section104Pool.Source(transactionId: UUID(), units: UnitBalance(100), date: TestSupport.date("01/01/2019"))
      ])
    let events = [
      TestSupport.capReturn("02/01/2019", "TEST", 100, 10),
      TestSupport.dividend("03/01/2019", "TEST", 100, 20)
    ]

    let updated = Section104Processor.applyRestructureEvents(events, to: initialHolding)

    XCTAssertEqual(updated.quantity, 100)
    XCTAssertEqual(updated.costBasis, 500)
    XCTAssertEqual(updated.pool.count, 1)
    XCTAssertEqual(updated.pool[0].quantity, 100)
    XCTAssertEqual(Section104Processor.closingHolding(updated).pool[0].poolQuantity, 100)
  }

  func testApplyRestructureEventsSupportsExactRatioRestruct() {
    let initialHolding = Section104Pool(
      units: UnitBalance(30),
      costBasis: 300,
      pool: [
        Section104Pool.Source(transactionId: UUID(), units: UnitBalance(30), date: TestSupport.date("01/01/2019"))
      ])
    let restruct = AssetEvent(
      date: TestSupport.date("02/01/2019"),
      asset: "TEST",
      oldUnits: 3,
      newUnits: 7)

    let updated = Section104Processor.applyRestructureEvents([restruct], to: initialHolding)

    XCTAssertEqual(updated.quantity, 70, accuracy: 0.00001)
    XCTAssertEqual(updated.costBasis, 300, accuracy: 0.00001)
    XCTAssertEqual(updated.pool[0].quantity, 70, accuracy: 0.00001)
    XCTAssertEqual(Section104Processor.closingHolding(updated).pool[0].poolQuantity, 70, accuracy: 0.00001)
  }

  func testActionsUseUUIDTieBreakForSameDateEventsWithoutSourceOrder() throws {
    let sameDate = TestSupport.date("01/03/2019")
    let firstID = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let secondID = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    let eventA = try AssetEvent(
      id: secondID,
      type: .dividend,
      date: sameDate,
      asset: "TEST",
      distributionAmount: 100,
      distributionValue: 10)
    let eventB = try AssetEvent(
      id: firstID,
      type: .dividend,
      date: sameDate,
      asset: "TEST",
      distributionAmount: 100,
      distributionValue: 20)

    let actions = Section104Processor.actions(
      buys: [],
      events: [eventA, eventB],
      after: Date.distantPast,
      through: sameDate)

    XCTAssertEqual(actions.count, 2)

    guard case .event(let firstEvent) = actions[0] else { return XCTFail("Expected event first") }
    XCTAssertEqual(firstEvent.id, firstID)
  }

  func testFullPoolPriceIsInvariantUnderBuyPermutation() throws {
    let input = try InputParser.parse(content: """
    BUY 01/05/2025 A 1 10 1
    BUY 01/05/2025 A 1 10 0
    BUY 01/05/2025 A 4 10 0
    SELL 01/06/2025 A 6 20 0
    """)
    for rows in [input, Array(input.reversed())] {
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let year = try XCTUnwrap(CGTEngine.calculate(inputData: rows, roundingMode: mode).taxYearSummaries.first)
        XCTAssertEqual(year.netGain, 59)
        XCTAssertEqual(year.reportedAllowableCosts, 61)
        XCTAssertEqual(year.disposals.first?.rawAllowableCosts, 61)
      }
    }
  }

  func testSuccessivePartialSalesReconcileToOriginalCost() throws {
    let input = try InputParser.parse(content: """
    BUY 01/05/2025 A 6 10 1
    SELL 01/06/2025 A 1 20 0
    SELL 01/07/2025 A 1 20 0
    SELL 01/08/2025 A 4 20 0
    """)
    let year = try XCTUnwrap(CGTEngine.calculate(inputData: input, roundingMode: .aggregate).taxYearSummaries.first)
    XCTAssertEqual(year.totalGain, 59)
    XCTAssertEqual(year.reportedAllowableCosts, 61)
  }

  func testRepeatedSalesKeepTheOriginalAverageUntilTheBasisChanges() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2025 A 6 1 2
    SELL 01/03/2025 A 1 5 0
    SELL 02/03/2025 A 1 5 0
    SELL 03/03/2025 A 3 5 0
    DIVIDEND 04/03/2025 A 1 2
    SELL 05/03/2025 A 0.5 10 0
    """)
    let result = try CGTEngine.calculate(inputData: input)
    let sales = try XCTUnwrap(result.taxYearSummaries.first?.disposals)
    XCTAssertEqual(sales[2].rawAllowableCosts, 4)
    XCTAssertEqual(sales[2].gain, 11)
    let remaining = try XCTUnwrap(result.holdings["A"]?.costBasis)
    XCTAssertEqual(sales[3].rawAllowableCosts.rounded(to: 2), Decimal.parse("1.67"))
    XCTAssertEqual(sales.reduce(remaining) { $0 + $1.rawAllowableCosts }, 10)
  }

  func testThreeRepeatingDrawsDoNotChangeTheFinalWholePoundCost() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2025 A 6 1 2
    SELL 01/03/2025 A 1 5 0
    SELL 02/03/2025 A 1 5 0
    SELL 03/03/2025 A 1 5 0
    SELL 04/03/2025 A 3 5 0
    """)
    let year = try XCTUnwrap(CGTEngine.calculate(inputData: input).taxYearSummaries.first)
    XCTAssertEqual(year.disposals.last?.rawAllowableCosts, 4)
    XCTAssertEqual(year.disposals.last?.gain, 11)
    XCTAssertEqual(year.disposals.reduce(0) { $0 + $1.rawAllowableCosts }, 8)
  }

  func testNonConsecutiveLossesUseTheSamePoolAverage() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2025 A 21 42 14
    SELL 25/04/2025 A 4 24 0
    SELL 06/05/2025 A 7 54 1
    SELL 18/05/2025 A 8 18 2
    """)
    let result = try CGTEngine.calculate(inputData: input, roundingMode: .aggregate)
    XCTAssertEqual(result.taxYearSummaries.first?.totalLoss, 274)
  }

  func testClosingPricesDoNotRewriteHistoricalDraws() throws {
    let initial = try self.makeHolding(quantity: 3, price: 10)
    let draw = Section104Processor.draw(quantityNeeded: UnitBalance(1), holding: initial)
    let after = Section104Processor.applying(draw, to: initial)
    let dividend = TestSupport.dividend("02/02/2021", "TEST", 2, 4)
    let updated = try self.processor.applyAssetEvent(dividend, to: after)
    let closing = Section104Processor.closingHolding(updated)
    XCTAssertEqual(draw.matches.first?.cost, 10)
    XCTAssertEqual(draw.matches.first?.poolCost, 30)
    XCTAssertEqual(closing.pool.first?.cost, 24)
    XCTAssertEqual(closing.pool.first?.poolQuantity, 2)
    XCTAssertEqual(closing.pool.first?.poolCost, 24)
    XCTAssertEqual(closing.averageCost, 12)
  }
}
