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

  /// Accumulate each independent annual box before converting repeating shares.
  /// Nil means the checked range was exceeded, so the Decimal sum remains authoritative.
  private struct Proportions {
    var costs = AllocationRatio(0)
    var gains = AllocationRatio(0)
    var losses = AllocationRatio(0)
    var before = AllocationRatio(0)
    var after = AllocationRatio(0)

    /// Manual disposals have no ratio. Respect their original gain and cost.
    mutating func add(_ disposal: Disposal, beforeCutoff: Bool) {
      let cost = disposal.proportionalCost ?? AllocationRatio(disposal.rawAllowableCosts)
      let gain = disposal.proportionalCost.map { $0.negated.adding(disposal.rawProceeds) }
        ?? AllocationRatio(disposal.rawGain)
      self.costs = cost.flatMap { self.costs?.adding($0) }
      guard let gain else {
        self.gains = nil
        self.losses = nil
        self.before = nil
        self.after = nil
        return
      }
      if gain.isNegative {
        self.losses = self.losses?.adding(gain.negated)
      } else {
        self.gains = self.gains?.adding(gain)
        if beforeCutoff {
          self.before = self.before?.adding(gain)
        } else {
          self.after = self.after?.adding(gain)
        }
      }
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
  let exactNetLoss: Decimal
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
    var proportions = Proportions()
    var oldRateGains: Decimal = 0
    var newRateGains: Decimal = 0

    for disposal in disposals {
      exact.add(proceeds: disposal.rawProceeds, allowableCosts: disposal.rawAllowableCosts, gain: disposal.rawGain)
      let beforeCutoff = cutoff.map { date in
        disposal.sellTransaction.date.timeIntervalSinceReferenceDate.isFinite
          && CalculationTimeline.day(for: disposal.sellTransaction.date) <= date
      } ?? false
      if roundingMode == .aggregate {
        proportions.add(disposal, beforeCutoff: beforeCutoff)
      } else {
        perDisposal.add(
          proceeds: TaxMethods.roundedGain(disposal.rawProceeds),
          allowableCosts: TaxMethods.roundedGain(disposal.rawAllowableCosts),
          gain: disposal.gain(for: .perDisposal))
      }

      if cutoff != nil, disposal.sellTransaction.date.timeIntervalSinceReferenceDate.isFinite {
        let gain = max(0, disposal.gain(for: roundingMode))
        if beforeCutoff {
          oldRateGains += gain
        } else {
          newRateGains += gain
        }
      }
    }

    if roundingMode == .aggregate {
      exact.allowableCosts = proportions.costs?.exactValue ?? exact.allowableCosts
      exact.gains = proportions.gains?.exactValue ?? exact.gains
      exact.losses = proportions.losses?.exactValue ?? exact.losses
      oldRateGains = proportions.before?.exactValue ?? oldRateGains
      newRateGains = proportions.after?.exactValue ?? newRateGains
      // Both boxes can be repeating even when their difference is exactly zero.
      let net = proportions.gains.flatMap { proportions.losses?.adding($0.negated) }
      self.exactNetLoss = net?.exactValue ?? (exact.losses - exact.gains)
    } else {
      self.exactNetLoss = exact.losses - exact.gains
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
