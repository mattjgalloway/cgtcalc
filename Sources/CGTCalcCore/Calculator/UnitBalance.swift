import Foundation

/// A unit count may repeat between a consolidation and its inverse.
/// Preserve the ratio through intervening trades until it becomes a decimal again.
struct UnitBalance {
  private(set) var value: Decimal
  private(set) var fraction: AllocationRatio?

  init(_ value: Decimal = 0) {
    self.value = value
  }

  /// Convert at the original ratio, retaining a Decimal for quantity comparisons.
  mutating func rescale(by ratio: UnitRatio) {
    let prior = self.fraction ?? AllocationRatio(self.value)
    self.update(ratio.forward(self.value), fraction: prior?.share(ratio.newUnits, of: ratio.oldUnits))
  }

  /// A sale or purchase changes the outstanding numerator in current units.
  mutating func add(_ units: Decimal) {
    self.update(self.value + units, fraction: self.fraction?.adding(units))
  }

  /// Use a recovered value only if converting it to Decimal loses nothing.
  private mutating func update(_ decimal: Decimal, fraction: AllocationRatio?) {
    if let exact = fraction?.exactValue {
      self.value = exact
      self.fraction = nil
    } else {
      self.value = decimal
      self.fraction = decimal == 0 ? nil : fraction
    }
  }
}
