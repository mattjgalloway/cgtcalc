import Foundation

/// One set of source identities and purchase balances for all years in a checked result.
struct DisposalSources {
  private var identities = SourceIdentities()
  private var rows: [UUID: Transaction] = [:]
  private var claimed: [UUID: PurchaseShare] = [:]

  /// Original rows are optional. A purchase supplied here fixes its terms before the first sale.
  init(transactions: [Transaction]) {
    for row in transactions {
      self.rows[row.id] = row
      for id in row.sourceIDs where id != row.id { self.rows[id] = row }
    }
  }

  /// A sale owns its source IDs outright. A purchase can be shared among many sales.
  /// Also check the public breakdown against each day's combined capacity for this disposal.
  mutating func record(_ disposal: Disposal) -> Bool {
    let sale = disposal.sellTransaction
    guard self.canBeSale(sale.id), sale.sourceIDs.allSatisfy(self.canBeSale),
          self.identities.insert(sale.id, sources: sale.sourceIDs) else { return false }
    var counted = Set<UUID>()
    var days: [Date: (used: Decimal, available: Decimal, sold: Decimal)] = [:]
    for match in disposal.bedAndBreakfastMatches {
      let buy = match.buyTransaction
      let day = CalculationTimeline.day(for: buy.date)
      guard self.claim(match, on: day) else { return false }
      days[day, default: (0, 0, 0)].used += match.buyDateQuantity
      days[day, default: (0, 0, 0)].sold += match.quantity
      if counted.insert(buy.id).inserted { days[day, default: (0, 0, 0)].available += buy.quantity }
    }
    // A unit change cannot intervene on the sale day. Compare the combined
    // breakdown because attribution can move a final digit between fills.
    if let same = days[CalculationTimeline.day(for: sale.date)], same.used != same.sold,
       !QuantityMaths.isReconciledMatch(requested: same.sold, matched: same.used) { return false }
    return days.values.allSatisfy { day in
      QuantityMaths.fits(day.used, within: day.available)
    }
  }

  /// An omitted sale is allowed, but cannot reuse an input purchase or transfer.
  private func canBeSale(_ id: UUID) -> Bool {
    self.rows[id].map { $0.type == .sell } ?? true
  }

  /// Spare units in another fill cannot cover a second claim on an exhausted purchase.
  private mutating func claim(_ match: BedAndBreakfastMatch, on day: Date) -> Bool {
    let buy = match.buyTransaction
    if let first = self.rows[buy.id] {
      guard first.asset == buy.asset, CalculationTimeline.day(for: first.date) == day, first.type == buy.type,
            first.quantity == buy.quantity, first.price == buy.price, first.expenses == buy.expenses,
            first.explicitTotalCost == buy.explicitTotalCost, first.explicitTotalValue == buy.explicitTotalValue
      else { return false }
    } else {
      self.rows[buy.id] = buy
    }
    let share = match.purchaseShare
    if let used = self.claimed[buy.id] {
      guard let combined = used.adding(share) else { return false }
      self.claimed[buy.id] = combined
    } else {
      guard self.identities.insert(buy.id, sources: buy.sourceIDs),
            QuantityMaths.fits(share.units.value, within: share.total) else { return false }
      self.claimed[buy.id] = share
    }
    return true
  }
}
