import Foundation

struct TaxReturnMath {
  struct Amounts {
    var proceeds: Decimal = 0
    var allowableCosts: Decimal = 0
    var gains: Decimal = 0
    var losses: Decimal = 0

    /// Adds a disposal while keeping positive gains and loss magnitudes separate.
    mutating func add(proceeds: Decimal, allowableCosts: Decimal, gain: Decimal) {
      self.proceeds += proceeds
      self.allowableCosts += allowableCosts
      self.gains += max(0, gain)
      self.losses += max(0, -gain)
    }
  }

  struct SpecialRateSplit {
    let label: String
    let gainsToAndIncludingLabelDate: Decimal
    let gainsAfterLabelDate: Decimal
  }

  let roundingMode: RoundingMode
  let disposalsCount: Int
  let exact: Amounts
  let reported: Amounts
  let specialRateSplit: SpecialRateSplit?

  var proceeds: Decimal {
    self.reported.proceeds
  }

  var allowableCosts: Decimal {
    self.reported.allowableCosts
  }

  var totalGains: Decimal {
    self.reported.gains
  }

  var totalLosses: Decimal {
    self.reported.losses
  }

  /// Collects exact disposal totals and applies the selected annual reporting policy.
  init(taxYear: TaxYear, disposals: [Disposal], roundingMode: RoundingMode) {
    self.roundingMode = roundingMode
    self.disposalsCount = disposals.count

    let cutoff = taxYear.specialCapitalGainsRateChangeLastOldRateDate
    var exact = Amounts()
    var perDisposal = Amounts()
    var oldRateGains: Decimal = 0
    var newRateGains: Decimal = 0

    for disposal in disposals {
      exact.add(proceeds: disposal.rawProceeds, allowableCosts: disposal.rawAllowableCosts, gain: disposal.rawGain)
      if roundingMode == .perDisposal {
        perDisposal.add(
          proceeds: TaxMethods.roundedGain(disposal.rawProceeds),
          allowableCosts: TaxMethods.roundedGain(disposal.rawAllowableCosts),
          gain: disposal.gain(for: .perDisposal))
      }

      if let cutoff, disposal.sellTransaction.date.timeIntervalSinceReferenceDate.isFinite {
        let gain = max(0, disposal.gain(for: roundingMode))
        if CalculationTimeline.day(for: disposal.sellTransaction.date) <= cutoff {
          oldRateGains += gain
        } else {
          newRateGains += gain
        }
      }
    }

    self.exact = exact
    switch roundingMode {
    case .perDisposal:
      self.reported = perDisposal
    case .aggregate:
      self.reported = Amounts(
        proceeds: TaxMethods.roundedGain(exact.proceeds),
        allowableCosts: TaxMethods.roundedUpToWholePounds(exact.allowableCosts),
        gains: TaxMethods.roundedGain(exact.gains),
        losses: TaxMethods.roundedUpToWholePounds(exact.losses))
    }

    self.specialRateSplit = taxYear.specialCapitalGainsRateChangeLabel.map { label in
      SpecialRateSplit(
        label: label,
        gainsToAndIncludingLabelDate: oldRateGains,
        gainsAfterLabelDate: newRateGains)
    }
  }
}
