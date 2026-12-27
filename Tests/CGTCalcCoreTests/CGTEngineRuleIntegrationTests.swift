@testable import CGTCalcCore
import XCTest

final class CGTEngineRuleIntegrationTests: XCTestCase {
  func testSection104PartialSell() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.buy("01/01/2019", "TEST", 100, 10.0, 0),
      TestSupport.sell("01/06/2019", "TEST", 25, 15.0, 0)
    ], assetEvents: [])

    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    let disposal = try XCTUnwrap(summary.disposals.first)
    XCTAssertEqual(disposal.gain, 125)
  }

  func testSameDaySellsAreMergedBeforeRounding() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.sell("28/10/2018", "TEST", 10, 7, 12.5),
      TestSupport.sell("28/10/2018", "TEST", 10, 9, 2),
      TestSupport.buy("28/08/2018", "TEST", 10, 5, 12.5),
      TestSupport.buy("28/08/2018", "TEST", 10, 10, 2),
      TestSupport.buy("28/08/2018", "TEST", 10, 8, 2)
    ], assetEvents: [])

    XCTAssertEqual(result.taxYearSummaries.count, 1)
    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    XCTAssertEqual(summary.disposals.count, 1)

    let disposal = try XCTUnwrap(summary.disposals.first)
    XCTAssertEqual(disposal.sellTransaction.quantity, 20)
    XCTAssertEqual(disposal.sellTransaction.price, 8, accuracy: 0.00001)
    XCTAssertEqual(disposal.sellTransaction.expenses, 14.5, accuracy: 0.00001)
    XCTAssertEqual(disposal.gain, -19)
  }

  func testBedAndBreakfast30DayRule() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.buy("01/01/2019", "TEST", 1000, 3.0, 0),
      TestSupport.sell("01/06/2019", "TEST", 500, 5.0, 0),
      TestSupport.buy("08/06/2019", "TEST", 500, 5.0, 0)
    ], assetEvents: [])

    XCTAssertEqual(result.taxYearSummaries.count, 1)
    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    let disposal = try XCTUnwrap(summary.disposals.first)
    XCTAssertFalse(disposal.bedAndBreakfastMatches.isEmpty)
  }

  func testCapitalReturnReducesSection104CostBasis() throws {
    let result = try CGTEngine.calculate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 100, 10.0, 0),
        TestSupport.sell("01/06/2019", "TEST", 100, 12.0, 0)
      ],
      assetEvents: [
        TestSupport.capReturn("01/03/2019", "TEST", 100, 50.0)
      ])

    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    let disposal = try XCTUnwrap(summary.disposals.first)
    XCTAssertEqual(disposal.gain, 250)
  }

  func testDividendIncreasesSection104CostBasis() throws {
    let result = try CGTEngine.calculate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 100, 10.0, 0),
        TestSupport.sell("01/06/2019", "TEST", 100, 12.0, 0)
      ],
      assetEvents: [
        TestSupport.dividend("01/03/2019", "TEST", 100, 50.0)
      ])

    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    let disposal = try XCTUnwrap(summary.disposals.first)
    XCTAssertEqual(disposal.gain, 150)
  }

  func testInvalidAssetEventAmountThrows() {
    XCTAssertThrowsError(try CGTEngine.calculate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 100, 10.0, 0)
      ],
      assetEvents: [
        TestSupport.capReturn("01/03/2019", "TEST", 99, 50.0)
      ])) { error in
        guard case CalculationError
          .invalidAssetEventAmount(let asset, let date, let type, let expected, let actual) = error
        else {
          return XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(asset, "TEST")
        XCTAssertEqual(DateParser.format(date), "01/03/2019")
        XCTAssertEqual(type, .capitalReturn)
        XCTAssertEqual(expected, 100)
        XCTAssertEqual(actual, 99)
      }
  }

  func testSellWithoutPriorBuyThrows() {
    XCTAssertThrowsError(try CGTEngine.calculate(
      transactions: [TestSupport.sell("01/06/2019", "TEST", 50, 15.0, 0)],
      assetEvents: []))
    { error in
      guard case CalculationError.insufficientShares(let asset, let date, let requested, let matched) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(asset, "TEST")
      XCTAssertEqual(DateParser.format(date), "01/06/2019")
      XCTAssertEqual(requested, 50)
      XCTAssertEqual(matched, 0)
    }
  }

  func testUnsupportedLaterAcquisitionFallbackThrowsSpecificError() {
    XCTAssertThrowsError(try CGTEngine.calculate(
      transactions: [
        TestSupport.sell("01/01/2020", "TEST", 10, 10, 0),
        TestSupport.buy("15/02/2020", "TEST", 10, 3, 0)
      ],
      assetEvents: []))
    { error in
      guard case CalculationError.unsupportedLaterAcquisitionIdentification(
        let asset,
        let date,
        let requested,
        let matched,
        let firstLaterAcquisitionDate) = error
      else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(asset, "TEST")
      XCTAssertEqual(DateParser.format(date), "01/01/2020")
      XCTAssertEqual(requested, 10)
      XCTAssertEqual(matched, 0)
      XCTAssertEqual(DateParser.format(firstLaterAcquisitionDate), "15/02/2020")
    }
  }

  func testPre2008InputDateThrowsUnsupportedScopeError() {
    XCTAssertThrowsError(try CGTEngine.calculate(
      transactions: [
        TestSupport.buy("01/01/2007", "TEST", 100, 1, 0),
        TestSupport.sell("01/06/2020", "TEST", 100, 2, 0)
      ],
      assetEvents: []))
    { error in
      guard case CalculationError.unsupportedInputDate(let date, let minimumDate) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(DateParser.format(date), "01/01/2007")
      XCTAssertEqual(DateParser.format(minimumDate), "06/04/2008")
    }
  }

  func testTransactionSourceOrderIntMaxThrowsOverflowError() {
    let buy = Transaction(
      sourceOrder: Int.max,
      type: .buy,
      date: TestSupport.date("01/01/2020"),
      asset: "TEST",
      quantity: 1,
      price: 1,
      expenses: 0)

    XCTAssertThrowsError(try CGTEngine.calculate(transactions: [buy], assetEvents: [])) { error in
      guard case CalculationError.sourceOrderOverflow(let kind) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(kind, "transactions")
    }
  }

  func testAssetEventSourceOrderIntMaxThrowsOverflowError() throws {
    let buy = TestSupport.buy("01/01/2020", "TEST", 1, 1, 0)
    let dividend = try AssetEvent(
      sourceOrder: Int.max,
      type: .dividend,
      date: TestSupport.date("02/01/2020"),
      asset: "TEST",
      distributionAmount: 1,
      distributionValue: 1)

    XCTAssertThrowsError(try CGTEngine.calculate(transactions: [buy], assetEvents: [dividend])) { error in
      guard case CalculationError.sourceOrderOverflow(let kind) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(kind, "asset events")
    }
  }

  func testExampleFromReadme() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.buy("05/12/2019", "GB00B41YBW71", 500, 4.7012, 2),
      TestSupport.sell("28/11/2019", "GB00B41YBW71", 2000, 4.6702, 12.5),
      TestSupport.buy("28/08/2018", "GB00B41YBW71", 1000, 4.1565, 12.5),
      TestSupport.buy("01/03/2018", "GB00B41YBW71", 1000, 3.6093, 2)
    ], assetEvents: [])

    XCTAssertEqual(result.taxYearSummaries.count, 1)
    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    XCTAssertEqual(summary.totalGain, 1140)
    XCTAssertEqual(summary.taxableGain, 0)
    let disposal = try XCTUnwrap(summary.disposals.first)
    XCTAssertFalse(disposal.bedAndBreakfastMatches.isEmpty)
  }

  func testPartialRebuyCanBeSharedAcrossEarlierDisposals() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.sell("18/08/2016", "NASDAQ:META", 107, 94.26, 7.02),
      TestSupport.buy("15/08/2016", "NASDAQ:META", 107, 96.28, 0),
      TestSupport.sell("29/07/2016", "NASDAQ:META", 106, 94.71, 6.99),
      TestSupport.buy("15/05/2016", "NASDAQ:META", 106, 82.47, 0)
    ], assetEvents: [])

    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    XCTAssertEqual(summary.disposals.map(\.gain), [-174, 1240])
  }

  func testSameDayAcquisitionUsesAggregatedCostForPartialDisposal() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.buy("01/01/2020", "TEST", 10, 1, 100),
      TestSupport.buy("01/01/2020", "TEST", 10, 100, 0),
      TestSupport.sell("01/01/2020", "TEST", 10, 100, 0)
    ], assetEvents: [])

    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    let disposal = try XCTUnwrap(summary.disposals.first)
    XCTAssertEqual(disposal.gain, 445)

    let holding = try XCTUnwrap(result.holdings["TEST"])
    XCTAssertEqual(holding.quantity, 10, accuracy: 0.00001)
    XCTAssertEqual(holding.costBasis, 555, accuracy: 0.00001)
  }

  func testFinalHoldingsIncludeAssetsWithoutDisposals() throws {
    let result = try CGTEngine.calculate(
      transactions: [TestSupport.buy("01/01/2020", "KEEP", 20, 5, 1)],
      assetEvents: [TestSupport.dividend("15/01/2020", "KEEP", 20, 10)])

    XCTAssertTrue(result.taxYearSummaries.isEmpty)
    let holding = try XCTUnwrap(result.holdings["KEEP"])
    XCTAssertEqual(holding.quantity, 20, accuracy: 0.00001)
    XCTAssertEqual(holding.costBasis, 111, accuracy: 0.00001)
  }

  func testFinalHoldingsIncludeUnmatchedSameDayBuysOnLastDisposalDate() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.buy("01/01/2020", "TEST", 100, 1, 0),
      TestSupport.sell("10/01/2020", "TEST", 70, 2, 0),
      TestSupport.buy("20/01/2020", "TEST", 80, 1.5, 0),
      TestSupport.sell("20/01/2020", "TEST", 50, 3, 0)
    ], assetEvents: [])

    let holding = try XCTUnwrap(result.holdings["TEST"])
    XCTAssertEqual(holding.quantity, 60, accuracy: 0.00001)
    XCTAssertEqual(holding.costBasis, 60, accuracy: 0.00001)
  }

  func testSpouseOutUsesSection104CostBasisAndDoesNotCreateDisposal() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.buy("01/01/2020", "TEST", 100, 10, 0),
      TestSupport.spouseOut("01/02/2020", "TEST", 40)
    ], assetEvents: [])

    XCTAssertTrue(result.taxYearSummaries.isEmpty)
    XCTAssertEqual(result.spouseTransfersOut.count, 1)
    let transfer = try XCTUnwrap(result.spouseTransfersOut.first)
    XCTAssertEqual(transfer.transaction.quantity, 40, accuracy: 0.00001)
    XCTAssertEqual(transfer.costBasis, 400, accuracy: 0.00001)
    XCTAssertEqual(transfer.averageCost, 10, accuracy: 0.00001)

    let holding = try XCTUnwrap(result.holdings["TEST"])
    XCTAssertEqual(holding.quantity, 60, accuracy: 0.00001)
    XCTAssertEqual(holding.costBasis, 600, accuracy: 0.00001)
  }

  func testSpouseInAddsToPoolForFutureDisposalMatching() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.buy("01/01/2020", "TEST", 100, 10, 0),
      TestSupport.spouseOut("01/02/2020", "TEST", 40),
      TestSupport.spouseIn("01/03/2020", "TEST", 20, 10),
      TestSupport.sell("01/04/2020", "TEST", 30, 12, 0)
    ], assetEvents: [])

    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    let disposal = try XCTUnwrap(summary.disposals.first)
    XCTAssertEqual(disposal.gain, 60)

    let holding = try XCTUnwrap(result.holdings["TEST"])
    XCTAssertEqual(holding.quantity, 50, accuracy: 0.00001)
    XCTAssertEqual(holding.costBasis, 500, accuracy: 0.00001)
  }

  func testSpouseOutUsesSameDayAcquisitionPriorityBeforeSection104Pool() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.buy("01/01/2020", "TEST", 100, 1, 0),
      TestSupport.buy("01/02/2020", "TEST", 10, 100, 0),
      TestSupport.spouseOut("01/02/2020", "TEST", 10)
    ], assetEvents: [])

    XCTAssertEqual(result.spouseTransfersOut.count, 1)
    let transfer = try XCTUnwrap(result.spouseTransfersOut.first)
    XCTAssertEqual(transfer.costBasis, 1000, accuracy: 0.00001)
    XCTAssertEqual(transfer.averageCost, 100, accuracy: 0.00001)

    let holding = try XCTUnwrap(result.holdings["TEST"])
    XCTAssertEqual(holding.quantity, 100, accuracy: 0.00001)
    XCTAssertEqual(holding.costBasis, 100, accuracy: 0.00001)
  }

  func testSpouseOutUsesThirtyDayAcquisitionPriorityBeforeSection104Pool() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.buy("01/01/2020", "TEST", 100, 1, 0),
      TestSupport.spouseOut("01/02/2020", "TEST", 40),
      TestSupport.buy("15/02/2020", "TEST", 40, 100, 0)
    ], assetEvents: [])

    XCTAssertEqual(result.spouseTransfersOut.count, 1)
    let transfer = try XCTUnwrap(result.spouseTransfersOut.first)
    XCTAssertEqual(transfer.costBasis, 4000, accuracy: 0.00001)
    XCTAssertEqual(transfer.averageCost, 100, accuracy: 0.00001)

    let holding = try XCTUnwrap(result.holdings["TEST"])
    XCTAssertEqual(holding.quantity, 100, accuracy: 0.00001)
    XCTAssertEqual(holding.costBasis, 100, accuracy: 0.00001)
  }

  func testSpouseOutRespectsFutureBuyReservedForLaterSameDaySell() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.buy("01/01/2020", "TEST", 100, 1, 0),
      TestSupport.spouseOut("10/01/2020", "TEST", 70),
      TestSupport.buy("20/01/2020", "TEST", 60, 1.5, 0),
      TestSupport.sell("20/01/2020", "TEST", 50, 3, 0)
    ], assetEvents: [])

    XCTAssertEqual(result.spouseTransfersOut.count, 1)
    let transfer = try XCTUnwrap(result.spouseTransfersOut.first)
    XCTAssertEqual(transfer.costBasis, 75, accuracy: 0.00001)
    XCTAssertEqual(transfer.averageCost, 75.0 / 70.0, accuracy: 0.00001)

    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    let disposal = try XCTUnwrap(summary.disposals.first)
    XCTAssertEqual(disposal.gain, 75)
    XCTAssertEqual(disposal.bedAndBreakfastMatches.map(\.buyDateQuantity), [50])

    let holding = try XCTUnwrap(result.holdings["TEST"])
    XCTAssertEqual(holding.quantity, 40, accuracy: 0.00001)
    XCTAssertEqual(holding.costBasis, 40, accuracy: 0.00001)
  }

  func testSameDaySellAndSpouseOutUseCombinedIdentificationRegardlessOfSourceOrder() throws {
    let sellFirstResult = try CGTEngine.calculate(transactions: [
      TestSupport.buy("01/01/2020", "TEST", 100, 1, 0),
      TestSupport.buy("01/02/2020", "TEST", 100, 10, 0),
      TestSupport.sell("01/02/2020", "TEST", 100, 20, 0),
      TestSupport.spouseOut("01/02/2020", "TEST", 100)
    ], assetEvents: [])

    let spouseFirstResult = try CGTEngine.calculate(transactions: [
      TestSupport.buy("01/01/2020", "TEST", 100, 1, 0),
      TestSupport.buy("01/02/2020", "TEST", 100, 10, 0),
      TestSupport.spouseOut("01/02/2020", "TEST", 100),
      TestSupport.sell("01/02/2020", "TEST", 100, 20, 0)
    ], assetEvents: [])

    let sellFirstSummary = try XCTUnwrap(sellFirstResult.taxYearSummaries.first)
    let spouseFirstSummary = try XCTUnwrap(spouseFirstResult.taxYearSummaries.first)
    let sellFirstDisposal = try XCTUnwrap(sellFirstSummary.disposals.first)
    let spouseFirstDisposal = try XCTUnwrap(spouseFirstSummary.disposals.first)

    XCTAssertEqual(sellFirstDisposal.gain, spouseFirstDisposal.gain, accuracy: 0.00001)
    XCTAssertEqual(sellFirstDisposal.gain, 1450, accuracy: 0.00001)

    let sellFirstTransfer = try XCTUnwrap(sellFirstResult.spouseTransfersOut.first)
    let spouseFirstTransfer = try XCTUnwrap(spouseFirstResult.spouseTransfersOut.first)
    XCTAssertEqual(sellFirstTransfer.costBasis, spouseFirstTransfer.costBasis, accuracy: 0.00001)
    XCTAssertEqual(sellFirstTransfer.costBasis, 550, accuracy: 0.00001)
    XCTAssertEqual(sellFirstTransfer.averageCost, 5.5, accuracy: 0.00001)

    let sellFirstHolding = try XCTUnwrap(sellFirstResult.holdings["TEST"])
    let spouseFirstHolding = try XCTUnwrap(spouseFirstResult.holdings["TEST"])
    XCTAssertEqual(sellFirstHolding.quantity, 0, accuracy: 0.00001)
    XCTAssertEqual(spouseFirstHolding.quantity, 0, accuracy: 0.00001)
    XCTAssertEqual(sellFirstHolding.costBasis, 0, accuracy: 0.00001)
    XCTAssertEqual(spouseFirstHolding.costBasis, 0, accuracy: 0.00001)
  }

  func testPostBuyDividendIsNotDoubleCountedAcrossThirtyDayAndLaterSection104Disposals() throws {
    let result = try CGTEngine.calculate(transactions: [
      TestSupport.buy("01/01/2020", "TEST", 100, 10, 0),
      TestSupport.sell("01/06/2020", "TEST", 50, 20, 0),
      TestSupport.buy("10/06/2020", "TEST", 50, 12, 0),
      TestSupport.sell("20/06/2020", "TEST", 50, 25, 0)
    ], assetEvents: [
      TestSupport.dividend("30/06/2020", "TEST", 50, 100)
    ])

    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    XCTAssertEqual(summary.disposals.map(\.gain), [400, 750])

    let holding = try XCTUnwrap(result.holdings["TEST"])
    XCTAssertEqual(holding.quantity, 50, accuracy: 0.00001)
    XCTAssertEqual(holding.costBasis, 600, accuracy: 0.00001)
  }

  /// https://github.com/mattjgalloway/cgtcalc/issues/38
  func testIssue38DividendOnRebuyDoesNotReduceEarlierTaxYearGain() throws {
    let input = try InputParser.parse(content: """
    BUY 12/02/2023 EQGB 150 210.45 5
    BUY 18/03/2023 EQGB 100 247.8 5
    SELL 04/04/2024 EQGB 120 305.6 5
    BUY 20/04/2024 EQGB 50 299.2 5
    SELL 15/03/2025 EQGB 80 318.4 5
    BUY 15/01/2026 EQGB 80 318.4 5
    DIVIDEND 30/09/2023 EQGB 250 272.6
    DIVIDEND 30/09/2024 EQGB 180 270.27
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let disposals = result.taxYearSummaries.flatMap(\.disposals)
    let aprilSale = try XCTUnwrap(disposals.first)
    let marchSale = try XCTUnwrap(disposals.last)
    let rebuy = try XCTUnwrap(aprilSale.bedAndBreakfastMatches.first)

    XCTAssertEqual(disposals.count, 2)
    XCTAssertEqual(rebuy.quantity, 50)
    XCTAssertEqual(rebuy.cost, 14965)
    XCTAssertEqual(rebuy.eventAdjustment, 0)
    XCTAssertEqual(aprilSale.rawGain, Decimal.parse("5845.572"))
    XCTAssertEqual(aprilSale.gain, 5845)
    XCTAssertEqual(marchSale.rawGain, Decimal.parse("7225.248"))
    XCTAssertEqual(marchSale.gain, 7225)
  }

  /// Also cover the entitlement date falling between the sale and buyback in issue #38.
  func testIssue38DividendBetweenSaleAndRebuyUsesUnitsActuallyHeld() throws {
    let input = try InputParser.parse(content: """
    BUY 01/04/2024 FUND 100 10 0
    SELL 20/09/2024 FUND 40 15 0
    DIVIDEND 30/09/2024 FUND 60 60
    BUY 05/10/2024 FUND 40 14 0
    SELL 01/03/2025 FUND 20 15 0
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let disposals = result.taxYearSummaries.flatMap(\.disposals)
    let septemberSale = try XCTUnwrap(disposals.first)
    let marchSale = try XCTUnwrap(disposals.last)
    let rebuy = try XCTUnwrap(septemberSale.bedAndBreakfastMatches.first)
    let laterPoolMatch = try XCTUnwrap(marchSale.section104Matches.first)

    XCTAssertEqual(disposals.count, 2)
    XCTAssertEqual(rebuy.quantity, 40)
    XCTAssertEqual(rebuy.eventAdjustment, 0)
    XCTAssertEqual(septemberSale.rawGain, 40)
    XCTAssertEqual(laterPoolMatch.poolQuantity, 100)
    XCTAssertEqual(laterPoolMatch.poolCost, 1060)
    XCTAssertEqual(marchSale.rawGain, 88)
  }
}
