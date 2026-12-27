@testable import CGTCalcCore
import XCTest

final class EventAllocationMathTests: XCTestCase {
  func testDividendCannotReduceMatchedAcquisitionCost() {
    let dividend = TestSupport.dividend("01/06/2024", "F", 10, 5)
    let allocation = CapitalReturnAllocation()
    XCTAssertNil(allocation.proportionalPoolAdjustment(for: dividend))
    XCTAssertThrowsError(try allocation.allocate(
      dividend, eventUnits: UnitBalance(6), attributableCost: 60, remainingMatchedCost: 60))
    {
      XCTAssertEqual($0 as? CapitalReturnAllocation.SettlementError, .inconsistentAllocation)
    }
  }

  func testCapitalReturnCannotSettleMoreThanTheVoucher() throws {
    let event = TestSupport.capReturn("01/06/2024", "F", 10, 5)
    let allocation = try CapitalReturnAllocation().allocate(
      event, eventUnits: UnitBalance(6), attributableCost: 60, remainingMatchedCost: 60)
    XCTAssertEqual(try allocation.poolReduction(for: event, groupIICost: 100, poolCost: 100), 2)

    let duplicated = CapitalReturnAllocation.adding(allocation, allocation)
    XCTAssertThrowsError(try duplicated.poolReduction(for: event, groupIICost: 200, poolCost: 200)) {
      XCTAssertEqual($0 as? CapitalReturnAllocation.SettlementError, .inconsistentAllocation)
    }
  }

  func testNonfiniteAmountsAndIntermediateOverflowFailBeforeRounding() throws {
    let large = Decimal.greatestFiniteMagnitude
    XCTAssertThrowsError(try EventAllocationMath.cumulativeValue(
      totalValue: .nan, allocatedQuantity: 1, totalQuantity: 1))
    {
      XCTAssertTrue($0 is ArithmeticRangeError)
    }
    XCTAssertThrowsError(try EventAllocationMath.proportionalValue(
      eventValue: large, destinationQuantity: 2, eligibleQuantity: 3))
    {
      XCTAssertTrue($0 is ArithmeticRangeError)
    }
    XCTAssertEqual(try EventAllocationMath.cumulativeValue(
      totalValue: large, allocatedQuantity: 3, totalQuantity: 3), large)
  }

  func testNormalizesRepeatingProportionsToTenDecimalPlaces() throws {
    XCTAssertEqual(
      try EventAllocationMath.proportionalValue(eventValue: 90, destinationQuantity: 0, eligibleQuantity: 3),
      0)
    XCTAssertEqual(
      try EventAllocationMath.proportionalValue(eventValue: 90, destinationQuantity: 1, eligibleQuantity: 3),
      30)
    XCTAssertEqual(
      try EventAllocationMath.proportionalValue(eventValue: 90, destinationQuantity: 2, eligibleQuantity: 3),
      60)
    XCTAssertEqual(
      try EventAllocationMath.proportionalValue(eventValue: 100, destinationQuantity: 1, eligibleQuantity: 7),
      Decimal.parse("14.2857142857"))
  }

  func testDoesNotSnapMeaningfulValuesAcrossWholePoundBoundary() throws {
    XCTAssertEqual(
      try EventAllocationMath.proportionalValue(
        eventValue: XCTUnwrap(Decimal.parse("89.999997")),
        destinationQuantity: 1,
        eligibleQuantity: 3),
      Decimal.parse("29.999999"))
    XCTAssertEqual(
      try EventAllocationMath.proportionalValue(
        eventValue: XCTUnwrap(Decimal.parse("90.000003")),
        destinationQuantity: 1,
        eligibleQuantity: 3),
      Decimal.parse("30.000001"))
  }
}
