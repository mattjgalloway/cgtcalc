@testable import CGTCalcCore
import XCTest

final class Section104PoolTests: XCTestCase {
  private let tolerance = Decimal(sign: .plus, exponent: -28, significand: 1)

  func testSellingEntireRepeatingAveragePoolConsumesExactCost() throws {
    let buys = [
      TestSupport.buy("01/01/2020", "TEST", 1, 10, 0),
      TestSupport.buy("02/01/2020", "TEST", 2, 45, 0)
    ]
    var holding = try self.makeHolding(buys: buys)

    let draw = holding.draw(UnitBalance(3))

    XCTAssertEqual(draw.matches.reduce(Decimal(0)) { $0 + $1.cost }, 100)
    XCTAssertEqual(holding.costBasis, 0)
  }

  func testFullDrawReconcilesDifferencesWithinTheUnitTolerance() throws {
    for delta in [-self.tolerance, 0, self.tolerance] {
      let available = 10 + delta
      var holding = try self.makeHolding(quantity: available, price: 10)
      let draw = holding.draw(UnitBalance(10))
      let context = "Pool quantity \(available)"

      XCTAssertEqual(draw.quantity, 10, context)
      XCTAssertEqual(draw.matches.map(\.quantity), [10], context)
      XCTAssertEqual(draw.matches.map(\.cost), [available * 10], context)
      XCTAssertEqual(holding.quantity, 0, context)
      XCTAssertEqual(holding.costBasis, 0, context)
      XCTAssertTrue(holding.pool.isEmpty, context)
    }
  }

  func testDrawBeyondToleranceNeitherInventsUnitsNorConsumesTheRemainder() throws {
    for delta in try [2 * self.tolerance, XCTUnwrap(Decimal.parse("0.0000000100000001"))] {
      var short = try self.makeHolding(quantity: 10, price: 10)
      let capped = short.draw(UnitBalance(10 + delta))
      XCTAssertEqual(capped.quantity, 10, "\(delta)")
      XCTAssertEqual(capped.matches.map(\.quantity), [10], "\(delta)")
      XCTAssertEqual(capped.cost.amount, 100, "\(delta)")
      XCTAssertEqual(short.quantity, 0, "\(delta)")
      XCTAssertEqual(short.costBasis, 0, "\(delta)")

      var surplus = try self.makeHolding(quantity: 10 + delta, price: 10)
      let partial = surplus.draw(UnitBalance(10))
      XCTAssertEqual(partial.quantity, 10, "\(delta)")
      XCTAssertEqual(surplus.quantity, delta, "\(delta)")
      XCTAssertEqual(surplus.costBasis, delta * 10, "\(delta)")
    }
  }

  func testDrawDoesNotMatchToleranceSizedRequestAgainstEmptyPool() {
    var holding = Section104Pool()
    let draw = holding.draw(UnitBalance(self.tolerance))

    XCTAssertTrue(draw.matches.isEmpty)
  }

  func testPartialDisposalDoesNotConsumeCompletePoolCostBasis() throws {
    var holding = try self.makeHolding(quantity: 10, price: 10)
    let draw = holding.draw(UnitBalance(4))

    XCTAssertEqual(draw.matches.reduce(0) { $0 + $1.cost }, 40)
    XCTAssertEqual(holding.quantity, 6)
    XCTAssertEqual(holding.costBasis, 60)
  }

  func testFullPoolReconciliationAdjustsOnlyFinalProvenanceLot() throws {
    let firstBuy = TestSupport.buy("01/01/2020", "TEST", 4, 10, 0, sourceOrder: 0)
    let secondBuy = TestSupport.buy("02/01/2020", "TEST", 6, 10, 0, sourceOrder: 1)
    var holding = try self.makeHolding(buys: [firstBuy, secondBuy])
    let draw = holding.draw(UnitBalance(10 + self.tolerance))

    XCTAssertEqual(draw.matches.map(\.transactionId), [firstBuy.id, secondBuy.id])
    XCTAssertEqual(draw.matches.map(\.quantity), [4, 6 + self.tolerance])
    XCTAssertEqual(draw.matches.reduce(0) { $0 + $1.cost }, 100)
    XCTAssertEqual(holding.quantity, 0)
    XCTAssertEqual(holding.costBasis, 0)
    XCTAssertTrue(holding.pool.isEmpty)
  }

