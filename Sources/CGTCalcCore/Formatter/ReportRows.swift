import Foundation

/// Both renderers use the same precision for a given field. Source prices,
/// expenses and explicit handoff costs retain every digit supplied.
extension ReportDocument {
  static func currency(_ value: Decimal) -> String {
    "£" + value.rounded(to: 2).string
  }

  private static func unitRate(_ value: Decimal) -> String {
    "£" + value.rounded(to: ReportPrecision.moneyPlaces).string
  }

  static let summaryHeader = [
    "Tax year", "Gain", "Proceeds", "Allowable costs", "Exemption", "Loss carry", "Taxable gain"
  ]

  var summaryRows: [[String]] {
    self.taxYears.map { year in
      let summary = year.summary
      return [
        summary.taxYear.label,
        Self.currency(summary.netGain),
        Self.currency(summary.taxReturnMath.proceeds),
        Self.currency(summary.taxReturnMath.allowableCosts),
        Self.currency(summary.exemption),
        Self.currency(summary.lossCarryForward),
        Self.currency(summary.taxableGain)
      ]
    }
  }

  struct HoldingRow {
    let asset: String
    let quantity: String
    let averageCost: String
    let totalCost: String
  }

  var holdingRows: [HoldingRow] {
    self.result.holdings.sorted { $0.key < $1.key }.compactMap { asset, holding in
      guard holding.quantity > 0 else { return nil }
      // Round each cost independently, keeping a positive amount distinguishable from zero.
      func cost(_ value: Decimal) -> String {
        let rounded = value.rounded(to: ReportPrecision.moneyPlaces)
        return holding.costBasis > 0 && rounded == 0 ? "<£0.00001" : "£\(rounded.string)"
      }
      let average = holding.averageCost
      let precision = ReportPrecision(unitPrice: average)
      return HoldingRow(asset: asset, quantity: precision.quantity(holding.quantity).string,
                        averageCost: cost(average), totalCost: cost(holding.costBasis))
    }
  }

  struct SpouseTransferRow {
    let description: String
    let recipientInput: String
  }

  var spouseTransferRows: [SpouseTransferRow] {
    self.result.spouseTransfersOut.map { transfer in
      let tx = transfer.transaction
      return SpouseTransferRow(
        description: "\(DateParser.format(tx.date)) SPOUSEOUT \(tx.quantity.string) of \(tx.asset) at transferred cost basis \(Self.currency(transfer.costBasis)) (\(Self.unitRate(transfer.averageCost)) per unit, informational)",
        recipientInput: transfer.recipientInput)
    }
  }

  var transactionLines: [String] {
    self.result.transactions.map { tx in
      let date = DateParser.format(tx.date)
      let units = "\(tx.quantity.string) of \(tx.asset)"
      switch tx.type {
      case .buy, .sell:
        let verb = tx.type == .buy ? "BOUGHT" : "SOLD"
        let pricing = tx.reportPricing
        return "\(date) \(verb) \(units) at £\(pricing.price.string) with £\(pricing.expenses.string) expenses"
      case .spouseIn:
        if let totalCost = tx.explicitTotalCost {
          return "\(date) SPOUSEIN \(units) with exact total cost £\(totalCost.string)"
        }
        let pricing = tx.reportPricing
        let fees = pricing.expenses == 0 ? "" : " with £\(pricing.expenses.string) expenses"
        return "\(date) SPOUSEIN \(units) at £\(pricing.price.string) per unit\(fees)"
      case .spouseOut:
        return "\(date) SPOUSEOUT \(units)"
      }
    }
  }

  var assetEventLines: [String] {
    self.result.assetEvents.map { event in
      let prefix = "\(DateParser.format(event.date)) \(event.asset)"
      switch event.kind {
      case .eri(let perUnit):
        let rate = "\(prefix) ERI at £\(perUnit.string) per unit"
        guard let adjustment = self.result.eriAdjustments[event.id] else { return rate }
        let precision = ReportPrecision(unitPrice: perUnit)
        let units = precision.quantity(adjustment.eligibleUnits)
        let amount = precision.amount(adjustment.amount)
        let applied = DateParser.format(adjustment.appliedDate)
        let unitLabel = units == 1 ? "unit" : "units"
        let line = "\(rate) on \(units.string) eligible \(unitLabel), £\(amount.string) added to pool on \(applied)"
        guard adjustment.appliedDate < adjustment.distributionDate else { return line }
        return "\(line) (fund distribution date \(DateParser.format(adjustment.distributionDate)))"
      case .split(let multiplier):
        return "\(prefix) SPLIT by \(multiplier.string)"
      case .unsplit(let multiplier):
        return "\(prefix) UNSPLIT by \(multiplier.string)"
      case .restruct(let oldUnits, let newUnits):
        return "\(prefix) RESTRUCT by \(oldUnits.string):\(newUnits.string)"
      case .capitalReturn(let amount, let value):
        return "\(prefix) CAPITAL RETURN on \(amount.string) for £\(value.string)"
      case .dividend(let amount, let value):
        return "\(prefix) DIVIDEND on \(amount.string) for £\(value.string)"
      }
    }
  }
}
