@testable import CGTCalcCore
import XCTest

final class TaxReturnMathTests: XCTestCase {
  func testLossOutsideFractionRangeKeepsDecimalTotalsAcrossTheRateChange() throws {
    // The fee fits Decimal but its denominator exceeds the checked fraction range.
    let fee = Decimal(sign: .plus, exponent: -40, significand: 1)
    let rows = [
      TestSupport.buy("01/05/2024", "A", 3, 10.10, 0),
      TestSupport.sell("28/10/2024", "A", 1, 10.70, 0),
      TestSupport.sell("29/10/2024", "A", 1, 10.10, fee),
      TestSupport.sell("30/10/2024", "A", 1, 10.50, 0)
    ]
    for mode in [RoundingMode.aggregate, .perDisposal] {
      let result = try CGTEngine.calculate(transactions: rows, assetEvents: [], roundingMode: mode)
      let math = try XCTUnwrap(result.taxYearSummaries.first?.taxReturnMath)
      let split = try XCTUnwrap(math.specialRateSplit)
      XCTAssertEqual(math.exact.gains, 1)
      XCTAssertEqual(math.exact.losses, fee)
      XCTAssertEqual(math.proceeds, mode == .aggregate ? 31 : 30)
      XCTAssertEqual(math.allowableCosts, mode == .aggregate ? 31 : 30)
      XCTAssertEqual(math.totalGains, mode == .aggregate ? 1 : 0)
      XCTAssertEqual(math.totalLosses, 1)
      XCTAssertEqual(split.gainsToAndIncludingLabelDate, mode == .aggregate ? 0.60 : 0)
      XCTAssertEqual(split.gainsAfterLabelDate, mode == .aggregate ? 0.40 : 0)
      XCTAssertEqual(result.lossCarryForward, mode == .aggregate ? 0 : 1)
      // Adding the fee to £10.10 loses it, but deducting it after the cost preserves the loss.
      XCTAssertNoThrow(try CalculationResult(validating: result.taxYearSummaries, roundingMode: mode,
                                             transactions: rows, assetEvents: []))
    }
  }

  func testTaxReturnUsesPerDisposalRoundedValuesForTwoPenceGains() throws {
    let summary = try self.summary(
      for: """
      BUY 01/01/2020 A 2 1 0
      SELL 01/06/2020 A 1 1.99 0
      SELL 02/06/2020 A 1 1.99 0
      """,
      taxYearStart: 2020)

    XCTAssertEqual(summary.taxReturnMath.proceeds, 2)
    XCTAssertEqual(summary.taxReturnMath.allowableCosts, 2)
    XCTAssertEqual(summary.taxReturnMath.totalGains, 0)
    XCTAssertEqual(summary.taxReturnMath.totalLosses, 0)
  }

  func testTaxReturnUsesPerDisposalRoundedValuesForTwoPenceLosses() throws {
    let summary = try self.summary(
      for: """
      BUY 01/01/2020 A 2 1.99 0
      SELL 01/06/2020 A 1 1 0
      SELL 02/06/2020 A 1 1 0
      """,
      taxYearStart: 2020)

    XCTAssertEqual(summary.taxReturnMath.proceeds, 2)
    XCTAssertEqual(summary.taxReturnMath.allowableCosts, 2)
    XCTAssertEqual(summary.taxReturnMath.totalGains, 0)
    // Two 99p losses each floor to -£1 per disposal, so losses total £2.
    XCTAssertEqual(summary.taxReturnMath.totalLosses, 2)
  }

  func testTaxReturnUsesPerDisposalRoundedValuesForMixedPenceGainAndLoss() throws {
    let summary = try self.summary(
      for: """
      BUY 01/01/2020 A 2 1 0
      SELL 01/06/2020 A 1 1.99 0
      SELL 02/06/2020 A 1 0.01 0
      """,
      taxYearStart: 2020)

    XCTAssertEqual(summary.taxReturnMath.proceeds, 1)
    XCTAssertEqual(summary.taxReturnMath.allowableCosts, 2)
    XCTAssertEqual(summary.taxReturnMath.totalGains, 0)
    // The 99p loss floors to -£1 per disposal (the 99p gain floors to £0), so losses total £1.
    XCTAssertEqual(summary.taxReturnMath.totalLosses, 1)
  }

  func testTaxReturnUsesPerDisposalRoundedValuesForMixedSection104AndThirtyDayMatch() throws {
    let summary = try self.summary(
      for: """
      BUY 01/01/2020 A 10 1 0
      SELL 01/06/2020 A 10 1.99 0
      BUY 15/06/2020 A 5 1.5 0
      """,
      taxYearStart: 2020)

    XCTAssertEqual(summary.taxReturnMath.proceeds, 19)
    XCTAssertEqual(summary.taxReturnMath.allowableCosts, 12)
    XCTAssertEqual(summary.taxReturnMath.totalGains, 7)
    XCTAssertEqual(summary.taxReturnMath.totalLosses, 0)
  }