  func testPartialDrawPricesEverySourceAtThePoolAverage() throws {
    let first = TestSupport.buy("01/01/2019", "TEST", 100, 10, 0)
    let second = TestSupport.buy("01/02/2019", "TEST", 100, 12, 0)
    var holding = try self.makeHolding(buys: [first, second])

    let initial = holding.draw(UnitBalance(50))
    XCTAssertEqual(initial.matches.map(\.transactionId), [first.id])
    XCTAssertEqual(initial.matches.map(\.quantity), [50])
    XCTAssertEqual(initial.matches.map(\.cost), [550])

    let next = holding.draw(UnitBalance(100))
    XCTAssertEqual(next.matches.map(\.transactionId), [first.id, second.id])
    XCTAssertEqual(next.matches.map(\.quantity), [50, 50])
    XCTAssertEqual(next.matches.map(\.cost), [550, 550])
    XCTAssertEqual(holding.quantity, 50)
    XCTAssertEqual(holding.costBasis, 550)
    XCTAssertEqual(holding.pool.map(\.quantity), [0, 50])
  }

  func testDrawUsesSourceOrderForSameDateBuys() throws {
    let buy1 = TestSupport.buy("01/01/2019", "TEST", 100, 10, 0, sourceOrder: 1)
    let buy2 = TestSupport.buy("01/01/2019", "TEST", 100, 12, 0, sourceOrder: 0)
    var holding = try self.makeHolding(buys: [buy1, buy2])

    let draw = holding.draw(UnitBalance(150))

    XCTAssertEqual(draw.matches.map(\.transactionId), [buy2.id, buy1.id])
    XCTAssertEqual(draw.matches.map(\.sourceOrder), [0, 1])
    XCTAssertEqual(draw.matches.map(\.quantity), [100, 50])
    XCTAssertEqual(draw.matches.map(\.cost), [1100, 550])
    XCTAssertEqual(draw.quantity, 150)
    XCTAssertEqual(holding.pool.map(\.quantity), [0, 50])
    XCTAssertEqual(holding.costBasis, 550)
  }

  func testDrawResumesAtFirstLiveSourceThroughRescalingAndClosure() throws {
    let a = TestSupport.buy("01/01/2024", "A", 3, 10, 0)
    let b = TestSupport.buy("02/01/2024", "A", 5, 10, 0)
    let c = TestSupport.buy("04/01/2024", "A", 3, 5, 0)
    var pool = try self.makeHolding(buys: [b, a])
    let initial = pool.draw(UnitBalance(4))
    XCTAssertEqual(initial.matches.map(\.transactionId), [a.id, b.id])
    XCTAssertEqual(initial.matches.map(\.quantity), [3, 1])

    let split = AssetEvent(date: TestSupport.date("03/01/2024"), asset: "A", kind: .split(multiplier: 2))
    try pool.rescale(by: XCTUnwrap(UnitRatio(split)))
    try pool.deposit(AcquisitionDay([c]))
    let next = pool.draw(UnitBalance(9))
    XCTAssertEqual(next.matches.map(\.transactionId), [b.id, c.id])
    XCTAssertEqual(next.matches.map(\.quantity), [8, 1])
    XCTAssertEqual(next.cost.amount, 45)
    XCTAssertEqual(pool.closingHolding().pool.map(\.quantity), [0, 0, 2])
    XCTAssertEqual(pool.closingHolding().pool.map(\.cost), [0, 0, 10])

    let exit = pool.draw(UnitBalance(2))
    XCTAssertEqual(exit.matches.map(\.transactionId), [c.id])
    XCTAssertEqual(exit.cost.amount, 10)
    XCTAssertTrue(pool.pool.isEmpty)
    let reopened = TestSupport.buy("05/01/2024", "A", 1, 9, 0)
    try pool.deposit(AcquisitionDay([reopened]))
    let final = pool.draw(UnitBalance(1))
    XCTAssertEqual(final.matches.map(\.transactionId), [reopened.id])
    XCTAssertEqual(final.cost.amount, 9)
    XCTAssertEqual(initial.matches.map(\.poolCost), [80, 80])
  }

