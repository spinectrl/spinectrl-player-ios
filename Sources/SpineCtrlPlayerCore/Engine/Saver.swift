import Foundation

/// Why Auto is capped.
public enum CapReason: String, Equatable, Sendable {
  case size, maxquality, background
}

/// What the data saver does now.
public enum SaverState: String, Equatable, Sendable {
  case normal, lowest, stopped
}

/// The data saver's rules, a port of `packages/player-dolby/src/engine/saver.ts`: quality matched
/// to the player's size, the lowest quality while nobody watches, and no downloads while nobody
/// watches or listens.
public enum SaverRules {
  /// Device pixels count up to 2×.
  public static let MAX_DPR: Double = 2

  public struct Rect: Equatable {
    public let left: Double
    public let top: Double
    public let width: Double
    public let height: Double
  }

  public static func fitRect(_ boxW: Double, _ boxH: Double, _ videoW: Double, _ videoH: Double)
    -> Rect
  {
    let (w, h) = videoW > 0 && videoH > 0 ? (videoW, videoH) : (16.0, 9.0)
    let scale = min(boxW / w, boxH / h)
    let width = w * scale
    let height = h * scale
    return Rect(left: (boxW - width) / 2, top: (boxH - height) / 2, width: width, height: height)
  }

  public static func neededHeight(
    boxW: Double, boxH: Double, videoW: Double, videoH: Double, dpr: Double
  ) -> Double {
    fitRect(boxW, boxH, videoW, videoH).height * min(dpr > 0 ? dpr : 1, MAX_DPR)
  }

  /// The index of the lowest rendition whose height covers `needed`, renditions lowest first.
  public static func sizeCapIndex(_ heights: [Double?], _ needed: Double) -> Int {
    heights.firstIndex { $0 != nil && $0! >= needed } ?? heights.count - 1
  }

  /// One cap for Auto: the highest index it may pick, or -1 for none, and the cap that binds.
  public static func qualityCap(
    heights: [Double?], maxHeight: Double? = nil, neededHeight: Double? = nil,
    background: Bool = false
  ) -> (index: Int, reason: CapReason?) {
    let top = heights.count - 1
    var index = top
    var reason: CapReason?
    if let maxHeight {
      var highest = -1
      for (i, height) in heights.enumerated() where (height ?? 0) <= maxHeight { highest = i }
      index = max(highest, 0)
      reason = .maxquality
    }
    if let neededHeight {
      let size = sizeCapIndex(heights, neededHeight)
      if size < index {
        index = size
        reason = .size
      }
    }
    if background && index > 0 {
      index = 0
      reason = .background
    }
    return index < top ? (index, reason) : (-1, nil)
  }

  public static func backgroundAction(hidden: Bool, audible: Bool, paused: Bool, shiftPause: Bool)
    -> SaverState
  {
    if !hidden || shiftPause { return .normal }
    return paused || !audible ? .stopped : .lowest
  }

  public static let IDLE_GRACE_MS: Double = 3_000
  public static let SIZE_DEBOUNCE_MS: Double = 500
}
