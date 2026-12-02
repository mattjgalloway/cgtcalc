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
  let totalGains: Decimal
  let totalLosses: Decimal
  let disposals: [DisposalReportEntry]

  init(summary: TaxYearSummary) {
    self.summary = summary
    self.disposals = summary.disposals.map { DisposalReportEntry(disposal: $0, roundingMode: summary.roundingMode) }
    self.lossesCount = self.disposals.filter { $0.gain < 0 }.count
    self.gainsCount = self.disposals.count - self.lossesCount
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
    self.roundingMode == .aggregate ? self.disposal.rawGain : self.disposal.gain
  }

  var exactCalculationLine: String? {
    guard self.roundingMode == .aggregate else { return nil }
    return "Calculation: \(self.disposal.rawProceeds.string) gross proceeds - \(self.disposal.rawAllowableCosts.string) allowable costs = \(self.gain.string)"
  }

  init(disposal: Disposal, roundingMode: RoundingMode = .perDisposal) {
    self.disposal = disposal
    self.roundingMode = roundingMode
    self.acquisitionMatches = disposal.bedAndBreakfastMatches.map { match in
      let purchaseExpenses = match.buyTransaction.expenses * match.buyDateQuantity / match.buyTransaction.quantity
      return AcquisitionMatch(
        kind: UTC.calendar.isDate(match.buyTransaction.date, inSameDayAs: disposal.sellTransaction.date)
          ? .sameDay
          : .bedAndBreakfast,
        quantity: match.buyDateQuantity,
        date: match.buyTransaction.date,
        purchasePrice: match.buyTransaction.price,
        purchaseExpenses: purchaseExpenses,
        restructureMultiplier: QuantityMaths.isArithmeticDust(match.restructureMultiplier - 1)
          ? 1
          : match.restructureMultiplier,
        eventAdjustment: match.eventAdjustment,
        cost: match.cost)
    }

    if let firstMatch = disposal.section104Matches.first {
      let acquisitionQuantity = self.acquisitionMatches.reduce(Decimal(0)) { $0 + $1.quantity }
      let rawMatchedQuantity = disposal.section104Matches.reduce(Decimal(0)) { $0 + $1.quantity }
      let expectedMatchedQuantity = disposal.sellTransaction.quantity - acquisitionQuantity
      let poolQuantity = QuantityMaths.isArithmeticDust(firstMatch.poolQuantity - expectedMatchedQuantity)
        ? expectedMatchedQuantity
        : firstMatch.poolQuantity
      let averageCost = poolQuantity > 0 ? firstMatch.poolCost / poolQuantity : 0
      self.section104 = Section104Component(
        poolQuantity: poolQuantity,
        poolCost: firstMatch.poolCost,
        averageCost: averageCost,
        matchedQuantity: QuantityMaths.isArithmeticDust(rawMatchedQuantity - expectedMatchedQuantity)
          ? expectedMatchedQuantity
          : rawMatchedQuantity,
        matchedCost: disposal.section104Matches.reduce(0) { $0 + $1.cost })
    } else {
      self.section104 = nil
    }
  }
}
