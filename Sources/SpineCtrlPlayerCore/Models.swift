import Foundation

/// What the player receives from the playback API (`packages/contracts/src/playback.ts`), typed. Each
/// is read from JSON only once the guards (`Guards.swift`) have accepted it, so reading never fails
/// on a value the guards let through.

/// A route's latency, as the schedule names it.
public enum Latency: String, Equatable, Sendable, CaseIterable {
  case lowLatency
  case standard
}

/// What a session needs: a customer's grant, the player's own, or nothing.
public enum Protection: String, Equatable, Sendable {
  case customerGrants
  case playerGrants
  case off
}

/// Where a route's media is.
public enum PlaybackSource: Equatable, Sendable {
  case dolbyHesp(distributionId: String, dolbyDistributionId: String)
  case dolbyHls(distributionId: String, dolbyDistributionId: String, url: String)
  case thirdPartyHls(url: String)

  public var tag: String {
    switch self {
    case .dolbyHesp: return "DolbyHesp"
    case .dolbyHls: return "DolbyHls"
    case .thirdPartyHls: return "ThirdPartyHls"
    }
  }
}

/// What a route's media requests carry: a Dolby media token, or a CDN's signed query. Never shown
/// to the app, its analytics or a log.
public enum RouteCredentials: Equatable, Sendable {
  case dolbyToken(token: String, expiresAt: String)
  case signedQuery(query: String, expiresAt: String)

  public var expiresAt: String {
    switch self {
    case .dolbyToken(_, let expiresAt), .signedQuery(_, let expiresAt): return expiresAt
    }
  }
}

public struct PlaybackRoute: Equatable, Sendable {
  public let id: String
  public let source: PlaybackSource
  public let credentials: RouteCredentials?
}

public struct SessionAlternative: Equatable, Sendable {
  public let latency: Latency
  public let route: PlaybackRoute
}

/// What a session plays now, with the route's source where something plays.
public enum SessionPlayback: Equatable, Sendable {
  case playing(latency: Latency, route: PlaybackRoute, alternative: SessionAlternative?, until: String?)
  case fallingBack(wanted: Latency, latency: Latency, route: PlaybackRoute, until: String?)
  case offAir(until: String?)
  case unavailable(until: String?)
}

public struct MediaCredentials: Equatable, Sendable {
  public let token: String
  public let expiresAt: String
}

public struct SessionRenewal: Equatable, Sendable {
  public let token: String
  public let renewAfter: String
  public let expiresAt: String
}

/// A viewing session, as the config carries it or the session endpoint answers it.
public struct PlaybackSession: Equatable, Sendable {
  public let customerId: String
  public let siteId: String
  public let assignmentId: String
  public let channelId: String
  public let revision: Int
  public let playback: SessionPlayback
  public let credentials: MediaCredentials?
  public let renewal: SessionRenewal?
}

/// The other latency's route, which a viewer may pick instead.
public struct PlaybackAlternative: Equatable, Sendable {
  public let latency: Latency
  public let routeId: String
  public let sourceVersion: String
}

/// What a site plays of a channel now, without credentials or stream URLs.
public enum PlaybackNow: Equatable, Sendable {
  case playing(
    latency: Latency, routeId: String, sourceVersion: String, streamDown: Bool,
    alternative: PlaybackAlternative?, until: String?)
  case fallingBack(
    wanted: Latency, latency: Latency, routeId: String, sourceVersion: String, streamDown: Bool,
    until: String?)
  case offAir(until: String?)
  case unavailable(until: String?)

  public var until: String? {
    switch self {
    case .playing(_, _, _, _, _, let until), .fallingBack(_, _, _, _, _, let until),
      .offAir(let until), .unavailable(let until):
      return until
    }
  }

  public var tag: String {
    switch self {
    case .playing: return "Playing"
    case .fallingBack: return "FallingBack"
    case .offAir: return "OffAir"
    case .unavailable: return "Unavailable"
    }
  }

  /// The latency of what plays, or nil where nothing does.
  public var latency: Latency? {
    switch self {
    case .playing(let latency, _, _, _, _, _), .fallingBack(_, let latency, _, _, _, _):
      return latency
    case .offAir, .unavailable: return nil
    }
  }
}

public struct ConfigRefresh: Equatable, Sendable {
  public let intervalSeconds: Int
  public let spreadSeconds: Int
}

/// A channel a viewer may switch to in the channel selector.
public struct PlayerChannel: Equatable, Sendable {
  public let id: String
  public let slug: String?
  public let name: String
}

/// THEOplayer's licences for an app's native players, one per platform, each nil where Spine has
/// none for it. A native licence names no app, so one serves every app on its platform.
public struct NativeLicenses: Equatable, Sendable {
  public let android: String?
  public let ios: String?
}

