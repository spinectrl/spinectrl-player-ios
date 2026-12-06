import Foundation

/// The player's decision core: a pure reducer from `(state, event)` to the next state plus the
/// commands the shell must run. A port of `packages/player-core/src/state.ts`, kept close to it
/// function by function, and held to it by `mobile/conformance/reducer.json`. Read the TypeScript's
/// comments for the reasons behind each rule; the ones here say only where Swift differs.

/// What the player shows (spec §3, "Proposed runtime states").
public enum PlayerStatus: String, Equatable, Sendable, CaseIterable {
  case idle, loading, playing, paused, switching, reconnecting, offAir, unavailable, denied, error,
    disposed
}

/// Why the player is denied or stuck.
public enum Problem: String, Equatable, Sendable, CaseIterable {
  case forbidden, disabled, `protected`, config, media
}

/// Why a session wasn't opened.
public enum SessionRefusal: String, Equatable, Sendable {
  case forbidden, disabled, unauthenticated, expired, replayed, noGrant
}

/// Why the config was refused.
public enum ConfigRefusal: String, Equatable, Sendable {
  case forbidden, disabled
}

public struct PlayerState: Equatable, Sendable {
  public struct HeldConfig: Equatable, Sendable {
    public let value: PlayerConfig
    public let etag: String?
  }
  public struct Current: Equatable, Sendable {
    public let routeId: String
    public let sourceVersion: String
  }
  public struct Choice: Equatable, Sendable {
    public struct Server: Equatable, Sendable {
      public let latency: Latency
      public let routeId: String
    }
    public let latency: Latency
    public let routeId: String
    public let server: Server
  }
  public struct Session: Equatable, Sendable {
    public let value: PlaybackSession
    public let forNow: String
    public let stale: Bool
    /// The host gave no grant for its renewal: it plays on and is asked for again only until it
    /// expires, when the player stops as for a refusal.
    public let noGrant: Bool

    public init(value: PlaybackSession, forNow: String, stale: Bool, noGrant: Bool = false) {
      self.value = value
      self.forNow = forNow
      self.stale = stale
      self.noGrant = noGrant
    }
  }

  public var status: PlayerStatus
  public var generation: Int
  public var config: HeldConfig?
  public var current: Current?
  public var attached: Bool
  /// When what shows next changes, in epoch milliseconds.
  public var until: Double?
  public var problem: Problem?
  public var fetching: Bool
  public var configFailures: Int
  public var mediaFailures: Int
  public var paused: Bool
  public var streamDown: Bool
  public var downTries: Int
  public var choice: Choice?
  public var session: Session?
  public var opening: String?
  public var sessionFailures: Int
  public var authRetries: Int
  public var credentials: RouteCredentials?
}

/// A route the player may play, where its media is, and what its requests carry.
public struct RouteOption: Equatable, Sendable {
  public let latency: Latency
  public let routeId: String
  public let sourceVersion: String
  public let source: PlaybackSource
  public let credentials: RouteCredentials?
}

/// What the quality menu offers, where the assignment lets viewers choose a route.
public struct RouteChoices: Equatable, Sendable {
  public let server: RouteOption
  public let alternative: RouteOption
  public let chosen: Latency?
}

/// `now` is the server's time in epoch milliseconds; `random` is in [0, 1).
public enum PlayerEvent: Equatable, Sendable {
  case start
  case configLoaded(config: PlayerConfig, etag: String?, now: Double, random: Double)
  case configUnchanged(now: Double, random: Double)
  case configRefused(reason: ConfigRefusal, now: Double, random: Double)
  case configFailed(now: Double, random: Double)
  case checkDue
  case resumed
  case mediaPlaying(generation: Int)
  case mediaPaused(generation: Int)
  case mediaFailed(generation: Int, now: Double, random: Double)
  case mediaOffline(generation: Int, now: Double, random: Double)
  case choose(latency: Latency?)
  case channelChanged
  case retry
  case sessionOpened(session: PlaybackSession, now: Double, random: Double)
  case sessionRefused(reason: SessionRefusal, now: Double, random: Double)
  case sessionFailed(now: Double, random: Double)
  case renewDue(now: Double)
  case dispose
}

