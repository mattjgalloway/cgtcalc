@testable import CGTCalcCore
import XCTest

/// Engine-level smoke tests. Detailed rule behavior lives in focused unit-test files.
final class DistributionAllocationTests: XCTestCase {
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