  func testTiedSourceOrdersAndTinyRemainderSurviveASecondDraw() throws {
    let date = TestSupport.date("01/01/2024")
    let ids = try ["01", "02"].map { try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-0000000000" + $0)) }
    let buys = ids.map { Transaction(id: $0, sourceOrder: 1, type: .buy, date: date, asset: "A",
                                     quantity: 1, price: 10, expenses: 0) }
    var pool = try self.makeHolding(buys: Array(buys.reversed()))
    let dust = Decimal(sign: .plus, exponent: -18, significand: 1)
    let first = pool.draw(UnitBalance(1 - dust))
    XCTAssertEqual(first.matches.map(\.transactionId), [ids[0]])
    let second = pool.draw(UnitBalance(1 + dust))
    XCTAssertEqual(second.matches.map(\.transactionId), ids)
    XCTAssertEqual(second.matches.map(\.quantity), [dust, 1])
    XCTAssertEqual(first.cost.amount + second.cost.amount, 20)
  }

  private func makeHolding(quantity: Decimal, price: Decimal) throws -> Section104Pool {
    try self.makeHolding(buys: [TestSupport.buy("01/01/2020", "TEST", quantity, price, 0)])
  }

  private func makeHolding(buys: [Transaction]) throws -> Section104Pool {
    var holding = Section104Pool()
    for purchase in AssetSchedule(buys: buys, outbounds: [], events: []).purchases {
      try holding.deposit(purchase.day)
    }
    return holding
  }

  func testOnlyRestructuresSupplyAUnitRatio() {
    XCTAssertNil(UnitRatio(TestSupport.capReturn("02/01/2019", "TEST", 100, 10)))
    XCTAssertNil(UnitRatio(TestSupport.dividend("03/01/2019", "TEST", 100, 20)))
  }

  func testExactRestructureRescalesLiveSources() throws {
    var updated = try self.makeHolding(quantity: 30, price: 10)
    let restruct = AssetEvent(
      date: TestSupport.date("02/01/2019"),
      asset: "TEST",
      oldUnits: 3,
      newUnits: 7)

    try updated.rescale(by: XCTUnwrap(UnitRatio(restruct)))

    XCTAssertEqual(updated.quantity, 70)
    XCTAssertEqual(updated.costBasis, 300)
    XCTAssertEqual(updated.pool.map(\.quantity), [70])
    XCTAssertEqual(updated.closingHolding().pool.map(\.poolQuantity), [70])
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

  func testEqualPartialDrawsKeepTheOriginalPriceUntilTheFinalRemainder() throws {
    var pool = try self.makeHolding(buys: [TestSupport.buy("01/01/2025", "A", 7, 10, 1)])
    // Both draws cost £213/7. Repricing the second from the rounded four-unit balance
    // changes its last digit and moves that difference out of the final unit.
    let first = pool.draw(UnitBalance(3))
    let second = pool.draw(UnitBalance(3))
    XCTAssertEqual(first.cost.amount, Decimal.parse("30.428571428571428571428571"))
    XCTAssertEqual(second.cost.amount, first.cost.amount)
    XCTAssertEqual(pool.quantity, 1)
    XCTAssertEqual(first.cost.amount + second.cost.amount + pool.costBasis, 71)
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
    XCTAssertEqual(sales.map(\.gain), [3, 3, 11, 3])
    XCTAssertEqual(sales.dropFirst(2).first?.rawAllowableCosts, 4)
    let remaining = try XCTUnwrap(result.holdings["A"]?.costBasis)
    XCTAssertEqual(sales.last?.rawAllowableCosts.rounded(to: 2), Decimal.parse("1.67"))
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
    var initial = try self.makeHolding(quantity: 3, price: 10)
    let draw = initial.draw(UnitBalance(1))
    initial.adjustCost(by: 4)
    let closing = initial.closingHolding()
    XCTAssertEqual(draw.matches.first?.cost, 10)
    XCTAssertEqual(draw.matches.first?.poolCost, 30)
    XCTAssertEqual(closing.pool.first?.cost, 24)
    XCTAssertEqual(closing.pool.first?.poolQuantity, 2)
    XCTAssertEqual(closing.pool.first?.poolCost, 24)
    XCTAssertEqual(closing.averageCost, 12)
  }
}
