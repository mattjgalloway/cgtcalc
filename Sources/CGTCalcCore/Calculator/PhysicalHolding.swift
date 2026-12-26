import Foundation

/// Physical units and the acquisition days still eligible for the next equalisation.
/// Group I units need only a quantity. A distribution moves all survivors into Group I.
struct PhysicalHolding {
  private struct Lot {
    var units: UnitBalance
    var quantity: Decimal { self.units.value }
    var cost: Decimal
  }

  private var units = UnitBalance()
  var quantity: Decimal { self.units.value }
  private var lots: [Lot] = []
  var groupIIUnits: UnitBalance { self.lots.reduce(UnitBalance()) { $0.adding($1.units) } }
  var groupIIQuantity: Decimal { self.groupIIUnits.value }
  var groupIICost: Decimal { self.lots.reduce(0) { $0 + $1.cost } }

  /// Replay one trading day, recording any legacy exit and purchases no longer held at its close.
  mutating func apply(_ trades: [Transaction]) -> (unavailable: Decimal, exitCorrection: Decimal?) {
    let buys = AcquisitionDay(trades.filter(\.type.isAcquisition), usedQuantities: [:]).pricing
    let out = trades.filter { !$0.type.isAcquisition }.reduce(Decimal(0)) { $0 + $1.quantity }

    // Test the opening balance before adding today's purchases. A genuine shortfall
    // still consumes later buys, while a whole-unit closure ends the old entitlement.
    var exitCorrection: Decimal?
    if self.units.isFullDisposal(out) {
      if self.units.hasDecimalMultiplier { exitCorrection = out - self.quantity }
      self = PhysicalHolding()
    } else if self.units.hasDecimalMultiplier, self.units.isFullDisposal(out - buys.quantity) {
      // Selling the old position and all of today's purchases leaves no eligible units.
      let correction = out - buys.quantity - self.quantity
      self = PhysicalHolding()
      return (buys.quantity, correction)
    } else if out > 0 {
      var remaining = out - max(0, self.quantity - self.groupIIQuantity)
      for index in self.lots.indices where remaining > 0 {
        let lot = self.lots[index]
        let used = min(remaining, lot.quantity)
        self.lots[index].cost -= CostAllocation(cost: lot.cost, quantity: lot.quantity).through(used)
        self.lots[index].units.add(-used)
        remaining -= used
      }
      self.units.add(-out)
      self.lots.removeAll { $0.quantity == 0 }
    }
    self.units.add(buys.quantity)
    let surviving = min(buys.quantity, max(0, self.quantity))
    if surviving > 0 {
      self.lots.append(Lot(units: UnitBalance(surviving), cost: buys.through(surviving)))
    }
    return (buys.quantity - surviving, exitCorrection)
  }

  /// A restructure changes units only.
  mutating func rescale(by ratio: UnitRatio) {
    self.units.rescale(by: ratio)
    for index in self.lots.indices {
      self.lots[index].units.rescale(by: ratio)
    }
  }

  /// Both components on one distribution date share the same opening entitlement.
  mutating func closePeriod() {
    self.lots.removeAll()
  }
}