  func testTaxReturnUsesPerDisposalRoundedValuesForSameDayMergedDisposalsWithPence() throws {
    let summary = try self.summary(
      for: """
      BUY 01/01/2020 A 20 1 0
      SELL 01/06/2020 A 10 1.99 0
      SELL 01/06/2020 A 10 1.99 0
      """,
      taxYearStart: 2020)

    XCTAssertEqual(summary.disposals.count, 1)
    XCTAssertEqual(summary.taxReturnMath.proceeds, 39)
    XCTAssertEqual(summary.taxReturnMath.allowableCosts, 20)
    XCTAssertEqual(summary.taxReturnMath.totalGains, 19)
    XCTAssertEqual(summary.taxReturnMath.totalLosses, 0)
  }

  func testTaxReturnLinesUpWithRoundedDisposalWorkings() throws {
    let summary = try self.summary(
      for: """
      BUY 01/01/2020 A 2 1 0
      SELL 01/06/2020 A 1 2 0
      SELL 02/06/2020 A 1 0 0
      """,
      taxYearStart: 2020)

    let disposalRoundedGains = summary.disposals
      .filter(\.isGain)
      .reduce(Decimal(0)) { $0 + $1.gain }
    let disposalRoundedLosses = summary.disposals
      .filter(\.isLoss)
      .reduce(Decimal(0)) { $0 + abs($1.gain) }

    XCTAssertEqual(summary.taxReturnMath.totalGains, disposalRoundedGains)
    XCTAssertEqual(summary.taxReturnMath.totalLosses, disposalRoundedLosses)
  }

  func testTaxReturnProceedsAndAllowableCostsUseSamePerDisposalRoundingBasis() {
    let disposalA = TestSupport.disposal(
      asset: "A",
      date: "01/06/2020",
      gain: 0,
      rawGain: 0.01,
      rawProceeds: 1.99,
      rawAllowableCosts: 1.98)
    let disposalB = TestSupport.disposal(
      asset: "B",
      date: "02/06/2020",
      gain: 0,
      rawGain: 0.01,
      rawProceeds: 1.99,
      rawAllowableCosts: 1.98)
    let summary = TaxYearSummary(
      taxYear: TaxYear(startYear: 2020),
      disposals: [disposalA, disposalB],
      totalGain: 0,
      totalLoss: 0,
      netGain: 0,
      exemption: 12300,
      taxableGain: 0,
      lossCarryForward: 0)

    // Per-disposal rounding gives 1 + 1 = 2 for both, rather than floor(3.98)=3.
    XCTAssertEqual(summary.taxReturnMath.proceeds, 2)
    XCTAssertEqual(summary.taxReturnMath.allowableCosts, 2)
  }

  func testAggregateRateSplitPreservesFractionalGainsOnEitherSideOfCutoff() throws {
    let input = try InputParser.parse(content: """
    BUY 20/05/2024 A 1 10 0
    SELL 29/10/2024 A 1 10.60 0
    BUY 20/05/2024 B 1 10 0
    SELL 29/10/2024 B 1 10.60 0
    BUY 20/05/2024 C 1 10 0
    SELL 30/10/2024 C 1 10.70 0
    """)

    let result = try CGTEngine.calculate(inputData: input, roundingMode: .aggregate)
    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    let split = try XCTUnwrap(summary.taxReturnMath.specialRateSplit)

    XCTAssertEqual(split.gainsToAndIncludingLabelDate, Decimal.parse("1.20"))
    XCTAssertEqual(split.gainsAfterLabelDate, Decimal.parse("0.70"))
    XCTAssertEqual(split.gainsToAndIncludingLabelDate + split.gainsAfterLabelDate, summary.taxReturnMath.exact.gains)
    XCTAssertEqual(summary.totalGain, 1)
  }

  func testDisposalInfersMissingRawGainOrCostsWithoutDeductingFeesTwice() {
    let costFromGain = TestSupport.disposal(
      date: "01/06/2025", price: 10, expenses: 1, gain: 2, rawGain: 2.50, rawProceeds: 10.50)
    let gainFromCost = TestSupport.disposal(
      date: "01/06/2025", price: 10, expenses: 1, gain: 2, rawProceeds: 10.50, rawAllowableCosts: 8)

    XCTAssertEqual(costFromGain.rawAllowableCosts, 8)
    XCTAssertEqual(gainFromCost.rawGain, 2.50)
  }

  private func summary(for input: String, taxYearStart: Int) throws -> TaxYearSummary {
    let data = try InputParser.parse(content: input)
    let result = try CGTEngine.calculate(inputData: data)
    return try XCTUnwrap(result.taxYearSummaries.first { $0.taxYear == TaxYear(startYear: taxYearStart) })
  }
}
