import Foundation

/// One identified cost in the ledger, with its original proportion when available.
/// Only the ledger amount can be passed to a recipient. Never reconstruct a lost
/// proportion from rounded source rows.
struct MatchedCost {
  let amount: Decimal
  let proportion: AllocationRatio?

  static let zero = MatchedCost(amount: 0, proportion: AllocationRatio(0))

  /// Add purchase days and the pool draw on the same basis for every outbound.
  func adding(_ other: Self) -> Self {
    Self(amount: self.amount + other.amount,
         proportion: other.proportion.flatMap { self.proportion?.adding($0) })
  }

  /// Several repeating shares can give an exact sum. Settle the difference
  /// only on a recurring partial share whose source can retain the complement.
  func settlement(for share: AllocationRatio?, within balance: Decimal) -> Decimal? {
    guard let prior = self.proportion, prior != Self.zero.proportion,
          let share, let total = prior.adding(share)?.exactValue, share.exactValue == nil
    else { return nil }
    let amount = total - self.amount
    guard self.amount + amount == total, Self.fits(amount, within: balance) else { return nil }
    return amount
  }

  /// Both sides of a partial draw must be positive and recombine exactly.
  static func fits(_ amount: Decimal, within balance: Decimal) -> Bool {
    guard amount.isFinite, balance.isFinite, amount > 0, amount < balance else { return false }
    let remainder = balance - amount
    return remainder < balance && remainder + amount == balance
  }
}
