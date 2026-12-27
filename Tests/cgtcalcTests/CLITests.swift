import Foundation
import XCTest

final class CLITests: XCTestCase {
  func testMissingInputLeavesExistingOutputUntouched() throws {
    let output = try self.writeTempInputFile(contents: "keep")
    defer { try? FileManager.default.removeItem(at: output) }

    let result = try self.runCLI(arguments: [output.path + ".missing", "-o", output.path])
    XCTAssertEqual(result.status, 1)
    XCTAssertEqual(result.stdout, "")
    XCTAssertTrue(result.stderr.hasPrefix("Error parsing input:"))
    XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "keep")
  }

  func testHelpOutputContainsUsage() throws {
    let result = try self.runCLI(arguments: ["-h"])
    XCTAssertEqual(result.status, 0)
    XCTAssertTrue(result.stdout.contains("USAGE: cgtcalc"))
    XCTAssertTrue(result.stdout.contains("--rounding"))
  }

  func testERIRateUsesPeriodEndUnitsAndReportsInputErrors() throws {
    let input = """
    BUY 01/04/2024 F 100 10 0
    SELL 20/09/2024 F 40 15 0
    ERI 30/09/2024 F 1
    BUY 05/10/2024 F 40 14 0
    SELL 15/05/2025 F 100 15 0
    """
    for arguments in [["-"], ["-", "--rounding", "aggregate"]] {
      let result = try self.runCLI(arguments: arguments, stdin: input)
      XCTAssertEqual(result.status, 0)
      XCTAssertTrue(result.stdout.contains("F ERI at £1 per unit on 100 eligible units, £100 added to pool"))
      XCTAssertTrue(result.stdout.contains("total gains = 400, total losses = 0"))
    }
    let invalid = try self.runCLI(arguments: ["-"], stdin: "# rate\nERI 30/09/2024 F -1")
    XCTAssertNotEqual(invalid.status, 0)
    XCTAssertTrue(invalid.stderr.contains("Line 2: Invalid ERI per unit"))
    XCTAssertEqual(invalid.stdout, "")
  }

  func testOverflowingDistributionReportsAnErrorBeforeReplacingOutput() throws {
    let existing = try self.writeTempInputFile(contents: "keep")
    defer { try? FileManager.default.removeItem(at: existing) }
    let huge = "2" + String(repeating: "0", count: 165)
    let rows = """
    BUY 01/01/2024 F 2 10 0
    DIVIDEND 02/01/2024 F 1 \(huge)
    DIVIDEND 02/01/2024 F 1 \(huge)
    """
    let result = try self.runCLI(arguments: ["-", "-o", existing.path], stdin: rows)
    XCTAssertEqual(result.status, 1)
    XCTAssertEqual(result.stdout, "")
    XCTAssertEqual(result.stderr, "Error calculating CGT: A calculated value is outside the supported decimal range.\n")
    XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "keep")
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

  func testCaseWarningsUsePhysicalLinesAndLeaveTheReportAlone() throws {
    let input = [
      "# positions", "BUY 01/01/2024 Abc 1 2 0", "", "BUY 01/01/2024 ABC 2 3 0",
      "BUY 02/01/2024 Abc 1 2 0", "BUY 01/01/2024 abc 3 4 0"
    ].joined(separator: "\r\n")
    let result = try self.runCLI(arguments: ["-"], stdin: input)
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.stderr,
                   "Warning: Asset identifiers on lines 2, 4, 6 differ only by case. They are treated as separate assets.\n")
    XCTAssertFalse(result.stdout.contains("Warning"))
    for row in ["Abc: 2 units", "ABC: 2 units", "abc: 3 units"] {
      XCTAssertTrue(result.stdout.contains(row))
    }
    let file = try self.writeTempInputFile(contents: "")
    defer { try? FileManager.default.removeItem(at: file) }
    let saved = try self.runCLI(arguments: ["-", "-o", file.path], stdin: input)
    XCTAssertEqual(saved.status, 0)
    XCTAssertEqual(saved.stderr, result.stderr)
    XCTAssertEqual(saved.stdout, "")
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8) + "\n", result.stdout)
  }

  func testCaseWarningPrecedesAnErrorWithoutMergingAssets() throws {
    let result = try self.runCLI(arguments: ["-"], stdin: "BUY 01/01/2024 abc 1 10 0\nSELL 02/01/2024 ABC 1 10 0")
    XCTAssertEqual(result.status, 1)
    XCTAssertEqual(result.stdout, "")
    XCTAssertTrue(result.stderr.hasPrefix("Warning: Asset identifiers on lines 1, 2 differ only by case."))
    XCTAssertTrue(result.stderr.contains("\nError calculating CGT: Insufficient shares"))
    let normal = try self.runCLI(arguments: ["-"], stdin: "BUY 01/01/2024 abc 1 10 0\nSELL 02/01/2024 abc 1 10 0")
    XCTAssertEqual(normal.status, 0)
    XCTAssertEqual(normal.stderr, "")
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

  func testOutputCannotReplaceInputThroughAnAlias() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: directory) }
    let input = directory.appendingPathComponent("trades.txt")
    let original = Data("BUY 01/01/2024 X 1 10 0".utf8)
    try original.write(to: input)
    let link = directory.appendingPathComponent("symlink")
    let hardLink = directory.appendingPathComponent("hardlink")
    try files.createSymbolicLink(at: link, withDestinationURL: input)
    try files.linkItem(at: input, to: hardLink)

    var formats = ["text"]
    #if os(macOS)
      formats.append("pdf")
    #endif
    for format in formats {
      for output in [input.path, input.path + "/", directory.path + "/./trades.txt", link.path, hardLink.path] {
        let result = try self.runCLI(arguments: [input.path, "--format", format, "-o", output])
        XCTAssertNotEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "")
        XCTAssertTrue(result.stderr.contains("Output file must be different from the input file"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: output)), original)
        XCTAssertEqual(try Data(contentsOf: input), original)
      }
    }
    let redirected = Process()
    redirected.executableURL = try self.cliBinaryURL()
    redirected.arguments = ["-", "-o", hardLink.path]
    let rejected = try self.capture(redirected, input: nil, redirectedFrom: input)
    XCTAssertNotEqual(rejected.status, 0)
    XCTAssertTrue(rejected.stderr.contains("Output file must be different from the input file"))
    XCTAssertEqual(try Data(contentsOf: hardLink), original)

    let separate = directory.appendingPathComponent("report.txt")
    try original.write(to: separate)
    let result = try self.runCLI(arguments: [link.path, "-o", separate.path])
    XCTAssertEqual(result.status, 0)
    XCTAssertTrue(try String(contentsOf: separate, encoding: .utf8).contains("# SUMMARY"))
    XCTAssertEqual(try Data(contentsOf: input), original)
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

    return try self.capture(process, input: input)
  }

  private enum CaptureError: Error { case timeout, abnormalExit }

  /// Use regular files so stdin, stdout and stderr can never block each other on a full pipe.
  private func capture(_ process: Process, input: Data?, redirectedFrom: URL? = nil,
                       timeout: TimeInterval = 20) throws -> CLIResult
  {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: dir) }
    let stdin = dir.appendingPathComponent("stdin")
    let stdout = dir.appendingPathComponent("stdout")
    let stderr = dir.appendingPathComponent("stderr")
    try (input ?? Data()).write(to: stdin)
    try Data().write(to: stdout)
    try Data().write(to: stderr)
    let reader = try FileHandle(forReadingFrom: redirectedFrom ?? stdin)
    let out = try FileHandle(forWritingTo: stdout)
    let err = try FileHandle(forWritingTo: stderr)
    defer {
      try? reader.close()
      try? out.close()
      try? err.close()
    }
    process.standardInput = reader
    process.standardOutput = out
    process.standardError = err
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    try process.run()
    guard exited.wait(timeout: .now() + timeout) == .success else {
      if process.isRunning { process.terminate() }
      throw CaptureError.timeout
    }
    guard process.terminationReason == .exit else { throw CaptureError.abnormalExit }
    let stdoutData = try Data(contentsOf: stdout)
    let stderrData = try Data(contentsOf: stderr)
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

  func testLargeCommandOutputIsCapturedWithoutBlocking() throws {
    let result = try self.runCLI(arguments: ["-"], stdin: String(repeating: "BUY 01/01/2021 A 1 1 0\n", count: 1900))
    XCTAssertEqual(result.status, 0)
    XCTAssertGreaterThan(result.stdout.utf8.count, 90000)
    let invalid = try self.runCLI(
      arguments: ["-"],
      stdin: "BUY 01/01/2021 A 1 x" + String(repeating: "x", count: 100000) + " 0")
    XCTAssertNotEqual(invalid.status, 0)
    XCTAssertGreaterThan(invalid.stderr.utf8.count, 90000)
  }

  func testCaptureTimesOutForStalledProcess() {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sleep")
    process.arguments = ["2"]
    XCTAssertThrowsError(try self.capture(process, input: nil, timeout: 0.1)) { error in
      XCTAssertEqual(error as? CaptureError, .timeout)
    }
  }

  func testInvalidExamplesAgainstExecutable() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("CGTCalcCoreTests/TestData/InvalidExamples")
    let inputs = root.appendingPathComponent("Inputs")
    let outputs = root.appendingPathComponent("Outputs")
    func files(_ dir: URL) throws -> [String] {
      try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".txt") }.sorted()
    }
    let names = try files(inputs)
    XCTAssertFalse(names.isEmpty)
    XCTAssertEqual(try files(outputs), names)
    for name in names {
      let run = try self.runCLI(arguments: [inputs.appendingPathComponent(name).path])
      XCTAssertEqual(run.status, 1, name)
      XCTAssertEqual(run.stdout, "", name)
      XCTAssertEqual(try String(contentsOf: outputs.appendingPathComponent(name), encoding: .utf8), run.stderr, name)
    }
  }

  func testOutputFileWritesExactReportWithoutStdoutTerminator() throws {
    let input = "BUY 01/01/2020 A 10 1 0"
    let file = try self.writeTempInputFile(contents: "")
    defer { try? FileManager.default.removeItem(at: file) }
    let stdout = try self.runCLI(arguments: ["-"], stdin: input)
    let written = try self.runCLI(arguments: ["-", "-o", file.path], stdin: input)
    XCTAssertEqual(written.status, 0)
    XCTAssertEqual(written.stdout, "")
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8) + "\n", stdout.stdout)
    #if os(macOS)
      let pdf = try self.runCLI(arguments: ["-", "--format", "pdf", "-o", file.path], stdin: input)
      XCTAssertEqual(pdf.status, 0)
      XCTAssertTrue(try Data(contentsOf: file).starts(with: Data("%PDF".utf8)))
      let invalid = try self.runCLI(arguments: ["-", "--format", "pdf"], stdin: "bad input")
      XCTAssertTrue(invalid.stderr.contains("requires"))
    #endif
  }

  func testDiagnosticLineNumbersWithCRLFAndBlankLines() throws {
    for newline in ["\n", "\r\n"] {
      for (row, expected) in [
        ("XYZ", "Unknown line type"),
        ("BUY wrong A 1 2 0", "Invalid date: wrong. Expected DD/MM/YYYY."),
        ("SPLIT 01/01/20244 X 2", "Invalid date: 01/01/20244. Expected DD/MM/YYYY."),
        ("BUY 01/01/20\u{1B}24 X 1 2 0", "Invalid date: 01/01/20<U+001B>24. Expected DD/MM/YYYY."),
        ("BUY 02/01/2020 \u{200D}X 1 2 0", "Invalid asset: contains an invisible or control character (U+200D)"),
        ("BUY 01/01/2024 X 1 2\u{2060}0 0", "Invalid number: 2<U+2060>0"),
        ("SPLIT 02/01/2020 X\u{FEFF} 2", "Invalid asset: contains an invisible or control character (U+FEFF)"),
        ("BUY 01/01/2020 A x 1 0", "Invalid number: x")
      ] {
        let content = ["# trades", "", "BUY 01/01/2020 X 1 1 0", row].joined(separator: newline)
        let result = try self.runCLI(arguments: ["-"], stdin: content)
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.stdout, "")
        XCTAssertEqual(result.stderr, "Error parsing input: Line 4: \(expected)\n")
      }
    }
  }
}
