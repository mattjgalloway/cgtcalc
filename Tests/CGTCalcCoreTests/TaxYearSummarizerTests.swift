@testable import CGTCalcCore
import XCTest

final class TaxYearSummarizerTests: XCTestCase {
  func testSummarizesNetGainWithinTaxYear() throws {
    let result = try TaxYearSummarizer.summarize(disposals: [
      TestSupport.disposal(date: "01/06/2019", gain: 400),
      TestSupport.disposal(date: "01/08/2019", gain: -150)
    ])

    XCTAssertEqual(result.summaries.count, 1)
    let summary = try XCTUnwrap(result.summaries.first)
    XCTAssertEqual(summary.totalGain, 400)
    XCTAssertEqual(summary.totalLoss, 150)
    XCTAssertEqual(summary.netGain, 250)
    XCTAssertEqual(summary.taxableGain, 0)
    XCTAssertEqual(summary.lossCarryForward, 0)
  }

  func testLossesOnlyOffsetTheGainAboveTheNextYearsExemption() throws {
    for (loss, gain, used, carry) in [(1000, 13000, 700, 300), (5000, 15000, 2700, 2300)] {
      let result = try TaxYearSummarizer.summarize(disposals: [
        TestSupport.disposal(date: "01/06/2019", gain: -Decimal(loss)),
        TestSupport.disposal(date: "01/06/2020", gain: Decimal(gain))
      ])

      let years = result.summaries
      XCTAssertEqual(years.map(\.netGain), [-Decimal(loss), Decimal(gain)])
      XCTAssertEqual(years.map(\.exemption), [12000, 12300])
      XCTAssertEqual(years.map(\.broughtForwardLossesUsed), [0, Decimal(used)])
      XCTAssertEqual(years.map(\.taxableGain), [0, 0])
      XCTAssertEqual(years.map(\.lossCarryForward), [Decimal(loss), Decimal(carry)])
      XCTAssertEqual(result.lossCarryForward, Decimal(carry))
    }
  }

