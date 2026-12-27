import Foundation

/// Supplemental, reduced proportions for divisions that cannot be stored in Decimal.
/// All ledger amounts remain Decimal. If a checked intermediate exceeds the available
/// range, the caller retains the existing cumulative Decimal allocation.
struct AllocationRatio: Equatable {
  private var numerator: Int128
  private let denominator: Int128

  /// Keep a positive denominator and reserve the sign bit for subtraction.
  private init?(_ numerator: Int128, _ denominator: Int128) {
    guard numerator != .min, denominator > 0 else { return nil }
    let divisor = Self.gcd(numerator, denominator)
    self.numerator = numerator / divisor
    self.denominator = denominator / divisor
  }

  /// Decompose the base-ten coefficient without a binary floating-point conversion.
  init?(_ value: Decimal) {
    guard value.isFinite, let digits = Int128(value.significand.string) else { return nil }
    let coefficient = value < 0 ? -digits : digits
    var scale: Int128 = 1
    for _ in 0 ..< abs(value.exponent) {
      guard let next = Self.product(scale, 10) else { return nil }
      scale = next
    }
    if value.exponent < 0 {
      self.init(coefficient, scale)
    } else {
      guard let integer = Self.product(coefficient, scale) else { return nil }
      self.init(integer, 1)
    }
  }

  var isNegative: Bool { self.numerator < 0 }

  /// Return only a lossless decimal. A repeating ratio must stay unresolved.
  var exactValue: Decimal? {
    guard let top = Decimal.parse(String(self.numerator)),
          let bottom = Decimal.parse(String(self.denominator)) else { return nil }
    let value = top / bottom
    return Self(value) == self ? value : nil
  }

  /// Preserve the exact sign of a cost or a gain.
  var negated: Self {
    var copy = self
    copy.numerator = -copy.numerator
    return copy
  }

  /// Add a ledger amount without converting a repeating fraction to a decimal.
  func adding(_ amount: Decimal) -> Self? {
    Self(amount).flatMap(self.adding)
  }

  /// Combine proportions over their least common denominator.
  func adding(_ other: Self) -> Self? {
    let common = Self.gcd(self.denominator, other.denominator)
    let factor = other.denominator / common
    guard let left = Self.product(self.numerator, factor),
          let right = Self.product(other.numerator, self.denominator / common),
          let bottom = Self.product(self.denominator, factor) else { return nil }
    let (sum, overflow) = left.addingReportingOverflow(right)
    return overflow ? nil : Self(sum, bottom)
  }

  /// Apply an exact share after cancelling common factors on both diagonals.
  func share(_ units: Decimal, of total: Decimal) -> Self? {
    guard let whole = Self(total) else { return nil }
    return self.share(units, of: whole)
  }

  /// A consolidation can also leave the available unit count as a repeating ratio.
  func share(_ units: Decimal, of whole: Self) -> Self? {
    guard let part = Self(units) else { return nil }
    return self.share(part, of: whole)
  }

  /// Neither side of a pool draw need have a terminating decimal representation.
  func share(_ part: Self, of whole: Self) -> Self? {
    guard whole.numerator > 0, let inverse = Self(whole.denominator, whole.numerator) else { return nil }
    return part.multiplied(by: inverse)?.multiplied(by: self)
  }

  /// Cross-cancel before multiplying to limit intermediate overflow.
  private func multiplied(by other: Self) -> Self? {
    let a = Self.gcd(self.numerator, other.denominator)
    let b = Self.gcd(other.numerator, self.denominator)
    guard let top = Self.product(self.numerator / a, other.numerator / b),
          let bottom = Self.product(self.denominator / b, other.denominator / a) else { return nil }
    return Self(top, bottom)
  }

  /// Decline ratios outside the checked range.
  private static func product(_ lhs: Int128, _ rhs: Int128) -> Int128? {
    let (value, overflow) = lhs.multipliedReportingOverflow(by: rhs)
    return overflow ? nil : value
  }

  /// Euclidean reduction with a positive denominator.
  private static func gcd(_ lhs: Int128, _ rhs: Int128) -> Int128 {
    var a = abs(lhs)
    var b = rhs
    while b != 0 { (a, b) = (b, a % b) }
    return a
  }
}
