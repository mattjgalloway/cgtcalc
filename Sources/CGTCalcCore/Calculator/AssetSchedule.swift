import Foundation

/// Immutable, normalized days for one asset. A fresh ledger owns the replay cursor for each run.
struct AssetSchedule {
  struct Purchase {
    let date: Date
    let rows: [Transaction]
    let reserved: Decimal
    let nextOutbound: Date?
  }

  let purchases: [Purchase]
  let events: [AssetEvent]
  let actions: [Section104Processor.Action]

  init(buys: [Transaction], outbounds: [Transaction], events: [AssetEvent]) {
    let reservations = Dictionary(grouping: outbounds, by: \.date)
      .mapValues { $0.reduce(Decimal.zero) { $0 + $1.quantity } }
    let dates = reservations.keys.sorted()
    var cursor = dates.startIndex
    self.purchases = Dictionary(grouping: buys, by: \.date).sorted { $0.key < $1.key }.map { date, rows in
      while cursor < dates.endIndex, dates[cursor] <= date { cursor += 1 }
      return Purchase(date: date, rows: rows.sorted(by: CalculationTimeline.transactionSortsBefore),
                      reserved: reservations[date, default: 0],
                      nextOutbound: cursor < dates.endIndex ? dates[cursor] : nil)
    }
    self.events = events
    self.actions = Section104Processor.actions(buys: buys, events: events, after: .distantPast, through: nil)
  }

  /// Locate the first candidate once, then visit only days inside the matching window.
  func candidates(from start: Date, through end: Date) -> ArraySlice<Purchase> {
    var lower = self.purchases.startIndex
    var upper = self.purchases.endIndex
    while lower < upper {
      let middle = lower + (upper - lower) / 2
      if self.purchases[middle].date < start { lower = middle + 1 } else { upper = middle }
    }
    return self.purchases[lower...].prefix(while: { $0.date <= end })
  }
}
