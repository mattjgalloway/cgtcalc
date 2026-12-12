import Foundation
import XCTest

final class CLITests: XCTestCase {
  func testHelpOutputContainsUsage() throws {
    let result = try self.runCLI(arguments: ["-h"])
    XCTAssertEqual(result.status, 0)
    XCTAssertTrue(result.stdout.contains("USAGE: cgtcalc"))
    XCTAssertTrue(result.stdout.contains("--rounding"))
  }

  func testCLIReadsFromStdin() throws {
    let input = """
    BUY 01/01/2020 TEST 10 1 0
    SELL 02/01/2020 TEST 10 2 0
    """

    let result = try self.runCLI(arguments: ["-"], stdin: input)
    XCTAssertEqual(result.status, 0)
    XCTAssertTrue(result.stdout.contains("# SUMMARY"))
    XCTAssertTrue(result.stdout.contains("# TRANSACTIONS"))
  }

  func testCLIReportsBothRoundingPoliciesForThePublicIssueExamples() throws {
    let examples = [
      (
        input: """
        BUY 15/05/2022 A 100 9.8 0.23
        SELL 16/08/2022 A 100 12.8 1.54
        BUY 15/05/2022 B 100 10.2 2.45
        SELL 16/08/2022 B 100 11.8 4.97
        BUY 15/05/2022 C 100 53.2 1.67
        SELL 16/08/2022 C 100 49.3 2.86
        BUY 15/05/2022 D 100 100.5 3.98
        SELL 16/08/2022 D 100 111.2 5.02
        """,
        perDisposal: "Disposals = 4, proceeds = 18510, allowable costs = 17391, total gains = 1511, total losses = 395",
        aggregate: "Disposals = 4, proceeds = 18510, allowable costs = 17393, total gains = 1511, total losses = 395",
        unrounded: "Unrounded totals: proceeds 18510, allowable costs 17392.72, gains 1511.81, losses 394.53."),
      (
        input: """
        BUY 15/05/2023 A 100 10.004 0
        SELL 16/08/2023 A 100 12.001 0
        BUY 15/05/2023 B 100 20.004 0
        SELL 16/08/2023 B 100 22.001 0
        BUY 15/05/2023 C 100 30.004 0
        SELL 16/08/2023 C 100 32.001 0
        """,
        perDisposal: "Disposals = 3, proceeds = 6600, allowable costs = 6000, total gains = 597, total losses = 0",
        aggregate: "Disposals = 3, proceeds = 6600, allowable costs = 6002, total gains = 599, total losses = 0",
        unrounded: "Unrounded totals: proceeds 6600.3, allowable costs 6001.2, gains 599.1, losses 0.")
    ]

    for example in examples {
      let defaultReport = try self.runCLI(arguments: ["-"], stdin: example.input)
      let perDisposal = try self.runCLI(arguments: ["-", "--rounding", "per-disposal"], stdin: example.input)
      let aggregate = try self.runCLI(arguments: ["-", "--rounding", "aggregate"], stdin: example.input)

      XCTAssertEqual(defaultReport.status, 0)
      XCTAssertEqual(perDisposal.status, 0)
      XCTAssertEqual(aggregate.status, 0)
      XCTAssertEqual(defaultReport.stdout, perDisposal.stdout)
      XCTAssertTrue(perDisposal.stdout.contains("Rounding: per-disposal"))
      XCTAssertTrue(perDisposal.stdout.contains(example.perDisposal))
      XCTAssertTrue(aggregate.stdout.contains("Rounding: aggregate"))
      XCTAssertTrue(aggregate.stdout.contains("Allowable costs"))
      XCTAssertTrue(aggregate.stdout.contains(example.aggregate))
      XCTAssertTrue(aggregate.stdout.contains(example.unrounded))
    }
  }

  func testCLIReportsParseErrors() throws {
    let input = """
    BUY invalid_date TEST 10 1 0
    """
    let inputURL = try self.writeTempInputFile(contents: input)
    defer { try? FileManager.default.removeItem(at: inputURL) }

    let result = try self.runCLI(arguments: [inputURL.path])
    XCTAssertNotEqual(result.status, 0)
    XCTAssertTrue(result.stderr.contains("Error parsing input:"))
  }

