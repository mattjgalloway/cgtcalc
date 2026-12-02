/// Controls when disposal amounts are rounded for annual tax reporting.
public enum RoundingMode: String, Sendable {
  /// Round each disposal before calculating annual figures.
  case perDisposal = "per-disposal"

  /// Add exact disposal amounts before rounding the annual return figures.
  case aggregate
}
