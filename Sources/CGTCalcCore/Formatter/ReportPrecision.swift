import Foundation

/// Display only. Keep the original decimals for calculations and source listings.
struct ReportPrecision {
  static let halfPenny = Decimal(5) / 1000
  static let moneyPlaces = 5
  private let unitPrice: Decimal
  private let tolerance: Decimal

  /// Use the highest price in a working so the same quantity always looks the same.
  init(unitPrice: Decimal, termCount: Int = 1) {
    self.unitPrice = unitPrice
    self.tolerance = Self.halfPenny / Decimal(termCount)
  }

  /// Keep extra digits when an expensive unit magnifies a quantity difference.
  func quantity(_ value: Decimal) -> Decimal {
    self.displayed(value, places: 8, multiplier: self.unitPrice)
  }

  /// A rate affects every unit, while an expense or adjustment is applied once.
  func amount(_ value: Decimal, units: Decimal = 1) -> Decimal {
    self.displayed(value, places: Self.moneyPlaces, multiplier: units)
  }

  /// Never turn a nonzero component into a zero in the equation.
  private func displayed(_ value: Decimal, places: Int, multiplier: Decimal) -> Decimal {
    var scale = places
    while scale < -value.exponent {
      let rounded = value.rounded(to: scale)
      let difference = abs(value - rounded).scaled(by: abs(multiplier))
      if rounded != 0, difference.isFinite, difference < self.tolerance { return rounded }
      scale += 1
    }
    return value
  }
}
