import Foundation

extension DisposalReportEntry {
  /// Use one set of display values for the equation and the corresponding match rows.
  struct Working {
    struct Purchase {
      let kind: MatchKind
      let date: Date
      let quantity: Decimal
      let price: Decimal
      let expenses: Decimal
      let offset: Decimal
      let restructureMultiplier: Decimal

      /// Match descriptions and the equation use the same rounded operands.
      init(_ match: AcquisitionMatch, precision: ReportPrecision) {
        self.kind = match.kind
        self.date = match.date
        self.quantity = precision.quantity(match.quantity)
        self.price = precision.amount(match.purchasePrice, units: match.quantity)
        self.expenses = precision.amount(match.purchaseExpenses)
        self.offset = precision.amount(match.eventAdjustment)
        self.restructureMultiplier = match.restructureMultiplier
      }

      var expression: String {
        let adjustment = self.offset == 0 ? "" : " \(self.offset < 0 ? "-" : "+") \(abs(self.offset).string)"
        return "(\(self.quantity.string) * \(self.price.string) + \(self.expenses.string)\(adjustment))"
      }

      var cost: Decimal {
        self.quantity.scaled(by: self.price) + self.expenses + self.offset
      }
    }

    let saleQuantity: Decimal
    let purchases: [Purchase]
    let section104Detail: String?
    let line: String
    let usesTotals: Bool

    /// Keep allocated expenses visible even when the equation shows only total costs.
    func suffix(for purchase: Purchase) -> String {
      var suffix = ""
      if purchase.restructureMultiplier != 1 {
        suffix += " with restructure multiplier \(purchase.restructureMultiplier.rounded(to: 5).string)"
      }
      if purchase.offset != 0 {
        suffix += " with offset of £\(abs(purchase.offset).string)"
      }
      if self.usesTotals, purchase.expenses != 0 {
        suffix += " with £\(purchase.expenses.string) allocated expenses"
      }
      return suffix
    }
  }

  /// Project the sale, purchases and pool once for both renderers.
  var working: Working {
    let count = 1 + self.acquisitionMatches.count + (self.section104 == nil ? 0 : 1)
    let sale = self.disposal.sellTransaction
    let salePrice = sale.reportPricing.price
    let highestPrice = max(
      salePrice,
      self.section104?.averageCost ?? 0,
      self.acquisitionMatches.lazy.map(\.purchasePrice).max() ?? 0)
    let precision = ReportPrecision(unitPrice: highestPrice, termCount: count)
    let price = precision.amount(salePrice, units: sale.quantity)
    var quantity = precision.quantity(sale.quantity)
    let expenses = precision.amount(sale.expenses)
    let purchases = self.acquisitionMatches.map { Working.Purchase($0, precision: precision) }
    var parts = purchases.map(\.expression)
    var costs = purchases.reduce(Decimal.zero) { $0 + $1.cost }
    var section104Detail: String?
    if let pool = self.section104 {
      let rate = precision.amount(pool.averageCost, units: pool.matchedQuantity)
      var matched = precision.quantity(pool.matchedQuantity)
      var total = precision.quantity(pool.poolQuantity)
      let partial = pool.matchedQuantity != pool.poolQuantity
      // A partial sale must not read as "1 of 1" after rounding.
      if partial, matched == total {
        matched = pool.matchedQuantity
        total = pool.poolQuantity
        if purchases.isEmpty { quantity = sale.quantity }
      }
      let units = partial ? "\(matched.string) of \(total.string)" : matched.string
      section104Detail = "\(units) units at average cost £\(rate.string)"
      parts.append("(\(matched.string) * \(rate.string))")
      costs += matched.scaled(by: rate)
    }

    let implied = quantity.scaled(by: price) - expenses - costs
    let useDetails = self.roundingMode == .perDisposal && !parts.isEmpty && self.supportsGain(implied)
    let shown = useDetails ? self.displayedGain : self.disposal.rawGain
    let rounding = shown == self.gain ? "" : " (rounded down to \(self.gain.string))"
    let result = "= \(shown.string)\(rounding)"
    let line: String
    if useDetails {
      let salePart = "(\(quantity.string) * \(price.string) - \(expenses.string))"
      let single = "Calculation: \(salePart) - ( \(parts.joined(separator: " + ")) ) \(result)"
      if parts.count >= 3, single.count > 120 {
        line = "Calculation: \(salePart)\n  - ( \(parts.joined(separator: "\n    + ")) )\n  \(result)"
      } else {
        line = single
      }
    } else {
      line = "Calculation: \(self.disposal.rawProceeds.string) gross proceeds - \(self.disposal.rawAllowableCosts.string) allowable costs \(result)"
    }
    return Working(saleQuantity: quantity, purchases: purchases, section104Detail: section104Detail,
                   line: line, usesTotals: !useDetails)
  }

  /// Check the combined effect of rounding every operand, including fees and offsets.
  private func supportsGain(_ implied: Decimal) -> Bool {
    implied.isFinite && implied.isZero == self.isBreakEven
      && TaxMethods.roundedGain(implied) == self.gain
      && abs(implied - self.disposal.rawGain) < ReportPrecision.halfPenny
  }

  /// Keep small gains visible and values just below a pound below that boundary.
  private var displayedGain: Decimal {
    let raw = self.disposal.rawGain
    var places = ReportPrecision.moneyPlaces
    while places < -raw.exponent {
      let shown = raw.rounded(to: places)
      if shown != 0, TaxMethods.roundedGain(shown) == self.gain { return shown }
      places += 1
    }
    return raw
  }
}
