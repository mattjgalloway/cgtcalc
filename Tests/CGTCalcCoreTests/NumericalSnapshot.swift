@testable import CGTCalcCore
import Foundation

/// Stable input order replaces random UUIDs. Keep decimal strings at their full precision.
struct NumericalSnapshot: Codable, Equatable {
  private(set) var values: [String: String] = [:]

  enum SnapshotError: Error { case missingSourceOrder }

  mutating func add(_ result: CalculationResult, example: Int) throws {
    func source(_ order: Int?) throws -> Int {
      guard let order else { throw SnapshotError.missingSourceOrder }
      return order
    }
    let root = "\(example)/\(result.roundingMode.rawValue)"
    func record(_ key: String, _ value: Decimal) {
      self.values["\(root)/\(key)"] = value.string
    }
    record("closing", result.lossCarryForward)
    for year in result.taxYearSummaries {
      let y = year.taxYear.label
      let exact = year.taxReturnMath.exact
      record("\(y)/gains", year.totalGain)
      record("\(y)/losses", year.totalLoss)
      record("\(y)/net", year.netGain)
      record("\(y)/exemption", year.exemption)
      record("\(y)/taxable", year.taxableGain)
      record("\(y)/used", year.broughtForwardLossesUsed)
      record("\(y)/closing", year.lossCarryForward)
      record("\(y)/cost", year.reportedAllowableCosts)
      record("\(y)/proceeds", year.reportedProceeds)
      record("\(y)/rawGains", exact.gains)
      record("\(y)/rawLosses", exact.losses)
      record("\(y)/rawCosts", exact.allowableCosts)
      record("\(y)/rawProceeds", exact.proceeds)
      if let split = year.taxReturnMath.specialRateSplit {
        record("\(y)/before", split.gainsToAndIncludingLabelDate)
        record("\(y)/after", split.gainsAfterLabelDate)
      }
      for d in year.disposals {
        let key = try "\(y)/sale/\(source(d.sellTransaction.sourceOrder))"
        record("\(key)/gain", d.gain)
        record("\(key)/rawGain", d.rawGain)
        record("\(key)/cost", d.rawAllowableCosts)
        record("\(key)/proceeds", d.rawProceeds)
        record("\(key)/units", d.sellTransaction.quantity)
        for m in d.bedAndBreakfastMatches {
          let id = try "\(key)/repurchase/\(source(m.buyTransaction.sourceOrder))"
          record("\(id)/cost", m.cost)
          record("\(id)/offset", m.eventAdjustment)
          record("\(id)/units", m.quantity)
          record("\(id)/purchased", m.buyDateQuantity)
        }
        for m in d.section104Matches {
          let id = try "\(key)/pool/\(source(m.sourceOrder))"
          record("\(id)/cost", m.cost)
          record("\(id)/units", m.quantity)
        }
      }
    }
    for t in result.spouseTransfersOut {
      let id = try "transfer/\(source(t.transaction.sourceOrder))"
      record("\(id)/cost", t.costBasis)
      record("\(id)/units", t.transaction.quantity)
    }
    for (i, asset) in result.holdings.keys.sorted().enumerated() {
      guard let h = result.holdings[asset] else { continue }
      record("holding/\(i)/units", h.quantity)
      record("holding/\(i)/cost", h.costBasis)
      for m in h.pool {
        let key = try "holding/\(i)/source/\(source(m.sourceOrder))"
        record("\(key)/units", m.quantity)
        record("\(key)/cost", m.cost)
      }
    }
  }

  /// Report the field and scale of a difference without printing amounts or identifiers.
  func differences(from expected: Self) -> [String] {
    Set(self.values.keys).union(expected.values.keys).sorted().compactMap { key in
      guard self.values[key] != expected.values[key] else { return nil }
      guard let lhs = self.values[key].flatMap(Decimal.parse),
            let rhs = expected.values[key].flatMap(Decimal.parse) else { return "\(key) added or removed" }
      let delta = abs(lhs - rhs)
      let scale = delta >= 1 ? ">= 1" : delta >= Decimal(1) / 100 ? ">= 0.01" : "< 0.01"
      return "\(key) changed (\(scale))"
    }
  }
}
