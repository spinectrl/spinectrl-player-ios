import Foundation

/// How far behind live an HLS route plays, and how an engine keeps it there: a port of
/// `packages/player-dolby/src/engine/latency.ts`, pure rules with the time passed in. On iOS,
/// AVFoundation owns the live offset of HLS, so the iOS engine uses these as a target-offset hint
/// only (`Engine.swift`); the rules are kept whole, and tested, for parity and for later use.
public enum LatencyRules {
  public static let LATENCY_SEGMENTS: [LatencyMode: Double] = [.low: 0, .balanced: 1, .smooth: 2]
  public static let AUTO_MAX_SEGMENTS: Double = 2
  public static let EDGE_TOLERANCE = 1.5
  public static let RATE_FAST = 1.05
  public static let RATE_SLOW = 0.95
  static let CATCH_START = 0.3
  static let CATCH_STOP = 0.1
  static let FAST_MIN_BUFFER_START: Double = 1
  static let FAST_MIN_BUFFER_KEEP = 0.5
  static let STALL_STEP: Double = 1
  static let RAISE_STEP = 0.5
  static let NUDGE_STEP = 0.2
  static let DECAY_STEP = 0.5
  static let RAISE_INTERVAL_MS: Double = 10_000
  static let DECAY_QUIET_MS: Double = 60_000

  public static func isAtEdge(_ latency: Double, _ target: Double) -> Bool {
    latency <= target * EDGE_TOLERANCE
  }

  public static func targetForMode(_ mode: LatencyMode, _ base: Double, _ targetDuration: Double)
    -> Double
  {
    base + (mode == .auto ? 0 : LATENCY_SEGMENTS[mode] ?? 0) * targetDuration
  }

  static let AUTO_START_EXTRA: Double = 1
  static let AUTO_START_SEGMENTS_REGULAR = 0.5

  public static func autoRange(_ base: Double, _ targetDuration: Double, lowLatency: Bool = true)
    -> (min: Double, max: Double, start: Double)
  {
    let maximum = base + AUTO_MAX_SEGMENTS * targetDuration
    return (
      base, maximum,
      lowLatency
        ? Swift.min(base + AUTO_START_EXTRA, maximum)
        : base + AUTO_START_SEGMENTS_REGULAR * targetDuration
    )
  }

  /// The latency the modes build on.
  public static func baseLatency(
    lowLatency: Bool, targetDuration: Double, partHoldBack: Double?, holdBack: Double?
  ) -> (base: Double, source: String) {
    if !lowLatency { return (2 * targetDuration, "2 × TARGETDURATION") }
    if let partHoldBack, partHoldBack > 0 { return (partHoldBack, "PART-HOLD-BACK") }
    if let holdBack, holdBack > 0 { return (holdBack, "HOLD-BACK") }
    return (3 * targetDuration, "3 × TARGETDURATION")
  }

  public enum Rate: Equatable {
    case rate(Double)
    case seek
  }

  static let JUMP_SEGMENTS = 0.5
  static let SAFE_BUFFER_AFTER_JUMP = 1.5

  public static func catchUpRate(
    latency: Double?, target: Double?, buffer: Double, targetDuration: Double, rate: Double,
    allowJump: Bool = true
  ) -> Rate {
    guard let latency, let target, latency.isFinite, target.isFinite else { return .rate(1) }
    let diff = latency - target
    if abs(diff) >= targetDuration * JUMP_SEGMENTS {
      if allowJump { return .seek }
      if diff > 0 && buffer - diff >= SAFE_BUFFER_AFTER_JUMP { return .seek }
    }
    if rate > 1 { return .rate(diff > CATCH_STOP && buffer > FAST_MIN_BUFFER_KEEP ? RATE_FAST : 1) }
    if rate < 1 { return .rate(diff < -CATCH_STOP ? RATE_SLOW : 1) }
    if diff > CATCH_START && buffer > FAST_MIN_BUFFER_START { return .rate(RATE_FAST) }
    return .rate(diff < -CATCH_START ? RATE_SLOW : 1)
  }

  public static let EDGE_WINDOW_MS: Double = 300_000

  /// The live edge learned from the freshest playlist seen.
  public final class EdgeClock {
    private var samples: [(at: Double, offset: Double)] = []
    private var lastKey = -Double.infinity
    private let windowMs: Double

    public init(windowMs: Double = EDGE_WINDOW_MS) { self.windowMs = windowMs }

    public func see(_ key: Double, _ end: Double, _ nowMs: Double) {
      if key <= lastKey { return }
      lastKey = key
      samples.append((nowMs, nowMs / 1000 - end))
      samples = samples.filter { $0.at >= nowMs - windowMs }
    }

    public func latency(_ position: Double, _ nowMs: Double) -> Double? {
      guard let lowest = samples.map(\.offset).min() else { return nil }
      return nowMs / 1000 - lowest - position
    }

    public func jitter() -> Double {
      guard samples.count >= 2 else { return 0 }
      let offsets = samples.map(\.offset)
      return offsets.max()! - offsets.min()!
    }

