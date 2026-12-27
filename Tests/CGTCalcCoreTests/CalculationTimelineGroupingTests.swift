@testable import CGTCalcCore
import XCTest

final class CalculationTimelineGroupingTests: XCTestCase {
  func testCanonicalEventOrderPrecedesSourceOrderAndUUID() throws {
    let earlyID = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let lateID = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    let capitalReturn = AssetEvent(
      id: earlyID,
      sourceOrder: 0,
      date: TestSupport.date("15/06/2020"),
      asset: "TEST",
      kind: .capitalReturn(amount: 100, value: 3))
    let dividend = AssetEvent(
      id: lateID,
      sourceOrder: 1,
      date: TestSupport.date("15/06/2020"),
      asset: "TEST",
      kind: .dividend(amount: 100, value: 5))

    XCTAssertEqual(
      [capitalReturn, dividend].sorted(by: CalculationTimeline.assetEventSortsBefore).map(\.id),
      [lateID, earlyID])
  }

  func testEqualPriorityEventsUseSourceOrderThenFixedUUID() throws {
    let firstID = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let secondID = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    let first = AssetEvent(
      id: firstID,
      date: TestSupport.date("15/06/2020"),
      asset: "TEST",
      kind: .dividend(amount: 50, value: 2))
    var second = AssetEvent(
      id: secondID,
      date: TestSupport.date("15/06/2020"),
      asset: "TEST",
      kind: .dividend(amount: 50, value: 3))

    XCTAssertEqual(
      [second, first].sorted(by: CalculationTimeline.assetEventSortsBefore).map(\.id),
      [firstID, secondID])

    second.sourceOrder = 3
    XCTAssertTrue(CalculationTimeline.assetEventSortsBefore(second, first))
    XCTAssertFalse(CalculationTimeline.assetEventSortsBefore(first, second))
  }

  func testGroupsSameAssetDayAndTypeBySummingAmountAndValue() {
    let events = [
      TestSupport.dividend("15/06/2020", "TEST", 25, 2),
      TestSupport.dividend("15/06/2020", "TEST", 75, 9)
    ]

    let grouped = CalculationTimeline.groupDistributions(events)

    XCTAssertEqual(grouped.count, 1)
    XCTAssertEqual(grouped[0].distribution?.amount, 100)
    XCTAssertEqual(grouped[0].distribution?.value, 11)
  }

  func testKeepsDividendAndCapitalReturnAsSeparateLogicalEvents() {
    let events = [
      TestSupport.dividend("15/06/2020", "TEST", 50, 5),
      TestSupport.capReturn("15/06/2020", "TEST", 50, 3),
      TestSupport.dividend("15/06/2020", "TEST", 50, 6),
      TestSupport.capReturn("15/06/2020", "TEST", 50, 4)
    ]

    let grouped = CalculationTimeline.groupDistributions(events)

    XCTAssertEqual(grouped.count, 2)
    XCTAssertEqual(grouped[0].distribution?.category, .dividend)
    XCTAssertEqual(grouped[0].distribution?.amount, 100)
    XCTAssertEqual(grouped[0].distribution?.value, 11)
    XCTAssertEqual(grouped[1].distribution?.category, .capitalReturn)
    XCTAssertEqual(grouped[1].distribution?.amount, 100)
    XCTAssertEqual(grouped[1].distribution?.value, 7)
  }

  func testEmitsDividendBeforeCapitalReturnRegardlessOfInputOrder() {
    let capitalReturn = TestSupport.capReturn("15/06/2020", "TEST", 100, 3, sourceOrder: 0)
    let dividend = TestSupport.dividend("15/06/2020", "TEST", 200, 5, sourceOrder: 1)

    for events in [[capitalReturn, dividend], [dividend, capitalReturn]] {
      let grouped = CalculationTimeline.groupDistributions(events)

      XCTAssertEqual(grouped.map(\.distribution?.category), [.dividend, .capitalReturn])
    }
  }

  func testKeepsDifferentAssetsAndDaysSeparate() {
    let events = [
      TestSupport.dividend("15/06/2020", "AAA", 100, 5),
      TestSupport.dividend("15/06/2020", "BBB", 100, 6),
      TestSupport.dividend("16/06/2020", "AAA", 100, 7)
    ]

    XCTAssertEqual(CalculationTimeline.groupDistributions(events).count, 3)
  }

  func testGroupingAgainPreservesTheUnderlyingRowsAndKeepsRestructuresSeparate() throws {
    let first = TestSupport.dividend("01/01/2020", "A", 3, 1)
    let second = TestSupport.dividend("01/01/2020", "A", 5, 2)
    let split = try AssetEvent(type: .split, date: TestSupport.date("02/01/2020"), asset: "A", multiplier: 2)
    let grouped = CalculationTimeline.groupDistributions([first, split, second])
    let again = CalculationTimeline.groupDistributions(grouped)
    XCTAssertEqual(again.map(\.sourceIDs), [[first.id, second.id], [split.id]])
    XCTAssertEqual(again.first?.distribution?.amount, 8)
    XCTAssertEqual(again.first?.distribution?.value, 3)
    XCTAssertNil(again.last?.distribution)
  }
}