public enum PlayerCommand: Equatable, Sendable {
  case fetchConfig(etag: String?, timeout: Double)
  case checkAt(at: Double)
  case attach(source: PlaybackSource, credentials: RouteCredentials?, generation: Int, autoplay: Bool)
  case credentials(credentials: RouteCredentials, generation: Int)
  case openSession(channelId: String, channel: String, renew: String?, grant: Bool, timeout: Double)
  case renewAt(at: Double)
  case release
  case dispose
}

public struct Transition: Equatable, Sendable {
  public let state: PlayerState
  public let commands: [PlayerCommand]

  public init(state: PlayerState, commands: [PlayerCommand]) {
    self.state = state
    self.commands = commands
  }
}

public enum Reducer {
  public static let initialState = PlayerState(
    status: .idle, generation: 0, config: nil, current: nil, attached: false, until: nil,
    problem: nil, fetching: false, configFailures: 0, mediaFailures: 0, paused: false,
    streamDown: false, downTries: 0, choice: nil, session: nil, opening: nil, sessionFailures: 0,
    authRetries: 0, credentials: nil)

  public static let CONFIG_TIMEOUT_MS: Double = 10_000
  public static let MIN_CHECK_DELAY_MS: Double = 2_000
  public static let DEFAULT_INTERVAL_MS: Double = 60_000
  public static let MAX_CONFIG_FAILURES = 3
  public static let MAX_MEDIA_FAILURES = 3
  public static let SESSION_TIMEOUT_MS: Double = 15_000
  public static let MAX_SESSION_FAILURES = 3
  static let RENEW_SPREAD_MS: Double = 15_000
  static let BACKOFF_BASE_MS: Double = 2_000

  static let WAITING: Set<PlayerStatus> = [.idle, .reconnecting, .switching]

  static func intervalOf(_ state: PlayerState) -> Double {
    state.config.map { Double($0.value.refresh.intervalSeconds) * 1_000 } ?? DEFAULT_INTERVAL_MS
  }

  static func nextCheck(_ config: PlayerConfig, _ until: Double?, _ now: Double, _ random: Double)
    -> Double
  {
    let interval = Double(config.refresh.intervalSeconds) * 1_000 * (0.75 + random / 2)
    let afterChange =
      until.map { max($0, now) + Double(config.refresh.spreadSeconds) * 1_000 * random }
      ?? Double.infinity
    return max(now + MIN_CHECK_DELAY_MS, min(now + interval, afterChange))
  }

  static func backoff(_ state: PlayerState, _ failures: Int, _ now: Double, _ random: Double)
    -> Double
  {
    now
      + max(
        MIN_CHECK_DELAY_MS,
        min(intervalOf(state), BACKOFF_BASE_MS * pow(2, Double(failures - 1))) * (0.5 + random))
  }

  static func parseUntil(_ until: String?) -> Double? {
    // `Date.parse` gives NaN for a value it can't read; the guards never let one through.
    until.map { parseInstant($0) ?? .nan }
  }

  /// What the config says to show.
  enum Target {
    case play(
      routeId: String, sourceVersion: String, source: PlaybackSource,
      credentials: RouteCredentials?, streamDown: Bool)
    case offAir
    case unavailable
    case session
  }

  /// What the config says plays, as a key: a session is opened for one, and another once it moves on.
  public static func nowKey(_ config: PlayerConfig) -> String {
    let protection = config.protection.rawValue
    switch config.now {
    case .playing(let latency, let routeId, let sourceVersion, _, let alternative, _):
      return [
        protection, "Playing", latency.rawValue, routeId, sourceVersion,
        alternative?.routeId ?? "", alternative?.sourceVersion ?? "",
      ].joined(separator: "|")
    case .fallingBack(_, let latency, let routeId, let sourceVersion, _, _):
      return [protection, "FallingBack", latency.rawValue, routeId, sourceVersion].joined(
        separator: "|")
    case .offAir:
      return "\(protection)|OffAir"
    case .unavailable:
      return "\(protection)|Unavailable"
    }
  }

