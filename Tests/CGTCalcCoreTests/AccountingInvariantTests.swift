@testable import CGTCalcCore
import Foundation
import XCTest

final class AccountingInvariantTests: XCTestCase {
  func testSingleSourceCannotExplainMoreThanItsAvailableAmount() throws {
    XCTAssertEqual(try CostAllocation.attribute(1, to: [1]), [1])
    XCTAssertThrowsError(try CostAllocation.attribute(2, to: [1])) { XCTAssertTrue($0 is ArithmeticRangeError) }
  }

  func testCostSharesAndRepeatedDrawsConserveThePurchase() throws {
    let tiny = try XCTUnwrap(Decimal.parse("0.0000000000000000000000001"))
    for cost: Decimal in [0, tiny, 1, 1001] {
      for units in [3, 7, 11, 19] {
        let allocation = CostAllocation(cost: cost, quantity: Decimal(units))
        XCTAssertEqual(allocation.through(0), 0)
        XCTAssertEqual(allocation.through(Decimal(units)), cost)
        var shares: Decimal = 0
        var drawn: Decimal = 0
        for start in 0 ..< units {
          shares += allocation.share(from: Decimal(start), to: Decimal(start + 1))
          let draw = allocation.draw(1, remainingQuantity: Decimal(units - start), remainingCost: cost - drawn)
          XCTAssertGreaterThanOrEqual(draw, 0)
          drawn += draw
          XCTAssertLessThanOrEqual(drawn, cost)
        }
        XCTAssertEqual(shares, cost)
        XCTAssertEqual(drawn, cost)
      }
    }
  }

  func testPhysicalEntitlementFollowsSurvivingLotsAcrossAPeriodAndRestructure() throws {
    var holding = PhysicalHolding()
    XCTAssertEqual(holding.apply([TestSupport.buy("01/01/2020", "A", 5, 1, 0)]).unavailable, 0)
    holding.closePeriod()
    XCTAssertEqual(holding.quantity, 5)
    XCTAssertEqual(holding.groupIIQuantity, 0)
    XCTAssertEqual(holding.apply([TestSupport.buy("02/01/2020", "A", 4, 10, 4)]).unavailable, 0)
    XCTAssertEqual(holding.apply([TestSupport.buy("03/01/2020", "A", 2, 20, 0)]).unavailable, 0)
    // Five old units and two from the first purchase leave two £11 and two £20 units.
    XCTAssertEqual(holding.apply([TestSupport.sell("04/01/2020", "A", 7, 1, 0)]).unavailable, 0)
    XCTAssertEqual(holding.quantity, 4)
    XCTAssertEqual(holding.groupIIQuantity, 4)
    XCTAssertEqual(holding.groupIICost, 62)
    let event = AssetEvent(date: TestSupport.date("05/01/2020"), asset: "A", oldUnits: 2, newUnits: 3)
    try holding.rescale(by: XCTUnwrap(UnitRatio(event)))
    XCTAssertEqual(holding.groupIIQuantity, 6)
    XCTAssertEqual(holding.groupIICost, 62)
    // Two new units are sold immediately. Only the other two can receive equalisation.
    XCTAssertEqual(holding.apply([
      TestSupport.sell("06/01/2020", "A", 8, 1, 0),
      TestSupport.buy("06/01/2020", "A", 4, 5, 2)
    ]).unavailable, 2)
    XCTAssertEqual(holding.groupIIQuantity, 2)
    XCTAssertEqual(holding.groupIICost, 11)
    holding.closePeriod()
    XCTAssertEqual(holding.quantity, 2)
    XCTAssertEqual(holding.groupIIQuantity, 0)
    XCTAssertEqual(holding.groupIICost, 0)
  }

  func testShortfallExcludesOnlyTheReplacementsNeededToCoverIt() {
    var holding = PhysicalHolding()
    XCTAssertEqual(holding.apply([TestSupport.sell("01/01/2020", "A", 5, 10, 0)]).unavailable, 0)
    XCTAssertEqual(holding.apply([TestSupport.buy("02/01/2020", "A", 3, 10, 0)]).unavailable, 3)
    XCTAssertEqual(holding.quantity, -2)
    XCTAssertEqual(holding.groupIICost, 0)
    XCTAssertEqual(holding.apply([TestSupport.buy("03/01/2020", "A", 6, 20, 3)]).unavailable, 2)
    XCTAssertEqual(holding.quantity, 4)
    XCTAssertEqual(holding.groupIIQuantity, 4)
    XCTAssertEqual(holding.groupIICost, 82)
  }
}
