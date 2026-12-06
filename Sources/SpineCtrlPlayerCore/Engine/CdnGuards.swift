import Foundation

/// Guards against CDNs that misbehave on HLS routes, a port of
/// `packages/player-dolby/src/engine/guards.ts`: a playlist copy older than one already seen, a
/// player stuck while its stream plays on, and a playlist request that never answers.

/// What a live media playlist lists newest.
public struct PlaylistHead: Equatable, Sendable {
  public let msn: Int
  public let end: Int
  public let parts: Int

  public init(msn: Int, end: Int, parts: Int) {
    self.msn = msn
    self.end = end
    self.parts = parts
  }
}

/// A regular expression with `^` matching at each line's start, as JavaScript's `m` flag.
func lineRegex(_ pattern: String) -> NSRegularExpression {
  // The patterns are constants: a bad one is a programming error.
  try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
}

extension NSRegularExpression {
  func matches(_ text: String) -> Bool {
    firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
  }

  func firstGroup(_ text: String) -> String? {
    guard let match = firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text)
    else { return nil }
    return String(text[range])
  }
}

public enum CdnGuards {
  static let targetDurationTag = lineRegex("^#EXT-X-TARGETDURATION:")
  static let endListTag = lineRegex("^#EXT-X-ENDLIST")
  static let mediaSequenceTag = lineRegex("^#EXT-X-MEDIA-SEQUENCE:\\s*(\\d+)")
  static let skipTag = lineRegex("^#EXT-X-SKIP:.*?SKIPPED-SEGMENTS=(\\d+)")

