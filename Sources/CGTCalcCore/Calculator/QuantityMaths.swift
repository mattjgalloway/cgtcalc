import Foundation

enum QuantityMaths {
  /// Division and reciprocal ratios can lose the last few significant digits in Decimal.
  /// Never erase a small balance just because its absolute size is small.
  static let arithmeticDustTolerance = Decimal(sign: .plus, exponent: -28, significand: 1)

  static func isArithmeticDust(_ value: Decimal) -> Bool {
    abs(value) <= self.arithmeticDustTolerance
  }

  static func isNearFullPoolConsumption(requested: Decimal, available: Decimal) -> Bool {
    self.isReconciledMatch(requested: requested, matched: available)
  }

  static func isReconciledMatch(requested: Decimal, matched: Decimal) -> Bool {
    guard requested > 0, matched > 0 else { return false }
    if requested == matched { return true }
    let limit = min(1, min(requested, matched)).scaled(by: self.arithmeticDustTolerance)
    return limit.isFinite && abs(requested - matched) <= limit
  }
}
