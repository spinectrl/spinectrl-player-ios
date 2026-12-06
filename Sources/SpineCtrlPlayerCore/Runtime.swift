import Foundation

/// What the shell asks of the playback SDK (spec §2, "Playback adapter"), as
/// `packages/player-core/src/adapter.ts`. One adapter owns one player from creation to disposal.
@MainActor
public protocol PlaybackAdapter: AnyObject {
  /// Plays `source` in place of whatever played, its requests carrying `credentials`.
  func attach(
    source: PlaybackSource, generation: Int, autoplay: Bool, credentials: RouteCredentials?)
  /// The attached source's requests carry `credentials` from now on, without reloading it.
  func updateCredentials(_ credentials: RouteCredentials)
  /// Stops media: no more requests for the source, and nothing buffered keeps playing.
  func release()
  /// Releases media and the player, its listeners and its views.
  func dispose()
}

/// What the adapter reports about the source of `generation`.
public enum AdapterEvent: Equatable, Sendable {
  case playing(generation: Int)
  case paused(generation: Int)
  case failed(generation: Int)
  case offline(generation: Int)
}

extension AdapterEvent {
  /// What OptiView Live's `distributionoffline` tells the reducer, a port of
  /// `packages/player-dolby/src/offline.ts`. OptiView Live fires it when Dolby says the
  /// distribution serves nothing, and also when it can't reach Dolby at all. While the device is
  /// offline it can only be the second: the viewer's own connection, which the reducer retries as
  /// a failure ("Reconnecting", then "Can't reach the stream"), never Dolby's word that the stream
  /// is down, which would show the off-air cover.
  public static func distributionOffline(deviceOnline: Bool, generation: Int) -> AdapterEvent {
    deviceOnline ? .offline(generation: generation) : .failed(generation: generation)
  }
}

/// What the loop needs from the device, so a test can stand in for it.
@MainActor
public struct Platform {
  /// The device's time, in epoch milliseconds.
  public var now: () -> Double
  /// In [0, 1).
  public var random: () -> Double
  /// Calls `fire` after `delay` milliseconds, and answers a way to cancel it.
  public var setTimer: (_ delay: Double, _ fire: @escaping @MainActor () -> Void) -> @MainActor () -> Void

  public init(
    now: @escaping () -> Double, random: @escaping () -> Double,
    setTimer: @escaping (Double, @escaping @MainActor () -> Void) -> @MainActor () -> Void
  ) {
    self.now = now
    self.random = random
    self.setTimer = setTimer
  }

  /// The device's clock, its random numbers, and timers on the main actor.
  public static var live: Platform {
    Platform(
      now: { Date().timeIntervalSince1970 * 1_000 },
      random: { Double.random(in: 0..<1) },
      setTimer: { delay, fire in
        let task = Task { @MainActor in
          try? await Task.sleep(nanoseconds: Platform.nanoseconds(delay))
          // Cancelled on the main actor before this ran: it never fires.
          guard !Task.isCancelled else { return }
          fire()
        }
        return { task.cancel() }
      })
  }
}

/// The shell's loop, a port of `packages/player-sdk/src/runtime.ts`: it feeds events to the reducer
/// and runs the commands it answers with. Decisions stay in the reducer; this only does what it says.
@MainActor
public final class Runtime {
  public typealias ConfigReader = @MainActor (_ etag: String?, _ timeout: Double) async -> ConfigResult
  /// Opens or renews a session, calling `granted` once it has the app's grant.
  public typealias SessionOpener = @MainActor (
    _ request: SessionRequest, _ timeout: Double, _ granted: @escaping @MainActor () -> Void
  ) async -> SessionResult

  public private(set) var state = Reducer.initialState

  private let readConfig: ConfigReader
  private let openSession: SessionOpener
  private let adapter: PlaybackAdapter
  private let platform: Platform
  private let render: @MainActor (PlayerState) -> Void

  /// The server's clock less the device's, from the server's last answer.
  private var offset: Double = 0
  private var cancelTimer: (@MainActor () -> Void)?
  private var cancelRenewal: (@MainActor () -> Void)?
  private var abandonRequest: (@MainActor () -> Void)?
  private var abandonSession: (@MainActor () -> Void)?
  private var queue: [PlayerEvent] = []
  private var handling = false

  public init(
    readConfig: @escaping ConfigReader, openSession: @escaping SessionOpener,
    adapter: PlaybackAdapter, platform: Platform, render: @escaping @MainActor (PlayerState) -> Void
  ) {
    self.readConfig = readConfig
    self.openSession = openSession
    self.adapter = adapter
    self.platform = platform
    self.render = render
  }

  /// The server's time, as the device reckons it.
  public var serverNow: Double { platform.now() + offset }

  public func dispatch(_ event: PlayerEvent) {
    queue.append(event)
    if handling { return }
    handling = true
    let before = state
    defer { handling = false }
    while !queue.isEmpty {
      let next = queue.removeFirst()
      let transition = Reducer.reduce(state, next)
      state = transition.state
      transition.commands.forEach(run)
    }
    handling = false
    if state != before { render(state) }
  }

