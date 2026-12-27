import Foundation

/// Every fill on a purchase day supplies the same proportion of its units.
/// Keep that proportion on the original day basis so recurring debits can
/// reconcile before any division by the size of the day.
struct PurchaseShare {
  let units: UnitBalance
  let total: Decimal

  /// Only the sale's share of a mixed outbound appears in the disposal.
  func prorated(_ part: Decimal, outOf whole: Decimal) -> Self {
    Self(units: self.units.prorated(part, outOf: whole), total: self.total)
  }

  /// Histories may include different fills on the same day. Express both
  /// claims on the smaller basis to avoid scaling either numerator up.
  /// A manual match uses the quantity of the individual purchase as its basis.
  func adding(_ other: Self) -> Self? {
    let common = min(self.total, other.total)
    let left = self.units.prorated(common, outOf: self.total)
    let right = other.units.prorated(common, outOf: other.total)
    guard left.value > 0 || self.units.value == 0, right.value > 0 || other.units.value == 0,
          let sum = left.adding(right, within: common) else { return nil }
    return Self(units: sum, total: common)
  }
}
