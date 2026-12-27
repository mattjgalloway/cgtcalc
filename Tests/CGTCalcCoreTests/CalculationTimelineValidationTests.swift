@testable import CGTCalcCore
import XCTest

final class CalculationTimelineValidationTests: XCTestCase {
  func testRejectsTransactionAndDistributionCombinationsConsistently() {
    let transactions = [
      TestSupport.buy("01/01/2020", "TEST", 100, 1, 0),
      TestSupport.sell("01/01/2020", "TEST", 10, 2, 0),
      TestSupport.spouseIn("01/01/2020", "TEST", 100, 1),
      TestSupport.spouseOut("01/01/2020", "TEST", 10)
    ]
    let events = [
      TestSupport.dividend("01/01/2020", "TEST", 100, 10),
      TestSupport.capReturn("01/01/2020", "TEST", 100, 10)
    ]

    for transaction in transactions {
      for event in events {
        self.assertUnsupported(transactions: [transaction], events: [event])
      }
    }
  }

  func testRejectsRestructuresWithAcquisitionsDistributionsOrOtherRestructures() throws {
    let restructures = try [
      AssetEvent(type: .split, date: TestSupport.date("01/01/2020"), asset: "TEST", multiplier: 2),
      AssetEvent(type: .unsplit, date: TestSupport.date("01/01/2020"), asset: "TEST", multiplier: 2),
      AssetEvent(date: TestSupport.date("01/01/2020"), asset: "TEST", oldUnits: 3, newUnits: 7)
    ]
    let purchases = [
      TestSupport.buy("01/01/2020", "TEST", 100, 1, 0),
      TestSupport.spouseIn("01/01/2020", "TEST", 100, 1)
    ]
    let distribution = TestSupport.dividend("01/01/2020", "TEST", 100, 10)

    for restructure in restructures {
      for purchase in purchases {
        self.assertUnsupported(transactions: [purchase], events: [restructure])
      }
      self.assertUnsupported(transactions: [], events: [restructure, distribution])
    }
    for firstIndex in restructures.indices {
      for secondIndex in restructures.indices where firstIndex != secondIndex {
        self.assertUnsupported(
          transactions: [],
          events: [restructures[firstIndex], restructures[secondIndex]])
      }
    }
  }

  func testDuplicateRestructuresAreAmbiguousEvenWithTheSameType() {
    let date = TestSupport.date("01/01/2020")
    let splits = [2, 3].map { AssetEvent(date: date, asset: "TEST", kind: .split(multiplier: Decimal($0))) }
    self.assertUnsupported(transactions: [], events: splits)
  }

  func testFirstConflictUsesUTCDayThenAssetAndListsAllConflictingRowsExceptERI() {
    let day = TestSupport.date("01/01/2020")
    let transactions = [
      TestSupport.buy("02/01/2020", "A", 1, 1, 0),
      TestSupport.sell("01/01/2020", "C", 1, 1, 0),
      TestSupport.spouseOut("01/01/2020", "B", 1),
      TestSupport.sell("01/01/2020", "B", 2, 1, 0),
      TestSupport.sell("01/01/2020", "B", 3, 1, 0)
    ]
    let events = [
      TestSupport.dividend("02/01/2020", "A", 1, 1),
      TestSupport.capReturn("01/01/2020", "C", 1, 1),
      AssetEvent(date: day, asset: "B", kind: .eri(perUnit: 1)),
      AssetEvent(date: day.addingTimeInterval(86399), asset: "B", kind: .dividend(amount: 2, value: 1)),
      AssetEvent(date: day.addingTimeInterval(43200), asset: "B", kind: .dividend(amount: 1, value: 1))
    ]
    for trades in [transactions, Array(transactions.reversed())] {
      for rows in [events, Array(events.reversed())] {
        XCTAssertThrowsError(try CGTEngine.calculate(transactions: trades, assetEvents: rows)) { error in
          guard case CalculationError.unsupportedSameDateCombination(let asset, let date, let labels) = error else {
            return XCTFail("Unexpected error: \(error)")
          }
          XCTAssertEqual(asset, "B")
          XCTAssertEqual(date, day)
          XCTAssertEqual(labels, ["DIVIDEND", "DIVIDEND", "SELL", "SELL", "SPOUSEOUT"])
        }
      }
    }
  }

  func testAllowsOneRestructureWithSameDateOutboundsOnPostRestructureBasis() throws {
    let restructure = try AssetEvent(
      type: .unsplit,
      date: TestSupport.date("01/01/2020"),
      asset: "TEST",
      multiplier: 2)
    let outbounds = [
      TestSupport.sell("01/01/2020", "TEST", 10, 2, 0),
      TestSupport.spouseOut("01/01/2020", "TEST", 5)
    ]

    XCTAssertNoThrow(try CalculationTimeline.validateSameDateCombinations(
      transactions: outbounds,
      assetEvents: [restructure]))
  }

  func testAmbiguousRowsForDifferentAssetsRemainIndependent() throws {
    let transaction = TestSupport.buy("01/01/2020", "AAA", 100, 1, 0)
    let event = TestSupport.dividend("01/01/2020", "BBB", 100, 10)

    XCTAssertNoThrow(try CalculationTimeline.validateSameDateCombinations(
      transactions: [transaction],
      assetEvents: [event]))
  }

  private func assertUnsupported(transactions: [Transaction], events: [AssetEvent]) {
    for transactionRows in [transactions, Array(transactions.reversed())] {
      for eventRows in [events, Array(events.reversed())] {
        XCTAssertThrowsError(try CalculationTimeline.validateSameDateCombinations(
          transactions: Array(transactionRows),
          assetEvents: Array(eventRows)))
        { error in
          guard case CalculationError.unsupportedSameDateCombination(
            let asset,
            let date,
            let rowTypes) = error
          else {
            return XCTFail("Unexpected error: \(error)")
          }
          XCTAssertEqual(asset, "TEST")
          XCTAssertEqual(date, TestSupport.date("01/01/2020"))
          let labels = transactions.map(\.type.rawValue) + events.map(\.type.rawValue)
          XCTAssertEqual(rowTypes, labels.sorted())
        }
      }
    }
  }
}
