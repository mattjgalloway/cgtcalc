import Foundation

enum QuantityMaths {
  /// Division and reciprocal ratios can lose the last few significant digits in Decimal.
  /// Never erase a small balance just because its absolute size is small.
  static let arithmeticDustTolerance = Decimal(sign: .plus, exponent: -28, significand: 1)

  /// A fractional quantity gets the same relative protection as a whole unit.
  static func isArithmeticDust(_ value: Decimal, at scale: Decimal = 1) -> Bool {
    if value == 0 { return true }
    let limit = min(1, scale).scaled(by: self.arithmeticDustTolerance)
    return limit.isFinite && abs(value) <= limit
  }

  /// Allow the same final-digit discrepancies as the matching engine.
  static func fits(_ units: Decimal, within available: Decimal) -> Bool {
    units.isFinite && units >= 0 && available.isFinite &&
      (units <= available || self.isReconciledMatch(requested: units, matched: available))
  }

  static func isReconciledMatch(requested: Decimal, matched: Decimal) -> Bool {
    guard requested > 0, matched > 0 else { return false }
    return self.isArithmeticDust(requested - matched, at: min(requested, matched))
  }
}
