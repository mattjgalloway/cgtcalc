import CGTCalcCore
import Foundation
import XCTest

final class GeneratedMatchingTests: XCTestCase {
  /// Six rows exercise same-day priority, days 30 and 31, a second disposal on
  /// day 30 and a pool draw. Calculate the reference entirely in integer pence.
  func testTwoSalesAgainstIndependentPennyAccounting() throws {
    var seed: UInt32 = 0xc671
    func next(_ limit: Int) -> Int {
      seed = seed &* 1664525 &+ 1013904223
      return 1 + Int(seed >> 8) % limit
    }
    func pounds(_ pence: Int) -> Decimal { Decimal(pence) / 100 }

    for _ in 0 ..< 32 {
      let start = seed
      let same = next(7), future = next(11), pool = next(13), reserved = next(5), late = next(9)
      let sold = same + future + pool
      let opening = sold + next(20)
      let oldPrice = next(2500), samePrice = next(2500), newPrice = next(2500), latePrice = next(2500)
      let salePrice = next(2500), fee = next(99)
      let purchase = TestSupport.buy("31/01/2020", "A", Decimal(future + reserved), pounds(newPrice),
                                     pounds(future + reserved))
      let rows = [
        TestSupport.buy("01/12/2019", "A", Decimal(opening), pounds(oldPrice), 0),
        TestSupport.sell("01/01/2020", "A", Decimal(sold), pounds(salePrice), pounds(fee)),
        TestSupport.buy("01/01/2020", "A", Decimal(same), pounds(samePrice), 0),
        purchase,
        TestSupport.sell("31/01/2020", "A", Decimal(reserved), pounds(salePrice), pounds(fee)),
        TestSupport.buy("01/02/2020", "A", Decimal(late), pounds(latePrice), 0)
      ]
      // The day-30 purchase carries one penny of commission per unit.
      let firstCost = same * samePrice + future * (newPrice + 1) + pool * oldPrice + fee
      let secondCost = reserved * (newPrice + 1) + fee
      let closingCost = (opening - pool) * oldPrice + late * latePrice
      for mode: RoundingMode in [.perDisposal, .aggregate] {
        for trades in [rows, Array(rows.reversed())] {
          let context = "seed \(start), \(mode), reversed \(trades[0].id != rows[0].id)"
          let result = try CGTEngine.calculate(transactions: trades, assetEvents: [], roundingMode: mode)
          let sales = result.taxYearSummaries.flatMap(\.disposals)
          guard sales.count == 2 else { return XCTFail(context) }
          XCTAssertEqual(sales[0].rawAllowableCosts, pounds(firstCost), context)
          XCTAssertEqual(sales[1].rawAllowableCosts, pounds(secondCost), context)
          XCTAssertEqual(sales[0].rawGain, pounds(sold * salePrice - firstCost), context)
          XCTAssertEqual(sales[1].rawGain, pounds(reserved * salePrice - secondCost), context)
          XCTAssertEqual(sales[0].section104Matches.reduce(Decimal.zero) { $0 + $1.quantity }, Decimal(pool), context)
          for sale in sales {
            let matched = sale.bedAndBreakfastMatches.reduce(Decimal.zero) { $0 + $1.quantity }
            let pooled = sale.section104Matches.reduce(Decimal.zero) { $0 + $1.quantity }
            XCTAssertEqual(matched + pooled, sale.sellTransaction.quantity, context)
          }
          let reused = sales.flatMap(\.bedAndBreakfastMatches).filter { $0.buyTransaction.id == purchase.id }
          XCTAssertEqual(reused.map(\.buyDateQuantity), [Decimal(future), Decimal(reserved)], context)
          XCTAssertEqual(result.holdings["A"]?.quantity, Decimal(opening - pool + late), context)
          XCTAssertEqual(result.holdings["A"]?.costBasis, pounds(closingCost), context)
        }
      }
    }
  }
}