  static func viewOf(_ state: PlayerState, _ config: PlayerConfig) -> PlayerConfig {
    if config.session != nil { return config }
    guard let session = state.session, session.forNow == nowKey(config) else { return config }
    var view = config
    view.session = session.value
    return view
  }

  static func targetOf(_ config: PlayerConfig) -> Target {
    guard let session = config.session else {
      switch config.now {
      case .offAir: return .offAir
      case .unavailable: return .unavailable
      default: return .session
      }
    }
    switch session.playback {
    case .offAir: return .offAir
    case .unavailable: return .unavailable
    case .playing(_, let route, _, _), .fallingBack(_, _, let route, _):
      var sourceVersion = ""
      var streamDown = false
      switch config.now {
      case .playing(_, _, let version, let down, _, _), .fallingBack(_, _, _, let version, let down, _):
        sourceVersion = version
        streamDown = down
      default: break
      }
      return .play(
        routeId: route.id, sourceVersion: sourceVersion, source: route.source,
        credentials: route.credentials, streamDown: streamDown)
    }
  }

  struct Offer: Equatable {
    let server: RouteOption
    let alternative: RouteOption
  }

  static func offerOf(_ config: PlayerConfig) -> Offer? {
    guard case .playing(_, _, let sourceVersion, _, let offered, _) = config.now,
      case .playing(let latency, let route, let alternative, _)? = config.session?.playback,
      let offered, let alternative,
      alternative.route.id == offered.routeId, alternative.latency == offered.latency,
      offered.latency != latency
    else { return nil }
    return Offer(
      server: RouteOption(
        latency: latency, routeId: route.id, sourceVersion: sourceVersion, source: route.source,
        credentials: route.credentials),
      alternative: RouteOption(
        latency: offered.latency, routeId: offered.routeId, sourceVersion: offered.sourceVersion,
        source: alternative.route.source, credentials: alternative.route.credentials))
  }

  static func holds(_ choice: PlayerState.Choice?, _ offer: Offer?) -> Bool {
    guard let choice, let offer else { return false }
    return offer.alternative.latency == choice.latency
      && offer.alternative.routeId == choice.routeId
      && offer.server.latency == choice.server.latency
      && offer.server.routeId == choice.server.routeId
  }

  static func offerFor(_ state: PlayerState) -> Offer? {
    guard let config = state.config, state.status != .denied, state.status != .disposed else {
      return nil
    }
    return offerOf(viewOf(state, config.value))
  }

  /// What the quality menu offers now, or nil where the server offers no other route.
  public static func choicesOf(_ state: PlayerState) -> RouteChoices? {
    guard let offer = offerFor(state) else { return nil }
    return RouteChoices(
      server: offer.server, alternative: offer.alternative,
      chosen: holds(state.choice, offer) ? state.choice?.latency : nil)
  }

  static func releasing(_ state: PlayerState) -> Transition {
    var next = state
    next.current = nil
    next.credentials = nil
    if state.attached {
      next.generation = state.generation + 1
      next.attached = false
      return Transition(state: next, commands: [.release])
    }
    return Transition(state: next, commands: [])
  }

  /// When a session the player opened expires, by its renewal's expiry, or nil without one.
  static func expiry(_ session: PlayerState.Session) -> Double? {
    guard let until = session.value.renewal?.expiresAt else { return nil }
    return parseInstant(until)
  }

  static func expired(_ session: PlayerState.Session, _ now: Double) -> Bool {
    // `Date.parse(until) <= now`: NaN compares false.
    guard let at = expiry(session) else { return false }
    return at <= now
  }