  func testFourYearsOfPoolDrawsCarryLossesThroughTheExemptionAndRateChange() throws {
    // The £3 purchase fee makes the original cost £100.25 per unit throughout.
    let rows = try InputParser.parse(content: """
    BUY 01/05/2022 A 12 100 3
    SELL 01/06/2022 A 1 94.79 0.05
    SELL 01/07/2022 A 1 96.01 0.01
    SELL 01/06/2023 A 1 6100.99 0.10
    SELL 01/07/2023 A 1 100.25 0
    SELL 29/10/2024 A 1 1300.65 0
    SELL 30/10/2024 A 1 1906.95 0
    SELL 01/11/2024 A 1 100.25 0.01
    SELL 01/06/2025 A 4 852.25 0.50
    """)
    let gainsInPence = [-551, -425, 600064, 0, 120040, 180670, -1, 300750]
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let aggregate = mode == .aggregate
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let years = result.taxYearSummaries
      let sales = years.flatMap(\.disposals)
      XCTAssertEqual(sales.map(\.rawGain), gainsInPence.map { Decimal($0) / 100 }, "\(mode)")
      XCTAssertEqual(result.holdings["A"]?.quantity, 1)
      XCTAssertEqual(result.holdings["A"]?.costBasis, 100.25)

      XCTAssertEqual(years.map(\.taxYear.startYear), [2022, 2023, 2024, 2025])
      XCTAssertEqual(years.map(\.disposals.count), [2, 2, 3, 1])
      XCTAssertEqual(years.map(\.reportedProceeds), aggregate ? [190, 6201, 3307, 3409] : [190, 6200, 3306, 3409])
      XCTAssertEqual(years.map(\.reportedAllowableCosts), aggregate ? [201, 201, 301, 402] : [200, 200, 300, 401])
      XCTAssertEqual(years.map(\.totalGain), [0, 6000, aggregate ? 3007 : 3006, 3007])
      XCTAssertEqual(years.map(\.totalLoss), [aggregate ? 10 : 11, 0, 1, 0])
      let split = try XCTUnwrap(years.first { $0.taxYear.startYear == 2024 }?.taxReturnMath.specialRateSplit)
      XCTAssertEqual(split.gainsToAndIncludingLabelDate, aggregate ? Decimal(120040) / 100 : 1200)
      XCTAssertEqual(split.gainsAfterLabelDate, aggregate ? Decimal(180670) / 100 : 1806)

      // The 2023 gain uses up the exemption exactly. The 2024 penny fee
      // contributes £1 of losses before any earlier losses can be used.
      XCTAssertEqual(years.map(\.exemption), [12300, 6000, 3000, 3000])
      XCTAssertEqual(years.map(\.broughtForwardLossesUsed), aggregate ? [0, 0, 6, 4] : [0, 0, 5, 6])
      XCTAssertEqual(years.map(\.lossCarryForward), aggregate ? [10, 10, 4, 0] : [11, 11, 6, 0])
      XCTAssertEqual(years.map(\.taxableGain), [0, 0, 0, aggregate ? 3 : 1])
      XCTAssertEqual(result.lossCarryForward, 0)
    }
  }

  func testRoundingOfExactlyOffsettingFractionalAmounts() throws {
    let input = try InputParser.parse(content: """
    BUY 20/05/2025 A 1 100 0
    SELL 10/07/2025 A 1 200.40 0
    BUY 20/05/2025 B 1 200.40 0
    SELL 10/07/2025 B 1 100 0
    """)

    let result = try CGTEngine.calculate(inputData: input)

    let summary = try XCTUnwrap(result.taxYearSummaries.first)
    XCTAssertEqual(summary.disposals.reduce(0) { $0 + $1.rawGain }, 0)
    XCTAssertEqual(summary.totalGain, 100)
    XCTAssertEqual(summary.totalLoss, 101)
    XCTAssertEqual(summary.taxableGain, 0)
    XCTAssertEqual(result.lossCarryForward, 1)

    let aggregate = try CGTEngine.calculate(inputData: input, roundingMode: .aggregate)
    let aggregateYear = try XCTUnwrap(aggregate.taxYearSummaries.first)
    XCTAssertEqual(aggregateYear.totalGain, 100)
    XCTAssertEqual(aggregateYear.totalLoss, 101)
    XCTAssertEqual(aggregateYear.lossRelief?.newlyAvailable, 0)
    XCTAssertEqual(aggregateYear.taxableGain, 0)
    XCTAssertEqual(aggregate.lossCarryForward, 0)
  }

  func testRoundingOfSubPoundLossesAcrossTaxYears() throws {
    let input = try InputParser.parse(content: """
    BUY 20/05/2024 A 1 10 0
    SELL 10/07/2024 A 1 9.90 0
    BUY 20/05/2024 B 1 10 0
    SELL 10/07/2024 B 1 9.90 0
    BUY 20/05/2024 C 1 10 0
    SELL 10/07/2024 C 1 9.90 0
    BUY 20/05/2025 D 1 1000 0
    SELL 10/07/2025 D 1 4002.40 0
    """)

    let result = try CGTEngine.calculate(inputData: input)

    XCTAssertEqual(result.taxYearSummaries.map(\.totalLoss), [3, 0])
    XCTAssertEqual(result.taxYearSummaries.map(\.lossCarryForward), [3, 1])
    XCTAssertEqual(result.taxYearSummaries.map(\.taxableGain), [0, 0])
    XCTAssertEqual(result.lossCarryForward, 1)

    let aggregate = try CGTEngine.calculate(inputData: input, roundingMode: .aggregate)
    XCTAssertEqual(aggregate.taxYearSummaries.map(\.totalLoss), [1, 0])
    XCTAssertEqual(aggregate.taxYearSummaries.map { $0.lossRelief?.openingBalance }, [0, 1])
    XCTAssertEqual(aggregate.taxYearSummaries.map(\.broughtForwardLossesUsed), [0, 1])
    XCTAssertEqual(aggregate.taxYearSummaries.map(\.lossCarryForward), [1, 0])
    XCTAssertEqual(aggregate.taxYearSummaries.map(\.taxableGain), [0, 1])
    XCTAssertEqual(aggregate.lossCarryForward, 0)
  }

  func testAggregateLossCarryAcrossExemptAndEmptyYears() throws {
    let disposals = [
      TestSupport.disposal(date: "05/04/2023", gain: -11, rawGain: -10.20),
      TestSupport.disposal(date: "06/04/2023", price: 10000, gain: 6001, rawGain: 6001.20),
      TestSupport.disposal(date: "06/04/2023", gain: -2, rawGain: -1.10),
      TestSupport.disposal(date: "06/04/2025", price: 10000, gain: 3004, rawGain: 3004.10)
    ]

    let result = try TaxYearSummarizer.summarize(disposals: disposals, roundingMode: .aggregate)

    XCTAssertEqual(result.summaries.map(\.taxYear.startYear), [2022, 2023, 2025])
    XCTAssertEqual(result.summaries.map(\.netGain), [-11, 5999, 3004])
    XCTAssertEqual(result.summaries.map(\.broughtForwardLossesUsed), [0, 0, 4])
    XCTAssertEqual(result.summaries.map(\.lossCarryForward), [11, 11, 7])
    XCTAssertEqual(result.summaries.map(\.taxableGain), [0, 0, 0])
  }

  func testThrowsWhenTaxRatesAreMissingForYear() {
    XCTAssertThrowsError(
      try TaxYearSummarizer.summarize(disposals: [
        TestSupport.disposal(date: "01/06/2012", gain: 100)
      ])) { error in
        guard case TaxRateProviderError.missingTaxRates(let startYear, let providerIdentifier) = error else {
          return XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(startYear, 2012)
        XCTAssertEqual(providerIdentifier, "built-in HMRC rates")
      }
  }
}
