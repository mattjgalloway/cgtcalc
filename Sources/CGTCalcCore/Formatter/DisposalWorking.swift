import Foundation

extension DisposalReportEntry {
  /// Share half a penny of display error across unit rates. Fees and adjustments stay exact.
  private var displayTolerance: Decimal {
    let rates = 1 + (self.section104 == nil ? 0 : 1) + self.acquisitionMatches.count
    return Decimal(5) / (1000 * Decimal(rates))
  }

  /// Use extra digits when a large trade magnifies rounding or a small rate would disappear.
  func displayed(_ value: Decimal, units: Decimal) -> Decimal {
    var scale = 5
    while scale < -value.exponent {
      let rounded = value.rounded(to: scale)
      if rounded != 0, abs(value - rounded).scaled(by: units) < self.displayTolerance { return rounded }
      scale += 1
    }
    return value
  }

  /// Use the same rate on the match line and in the calculation.
  var section104Detail: String? {
    guard let pool = self.section104 else { return nil }
    let units = pool.matchedQuantity == pool.poolQuantity ? pool.matchedQuantity.string
      : "\(pool.matchedQuantity.string) of \(pool.poolQuantity.string)"
    let price = self.displayed(pool.averageCost, units: pool.matchedQuantity)
    return "\(units) units at average cost £\(price.string)"
  }

  struct Working {
    let line: String
    let usesTotals: Bool

    /// Keep each allocated expense visible even when the equation shows only total costs.
    func suffix(for match: AcquisitionMatch) -> String {
      var suffix = ""
      if match.restructureMultiplier != 1 {
        suffix += " with restructure multiplier \(match.restructureMultiplier.rounded(to: 5).string)"
      }
      if match.eventAdjustment != 0 {
        suffix += " with offset of £\(abs(match.eventAdjustment).string)"
      }
      if self.usesTotals, match.purchaseExpenses != 0 {
        suffix += " with £\(match.purchaseExpenses.string) allocated expenses"
      }
      return suffix
    }
  }

  /// Use the recorded amounts when a multiplication of displayed rates would change the result.
  var working: Working {
    let raw = self.disposal.rawGain
    let totals = "\(self.disposal.rawProceeds.string) gross proceeds - \(self.disposal.rawAllowableCosts.string) allowable costs"
    let working = self.roundingMode == .aggregate ? nil : self.detailedWorking
    let shown = working == nil ? raw : self.displayedGain
    let rounding = shown == self.gain ? "" : " (rounded down to \(self.gain.string))"
    return Working(line: "Calculation: \(working ?? totals) = \(shown.string)\(rounding)", usesTotals: working == nil)
  }

  /// Keep the expanded working only when it supports the reported whole-pound gain.
  private var detailedWorking: String? {
    let sale = self.disposal.sellTransaction
    let salePrice = self.displayed(sale.reportPricing.price, units: sale.quantity)
    var parts: [String] = []
    var displayedCosts: Decimal = 0
    for match in self.acquisitionMatches {
      let price = self.displayed(match.purchasePrice, units: match.quantity)
      let expenses = match.purchaseExpenses
      let offset = match.eventAdjustment
      let adjustment = offset == 0 ? "" : " \(offset < 0 ? "-" : "+") \(abs(offset).string)"
      parts.append("(\(match.quantity.string) * \(price.string) + \(expenses.string)\(adjustment))")
      displayedCosts += match.quantity.scaled(by: price) + expenses + offset
    }
    if let pool = self.section104 {
      let price = self.displayed(pool.averageCost, units: pool.matchedQuantity)
      parts.append("(\(pool.matchedQuantity.string) * \(price.string))")
      displayedCosts += pool.matchedQuantity.scaled(by: price)
    }
    let implied = sale.quantity.scaled(by: salePrice) - sale.expenses - displayedCosts
    guard !parts.isEmpty, implied.isFinite, TaxMethods.roundedGain(implied) == self.gain else { return nil }
    let salePart = "(\(sale.quantity.string) * \(salePrice.string) - \(sale.expenses.string))"
    return "\(salePart) - ( \(parts.joined(separator: " + ")) )"
  }

  /// Avoid displaying a value just below a pound as if it had reached the next pound.
  private var displayedGain: Decimal {
    let raw = self.disposal.rawGain
    var places = 5
    while places < -raw.exponent, TaxMethods.roundedGain(raw.rounded(to: places)) != self.gain {
      places += 1
    }
    let shown = raw.rounded(to: places)
    return shown == 0 ? raw : shown
  }
}