  static func staled(_ session: PlayerState.Session?) -> PlayerState.Session? {
    session.map {
      PlayerState.Session(value: $0.value, forNow: $0.forNow, stale: true, noGrant: $0.noGrant)
    }
  }

  /// A session request that came to nothing: what plays carries on, with credentials until they
  /// expire, and it's asked for again at a backoff. With nothing attached, the viewer gets an error
  /// and a retry once the requests run out.
  static func sessionFailed(_ state: PlayerState, _ now: Double, _ random: Double) -> Transition {
    // One the host gave no grant for plays on only until it expires.
    if let held = state.session, held.noGrant, expired(held, now) {
      var asked = state
      asked.opening = nil
      return refused(asked, .protected, now, random)
    }
    let sessionFailures = state.sessionFailures + 1
    let stuck = !state.attached && sessionFailures >= MAX_SESSION_FAILURES
    let backedOff = backoff(state, sessionFailures, now, random)
    let deadline = state.session.flatMap { $0.noGrant ? expiry($0) : nil }
    let retryAt = deadline.map { min(backedOff, $0) } ?? backedOff
    var next = state
    next.opening = nil
    next.sessionFailures = sessionFailures
    if stuck {
      next.status = .error
      next.problem = .config
    }
    return Transition(
      state: next,
      commands: [state.session != nil ? .renewAt(at: retryAt) : .checkAt(at: retryAt)])
  }

  static func sameCredentials(_ a: RouteCredentials?, _ b: RouteCredentials?) -> Bool { a == b }

  static func opening(_ state: PlayerState, _ config: PlayerConfig) -> Transition {
    if state.opening != nil { return Transition(state: state, commands: []) }
    let held = state.session
    var next = state
    next.opening = nowKey(config)
    let renew: String? = (held == nil || held!.stale) ? nil : held!.value.renewal?.token
    return Transition(
      state: next,
      commands: [
        .openSession(
          channelId: config.channelId, channel: config.channelSlug ?? config.channelId,
          renew: renew, grant: config.protection == .customerGrants, timeout: SESSION_TIMEOUT_MS)
      ])
  }

  static func goingDown(_ state: PlayerState, _ now: Double, _ random: Double) -> Transition {
    let downTries = state.downTries + 1
    let released = releasing(state)
    var next = released.state
    next.current = state.current
    next.status = .offAir
    next.streamDown = true
    next.downTries = downTries
    next.problem = nil
    next.mediaFailures = 0
    next.paused = false
    return Transition(
      state: next,
      commands: released.commands + [.checkAt(at: backoff(state, downTries, now, random))])
  }

  static func settle(
    _ state: PlayerState, _ config: PlayerConfig, _ etag: String?, _ now: Double, _ random: Double
  ) -> Transition {
    let until = parseUntil(config.now.until)
    var read = state
    read.config = PlayerState.HeldConfig(value: config, etag: etag)
    read.fetching = false
    read.configFailures = 0
    read.until = until
    let followed = follow(read, config)
    return Transition(
      state: followed.state,
      commands: followed.commands + [.checkAt(at: nextCheck(config, until, now, random))])
  }

