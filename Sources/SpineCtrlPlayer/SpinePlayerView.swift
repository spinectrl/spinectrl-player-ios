#if os(iOS)
  import Combine
  import Network
  import UIKit
  #if canImport(SpineCtrlPlayerCore)
    import SpineCtrlPlayerCore
  #endif

  /// Spine's player, as a `UIView`: a port of `packages/player-sdk/src/mount.ts`. It runs the
  /// reducer, the Dolby adapter on THEOplayer iOS with its engine, the overlay, the controls and,
  /// when asked, the debug panel. Every platform names the same options, state and commands
  /// (mobile/README.md).
  ///
  /// ```swift
  /// let player = SpinePlayerView()
  /// player.onState = { state in print(state.status) }
  /// player.start(options: SpinePlayerOptions(host: "https://player.spinectrl.com", embedId: "emb_…"))
  /// ```
  ///
  /// Picture-in-picture, and sound while the app is in the background, need the app's
  /// background-audio capability (`UIBackgroundModes` with `audio`).
  @MainActor
  public final class SpinePlayerView: UIView {
    /// What the app may know of the player: the spec's states, never a URL or a token.
    public private(set) var state: PlayerStateInfo = .initial
    /// Called on every change of `state`.
    public var onState: ((PlayerStateInfo) -> Void)?
    private let subject = CurrentValueSubject<PlayerStateInfo, Never>(.initial)
    /// `state`, as it changes.
    public var statePublisher: AnyPublisher<PlayerStateInfo, Never> { subject.eraseToAnyPublisher() }

    /// Where the player's requests to the playback API go. Replaceable for tests.
    var transport: HTTPTransport = PlaybackAPI.urlSessionTransport

    private let content = UIView()
    private let videoContainer = UIView()
    private let overlay = OverlayView()
    private let controls = ControlsView()
    private var debugPanel: DebugPanelView?

    private var options: SpinePlayerOptions?
    private var embedId = ""
    private var language: Language = .en
    /// The channel the player asks for: the app's, then a pick in the selector or `setChannel`.
    private var channel: String?
    private var runtime: Runtime?
    private var adapter: DolbyAdapter?
    private var settings: PlayerSettings?
    private var latest: PlayerState?
    private var configReadAt: Double?
    /// The channels the last config listed, kept while switching channel with no config held.
    private var listed: [PlayerChannel] = []
    private var choices: RouteChoices?
    /// The viewer's own pick is on its way through the reducer: the choice it ends isn't the server's.
    private var choosing = false
    /// Whether the engine last heard the player was unseen.
    private var lastHidden: Bool?
    private var covered = false
    private var lastError: String?
    private var started = false
    private var disposed = false
    private var observers: [NSObjectProtocol] = []
    private var pathMonitor: NWPathMonitor?
    /// What the device's network path last said: online until it says otherwise.
    private var deviceOnline = true
    private var engineTimer: Timer?
    private var fullscreenController: FullscreenController?
    /// The other route's renditions, by route and source version, read from its playlist.
    private var otherRenditions: [String: [Int]] = [:]
    private var reading: Set<String> = []
    /// The read of the other route's playlist on its way, cancelled on release and disposal.
    private var choiceRead: Task<Void, Never>?
    /// A route's renditions THEOplayer listed while it played, by source, for the menu once the
    /// viewer leaves it: a HESP route has no playlist to read. The last few sources.
    private var remembered: [(source: String, heights: [Int])] = []
    /// State changes waiting to reach `onState` and the publisher, in order, one at a time.
    private var deliveries: [PlayerStateInfo] = []
    private var delivering = false

    public override init(frame: CGRect) {
      super.init(frame: frame)
      setUp()
    }

    public required init?(coder: NSCoder) {
      super.init(coder: coder)
      setUp()
    }

    private func setUp() {
      backgroundColor = .black
      clipsToBounds = true
      for view in [content, videoContainer, overlay, controls] {
        view.translatesAutoresizingMaskIntoConstraints = false
      }
      addSubview(content)
      pin(content, to: self)
      videoContainer.backgroundColor = .black
      content.addSubview(videoContainer)
      pin(videoContainer, to: content)
      content.addSubview(controls)
      pin(controls, to: content)
      content.addSubview(overlay)
      pin(overlay, to: content)
      controls.coverChannelButton.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(controls.coverChannelButton)
      NSLayoutConstraint.activate([
        controls.coverChannelButton.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
        controls.coverChannelButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
      ])
      overlay.onRetry = { [weak self] in self?.runtime?.dispatch(.retry) }
      let tap = UITapGestureRecognizer(target: self, action: #selector(toggleControls))
      tap.cancelsTouchesInView = false
      videoContainer.addGestureRecognizer(tap)
      controls.actions = ControlsView.Actions(
        play: { [weak self] in self?.play() },
        pause: { [weak self] in self?.pause() },
        mute: { [weak self] in self?.mute() },
        unmute: { [weak self] in self?.unmute() },
        jumpToLive: { [weak self] in self?.adapter?.engine?.jumpToLive() },
        fullscreen: { [weak self] in self?.toggleFullscreen() },
        debug: { [weak self] in
          guard let panel = self?.debugPanel else { return }
          panel.isHidden.toggle()
          self?.refreshEngineViews()
        },
        channel: { [weak self] id in self?.setChannel(id) },
        quality: { [weak self] pick in self?.pickQuality(pick) },
        prepareChoice: { [weak self] in self?.prepareChoice() })
    }

    private func pin(_ view: UIView, to parent: UIView) {
      NSLayoutConstraint.activate([
        view.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
        view.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
        view.topAnchor.constraint(equalTo: parent.topAnchor),
        view.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
      ])
    }

    // MARK: - Starting

    /// The package a Spine bridge over this view integrates, which its players' session requests
    /// name for telemetry rather than this library: set before `start`, and kept for the player's
    /// life. Apps leave it, so their players name this library, even beside a bridge's.
    @_spi(SpineBridge) public var bridgePackage: String?

    /// Starts the player, once: it asks for the config, then plays what it says. On a
    /// customer-grants site, `getGrant` returns each viewer's grant from the app's backend, at the
    /// start and every few minutes after, or nil where it has none; without it, such a site shows
    /// that the stream is protected.
    public func start(options: SpinePlayerOptions, getGrant: GrantProvider? = nil) {
      guard !started, !disposed else { return }
      started = true
      self.options = options
      embedId = PlaybackAPI.fullEmbedId(options.embedId)
      language = Language.resolve(options.language)
      overlay.language = language
      controls.language = language
      if channel == nil, let asked = options.channel, !asked.isEmpty { channel = asked }
      let host = options.host
      let embedId = embedId
      let transport = transport
      // Which player asks, for telemetry: this view's package, fixed for its life, and the device's
      // ID, read off the main thread on the first session, since it may read and write a file.
      let packageName = PlayerClient.packageName(bridge: bridgePackage)
      let runtime = Runtime(
        readConfig: { [weak self] etag, timeout in
          let channel = self?.channel
          return await PlaybackAPI.readConfig(
            host: host, embedId: embedId, channel: channel, etag: etag, timeout: timeout,
            transport: transport)
        },
        openSession: { request, timeout, granted in
          let client = await Task.detached { PlayerClient.current(packageName: packageName) }.value
          // A player disposed meanwhile asks the app for no grant.
          if Task.isCancelled { return .failed }
          return await PlaybackAPI.openSession(
            host: host, embedId: embedId, request: request, timeout: timeout, grants: getGrant,
            transport: transport, client: client, granted: granted)
        },
        adapter: Deferred(view: self), platform: .live,
        render: { [weak self] state in self?.render(state) })
      self.runtime = runtime
      observeLifecycle()
      engineTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
        Task { @MainActor in self?.refreshEngineViews() }
      }
      runtime.dispatch(.start)
    }

    /// What the reducer runs: the adapter once it's made, which the first config makes.
    private final class Deferred: PlaybackAdapter {
      weak var view: SpinePlayerView?
      init(view: SpinePlayerView) { self.view = view }
      func attach(source: PlaybackSource, generation: Int, autoplay: Bool, credentials: RouteCredentials?) {
        view?.adapterNow()?.attach(source: source, generation: generation, autoplay: autoplay, credentials: credentials)
      }
      func updateCredentials(_ credentials: RouteCredentials) { view?.adapter?.updateCredentials(credentials) }
      func release() {
        view?.cancelChoiceRead()
        view?.adapter?.release()
      }
      func dispose() {
        view?.cancelChoiceRead()
        view?.adapter?.dispose()
      }
    }

    /// The adapter, made with the first config: only then are the site's defaults and licence
    /// known. A change of the defaults reaches a viewer when their player next starts.
    private func adapterNow() -> DolbyAdapter? {
      guard !disposed, let options, let config = runtime?.state.config ?? latest?.config else {
        return adapter
      }
      // The app's licence, else iOS's from the config, else the config's, else one the app put in
      // its Info.plist.
      let license = config.value.iosLicense(app: options.license) {
        Bundle.main.object(forInfoDictionaryKey: "THEOplayerLicense") as? String
      }
      if let adapter {
        // One made without a licence never plays: make it again once a config, such as the one a
        // retry reads, carries one.
        if adapter.player != nil || license == nil { return adapter }
        adapter.dispose()
        self.adapter = nil
      }
      let settings = PlayerSettings.resolve(options.embedSettings, config.value.playerDefaults)
      self.settings = settings
      let made = DolbyAdapter(
        container: videoContainer, license: license, settings: settings,
        callbacks: DolbyAdapter.Callbacks(
          onEvent: { [weak self] event in self?.runtime?.onAdapterEvent(event) },
          onMuted: { [weak self] muted in
            guard let self else { return }
            self.notify(muted: muted)
            // The sound button follows at once, alone over the picture or in the bar.
            self.refreshEngineViews()
          },
          onPictureInPicture: { [weak self] active in self?.notify(pictureInPicture: active) },
          onError: { [weak self] error in self?.lastError = error },
          isOnline: { [weak self] in self?.deviceOnline ?? true }))
      adapter = made
      made.engine?.onChange = { [weak self] in self?.refreshEngineViews() }
      lastHidden = nil
      updateVisibility()
      made.engine?.setViewSize(bounds.size, scale: window?.screen.scale ?? UIScreen.main.scale)
      controls.setDebugButton(settings.debug)
      // An adapter made again, once a config carried the licence the first lacked, keeps the panel
      // it already has.
      if !settings.debug {
        debugPanel?.removeFromSuperview()
        debugPanel = nil
      } else if debugPanel == nil {
        let panel = DebugPanelView()
        panel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(panel)
        NSLayoutConstraint.activate([
          panel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
          panel.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
          panel.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, multiplier: 0.9),
          panel.widthAnchor.constraint(equalToConstant: 330).withPriority(.defaultHigh),
          panel.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -56),
          panel.heightAnchor.constraint(equalToConstant: 420).withPriority(.defaultLow),
        ])
        debugPanel = panel
      }
      return made
    }

    // MARK: - Rendering the reducer's state

    private func render(_ state: PlayerState) {
      if state.config != latest?.config { configReadAt = Date().timeIntervalSince1970 * 1000 }
      latest = state
      let before = choices
      choices = Reducer.choicesOf(state)
      // The server ended the viewer's choice, with or without a switch: the pick of quality made
      // with it goes too, even where the route plays on, as the web's chooser does.
      if before?.chosen != nil, choices?.chosen == nil, !choosing {
        if adapter?.engine?.snapshot().picked != nil { adapter?.engine?.pick(nil) }
      }
      // A server from before the selector lists none.
      if let config = state.config { listed = config.value.channels }
      covered = coversControls(state)
      // With the first config, even one that plays nothing yet, as off air.
      _ = adapterNow()
      controls.setCovered(covered)
      overlay.render(state: state)
      refreshEngineViews()
      notify(status: state.status, problem: state.problem)
    }

    private var currentChannel: String? { latest?.config?.value.channelId ?? channel }

    private func refreshEngineViews() {
      guard !disposed else { return }
      updateVisibility()
      let snapshot = adapter?.engine?.snapshot()
      rememberLadder(snapshot)
      controls.setPlayback(
        paused: snapshot.map { !$0.playing } ?? true, muted: adapter?.muted ?? true,
        canPause: settings?.livePause != .off)
      controls.setLive(covered ? nil : snapshot)
      controls.setChannels(
        current: currentChannel, channels: listed, enabled: options?.channelSelector == true,
        covered: covered)
      controls.setQuality(
        renditions: snapshot?.renditions.map(\.height) ?? [], picked: snapshot?.picked,
        playingHeight: (snapshot?.videoHeight ?? 0) > 0 ? snapshot?.videoHeight : nil,
        routes: choiceRoutes(snapshot), chosen: choices?.chosen != nil,
        visible: !covered && snapshot?.attached == true)
      debugPanel?.update(
        diagnostics: diagnostics, snapshot: snapshot, decisions: adapter?.engine?.decisions ?? [],
        error: lastError)
    }

    private func choiceRoutes(_ snapshot: Engine.Snapshot?) -> [ControlsView.ChoiceRoute]? {
      guard let choices else { return nil }
      let playing = choices.chosen ?? choices.server.latency
      return [choices.server, choices.alternative].map { route in
        ControlsView.ChoiceRoute(
          latency: route.latency, alternative: route == choices.alternative,
          playing: route.latency == playing,
          // Its playlist's ladder, else what THEOplayer listed when it played; the caps that
          // bind the route playing bind it too.
          renditions: adapter?.engine?.withinCaps(
            otherRenditions["\(route.routeId) \(route.sourceVersion)"]
              ?? remembered.last { $0.source == Self.sourceKey(route.source) }?.heights ?? []) ?? [])
      }.sorted { $0.latency == .lowLatency && $1.latency != .lowLatency }
    }

    /// A source's identity, for the ladder THEOplayer listed while it played.
    static func sourceKey(_ source: PlaybackSource) -> String {
      switch source {
      case .dolbyHesp(_, let dolby): return "hesp \(dolby)"
      case .dolbyHls(_, _, let url), .thirdPartyHls(let url): return "hls \(url)"
      }
    }

    /// Keeps what THEOplayer lists of the route playing, by its source, the newest last.
    private func rememberLadder(_ snapshot: Engine.Snapshot?) {
      guard let snapshot, snapshot.attached, !snapshot.ladder.isEmpty, let choices else { return }
      let playing = choices.chosen == choices.alternative.latency ? choices.alternative : choices.server
      let key = Self.sourceKey(playing.source)
      let heights = snapshot.ladder.map(\.height)
      if remembered.last?.source == key, remembered.last?.heights == heights { return }
      remembered.removeAll { $0.source == key }
      remembered.append((key, heights))
      if remembered.count > 8 { remembered.removeFirst(remembered.count - 8) }
    }

    func cancelChoiceRead() {
      choiceRead?.cancel()
      choiceRead = nil
      reading = []
    }

    /// What support sees: release, integration, embed, channel, route and source version.
    public var diagnostics: PlayerDiagnostics {
      PlayerDiagnostics.of(
        state: latest, release: spinePlayerRelease, embedId: embedId, channel: channel,
        configReadAt: configReadAt)
    }

    private func notify(status: PlayerStatus? = nil, problem: Problem?? = nil, muted: Bool? = nil, pictureInPicture: Bool? = nil) {
      let nextStatus = status ?? state.status
      let next = PlayerStateInfo(
        status: nextStatus, problem: problem ?? state.problem, muted: muted ?? state.muted,
        // A player gone has no window open, whether or not the system has said so yet.
        pictureInPicture: nextStatus == .disposed ? false : (pictureInPicture ?? state.pictureInPicture))
      guard next != state else { return }
      state = next
      // In order, one change at a time, to the callback and the publisher alike: a callback that
      // changes the state again, or destroys the player, queues its change after this one.
      deliveries.append(next)
      guard !delivering else { return }
      delivering = true
      defer { delivering = false }
      while !deliveries.isEmpty {
        let delivered = deliveries.removeFirst()
        onState?(delivered)
        subject.send(delivered)
        if delivered.status == .disposed {
          // The last state: nothing more is said, and the app's callback isn't kept.
          onState = nil
          subject.send(completion: .finished)
          deliveries.removeAll()
        }
      }
    }

    // MARK: - The quality menu's picks

    private func pickQuality(_ pick: ControlsView.QualityPick) {
      switch pick {
      case .auto:
        adapter?.engine?.pick(nil)
        if choices?.chosen != nil { choose(nil) }
      case .quality(let height):
        adapter?.engine?.pick(height)
      case .route(let latency, let height):
        // The reducer attaches the route's source in this call; the height picked plays on it.
        choose(latency)
        adapter?.engine?.pick(height)
      }
      refreshEngineViews()
    }

    private func choose(_ latency: Latency?) {
      choosing = true
      defer { choosing = false }
      runtime?.dispatch(.choose(latency: latency))
    }

    /// Reads the multivariant playlist of the route that doesn't play, once per source version,
    /// with its own credentials, when the menu is about to open.
    private func prepareChoice() {
      guard let choices else { return }
      let other = choices.chosen == nil ? choices.alternative : choices.server
      let key = "\(other.routeId) \(other.sourceVersion)"
      guard otherRenditions[key] == nil, !reading.contains(key) else { return }
      if case .dolbyHesp = other.source { return }
      guard let url = URL(string: Credentials.sourceUrlOf(other.source, other.credentials)) else { return }
      reading.insert(key)
      var request = URLRequest(url: url, timeoutInterval: 5)
      if let auth = Credentials.requestAuthOf(other.source, other.credentials),
        let headers = Credentials.authorize(auth, url.absoluteString)?.headers
      {
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
      }
      let transport = transport
      choiceRead = Task { [weak self] in
        let response = try? await transport(request)
        if Task.isCancelled { return }
        let text = response.flatMap { $0.ok ? String(data: $0.body, encoding: .utf8) : nil }
        let heights =
          text.flatMap(Playlists.parseMultivariant)?.variants
          .compactMap { $0.height.flatMap(Int.init(checking:)) }.filter { $0 > 0 } ?? []
        await MainActor.run {
          guard let self, !self.disposed, !Task.isCancelled else { return }
          self.choiceRead = nil
          self.reading.remove(key)
          self.otherRenditions[key] = Array(Set(heights)).sorted(by: >)
          self.refreshEngineViews()
        }
      }
    }

    // MARK: - The commands

    /// Plays, as the play button does: back to live, or on from the pause with live pause `shift`.
    public func play() { adapter?.play() }
    /// Pauses, as the pause button does. With live pause `off`, it plays on.
    public func pause() { adapter?.pause() }
    public func mute() { adapter?.mute() }
    public func unmute() { adapter?.unmute() }

    /// Switches to another of the site's channels, by its slug or ID, in place, as the channel
    /// selector does. Asking for the channel playing does nothing; one the site isn't assigned is
    /// refused. Before `start`, it picks the channel the player starts on.
    public func setChannel(_ asked: String) {
      guard !disposed, !asked.isEmpty else { return }
      if PlaybackAPI.isChannelPlaying(asked, playing: latest?.config?.value, pending: channel) { return }
      channel = asked
      runtime?.dispatch(.channelChanged)
    }

    /// Asks for the system's picture-in-picture window. False where it can't: nothing playing yet,
    /// or a device without one.
    @discardableResult
    public func requestPictureInPicture() -> Bool { adapter?.requestPictureInPicture() ?? false }

    public func exitPictureInPicture() { adapter?.exitPictureInPicture() }

    /// Stops media, timers and listeners, for good (spec §3, "Lifecycle cleanup").
    public func destroy() {
      guard !disposed else { return }
      disposed = true
      cancelChoiceRead()
      if fullscreenController != nil { toggleFullscreen() }
      engineTimer?.invalidate()
      engineTimer = nil
      controls.stopTimers()
      observers.forEach(NotificationCenter.default.removeObserver)
      observers = []
      pathMonitor?.cancel()
      pathMonitor = nil
      if let runtime {
        runtime.dispatch(.dispose)
      } else {
        notify(status: .disposed)
      }
      adapter = nil
      runtime = nil
      videoContainer.subviews.forEach { $0.removeFromSuperview() }
      overlay.render(state: nil)
      debugPanel?.removeFromSuperview()
      debugPanel = nil
    }

    // MARK: - The app's lifecycle

    /// Whether nobody can see the player: the app in the background, the view out of a window,
    /// hidden or transparent itself or by an ancestor, or scrolled out of its window's bounds. In
    /// fullscreen it's seen; picture-in-picture counts as seen too, in the engine.
    func isHidden(window: UIWindow?) -> Bool {
      if fullscreenController != nil { return UIApplication.shared.applicationState == .background }
      guard let window, UIApplication.shared.applicationState != .background else { return true }
      // What shows of it: clipped by every ancestor that clips, a scroll view nested in another
      // included, and by the window.
      var visible = convert(bounds, to: window)
      var view: UIView? = self
      while let current = view {
        if current.isHidden || current.alpha < 0.01 { return true }
        if current !== self, current.clipsToBounds {
          visible = visible.intersection(current.convert(current.bounds, to: window))
        }
        view = current.superview
      }
      visible = visible.intersection(window.bounds)
      return visible.isNull || visible.width < 1 || visible.height < 1
    }

    /// Tells the engine when the player starts or stops being seen; checked on each layout and
    /// once a second, since scrolling moves no layout of the player's own.
    private func updateVisibility() {
      let hidden = isHidden(window: window)
      guard hidden != lastHidden else { return }
      lastHidden = hidden
      adapter?.engine?.setHidden(hidden)
    }

    private func observeLifecycle() {
      let center = NotificationCenter.default
      // Back in the foreground, the player asks for the config at once: timers may have been held.
      observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolatedOrDispatch {
          guard let self else { return }
          self.lastHidden = nil
          self.updateVisibility()
          self.runtime?.dispatch(.resumed)
        }
      })
      observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolatedOrDispatch { self?.adapter?.becameActive() }
      })
      observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolatedOrDispatch {
          self?.lastHidden = true
          self?.adapter?.engine?.setHidden(true)
        }
      })
      // Back online, likewise.
      let monitor = NWPathMonitor()
      var satisfied: Bool?
      monitor.pathUpdateHandler = { [weak self] path in
        let now = path.status == .satisfied
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            defer { satisfied = now }
            self?.deviceOnline = now
            if now, satisfied == false { self?.runtime?.dispatch(.resumed) }
          }
        }
      }
      monitor.start(queue: DispatchQueue(label: "com.spinectrl.player.network"))
      pathMonitor = monitor
    }

    public override func didMoveToWindow() {
      super.didMoveToWindow()
      updateVisibility()
    }

    public override func layoutSubviews() {
      super.layoutSubviews()
      adapter?.engine?.setViewSize(content.bounds.size, scale: window?.screen.scale ?? UIScreen.main.scale)
      updateVisibility()
    }

    @objc private func toggleControls() {
      controls.show(!controls.shown)
    }

    // MARK: - Fullscreen

    private func toggleFullscreen() {
      if let controller = fullscreenController {
        fullscreenController = nil
        controller.dismiss(animated: true) { [weak self] in
          guard let self else { return }
          self.addSubview(self.content)
          self.pin(self.content, to: self)
          self.controls.setFullscreen(false)
          self.updateVisibility()
        }
        return
      }
      guard let presenter = window?.rootViewController?.topmostPresented else { return }
      let controller = FullscreenController()
      controller.onDismissRequest = { [weak self] in self?.toggleFullscreen() }
      fullscreenController = controller
      content.removeFromSuperview()
      controller.view.addSubview(content)
      pin(content, to: controller.view)
      controls.setFullscreen(true)
      updateVisibility()
      presenter.present(controller, animated: true)
    }
  }

  /// Presents the player's content over everything, in any orientation; rotation keeps the stream.
  final class FullscreenController: UIViewController {
    var onDismissRequest: (() -> Void)?

    init() {
      super.init(nibName: nil, bundle: nil)
      modalPresentationStyle = .fullScreen
      modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .black
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
  }

  extension UIViewController {
    var topmostPresented: UIViewController {
      presentedViewController?.topmostPresented ?? self
    }
  }

  extension NSLayoutConstraint {
    func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
      self.priority = priority
      return self
    }
  }
#endif