  /// Hands an adapter's report to the reducer.
  public func onAdapterEvent(_ event: AdapterEvent) {
    switch event {
    case .playing(let generation): dispatch(.mediaPlaying(generation: generation))
    case .paused(let generation): dispatch(.mediaPaused(generation: generation))
    case .failed(let generation):
      dispatch(.mediaFailed(generation: generation, now: serverNow, random: platform.random()))
    case .offline(let generation):
      dispatch(.mediaOffline(generation: generation, now: serverNow, random: platform.random()))
    }
  }

  private func run(_ command: PlayerCommand) {
    switch command {
    case .fetchConfig(let etag, let timeout):
      // Settled once: by its answer, or as failed when its time runs out. An answer after that, or
      // after disposal, counts for nothing.
      abandonRequest?()
      var settled = false
      var cancelDeadline: (@MainActor () -> Void)?
      var task: Task<Void, Never>?
      let settle: @MainActor (ConfigResult) -> Void = { [weak self] result in
        guard let self, !settled else { return }
        settled = true
        cancelDeadline?()
        self.abandonRequest = nil
        self.dispatch(self.eventOf(result))
      }
      cancelDeadline = platform.setTimer(timeout) {
        task?.cancel()
        settle(.failed)
      }
      abandonRequest = {
        settled = true
        cancelDeadline?()
        task?.cancel()
      }
      let read = readConfig
      task = Task { @MainActor in
        let result = await read(etag, timeout)
        settle(result)
      }

    case .openSession(let channelId, let channel, let renew, let grant, let timeout):
      abandonSession?()
      var settled = false
      var cancelDeadline: (@MainActor () -> Void)?
      var task: Task<Void, Never>?
      let settle: @MainActor (SessionResult) -> Void = { [weak self] result in
        guard let self, !settled else { return }
        settled = true
        cancelDeadline?()
        self.abandonSession = nil
        self.dispatch(self.sessionEventOf(result))
      }
      // A deadline that runs out while the app still owes its grant is no grant, as a provider
      // that never answers is: a session it plays on then stops at its expiry. Once the grant is
      // in hand, it's a failed request.
      var owesGrant = grant
      cancelDeadline = platform.setTimer(timeout) {
        task?.cancel()
        settle(owesGrant ? .refused(reason: .noGrant) : .failed)
      }
      abandonSession = {
        settled = true
        cancelDeadline?()
        task?.cancel()
      }
      let open = openSession
      let request = SessionRequest(channelId: channelId, channel: channel, renew: renew, grant: grant)
      task = Task { @MainActor in
        let result = await open(request, timeout) { owesGrant = false }
        settle(result)
      }

    case .checkAt(let at):
      cancelTimer?()
      cancelTimer = platform.setTimer(max(0, at - serverNow)) { [weak self] in
        self?.cancelTimer = nil
        self?.dispatch(.checkDue)
      }

    case .renewAt(let at):
      cancelRenewal?()
      cancelRenewal = platform.setTimer(max(0, at - serverNow)) { [weak self] in
        guard let self else { return }
        self.cancelRenewal = nil
        self.dispatch(.renewDue(now: self.serverNow))
      }

    case .attach(let source, let credentials, let generation, let autoplay):
      adapter.attach(
        source: source, generation: generation, autoplay: autoplay, credentials: credentials)

    case .credentials(let credentials, _):
      adapter.updateCredentials(credentials)

    case .release:
      adapter.release()

    case .dispose:
      cancelTimer?()
      cancelTimer = nil
      cancelRenewal?()
      cancelRenewal = nil
      abandonRequest?()
      abandonRequest = nil
      abandonSession?()
      abandonSession = nil
      adapter.dispose()
    }
  }

  private func eventOf(_ result: ConfigResult) -> PlayerEvent {
    switch result {
    case .loaded(_, _, let serverNow?), .unchanged(let serverNow?), .refused(_, let serverNow?):
      offset = serverNow - platform.now()
    default: break
    }
    let now = serverNow
    let random = platform.random()
    switch result {
    case .loaded(let config, let etag, _):
      return .configLoaded(config: config, etag: etag, now: now, random: random)
    case .unchanged: return .configUnchanged(now: now, random: random)
    case .refused(let reason, _): return .configRefused(reason: reason, now: now, random: random)
    case .failed: return .configFailed(now: now, random: random)
    }
  }

  private func sessionEventOf(_ result: SessionResult) -> PlayerEvent {
    if case .opened(_, let serverNow?) = result { offset = serverNow - platform.now() }
    let now = serverNow
    let random = platform.random()
    switch result {
    case .opened(let session, _): return .sessionOpened(session: session, now: now, random: random)
    case .refused(let reason): return .sessionRefused(reason: reason, now: now, random: random)
    case .failed: return .sessionFailed(now: now, random: random)
    }
  }
}
