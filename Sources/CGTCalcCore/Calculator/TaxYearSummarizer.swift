import Foundation

// MARK: - Tax Year Summarizer

struct TaxYearSummaryResult {
  let summaries: [TaxYearSummary]
  let lossCarryForward: Decimal
}

enum TaxYearSummarizer {
  /// Groups disposals by tax year and applies exemption and carried-loss rules.
  /// - Parameter disposals: Completed disposal records from the engine.
  /// - Returns: Per-year summaries plus the remaining carried loss after the last year.
  static func summarize(
    disposals: [Disposal],
    taxRateProvider: any TaxRateProvider = BuiltInTaxRateProvider(),
    roundingMode: RoundingMode = .perDisposal) throws -> TaxYearSummaryResult
  {
    let disposalsByYear = Dictionary(grouping: disposals) { $0.taxYear }
    var summaries: [TaxYearSummary] = []
    var lossCarryForward: Decimal = 0

    for (taxYear, yearDisposals) in disposalsByYear.sorted(by: { $0.key < $1.key }) {
      guard let rates = taxRateProvider.rates(for: taxYear) else {
        throw TaxRateProviderError.missingTaxRates(
          startYear: taxYear.startYear,
          providerIdentifier: taxRateProvider.identifier)
      }
      guard rates.exemption.isFinite, rates.exemption >= 0 else {
        throw TaxRateProviderError.invalidExemption(
          startYear: taxYear.startYear,
          providerIdentifier: taxRateProvider.identifier)
      }
      let summary = try makeYear(
        taxYear,
        disposals: yearDisposals,
        rates: rates,
        openingLoss: lossCarryForward,
        roundingMode: roundingMode)
      summaries.append(summary)
      lossCarryForward = summary.lossCarryForward
    }

    return TaxYearSummaryResult(summaries: summaries, lossCarryForward: lossCarryForward)
  }

  /// Derive the annual amounts and carry together for both calculation and checked assembly.
  static func makeYear(_ taxYear: TaxYear, disposals yearDisposals: [Disposal], rates: TaxRates,
                       openingLoss: Decimal, roundingMode: RoundingMode) throws -> TaxYearSummary
  {
    let taxReturn = TaxReturnMath(taxYear: taxYear, disposals: yearDisposals, roundingMode: roundingMode)
    for totals in [taxReturn.exact, taxReturn.reported] {
      try ArithmeticRangeError.check(totals.proceeds, totals.allowableCosts, totals.gains, totals.losses)
    }
    let exemption = roundingMode == .aggregate ? TaxMethods.roundedUpToWholePounds(rates.exemption) : rates.exemption
    let netGain = taxReturn.totalGains - taxReturn.totalLosses
    let gainAfterExemption = max(0, netGain - exemption)
    let newlyAvailable = switch roundingMode {
    case .perDisposal:
      max(0, -netGain)
    case .aggregate:
      // Independently rounded gain and loss boxes can show a loss even when the exact amounts offset.
      TaxMethods.roundedUpToWholePounds(max(0, taxReturn.exact.losses - taxReturn.exact.gains))
    }
    let relief = TaxYearSummary.LossRelief(
      openingBalance: openingLoss,
      used: min(openingLoss, gainAfterExemption),
      newlyAvailable: newlyAvailable)
    try ArithmeticRangeError.check(relief.closingBalance)
    return TaxYearSummary(
      taxYear: taxYear,
      disposals: yearDisposals,
      totalGain: taxReturn.totalGains,
      totalLoss: taxReturn.totalLosses,
      netGain: netGain,
      exemption: exemption,
      taxableGain: gainAfterExemption - relief.used,
      lossCarryForward: relief.closingBalance,
      taxReturnMath: taxReturn,
      lossRelief: relief)
  }
}
