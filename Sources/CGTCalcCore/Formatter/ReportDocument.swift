import Foundation

struct ReportDocument {
  let result: CalculationResult
  let taxYears: [TaxYearReportSection]

  var taxReturnNote: String {
    let scope = "Rounding: \(self.result.roundingMode.rawValue). These totals cover all supplied disposals. Use figures for the relevant asset category when completing an SA108 section."
    if self.result.roundingMode == .aggregate {
      return "\(scope) The return figures are rounded independently from the exact workings."
    }
    return scope
  }

  init(result: CalculationResult) {
    self.result = result
    self.taxYears = result.taxYearSummaries
      .sorted(by: { $0.taxYear < $1.taxYear })
      .map(TaxYearReportSection.init)
  }
}

extension TaxReturnMath {
  var exactTotalsLine: String? {
    guard self.roundingMode == .aggregate else { return nil }
    return "Unrounded totals: proceeds \(self.exact.proceeds.string), allowable costs \(self.exact.allowableCosts.string), gains \(self.exact.gains.string), losses \(self.exact.losses.string)."
  }
}

struct TaxYearReportSection {
  let summary: TaxYearSummary
  let gainsCount: Int
  let lossesCount: Int
  let breakEvenCount: Int

  var breakEvenSummary: String {
    self.breakEvenCount == 1 ? "1 break-even disposal." : "\(self.breakEvenCount) break-even disposals."
  }

  let totalGains: Decimal
  let totalLosses: Decimal
  let disposals: [DisposalReportEntry]

  init(summary: TaxYearSummary) {
    self.summary = summary
    self.disposals = summary.disposals.map { DisposalReportEntry(disposal: $0, roundingMode: summary.roundingMode) }
    self.lossesCount = self.disposals.filter { $0.gain < 0 }.count
    self.breakEvenCount = self.disposals.filter(\.isBreakEven).count
    self.gainsCount = self.disposals.count - self.lossesCount - self.breakEvenCount
    self.totalGains = self.disposals.reduce(0) { $0 + max(0, $1.gain) }
    self.totalLosses = self.disposals.reduce(0) { $0 + max(0, -$1.gain) }
  }
}

struct DisposalReportEntry {
  enum MatchKind: Equatable {
    case sameDay
    case bedAndBreakfast
  }

  struct AcquisitionMatch {
    let kind: MatchKind
    let quantity: Decimal
    let date: Date
    let purchasePrice: Decimal
    let purchaseExpenses: Decimal
    let restructureMultiplier: Decimal
    let eventAdjustment: Decimal
    let cost: Decimal
  }

  struct Section104Component {
    let poolQuantity: Decimal
    let poolCost: Decimal
    let averageCost: Decimal
    let matchedQuantity: Decimal
    let matchedCost: Decimal
  }

  let disposal: Disposal
  let roundingMode: RoundingMode
  let acquisitionMatches: [AcquisitionMatch]
  let section104: Section104Component?

  var gain: Decimal {
    self.disposal.gain(for: self.roundingMode)
  }

  /// A small positive gain rounded to zero still counts as a gain.
  var isBreakEven: Bool {
    self.disposal.rawGain == 0
  }

  /// Share half a penny of display error across the sale rate, pool rate and
  /// each acquisition's rate, expenses and adjustment. Calculation retains full precision.
  private var displayTolerance: Decimal {
    let terms = 1 + (self.section104 == nil ? 0 : 1) + 3 * self.acquisitionMatches.count
    return Decimal(5) / (1000 * Decimal(terms))
  }

