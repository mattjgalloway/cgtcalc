@testable import CGTCalcCore
import XCTest

final class CalculationSessionTests: XCTestCase {
  func testKeepsAssetLedgersIsolated() throws {
    let session = try CalculationSession(
      transactions: [
        TestSupport.buy("01/01/2020", "AAA", 100, 10, 0),
        TestSupport.sell("01/06/2020", "AAA", 40, 20, 0),
        TestSupport.buy("01/01/2020", "BBB", 50, 5, 0)
      ],
      calculationEvents: [])

    let output = try session.run()

    XCTAssertEqual(output.disposals.count, 1)
    XCTAssertEqual(output.disposals.first?.sellTransaction.asset, "AAA")
    XCTAssertEqual(output.holdings["AAA"]?.quantity, 60)
    XCTAssertEqual(output.holdings["AAA"]?.costBasis, 600)
    XCTAssertEqual(output.holdings["BBB"]?.quantity, 50)
    XCTAssertEqual(output.holdings["BBB"]?.costBasis, 250)
  }

  func testLaterDividendUpdatesFinalHoldingAfterMatchedDisposal() throws {
    let session = try CalculationSession(
      transactions: [
        TestSupport.buy("01/01/2020", "TEST", 100, 10, 0),
        TestSupport.sell("01/06/2020", "TEST", 50, 20, 0),
        TestSupport.buy("10/06/2020", "TEST", 50, 12, 0)
      ],
      calculationEvents: [TestSupport.dividend("30/06/2020", "TEST", 100, 100)])

    let output = try session.run()
    let disposal = try XCTUnwrap(output.disposals.first)
    let match = try XCTUnwrap(disposal.bedAndBreakfastMatches.first)

    XCTAssertEqual(match.cost, 600)
    XCTAssertEqual(match.eventAdjustment, 0)
    XCTAssertEqual(disposal.rawGain, 400)
    XCTAssertEqual(output.holdings["TEST"]?.quantity, 100)
    XCTAssertEqual(output.holdings["TEST"]?.costBasis, 1100)
  }

  func testProducesSpouseTransferAndUpdatesSameAssetLedgerTogether() throws {
    let session = try CalculationSession(
      transactions: [
        TestSupport.buy("01/01/2020", "TEST", 100, 10, 0),
        TestSupport.spouseOut("01/06/2020", "TEST", 40)
      ],
      calculationEvents: [])

    let output = try session.run()

    XCTAssertTrue(output.disposals.isEmpty)
    XCTAssertEqual(output.spouseTransfersOut.first?.costBasis, 400)
    XCTAssertEqual(output.holdings["TEST"]?.quantity, 60)
    XCTAssertEqual(output.holdings["TEST"]?.costBasis, 600)
  }

  func testReconcilesReciprocalRestructureDustWhenFullyConsumingPool() throws {
    let result = try CGTEngine.calculate(
      transactions: [
        TestSupport.buy("01/01/2020", "TEST", 7, 10, 0),
        TestSupport.sell("01/07/2020", "TEST", 7, 12, 0)
      ],
      assetEvents: [
        AssetEvent(date: TestSupport.date("01/03/2020"), asset: "TEST", oldUnits: 3, newUnits: 10),
        AssetEvent(date: TestSupport.date("01/05/2020"), asset: "TEST", oldUnits: 10, newUnits: 3)
      ])

    let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)

