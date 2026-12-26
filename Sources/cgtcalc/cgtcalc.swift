import ArgumentParser
import CGTCalcCore
import Foundation

private func writeStderr(_ message: String) {
  let line = message.hasSuffix("\n") ? message : message + "\n"
  guard let data = line.data(using: .utf8) else { return }
  FileHandle.standardError.write(data)
}

private func formatError(_ error: Error) -> String {
  if let localized = error as? LocalizedError, let description = localized.errorDescription {
    return description
  }
  return String(describing: error)
}

@main
struct CGTCalcCommand: ParsableCommand {
  enum OutputFormat: String, ExpressibleByArgument {
    case text
    #if os(macOS)
      case pdf
    #endif
  }

  enum RoundingOption: String, ExpressibleByArgument {
    case perDisposal = "per-disposal"
    case aggregate

    var mode: RoundingMode {
      switch self {
      case .perDisposal: .perDisposal
      case .aggregate: .aggregate
      }
    }
  }

  static let VERSION = "0.2.0"

  static let configuration = CommandConfiguration(
    commandName: "cgtcalc",
    abstract: "UK Capital Gains Tax Calculator",
    version: VERSION)

  @Argument(help: "The input data filename (use '-' for stdin)")
  var filename: String

  @Option(name: .shortAndLong, help: "Output file")
  var outputFile: String?

  @Option(name: .shortAndLong, help: "Output format")
  var format: OutputFormat = .text

  @Option(help: "Rounding policy: per-disposal or aggregate")
  var rounding: RoundingOption = .perDisposal

  /// Compare file identities so links and alternate paths cannot overwrite the input.
  private static func sameFile(_ input: String, _ output: String) -> Bool {
    var source = stat()
    var destination = stat()
    if input == "-" {
      guard fstat(STDIN_FILENO, &source) == 0, source.st_mode & S_IFMT == S_IFREG else { return false }
    } else {
      guard stat(URL(fileURLWithPath: input).path, &source) == 0 else { return false }
    }
    return stat(URL(fileURLWithPath: output).path, &destination) == 0
      && source.st_dev == destination.st_dev && source.st_ino == destination.st_ino
  }

  /// Reject unsafe or incomplete output options before reading input or running the engine.
  func validate() throws {
    if let outputFile, Self.sameFile(self.filename, outputFile) {
      throw ValidationError("Output file must be different from the input file.")
    }
    #if os(macOS)
      if self.format == .pdf, self.outputFile == nil {
        throw ValidationError("`--format pdf` requires `--output-file <path>`.")
      }
    #endif
  }

  /// Parses input, runs the calculator, and writes the formatted report to stdout or a file.
  mutating func run() throws {
    // Parse input from file or stdin
    let inputData: [InputData]
    do {
      let bytes = try self.filename == "-" ? FileHandle.standardInput.readDataToEndOfFile()
        : Data(contentsOf: URL(fileURLWithPath: self.filename))
      guard let content = String(data: bytes, encoding: .utf8)
      else { throw CocoaError(.fileReadInapplicableStringEncoding) }
      let parsed = try InputParser.parseWithWarnings(content: content, includeLineNumbers: true)
      inputData = parsed.rows
      for warning in parsed.warnings {
        let lines = warning.firstLines.values.sorted().map(String.init).joined(separator: ", ")
        writeStderr(
          "Warning: Asset identifiers on lines \(lines) differ only by case. They are treated as separate assets.")
      }
    } catch {
      writeStderr("Error parsing input: \(formatError(error))")
      throw ExitCode(1)
    }

    // Calculate
    let result: CalculationResult
    do {
      result = try CGTEngine.calculate(inputData: inputData, roundingMode: self.rounding.mode)
    } catch {
      writeStderr("Error calculating CGT: \(formatError(error))")
      throw ExitCode(1)
    }

    let formatter: any ReportFormatter
    switch self.format {
    case .text:
      formatter = TextReportFormatter()
    #if os(macOS)
      case .pdf:
        formatter = PDFReportFormatter()
    #endif
    }

    let rendered: FormattedReport
    do {
      rendered = try formatter.render(result)
    } catch {
      writeStderr("Error formatting output: \(formatError(error))")
      throw ExitCode(1)
    }

    let data: Data
    switch rendered {
    case .text(let output):
      guard self.outputFile != nil else {
        // Historically stdout adds a newline after the exact report file content.
        print(output)
        return
      }
      data = Data(output.utf8)
    case .binary(let bytes):
      data = bytes
    }
    guard let outputFile else { throw ValidationError("Missing output file.") }
    do {
      try data.write(to: URL(fileURLWithPath: outputFile), options: .atomic)
    } catch {
      writeStderr("Error writing output file: \(formatError(error))")
      throw ExitCode(1)
    }
  }
}