  /// What a live media playlist lists newest, or nil for a multivariant playlist, VOD or an
  /// ended stream.
  public static func playlistHead(_ text: String) -> PlaylistHead? {
    if !targetDurationTag.matches(text) || endListTag.matches(text) { return nil }
    var segments = 0
    var parts = 0
    for line in text.components(separatedBy: "\n") {
      if line.hasPrefix("#EXT-X-PART:") {
        parts += 1
      } else if !line.hasPrefix("#") && !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        segments += 1
        parts = 0
      }
    }
    // A sequence past what a double holds exactly can't be compared as the web compares it, nor
    // added without overflow: such a playlist isn't judged.
    let limit = 1 << 53
    guard let msn = Int(mediaSequenceTag.firstGroup(text) ?? "0"),
      let skipped = Int(skipTag.firstGroup(text) ?? "0"), msn <= limit, skipped <= limit
    else { return nil }
    return PlaylistHead(msn: msn, end: msn + skipped + segments - 1, parts: parts)
  }

  /// What the filter remembers of one playlist.
  public struct StaleState: Equatable, Sendable {
    public let head: PlaylistHead
    public let since: Double?
    public let last: Double?

    public init(head: PlaylistHead, since: Double?, last: Double? = nil) {
      self.head = head
      self.since = since
      self.last = last
    }
  }

  public enum StaleVerdict: Equatable {
    case fresh(restart: Bool, state: StaleState)
    case stale(behind: Int, state: StaleState)

    public var state: StaleState {
      switch self {
      case .fresh(_, let state), .stale(_, let state): return state
      }
    }

    public var isStale: Bool {
      if case .stale = self { return true }
      return false
    }
  }

  public static let STALE_RESTART_MS: Double = 30_000
  public static let STALE_GAP_MS: Double = 15_000
  public static let STALE_LOG_SEGMENTS = 3

  public static func stalePlaylist(
    _ state: StaleState?, _ head: PlaylistHead, _ now: Double, restartMs: Double = STALE_RESTART_MS
  ) -> StaleVerdict {
    let fresh = StaleState(head: head, since: nil)
    guard let state else { return .fresh(restart: false, state: fresh) }
    let endDiff = head.end - state.head.end
    let ahead = endDiff != 0 ? endDiff : head.parts - state.head.parts
    if head.msn > state.head.msn || ahead >= 0 { return .fresh(restart: false, state: fresh) }
    let since: Double =
      state.since != nil && state.last != nil && now - state.last! <= STALE_GAP_MS
      ? state.since! : now
    if now - since >= restartMs { return .fresh(restart: true, state: fresh) }
    return .stale(
      behind: state.head.end - head.end, state: StaleState(head: state.head, since: since, last: now))
  }

  /// The stall watchdog's memory, one step per engine tick.
  public struct WatchdogState: Equatable, Sendable {
    public enum Fire: String, Sendable {
      case stalled
      case outOfRange = "out-of-range"
    }
    public var at: Double?
    public var since: Double?
    public var pos: Double?
    public var movedAt: Double?
    public var inRangeAt: Double?
    public var fires: Int
    public var firedAt: Double?
    public var fire: Fire?

    public init(
      at: Double? = nil, since: Double? = nil, pos: Double? = nil, movedAt: Double? = nil,
      inRangeAt: Double? = nil, fires: Int = 0, firedAt: Double? = nil, fire: Fire? = nil
    ) {
      self.at = at
      self.since = since
      self.pos = pos
      self.movedAt = movedAt
      self.inRangeAt = inRangeAt
      self.fires = fires
      self.firedAt = firedAt
      self.fire = fire
    }
  }

  public struct WatchdogInput: Equatable, Sendable {
    public var live: Bool
    public var played: Bool
    public var paused: Bool
    public var seeking: Bool
    public var stopped: Bool
    public var retrying: Bool
    public var behind: Bool
    public var position: Double
    public var inRange: Bool
    public var fragAt: Double
    public var advancedAt: Double

    public init(
      live: Bool, played: Bool, paused: Bool, seeking: Bool, stopped: Bool, retrying: Bool,
      behind: Bool, position: Double, inRange: Bool, fragAt: Double, advancedAt: Double
    ) {
      self.live = live
      self.played = played
      self.paused = paused
      self.seeking = seeking
      self.stopped = stopped
      self.retrying = retrying
      self.behind = behind
      self.position = position
      self.inRange = inRange
      self.fragAt = fragAt
      self.advancedAt = advancedAt
    }
  }

  public static let WATCHDOG_MS: Double = 30_000
  public static let WATCHDOG_BACKOFF_MS: Double = 60_000
  public static let WATCHDOG_BACKOFF_MAX_MS: Double = 600_000
  public static let WATCHDOG_GAP_MS: Double = 90_000

  public static func watchdogWait(_ fires: Int) -> Double {
    fires > 0 ? min(WATCHDOG_BACKOFF_MS * pow(2, Double(fires - 1)), WATCHDOG_BACKOFF_MAX_MS) : 0
  }

  public static func watchdogTick(
    _ w: WatchdogState, _ i: WatchdogInput, _ now: Double, ms: Double = WATCHDOG_MS
  ) -> WatchdogState {
    var s = w
    s.at = now
    s.pos = i.position
    s.fire = nil
    if !i.live || !i.played || i.paused || i.stopped || i.retrying || i.behind
      || now - i.advancedAt >= ms
    {
      s.since = nil
      return s
    }
    let began = w.since == nil || now - (w.at ?? -.infinity) > WATCHDOG_GAP_MS
    let moved = !began && !i.seeking && i.position > (w.pos ?? .infinity)
    if began { s.since = now }
    if began || moved { s.movedAt = now }
    if began || i.inRange { s.inRangeAt = now }
    if moved && i.inRange { s.fires = 0 }
    if now - (s.firedAt ?? -.infinity) < watchdogWait(s.fires) { return s }
    let stalled = now - max(s.movedAt ?? now, i.fragAt) >= ms
    if stalled || now - (s.inRangeAt ?? now) >= ms {
      s.fire = stalled ? .stalled : .outOfRange
      s.fires += 1
      s.firedAt = now
    }
    return s
  }

  public static let PLAYLIST_FIRST_BYTE_MS: Double = 4_000
  public static let PLAYLIST_TRIES = 5
  public static let STALE_QUIET_MS: Double = 60_000
  public static let STALE_MEMORY_PLAYLISTS = 16

  public struct StaleFilterAnswer: Equatable {
    public let text: String
    public let stale: Bool
    public let restart: Bool
    public let notes: [String]
  }

  /// The stale-playlist filter's memory: each playlist's newest copy, and the stretch of stale ones.
  public final class StaleFilter {
    private struct Entry {
      var state: StaleState?
      var text: String?
    }
    private var memory: [(key: String, entry: Entry)] = []
    private var run: (at: Double, last: Double, count: Int, logged: Bool)?

    public init() {}

    private static func minutes(_ from: Double, _ to: Double) -> String {
      String(format: "%.1f", (to - from) / 60_000)
    }

    public func see(
      _ key: String, _ text: String, _ head: PlaylistHead, _ now: Double, _ targetDuration: Double?
    ) -> StaleFilterAnswer {
      var notes: [String] = []
      if let current = run, now - current.last >= STALE_QUIET_MS {
        if current.logged {
          notes.append(
            "Stale playlist copies stopped (\(current.count) ignored in \(Self.minutes(current.at, current.last)) min)"
          )
        }
        run = nil
      }
      var entry = Entry(state: nil, text: nil)
      if let index = memory.firstIndex(where: { $0.key == key }) {
        entry = memory.remove(at: index).entry
      }
      let verdict = stalePlaylist(entry.state, head, now)
      entry.state = verdict.state
      switch verdict {
      case .fresh(let restart, _):
        if restart {
          notes.append(
            "Playlist stayed behind for \(Int(STALE_RESTART_MS / 1000)) s → accepted as a stream restart\(run.map { " (\($0.count) ignored)" } ?? "")"
          )
          run = nil
          memory = []
        }
        entry.text = text
        remember(key, entry)
        return StaleFilterAnswer(text: text, stale: false, restart: restart, notes: notes)
      case .stale(let behind, _):
        remember(key, entry)
        if run == nil { run = (now, now, 0, false) }
        if !run!.logged && behind >= STALE_LOG_SEGMENTS {
          let seconds =
            targetDuration.map { " (\(Int(clamping: Double(behind) * $0)) s)" } ?? ""
          notes.append(
            "Stale playlist copy from the CDN, \(behind) segments\(seconds) behind the newest seen → ignored, like every such copy until they stop"
          )
          run = (now, now, 0, true)
        }
        run!.last = now
        run!.count += 1
        return StaleFilterAnswer(text: entry.text ?? text, stale: true, restart: false, notes: notes)
      }
    }

    private func remember(_ key: String, _ entry: Entry) {
      memory.append((key, entry))
      while memory.count > STALE_MEMORY_PLAYLISTS { memory.removeFirst() }
    }

    public func reset() {
      memory = []
      run = nil
    }
  }
}
