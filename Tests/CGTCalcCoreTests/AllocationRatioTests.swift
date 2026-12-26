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