/// The embed's public configuration (`GET /v1/player/config`).
public struct PlayerConfig: Equatable, Sendable {
  public let channelId: String
  public let channelSlug: String?
  public let protection: Protection
  public let revision: Int
  public let now: PlaybackNow
  public var session: PlaybackSession?
  public let refresh: ConfigRefresh
  /// How the site's players play unless the app says otherwise, as sent: `PlayerSettings` reads it.
  public let playerDefaults: JSONValue?
  public let channels: [PlayerChannel]
  /// A website's THEOplayer licence; nil for an app, whose native players take `nativeLicenses`.
  public let license: String?
  /// An app's licences for its native players; nil for a website, and from a server before them.
  public let nativeLicenses: NativeLicenses?

  /// THEOplayer's licence for this iOS player: the app's own (`app`) where it passes one, else
  /// iOS's from the config, else the config's `license`, else the app's `fallback` (its
  /// Info.plist's), read only then. An empty one counts as none.
  public func iosLicense(app: String?, fallback: () -> String?) -> String? {
    if let license = [app, nativeLicenses?.ios, license].lazy.compactMap({ $0 }).first(where: { !$0.isEmpty }) {
      return license
    }
    guard let license = fallback(), !license.isEmpty else { return nil }
    return license
  }
}

// MARK: - Reading, once the guards accepted the JSON

extension Latency {
  init?(json: JSONValue?) {
    guard let raw = json?.stringValue, let value = Latency(rawValue: raw) else { return nil }
    self = value
  }
}

extension PlaybackSource {
  init?(json: JSONValue) {
    switch json["_tag"]?.stringValue {
    case "DolbyHesp":
      guard let distribution = json["distributionId"]?.stringValue,
        let dolby = json["dolbyDistributionId"]?.stringValue
      else { return nil }
      self = .dolbyHesp(distributionId: distribution, dolbyDistributionId: dolby)
    case "DolbyHls":
      guard let distribution = json["distributionId"]?.stringValue,
        let dolby = json["dolbyDistributionId"]?.stringValue, let url = json["url"]?.stringValue
      else { return nil }
      self = .dolbyHls(distributionId: distribution, dolbyDistributionId: dolby, url: url)
    case "ThirdPartyHls":
      guard let url = json["url"]?.stringValue else { return nil }
      self = .thirdPartyHls(url: url)
    default:
      return nil
    }
  }

  public var json: JSONValue {
    switch self {
    case .dolbyHesp(let distribution, let dolby):
      return ["_tag": "DolbyHesp", "distributionId": .string(distribution), "dolbyDistributionId": .string(dolby)]
    case .dolbyHls(let distribution, let dolby, let url):
      return [
        "_tag": "DolbyHls", "distributionId": .string(distribution),
        "dolbyDistributionId": .string(dolby), "url": .string(url),
      ]
    case .thirdPartyHls(let url):
      return ["_tag": "ThirdPartyHls", "url": .string(url)]
    }
  }
}

extension RouteCredentials {
  init?(json: JSONValue?) {
    guard let json, json.isRecord, let expiresAt = json["expiresAt"]?.stringValue else { return nil }
    switch json["_tag"]?.stringValue {
    case "DolbyToken":
      guard let token = json["token"]?.stringValue else { return nil }
      self = .dolbyToken(token: token, expiresAt: expiresAt)
    case "SignedQuery":
      guard let query = json["query"]?.stringValue else { return nil }
      self = .signedQuery(query: query, expiresAt: expiresAt)
    default:
      return nil
    }
  }

  public var json: JSONValue {
    switch self {
    case .dolbyToken(let token, let expiresAt):
      return ["_tag": "DolbyToken", "token": .string(token), "expiresAt": .string(expiresAt)]
    case .signedQuery(let query, let expiresAt):
      return ["_tag": "SignedQuery", "query": .string(query), "expiresAt": .string(expiresAt)]
    }
  }
}

extension PlaybackRoute {
  init?(json: JSONValue?) {
    guard let json, let id = json["id"]?.stringValue,
      let sourceJson = json["source"], let source = PlaybackSource(json: sourceJson)
    else { return nil }
    self.init(id: id, source: source, credentials: RouteCredentials(json: json["credentials"]))
  }
}

private func untilOf(_ json: JSONValue) -> String? { json["until"]?.stringValue }

extension SessionPlayback {
  init?(json: JSONValue?) {
    guard let json else { return nil }
    switch json["_tag"]?.stringValue {
    case "Playing":
      guard let latency = Latency(json: json["latency"]), let route = PlaybackRoute(json: json["route"])
      else { return nil }
      var alternative: SessionAlternative?
      if let value = json["alternative"], value.isRecord, let latency = Latency(json: value["latency"]),
        let route = PlaybackRoute(json: value["route"])
      {
        alternative = SessionAlternative(latency: latency, route: route)
      }
      self = .playing(latency: latency, route: route, alternative: alternative, until: untilOf(json))
    case "FallingBack":
      guard let wanted = Latency(json: json["wanted"]), let latency = Latency(json: json["latency"]),
        let route = PlaybackRoute(json: json["route"])
      else { return nil }
      self = .fallingBack(wanted: wanted, latency: latency, route: route, until: untilOf(json))
    case "OffAir": self = .offAir(until: untilOf(json))
    case "Unavailable": self = .unavailable(until: untilOf(json))
    default: return nil
    }
  }
}

