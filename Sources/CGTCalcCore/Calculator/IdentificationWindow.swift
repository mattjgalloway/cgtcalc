import Foundation

/// Same-day and subsequent acquisitions can match through the thirtieth UTC day.
struct IdentificationWindow {
  let start: Date
  let end: Date

  /// Both bounds are inclusive calendar days, independent of the disposal time.
  init(startingOn date: Date) throws {
    guard date.timeIntervalSinceReferenceDate.isFinite else { throw ArithmeticRangeError() }
    self.start = CalculationTimeline.day(for: date)
    guard let end = UTC.calendar.date(byAdding: .day, value: 30, to: self.start), end > self.start else {
      throw ArithmeticRangeError()
    }
    self.end = end
  }

  /// A manually supplied purchase may have a time even on the final day.
  func contains(_ date: Date) -> Bool {
    guard date.timeIntervalSinceReferenceDate.isFinite else { return false }
    let day = CalculationTimeline.day(for: date)
    return self.start <= day && day <= self.end
  }
}
