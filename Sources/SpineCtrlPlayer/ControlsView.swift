#if os(iOS)
  import UIKit
  #if canImport(SpineCtrlPlayerCore)
    import SpineCtrlPlayerCore
  #endif

  /// The player's controls in UIKit, as the web's control bar (`packages/player-dolby/src/ui/`):
  /// play and pause, sound, the LIVE badge, the channel selector, the quality menu with the other
  /// latency's route, the debug button and fullscreen. THEOplayer iOS ships no UI of its own.
  /// Their words are the player's language's (`ControlsMessages`).
  ///
  /// While the sound is off, the sound button stays where it is when the rest of the controls
  /// hide, so viewers see it's off and where to turn it on, as on the web (`theme.ts`).
  @MainActor
  final class ControlsView: UIView {
    struct Actions {
      var play: () -> Void = {}
      var pause: () -> Void = {}
      var mute: () -> Void = {}
      var unmute: () -> Void = {}
      var jumpToLive: () -> Void = {}
      var fullscreen: () -> Void = {}
      var debug: () -> Void = {}
      var channel: (String) -> Void = { _ in }
      var quality: (QualityPick) -> Void = { _ in }
      /// The menu is about to open: the other route's renditions are read then, never on each config.
      var prepareChoice: () -> Void = {}
    }

    /// What a quality menu entry does.
    enum QualityPick: Equatable {
      /// Auto: the server's route, at any quality.
      case auto
      /// A height on the route playing, or nil for its own Auto.
      case quality(Int?)
      /// A route by its latency (nil for the server's), at a height or at automatic quality.
      case route(Latency?, height: Int?)
    }

    /// What the menu knows of a route the viewer may choose.
    struct ChoiceRoute: Equatable {
      let latency: Latency
      let alternative: Bool
      let playing: Bool
      /// Its renditions' heights, highest first: THEOplayer's while it plays, its playlist's else.
      let renditions: [Int]
    }

    var language: Language = .en { didSet { relabel() } }
    var actions = Actions()

    private let gradient = CAGradientLayer()
    private let bar = UIStackView()
    private let playButton = UIButton(type: .system)
    private let muteButton = UIButton(type: .system)
    private let liveButton = UIButton(type: .system)
    private let channelButton = UIButton(type: .system)
    private let qualityButton = UIButton(type: .system)
    private let debugButton = UIButton(type: .system)
    private let fullscreenButton = UIButton(type: .system)
    /// The channel selector over the cover, while the cover hides the bar.
    let coverChannelButton = UIButton(type: .system)

    private var paused = true
    private var muted = true
    private var fullscreen = false
    private var menuSignature = ""
    private var channelSignature = ""
    private var hideTimer: Timer?
    private(set) var shown = true
    /// The last LIVE badge drawn, to draw again when the bar's width class changes.
    private var lastLive: Engine.Snapshot?
    /// The playing channel's name, which the bar's channel button shows where there's room.
    private var channelTitle: String?
    /// How much the bar gives up to fit its width, as on a phone held upright, from 0 (every
    /// label whole) to `maxLevel`; each level keeps what the one before gave up:
    ///
    /// 1. the time behind live (the grey LIVE says it, and its accessibility label keeps the
    ///    seconds), and the spacing tightens;
    /// 2. the channel's name: its button shows the list icon;
    /// 3. the fixed buttons narrow to 34 points, with no spacing.
    ///
    /// It starts from 0 whenever the width changes and steps up while the bar overflows, so
    /// nothing is ever drawn over anything else between 320 and 430 points, with or without the
    /// debug button and the channel menu.
    private(set) var level = 0 {
      didSet {
        guard level != oldValue else { return }
        bar.spacing = level >= 3 ? 0 : level >= 1 ? 2 : 4
        for width in fixedWidths { width.constant = level >= 3 ? 34 : 40 }
        setLive(lastLive)
        applyChannelTitle()
      }
    }
    static let maxLevel = 3
    /// The width the level was found for.
    private var fittedWidth: CGFloat = -1
    /// The play, mute, quality, debug and fullscreen buttons' widths.
    private var fixedWidths: [NSLayoutConstraint] = []
    /// The fixed buttons, icons alone.
    private var fixedButtons: [UIButton] { [playButton, muteButton, qualityButton, debugButton, fullscreenButton] }

    override init(frame: CGRect) {
      super.init(frame: frame)
      gradient.colors = [UIColor.clear.cgColor, UIColor(white: 0, alpha: 0.7).cgColor]
      layer.addSublayer(gradient)
      bar.axis = .horizontal
      bar.alignment = .center
      bar.spacing = 4
      bar.translatesAutoresizingMaskIntoConstraints = false
      addSubview(bar)
      for button in [playButton, muteButton, channelButton, qualityButton, debugButton, fullscreenButton, coverChannelButton] {
        button.tintColor = .white
        button.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
      }
      for button in fixedButtons {
        let width = button.widthAnchor.constraint(equalToConstant: 40)
        width.isActive = true
        fixedWidths.append(width)
        button.heightAnchor.constraint(equalToConstant: 40).isActive = true
      }
      playButton.addAction(UIAction { [weak self] _ in
        guard let self else { return }
        self.paused ? self.actions.play() : self.actions.pause()
        self.scheduleHide()
      }, for: .touchUpInside)
      muteButton.addAction(UIAction { [weak self] _ in
        guard let self else { return }
        self.muted ? self.actions.unmute() : self.actions.mute()
        // Alone over the picture, it turns the sound on and brings the rest of the bar back.
        self.shown ? self.scheduleHide() : self.show(true)
      }, for: .touchUpInside)
      // A soft shadow while it's alone, so it reads over a bright picture without the gradient.
      muteButton.layer.shadowColor = UIColor.black.cgColor
      muteButton.layer.shadowOffset = CGSize(width: 0, height: 1)
      muteButton.layer.shadowRadius = 3
      muteButton.layer.shadowOpacity = 0
      liveButton.addAction(UIAction { [weak self] _ in self?.actions.jumpToLive() }, for: .touchUpInside)
      liveButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .bold)
      debugButton.setImage(UIImage(systemName: "info.circle"), for: .normal)
      debugButton.addAction(UIAction { [weak self] _ in self?.actions.debug() }, for: .touchUpInside)
      fullscreenButton.addAction(UIAction { [weak self] _ in self?.actions.fullscreen() }, for: .touchUpInside)
      // The quality button is an icon alone, as on the web; its accessibility label says what plays.
      qualityButton.setImage(UIImage(systemName: "gearshape.fill"), for: .normal)
      qualityButton.showsMenuAsPrimaryAction = true
      for button in [channelButton, coverChannelButton] {
        button.showsMenuAsPrimaryAction = true
        var style = UIButton.Configuration.plain()
        style.baseForegroundColor = .white
        style.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
        // One line, truncated: a long channel name never wraps over the bar.
        style.titleLineBreakMode = .byTruncatingTail
        button.configuration = style
        button.titleLabel?.numberOfLines = 1
        button.widthAnchor.constraint(lessThanOrEqualToConstant: 160).isActive = true
      }
      qualityButton.addAction(UIAction { [weak self] _ in self?.actions.prepareChoice() }, for: .menuActionTriggered)
      var coverStyle = UIButton.Configuration.filled()
      coverStyle.baseBackgroundColor = UIColor(white: 0.15, alpha: 0.9)
      coverStyle.baseForegroundColor = .white
      coverStyle.cornerStyle = .capsule
      coverStyle.image = UIImage(systemName: "list.bullet")
      coverStyle.imagePadding = 6
      coverStyle.titleLineBreakMode = .byTruncatingTail
      coverChannelButton.configuration = coverStyle
      coverChannelButton.isHidden = true

      // Where the bar is narrow, as on a phone held upright, what gives way does so in an order,
      // and each item is cut within its own frame, never drawn over its neighbours: first the
      // time behind live (LIVE itself stays), then the channel's name. The fixed buttons keep
      // their size.
      liveButton.titleLabel?.lineBreakMode = .byTruncatingTail
      liveButton.setContentCompressionResistancePriority(.defaultLow - 3, for: .horizontal)
      channelButton.setContentCompressionResistancePriority(.defaultLow - 2, for: .horizontal)
      // "● LIVE" and "● CANLI" fit in 52 points; a channel button stays big enough to tap.
      liveButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 52).withPriority(.defaultLow - 1).isActive = true
      channelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).withPriority(.defaultLow - 4).isActive = true
      for button in [liveButton, channelButton] { button.clipsToBounds = true }

      let spacer = UIView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      for view in [playButton, muteButton, liveButton, spacer, channelButton, qualityButton, debugButton, fullscreenButton] as [UIView] {
        bar.addArrangedSubview(view)
      }
      NSLayoutConstraint.activate([
        bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
        bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        bar.heightAnchor.constraint(equalToConstant: 44),
      ])
      debugButton.isHidden = true
      liveButton.isHidden = true
      channelButton.isHidden = true
      qualityButton.isHidden = true
      relabel()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
      super.layoutSubviews()
      let height = min(bounds.height, 96)
      gradient.frame = CGRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
      fitBar()
    }

    /// One step towards a bar that fits (`level`): from 0 on a new width, one level up while it
    /// overflows. Each change of level lays the bar out again, so it settles within a few passes.
    private func fitBar() {
      let available = bounds.width - 16
      guard available > 0 else { return }
      if abs(available - fittedWidth) > 0.5 {
        fittedWidth = available
        if level != 0 {
          level = 0
          setNeedsLayout()
          return
        }
      }
      guard level < Self.maxLevel, neededWidth() > available + 0.5 else { return }
      level += 1
      setNeedsLayout()
    }

    /// What the bar's shown items take side by side, with its spacing.
    private func neededWidth() -> CGFloat {
      let fixed = fixedButtons
      let shown = bar.arrangedSubviews.filter { !$0.isHidden }
      let widths = shown.map { view -> CGFloat in
        if fixed.contains(where: { $0 === view }) { return level >= 3 ? 34 : 40 }
        return max(0, view.intrinsicContentSize.width)
      }
      return widths.reduce(0, +) + bar.spacing * CGFloat(max(0, shown.count - 1))
    }

    /// The bar's buttons take touches; the rest of the view goes to the player beneath, and so
    /// does the bar around the sound button while the rest of it is hidden.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self || (!shown && hit === bar) ? nil : hit
    }

    private var messages: ControlsMessages { ControlsMessages.of(language) }

    private func relabel() {
      let buttons = messages.buttons
      playButton.setImage(UIImage(systemName: paused ? "play.fill" : "pause.fill"), for: .normal)
      playButton.accessibilityLabel = paused ? buttons.playAria : buttons.pauseAria
      muteButton.setImage(UIImage(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill"), for: .normal)
      muteButton.accessibilityLabel = muted ? buttons.unmuteAria : buttons.muteAria
      fullscreenButton.setImage(
        UIImage(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"),
        for: .normal)
      fullscreenButton.accessibilityLabel = fullscreen ? buttons.fullscreenExitAria : buttons.fullscreenAria
      debugButton.accessibilityLabel = messages.streamInformation
    }

    func setPlayback(paused: Bool, muted: Bool, canPause: Bool) {
      let soundChanged = muted != self.muted
      self.paused = paused
      self.muted = muted
      // With live pause off, there's nothing to pause.
      playButton.isHidden = !paused && !canPause
      relabel()
      // The sound went off or on while the bar was hidden: its button comes back, or goes too.
      if soundChanged, !shown { applyShown(animated: true) }
    }

    func setFullscreen(_ value: Bool) {
      fullscreen = value
      relabel()
    }

    func setDebugButton(_ visible: Bool) { debugButton.isHidden = !visible }

    /// The LIVE badge: red at the live edge, grey with how far behind otherwise.
    func setLive(_ snapshot: Engine.Snapshot?) {
      lastLive = snapshot
      guard let snapshot, snapshot.attached, snapshot.live else {
        liveButton.isHidden = true
        return
      }
      liveButton.isHidden = false
      let seconds = snapshot.latency.map { ControlsMessages.formatSeconds(language, $0) }
      let edge = snapshot.atEdge
      let text = NSMutableAttributedString(
        string: "● ", attributes: [.foregroundColor: edge ? UIColor.systemRed : UIColor.systemGray])
      text.append(NSAttributedString(
        string: messages.liveBadge,
        attributes: [.foregroundColor: edge ? UIColor.white : UIColor(white: 0.67, alpha: 1), .font: UIFont.systemFont(ofSize: 13, weight: .bold)]))
      if !edge, level < 1, let seconds {
        text.append(NSAttributedString(
          string: "  " + messages.behind(seconds),
          attributes: [.foregroundColor: UIColor(white: 0.67, alpha: 1), .font: UIFont.systemFont(ofSize: 13)]))
      }
      liveButton.setAttributedTitle(text, for: .normal)
      liveButton.isUserInteractionEnabled = !edge
      liveButton.accessibilityLabel = edge ? messages.live : messages.liveBehindName(seconds)
      liveButton.accessibilityHint = edge ? nil : messages.goToLive
      setNeedsLayout()
    }

    /// The channel selector, where the app asks for one and the site lists more than one channel.
    /// Over the cover it moves above it, so a viewer can still leave a channel that plays nothing.
    func setChannels(current: String?, channels: [PlayerChannel], enabled: Bool, covered: Bool) {
      let visible = enabled && channels.count >= 2
      let playing = channels.first { $0.id == current }
      let signature = "\(visible)|\(current ?? "")|\(channels.map(\.id).joined(separator: ","))|\(language.rawValue)"
      if signature != channelSignature {
        channelSignature = signature
        let items = channels.map { channel in
          UIAction(title: channel.name, state: channel.id == playing?.id ? .on : .off) { [weak self] _ in
            self?.actions.channel(channel.id)
          }
        }
        let menu = UIMenu(title: messages.channel, children: items)
        channelTitle = playing?.name ?? messages.channel
        for button in [channelButton, coverChannelButton] {
          button.menu = menu
          button.accessibilityLabel = playing.map { messages.channelName($0.name) } ?? messages.channel
        }
        coverChannelButton.configuration?.title = channelTitle
        applyChannelTitle()
      }
      channelButton.isHidden = !visible || covered
      coverChannelButton.isHidden = !visible || !covered
      setNeedsLayout()
    }

    /// The bar's channel button: the name where there's room, else the cover's list icon.
    private func applyChannelTitle() {
      channelButton.configuration?.title = level >= 2 ? nil : channelTitle
      channelButton.configuration?.image = level >= 2 ? UIImage(systemName: "list.bullet") : nil
    }

    /// The quality menu: Auto and each rendition, or, where viewers may choose a route, Auto, then
    /// each route's renditions under its latency's name, low latency first. On HLS a rendition is
    /// a cap, since AVFoundation can't be held to one.
    func setQuality(
      renditions: [Int], picked: Int?, playingHeight: Int?, routes: [ChoiceRoute]?, chosen: Bool,
      visible: Bool
    ) {
      let messages = messages
      let label = picked.map { "\($0)p" } ?? messages.auto
      let signature = "\(visible)|\(renditions)|\(picked ?? -1)|\(routes.map { "\($0)" } ?? "-")|\(chosen)|\(language.rawValue)"
      let hidden = !visible || (routes == nil && renditions.count < 2)
      if qualityButton.isHidden != hidden {
        qualityButton.isHidden = hidden
        setNeedsLayout()
      }
      qualityButton.accessibilityLabel = "\(messages.quality): \(picked == nil ? "\(messages.auto), " : "")\(playingHeight.map { "\($0)p" } ?? label)"
      guard signature != menuSignature else { return }
      menuSignature = signature
      func action(_ title: String, _ checked: Bool, subtitle: String? = nil, _ pick: QualityPick) -> UIAction {
        let item = UIAction(title: title, state: checked ? .on : .off) { [weak self] _ in self?.actions.quality(pick) }
        if #available(iOS 16.0, *) { item.subtitle = subtitle }
        return item
      }
      guard let routes else {
        var items = [action(messages.auto, picked == nil, subtitle: picked == nil ? playingHeight.map { "\($0)p" } : nil, .quality(nil))]
        items += renditions.map { action("\($0)p", picked == $0, .quality($0)) }
        qualityButton.menu = UIMenu(title: messages.quality, children: items)
        return
      }
      var children: [UIMenuElement] = [action(messages.auto, !chosen && picked == nil, .auto)]
      for route in routes {
        let name = messages.latency(route.latency)
        var items: [UIMenuElement] = []
        if route.alternative {
          items.append(action(messages.auto, route.playing && picked == nil, .route(route.latency, height: nil)))
        }
        if route.playing {
          items += renditions.map { action("\($0)p", picked == $0, .quality($0)) }
        } else {
          items += route.renditions.map {
            action("\($0)p", false, .route(route.alternative ? route.latency : nil, height: $0))
          }
        }
        if !items.isEmpty {
          children.append(UIMenu(title: name, options: .displayInline, children: items))
        }
      }
      qualityButton.menu = UIMenu(title: messages.quality, children: children)
    }

    // MARK: - Showing and hiding

    func show(_ visible: Bool, animated: Bool = true) {
      shown = visible
      applyShown(animated: animated)
      if visible { scheduleHide() }
    }

    /// Whether the sound button stays alone while the rest of the bar is hidden.
    var soundButtonAlone: Bool { !shown && muted }

    /// The bar as `shown` says: all of it, or none of it but the sound button while the sound is
    /// off, which keeps its place, without the gradient, in a shadow of its own. The real button
    /// stays rather than a second one, so it reads and acts as it does in the bar.
    private func applyShown(animated: Bool) {
      let alone = soundButtonAlone
      let shown = shown
      UIView.animate(withDuration: animated ? 0.2 : 0) {
        for view in self.bar.arrangedSubviews {
          view.alpha = shown || (alone && view === self.muteButton) ? 1 : 0
        }
        self.gradient.opacity = shown ? 1 : 0
      }
      muteButton.layer.shadowOpacity = alone ? 0.6 : 0
    }

    /// Hides the bar a few seconds after the last touch while something plays.
    func scheduleHide() {
      hideTimer?.invalidate()
      hideTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in
        Task { @MainActor in
          guard let self, !self.paused else { return }
          self.show(false)
        }
      }
    }

    func stopTimers() {
      hideTimer?.invalidate()
      hideTimer = nil
    }

    func setCovered(_ covered: Bool) {
      bar.isHidden = covered
      gradient.isHidden = covered
    }
  }
#endif
