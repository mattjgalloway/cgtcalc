@testable import CGTCalcCore
import XCTest

final class TaxYearSummarizerTests: XCTestCase {
  func testSummarizesNetGainWithinTaxYear() throws {
    let result = try TaxYearSummarizer.summarize(disposals: [
      TestSupport.disposal(date: "01/06/2019", gain: 400),
      TestSupport.disposal(date: "01/08/2019", gain: -150)
    ])

    XCTAssertEqual(result.summaries.count, 1)
    let summary = result.summaries[0]
    XCTAssertEqual(summary.totalGain, 400)
    XCTAssertEqual(summary.totalLoss, 150)
    XCTAssertEqual(summary.netGain, 250)
    XCTAssertEqual(summary.taxableGain, 0)
    XCTAssertEqual(summary.lossCarryForward, 0)
  }

  func testCarriesForwardLossesOnlyWhenYearIsNetNegative() throws {
    let result = try TaxYearSummarizer.summarize(disposals: [
      TestSupport.disposal(date: "01/06/2019", gain: -1000),
      TestSupport.disposal(date: "01/06/2020", gain: 13000)
    ])

    XCTAssertEqual(result.summaries.count, 2)
    XCTAssertEqual(result.summaries[0].netGain, -1000)
    XCTAssertEqual(result.summaries[0].lossCarryForward, 1000)
    XCTAssertEqual(result.summaries[1].taxableGain, 0)
    XCTAssertEqual(result.summaries[1].lossCarryForward, 300)
    XCTAssertEqual(result.lossCarryForward, 300)
  }

  func testAppliesLossCarryOnlyAboveExemption() throws {
    let result = try TaxYearSummarizer.summarize(disposals: [
      TestSupport.disposal(date: "01/06/2019", gain: -5000),
      TestSupport.disposal(date: "01/06/2020", gain: 15000)
    ])

    XCTAssertEqual(result.summaries.count, 2)
    let secondYear = result.summaries[1]
    XCTAssertEqual(secondYear.exemption, 12300)
    XCTAssertEqual(secondYear.taxableGain, 0)
    XCTAssertEqual(secondYear.lossCarryForward, 2300)
    XCTAssertEqual(result.lossCarryForward, 2300)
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