  func testCLIReportsCalculationErrors() throws {
    let input = """
    SELL 01/06/2019 TEST 50 15 0
    """
    let inputURL = try self.writeTempInputFile(contents: input)
    defer { try? FileManager.default.removeItem(at: inputURL) }

    let result = try self.runCLI(arguments: [inputURL.path])
    XCTAssertNotEqual(result.status, 0)
    XCTAssertTrue(result.stderr.contains("Error calculating CGT:"))
    XCTAssertTrue(result.stderr.contains("Insufficient shares"))
  }

  func testCLIReportsTextOutputWriteErrors() throws {
    let input = """
    BUY 01/01/2020 TEST 10 1 0
    SELL 02/01/2020 TEST 10 2 0
    """
    let inputURL = try self.writeTempInputFile(contents: input)
    defer { try? FileManager.default.removeItem(at: inputURL) }

    let directoryOutputPath = FileManager.default.temporaryDirectory.path
    let result = try self.runCLI(arguments: [inputURL.path, "--output-file", directoryOutputPath])
    XCTAssertNotEqual(result.status, 0)
    XCTAssertTrue(result.stderr.contains("Error writing output file:"))
  }

  #if os(macOS)
    func testPDFFormatRequiresOutputFile() throws {
      let input = """
      BUY 01/01/2020 TEST 10 1 0
      SELL 02/01/2020 TEST 10 2 0
      """
      let inputURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("cgtcalc_cli_pdf_test_\(UUID().uuidString).txt")
      try input.write(to: inputURL, atomically: true, encoding: .utf8)
      defer { try? FileManager.default.removeItem(at: inputURL) }

      let result = try self.runCLI(arguments: [inputURL.path, "--format", "pdf"])
      XCTAssertNotEqual(result.status, 0)
      XCTAssertTrue(result.stderr.contains("requires `--output-file <path>`"))
    }

    func testCLIReportsBinaryOutputWriteErrors() throws {
      let input = """
      BUY 01/01/2020 TEST 10 1 0
      SELL 02/01/2020 TEST 10 2 0
      """
      let inputURL = try self.writeTempInputFile(contents: input)
      defer { try? FileManager.default.removeItem(at: inputURL) }

      let directoryOutputPath = FileManager.default.temporaryDirectory.path
      let result = try self.runCLI(arguments: [
        inputURL.path,
        "--format",
        "pdf",
        "--output-file",
        directoryOutputPath
      ])
      XCTAssertNotEqual(result.status, 0)
      XCTAssertTrue(result.stderr.contains("Error writing output file:"))
    }
  #endif

  private struct CLIResult {
    let status: Int32
    let stdout: String
    let stderr: String
  }

  private func runCLI(arguments: [String], stdin: String? = nil) throws -> CLIResult {
    try self.runCLIBytes(arguments: arguments, input: stdin.map { Data($0.utf8) })
  }

  func testMalformedStdinDoesNotProduceAnEmptyTaxReport() throws {
    let output = try self.runCLIBytes(arguments: ["-"], input: Data([0xa3]))
    XCTAssertNotEqual(output.status, 0)
    XCTAssertTrue(output.stderr.contains("Error parsing input"))
    XCTAssertTrue(output.stdout.isEmpty)
  }

  private func runCLIBytes(arguments: [String], input: Data?) throws -> CLIResult {
    let process = Process()
    process.executableURL = try self.cliBinaryURL()
    process.arguments = arguments

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    if let input {
      let stdinPipe = Pipe()
      process.standardInput = stdinPipe
      try process.run()
      stdinPipe.fileHandleForWriting.write(input)
      stdinPipe.fileHandleForWriting.closeFile()
    } else {
      try process.run()
    }

    process.waitUntilExit()
    let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
    let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()

    return CLIResult(
      status: process.terminationStatus,
      stdout: String(data: stdoutData, encoding: .utf8) ?? "",
      stderr: String(data: stderrData, encoding: .utf8) ?? "")
  }

  private func cliBinaryURL() throws -> URL {
    #if os(macOS)
      let testExecutable = Bundle(for: CLITests.self).bundleURL
    #else
      let testExecutable = URL(fileURLWithPath: CommandLine.arguments[0])
    #endif
    let candidate = testExecutable.deletingLastPathComponent().appendingPathComponent("cgtcalc")
    return try XCTUnwrap(
      FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil,
      "Expected cgtcalc executable beside test bundle at \(candidate.path)")
  }

  private func writeTempInputFile(contents: String) throws -> URL {
    let inputURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("cgtcalc_cli_test_\(UUID().uuidString).txt")
    try contents.write(to: inputURL, atomically: true, encoding: .utf8)
    return inputURL
  }
}
