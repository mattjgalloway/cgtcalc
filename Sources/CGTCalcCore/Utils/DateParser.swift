import Foundation
import Synchronization

// MARK: - Date Formatter

public enum DateParser {
  private static let formatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "dd/MM/yyyy"
    formatter.locale = Locale(identifier: "en_GB")
    formatter.calendar = UTC.calendar
    formatter.timeZone = UTC.timeZone
    return formatter
  }()

  private static let formatterMutex = Mutex<Void>(())

  /// Parses a `dd/MM/yyyy` date string into a `Date`.
  /// - Parameter string: The raw date string from input.
  /// - Returns: The parsed date.
  public static func parse(_ string: String) throws -> Date {
    // DateFormatter treats yyyy as a minimum width, so check the token before calendar validation.
    guard string.wholeMatch(of: #/[0-9]{2}/[0-9]{2}/[0-9]{4}/#) != nil else {
      throw ParserError.invalidDate(string)
    }
    return try self.formatterMutex.withLock { _ in
      try self.parseLocked(string)
    }
  }

  private static func parseLocked(_ string: String) throws -> Date {
    guard let date = self.formatter.date(from: string), self.formatter.string(from: date) == string else {
      throw ParserError.invalidDate(string)
    }
    return date
  }

  /// Formats a `Date` using the project input/output date format.
  /// - Parameter date: The date to render.
  /// - Returns: A `dd/MM/yyyy` string.
  public static func format(_ date: Date) -> String {
    self.formatterMutex.withLock { _ in
      self.formatter.string(from: date)
    }
  }

  /// Format the day with a British English ordinal and month, independently of the system locale.
  static func dayAndMonth(_ date: Date) -> String {
    let day = UTC.calendar.component(.day, from: date)
    let suffix = switch day {
    case 1, 21, 31: "st"
    case 2, 22: "nd"
    case 3, 23: "rd"
    default: "th"
    }
    let month = Date.FormatStyle(locale: Locale(identifier: "en_GB"),
                                 calendar: UTC.calendar, timeZone: UTC.timeZone).month(.wide)
    return "\(day)\(suffix) \(month.format(date))"
  }
}
