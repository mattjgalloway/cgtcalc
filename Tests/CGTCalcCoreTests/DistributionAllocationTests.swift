@testable import CGTCalcCore
import XCTest

/// Engine-level smoke tests. Detailed rule behavior lives in focused unit-test files.
final class DistributionAllocationTests: XCTestCase {
  func testEqualisationCancelsCommissionWithoutCreatingCarriedLosses() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 F 1 8 0
    SELL 02/01/2024 F 1 10 0
    BUY 03/01/2024 F 3 10 1
    CAPRETURN 04/01/2024 F 3 1
    BUY 01/06/2024 G 1 1 0
    SELL 01/07/2024 G 1 3002 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
      let year = try XCTUnwrap(result.taxYearSummaries.first)
      let sale = try XCTUnwrap(year.disposals.first)
      XCTAssertEqual(sale.rawAllowableCosts, 10)
      XCTAssertEqual(sale.rawGain, 0)
      XCTAssertEqual(sale.bedAndBreakfastMatches.first?.cost, 10)
      XCTAssertEqual(year.lossCarryForward, 0)
      XCTAssertEqual(result.taxYearSummaries.last?.taxableGain, 1)
      XCTAssertEqual(result.holdings["F"]?.costBasis, 28)
    }
  }

  func testComplementaryReturnSettlesTheUnmatchedPoolCost() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 F 1 10 0
    SELL 02/01/2024 F 1 10 0
    BUY 03/01/2024 F 3 10 1
    CAPRETURN 04/01/2024 F 3 1
    SELL 01/03/2024 F 2 10 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
      let year = try XCTUnwrap(result.taxYearSummaries.first)
      XCTAssertEqual(year.disposals.last?.rawAllowableCosts, 20)
      XCTAssertEqual(year.taxReturnMath.exact.allowableCosts, 30)
      XCTAssertEqual(year.totalLoss, 0)
      XCTAssertEqual(result.holdings["F"]?.costBasis, 10)
    }
  }

  func testThirtyMatchedSalesCancelCommissionIncludingDayThirty() throws {
    let sales = (2 ... 31).map { String(format: "SELL %02d/01/2024 F 1 10 0", $0) }
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 F 30 10 0
    \(sales.joined(separator: "\n"))
    BUY 01/02/2024 F 30 10 1
    CAPRETURN 02/02/2024 F 30 1
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
      let year = try XCTUnwrap(result.taxYearSummaries.first)
      XCTAssertEqual(year.disposals.count, 30)
      XCTAssertTrue(year.disposals.allSatisfy { $0.rawGain == 0 })
      let matches = year.disposals.flatMap(\.bedAndBreakfastMatches)
      XCTAssertEqual(matches.count, 30)
      XCTAssertEqual(matches.reduce(0) { $0 + $1.eventAdjustment }, -1)
      XCTAssertEqual(year.totalLoss, 0)
      XCTAssertEqual(year.lossCarryForward, 0)
      XCTAssertEqual(result.holdings["F"]?.costBasis, 300)
    }
  }

  func testExactNetSharePreservesUnequalValuesAcrossTaxYearsAndReservations() throws {
    for (value, gain) in [("1", "0"), ("0.999999999997", "-0.000000000001"), ("1.000000000003", "0.000000000001")] {
      let input = try InputParser.parse(content: """
      BUY 01/04/2024 F 2 8 0
      SELL 05/04/2024 F 1 10 0
      SELL 06/04/2024 F 1 10 0
      BUY 06/04/2024 F 3 10 1
      CAPRETURN 07/04/2024 F 3 \(value)
      """)
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
        let years = result.taxYearSummaries
        XCTAssertEqual(years.count, 2)
        let expected = try XCTUnwrap(Decimal.parse(gain))
        for year in years {
          XCTAssertEqual(year.disposals.first?.rawGain, expected)
          XCTAssertEqual(year.totalLoss, expected < 0 ? 1 : 0)
        }
        XCTAssertEqual(result.holdings["F"]?.costBasis, 26 - expected)
      }
    }
  }

  func testConsolidationLeavesNoCapitalReturnInThePoolAfterThreeMatches() throws {
    for (ratio, amount) in [("3:1", "1"), ("13:1", "0.2307692308")] {
      for (fee, salePrice, gain) in [(0, 11, 4), (1, 10, 0)] {
        let input = try InputParser.parse(content: """
        BUY 01/01/2024 F 3 8 0
        SELL 02/01/2024 F 1 \(salePrice) 0
        SELL 03/01/2024 F 1 \(salePrice) 0
        SELL 04/01/2024 F 1 \(salePrice) 0
        BUY 05/01/2024 F 3 10 \(fee)
        RESTRUCT 06/01/2024 F \(ratio)
        CAPRETURN 07/01/2024 F \(amount) 1
        """)
        for mode in [RoundingMode.perDisposal, .aggregate] {
          let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
          let year = try XCTUnwrap(result.taxYearSummaries.first)
          let matches = year.disposals.flatMap(\.bedAndBreakfastMatches)
          XCTAssertEqual(matches.count, 3)
          XCTAssertEqual(matches.reduce(0) { $0 + $1.eventAdjustment }, -1)
          XCTAssertEqual(matches.reduce(0) { $0 + $1.cost }, Decimal(29 + fee))
          XCTAssertEqual(result.holdings["F"]?.costBasis, 24)
          XCTAssertEqual(year.totalLoss, 0)
          if mode == .aggregate { XCTAssertEqual(year.totalGain, Decimal(gain)) }
          if fee == 1 { XCTAssertTrue(year.disposals.allSatisfy { $0.rawGain == 0 }) }
        }
      }
    }
  }

  func testPartialMatchAfterConsolidationRetainsItsExactNetCost() throws {
    for (ratio, amount) in [("3:1", "1"), ("7:1", "0.428571429"), ("13:1", "0.2307692308")] {
      let input = try InputParser.parse(content: """
      BUY 01/01/2024 F 1 8 0
      SELL 02/01/2024 F 1 10 0
      BUY 03/01/2024 F 3 10 1
      RESTRUCT 04/01/2024 F \(ratio)
      CAPRETURN 05/01/2024 F \(amount) 1
      """)
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
        XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawGain, 0)
        XCTAssertEqual(result.holdings["F"]?.costBasis, 28)
      }
    }
  }

  func testRealFractionAfterConsolidationKeepsItsShareOfTheReturn() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 F 3 8 0
    SELL 02/01/2024 F 3 10 0
    BUY 03/01/2024 F 3.00003 10 0
    RESTRUCT 04/01/2024 F 3:1
    CAPRETURN 05/01/2024 F 1.00001 1.00001
    """)
    let result = try CGTEngine.calculate(inputData: input)
    let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
    XCTAssertEqual(sale.bedAndBreakfastMatches.first?.eventAdjustment, -1)
    XCTAssertEqual(result.holdings["F"]?.costBasis, Decimal.parse("24.00029"))
  }

  func testFinalMatchedDestinationReceivesRepeatingCapitalReturnResidual() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 0.0003 500000 0
    SELL 01/06/2020 TEST 0.0001 2000000 0
    SELL 02/06/2020 TEST 0.0001 2000000 0
    SELL 03/06/2020 TEST 0.0001 2000000 0
    BUY 10/06/2020 TEST 0.0003 500000 0
    CAPRETURN 15/06/2020 TEST 0.0002 100
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let adjustments = result.taxYearSummaries
      .flatMap(\.disposals)
      .sorted { $0.sellTransaction.date < $1.sellTransaction.date }
      .compactMap { $0.bedAndBreakfastMatches.first?.eventAdjustment }

    XCTAssertEqual(adjustments, try [
      XCTUnwrap(Decimal.parse("-33.3333333333")),
      XCTUnwrap(Decimal.parse("-33.3333333333")),
      XCTUnwrap(Decimal.parse("-33.3333333334"))
    ])
    XCTAssertEqual(adjustments.reduce(Decimal(0), +), -100)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 150)
  }

  func testRepeatingOneThirdCapitalReturnUsesExactMonetaryAllocation() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 0.0003 1000000 0
    SELL 01/06/2020 TEST 0.0001 2000000 0
    BUY 10/06/2020 TEST 0.0001 1000000 0
    CAPRETURN 15/06/2020 TEST 0.0002 90
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)

    XCTAssertEqual(disposal.bedAndBreakfastMatches.first?.eventAdjustment, -30)
    XCTAssertEqual(disposal.rawAllowableCosts, 70)
    XCTAssertEqual(disposal.rawGain, 130)
    XCTAssertEqual(disposal.gain, 130)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 240)
  }

  func testDividendValueStaysInPoolWithPartlyMatchedRebuy() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 0.0003 1000000 0
    SELL 01/06/2020 TEST 0.0001 2000000 0
    BUY 10/06/2020 TEST 0.0001 1000000 0
    DIVIDEND 15/06/2020 TEST 0.0002 90
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)

    XCTAssertEqual(disposal.bedAndBreakfastMatches.first?.eventAdjustment, 0)
    XCTAssertEqual(disposal.rawAllowableCosts, 100)
    XCTAssertEqual(disposal.rawGain, 100)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 390)
  }

  func testAllocationPrecisionPreservesGenuineValuesAroundWholePoundBoundary() throws {
    let belowInput = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 0.0003 1000000 0
    SELL 01/06/2020 TEST 0.0001 2000000 0
    BUY 10/06/2020 TEST 0.0001 1000000 0
    CAPRETURN 15/06/2020 TEST 0.0002 89.999997
    """)
    let aboveInput = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 0.0003 1000000 0
    SELL 01/06/2020 TEST 0.0001 2000000 0
    BUY 10/06/2020 TEST 0.0001 1000000 0
    CAPRETURN 15/06/2020 TEST 0.0002 90.000003
    """)

    let below = try XCTUnwrap(try CGTEngine.calculate(inputData: belowInput).taxYearSummaries.first?.disposals.first)
    let above = try XCTUnwrap(try CGTEngine.calculate(inputData: aboveInput).taxYearSummaries.first?.disposals.first)

    XCTAssertLessThan(try -XCTUnwrap(below.bedAndBreakfastMatches.first).eventAdjustment, 30)
    XCTAssertEqual(below.gain, 129)
    XCTAssertGreaterThan(try -XCTUnwrap(above.bedAndBreakfastMatches.first).eventAdjustment, 30)
    XCTAssertEqual(above.gain, 130)
  }

  func testToleratedDividendAmountStaysInPoolWithMatchesAcrossTaxYears() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 TEST 0.0002 500000 0
    SELL 20/03/2025 TEST 0.0001 2000000 0
    SELL 06/04/2025 TEST 0.0001 2000000 0
    BUY 10/04/2025 TEST 0.0002 500000 0
    DIVIDEND 15/04/2025 TEST 0.0001 100
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let disposals = result.taxYearSummaries
      .flatMap(\.disposals)
      .sorted { $0.sellTransaction.date < $1.sellTransaction.date }

    XCTAssertEqual(disposals.count, 2)
    XCTAssertEqual(disposals[0].bedAndBreakfastMatches.first?.eventAdjustment, 0)
    XCTAssertEqual(disposals[0].rawGain, 150)
    XCTAssertEqual(disposals[1].bedAndBreakfastMatches.first?.eventAdjustment, 0)
    XCTAssertEqual(disposals[1].rawGain, 150)
    XCTAssertEqual(result.holdings["TEST"]?.quantity, Decimal.parse("0.0002"))
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 200)
  }

  func testToleratedTinyDividendAmountStillCreditsFullValueToPool() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 0.0001 1000000 0
    SELL 01/06/2020 TEST 0.0001 2000000 0
    BUY 10/06/2020 TEST 0.0001 1000000 0
    DIVIDEND 15/06/2020 TEST 0.00001 100
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)

    XCTAssertEqual(disposal.rawGain, 100)
    XCTAssertEqual(disposal.bedAndBreakfastMatches.first?.eventAdjustment, 0)
    XCTAssertEqual(result.holdings["TEST"]?.quantity, Decimal.parse("0.0001"))
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 200)
  }

  func testRelativeToleranceAboveEligibleQuantityConservesDividendValue() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100000 1 0
    SELL 01/06/2020 TEST 50000 2 0
    BUY 10/06/2020 TEST 50000 1 0
    DIVIDEND 15/06/2020 TEST 100001 100
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
    let allocated = try XCTUnwrap(disposal.bedAndBreakfastMatches.first?.eventAdjustment)
    let poolIncrease = try XCTUnwrap(result.holdings["TEST"]?.costBasis) - 100000

    XCTAssertEqual(allocated, 0)
    XCTAssertEqual(poolIncrease, 100)
  }

  func testRelativeToleranceBelowEligibleQuantityConservesCapitalReturnValue() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100000 2 0
    SELL 01/06/2020 TEST 50000 3 0
    BUY 10/06/2020 TEST 50000 2 0
    CAPRETURN 15/06/2020 TEST 99999 100
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
    let allocatedReduction = try -XCTUnwrap(disposal.bedAndBreakfastMatches.first?.eventAdjustment)
    let poolReduction = try 200000 - XCTUnwrap(result.holdings["TEST"]?.costBasis)

    XCTAssertEqual(allocatedReduction + poolReduction, 100, accuracy: 0.0000001)
  }

  func testMultipleMatchesCannotCollectAnyDividendValue() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 0.0002 500000 0
    SELL 01/06/2020 TEST 0.0001 2000000 0
    SELL 02/06/2020 TEST 0.0001 2000000 0
    BUY 10/06/2020 TEST 0.0002 500000 0
    DIVIDEND 15/06/2020 TEST 0.0001 100
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let allocated = result.taxYearSummaries
      .flatMap(\.disposals)
      .flatMap(\.bedAndBreakfastMatches)
      .reduce(Decimal(0)) { $0 + $1.eventAdjustment }

    XCTAssertEqual(allocated, 0)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 200)
  }

  func testMultipleSameDayDividendRowsMatchSingleAggregatedEvent() throws {
    let splitRows = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 10 0
    SELL 01/06/2020 TEST 100 20 0
    BUY 10/06/2020 TEST 100 10 0
    DIVIDEND 15/06/2020 TEST 50 5
    DIVIDEND 15/06/2020 TEST 50 5
    """)
    let aggregatedRow = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 10 0
    SELL 01/06/2020 TEST 100 20 0
    BUY 10/06/2020 TEST 100 10 0
    DIVIDEND 15/06/2020 TEST 100 10
    """)

    let splitResult = try CGTEngine.calculate(inputData: splitRows)
    let aggregatedResult = try CGTEngine.calculate(inputData: aggregatedRow)
    let splitDisposal = try XCTUnwrap(splitResult.taxYearSummaries.first?.disposals.first)
    let aggregatedDisposal = try XCTUnwrap(aggregatedResult.taxYearSummaries.first?.disposals.first)

    XCTAssertEqual(splitDisposal.rawGain, 1000)
    XCTAssertEqual(splitDisposal.rawGain, aggregatedDisposal.rawGain)
    XCTAssertEqual(splitDisposal.bedAndBreakfastMatches.first?.eventAdjustment, 0)
    XCTAssertEqual(splitResult.holdings["TEST"]?.costBasis, 1010)
    XCTAssertEqual(splitResult.holdings["TEST"]?.costBasis, aggregatedResult.holdings["TEST"]?.costBasis)
  }

  func testMultipleSameDayCapitalReturnRowsMatchSingleAggregatedEvent() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 10 0
    SELL 01/06/2020 TEST 100 20 0
    BUY 10/06/2020 TEST 100 10 0
    CAPRETURN 15/06/2020 TEST 25 2
    CAPRETURN 15/06/2020 TEST 75 9
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)

    XCTAssertEqual(disposal.rawGain, 1011)
    XCTAssertEqual(disposal.bedAndBreakfastMatches.first?.eventAdjustment, -11)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 1000)
  }

  func testDividendValueIsConservedInSection104AfterThirtyDayMatch() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 10 0
    SELL 01/06/2020 TEST 50 20 0
    BUY 10/06/2020 TEST 50 12 0
    DIVIDEND 15/06/2020 TEST 100 100
    SELL 20/06/2020 TEST 50 25 0
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let disposals = result.taxYearSummaries.flatMap(\.disposals)
      .sorted { $0.sellTransaction.date < $1.sellTransaction.date }

    XCTAssertEqual(disposals.count, 2)
    XCTAssertEqual(disposals[0].rawGain, 400)
    XCTAssertEqual(disposals[0].bedAndBreakfastMatches.first?.eventAdjustment, 0)
    XCTAssertEqual(disposals[1].rawGain, 700)
    XCTAssertEqual(result.holdings["TEST"]?.quantity, 50)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 550)
  }

  func testCapitalReturnValueIsConservedAcrossThirtyDayMatchAndSection104() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 10 0
    SELL 01/06/2020 TEST 50 20 0
    BUY 10/06/2020 TEST 50 12 0
    CAPRETURN 15/06/2020 TEST 100 100
    SELL 20/06/2020 TEST 50 25 0
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let disposals = result.taxYearSummaries.flatMap(\.disposals)
      .sorted { $0.sellTransaction.date < $1.sellTransaction.date }

    XCTAssertEqual(disposals.count, 2)
    XCTAssertEqual(disposals[0].rawGain, 450)
    XCTAssertEqual(disposals[0].bedAndBreakfastMatches.first?.eventAdjustment, -50)
    XCTAssertEqual(disposals[1].rawGain, 775)
    XCTAssertEqual(result.holdings["TEST"]?.quantity, 50)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 475)
  }
}
