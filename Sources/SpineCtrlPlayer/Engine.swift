#if os(iOS)
  import AVFoundation
  import Foundation
  import THEOplayerSDK
  import THEOplayerTHEOliveIntegration
  import UIKit
  #if canImport(SpineCtrlPlayerCore)
    import SpineCtrlPlayerCore
  #endif

  /// How the attached source plays on iOS, as far as THEOplayer iOS and AVFoundation let it: the
  /// web engine's rules (`packages/player-dolby/src/engine/`), each where it can act.
  ///
  /// - **Quality caps.** HLS quality is AVFoundation's: it can't be pinned, only capped
  ///   (`abr.preferredMaximumResolution`, `preferredPeakBitRate`), and the cap is advisory. The
  ///   engine caps to the maximum quality, to the view's size (the data saver) and to the lowest
  ///   rendition while only heard, from the renditions the multivariant playlist lists
  ///   (`SaverRules.qualityCap`). HESP's qualities are THEOplayer's, capped by `targetQualities`.
  /// - **The data saver.** Hidden (the app in the background, or the view out of a window) with
  ///   sound: the lowest rendition. Hidden and silent or paused: the source is released after 3 s,
  ///   and loads again when seen. Picture-in-picture counts as seen.
  /// - **Live pause.** `off`: the pause command does nothing. `live`: play goes back to the live
  ///   edge. `shift`: play carries on where it paused while the window still holds it. AVFoundation
  ///   keeps buffering while paused, whatever the mode.
  /// - **The stale-playlist filter** runs in `PlaylistInterceptor`.
  /// - **The watchdog** reloads an HLS source that hasn't moved or buffered for 30 s while its
  ///   playlist kept advancing, and a HESP source that hasn't moved or buffered for 30 s while it
  ///   says it plays (`CdnGuards.watchdogTick`): OptiView Live may give up on a source without an
  ///   error, after a network outage.
  /// - **Latency.** AVFoundation keeps its own offset from live; THEOplayer iOS has no `liveOffset`
  ///   and no catch-up to drive, so the tiers aren't applied. The latency is measured, on the
  ///   program date time's timeline where the playlists have one, for the LIVE badge and the panel.
  ///   AVFoundation never catches up after a stall, so HLS drifts further behind with each one; the
  ///   drift guard (`LatencyRules.driftTick`) jumps it back to the target once it has been more
  ///   than three target durations, or the target itself, past it for 10 s, unless the viewer
  ///   holds it there or the playlist has ended (`#EXT-X-ENDLIST`).
  /// - **HESP** keeps OptiView Live's own latency, quality switching, pause and resume, as on the
  ///   web; the engine caps its qualities and watches it, nothing more.
  @MainActor
  final class Engine {
    struct Hooks {
      /// Load the attached source again.
      var reload: @MainActor () -> Void
      /// Stop every request; the source loads again on `resume`.
      var suspend: @MainActor () -> Void
      /// Load the suspended source again, playing if `play`.
      var resume: @MainActor (_ play: Bool) -> Void
    }

    struct Rendition: Equatable {
      let height: Int
      let bandwidth: Double
    }

    /// What the controls and the debug panel read.
    struct Snapshot {
      var attached: Bool
      var hesp: Bool
      var `protocol`: String?
      var live: Bool
      var playing: Bool
      var paused: Bool
      /// Seconds behind the newest media, where the player can tell.
      var latency: Double?
      /// The latency the player keeps on its own: OptiView Live's, or AVFoundation's hold-back.
      var target: Double?
      var atEdge: Bool
      var behind: Bool
      var buffer: Double
      var bandwidthEstimate: Double?
      var droppedFrames: Int
      var framesPerSecond: Double?
      var videoWidth: Int
      var videoHeight: Int
      var targetDuration: Double?
      var lowLatency: Bool
      /// What the menu offers: every rendition within the caps, highest first.
      var renditions: [Rendition]
      /// Every rendition listed for the source, lowest first, caps aside: remembered for the menu.
      var ladder: [Rendition]
      /// The viewer's pick, a height, or nil for Auto.
      var picked: Int?
      var cap: (height: Int, reason: CapReason?)?
      var saver: SaverState
      var dataSaver: Bool
      var livePause: LivePauseMode
      var latencyMode: LatencyMode
      var stalls: Int
      var reloads: Int
    }

    private(set) var settings: PlayerSettings
    private weak var player: THEOplayer?
    var hooks: Hooks

    private var attached = false
    private var hesp = false
    private var endpointProtocol: String?
    private var ladder: [Rendition] = []
    private var picked: Int?
    private var facts: Playlists.MediaFacts?
    private let edge = LatencyRules.EdgeClock()
    private var newestSequence = -1
    private var advancedAt = -Double.infinity
    private var lastBufferedEnd = 0.0
    private var fragAt = -Double.infinity
    private var played = false
    private var watchdog = CdnGuards.WatchdogState()
    private var drift = LatencyRules.DriftState()
    private var stalls = 0
    private var reloads = 0
    private var waiting = false

    private var viewSize = CGSize.zero
    private var scale: CGFloat = 2
    private var hidden = false
    private var pictureInPicture = false
    private var suspended = false
    private var suspendedPlaying = false
    private var hiddenSince: Double?
    /// The viewer paused, and with `shift` hasn't gone back to live since.
    private var viewerPaused = false
    private var behind = false
    private var appliedCap: (height: Int, reason: CapReason?)?
    private var timer: Timer?
    private(set) var decisions: [String] = []
    var onChange: (@MainActor () -> Void)?

    init(player: THEOplayer, settings: PlayerSettings, hooks: Hooks) {
      self.player = player
      self.settings = settings
      self.hooks = hooks
      let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
        Task { @MainActor in self?.tick() }
      }
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }

    func dispose() {
      timer?.invalidate()
      timer = nil
      onChange = nil
    }

    private func now() -> Double { Date().timeIntervalSince1970 * 1000 }

    func note(_ text: String) {
      let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
      decisions.append("\(stamp) \(text)")
      if decisions.count > 200 { decisions.removeFirst(decisions.count - 200) }
    }

    // MARK: - What the adapter tells it

    /// A source was attached, or loaded again (`again`), keeping what was learned of its renditions.
    func attachedSource(hesp: Bool, again: Bool) {
      attached = true
      self.hesp = hesp
      played = false
      // Its own reload keeps the watchdog's history, so rebuilds that don't help back off.
      watchdog = again ? CdnGuards.WatchdogState(fires: watchdog.fires, firedAt: watchdog.firedAt) : CdnGuards.WatchdogState()
      drift = LatencyRules.DriftState()
      newestSequence = -1
      advancedAt = -.infinity
      fragAt = -.infinity
      lastBufferedEnd = 0
      edge.reset()
      if !again {
        // A new source's stalls are its own, as on the web; a reload of the same one keeps them.
        stalls = 0
        ladder = []
        picked = nil
        facts = nil
        endpointProtocol = hesp ? nil : "hls"
        behind = false
        viewerPaused = false
      }
      // THEOplayer's latency manager stays OptiView Live's for HESP; HLS is AVFoundation's.
      player?.latency.isEnabled = hesp
      // A source attached while nobody watches starts its grace period: a retry or a switch
      // while hidden never downloads for good.
      evaluateSaver()
    }

    func released() {
      attached = false
      suspended = false
      // Nothing to stop until the next attach, which starts the grace period again.
      hiddenSince = nil
      ladder = []
      facts = nil
      picked = nil
      appliedCap = nil
      player?.abr.preferredPeakBitRate = 0
      player?.abr.preferredMaximumResolution = .zero
    }

    func setProtocol(_ value: String?) {
      endpointProtocol = value
      if let value { note("OptiView Live chose \(value.uppercased())") }
    }

    /// OptiView Live gave up on the stream after a stall, and loads it again by itself (its
    /// `intenttofallback`): the picture goes while it does. Nothing of the engine's is asked.
    func optiViewFellBack() {
      note("OptiView Live gave up on the stalled stream → loading it again itself")
    }

    func setSettings(_ next: PlayerSettings) {
      settings = next
      applyCaps()
    }

    func multivariant(_ variants: [Playlists.Variant]) {
      var byHeight: [Int: Double] = [:]
      for variant in variants {
        // A height that isn't a whole number of pixels an `Int` holds is dropped.
        guard let height = variant.height.flatMap(Int.init(checking:)), height > 0 else { continue }
        byHeight[height] = max(byHeight[height] ?? 0, variant.bandwidth.isFinite ? variant.bandwidth : 0)
      }
      let next = byHeight.map { Rendition(height: $0.key, bandwidth: $0.value) }.sorted { $0.height < $1.height }
      guard next != ladder else { return }
      ladder = next
      note("Renditions: \(next.map { "\($0.height)p" }.joined(separator: ", "))")
      applyCaps()
      onChange?()
    }

    func media(_ reading: PlaylistInterceptor.MediaReading) {
      reading.notes.forEach(note)
      // An audio or subtitles playlist says nothing of the video's timing or progress.
      guard reading.timing else { return }
      facts = reading.facts
      // The stream restarted: its sequence and edge start over, as the web engine's do, so the
      // watchdog and the latency follow the new stream.
      if reading.restart {
        newestSequence = -1
        edge.reset()
      }
      guard !reading.stale, let head = reading.head else { return }
      if head.end > newestSequence {
        newestSequence = head.end
        advancedAt = now()
        if let end = reading.newestEnd { edge.see(Double(head.end), end, now()) }
      }
    }

    func playing() {
      played = true
      waiting = false
    }

    func waitingForData() {
      if played && !waiting { stalls += 1 }
      waiting = true
    }

    func setPictureInPicture(_ active: Bool) {
      pictureInPicture = active
      evaluateSaver()
    }

    func setHidden(_ value: Bool) {
      hidden = value
      evaluateSaver()
    }

    func setViewSize(_ size: CGSize, scale: CGFloat) {
      guard size != viewSize || scale != self.scale else { return }
      viewSize = size
      self.scale = scale
      applyCaps()
    }

    func audibilityChanged() { evaluateSaver() }

    /// Someone can see it: the app in the foreground and the view in sight, or picture-in-picture.
    var seen: Bool { !hidden || pictureInPicture }

    /// It played or paused: whether nobody watching or listening is downloading can change.
    func playbackChanged() { evaluateSaver() }

    // MARK: - Live pause

    /// The pause command, as the pause button: none with live pause `off`.
    func shouldPause() -> Bool { settings.livePause != .off }

    func viewerPausedNow() {
      // On Dolby HESP, pause and play are OptiView Live's, as on the web: it holds and resumes the
      // stream itself, so the engine neither marks the viewer behind nor moves the position (an
      // HLS window rule there would jump to live).
      guard settings.livePause != .off, !hesp else { return }
      viewerPaused = true
    }

    /// Play, as the play button: back to the edge with `live`, on from the pause with `shift`.
    func beforePlay() {
      guard let player, viewerPaused else { return }
      viewerPaused = false
      switch settings.livePause {
      case .off:
        return
      case .live:
        jumpToLive()
      case .shift:
        behind = true
        let window = player.seekable.first?.start ?? 0
        let bufferedEnd = player.buffered.last?.end ?? 0
        if let target = LatencyRules.resumeTarget(
          position: player.currentTime, windowStart: window, bufferedEnd: bufferedEnd,
          targetDuration: facts?.targetDuration ?? 6)
        {
          note("The paused point left the window → resumed at its start")
          player.currentTime = target
        }
      }
    }

    func jumpToLive() {
      guard let player else { return }
      behind = false
      if hesp {
        player.theoLive?.goLive()
      } else if let end = player.seekable.last?.end, end.isFinite {
        player.currentTime = end
      }
      note("Back to live")
      onChange?()
    }

    // MARK: - Quality

    /// The viewer's pick of a height, or nil for Auto. On HLS a cap, since AVFoundation can't pin one.
    func pick(_ height: Int?) {
      picked = height
      note(height.map { "Viewer picked \($0)p" } ?? "Viewer picked Auto")
      applyCaps()
      onChange?()
    }

    func neededHeight() -> Double? {
      guard settings.dataSaver, viewSize.height > 0 else { return nil }
      let videoW = Double(player?.videoWidth ?? 0)
      let videoH = Double(player?.videoHeight ?? 0)
      return SaverRules.neededHeight(
        boxW: viewSize.width, boxH: viewSize.height, videoW: videoW, videoH: videoH, dpr: scale)
    }

    private var saverState: SaverState {
      guard settings.dataSaver else { return .normal }
      return SaverRules.backgroundAction(
        hidden: hidden && !pictureInPicture, audible: !(player?.muted ?? true),
        paused: player?.paused ?? true, shiftPause: settings.livePause == .shift && viewerPaused)
    }

    /// The renditions the menu may offer: those within the maximum quality and the size cap.
    private func renditionsWithinCaps() -> [Rendition] {
      let list = qualities()
      let cap = menuCap(list.map(\.height))
      return cap < 0 ? list : Array(list.prefix(cap + 1))
    }

    /// The highest index of `heights`, lowest first, that the menu may offer, or -1 for every one:
    /// the same maximum quality and size cap as Auto's, for every route's list.
    private func menuCap(_ heights: [Int]) -> Int {
      SaverRules.qualityCap(
        heights: heights.map { Double?(Double($0)) }, maxHeight: settings.maxQuality.map(Double.init),
        neededHeight: neededHeight()
      ).index
    }

    /// Another route's renditions, highest first, within the caps that bind the one playing.
    func withinCaps(_ heights: [Int]) -> [Int] {
      let ascending = Array(Set(heights)).sorted()
      let cap = menuCap(ascending)
      return (cap < 0 ? ascending : Array(ascending.prefix(cap + 1))).reversed()
    }

    /// Renditions lowest first: the multivariant playlist's for HLS, THEOplayer's for HESP.
    private func qualities() -> [Rendition] {
      if !hesp { return ladder }
      guard let player, player.videoTracks.count > 0 else { return [] }
      let track = player.videoTracks[0]
      var list: [Rendition] = []
      for index in 0..<track.qualities.count {
        if let quality = track.qualities[index] as? VideoQuality, quality.height > 0 {
          list.append(Rendition(height: quality.height, bandwidth: Double(quality.bandwidth)))
        }
      }
      return list.sorted { $0.height < $1.height }
    }

    func applyCaps() {
      guard let player else { return }
      let list = qualities()
      let state = saverState
      let cap = SaverRules.qualityCap(
        heights: list.map { Double?(Double($0.height)) }, maxHeight: settings.maxQuality.map(Double.init),
        neededHeight: neededHeight(), background: state == .lowest)
      var height: Int?
      var reason: CapReason?
      if cap.index >= 0, cap.index < list.count {
        height = list[cap.index].height
        reason = cap.reason
      } else if list.isEmpty, let maxQuality = settings.maxQuality {
        // Before the renditions are known, the maximum quality still binds.
        height = maxQuality
        reason = .maxquality
      }
      if let pickedHeight = picked, state != .lowest, height == nil || pickedHeight < height! {
        height = pickedHeight
        reason = nil
      }
      let changed = height != appliedCap?.height || reason != appliedCap?.reason
      appliedCap = height.map { ($0, reason) }
      if hesp {
        applyHespCap(height)
      } else {
        player.abr.preferredMaximumResolution =
          height.map { CGSize(width: 8192, height: CGFloat($0)) } ?? .zero
        // The background cap binds by bitrate too, in case the ladder declares no resolutions.
        if state == .lowest, let lowest = list.first {
          player.abr.preferredPeakBitRate = lowest.bandwidth
        } else {
          player.abr.preferredPeakBitRate = 0
        }
      }
      if changed {
        note(height.map { "Quality capped at \($0)p (\(reason?.rawValue ?? "viewer"))" } ?? "Quality uncapped")
      }
    }

    /// Gives THEOplayer the HESP cap only where its target qualities differ from it. The caps are
    /// worked out on every play, pause and stall; THEOplayer's ABR hears of a change, never the
    /// same targets again.
    private func applyHespCap(_ height: Int?) {
      guard let player, player.videoTracks.count > 0 else { return }
      let track = player.videoTracks[0]
      func heights(_ qualities: [any Quality]?) -> [Int]? {
        qualities.map { $0.compactMap { ($0 as? VideoQuality)?.height }.sorted() }
      }
      let current = heights(track.targetQualities)
      guard let height else {
        guard current != nil else { return }
        track.targetQualities = nil
        return
      }
      var targets: [any Quality] = []
      for index in 0..<track.qualities.count {
        if let quality = track.qualities[index] as? VideoQuality, quality.height <= height {
          targets.append(quality)
        }
      }
      let wanted = targets.isEmpty ? nil : targets
      guard heights(wanted) != current else { return }
      track.targetQualities = wanted
    }

    // MARK: - The data saver

    private func evaluateSaver() {
      applyCaps()
      let state = saverState
      if state == .stopped {
        if hiddenSince == nil { hiddenSince = now() }
      } else {
        hiddenSince = nil
        if suspended {
          suspended = false
          note("Someone watches again → loading the stream")
          hooks.resume(suspendedPlaying)
        }
      }
    }

    /// The system's audio interruption ended and gave the sound back while the data saver had the
    /// source stopped, as it stops one paused unseen: it loads again and plays, heard while unseen
    /// at the lowest rendition (`AudioInterruption.ended`).
    func resumeAfterInterruption() {
      guard suspended else { return }
      suspended = false
      hiddenSince = nil
      note("The audio interruption ended → loading the stream again")
      hooks.resume(true)
      // Played: the grace period the reload started, while it had no source, no longer stands.
      evaluateSaver()
    }

    // MARK: - Every second

    private func tick() {
      guard let player, attached else { return }
      let now = now()
      // The data saver: nobody watching or listening for 3 s.
      if let since = hiddenSince, !suspended, now - since >= SaverRules.IDLE_GRACE_MS {
        suspended = true
        suspendedPlaying = !player.paused
        hiddenSince = nil
        note("Nobody watches or listens → downloads stopped")
        hooks.suspend()
        return
      }
      if suspended { return }
      let bufferedEnd = player.buffered.last?.end ?? 0
      if bufferedEnd > lastBufferedEnd + 0.01 { fragAt = now }
      lastBufferedEnd = bufferedEnd
      if hesp {
        // HESP has no playlist of ours to watch: OptiView Live reads its own, and says itself when
        // the distribution is offline, which the reducer covers. So an attached HESP source counts
        // as live, in range and advancing, and only the stall rule applies.
        watch(now, live: true, inRange: true, advancedAt: now)
      } else {
        let position = player.currentTime
        let inRange =
          player.seekable.contains { $0.start <= position && position <= $0.end + 1 }
          || player.buffered.contains { $0.start <= position && position <= $0.end }
        watch(now, live: !(player.duration?.isFinite ?? false), inRange: inRange, advancedAt: advancedAt)
        guardDrift(now)
      }
      onChange?()
    }

    /// One watchdog reading; a rebuild when it fires.
    private func watch(_ now: Double, live: Bool, inRange: Bool, advancedAt: Double) {
      guard let player else { return }
      let input = CdnGuards.WatchdogInput(
        live: live, played: played, paused: player.paused, seeking: player.seeking, stopped: false,
        retrying: false, behind: behind, position: player.currentTime, inRange: inRange,
        fragAt: fragAt, advancedAt: advancedAt)
      watchdog = CdnGuards.watchdogTick(watchdog, input, now)
      guard let fire = watchdog.fire else { return }
      reloads += 1
      let seconds = Int(CdnGuards.WATCHDOG_MS / 1000)
      let next = "next rebuild no sooner than \(Int(CdnGuards.watchdogWait(watchdog.fires) / 1000)) s"
      note(
        hesp
          ? "Watchdog: no playback for \(seconds) s on Dolby HESP → player rebuilt (\(next))"
          : fire == .stalled
            ? "Watchdog: no playback and no segment for \(seconds) s while the playlist kept advancing → player rebuilt (\(next))"
            : "Watchdog: position outside the playlist for \(seconds) s → player rebuilt (\(next))")
      hooks.reload()
    }

    /// HLS too far behind live for too long: back to the target (`LatencyRules.driftTick`).
    private func guardDrift(_ now: Double) {
      guard let player else { return }
      let (latency, target) = latencyAndTarget(now)
      // Live by the newest video playlist: once it lists `#EXT-X-ENDLIST`, the seekable end is
      // the recording's end, not a live edge, and the count stops.
      let input = LatencyRules.DriftInput(
        latency: latency, target: target, targetDuration: facts?.targetDuration,
        held: player.paused || player.seeking || behind || viewerPaused, live: facts?.live ?? false)
      let (next, jump) = LatencyRules.driftTick(drift, input, now: now)
      drift = next
      guard let jump, let latency, let target else { return }
      var position = player.currentTime + jump
      if let end = player.seekable.last?.end, end.isFinite { position = min(position, end) }
      player.currentTime = position
      let seconds = { (value: Double) in String(format: "%.1f", value) }
      note(
        "\(seconds(latency)) s behind live, \(seconds(latency - target)) s past the target \(seconds(target)) s for \(Int(LatencyRules.DRIFT_HOLD_MS / 1000)) s → jumped back to the target")
    }

    /// Seconds behind live, where the player can tell, and the latency the player keeps on its own.
    private func latencyAndTarget(_ now: Double) -> (latency: Double?, target: Double?) {
      guard let player else { return (nil, nil) }
      if hesp { return (player.theoLive?.currentLatency ?? player.latency.currentLatency, 3) }
      var latency: Double?
      var target: Double?
      if let pdt = player.currentProgramDateTime {
        latency = edge.latency(pdt.timeIntervalSince1970, now)
      }
      if latency == nil, let end = player.seekable.last?.end, end.isFinite {
        latency = max(0, end - player.currentTime)
      }
      if let facts {
        let base = LatencyRules.baseLatency(
          lowLatency: facts.lowLatency, targetDuration: facts.targetDuration,
          partHoldBack: facts.partHoldBack, holdBack: facts.holdBack)
        // AVFoundation holds back what the playlist says, else three target durations.
        target = facts.lowLatency ? base.base : (facts.holdBack ?? 3 * facts.targetDuration)
      }
      return (latency, target)
    }

    // MARK: - What it shows

    func snapshot() -> Snapshot {
      let player = self.player
      let (latency, target) = latencyAndTarget(now())
      let atEdge = !behind && (latency == nil || LatencyRules.isAtEdge(latency!, target ?? 3))
      let metrics = player?.metrics
      return Snapshot(
        attached: attached, hesp: hesp, protocol: endpointProtocol,
        live: attached && !(player?.duration?.isFinite ?? false),
        playing: attached && !(player?.paused ?? true), paused: player?.paused ?? true,
        latency: latency, target: target, atEdge: atEdge, behind: behind,
        buffer: max(0, (player?.buffered.last?.end ?? 0) - (player?.currentTime ?? 0)),
        bandwidthEstimate: .measured(metrics?.currentBandwidthEstimate),
        droppedFrames: metrics?.droppedVideoFrames ?? 0,
        framesPerSecond: .measured(metrics?.renderedFramerate),
        videoWidth: player?.videoWidth ?? 0, videoHeight: player?.videoHeight ?? 0,
        targetDuration: facts?.targetDuration, lowLatency: facts?.lowLatency ?? false,
        renditions: renditionsWithinCaps().reversed(), ladder: qualities(), picked: picked,
        cap: appliedCap,
        saver: suspended ? .stopped : saverState, dataSaver: settings.dataSaver,
        livePause: settings.livePause, latencyMode: settings.latency, stalls: stalls,
        reloads: reloads)
    }
  }
#endif
