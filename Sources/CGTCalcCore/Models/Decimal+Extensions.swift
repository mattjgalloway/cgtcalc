import Foundation

extension Decimal {
  private static let cgtLocale = Locale(identifier: "en_GB")

  /// Parses a decimal using the calculator's fixed locale.
  /// - Parameter string: Numeric text in calculator format.
  /// - Returns: The parsed decimal, or `nil` if invalid.
  static func parse(_ string: String) -> Decimal? {
    Decimal(string: string, locale: self.cgtLocale)
  }

  /// Rounds a decimal to a fixed scale using the supplied rounding mode.
  /// - Parameters:
  ///   - scale: Number of decimal places to keep.
  ///   - roundingMode: Foundation decimal rounding mode.
  /// - Returns: The rounded decimal.
  func rounded(to scale: Int, roundingMode: NSDecimalNumber.RoundingMode = .plain) -> Decimal {
    var input = self
    var result: Decimal = .zero
    NSDecimalRound(&result, &input, scale, roundingMode)
    return result
  }

  /// Some Foundation versions wrap the exponent on underflow and return a large finite number.
  /// A positive scale must preserve the direction of the change.
  func scaled(by factor: Decimal) -> Decimal {
    let product = self * factor
    guard self > 0, factor > 0 else { return product }
    guard product.isFinite, product > 0,
          factor >= 1 || product <= self, factor <= 1 || product >= self else { return .nan }
    return product
  }

  var string: String {
    var input = self
    return NSDecimalString(&input, Self.cgtLocale)
  }
}

/// An invalid intermediate value must never be treated as a zero balance.
public struct ArithmeticRangeError: Error, LocalizedError {
  public var errorDescription: String? {
    "A calculated value is outside the supported decimal range."
  }

  static func check(_ amounts: Decimal...) throws {
    guard amounts.allSatisfy(\.isFinite) else { throw Self() }
  }
}
