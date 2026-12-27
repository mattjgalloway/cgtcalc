import Foundation

/// Immutable, normalized days for one asset. A fresh ledger owns the replay cursor for each run.
struct AssetSchedule {
  struct Purchase {
    let date: Date
    let day: AcquisitionDay
    let reserved: Decimal
    let nextOutbound: Date?
  }

  /// There is one deposit per purchase date. A closing ERI may follow it.
  enum Action {
    case purchase(Purchase)
    case event(AssetEvent)

    var date: Date {
      switch self {
      case .purchase(let purchase): purchase.date
      case .event(let event): event.date
      }
    }
  }

  let purchases: [Purchase]
  let events: [AssetEvent]
  let actions: [Action]

  /// Compile the matching index and pool replay stream from the same ordered purchases.
  init(buys: [Transaction], outbounds: [Transaction], events: [AssetEvent]) {
    let reservations = Dictionary(grouping: outbounds, by: \.date)
      .mapValues { $0.reduce(Decimal.zero) { $0 + $1.quantity } }
    let dates = reservations.keys.sorted()
    var cursor = dates.startIndex
    self.purchases = Dictionary(grouping: buys, by: \.date).sorted { $0.key < $1.key }.map { date, rows in
      while cursor < dates.endIndex, dates[cursor] <= date { cursor += 1 }
      let day = AcquisitionDay(rows.sorted(by: CalculationTimeline.transactionSortsBefore))
      return Purchase(date: date, day: day,
                      reserved: reservations[date, default: 0],
                      nextOutbound: cursor < dates.endIndex ? dates[cursor] : nil)
    }
    self.events = events.sorted(by: CalculationTimeline.assetEventSortsBefore)
    // A stable sort preserves event priority and places the purchase first on a shared day.
    self.actions = (self.purchases.map(Action.purchase) + self.events.map(Action.event))
      .sorted { $0.date < $1.date }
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