  static func follow(_ state: PlayerState, _ given: PlayerConfig) -> Transition {
    var owned = state
    if given.session != nil { owned.session = nil }
    let config = viewOf(owned, given)
    let offer = offerOf(config)
    let choice = holds(owned.choice, offer) ? owned.choice : nil
    var read = owned
    read.choice = choice
    let target: Target
    if choice != nil, let offer {
      let alternative = offer.alternative
      target = .play(
        routeId: alternative.routeId, sourceVersion: alternative.sourceVersion,
        source: alternative.source, credentials: alternative.credentials, streamDown: false)
    } else {
      target = targetOf(config)
    }

    switch target {
    case .session:
      if read.attached && read.session != nil { return opening(read, given) }
      let released = releasing(read)
      let asked = opening(released.state, given)
      var next = asked.state
      // Denied for want of a grant, it says so while it asks again. The viewer's pause holds, as
      // when it tries again by itself after an outage; what plays after a cover was never paused.
      if read.status != .denied {
        next.status = .loading
        next.problem = nil
      }
      return Transition(state: next, commands: released.commands + asked.commands)

    case .offAir, .unavailable:
      let released = releasing(read)
      var next = released.state
      if case .offAir = target { next.status = .offAir } else { next.status = .unavailable }
      next.problem = nil
      next.paused = false
      next.mediaFailures = 0
      next.streamDown = false
      next.downTries = 0
      next.session = nil
      return Transition(state: next, commands: released.commands)

    case .play(let routeId, let sourceVersion, let source, let credentials, let streamDown):
      let same =
        state.current != nil && state.current!.routeId == routeId
        && state.current!.sourceVersion == sourceVersion
      let playingNow = state.status == .playing || state.status == .paused
      if same && state.attached {
        var renewed: Transition
        if let credentials, !sameCredentials(credentials, state.credentials) {
          var next = read
          next.credentials = credentials
          renewed = Transition(
            state: next,
            commands: [.credentials(credentials: credentials, generation: state.generation)])
        } else {
          renewed = Transition(state: read, commands: [])
        }
        if streamDown && state.status != .playing {
          var next = renewed.state
          next.status = .offAir
          next.streamDown = true
          next.problem = nil
          return Transition(state: next, commands: renewed.commands)
        }
        if !streamDown && state.streamDown && state.paused {
          var next = renewed.state
          next.status = .paused
          next.streamDown = false
          return Transition(state: next, commands: renewed.commands)
        }
        return renewed
      }
      if same && state.status == .error && state.problem == .media && !streamDown {
        return Transition(state: read, commands: [])
      }
      let covered = streamDown || (same && state.streamDown)
      let generation = state.generation + 1
      let status: PlayerStatus =
        covered
        ? .offAir
        : state.paused
          ? .paused
          : state.status == .reconnecting ? .reconnecting : playingNow ? .switching : .loading
      var next = read
      next.status = status
      next.generation = generation
      next.current = PlayerState.Current(routeId: routeId, sourceVersion: sourceVersion)
      next.attached = true
      next.problem = nil
      next.mediaFailures = same && !covered ? state.mediaFailures : 0
      next.streamDown = covered
      next.downTries = same && covered ? state.downTries : 0
      next.paused = covered ? false : state.paused
      next.credentials = credentials
      if let session = read.session, session.stale {
        var waiting = next
        waiting.attached = false
        waiting.credentials = nil
        if state.status == .error {
          waiting.status = .error
          waiting.problem = state.problem
        }
        return Transition(state: waiting, commands: state.attached ? [.release] : [])
      }
      return Transition(
        state: next,
        commands: [
          .attach(
            source: source, credentials: credentials, generation: generation,
            autoplay: covered || !state.paused)
        ])
    }
  }

  static func refused(_ state: PlayerState, _ problem: Problem, _ now: Double, _ random: Double)
    -> Transition
  {
    let released = releasing(state)
    var next = released.state
    next.status = .denied
    next.problem = problem
    next.fetching = false
    next.configFailures = 0
    next.paused = false
    next.choice = nil
    next.session = nil
    next.opening = nil
    next.sessionFailures = 0
    next.authRetries = 0
    return Transition(
      state: next,
      commands: released.commands + [.checkAt(at: now + intervalOf(state) * (0.75 + random / 2))])
  }

  static func ask(_ state: PlayerState) -> Transition {
    if state.fetching { return Transition(state: state, commands: []) }
    var next = state
    next.fetching = true
    return Transition(
      state: next, commands: [.fetchConfig(etag: state.config?.etag, timeout: CONFIG_TIMEOUT_MS)])
  }