    XCTAssertEqual(disposal.section104Matches.reduce(0) { $0 + $1.quantity }, 7)
    XCTAssertEqual(disposal.rawAllowableCosts, 70)
    XCTAssertEqual(disposal.gain, 14)
    XCTAssertEqual(result.holdings["TEST"]?.quantity, 0)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 0)
  }

  func testDoesNotReconcileQuantityOutsideArithmeticDustTolerance() throws {
    XCTAssertThrowsError(try CGTEngine.calculate(
      transactions: [
        TestSupport.buy("01/01/2020", "TEST", 7, 10, 0),
        TestSupport.sell("01/07/2020", "TEST", XCTUnwrap(Decimal.parse("7.00000002")), 12, 0)
      ],
      assetEvents: []))
    { error in
      guard case CalculationError.insufficientShares = error else {
        return XCTFail("Unexpected error: \(error)")
      }
    }
  }

  func testToleranceSizedSaleFromEmptyPoolIsRejected() throws {
    let quantity = try XCTUnwrap(Decimal.parse("0.00000001"))

    XCTAssertThrowsError(try CGTEngine.calculate(
      transactions: [TestSupport.sell("01/07/2020", "TEST", quantity, 12, 0)],
      assetEvents: []))
    { error in
      guard case CalculationError.insufficientShares = error else {
        return XCTFail("Unexpected error: \(error)")
      }
    }
  }

  func testReconcilesSplitAcquisitionRoundingFixture() throws {
    let input = try InputParser.parse(content: """
    BUY 09/02/2025 GB00B41YBW71 20 3.37 0
    BUY 09/02/2025 GB00B41YBW71 52 3.24 0
    SELL 10/02/2026 GB00B41YBW71 72 9.56 0
    BUY 18/02/2026 GB00B41YBW71 22 3.21 0
    BUY 18/02/2026 GB00B41YBW71 57 3.74 0
    SELL 25/02/2026 GB00B41YBW71 79 6.25 0
    """)

    let result = try CGTEngine.calculate(inputData: input)

    XCTAssertEqual(result.taxYearSummaries.first?.disposals.count, 2)
    XCTAssertEqual(result.holdings["GB00B41YBW71"]?.quantity, 0)
    XCTAssertEqual(result.holdings["GB00B41YBW71"]?.costBasis, 0)
  }

  func testPreservesAnExactHundredMillionthForTheNextSale() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 A 1 10 0
    SELL 01/02/2024 A 0.99999999 20 0
    SELL 01/03/2024 A 0.00000001 20 0
    """)
    let result = try CGTEngine.calculate(inputData: input)
    let sales = try XCTUnwrap(result.taxYearSummaries.first?.disposals)
    let remainder = Decimal(1) / 10000000
    XCTAssertEqual(sales.map(\.rawAllowableCosts), [10 - remainder, remainder])
    XCTAssertEqual(sales.map(\.rawGain), [10 - remainder, remainder])
    XCTAssertEqual(result.holdings["A"]?.quantity, 0)
  }

  func testExactRepurchaseAcrossSplitNeverConsumesPoolDust() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2025 A 100 10 0
    SELL 05/04/2025 A 100 11 0
    SPLIT 10/04/2025 A 3
    BUY 15/04/2025 A 100 4 0
    BUY 16/04/2025 A 200 4 0
    SELL 01/06/2025 A 300 7 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
      XCTAssertEqual(result.taxYearSummaries.map(\.netGain), [-100, 1100])
      let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
      XCTAssertTrue(sale.section104Matches.isEmpty)
      XCTAssertEqual(sale.bedAndBreakfastMatches.map(\.buyDateQuantity), [100, 200])
      XCTAssertEqual(result.holdings["A"]?.quantity, 0)
    }
  }

  func testApproximateMultiplierCanCloseWholeUnitsWithoutErasingAnExactTrade() throws {
    let result = try CGTEngine.calculate(inputData: InputParser.parse(content: """
    BUY 01/01/2024 A 4 3 0
    UNSPLIT 02/01/2024 A 1.3333333333333333
    SELL 01/03/2024 A 3 5 0
    BUY 01/06/2024 A 1.0000000000000001 10 0
    SELL 01/08/2024 A 1 10 0
    """))
    XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawGain, 3)
    XCTAssertEqual(result.holdings["A"]?.quantity, Decimal.parse("0.0000000000000001"))
  }

  func testMixedSaleAndTransferReceiveTheirShareOfTheCombinedCost() throws {
    for date in ["01/01/2025", "01/03/2025"] {
      let input = try InputParser.parse(content: """
      BUY 01/01/2025 A 1 11 0
      BUY 01/01/2025 A 1 11 0
      BUY 01/01/2025 A 1 11 0
      SELL \(date) A 1 20 0
      SPOUSEOUT \(date) A 2
      """)
      let result = try CGTEngine.calculate(inputData: input)
      let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
      XCTAssertEqual(disposal.rawAllowableCosts, 11)
      XCTAssertEqual(disposal.gain, 9)
      XCTAssertEqual(result.spouseTransfersOut.first?.costBasis, 22)
    }
  }

  func testClosingErrorsFollowAssetOrderThenDate() throws {
    for secondDate in ["02/07/2022", "03/07/2022"] {
      let input = [
        "BUY 01/07/2022 B 1 1 0", "BUY 01/07/2022 A 1 1 0",
        "CAPRETURN 02/07/2022 B 1 3", "CAPRETURN \(secondDate) A 1 2"
      ]
      for rows in [input, Array(input.reversed())] {
        let data = try InputParser.parse(content: rows.joined(separator: "\n"))
        XCTAssertThrowsError(try CGTEngine.calculate(inputData: data)) { error in
          guard case CalculationError.unsupportedCapitalReturn(let asset, let date, _, _) = error else {
            return XCTFail("Unexpected error \(error)")
          }
          XCTAssertEqual(asset, "A")
          XCTAssertEqual(DateParser.format(date), secondDate)
        }
      }
    }
  }

  func testSessionRunsDoNotReuseMutationsOrPartialResults() throws {
    let buy = TestSupport.buy("01/01/2021", "B", 3, 10, 0)
    let sell = TestSupport.sell("01/02/2021", "B", 1, 20, 0)
    let good = try CalculationSession(transactions: [buy, sell], calculationEvents: [])
    let bad = try CalculationSession(
      transactions: [buy, sell, TestSupport.sell("02/02/2021", "B", 4, 20, 0)],
      calculationEvents: [])
    for _ in 0 ..< 2 {
      let output = try good.run()
      XCTAssertEqual(output.disposals.count, 1)
      XCTAssertEqual(output.holdings["B"]?.quantity, 2)
      XCTAssertEqual(output.holdings["B"]?.costBasis, 20)
      XCTAssertThrowsError(try bad.run()) { error in
        guard case CalculationError.insufficientShares(_, _, _, let matched) = error else { return XCTFail("\(error)") }
        XCTAssertEqual(matched, 2)
      }
    }
  }

  func testScheduleLimitsWindowAndIndexesFutureReservations() {
    let purchases = ["01", "02", "31"].map { TestSupport.buy("\($0)/01/2020", "A", 10, 1, 0) }
    let next = TestSupport.buy("01/02/2020", "A", 10, 2, 0)
    let sale = TestSupport.sell("31/01/2020", "A", 2, 20, 0)
    let transfer = TestSupport.spouseOut("31/01/2020", "A", 1)
    let schedule = AssetSchedule(buys: [next] + purchases, outbounds: [sale, transfer], events: [])
    let days = schedule.candidates(from: purchases[0].date, through: sale.date)
    XCTAssertEqual(days.map(\.date), purchases.map(\.date))
    XCTAssertEqual(days.map(\.reserved), [0, 0, 3])
    XCTAssertEqual(days.first?.nextOutbound, sale.date)
    XCTAssertNil(days.last?.nextOutbound)
  }

  func testReplaySharesAPurchaseAcrossOutboundsAndRecordsOnlyTheClosingIncome() throws {
    let text = """
    BUY 01/01/2024 F 10 10 0
    SELL 01/02/2024 F 3 12 0
    BUY 05/02/2024 F 3 10 0
    BUY 05/02/2024 F 3 14 0
    SELL 05/02/2024 F 1 12 0
    ERI 05/02/2024 F 1
    SELL 01/04/2024 F 12 12 0
    """
    for mode in [RoundingMode.perDisposal, .aggregate] {
      for order in [text, text.split(separator: "\n").reversed().joined(separator: "\n")] {
        let input = try InputParser.parse(content: order)
        let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
        let income = try XCTUnwrap(result.eriAdjustments.values.first)
        // Only two purchases at the day's £12 average join the £100 pool. Income adds £12 more.
        XCTAssertEqual(income.eligibleUnits, 12)
        XCTAssertEqual(income.amount, 12)
        XCTAssertEqual(income.appliedDate, TestSupport.date("01/04/2024"))
        XCTAssertEqual(result.taxYearSummaries.flatMap(\.disposals).map(\.rawAllowableCosts), [36, 12, 136])
        XCTAssertEqual(result.taxYearSummaries.first?.totalGain, 8)
        XCTAssertEqual(result.holdings["F"]?.quantity, 0)
      }
    }
  }

  func testLegacyExitCorrectionPrecedesTheClosingIncomeSnapshot() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 F 3 8 0
    SPLIT 01/02/2024 F 0.3333333333333334
    SELL 01/02/2024 F 1 10 0
    ERI 01/02/2024 F 1
    BUY 02/02/2024 F 1 10 0
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    XCTAssertEqual(result.eriAdjustments.values.first?.eligibleUnits, 1)
    XCTAssertEqual(result.holdings["F"]?.quantity, 1)
    XCTAssertEqual(result.holdings["F"]?.costBasis, 25)
  }
}
