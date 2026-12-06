import Foundation

/// Numbers from the network become integers here, checked: what the server or a CDN sends never
/// crashes the app. An integer out of range makes its value unusable instead.
extension Int {
  /// The integer a JSON or playlist number holds, or nil where it holds none an `Int` can: a
  /// fraction, infinity, NaN, or one out of range.
  public init?(checking value: Double) {
    guard value.isFinite, value.rounded(.towardZero) == value, let exact = Int(exactly: value) else {
      return nil
    }
    self = exact
  }

  /// `value` rounded, and held within `Int`'s range: for figures shown, never for decisions.
  public init(clamping value: Double) {
    if value.isNaN {
      self = 0
    } else if value >= 9.2e18 {
      self = .max
    } else if value <= -9.2e18 {
      self = .min
    } else {
      self = Int(value.rounded())
    }
  }
}

extension Double {
  /// A rate the player measured, such as a bandwidth estimate or a frame rate, or nil where it has
  /// none: THEOplayer iOS reports zero for what it doesn't know (AVFoundation's bandwidth for HLS,
  /// the frame rate for HESP), and an unknown figure never shows as zero.
  public static func measured(_ value: Double?) -> Double? {
    guard let value, value.isFinite, value > 0 else { return nil }
    return value
  }
}

extension Platform {
  /// The longest a timer waits: a month, well past the two weeks a config looks ahead.
  public nonisolated static let longestDelayMs: Double = 30 * 24 * 60 * 60 * 1_000

  /// A delay in milliseconds as the nanoseconds `Task.sleep` takes, held between zero and
  /// `longestDelayMs`, so no reckoning of time overflows the conversion.
  public nonisolated static func nanoseconds(_ milliseconds: Double) -> UInt64 {
    let held = milliseconds.isNaN ? 0 : Swift.min(Swift.max(0, milliseconds), longestDelayMs)
    return UInt64(held * 1_000_000)
  }
}
