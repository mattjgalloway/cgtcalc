@testable import CGTCalcCore
import Foundation
import XCTest

final class ExamplesTests: XCTestCase {
  func testAllExamples() throws {
    try self.verify(suite: "Examples")
  }

  func testAllPrivateExamples() throws {
    try self.verify(suite: "PrivateExamples")
  }

  private func verify(suite: String) throws {
    let isPrivate = suite == "PrivateExamples"
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("TestData/\(suite)")
    let inputs = root.appendingPathComponent("Inputs")
    let outputs = root.appendingPathComponent("Outputs")
    let fm = FileManager.default
    if isPrivate, !fm.fileExists(atPath: root.path) { throw XCTSkip("Private fixtures not installed") }
    func names(_ folder: URL) throws -> [String] {
      try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".txt") }.sorted()
    }
    let files = try names(inputs)
    guard !files.isEmpty else { return XCTFail("Empty \(suite) inputs") }
    let env = ProcessInfo.processInfo.environment
    var snapshot = NumericalSnapshot()
    for (index, name) in files.enumerated() {
      let url = outputs.appendingPathComponent(name)
      do {
        let rows = try InputParser.parse(fileURL: inputs.appendingPathComponent(name))
        let result = try CGTEngine.calculate(inputData: rows)
        _ = try CalculationResult(validating: result.taxYearSummaries, roundingMode: result.roundingMode,
                                  transactions: result.transactions, assetEvents: result.assetEvents,
                                  holdings: result.holdings, spouseTransfersOut: result.spouseTransfersOut)
        let actual = TextReportFormatter().format(result)
        if isPrivate {
          try snapshot.add(result, example: index + 1)
          try snapshot.add(CGTEngine.calculate(inputData: rows, roundingMode: .aggregate), example: index + 1)
        } else if env["CGTCALC_RECORD"] == "\(suite)/\(name)" {
          try actual.write(to: url, atomically: true, encoding: .utf8)
          continue
        }
        let expected = try String(contentsOf: url, encoding: .utf8)
        if actual != expected {
          if isPrivate {
            XCTFail("Private example #\(index + 1) differs. Compare the report locally.")
          } else {
            XCTFail("\(name): \(Self.firstDifference(actual, expected))")
          }
        }
      } catch where isPrivate {
        return XCTFail("Cannot verify private example #\(index + 1). Inspect it locally.")
      }
    }
    guard try names(outputs) == files else { return XCTFail("Unpaired inputs and outputs in \(suite)") }
    print("Verified \(files.count) \(suite) inputs")
    guard isPrivate else { return }
    let baseline = root.appendingPathComponent("NumericalBaseline.json")
    if let destination = env["CGTCALC_EXPORT_NUMBERS"] {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
      try encoder.encode(snapshot).write(to: URL(fileURLWithPath: destination), options: .withoutOverwriting)
    }
    let reference = env["CGTCALC_COMPARE_NUMBERS"].map { URL(fileURLWithPath: $0) } ?? baseline
    if env["CGTCALC_COMPARE_NUMBERS"] != nil || fm.fileExists(atPath: reference.path) {
      let expected = try JSONDecoder().decode(NumericalSnapshot.self, from: Data(contentsOf: reference))
      let changes = snapshot.differences(from: expected)
      if !changes.isEmpty {
        XCTFail("\(changes.count) numerical differences. First fields \(changes.prefix(8))")
      }
    }
  }

  func testNumericalBaselineIgnoresGeneratedIDsAndDistinguishesChangeSizes() throws {
    func snapshot(_ price: String) throws -> NumericalSnapshot {
      let rows = try InputParser.parse(content: "BUY 01/01/2020 X 1 1 0\nSELL 02/01/2020 X 1 \(price) 0")
      var numbers = NumericalSnapshot()
      try numbers.add(CGTEngine.calculate(inputData: rows), example: 0)
      return numbers
    }
    let initial = try snapshot("10")
    XCTAssertEqual(try snapshot("10.00"), initial)
    for (price, scale) in [("11", ">= 1"), ("10.01", ">= 0.01"), ("10.001", "< 0.01")] {
      let changes = try snapshot(price).differences(from: initial)
      XCTAssertTrue(changes.contains { $0.contains("/rawGain changed (\(scale))") })
    }
  }

  private static func firstDifference(_ actual: String, _ expected: String) -> String {
    let a = actual.split(separator: "\n", omittingEmptySubsequences: false)
    let e = expected.split(separator: "\n", omittingEmptySubsequences: false)
    for (i, pair) in zip(a, e).enumerated() where pair.0 != pair.1 {
      return "Line \(i + 1), expected '\(pair.1.prefix(160))', got '\(pair.0.prefix(160))'"
    }
    return "Expected \(e.count) lines, got \(a.count)"
  }

  func testLargeDiffIsBounded() {
    let line = String(repeating: "X", count: 120000)
    let message = Self.firstDifference("same\n" + line, "same\nchanged")
    XCTAssertTrue(message.hasPrefix("Line 2"))
    XCTAssertLessThan(message.count, 400)
  }
}
