@testable import CGTCalcCore
import XCTest

final class DecimalScalingTests: XCTestCase {
  func testProductAtAndBelowSmallestStoredExponent() {
    let small = Decimal(sign: .plus, exponent: -64, significand: 1)
    let smaller = Decimal(sign: .plus, exponent: -65, significand: 1)
    let minimum = Decimal(sign: .plus, exponent: -128, significand: 1)
    XCTAssertEqual(small.scaled(by: small), minimum)
    XCTAssertTrue(small.scaled(by: smaller).isNaN)
    XCTAssertTrue(smaller.scaled(by: small).isNaN)
    XCTAssertEqual(minimum.scaled(by: 0), 0)
  }

  func testSignificandProductCanBringExponentBackIntoRange() {
    let lhs = Decimal(sign: .plus, exponent: -65, significand: 2)
    let rhs = Decimal(sign: .plus, exponent: -64, significand: 5)
    let minimum = Decimal(sign: .plus, exponent: -128, significand: 1)
    XCTAssertEqual(lhs.scaled(by: rhs), minimum)
    XCTAssertEqual(rhs.scaled(by: lhs), minimum)
    XCTAssertEqual(lhs.scaled(by: -rhs), -minimum)
  }

  func testUnrepresentableToleranceRequiresAnExactMatch() {
    let quantity = Decimal(sign: .plus, exponent: -110, significand: 1)
    XCTAssertTrue(QuantityMaths.isReconciledMatch(requested: quantity, matched: quantity))
    XCTAssertFalse(QuantityMaths.isReconciledMatch(requested: quantity, matched: quantity * 2))
  }

  func testPartialAllocationCanSurviveAnUnrepresentableIntermediateProduct() {
    let cost = Decimal(sign: .plus, exponent: -70, significand: 2)
    let unit = Decimal(sign: .plus, exponent: -70, significand: 1)
    let allocation = CostAllocation(cost: cost, quantity: unit * 2)
    XCTAssertEqual(allocation.through(unit), unit)
    XCTAssertEqual(allocation.draw(unit, remainingQuantity: unit * 2, remainingCost: cost), unit)
  }
}
