#if os(iOS)
  import UIKit
  #if canImport(SpineCtrlPlayerCore)
    import SpineCtrlPlayerCore
  #endif

  /// What the player shows over the video, from the reducer's state (spec §3, "Player states"), a
  /// port of `packages/player-sdk/src/overlay.ts`: the off-air cover, why nothing plays, and a
  /// retry once recovery runs out. While the sound is off, the control bar's own sound button says
  /// so (`ControlsView`). It covers the controls exactly when `coversControls` says, and the
  /// channel selector moves over it then.
  @MainActor
  final class OverlayView: UIView {
    var language: Language = .en
    var onRetry: (() -> Void)?

    private let cover = UIView()
    private let stack = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let title = UILabel()
    private let note = UILabel()
    private let retry = UIButton(type: .system)

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
      cover.translatesAutoresizingMaskIntoConstraints = false
      addSubview(cover)
      stack.axis = .vertical
      stack.alignment = .center
      stack.spacing = 8
      stack.translatesAutoresizingMaskIntoConstraints = false
      cover.addSubview(stack)
      spinner.color = .white
      title.font = .systemFont(ofSize: 18, weight: .semibold)
      title.textColor = .white
      title.numberOfLines = 0
      title.textAlignment = .center
      note.font = .systemFont(ofSize: 14)
      note.textColor = UIColor(white: 0.73, alpha: 1)
      note.numberOfLines = 0
      note.textAlignment = .center
      var retryStyle = UIButton.Configuration.filled()
      retryStyle.baseBackgroundColor = UIColor(white: 1, alpha: 0.15)
      retryStyle.baseForegroundColor = .white
      retryStyle.cornerStyle = .medium
      retryStyle.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20)
      retry.configuration = retryStyle
      retry.addAction(UIAction { [weak self] _ in self?.onRetry?() }, for: .touchUpInside)
      for view in [spinner, title, note, retry] as [UIView] { stack.addArrangedSubview(view) }
      stack.setCustomSpacing(16, after: note)

      NSLayoutConstraint.activate([
        cover.leadingAnchor.constraint(equalTo: leadingAnchor),
        cover.trailingAnchor.constraint(equalTo: trailingAnchor),
        cover.topAnchor.constraint(equalTo: topAnchor),
        cover.bottomAnchor.constraint(equalTo: bottomAnchor),
        stack.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
        stack.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
        stack.leadingAnchor.constraint(greaterThanOrEqualTo: cover.leadingAnchor, constant: 24),
        stack.trailingAnchor.constraint(lessThanOrEqualTo: cover.trailingAnchor, constant: -24),
      ])
      render(state: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Only the cover and its button take touches; the controls under an empty overlay still work.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }

    private func show(_ titleText: String?, note noteText: String? = nil, retry withRetry: Bool = false, spinner spin: Bool = false, dimmed: Bool = false, label: String? = nil) {
      cover.isHidden = false
      cover.backgroundColor = dimmed ? UIColor(white: 0, alpha: 0.4) : .black
      title.text = titleText
      title.isHidden = titleText == nil
      note.text = noteText
      note.isHidden = noteText == nil
      retry.isHidden = !withRetry
      retry.configuration?.title = ShellMessages.of(language).tryAgain
      if spin { spinner.startAnimating() } else { spinner.stopAnimating() }
      spinner.isHidden = !spin
      cover.isAccessibilityElement = spin
      cover.accessibilityLabel = label
      cover.accessibilityTraits = .updatesFrequently
    }

    func render(state: PlayerState?) {
      let messages = ShellMessages.of(language)
      guard let state, coversControls(state) else {
        cover.isHidden = true
        spinner.stopAnimating()
        return
      }
      switch state.status {
      case .idle:
        show(nil, spinner: true, label: messages.loading)
      case .offAir:
        // When the stream is down, the schedule's next change isn't when it's back.
        show(
          messages.offAir,
          note: state.streamDown
            ? nil
            : ShellMessages.backAt(until: state.until, now: Date().timeIntervalSince1970 * 1000, language: language))
      case .unavailable:
        show(messages.unavailable, note: messages.unavailableNote)
      case .denied:
        switch state.problem {
        case .disabled?: show(messages.disabled)
        case .protected?: show(messages.protectedStream)
        default: show(messages.forbidden)
        }
      case .error:
        if state.problem == .config {
          show(messages.unreachable, note: messages.unreachableNote, retry: true)
        } else {
          show(messages.stopped, retry: true)
        }
      default:
        // Reconnecting, or switching channel before its config with nothing playing: the arc alone.
        show(
          nil, spinner: true, dimmed: true,
          label: state.status == .switching ? messages.loading : messages.reconnecting)
      }
    }

    /// What the overlay says now, for tests and the sample: the title, the note and the button.
    var shownText: [String] {
      guard !cover.isHidden else { return [] }
      return [title.isHidden ? nil : title.text, note.isHidden ? nil : note.text,
              retry.isHidden ? nil : retry.configuration?.title].compactMap { $0 }
    }
  }
#endif
