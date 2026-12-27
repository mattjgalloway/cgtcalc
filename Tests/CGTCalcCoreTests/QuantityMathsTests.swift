@testable import CGTCalcCore
import XCTest

final class QuantityMathsTests: XCTestCase {
  func testArithmeticDustIsRelativeBelowOneUnitAndCappedAboveIt() {
    let tolerance = Decimal(sign: .plus, exponent: -28, significand: 1)
    for (units, limit) in [(Decimal(10), tolerance), (0.5, tolerance / 2)] {
      XCTAssertTrue(QuantityMaths.isArithmeticDust(limit, at: units))
      XCTAssertFalse(QuantityMaths.isArithmeticDust(2 * limit, at: units))
    }
  }

  func testLegacySplitCannotDiscardMoreThanATrillionthOfAUnit() throws {
    // A large holding would permit a larger discrepancy under a relative tolerance alone.
    for (factor, full) in [("0.50000000000000005", true), ("0.5000000000000001", false)] {
      var units = UnitBalance(20000)
      let split = try AssetEvent(date: TestSupport.date("01/01/2024"), asset: "F",
                                 kind: .split(multiplier: XCTUnwrap(Decimal.parse(factor))))
      try units.rescale(by: XCTUnwrap(UnitRatio(split)))
      XCTAssertEqual(units.isFullDisposal(10000), full, factor)
    }
  }

  func testNearFullPoolConsumptionRequiresPositiveAvailableQuantity() throws {
    let tolerance = try XCTUnwrap(Decimal.parse("0.00000001"))

    XCTAssertFalse(UnitBalance().isFullDisposal(tolerance))
  }

  func testReconciledMatchRequiresPositiveMatchedQuantity() throws {
    let tolerance = try XCTUnwrap(Decimal.parse("0.00000001"))

    XCTAssertFalse(QuantityMaths.isReconciledMatch(requested: tolerance, matched: 0))
  }
}
