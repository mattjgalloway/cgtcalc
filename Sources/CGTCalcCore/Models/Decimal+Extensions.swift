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

  /// Foundation can trap on Linux or wrap on macOS when storing a product's
  /// exponent in an Int8. Only split out the scale when underflow is possible.
  func scaled(by factor: Decimal) -> Decimal {
    let exponent = self.exponent + factor.exponent
    guard exponent < Int(Int8.min) else { return self * factor }
    guard self.isFinite, factor.isFinite else { return .nan }
    guard !self.isZero, !factor.isZero else { return 0 }

    // Trailing zeros in the product can rescue an otherwise out-of-range exponent.
    let magnitude = self.significand * factor.significand
    let adjusted = exponent + magnitude.exponent
    guard adjusted >= Int(Int8.min) else { return .nan }
    return Decimal(sign: self.sign == factor.sign ? .plus : .minus,
                   exponent: adjusted, significand: magnitude.significand)
  }

  /// Preserve multiply-first pricing unless the intermediate product is too small to store.
  func prorated(_ units: Decimal, outOf total: Decimal) -> Decimal {
    let product = self.scaled(by: units)
    if product.isNaN, self.exponent + units.exponent < Int(Int8.min) {
      return self.scaled(by: units / total)
    }
    return product / total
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