  public static func reduce(_ state: PlayerState, _ event: PlayerEvent) -> Transition {
    if state.status == .disposed { return Transition(state: state, commands: []) }
    switch event {
    case .start, .checkDue:
      return ask(state)

    case .resumed:
      // A source that ran out of retries waits for the viewer, unless the viewer comes back or the
      // network does: then it's tried again, with its retries afresh, once the config is read
      // again. Not as "Try again" does, which is the viewer's play: the viewer's pause holds, and
      // so does their pick while the config still offers it.
      guard state.status == .error && state.problem == .media else { return ask(state) }
      var next = state
      next.status = .reconnecting
      next.problem = nil
      next.configFailures = 0
      next.mediaFailures = 0
      return ask(next)

    case .configLoaded(let config, let etag, let now, let random):
      return settle(state, config, etag, now, random)

    case .configUnchanged(let now, let random):
      guard let config = state.config else {
        return reduce(state, .configFailed(now: now, random: random))
      }
      return settle(state, config.value, config.etag, now, random)

    case .configRefused(let reason, let now, let random):
      return refused(state, reason == .disabled ? .disabled : .forbidden, now, random)

    case .sessionOpened(let session, let now, let random):
      guard let forNow = state.opening, let config = state.config else {
        return Transition(state: state, commands: [])
      }
      var opened = state
      opened.session = PlayerState.Session(value: session, forNow: forNow, stale: false)
      opened.opening = nil
      opened.sessionFailures = 0
      opened.authRetries = 0
      let followed = follow(opened, config.value)
      guard let renewal = session.renewal else { return followed }
      let renewAfter = parseInstant(renewal.renewAfter) ?? .nan
      let expiresAt = parseInstant(renewal.expiresAt) ?? .nan
      let spread = min(RENEW_SPREAD_MS, (expiresAt - renewAfter) / 4)
      // `Math.max(0, NaN)` is NaN in JavaScript; the guards never let one through.
      let at = max(now, renewAfter + max(0, spread) * random)
      return Transition(state: followed.state, commands: followed.commands + [.renewAt(at: at)])

    case .sessionRefused(let reason, let now, let random):
      if state.opening == nil { return Transition(state: state, commands: []) }
      // No grant from the host for a session it still holds: the customer's backend may be down
      // for a moment, which the player can't tell from a refusal. Until that session expires, what
      // plays carries on and it asks again, as after a failed request; then no grant denies.
      if reason == .noGrant, let held = state.session, !held.stale, !expired(held, now) {
        var marked = state
        marked.session = PlayerState.Session(
          value: held.value, forNow: held.forNow, stale: false, noGrant: true)
        return sessionFailed(marked, now, random)
      }
      var asked = state
      asked.opening = nil
      let retryable =
        reason == .unauthenticated || reason == .expired || reason == .replayed
        || (reason == .forbidden && state.session != nil)
      if retryable && state.authRetries == 0, let config = state.config {
        var retried = asked
        retried.session = staled(asked.session)
        retried.authRetries = 1
        return opening(retried, config.value)
      }
      let problem: Problem =
        reason == .forbidden ? .forbidden : reason == .disabled ? .disabled : .protected
      return refused(asked, problem, now, random)

    case .sessionFailed(let now, let random):
      if state.opening == nil { return Transition(state: state, commands: []) }
      return sessionFailed(state, now, random)

    case .renewDue(let now):
      guard let session = state.session, let config = state.config, state.status != .denied else {
        return Transition(state: state, commands: [])
      }
      // No grant came for its renewal before it expired: the viewer stops here, as for a refusal,
      // even with a request still on its way. The timer gives no randomness; the viewers'
      // expiries are already spread by their renewals' timers.
      if session.noGrant && expired(session, now) {
        var asked = state
        asked.opening = nil
        return refused(asked, .protected, now, 0.5)
      }
      var next = state
      if expired(session, now) { next.session = staled(session) }
      let asked = opening(next, config.value)
      // Asking again for a grant, the player wakes at the session's expiry too.
      guard session.noGrant, let deadline = expiry(session) else { return asked }
      return Transition(state: asked.state, commands: asked.commands + [.renewAt(at: deadline)])

    case .configFailed(let now, let random):
      let configFailures = state.configFailures + 1
      let stuck =
        !state.attached && WAITING.contains(state.status) && configFailures >= MAX_CONFIG_FAILURES
      var next = state
      next.fetching = false
      next.configFailures = configFailures
      if stuck {
        next.status = .error
        next.problem = .config
      }
      return Transition(
        state: next, commands: [.checkAt(at: backoff(state, configFailures, now, random))])

    case .mediaPlaying(let generation):
      if generation != state.generation || !state.attached {
        return Transition(state: state, commands: [])
      }
      var next = state
      next.status = .playing
      next.paused = false
      next.mediaFailures = 0
      next.problem = nil
      next.streamDown = false
      next.downTries = 0
      return Transition(state: next, commands: [])

    case .mediaPaused(let generation):
      if generation != state.generation || !state.attached {
        return Transition(state: state, commands: [])
      }
      var next = state
      next.status = state.streamDown ? .offAir : .paused
      next.paused = true
      return Transition(state: next, commands: [])

    case .mediaOffline(let generation, let now, let random):
      if generation != state.generation || !state.attached {
        return Transition(state: state, commands: [])
      }
      return goingDown(state, now, random)

    case .mediaFailed(let generation, let now, let random):
      if generation != state.generation || !state.attached {
        return Transition(state: state, commands: [])
      }
      if state.streamDown { return goingDown(state, now, random) }
      let mediaFailures = state.mediaFailures + 1
      let goesStale = state.session != nil && !state.session!.stale && expired(state.session!, now)
      var released = state
      released.generation = state.generation + 1
      released.attached = false
      released.mediaFailures = mediaFailures
      released.session = goesStale ? staled(state.session) : state.session
      if mediaFailures >= MAX_MEDIA_FAILURES {
        released.status = .error
        released.problem = .media
        return Transition(state: released, commands: [.release])
      }
      let retryAt = backoff(state, mediaFailures, now, random)
      released.status = .reconnecting
      var commands: [PlayerCommand] = [.release, .checkAt(at: retryAt)]
      if goesStale && state.opening == nil { commands.append(.renewAt(at: retryAt)) }
      return Transition(state: released, commands: commands)

    case .choose(let latency):
      guard let config = state.config, let offer = offerFor(state) else {
        return Transition(state: state, commands: [])
      }
      let current = holds(state.choice, offer) ? state.choice : nil
      let choice: PlayerState.Choice? =
        latency == offer.alternative.latency
        ? PlayerState.Choice(
          latency: offer.alternative.latency, routeId: offer.alternative.routeId,
          server: .init(latency: offer.server.latency, routeId: offer.server.routeId))
        : nil
      if (choice == nil) == (current == nil) { return Transition(state: state, commands: []) }
      var next = state
      next.choice = choice
      return follow(next, config.value)

    case .channelChanged:
      let released = releasing(state)
      var fresh = initialState
      fresh.status = .switching
      fresh.generation = released.state.generation
      let asked = ask(fresh)
      return Transition(state: asked.state, commands: released.commands + asked.commands)

    case .retry:
      if state.status != .error { return Transition(state: state, commands: []) }
      let released = releasing(state)
      var fresh = released.state
      fresh.status = .idle
      fresh.current = nil
      fresh.problem = nil
      fresh.configFailures = 0
      fresh.mediaFailures = 0
      fresh.paused = false
      fresh.streamDown = false
      fresh.downTries = 0
      fresh.choice = nil
      fresh.session = nil
      fresh.opening = nil
      fresh.sessionFailures = 0
      fresh.authRetries = 0
      let asked = ask(fresh)
      return Transition(state: asked.state, commands: released.commands + asked.commands)

    case .dispose:
      var next = state
      next.status = .disposed
      next.generation = state.generation + 1
      next.current = nil
      next.attached = false
      next.choice = nil
      next.session = nil
      next.opening = nil
      next.credentials = nil
      return Transition(state: next, commands: [.dispose])
    }
  }
}