    public func reset() {
      samples = []
      lastKey = -Double.infinity
    }
  }

  public static func jitterFloor(_ targetDuration: Double, _ jitter: Double) -> Double {
    ((targetDuration + jitter + 0.5) * 2).rounded(.up) / 2
  }

  public static let ADVANCE_WINDOW = 150
  public static let ADVANCE_ON = 0.3
  public static let ADVANCE_OFF = 0.2
  public static let ADVANCE_MIN = 30

  public final class AdvanceTracker {
    private var newest: Double?
    private var on = false
    private var sizes: [Double] = []

    public init() {}

    public func see(_ sequence: Double) {
      if let newest, sequence > newest {
        sizes.append(sequence - newest)
        if sizes.count > ADVANCE_WINDOW { sizes.removeFirst() }
      }
      if newest == nil || sequence > newest! { newest = sequence }
      if sizes.count < ADVANCE_MIN { return }
      let share = Double(sizes.filter { $0 >= 2 }.count) / Double(sizes.count)
      on = on ? share >= ADVANCE_OFF : share >= ADVANCE_ON
    }

    public func big() -> Bool { on }
  }

  /// Auto's target and what it remembers to move it. Times in epoch milliseconds.
  public struct AutoState: Equatable {
    public var target: Double
    public var base: Double
    public var max: Double
    public var balanced: Double?
    public var lastEventAt: Double
    public var lastRaiseAt: Double
    public var lastStallAt: Double?
    public var dips: [Dip]?
    public var lastLowerAt: Double?
    public var fails: Int?
    public var lowerAfter: Double?
    public var held: Bool?
    public var lastDip: Double?

    public struct Dip: Equatable {
      public let at: Double
      public let b: Double
      public init(at: Double, b: Double) {
        self.at = at
        self.b = b
      }
    }

    public init(
      target: Double, base: Double, max: Double, balanced: Double? = nil, lastEventAt: Double,
      lastRaiseAt: Double, lastStallAt: Double? = nil, dips: [Dip]? = nil,
      lastLowerAt: Double? = nil, fails: Int? = nil, lowerAfter: Double? = nil, held: Bool? = nil,
      lastDip: Double? = nil
    ) {
      self.target = target
      self.base = base
      self.max = max
      self.balanced = balanced
      self.lastEventAt = lastEventAt
      self.lastRaiseAt = lastRaiseAt
      self.lastStallAt = lastStallAt
      self.dips = dips
      self.lastLowerAt = lastLowerAt
      self.fails = fails
      self.lowerAfter = lowerAfter
      self.held = held
      self.lastDip = lastDip
    }
  }

  public enum AutoEvent: String {
    case stall
    case lowBuffer = "low-buffer"
    case slowSegment = "slow-segment"
    case nudge
    case tick
  }

  static let REPEAT_STALL_MS: Double = 60_000
  static let DIP_WINDOW_MS: Double = 60_000
  static let FAIL_WINDOW_MS: Double = 120_000
  static let FAIL_RESET_MS: Double = 15 * 60_000
  static let LOWER_WAIT_STEP_MS: Double = 60_000
  static let LOWER_WAIT_MAX_STEPS = 5

  public static func nextAutoTarget(
    _ state: AutoState, _ event: AutoEvent, _ now: Double, buffer: Double? = nil,
    danger: Double = 1
  ) -> AutoState {
    var s = state
    let before = s.target
    switch event {
    case .stall:
      let repeated = now - (s.lastStallAt ?? -.infinity) <= REPEAT_STALL_MS
      let balanced = s.balanced ?? s.base + (s.max - s.base) / AUTO_MAX_SEGMENTS
      s.target = repeated ? Swift.max(s.target + STALL_STEP, balanced) : s.target + STALL_STEP
      s.lastStallAt = now
      s.lastRaiseAt = now
      s.lastEventAt = now
    case .lowBuffer, .slowSegment, .nudge:
      if now - s.lastRaiseAt >= RAISE_INTERVAL_MS {
        s.target += event == .nudge ? NUDGE_STEP : RAISE_STEP
        s.lastRaiseAt = now
      }
      s.lastEventAt = now
    case .tick:
      if let buffer {
        s.dips = (s.dips ?? []).filter { $0.at > now - DIP_WINDOW_MS } + [AutoState.Dip(at: now, b: buffer)]
      }
      if now - s.lastEventAt >= FAIL_RESET_MS { s.fails = 0 }
      s.held = false
      if now - s.lastEventAt >= DECAY_QUIET_MS && s.target > s.base
        && now >= (s.lowerAfter ?? -.infinity) && (s.dips?.count ?? 0) > 0
      {
        let low = (s.dips ?? []).map(\.b).min()!
        s.lastDip = low
        if low - DECAY_STEP >= danger {
          s.target -= DECAY_STEP
          s.lastEventAt = now
          s.lastLowerAt = now
          s.dips = []
        } else {
          s.held = true
        }
      }
    }
    s.target = Swift.min(s.max, Swift.max(s.base, s.target))
    if s.target > before && now - (s.lastLowerAt ?? -.infinity) <= FAIL_WINDOW_MS {
      s.fails = Swift.min((s.fails ?? 0) + 1, LOWER_WAIT_MAX_STEPS)
      s.lowerAfter = now + Double(s.fails!) * LOWER_WAIT_STEP_MS
      s.lastLowerAt = -.infinity
    }
    if s.target != before { s.held = false }
    return s
  }

