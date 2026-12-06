#if os(iOS)
  import Combine
  import SwiftUI
  #if canImport(SpineCtrlPlayerCore)
    import SpineCtrlPlayerCore
  #endif

  /// The player's commands and state for SwiftUI: hand one to `SpinePlayer`, then call its
  /// commands. Before the player has a stream, `setChannel` picks the channel it starts on, and the
  /// other commands do nothing.
  @MainActor
  public final class SpinePlayerController: ObservableObject {
    @Published public private(set) var state: PlayerStateInfo = .initial
    private weak var view: SpinePlayerView?
    private var pendingChannel: String?
    private var subscription: AnyCancellable?

    public init() {}

    func attach(_ view: SpinePlayerView) {
      self.view = view
      if let channel = pendingChannel {
        view.setChannel(channel)
        pendingChannel = nil
      }
      subscription = view.statePublisher.sink { [weak self] state in self?.state = state }
    }

    public func play() { view?.play() }
    public func pause() { view?.pause() }
    public func mute() { view?.mute() }
    public func unmute() { view?.unmute() }

    public func setChannel(_ channel: String) {
      if let view { view.setChannel(channel) } else { pendingChannel = channel }
    }

    @discardableResult
    public func requestPictureInPicture() -> Bool { view?.requestPictureInPicture() ?? false }
    public func exitPictureInPicture() { view?.exitPictureInPicture() }

    /// Stops media, timers and listeners, for good. Removing the view does the same.
    public func destroy() { view?.destroy() }

    public var diagnostics: PlayerDiagnostics? { view?.diagnostics }
  }

  /// Spine's player for SwiftUI. It starts with `options` when it appears and is destroyed when it
  /// goes; give it another identity (`.id(…)`) to start over with other options.
  ///
  /// ```swift
  /// SpinePlayer(options: options, controller: controller)
  ///   .aspectRatio(16 / 9, contentMode: .fit)
  /// ```
  public struct SpinePlayer: UIViewRepresentable {
    public let options: SpinePlayerOptions
    public let getGrant: GrantProvider?
    public let controller: SpinePlayerController?
    public let onState: ((PlayerStateInfo) -> Void)?

    public init(
      options: SpinePlayerOptions, getGrant: GrantProvider? = nil,
      controller: SpinePlayerController? = nil, onState: ((PlayerStateInfo) -> Void)? = nil
    ) {
      self.options = options
      self.getGrant = getGrant
      self.controller = controller
      self.onState = onState
    }

    public func makeUIView(context: Context) -> SpinePlayerView {
      let view = SpinePlayerView()
      view.onState = onState
      controller?.attach(view)
      view.start(options: options, getGrant: getGrant)
      return view
    }

    public func updateUIView(_ view: SpinePlayerView, context: Context) {
      view.onState = onState
    }

    public static func dismantleUIView(_ view: SpinePlayerView, coordinator: ()) {
      view.destroy()
    }
  }
#endif