extension PlaybackSession {
  /// The session, once `isPlaybackSession` accepted `json`.
  public init?(json: JSONValue) {
    guard let customer = json["customerId"]?.stringValue, let site = json["siteId"]?.stringValue,
      let assignment = json["assignmentId"]?.stringValue,
      let channel = json["channelId"]?.stringValue,
      let revision = json["revision"]?.numberValue.flatMap(Int.init(checking:)),
      let playback = SessionPlayback(json: json["playback"])
    else { return nil }
    var credentials: MediaCredentials?
    if let value = json["credentials"], let token = value["token"]?.stringValue,
      let expiresAt = value["expiresAt"]?.stringValue
    {
      credentials = MediaCredentials(token: token, expiresAt: expiresAt)
    }
    var renewal: SessionRenewal?
    if let value = json["renewal"], let token = value["token"]?.stringValue,
      let renewAfter = value["renewAfter"]?.stringValue,
      let expiresAt = value["expiresAt"]?.stringValue
    {
      renewal = SessionRenewal(token: token, renewAfter: renewAfter, expiresAt: expiresAt)
    }
    self.init(
      customerId: customer, siteId: site, assignmentId: assignment, channelId: channel,
      revision: revision, playback: playback, credentials: credentials, renewal: renewal)
  }
}

extension PlaybackNow {
  init?(json: JSONValue?) {
    guard let json else { return nil }
    let streamDown = json["streamDown"]?.boolValue ?? false
    switch json["_tag"]?.stringValue {
    case "Playing":
      guard let latency = Latency(json: json["latency"]), let route = json["routeId"]?.stringValue,
        let version = json["sourceVersion"]?.stringValue
      else { return nil }
      var alternative: PlaybackAlternative?
      if let value = json["alternative"], value.isRecord, let latency = Latency(json: value["latency"]),
        let routeId = value["routeId"]?.stringValue, let version = value["sourceVersion"]?.stringValue
      {
        alternative = PlaybackAlternative(latency: latency, routeId: routeId, sourceVersion: version)
      }
      self = .playing(
        latency: latency, routeId: route, sourceVersion: version, streamDown: streamDown,
        alternative: alternative, until: untilOf(json))
    case "FallingBack":
      guard let wanted = Latency(json: json["wanted"]), let latency = Latency(json: json["latency"]),
        let route = json["routeId"]?.stringValue, let version = json["sourceVersion"]?.stringValue
      else { return nil }
      self = .fallingBack(
        wanted: wanted, latency: latency, routeId: route, sourceVersion: version,
        streamDown: streamDown, until: untilOf(json))
    case "OffAir": self = .offAir(until: untilOf(json))
    case "Unavailable": self = .unavailable(until: untilOf(json))
    default: return nil
    }
  }
}

extension PlayerConfig {
  /// The config, once `isPlayerConfig` accepted `json`.
  public init?(json: JSONValue) {
    guard let channel = json["channelId"]?.stringValue,
      let protection = json["protection"]?.stringValue.flatMap(Protection.init(rawValue:)),
      // An integer out of range makes the config unusable, as one that fails the guards.
      let revision = json["revision"]?.numberValue.flatMap(Int.init(checking:)),
      let now = PlaybackNow(json: json["now"]),
      let interval = json["refresh"]?["intervalSeconds"]?.numberValue.flatMap(Int.init(checking:)),
      let spread = json["refresh"]?["spreadSeconds"]?.numberValue.flatMap(Int.init(checking:))
    else { return nil }
    var session: PlaybackSession?
    if let value = json["session"], value.isRecord {
      guard let parsed = PlaybackSession(json: value) else { return nil }
      session = parsed
    }
    let channels: [PlayerChannel] = (json["channels"]?.arrayValue ?? []).compactMap { value in
      guard let id = value["id"]?.stringValue, let name = value["name"]?.stringValue else { return nil }
      return PlayerChannel(id: id, slug: value["slug"]?.stringValue, name: name)
    }
    var nativeLicenses: NativeLicenses?
    if let value = json["nativeLicenses"], value.isRecord {
      nativeLicenses = NativeLicenses(android: value["android"]?.stringValue, ios: value["ios"]?.stringValue)
    }
    self.init(
      channelId: channel, channelSlug: json["channelSlug"]?.stringValue, protection: protection,
      revision: revision, now: now, session: session,
      refresh: ConfigRefresh(intervalSeconds: interval, spreadSeconds: spread),
      playerDefaults: json["playerDefaults"], channels: channels,
      license: json["license"]?.stringValue, nativeLicenses: nativeLicenses)
  }
}
