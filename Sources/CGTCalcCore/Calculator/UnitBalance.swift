import Foundation

/// A unit count may repeat between a consolidation and its inverse.
/// Preserve the ratio through intervening trades until it becomes a decimal again.
struct UnitBalance {
  private(set) var value: Decimal
  private(set) var fraction: AllocationRatio?
  private(set) var hasDecimalMultiplier = false

  init(_ value: Decimal = 0) {
    self.value = value
  }

  /// Fractional legacy multipliers can approximate an exact restructure ratio.
  /// Limit their extra tolerance to whole-unit closures and at most a trillionth of a unit.
  func isFullDisposal(_ requested: Decimal) -> Bool {
    if QuantityMaths.isReconciledMatch(requested: requested, matched: self.value) { return true }
    guard self.hasDecimalMultiplier, requested > 0, requested == requested.rounded(to: 0) else { return false }
    let relative = Decimal(sign: .plus, exponent: -15, significand: 1)
    let cap = Decimal(sign: .plus, exponent: -12, significand: 1)
    return abs(self.value - requested) <= min(cap, requested * relative)
  }

  /// Convert at the original ratio, retaining a Decimal for quantity comparisons.
  mutating func rescale(by ratio: UnitRatio) {
    if self.value > 0, ratio.decimalMultiplier { self.hasDecimalMultiplier = true }
    self.update(ratio.forward(self.value), fraction: self.proportion?.share(ratio.newUnits, of: ratio.oldUnits))
  }

  /// Preserve recurring purchase units when sharing a debit among fills or outbounds.
  func prorated(_ part: Decimal, outOf total: Decimal) -> Self {
    if part == total { return self }
    if self.fraction == nil, self.value == total { return Self(part) }
    var result = Self()
    // Even a representable share can have an out-of-range intermediate product.
    let exponent = self.value.exponent + part.exponent
    var share = exponent <= Int(Int8.max) ? self.value.prorated(part, outOf: total) : .nan
    if !share.isFinite { share = self.value.scaled(by: part / total) }
    result.update(share, fraction: self.proportion?.share(part, of: total))
    return result
  }

  /// A sale or purchase changes the outstanding numerator in current units.
  mutating func add(_ units: Decimal) {
    self.update(self.value + units, fraction: self.fraction?.adding(units))
    if self.value <= 0 { self.hasDecimalMultiplier = false }
  }

  /// Combine independently converted lots on the same unit basis.
  func adding(_ other: Self) -> Self {
    var result = self
    if let otherFraction = other.fraction {
      result.update(self.value + other.value, fraction: self.proportion?.adding(otherFraction))
    } else {
      result.add(other.value)
    }
    return result
  }

  /// Combine purchase claims without losing a positive debit at the larger claim's scale.
  func adding(_ other: Self, within total: Decimal) -> Self? {
    guard self.value.isFinite, other.value.isFinite, self.value >= 0, other.value >= 0,
          total.isFinite, total > 0 else { return nil }
    let sum = self.adding(other)
    guard sum.value.isFinite else { return nil }
    if self.value > 0, other.value > 0 {
      if self.fraction == nil, self.value == total { return nil }
      if other.fraction == nil, other.value == total { return nil }
      if sum.fraction == nil, !sum.retains(self, other) { return nil }
      if sum.value == total, sum.fraction != nil, !Self(total).covers(sum) { return nil }

      // The last draw takes the computed remainder. Adding it back can differ
      // from the original total beyond the range of the checked fractions.
      if sum.value != total {
        let remaining = Self(total).subtracting(self)
        if remaining.value == other.value, remaining.fraction == other.fraction { return Self(total) }
      }
    }
    return QuantityMaths.fits(sum.value, within: total) ? sum : nil
  }

  /// Check the smaller claim by subtracting the larger from the recorded sum.
  /// A later sale must not be able to spend units lost in a partial addition.
  private func retains(_ first: Self, _ second: Self) -> Bool {
    let (larger, smaller) = first.value >= second.value ? (first, second) : (second, first)
    // A recurring remainder can be smaller than one digit of the sum.
    if let fraction = larger.fraction, let exact = self.proportion?.adding(fraction.negated),
       exact == smaller.proportion { return true }
    let recorded = self.subtracting(larger)
    guard recorded.value > 0 else { return false }
    if recorded.value >= smaller.value {
      if recorded.fraction == nil, smaller.fraction == nil { return true }
      return recorded.covers(smaller)
    }
    return QuantityMaths.isArithmeticDust(smaller.value - recorded.value, at: self.value)
  }

  /// Subtract a converted match without turning its recurring units into an exact input.
  func subtracting(_ other: Self) -> Self {
    var debit = other
    debit.value = -other.value
    debit.fraction = other.fraction?.negated
    return self.adding(debit)
  }

  private var proportion: AllocationRatio? { self.fraction ?? AllocationRatio(self.value) }

  /// Both the eligible balance and its matched portion can repeat after a conversion.
  func share(of value: Decimal, outOf total: Self) -> AllocationRatio? {
    guard let whole = total.proportion else { return nil }
    return self.proportion?.share(value, of: whole)
  }

  /// The remaining pool cost may itself be a proportion of an earlier cost.
  func share(of cost: AllocationRatio, outOf total: Self) -> AllocationRatio? {
    guard let part = self.proportion, let whole = total.proportion else { return nil }
    return cost.share(part, of: whole)
  }

  /// Exhaustion uses the original ratios. A broker quantity tolerance could consume a real residual.
  func covers(_ total: Self) -> Bool {
    if let whole = total.proportion, let difference = self.proportion?.adding(whole.negated) {
      return !difference.isNegative
    }
    return self.value >= total.value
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
