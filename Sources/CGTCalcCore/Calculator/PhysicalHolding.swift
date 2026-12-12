import Foundation

/// Physical units and the acquisition days still eligible for the next equalisation.
/// Group I units need only a quantity. A distribution moves all survivors into Group I.
struct PhysicalHolding {
  private struct Lot {
    var quantity: Decimal
    var cost: Decimal
  }

  private(set) var quantity: Decimal = 0
  private var lots: [Lot] = []
  var groupIIQuantity: Decimal { self.lots.reduce(0) { $0 + $1.quantity } }
  var groupIICost: Decimal { self.lots.reduce(0) { $0 + $1.cost } }

  /// Replay one trading day and return the acquisitions no longer held at its close.
  mutating func apply(_ trades: [Transaction]) -> Decimal {
    let buys = AcquisitionDay(trades.filter(\.type.isAcquisition), usedQuantities: [:]).pricing
    let out = trades.filter { !$0.type.isAcquisition }.reduce(Decimal(0)) { $0 + $1.quantity }

    // Use older units first. Any excess outflow or existing shortfall consumes today's purchases.
    if out > 0 {
      var remaining = out - max(0, self.quantity - self.groupIIQuantity)
      for index in self.lots.indices where remaining > 0 {
        let lot = self.lots[index]
        let used = min(remaining, lot.quantity)
        self.lots[index].cost -= CostAllocation(cost: lot.cost, quantity: lot.quantity).through(used)
        self.lots[index].quantity -= used
        remaining -= used
      }
      self.lots.removeAll { $0.quantity == 0 }
    }
    self.quantity += buys.quantity - out
    let surviving = min(buys.quantity, max(0, self.quantity))
    if surviving > 0 {
      self.lots.append(Lot(quantity: surviving, cost: buys.through(surviving)))
    }
    return buys.quantity - surviving
  }

  /// A restructure changes units only.
  mutating func rescale(by ratio: UnitRatio) {
    self.quantity = ratio.forward(self.quantity)
    for index in self.lots.indices {
      self.lots[index].quantity = ratio.forward(self.lots[index].quantity)
    }
  }

  /// Both components on one distribution date share the same opening entitlement.
  mutating func closePeriod() {
    self.lots.removeAll()
  }
}
