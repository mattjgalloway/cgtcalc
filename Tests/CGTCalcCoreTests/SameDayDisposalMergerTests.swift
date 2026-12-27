@testable import CGTCalcCore
import XCTest

final class SameDayDisposalMergerTests: XCTestCase {
  func testMergedWeightedPriceReconstructsExactOriginalProceeds() {
    let sells = [
      TestSupport.sell("01/06/2020", "TEST", 1, 10, 0),
      TestSupport.sell("01/06/2020", "TEST", 2, 45, 0)
    ]

    let merged = SameDayDisposalMerger.merge(sells)

    XCTAssertEqual(merged.first?.proceeds, 100)
  }

  func testMergesSameAssetSameDaySells() {
    let merged = SameDayDisposalMerger.merge([
      TestSupport.sell("28/10/2018", "TEST", 10, 7, 12.5),
      TestSupport.sell("28/10/2018", "TEST", 10, 9, 2),
      TestSupport.buy("28/08/2018", "TEST", 10, 5, 12.5)
    ])

    XCTAssertEqual(merged.count, 1)
    XCTAssertEqual(merged[0].quantity, 20)
    XCTAssertEqual(merged[0].price, 8, accuracy: 0.00001)
    XCTAssertEqual(merged[0].expenses, 14.5, accuracy: 0.00001)
  }

  func testKeepsDifferentAssetsAsSeparateDisposals() {
    let merged = SameDayDisposalMerger.merge([
      TestSupport.sell("28/10/2018", "AAA", 10, 7, 1),
      TestSupport.sell("28/10/2018", "BBB", 10, 9, 2),
      TestSupport.sell("28/10/2018", "AAA", 5, 11, 3)
    ])

    XCTAssertEqual(merged.count, 2)
    XCTAssertEqual(merged[0].asset, "AAA")
    XCTAssertEqual(merged[0].quantity, 15)
    XCTAssertEqual(merged[1].asset, "BBB")
    XCTAssertEqual(merged[1].quantity, 10)
  }

  func testPreservesFirstAppearanceOrderForInterleavedInput() {
    let merged = SameDayDisposalMerger.merge([
      TestSupport.buy("28/08/2018", "AAA", 10, 5, 0),
      TestSupport.sell("28/10/2018", "BBB", 10, 9, 2),
      TestSupport.sell("28/10/2018", "AAA", 10, 7, 1),
      TestSupport.sell("28/10/2018", "BBB", 5, 11, 3)
    ])

    XCTAssertEqual(merged.map(\.asset), ["BBB", "AAA"])
    XCTAssertEqual(merged[0].quantity, 15)
    XCTAssertEqual(merged[1].quantity, 10)
  }

  func testManyInterleavedFillsPreserveOriginalSourcesAndExactTotals() throws {
    let date = "01/06/2020"
    let originals = [
      TestSupport.sell(date, "A", 1, 10, 1, sourceOrder: 17),
      TestSupport.sell(date, "A", 2, 45, 2, sourceOrder: 18)
    ]
    let previous = try XCTUnwrap(SameDayDisposalMerger.merge(originals).first)
    let single = TestSupport.sell(date, "C", 1, 4, 0)
    var rows = [TestSupport.buy(date, "B", 2, 3, 0), previous, single, TestSupport.spouseOut(date, "A", 2)]
    var sources = originals.map(\.id)
    for _ in 0 ..< 1000 {
      let fill = Transaction(type: .sell, date: previous.date, asset: "A", quantity: 1, price: 2, expenses: 0.01)
      sources.append(fill.id)
      rows.append(Transaction(type: .sell, date: previous.date, asset: "B", quantity: 2, price: 3, expenses: 0))
      rows.append(fill)
    }

    let merged = SameDayDisposalMerger.merge(rows)
    XCTAssertEqual(merged.map(\.asset), ["A", "C", "B"])
    XCTAssertEqual(merged.map(\.quantity), [1003, 1, 2000])
    XCTAssertEqual(merged.map(\.proceeds), [2100, 4, 6000])
    XCTAssertEqual(merged.map(\.expenses), [13, 0, 0])
    XCTAssertEqual(merged.first?.sourceOrder, 17)
    XCTAssertEqual(merged.first?.sourceIDs, sources)
    XCTAssertEqual(merged.first { $0.asset == "C" }?.id, single.id)
  }
}
