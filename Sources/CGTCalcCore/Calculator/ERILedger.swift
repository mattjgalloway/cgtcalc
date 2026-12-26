import Foundation

/// Deferred fund income for one asset. The period-end quantity fixes the amount in GBP.
/// Later changes to the number of units never change an existing entitlement.
struct ERILedger {
  private struct Pending {
    let id: UUID
    let units: Decimal
    let amount: Decimal
    let proportion: AllocationRatio?
    let distributionDate: Date
  }

  private var pending: [Pending] = []
  private(set) var adjustments: [UUID: ERIAdjustment] = [:]

  /// Regulation 94(3A) covers the immediately following period. The retained
  /// pool balance cannot represent a match spanning two reported boundaries.
  static func validateMatch(from disposal: Date, to lastPurchase: Date, events: [AssetEvent]) throws {
    guard disposal < lastPurchase else { return }
    var crossedPeriodEnd = false
    for event in events where event.date >= disposal {
      if event.date >= lastPurchase { break }
      guard case .eri = event.kind else { continue }
      guard !crossedPeriodEnd else {
        throw CalculationInputError.invalidValue(
          rowType: event.type.rawValue, asset: event.asset, date: event.date,
          field: "reporting period", reason: "has a 30-day match across multiple reporting period ends")
      }
      crossedPeriodEnd = true
    }
  }

  /// Same-day and 30-day identification has already left the matched units in the pool.
  /// Take the balance after all trades on the reporting period end (regulation 94(3A)).
  mutating func record(_ event: AssetEvent, perUnit: Decimal, units: UnitBalance) throws {
    guard let date = UTC.calendar.date(byAdding: .month, value: 6, to: event.date), date > event.date else {
      throw ArithmeticRangeError()
    }
    let proportion = units.share(of: perUnit, outOf: UnitBalance(1))
    let amount = proportion?.exactValue ?? units.value.scaled(by: perUnit)
    guard amount.isFinite, amount > 0 || units.value == 0 || perUnit == 0 else {
      throw ArithmeticRangeError()
    }
    self.pending.append(Pending(
      id: event.id, units: units.value, amount: amount, proportion: proportion, distributionDate: date))
  }

  /// Credit the pool once at distribution, or just before the first earlier pool disposal
  /// (regulation 99). Normal pool pricing apportions the credit on a partial disposal.
  /// A nil date finishes all remaining scheduled credits for the closing holdings.
  mutating func settle(through date: Date?, beforeDraw: Bool = false, into pool: inout Section104Pool) throws {
    guard !self.pending.isEmpty else { return }
    var count = 0
    for item in self.pending {
      if let date, date < item.distributionDate, !beforeDraw { break }
      if item.amount > 0 {
        guard pool.quantity > 0 else { throw ArithmeticRangeError() }
        pool.creditIncome(item.amount, proportion: item.proportion)
        try ArithmeticRangeError.check(pool.costBasis)
      }
      self.adjustments[item.id] = ERIAdjustment(
        eligibleUnits: item.units, amount: item.amount, distributionDate: item.distributionDate,
        appliedDate: min(item.distributionDate, date ?? item.distributionDate))
      count += 1
    }
    self.pending.removeFirst(count)
  }
}
