import Foundation

enum EventAllocationMath {
  /// Default scale for proportional event values when an exact matched net cost is unavailable.
  static let monetaryScale = 10

  /// Check the intermediate product before any rounding or cost-floor comparison.
  static func proportionalValue(eventValue: Decimal, destinationQuantity: Decimal,
                                eligibleQuantity: Decimal) throws -> Decimal
  {
    try ArithmeticRangeError.check(eventValue, destinationQuantity, eligibleQuantity)
    guard eventValue > 0, destinationQuantity > 0, eligibleQuantity > 0 else { return 0 }
    let share = eventValue.prorated(destinationQuantity, outOf: eligibleQuantity)
    try ArithmeticRangeError.check(share)
    return share.rounded(to: self.monetaryScale)
  }

  /// Both distribution types have non-negative values. A full allocation preserves
  /// the original amount even when it has more than ten fractional digits.
  static func cumulativeValue(totalValue: Decimal, allocatedQuantity: Decimal,
                              totalQuantity: Decimal) throws -> Decimal
  {
    try ArithmeticRangeError.check(totalValue, allocatedQuantity, totalQuantity)
    guard totalValue > 0, allocatedQuantity > 0, totalQuantity > 0 else { return 0 }
    guard allocatedQuantity < totalQuantity else { return totalValue }
    return try self.proportionalValue(
      eventValue: totalValue,
      destinationQuantity: allocatedQuantity,
      eligibleQuantity: totalQuantity)
  }
}