  public static func dangerBuffer(_ targetDuration: Double?, _ partTarget: Double? = nil) -> Double {
    if let partTarget, partTarget > 0 { return 2 * partTarget }
    if let targetDuration, targetDuration > 0 { return targetDuration / 2 }
    return 1
  }

  public enum DipEvent: String {
    case lowBuffer = "low-buffer"
    case nudge
  }

  public static func dipEvent(_ low: Double?, _ danger: Double) -> DipEvent? {
    guard let low, low.isFinite else { return nil }
    if low < danger / 2 { return .lowBuffer }
    if low < danger * 0.75 { return .nudge }
    return nil
  }

  public static func resumeTarget(
    position: Double, windowStart: Double, bufferedEnd: Double, targetDuration: Double
  ) -> Double? {
    position >= windowStart || bufferedEnd >= windowStart ? nil : windowStart + targetDuration
  }

  public static let MIN_JUMP_S = 0.25

  public static func jumpBy(latency: Double, target: Double, position: Double, livePoint: Double)
    -> Double?
  {
    let jump = Swift.min(latency - target, livePoint - position)
    return abs(jump) < MIN_JUMP_S ? nil : jump
  }

  // MARK: - iOS: the drift guard

  /// How far past its target an HLS route may drift before the iOS engine takes it back: three
  /// target durations, or the target itself where that's more (`driftBound`). AVFoundation keeps
  /// its own offset from live and, after a stall, plays on from where it stopped, so a viewer
  /// drifts further behind with each one: 29–70 s against a 10 s target at Dolby. The web's
  /// catch-up never lets a viewer get there; iOS has none to drive. AVFoundation itself settles a
  /// few seconds past the hold-back (it started Dolby HLS 11–18 s behind against 10 s), and a jump
  /// forward empties the buffer, so the bound leaves its own place alone.
  public static let DRIFT_SEGMENTS: Double = 3
  /// How long a route must stay that far behind before the jump, so a moment's stall, or the
  /// measure settling after a load, never moves the picture.
  public static let DRIFT_HOLD_MS: Double = 10_000

  /// What the drift guard reads each second.
  public struct DriftInput: Equatable, Sendable {
    /// Seconds behind live, as the LIVE badge shows it, or nil where the player can't tell.
    public var latency: Double?
    /// The latency AVFoundation keeps on its own: the playlist's hold-back, else three target
    /// durations.
    public var target: Double?
    public var targetDuration: Double?
    /// The viewer has it held where it is: paused, seeking, or behind by choice (live pause
    /// `shift`). A held route is never moved.
    public var held: Bool
    /// The newest video playlist is still live: no `#EXT-X-ENDLIST`. A broadcast that has ended
    /// has no live edge to fall behind, and its seekable end, the end of the recording, would read
    /// as minutes behind live.
    public var live: Bool

    public init(latency: Double?, target: Double?, targetDuration: Double?, held: Bool, live: Bool) {
      self.latency = latency
      self.target = target
      self.targetDuration = targetDuration
      self.held = held
      self.live = live
    }
  }

  /// Since when the route has been too far behind, or nil while it isn't.
  public struct DriftState: Equatable, Sendable {
    public var since: Double?
    public init(since: Double? = nil) { self.since = since }
  }

  /// How far past `target` a route may play before the drift guard counts it as drifting.
  public static func driftBound(target: Double, targetDuration: Double) -> Double {
    max(DRIFT_SEGMENTS * targetDuration, target)
  }

  /// One reading of the drift guard: live, past the target by more than `driftBound` for
  /// `DRIFT_HOLD_MS`, and not held by the viewer, the route jumps forward by what it is past the
  /// target (`jumpBy`), back to the target: the seekable end, less the target, where the latency
  /// is measured against it. Anything else, or a jump, starts the count again: a playlist that
  /// ends stops the count, and one that goes live again counts from nothing.
  public static func driftTick(_ state: DriftState, _ input: DriftInput, now: Double)
    -> (state: DriftState, jumpBy: Double?)
  {
    guard input.live, !input.held, let latency = input.latency, let target = input.target,
      let targetDuration = input.targetDuration, latency.isFinite, target.isFinite,
      targetDuration.isFinite, targetDuration > 0,
      latency > target + driftBound(target: target, targetDuration: targetDuration)
    else { return (DriftState(), nil) }
    let since = state.since ?? now
    guard now - since >= DRIFT_HOLD_MS else { return (DriftState(since: since), nil) }
    return (DriftState(), latency - target)
  }
}
