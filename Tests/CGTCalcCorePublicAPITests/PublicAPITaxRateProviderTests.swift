import CGTCalcCore
import Foundation
import XCTest

final class PublicAPITaxRateProviderTests: XCTestCase {
  private struct FixedProvider: TaxRateProvider {
    let identifier: String
    let startYear: Int
    let exemption: Decimal

    func rates(for year: TaxYear) -> TaxRates? {
      year.startYear == self.startYear ? TaxRates(exemption: self.exemption) : nil
    }
  }

  func testCustomProviderSupportsFutureTaxYear() throws {
    let provider = FixedProvider(identifier: "future policy", startYear: 2030, exemption: 1000)
    let result = try CGTEngine.calculate(
      transactions: self.futureTransactions(),
      assetEvents: [],
      taxRateProvider: provider)

    XCTAssertEqual(result.taxYearSummaries.first?.exemption, 1000)
    XCTAssertEqual(result.taxYearSummaries.first?.taxableGain, 9000)
  }

  func testMissingYearIdentifiesProvider() throws {
    let provider = FixedProvider(identifier: "empty test policy", startYear: 2040, exemption: 1000)

    XCTAssertThrowsError(try CGTEngine.calculate(
      transactions: self.futureTransactions(),
      assetEvents: [],
      taxRateProvider: provider))
    { error in
      XCTAssertEqual(
        error as? TaxRateProviderError,
        .missingTaxRates(startYear: 2030, providerIdentifier: "empty test policy"))
      XCTAssertEqual(error.localizedDescription, "Missing tax rates for year 2030 from provider empty test policy.")
    }
  }

  func testProvidersAreIsolatedBetweenCalculations() throws {
    let transactions = try self.futureTransactions()
    let first = try CGTEngine.calculate(
      transactions: transactions,
      assetEvents: [],
      taxRateProvider: FixedProvider(identifier: "first", startYear: 2030, exemption: 1000))
    let second = try CGTEngine.calculate(
      transactions: transactions,
      assetEvents: [],
      taxRateProvider: FixedProvider(identifier: "second", startYear: 2030, exemption: 2000))

    XCTAssertEqual(first.taxYearSummaries.first?.taxableGain, 9000)
    XCTAssertEqual(second.taxYearSummaries.first?.taxableGain, 8000)
  }

  func testAggregateModeSupportsDirectTransactionsAndCustomTaxRates() throws {
    let provider = FixedProvider(identifier: "fractional exemption", startYear: 2030, exemption: 1000.25)
    let result = try CGTEngine.calculate(
      transactions: self.futureTransactions(),
      assetEvents: [],
      roundingMode: .aggregate,
      taxRateProvider: provider)

    XCTAssertEqual(result.roundingMode, .aggregate)
    XCTAssertEqual(result.taxYearSummaries.first?.exemption, 1001)
    XCTAssertEqual(result.taxYearSummaries.first?.taxableGain, 8999)
    XCTAssertEqual(result.taxYearSummaries.first?.broughtForwardLossesUsed, 0)
  }

  func testReportedAnnualAmountsFollowRoundingMode() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 ABC 2 0.2 0
    SELL 01/02/2020 ABC 1 1.8 0
    SELL 01/03/2020 ABC 1 1.8 0
    """)

    let perDisposal = try XCTUnwrap(CGTEngine.calculate(inputData: input).taxYearSummaries.first)
    let aggregate = try XCTUnwrap(CGTEngine.calculate(inputData: input, roundingMode: .aggregate).taxYearSummaries
      .first)

    XCTAssertEqual(perDisposal.reportedProceeds, 2)
    XCTAssertEqual(perDisposal.reportedAllowableCosts, 0)
    XCTAssertEqual(aggregate.reportedProceeds, 3)
    XCTAssertEqual(aggregate.reportedAllowableCosts, 1)

    let provider = FixedProvider(identifier: "no exemption", startYear: 2019, exemption: 0)
    let custom = try CGTEngine.calculate(inputData: input, taxRateProvider: provider)
    XCTAssertEqual(custom.roundingMode, .perDisposal)
    XCTAssertEqual(custom.taxYearSummaries.first?.taxableGain, 2)
  }

  private func futureTransactions() throws -> [Transaction] {
    try [
      Transaction(
        type: .buy,
        date: DateParser.parse("01/01/2031"),
        asset: "TEST",
        quantity: 100,
        price: 1,
        expenses: 0),
      Transaction(
        type: .sell,
        date: DateParser.parse("01/03/2031"),
        asset: "TEST",
        quantity: 100,
        price: 101,
        expenses: 0)
    ]
  }

  func testCustomExemptionMustBeFiniteAndNonNegative() throws {
    let input = try self.futureTransactions()
    for mode: RoundingMode in [.perDisposal, .aggregate] {
      for amount: Decimal in [-100, .nan] {
        let provider = FixedProvider(identifier: "invalid", startYear: 2030, exemption: amount)
        XCTAssertThrowsError(try CGTEngine.calculate(
          transactions: input,
          assetEvents: [],
          roundingMode: mode,
          taxRateProvider: provider))
        {
          XCTAssertEqual(
            $0 as? TaxRateProviderError,
            .invalidExemption(startYear: 2030, providerIdentifier: "invalid"))
          XCTAssertEqual(
            $0.localizedDescription,
            "Invalid exemption for year 2030 from provider invalid. Expected a finite, non-negative amount.")
        }
      }
      let zero = FixedProvider(identifier: "none", startYear: 2030, exemption: 0)
      let result = try CGTEngine.calculate(
        transactions: input,
        assetEvents: [],
        roundingMode: mode,
        taxRateProvider: zero)
      XCTAssertEqual(result.taxYearSummaries.first?.taxableGain, 10000)
    }
  }

  func testCheckedAssemblyRejectsMixedModesAndUnrelatedTotals() throws {
    let data = try InputParser.parse(content: "BUY 01/05/2024 A 1 1 0\nSELL 02/05/2024 A 1 1.9 0")
    let aggregate = try CGTEngine.calculate(inputData: data, roundingMode: .aggregate)
    let year = try XCTUnwrap(aggregate.taxYearSummaries.first)
    let d = try XCTUnwrap(year.disposals.first)
    XCTAssertEqual(d.gain(for: .aggregate), 0.9)
    XCTAssertEqual(d.gain(for: .perDisposal), 0)
    XCTAssertNoThrow(try CalculationResult(
      validating: [year],
      roundingMode: .aggregate,
      transactions: aggregate.transactions,
      assetEvents: []))
    XCTAssertThrowsError(try CalculationResult(
      validating: [year],
      roundingMode: .perDisposal,
      transactions: [],
      assetEvents: []))
    let inconsistent = TaxYearSummary(
      taxYear: year.taxYear,
      disposals: [d],
      totalGain: 100,
      totalLoss: 0,
      netGain: 100,
      exemption: 3000,
      taxableGain: 0,
      lossCarryForward: 0)
    XCTAssertThrowsError(try CalculationResult(
      validating: [inconsistent],
      roundingMode: .perDisposal,
      transactions: [],
      assetEvents: []))
    let empty = try CalculationResult(validating: [], roundingMode: .aggregate, transactions: [], assetEvents: [])
    XCTAssertEqual(empty.roundingMode, .aggregate)
    XCTAssertEqual(empty.lossCarryForward, 0)
  }
}
