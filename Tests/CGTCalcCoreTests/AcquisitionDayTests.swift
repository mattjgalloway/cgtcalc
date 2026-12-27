@testable import CGTCalcCore
import XCTest

final class AcquisitionDayTests: XCTestCase {
  func testPartialDebitCannotSilentlyDropAnUnrepresentableFill() throws {
    let tiny = Decimal(sign: .plus, exponent: -70, significand: 1)
    let day = AcquisitionDay([
      TestSupport.buy("01/05/2024", "A", tiny, 0, 0),
      TestSupport.buy("01/05/2024", "A", 1, 0, 0)
    ])
    XCTAssertTrue(try day.slices(for: .zero).isEmpty)
    // The smaller fill would need roughly 10^-140 units to explain this debit.
    XCTAssertThrowsError(try day.slices(for: day.debit(taking: UnitBalance(tiny)))) { error in
      XCTAssertEqual(error as? AcquisitionDay.AllocationError, .unrepresentableSlice)
      XCTAssertEqual(error.localizedDescription,
                     "Acquisition quantities cannot be allocated at the available decimal precision.")
    }
  }

  func testAttributionUsesTheOriginalFractionAfterSettlingSeveralPurchaseDays() throws {
    let fee = Decimal(sign: .plus, exponent: -24, significand: 1)
    let buy = TestSupport.date("02/05/2024")
    var rows = [
      TestSupport.buy("01/01/2024", "F", 30, 2, 0),
      TestSupport.sell("01/05/2024", "F", 30, 28.14, 25 + fee)
    ]
    for index in 0 ..< 6 {
      let date = buy.addingTimeInterval(TimeInterval(index * 86400))
      rows.append(Transaction(type: .buy, date: date, asset: "F", quantity: 1, price: 27.14, expenses: 0))
      rows.append(Transaction(type: .buy, date: date, asset: "F", quantity: 5, price: 27.14, expenses: 1))
      if index < 5 {
        rows.append(Transaction(type: .spouseOut, date: date, asset: "F", quantity: 1, price: 0, expenses: 0))
      }
    }
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(transactions: rows, assetEvents: [], roundingMode: mode)
      let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
      // Five sixths of each £163.84 day, with the sale fee paid once.
      XCTAssertEqual(sale.bedAndBreakfastMatches.reduce(0) { $0 + $1.cost }, 819.2)
      XCTAssertEqual(sale.rawGain, -fee)
      XCTAssertEqual(result.lossCarryForward, 1)
      _ = try CalculationResult(validating: result.taxYearSummaries, roundingMode: mode,
                                transactions: result.transactions, assetEvents: [], holdings: result.holdings,
                                spouseTransfersOut: result.spouseTransfersOut)
    }
  }

  func testRecurringTinyDebitAndItsComplementCanCloseAPurchase() throws {
    let tiny = Decimal(sign: .plus, exponent: -25, significand: 1)
    let units: Decimal = 300000000
    let rows = [
      TestSupport.buy("01/03/2024", "A", units, 1, 0),
      TestSupport.sell("05/04/2024", "A", tiny, 5, 0),
      TestSupport.sell("06/04/2024", "A", units - tiny, 5, 0),
      TestSupport.buy("05/05/2024", "A", units / 3, 1, 0)
    ]
    let event = AssetEvent(date: TestSupport.date("07/04/2024"), asset: "A", oldUnits: 3, newUnits: 1)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(transactions: rows, assetEvents: [event], roundingMode: mode)
      let matches = result.taxYearSummaries.flatMap(\.disposals).flatMap(\.bedAndBreakfastMatches)
      XCTAssertEqual(matches.map(\.quantity), [tiny, units - tiny])
      XCTAssertEqual(result.holdings["A"]?.quantity, units / 3)
      XCTAssertEqual(result.holdings["A"]?.costBasis, units)
      XCTAssertNoThrow(try CalculationResult(validating: result.taxYearSummaries, roundingMode: mode,
                                             transactions: [], assetEvents: []))
    }
  }

  func testSmallMatchCannotLeaveTheEntirePurchaseAvailableAgain() throws {
    let total = Decimal(sign: .plus, exponent: 12, significand: 1)
    let tiny = Decimal(sign: .plus, exponent: -27, significand: 1)
    let opening = TestSupport.buy("01/01/2024", "A", total * 2, 0, 0)
    let purchase = TestSupport.buy("03/05/2024", "A", total, 0, 0)
    let first = TestSupport.sell("01/05/2024", "A", tiny, 1, 0)
    let full = TestSupport.sell("02/05/2024", "A", total, 1, 0)
    let reserved = TestSupport.sell("03/05/2024", "A", tiny, 1, 0)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      for sales in [[first, full], [full, reserved]] {
        XCTAssertThrowsError(try CGTEngine.calculate(transactions: [opening, purchase] + sales,
                                                     assetEvents: [], roundingMode: mode))
        {
          XCTAssertTrue($0 is ArithmeticRangeError)
        }
      }

      // Moving the tiny sale after the full match leaves the pool to supply it.
      let later = TestSupport.sell("04/05/2024", "A", tiny, 1, 0)
      let result = try CGTEngine.calculate(transactions: [opening, full, purchase, later],
                                           assetEvents: [], roundingMode: mode)
      let sales = result.taxYearSummaries.flatMap(\.disposals)
      XCTAssertEqual(sales.flatMap(\.bedAndBreakfastMatches).map(\.buyDateQuantity), [total])
      XCTAssertEqual(sales.flatMap(\.section104Matches).map(\.quantity), [tiny])
      XCTAssertNoThrow(try CalculationResult(validating: result.taxYearSummaries, roundingMode: mode,
                                             transactions: [], assetEvents: []))
    }
  }

  func testSmallSameDayBalanceKeepsItsOriginalUnitPrice() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/05/2024 A 1 1 0
    SELL 01/05/2024 A 0.9999999999999999999999999 1 0
    """)
    let residual = Decimal(sign: .plus, exponent: -25, significand: 1)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawGain, 0)
      XCTAssertEqual(result.holdings["A"]?.quantity, residual)
      XCTAssertEqual(result.holdings["A"]?.costBasis, residual)
      XCTAssertEqual(result.lossCarryForward, 0)
    }
  }

  func testSmallResidualAfterSettlementRetainsPositivePoolCost() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 3 10 1
    SELL 01/05/2024 A 3 11 2
    BUY 02/05/2024 A 3 10 1
    SPOUSEOUT 02/05/2024 A 2
    BUY 03/05/2024 A 3 10 1
    SPOUSEOUT 03/05/2024 A 2
    SELL 01/07/2024 A 1.999999999999999999999999999 11 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let holding = try XCTUnwrap(result.holdings["A"])
      let residual = Decimal(sign: .plus, exponent: -27, significand: 1)
      XCTAssertEqual(holding.quantity, residual)
      XCTAssertGreaterThan(holding.costBasis, residual * 10)
      XCTAssertLessThan(holding.costBasis, residual * 11)
      let sales = try XCTUnwrap(result.taxYearSummaries.first).disposals
      let drawn = sales.flatMap(\.section104Matches).reduce(Decimal.zero) { $0 + $1.cost }
      XCTAssertEqual(drawn + holding.costBasis, 31)
      _ = try CalculationResult(validating: result.taxYearSummaries, roundingMode: mode,
                                transactions: result.transactions, assetEvents: [], holdings: result.holdings,
                                spouseTransfersOut: result.spouseTransfersOut)
    }
  }

  func testRecurringPurchasesCanSettleWithAPartialPoolDraw() throws {
    let fee = Decimal(sign: .plus, exponent: -24, significand: 1)
    for expense in [Decimal.zero, 1, 1 + fee] {
      let input = """
      BUY 01/01/2024 A 3 10 2
      SELL 01/05/2024 A 3 11 \(expense)
      BUY 02/05/2024 A 3 10 2
      SPOUSEOUT 02/05/2024 A 2
      BUY 03/05/2024 A 3 10 2
      SPOUSEOUT 03/05/2024 A 2
      """
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: InputParser.parse(content: input), roundingMode: mode)
        let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
        let holding = try XCTUnwrap(result.holdings["A"])
        XCTAssertEqual(sale.rawGain, 1 - expense)
        XCTAssertEqual(result.lossCarryForward, expense > 1 ? 1 : 0)
        XCTAssertEqual(holding.quantity, 2)
        let poolMatch = try XCTUnwrap(sale.section104Matches.first)
        XCTAssertEqual(poolMatch.cost + holding.costBasis, 32)
        XCTAssertEqual(sale.bedAndBreakfastMatches.reduce(poolMatch.cost) { $0 + $1.cost }, 32)
        XCTAssertEqual(result.spouseTransfersOut.reduce(holding.costBasis) { $0 + $1.costBasis }, 64)
      }
    }
  }

  func testTinyAcquisitionFeesSurviveThreePartialMatches() throws {
    let fee = Decimal(sign: .plus, exponent: -24, significand: 1)
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 3 1 0
    SELL 01/05/2024 A 3 4 2
    BUY 02/05/2024 A 3 0 \(fee)
    SPOUSEOUT 02/05/2024 A 2
    BUY 03/05/2024 A 3 0 \(fee)
    SPOUSEOUT 03/05/2024 A 2
    BUY 04/05/2024 A 3 10 \(fee)
    SPOUSEOUT 04/05/2024 A 2
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
      XCTAssertEqual(sale.rawGain, -fee)
      XCTAssertEqual(result.lossCarryForward, 1)
      XCTAssertEqual(result.spouseTransfersOut.reduce(0) { $0 + $1.costBasis }, 20 + 2 * fee)
    }
  }

  func testPartialReuseAfterSettlingThirdsLeavesAnExactDepositForTheLastSale() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 3 1 0
    SELL 01/05/2024 A 3 11 1
    BUY 02/05/2024 A 3 10 2
    SPOUSEOUT 02/05/2024 A 2
    BUY 03/05/2024 A 3 10 2
    SPOUSEOUT 03/05/2024 A 2
    BUY 04/05/2024 A 6 10 4
    SELL 04/05/2024 A 2 11 0
    SELL 01/07/2024 A 6 6 1
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let sales = try XCTUnwrap(result.taxYearSummaries.first).disposals
      XCTAssertEqual(sales.count, 3)
      XCTAssertEqual(sales.first?.rawGain, 0)
      // The third purchase contributes three of six units to the pool, plus the old £3.
      XCTAssertEqual(sales.last?.section104Matches.first?.poolCost, 35)
      XCTAssertEqual(sales.last?.rawGain, 0)
      XCTAssertEqual(result.lossCarryForward, 0)
      XCTAssertEqual(result.holdings["A"]?.quantity, 0)
      let saleCosts = sales.reduce(Decimal.zero) { $0 + $1.rawAllowableCosts }
      XCTAssertEqual(result.spouseTransfersOut.reduce(saleCosts) { $0 + $1.costBasis }, 133)
    }
  }

  func testSmallSourceRetainsItsShareOfExpenseAndCostAcrossDraws() throws {
    let tiny = try XCTUnwrap(Decimal.parse("0.000000000001"))
    let first = TestSupport.buy("01/01/2020", "A", tiny, 1, 1)
    let second = TestSupport.buy("01/01/2020", "A", 10, 1, 0)
    for rows in [[first, second], [second, first]] {
      let day = AcquisitionDay(rows)
      let slices = try day.slices(for: day.debit(taking: UnitBalance(tiny)))
      XCTAssertEqual(slices.count, 2)
      XCTAssertEqual(slices.reduce(0) { $0 + $1.quantity }, tiny)
      XCTAssertEqual(slices.reduce(0) { $0 + $1.cost }, day.pricing.through(tiny))
    }
  }

  func testSplittingAHighPrecisionAcquisitionPreservesGainCarryAndFinalBalance() throws {
    let cases = [
      ("BUY 01/01/2020 A 0.000000000001 1 1", "BUY 01/01/2020 A 10 1 0",
       "BUY 01/01/2020 A 10.000000000001 1 1", "SELL 01/01/2020 A 0.000000000001 1 0", "10"),
      ("SPOUSEIN 01/01/2020 A 0.0000000000000000000000001 TOTALCOST 10", "BUY 01/01/2020 A 1 10 0",
       "SPOUSEIN 01/01/2020 A 1.0000000000000000000000001 TOTALCOST 20", "SELL 01/01/2020 A 1 20 0",
       "0.0000000000000000000000001")
    ]
    for (a, b, merged, sale, balance) in cases {
      for mode: RoundingMode in [.perDisposal, .aggregate] {
        for suffix in ["", "\nSELL 02/05/2020 A \(balance) 0 0"] {
          func result(_ purchases: String) throws -> CalculationResult {
            try CGTEngine.calculate(
              inputData: InputParser.parse(content: purchases + "\n" + sale + suffix),
              roundingMode: mode)
          }
          let expected = try result(merged)
          for rows in [a + "\n" + b, b + "\n" + a] {
            let actual = try result(rows)
            XCTAssertEqual(actual.taxYearSummaries.map(\.netGain), expected.taxYearSummaries.map(\.netGain))
            XCTAssertEqual(
              actual.taxYearSummaries.flatMap(\.disposals).map(\.rawAllowableCosts),
              expected.taxYearSummaries.flatMap(\.disposals).map(\.rawAllowableCosts))
            XCTAssertEqual(actual.lossCarryForward, expected.lossCarryForward)
            XCTAssertEqual(actual.holdings["A"]?.costBasis, expected.holdings["A"]?.costBasis)
            let costs = actual.taxYearSummaries.flatMap(\.disposals).reduce(Decimal.zero) { $0 + $1.rawAllowableCosts }
            let paid = actual.transactions.filter(\.type.isAcquisition).reduce(Decimal.zero) { $0 + $1.totalCost }
            XCTAssertEqual(costs + (actual.holdings["A"]?.costBasis ?? 0), paid)
          }
        }
      }
    }
  }
}
