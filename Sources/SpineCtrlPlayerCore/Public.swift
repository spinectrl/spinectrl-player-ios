import Foundation

/// The public types every platform shares (mobile/README.md), named as the npm package's
/// (`packages/player-sdk/src/public.ts`). `PlayerStatus` and `Problem` are the reducer's own.

/// What the player asks the app for a grant with, on a customer-grants site.
public struct GrantRequest: Equatable, Sendable, CustomStringConvertible {
  public enum Reason: String, Equatable, Sendable {
    /// Starting a session.
    case start
    /// Renewing the one that plays, every few minutes.
    case renew
  }

  /// The site's embed ID, with its `emb_` prefix, as a grant names it.
  public let embedId: String
  /// The channel, as a grant limited to it names it: its slug, or its ID while it has none.
  public let channel: String
  public let reason: Reason

  public init(embedId: String, channel: String, reason: Reason) {
    self.embedId = embedId
    self.channel = channel
    self.reason = reason
  }

  public var description: String { "GrantRequest(\(embedId), \(channel), \(reason.rawValue))" }
}

/// Where the player gets each viewer's grant: from the app's backend, or nil where it has none.
/// It can't throw: return nil on a failure, a timeout or a cancellation of your own, and the
/// player takes it as no grant, as the web takes a provider that throws. One that never answers
/// is given up on when the session request's deadline passes; its answer then counts for nothing.
public typealias GrantProvider = @Sendable (GrantRequest) async -> String?

/// What the app may know of the player: the spec's states, never a URL or a token.
public struct PlayerStateInfo: Equatable, Sendable {
  public let status: PlayerStatus
  public let problem: Problem?
  public let muted: Bool
  /// The video shows in the system's picture-in-picture window.
  public let pictureInPicture: Bool

  public init(status: PlayerStatus, problem: Problem?, muted: Bool, pictureInPicture: Bool) {
    self.status = status
    self.problem = problem
    self.muted = muted
    self.pictureInPicture = pictureInPicture
  }

  public static let initial = PlayerStateInfo(
    status: .idle, problem: nil, muted: true, pictureInPicture: false)
}

/// How the app starts a player. Each option left out falls back to the site's default from the
/// config, then to the player's own, as on the web (`settings.ts`).
public struct SpinePlayerOptions: Equatable, Sendable {
  /// The player host, such as `https://player.spinectrl.com`.
  public var host: String
  /// The app site's embed ID, with or without `emb_`.
  public var embedId: String
  /// The channel's slug or ID; nil for the site's default channel.
  public var channel: String?
  /// Show the channel selector where the site allows one.
  public var channelSelector: Bool
  /// The app's THEOplayer licence for iOS, which overrides Spine's. Nil, the player takes iOS's
  /// licence from Spine's config, else `THEOplayerLicense` in the app's Info.plist. Without any,
  /// nothing plays and the player shows its error.
  public var license: String?
  public var debug: Bool?
  public var latency: LatencyMode?
  public var livePause: LivePauseMode?
  public var dataSaver: Bool?
  public var maxQuality: MaxQuality
  /// `en`, `tr` or a tag such as `tr-TR`; nil for the device's languages.
  public var language: String?

  public init(
    host: String, embedId: String, channel: String? = nil, channelSelector: Bool = false,
    license: String? = nil, debug: Bool? = nil, latency: LatencyMode? = nil,
    livePause: LivePauseMode? = nil, dataSaver: Bool? = nil, maxQuality: MaxQuality = .site,
    language: String? = nil
  ) {
    self.host = host
    self.embedId = embedId
    self.channel = channel
    self.channelSelector = channelSelector
    self.license = license
    self.debug = debug
    self.latency = latency
    self.livePause = livePause
    self.dataSaver = dataSaver
    self.maxQuality = maxQuality
    self.language = language
  }

  /// What the app set of how the player plays, each nil where it leaves it to the site.
  public var embedSettings: EmbedSettings {
    EmbedSettings(
      debug: debug, latency: latency, livePause: livePause, dataSaver: dataSaver,
      maxQuality: maxQuality)
  }
}

/// What the debug panel and support see: never a URL or a token.
public struct PlayerDiagnostics: Equatable, Sendable {
  public let release: String
  /// How the player is integrated: `app` for the native libraries.
  public let integration: String
  public let embedId: String
  public let channelId: String?
  public let status: PlayerStatus
  public let routeId: String?
  public let sourceVersion: String?
  public let contentLatency: Latency?
  public let alternative: (latency: Latency, routeId: String)?
  public let chosen: Latency?
  /// When the config last changed, as the device's clock read it, in epoch milliseconds.
  public let configReadAt: Double?

  public static func == (a: PlayerDiagnostics, b: PlayerDiagnostics) -> Bool {
    a.release == b.release && a.integration == b.integration && a.embedId == b.embedId
      && a.channelId == b.channelId && a.status == b.status && a.routeId == b.routeId
      && a.sourceVersion == b.sourceVersion && a.contentLatency == b.contentLatency
      && a.alternative?.latency == b.alternative?.latency
      && a.alternative?.routeId == b.alternative?.routeId && a.chosen == b.chosen
      && a.configReadAt == b.configReadAt
  }

  public init(
    release: String, integration: String, embedId: String, channelId: String?,
    status: PlayerStatus, routeId: String?, sourceVersion: String?, contentLatency: Latency?,
    alternative: (latency: Latency, routeId: String)?, chosen: Latency?, configReadAt: Double?
  ) {
    self.release = release
    self.integration = integration
    self.embedId = embedId
    self.channelId = channelId
    self.status = status
    self.routeId = routeId
    self.sourceVersion = sourceVersion
    self.contentLatency = contentLatency
    self.alternative = alternative
    self.chosen = chosen
    self.configReadAt = configReadAt
  }

  /// The diagnostics for a player in `state`.
  public static func of(
    state: PlayerState?, release: String, embedId: String, channel: String?,
    configReadAt: Double?
  ) -> PlayerDiagnostics {
    let choices = state.flatMap(Reducer.choicesOf)
    return PlayerDiagnostics(
      release: release, integration: "app", embedId: embedId,
      channelId: state?.config?.value.channelId ?? channel, status: state?.status ?? .idle,
      routeId: state?.current?.routeId, sourceVersion: state?.current?.sourceVersion,
      contentLatency: state?.config?.value.now.latency,
      alternative: choices.map { ($0.alternative.latency, $0.alternative.routeId) },
      chosen: choices?.chosen, configReadAt: configReadAt)
  }
}

/// This library's release, which diagnostics name.
public let spinePlayerRelease = "0.1.3"
