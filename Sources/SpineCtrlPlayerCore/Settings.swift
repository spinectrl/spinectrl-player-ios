import Foundation

/// How far behind live an HLS route plays. HESP keeps OptiView Live's own latency.
public enum LatencyMode: String, Equatable, Sendable, CaseIterable {
  case auto, low, balanced, smooth
}

/// Pausing a live stream: not at all, back to live on play, or carrying on where it paused.
public enum LivePauseMode: String, Equatable, Sendable, CaseIterable {
  case off, live, shift
}

/// The highest rendition the player offers: the site's cap, every rendition, or a height in pixels.
public enum MaxQuality: Equatable, Sendable {
  /// The site's default, from the config.
  case site
  /// Every rendition, whatever the site caps it to.
  case all
  /// The highest rendition by height, such as 720.
  case height(Int)
}

/// How one player plays: what the app set, and otherwise its site's defaults, which the config
/// carries; otherwise the player's own. A port of `packages/player-sdk/src/settings.ts`.
public struct PlayerSettings: Equatable, Sendable {
  public var debug: Bool
  public var latency: LatencyMode
  public var livePause: LivePauseMode
  public var dataSaver: Bool
  /// The highest rendition, by height, Auto and the quality menu offer, or nil for every one.
  public var maxQuality: Int?

  public init(
    debug: Bool, latency: LatencyMode, livePause: LivePauseMode, dataSaver: Bool, maxQuality: Int?
  ) {
    self.debug = debug
    self.latency = latency
    self.livePause = livePause
    self.dataSaver = dataSaver
    self.maxQuality = maxQuality
  }

  public static let defaults = PlayerSettings(
    debug: false, latency: .auto, livePause: .live, dataSaver: true, maxQuality: nil)

  /// The site's defaults, as the config carries them: each one this player knows, and the
  /// player's own for any it doesn't.
  public static func site(_ defaults: JSONValue?) -> PlayerSettings {
    let site = defaults?.objectValue ?? [:]
    var maxQuality: Int? = nil
    if let height = site["maxQuality"]?.numberValue.flatMap(Int.init(checking:)), height > 0 {
      maxQuality = height
    }
    return PlayerSettings(
      debug: site["debug"]?.boolValue ?? Self.defaults.debug,
      latency: site["latency"]?.stringValue.flatMap(LatencyMode.init(rawValue:))
        ?? Self.defaults.latency,
      livePause: site["livePause"]?.stringValue.flatMap(LivePauseMode.init(rawValue:))
        ?? Self.defaults.livePause,
      dataSaver: site["dataSaver"]?.boolValue ?? Self.defaults.dataSaver,
      maxQuality: maxQuality)
  }

  /// What the app set, and the site's default for the rest.
  public static func resolve(_ embed: EmbedSettings, _ defaults: JSONValue?) -> PlayerSettings {
    let site = site(defaults)
    let maxQuality: Int?
    switch embed.maxQuality {
    case .site: maxQuality = site.maxQuality
    case .all: maxQuality = nil
    case .height(let height): maxQuality = height
    }
    return PlayerSettings(
      debug: embed.debug ?? site.debug,
      latency: embed.latency ?? site.latency,
      livePause: embed.livePause ?? site.livePause,
      dataSaver: embed.dataSaver ?? site.dataSaver,
      maxQuality: maxQuality)
  }
}

/// What the app set, each nil where it leaves it to the site.
public struct EmbedSettings: Equatable, Sendable {
  public var debug: Bool?
  public var latency: LatencyMode?
  public var livePause: LivePauseMode?
  public var dataSaver: Bool?
  public var maxQuality: MaxQuality

  public init(
    debug: Bool? = nil, latency: LatencyMode? = nil, livePause: LivePauseMode? = nil,
    dataSaver: Bool? = nil, maxQuality: MaxQuality = .site
  ) {
    self.debug = debug
    self.latency = latency
    self.livePause = livePause
    self.dataSaver = dataSaver
    self.maxQuality = maxQuality
  }
}