  /// Keep the usual five-place rates and two-place fees where practical.
  /// Extra digits are useful when a large trade magnifies unit-price rounding.
  func displayed(_ value: Decimal, units: Decimal = 1, places: Int = 5) -> Decimal {
    var scale = places
    while scale < -value.exponent {
      let rounded = value.rounded(to: scale)
      if abs(value - rounded).scaled(by: units) < self.displayTolerance { return rounded }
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

  /// Both renderers use one format per reporting policy.
  var calculationLine: String {
    let raw = self.disposal.rawGain
    if self.roundingMode == .aggregate {
      return "Calculation: \(self.disposal.rawProceeds.string) gross proceeds - \(self.disposal.rawAllowableCosts.string) allowable costs = \(raw.string)"
    }
    let sale = self.disposal.sellTransaction
    let salePrice = self.displayed(sale.reportPricing.price, units: sale.quantity)
    var parts: [String] = []
    for match in self.acquisitionMatches {
      let price = self.displayed(match.purchasePrice, units: match.quantity)
      let expenses = self.displayed(match.purchaseExpenses, places: 2)
      let offset = self.displayed(match.eventAdjustment, places: 2)
      let adjustment = offset == 0 ? "" : " \(offset < 0 ? "-" : "+") \(abs(offset).string)"
      parts.append("(\(match.quantity.string) * \(price.string) + \(expenses.string)\(adjustment))")
    }
    if let pool = self.section104 {
      let price = self.displayed(pool.averageCost, units: pool.matchedQuantity)
      parts.append("(\(pool.matchedQuantity.string) * \(price.string))")
    }
    let salePart = "(\(sale.quantity.string) * \(salePrice.string) - \(sale.expenses.string))"
    let costs = parts.joined(separator: " + ")
    // Avoid displaying a value just below a pound as if it had reached the next pound.
    var places = 5
    while places < -raw.exponent, TaxMethods.roundedGain(raw.rounded(to: places)) != self.gain {
      places += 1
    }
    let shown = raw.rounded(to: places)
    let rounding = shown == self.gain ? "" : " (rounded down to \(self.gain.string))"
    return "Calculation: \(salePart) - ( \(costs) ) = \(shown.string)\(rounding)"
  }

  init(disposal: Disposal, roundingMode: RoundingMode = .perDisposal) {
    self.disposal = disposal
    self.roundingMode = roundingMode
    self.acquisitionMatches = Self.projectAcquisitionMatches(
      disposal.bedAndBreakfastMatches,
      sellDate: disposal.sellTransaction.date)

    if let firstMatch = disposal.section104Matches.first {
      let acquisitionQuantity = disposal.bedAndBreakfastMatches.reduce(Decimal(0)) { $0 + $1.quantity }
      let rawMatchedQuantity = disposal.section104Matches.reduce(Decimal(0)) { $0 + $1.quantity }
      let expectedMatchedQuantity = disposal.sellTransaction.quantity - acquisitionQuantity
      // The engine has already reconciled full exits, including rounded consolidations.
      // A partial draw always uses the actual pool denominator, however small the holding.
      let poolQuantity = firstMatch.poolQuantity
      let averageCost = poolQuantity > 0 ? firstMatch.poolCost / poolQuantity : 0
      self.section104 = Section104Component(
        poolQuantity: poolQuantity,
        poolCost: firstMatch.poolCost,
        averageCost: averageCost,
        matchedQuantity: QuantityMaths.isReconciledMatch(
          requested: expectedMatchedQuantity,
          matched: rawMatchedQuantity)
          ? expectedMatchedQuantity
          : rawMatchedQuantity,
        matchedCost: disposal.section104Matches.reduce(0) { $0 + $1.cost })
    } else {
      self.section104 = nil
    }
  }

  private static func projectAcquisitionMatches(
    _ matches: [BedAndBreakfastMatch],
    sellDate: Date) -> [AcquisitionMatch]
  {
    var groups: [[BedAndBreakfastMatch]] = []
    var buyGroupIndices: [CalculationTimeline.DayKey: Int] = [:]
    for match in matches {
      let buy = match.buyTransaction
      guard buy.type == .buy else {
        groups.append([match])
        continue
      }
      let key = CalculationTimeline.dayKey(asset: buy.asset, date: buy.date)
      if let index = buyGroupIndices[key] {
        groups[index].append(match)
      } else {
        buyGroupIndices[key] = groups.count
        groups.append([match])
      }
    }

    return groups.map { group in
      let first = group[0].buyTransaction
      var buyDateQuantity: Decimal = 0
      var sellDateQuantity: Decimal = 0
      var purchased: Decimal = 0
      var purchaseValue: Decimal = 0
      var purchaseExpenses: Decimal = 0
      var eventAdjustment: Decimal = 0
      var cost: Decimal = 0
      for match in group {
        let buy = match.buyTransaction
        buyDateQuantity += match.buyDateQuantity
        sellDateQuantity += match.quantity
        purchased += buy.quantity
        purchaseValue += buy.reportPricing.value
        purchaseExpenses += buy.reportPricing.expenses.prorated(match.buyDateQuantity, outOf: buy.quantity)
        eventAdjustment += match.eventAdjustment
        cost += match.cost
      }
      let purchasePrice = group.count > 1 && purchased > 0 ? purchaseValue / purchased : first.reportPricing.price
      let multiplier = sellDateQuantity == 0 ? 1 : buyDateQuantity / sellDateQuantity
      let quantity = group.count > 1 ? Self.displayQuantity(buyDateQuantity) : buyDateQuantity
      return AcquisitionMatch(
        kind: UTC.calendar.isDate(first.date, inSameDayAs: sellDate) ? .sameDay : .bedAndBreakfast,
        quantity: quantity,
        date: first.date,
        purchasePrice: purchasePrice,
        purchaseExpenses: purchaseExpenses,
        restructureMultiplier: QuantityMaths.isArithmeticDust(multiplier - 1) ? 1 : multiplier,
        eventAdjustment: eventAdjustment,
        cost: cost)
    }
  }

  private static func displayQuantity(_ quantity: Decimal) -> Decimal {
    let wholeQuantity = quantity.rounded(to: 0)
    // Pro-rata match quantities can accumulate noise in the last digits of Decimal precision.
    let decimalNoise = wholeQuantity * Decimal(sign: .plus, exponent: -32, significand: 1)
    return abs(quantity - wholeQuantity) <= decimalNoise ? wholeQuantity : quantity
  }
}

extension SpouseTransferOut {
  /// The recipient must be able to parse the exact basis independently of any displayed unit rate.
  var recipientInput: String {
    "SPOUSEIN \(DateParser.format(transaction.date)) \(transaction.asset) \(transaction.quantity.string) TOTALCOST \(costBasis.string)"
  }
}
