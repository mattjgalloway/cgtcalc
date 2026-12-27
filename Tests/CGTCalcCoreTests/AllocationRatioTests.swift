@testable import CGTCalcCore
import XCTest

final class AllocationRatioTests: XCTestCase {
  func testUnresolvedShareCanBecomeExactAfterChangesToBasis() throws {
    let third = try XCTUnwrap(AllocationRatio(4)?.share(1, of: 3))
    XCTAssertNil(third.exactValue)
    let combined = try third.adding(XCTUnwrap(AllocationRatio(12)))
    XCTAssertEqual(combined?.share(3, of: 4)?.exactValue, 10)
    XCTAssertEqual(try combined?.adding(XCTUnwrap(AllocationRatio(-12))), third)
  }

  func testPurchaseShareCancelsLargeUnitWeightsBeforeApplyingATinyFee() throws {
    let units = Decimal(sign: .plus, exponent: 15, significand: 1)
    let fee = Decimal(sign: .plus, exponent: -24, significand: 1)
    let day = CostAllocation(cost: fee, quantity: 3 * units)
    let third = try XCTUnwrap(day.proportion(UnitBalance(units)))
    XCTAssertEqual(third.adding(third)?.adding(third)?.exactValue, fee)
    // A genuine fraction outside the checked range still uses the Decimal endpoint.
    let tiny = Decimal(sign: .plus, exponent: -50, significand: 1)
    let fallback = CostAllocation(cost: tiny, quantity: 2)
    XCTAssertNil(fallback.proportion(UnitBalance(1)))
    XCTAssertEqual(fallback.through(1), tiny) // Half a unit at the input scale rounds up.
  }

  func testCrossCancellationAndCheckedLimits() throws {
    let large = Decimal(sign: .plus, exponent: 35, significand: 1)
    let value = try XCTUnwrap(AllocationRatio(large))
    XCTAssertEqual(value.share(large, of: large)?.exactValue, large)
    XCTAssertNil(value.share(large, of: 1))
    XCTAssertNil(value.share(1, of: 0))
    XCTAssertNil(AllocationRatio(.nan))
    XCTAssertNil(AllocationRatio(Decimal(sign: .plus, exponent: -100, significand: 1)))
    let maximum = try XCTUnwrap(AllocationRatio(XCTUnwrap(Decimal.parse(String(Int128.max)))))
    XCTAssertNil(maximum.adding(maximum))
  }
}
