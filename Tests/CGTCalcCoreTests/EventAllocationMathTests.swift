@testable import CGTCalcCore
import XCTest

final class EventAllocationMathTests: XCTestCase {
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
