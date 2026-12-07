#if os(iOS)
  import AVFoundation
  import AVKit
  import Foundation
  import OSLog
  import THEOplayerSDK
  import THEOplayerTHEOliveIntegration
  import UIKit
  #if canImport(SpineCtrlPlayerCore)
    import SpineCtrlPlayerCore
  #endif

  /// The playback adapter for the Dolby OptiView Player, THEOplayer iOS, a port of
  /// `packages/player-dolby/src/index.ts`. It plays the three route types: Dolby HESP as an
  /// OptiView Live source, and Dolby and third-party HLS as HLS. It owns its player from creation
  /// to disposal, and the engine that runs it.
  @MainActor
  final class DolbyAdapter: PlaybackAdapter {
    /// OptiView Live's discovery for distributions made with its V2 API, as ours are.
    static let discoveryUrl = "https://discovery.theo.live/v2/distributions/"

    static let log = Logger(subsystem: "com.spinectrl.player", category: "adapter")

    struct Callbacks {
      var onEvent: @MainActor (AdapterEvent) -> Void
      var onMuted: @MainActor (Bool) -> Void
      var onPictureInPicture: @MainActor (Bool) -> Void
      /// THEOplayer's error, by its code and category, never its message's URLs, for the panel; nil
      /// once a load starts or the source plays again, as the web panel reads THEOplayer's own.
      var onError: @MainActor (String?) -> Void
      /// Whether the device has a network connection, as far as it knows.
      var isOnline: @MainActor () -> Bool = { true }
    }

    let player: THEOplayer?
    let engine: Engine?
    private let license: String?
    private let callbacks: Callbacks
    /// The current load's playlist interceptor, or nil with nothing loaded.
    private var interceptor: PlaylistInterceptor?
    private let backgroundAudio = BackgroundAudio()
    private let pictureInPicture = PictureInPictureWatcher()
    private var listeners: [() -> Void] = []

    private var generation = 0 { didSet { stamp.set(generation, gate) } }
    /// Each `player.source` assignment, a reload of the engine's included, starts a new load; a
    /// release ends it. THEOplayer's reports count only for the load they belong to (`LoadGate`).
    private var gate = LoadGate() { didSet { stamp.set(generation, gate) } }
    private var load: Int { gate.load }
    /// The generation and load gate, readable on THEOplayer's queues, so an event is stamped when
    /// it arrives rather than when the main actor gets to it.
    private let stamp = Stamp()
    private struct Current {
      let source: PlaybackSource
      var credentials: RouteCredentials?
      let autoplay: Bool
      /// Attached while the data saver had the player suspended, so never loaded yet.
      var whileSuspended: Bool
    }
    private var current: Current?
    private var suspended = false
    /// The player is meant to play: started by itself, or by the play command, and not paused by
    /// the pause command since.
    private var intentPlaying = false
    /// The system paused it while the app wasn't active, as iOS does to a silent player in the
    /// background: not the viewer's pause, so it isn't reported, and it plays again on return.
    private var pausedBySystem = false
    /// An audio interruption (a call, Siri, an alarm) began while it was meant to play: when it
    /// ends, it may play again (`AudioInterruption.ended`).
    private var pausedByInterruption = false
    /// Which source Dolby said is offline: THEOplayer may follow with an error for it.
    private var offlineGeneration: Int?
    private var disposed = false

    /// Makes THEOplayer in `container`. Without a licence nothing plays: each attach reports a
    /// failure, as the web adapter does.
    init(container: UIView, license: String?, settings: PlayerSettings, callbacks: Callbacks) {
      self.license = license
      self.callbacks = callbacks
      guard let license, !license.isEmpty else {
        player = nil
        engine = nil
        return
      }
      let builder = THEOplayerConfigurationBuilder()
      builder.license = license
      let pip = PiPConfigurationBuilder()
      pip.nativePictureInPicture = true
      pip.retainPresentationModeOnSourceChange = true
      builder.pip = pip.build()
      builder.setTHEOliveConfiguration(
        THEOliveConfiguration(externalSessionId: nil, discoveryUrl: Self.discoveryUrl))
      let player = THEOplayer(configuration: builder.build())
      if player.theoLive == nil {
        player.addIntegration(
          THEOliveIntegrationFactory.createIntegration(
            with: THEOliveConfiguration(externalSessionId: nil, discoveryUrl: Self.discoveryUrl)))
      }
      self.player = player
      player.frame = container.bounds
      player.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      player.addAsSubview(of: container)
      // Muted, so it starts by itself, as on the web (spec §3, "Playback controls").
      player.muted = true
      // Casting isn't supported yet: a receiver makes its own requests, without our credentials.
      player.allowsExternalPlayback = false
      player.preventsDisplaySleepDuringVideoPlayback = true
      // Whether this player's picture-in-picture window can open, as AVKit tells THEOplayer.
      player.pip?.nativePictureInPictureDelegate = pictureInPicture
      // Heard in the background, as in a hidden tab, with the app's background-audio capability.
      backgroundAudio.player = player
      player.backgroundPlaybackDelegate = backgroundAudio

      var hooks = Engine.Hooks(reload: {}, suspend: {}, resume: { _ in })
      let engine = Engine(player: player, settings: settings, hooks: hooks)
      self.engine = engine
      hooks.reload = { [weak self] in self?.reloadForEngine() }
      hooks.suspend = { [weak self] in self?.suspendForEngine() }
      hooks.resume = { [weak self] play in self?.resumeForEngine(play) }
      engine.hooks = hooks
      listen(player)
      listenForInterruptions()
    }

    /// AVFoundation pauses the player for an audio interruption, and THEOplayer reports the pause;
    /// neither plays again once it ends, even where the system asks for it.
    private func listenForInterruptions() {
      let observer = NotificationCenter.default.addObserver(
        forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(),
        queue: .main
      ) { [weak self] notification in
        let info = notification.userInfo
        let type = (info?[AVAudioSessionInterruptionTypeKey] as? UInt)
          .flatMap(AVAudioSession.InterruptionType.init)
        let options = AVAudioSession.InterruptionOptions(
          rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        MainActor.assumeIsolatedOrDispatch {
          switch type {
          case .began: self?.interruptionBegan()
          case .ended: self?.interruptionEnded(shouldResume: options.contains(.shouldResume))
          default: break
          }
        }
      }
      listeners.append({ NotificationCenter.default.removeObserver(observer) })
    }

    private func interruptionBegan() {
      if current != nil, intentPlaying { pausedByInterruption = true }
    }

    private func interruptionEnded(shouldResume: Bool) {
      let pausedByIt = pausedByInterruption
      pausedByInterruption = false
      guard let player, current != nil, !disposed else { return }
      switch AudioInterruption.ended(
        pausedByIt: pausedByIt, shouldResume: shouldResume, meantToPlay: intentPlaying,
        heard: !player.muted, seen: engine?.seen ?? true, suspended: suspended)
      {
      case .stay:
        return
      case .play:
        engine?.note("The audio interruption ended → playing again")
        player.play()
      case .reload:
        engine?.resumeAfterInterruption()
      }
    }

    private func listen(_ player: THEOplayer) {
      let stamp = self.stamp
      /// `handler` runs on the main actor with the generation and load the event arrived in, or not
      /// at all for an event from an earlier load, which a reload or a switch has replaced.
      func add<E>(_ type: EventType<E>, _ handler: @escaping @MainActor (E, Stamp.Value) -> Void) {
        let listener = player.addEventListener(type: type) { [weak self] event in
          let arrived = stamp.value
          let created = event.date
          MainActor.assumeIsolatedOrDispatch {
            // The load it arrived in, and made at or after that load began.
            guard let self, self.gate.admits(created: created, arrived: arrived.load) else { return }
            handler(event, arrived)
          }
        }
        listeners.append({ [weak player] in player?.removeEventListener(type: type, listener: listener) })
      }
      add(PlayerEventTypes.PLAYING) { [weak self] _, arrived in
        self?.callbacks.onError(nil)
        self?.pausedBySystem = false
        self?.engine?.playing()
        self?.engine?.playbackChanged()
        self?.emit(.playing, arrived)
      }
      // A source change can pause on the way; only a player left paused is.
      add(PlayerEventTypes.PAUSE) { [weak self] _, arrived in
        guard let self, self.player?.paused == true, self.current != nil else { return }
        self.engine?.playbackChanged()
        if self.intentPlaying && UIApplication.shared.applicationState != .active {
          self.pausedBySystem = true
          return
        }
        self.emit(.paused, arrived)
      }
      add(PlayerEventTypes.WAITING) { [weak self] _, _ in self?.engine?.waitingForData() }
      add(PlayerEventTypes.ERROR) { [weak self] event, arrived in
        guard let self else { return }
        let code = event.errorObject.map { "\($0.code) (\($0.category))" } ?? "unknown"
        Self.log.error("THEOplayer error \(code, privacy: .public)")
        self.engine?.note("THEOplayer error \(code)")
        self.callbacks.onError(code)
        if self.offlineGeneration != arrived.generation { self.emit(.failed, arrived) }
      }
      add(PlayerEventTypes.VOLUME_CHANGE) { [weak self] _, _ in
        guard let self else { return }
        self.callbacks.onMuted(self.player?.muted ?? true)
        self.engine?.audibilityChanged()
      }
      add(PlayerEventTypes.PRESENTATION_MODE_CHANGE) { [weak self] event, _ in
        let active = event.presentationMode == .pictureInPicture
        self?.engine?.setPictureInPicture(active)
        self?.callbacks.onPictureInPicture(active)
      }
      add(PlayerEventTypes.LOADED_META_DATA) { [weak self] _, _ in self?.engine?.applyCaps() }
      if let theoLive = player.theoLive {
        let offline = theoLive.addEventListener(type: THEOliveEventTypes.DISTRIBUTION_OFFLINE) {
          [weak self] event in
          let arrived = stamp.value
          let created = event.date
          let distribution = event.distributionId
          MainActor.assumeIsolatedOrDispatch {
            guard let self, self.gate.admits(created: created, arrived: arrived.load) else { return }
            // Only the distribution attached is down, by Dolby's word.
            guard case .dolbyHesp(_, let attached)? = self.current?.source, attached == distribution
            else { return }
            self.offlineGeneration = arrived.generation
            // Without a connection, it's the viewer's network, not Dolby's word: a failure to retry.
            let event = AdapterEvent.distributionOffline(
              deviceOnline: self.callbacks.isOnline(), generation: arrived.generation)
            if !self.suspended && !self.disposed { self.callbacks.onEvent(event) }
          }
        }
        let fallback = theoLive.addEventListener(type: THEOliveEventTypes.INTENT_TO_FALLBACK) {
          [weak self] event in
          let arrived = stamp.value
          let created = event.date
          MainActor.assumeIsolatedOrDispatch {
            guard let self, self.gate.admits(created: created, arrived: arrived.load) else { return }
            self.engine?.optiViewFellBack()
          }
        }
        let endpoint = theoLive.addEventListener(type: THEOliveEventTypes.ENDPOINT_LOADED) {
          [weak self] event in
          let arrived = stamp.value
          let created = event.date
          let srcType = event.endpoint.srcType
          MainActor.assumeIsolatedOrDispatch {
            guard let self, self.gate.admits(created: created, arrived: arrived.load) else { return }
            self.engine?.setProtocol(srcType)
          }
        }
        listeners.append({
          theoLive.removeEventListener(type: THEOliveEventTypes.DISTRIBUTION_OFFLINE, listener: offline)
          theoLive.removeEventListener(type: THEOliveEventTypes.INTENT_TO_FALLBACK, listener: fallback)
          theoLive.removeEventListener(type: THEOliveEventTypes.ENDPOINT_LOADED, listener: endpoint)
        })
      }
    }

    /// Reports an event about the source of the generation it arrived in.
    private func emit(_ kind: AdapterEvent.Kind, _ arrived: Stamp.Value) {
      if !suspended && !disposed { callbacks.onEvent(kind.event(arrived.generation)) }
    }

    /// What THEOplayer itself sends: a Dolby HESP source's token, and none for any other source,
    /// since Dolby refuses an expired token even where it asks for none.
    private func applyToken() {
      guard let theoLive = player?.theoLive else { return }
      var live = theoLive
      if case .dolbyHesp = current?.source, case .dolbyToken(let token, _)? = current?.credentials {
        live.authToken = token
      } else {
        live.authToken = nil
      }
    }

    private func description(_ source: PlaybackSource, _ credentials: RouteCredentials?)
      -> SourceDescription
    {
      switch source {
      case .dolbyHesp(_, let dolby):
        return SourceDescription(source: TheoLiveSource(src: dolby))
      case .dolbyHls, .thirdPartyHls:
        // THEOplayer iOS has no `liveOffset`: AVFoundation keeps its own offset from live.
        return SourceDescription(
          source: TypedSource(
            src: Credentials.sourceUrlOf(source, credentials), type: "application/x-mpegurl"))
      }
    }

    private func isHesp(_ source: PlaybackSource) -> Bool {
      if case .dolbyHesp = source { return true }
      return false
    }

    /// Assigns the current source to the player: a new load, with an interceptor of its own.
    private func loadCurrent(autoplay: Bool) {
      guard let player, let current else { return }
      let load = gate.begin(at: Date())
      replaceInterceptor(
        PlaylistInterceptor(
          load: load, auth: Credentials.requestAuthOf(current.source, current.credentials),
          onMultivariant: { [weak self] load, variants in
            guard let self, load == self.load else { return }
            self.engine?.multivariant(variants)
          },
          onMedia: { [weak self] load, reading in
            guard let self, load == self.load else { return }
            self.engine?.media(reading)
          },
          onNote: { [weak self] load, note in
            guard let self, load == self.load else { return }
            self.engine?.note(note)
          }))
      player.autoplay = autoplay
      // A new load: the last one's error no longer stands.
      callbacks.onError(nil)
      applyToken()
      player.source = description(current.source, current.credentials)
      if autoplay { player.play() }
    }

    /// The last load's interceptor goes, invalidated, so nothing late of it carries credentials.
    private func replaceInterceptor(_ next: PlaylistInterceptor?) {
      if let last = interceptor {
        last.invalidate()
        player?.network.removeMediaPlaylistInterceptor(last)
      }
      interceptor = next
      if let next { player?.network.addMediaPlaylistInterceptor(next) }
    }

    // MARK: - PlaybackAdapter

    func attach(source: PlaybackSource, generation: Int, autoplay: Bool, credentials: RouteCredentials?)
    {
      self.generation = generation
      guard player != nil else {
        // No licence: nothing would ever play or fail, so the attach fails, visibly.
        Self.log.error("No THEOplayer licence: the app gave none, the config carries none for iOS, and Info.plist has none")
        callbacks.onError("No THEOplayer licence")
        DispatchQueue.main.async { [weak self] in
          guard let self, !self.disposed else { return }
          self.callbacks.onEvent(.failed(generation: generation))
        }
        return
      }
      current = Current(source: source, credentials: credentials, autoplay: autoplay, whileSuspended: suspended)
      intentPlaying = autoplay
      pausedBySystem = false
      pausedByInterruption = false
      offlineGeneration = nil
      // A fresh attach for the engine now, suspended or not: the last route's renditions, pick
      // and history go, and a resume reloads this source with what was learned of it since.
      engine?.attachedSource(hesp: isHesp(source), again: false)
      if suspended {
        // Nothing of the last source loads again, or counts.
        gate.end(at: Date())
        replaceInterceptor(nil)
      } else {
        loadCurrent(autoplay: autoplay)
      }
    }

    func updateCredentials(_ credentials: RouteCredentials) {
      guard var current else { return }
      current.credentials = credentials
      self.current = current
      interceptor?.renew(Credentials.requestAuthOf(current.source, credentials))
      applyToken()
    }

    func release() {
      current = nil
      suspended = false
      gate.end(at: Date())
      replaceInterceptor(nil)
      applyToken()
      engine?.released()
      player?.source = nil
      player?.stop()
    }

    func dispose() {
      guard !disposed else { return }
      disposed = true
      exitPictureInPicture()
      current = nil
      engine?.dispose()
      listeners.forEach { $0() }
      listeners = []
      gate.end(at: Date())
      replaceInterceptor(nil)
      guard let player else { return }
      player.pip?.nativePictureInPictureDelegate = nil
      player.backgroundPlaybackDelegate = nil
      player.source = nil
      player.stop()
      // THEOplayer 11 iOS destroys itself when its last reference goes; its view goes with ours.
    }

    // MARK: - The engine's requests: it keeps the reducer's generation

    /// The watchdog's reload of the same source: its history stays, so rebuilds back off.
    private func reloadForEngine() {
      guard let current, !suspended else { return }
      engine?.attachedSource(hesp: isHesp(current.source), again: true)
      loadCurrent(autoplay: true)
    }

    private func suspendForEngine() {
      guard current != nil, !suspended else { return }
      suspended = true
      gate.end(at: Date())
      replaceInterceptor(nil)
      player?.source = nil
      player?.stop()
    }

    private func resumeForEngine(_ play: Bool) {
      guard suspended else { return }
      suspended = false
      guard let current else { return }
      // The same source as attached: what the engine learned of it since its attach stays. It
      // plays as it was left, unless only the system paused it; one attached meanwhile starts as
      // the reducer said.
      pausedBySystem = false
      engine?.attachedSource(hesp: isHesp(current.source), again: true)
      loadCurrent(autoplay: current.whileSuspended ? current.autoplay : (play || intentPlaying))
      self.current?.whileSuspended = false
    }

    // MARK: - The app's commands, as the controls would

    var isAttached: Bool { current != nil }

    func play() {
      guard current != nil, let player else { return }
      intentPlaying = true
      engine?.beforePlay()
      player.play()
    }

    func pause() {
      guard current != nil, let player, engine?.shouldPause() ?? true else { return }
      intentPlaying = false
      engine?.viewerPausedNow()
      player.pause()
    }

    /// The app is active again: a player only the system paused plays on.
    func becameActive() {
      guard pausedBySystem else { return }
      pausedBySystem = false
      if !suspended, current != nil, intentPlaying { player?.play() }
    }

    func mute() { player?.muted = true }
    func unmute() { player?.muted = false }
    var muted: Bool { player?.muted ?? true }

    /// Whether the app declares the background-audio capability, without which the system
    /// window can't keep playing.
    static var hasBackgroundAudio: Bool {
      (Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?.contains("audio") == true
    }

    /// Asks for the system's window. True only where this player can open one: the device has
    /// them, the app can play in the background, something is attached with a picture, and AVKit
    /// hasn't said this player's window isn't possible. Where AVKit says it became possible, that
    /// decides; THEOplayer passes it on through its PiP delegate.
    func requestPictureInPicture() -> Bool {
      let supported = AVPictureInPictureController.isPictureInPictureSupported()
      let possible = pictureInPicture.possible
      Self.log.info("PiP asked: attached \(self.current != nil), readyState \(self.player?.readyState.rawValue ?? -1), supported \(supported), possible \(possible.map(String.init) ?? "unknown"), background audio \(Self.hasBackgroundAudio)")
      guard let player, player.pip != nil, current != nil, supported, Self.hasBackgroundAudio,
        player.readyState.rawValue >= ReadyState.HAVE_METADATA.rawValue, possible != false
      else { return false }
      player.presentationMode = .pictureInPicture
      return true
    }

    func exitPictureInPicture() {
      if player?.presentationMode == .pictureInPicture { player?.presentationMode = .inline }
    }

    var inPictureInPicture: Bool { player?.presentationMode == .pictureInPicture }
  }

  /// A generation and a load, read and written under a lock.
  final class Stamp: @unchecked Sendable {
    struct Value: Equatable {
      let generation: Int
      let load: Int
    }
    private let lock = NSLock()
    private var current = Value(generation: 0, load: 0)
    var value: Value { lock.withLock { current } }
    func set(_ generation: Int, _ gate: LoadGate) {
      lock.withLock { current = Value(generation: generation, load: gate.load) }
    }
  }

  /// What AVKit says of this player's picture-in-picture window, through THEOplayer's delegate:
  /// nil until it says anything.
  final class PictureInPictureWatcher: NSObject, AVPictureInPictureControllerDelegateExtended {
    private let lock = NSLock()
    private var current: Bool?
    var possible: Bool? { lock.withLock { current } }
    func pictureInPictureDidBecomePossible() { lock.withLock { current = true } }
    func pictureInPictureDidBecomeNotPossible() { lock.withLock { current = false } }
  }

  /// Sound plays on in the background while it's on: the data saver drops to the lowest rendition.
  final class BackgroundAudio: BackgroundPlaybackDelegate {
    weak var player: THEOplayer?
    func shouldContinueAudioPlaybackInBackground() -> Bool { !(player?.muted ?? true) }
  }

  extension AdapterEvent {
    enum Kind {
      case playing, paused, failed
      func event(_ generation: Int) -> AdapterEvent {
        switch self {
        case .playing: return .playing(generation: generation)
        case .paused: return .paused(generation: generation)
        case .failed: return .failed(generation: generation)
        }
      }
    }
  }

  extension MainActor {
    /// Runs `body` now when already on the main thread, as THEOplayer's events are, else on main.
    static func assumeIsolatedOrDispatch(_ body: @escaping @MainActor () -> Void) {
      if Thread.isMainThread {
        MainActor.assumeIsolated(body)
      } else {
        DispatchQueue.main.async { MainActor.assumeIsolated(body) }
      }
    }
  }
#endif
