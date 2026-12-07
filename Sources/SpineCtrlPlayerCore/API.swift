import Foundation

/// The player's requests to the playback API, a port of `packages/player-sdk/src/api.ts` on
/// URLSession. Each answer is checked before anything acts on it, and comes with the server's
/// time, so a device's wrong clock never moves when the player asks again. Unlike a browser, the
/// app keeps no HTTP cache of its own here: the player sends the ETag of the config it holds
/// (`If-None-Match`) and acts on a 304 itself.

/// What the transport answers: the status, the headers by lowercase name, and the body.
public struct HTTPResponse: Sendable {
  public let status: Int
  public let headers: [String: String]
  public let body: Data

  public init(status: Int, headers: [String: String], body: Data) {
    self.status = status
    self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
    self.body = body
  }

  public func header(_ name: String) -> String? { headers[name.lowercased()] }
  public var ok: Bool { (200...299).contains(status) }
}

/// Sends a request; throws where nothing answered. Replaceable for tests.
public typealias HTTPTransport = @Sendable (URLRequest) async throws -> HTTPResponse

public enum ConfigResult: Equatable, Sendable {
  case loaded(config: PlayerConfig, etag: String?, serverNow: Double?)
  /// The config the player holds is still current (304).
  case unchanged(serverNow: Double?)
  case refused(reason: ConfigRefusal, serverNow: Double?)
  /// Not answered, or answered with something the player can't use.
  case failed
}

public enum SessionResult: Equatable, Sendable {
  case opened(session: PlaybackSession, serverNow: Double?)
  case refused(reason: SessionRefusal)
  case failed
}

/// What the reducer's `openSession` asks for.
public struct SessionRequest: Equatable, Sendable {
  public let channelId: String
  /// How the grant names the channel: its slug, or its ID while it has none.
  public let channel: String
  public let renew: String?
  public let grant: Bool

  public init(channelId: String, channel: String, renew: String?, grant: Bool) {
    self.channelId = channelId
    self.channel = channel
    self.renew = renew
    self.grant = grant
  }
}

public enum PlaybackAPI {
  public static let prefix = "/v1"

  /// The app's own session: no cookies, no cache, so the player's ETag decides what's current.
  static let urlSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.urlCache = nil
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    return URLSession(configuration: configuration)
  }()

  public static let urlSessionTransport: HTTPTransport = { request in
    let (data, response) = try await urlSession.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    var headers: [String: String] = [:]
    for (key, value) in http.allHeaderFields {
      if let key = key as? String, let value = value as? String { headers[key.lowercased()] = value }
    }
    return HTTPResponse(status: http.statusCode, headers: headers, body: data)
  }

  private static let httpDate: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return formatter
  }()

  /// When the server answered, in epoch milliseconds: its `Date`, plus the `Age` an edge kept the
  /// answer for. Nil without a `Date`.
  public static func serverTime(_ headers: [String: String]) -> Double? {
    guard let text = headers["date"], let date = httpDate.date(from: text) else { return nil }
    let age = Double(headers["age"]?.trimmingCharacters(in: .whitespaces) ?? "0") ?? 0
    return date.timeIntervalSince1970 * 1_000 + (age.isFinite && age > 0 ? age * 1_000 : 0)
  }

  /// The embed ID, with its `emb_` prefix, from one written with or without it.
  public static func fullEmbedId(_ embedId: String) -> String {
    isTypeIdSuffix(embedId) ? "emb_\(embedId)" : embedId
  }

  private static func isTypeIdSuffix(_ text: String) -> Bool {
    Guards.isTypeId("x", "x_" + text)
  }

  /// Which channel to ask for: an ID as `channelId`, a slug as `channel`, or none.
  public static func channelQuery(_ channel: String?) -> [URLQueryItem] {
    guard let channel, !channel.isEmpty else { return [] }
    return Guards.isTypeId("chan", channel)
      ? [URLQueryItem(name: "channelId", value: channel)]
      : [URLQueryItem(name: "channel", value: channel)]
  }

  /// Whether the app asking for `asked`, by slug or ID, asks for the channel the player is on.
  public static func isChannelPlaying(
    _ asked: String, playing: PlayerConfig?, pending: String?
  ) -> Bool {
    guard let playing else { return asked == pending }
    return asked == playing.channelId || asked == playing.channelSlug
  }

  static func base(_ host: String) -> String {
    var trimmed = host
    while trimmed.hasSuffix("/") { trimmed.removeLast() }
    return trimmed
  }

  /// The tag of a refusal's body, if it has one.
  private static func tagOf(_ body: JSONValue?) -> String? { body?["_tag"]?.stringValue }

  /// Reads the embed's config for `channel`, sending the ETag of the one the player holds.
  public static func readConfig(
    host: String, embedId: String, channel: String?, etag: String?, timeout: Double,
    transport: HTTPTransport
  ) async -> ConfigResult {
    guard var components = URLComponents(string: "\(base(host))\(prefix)/player/config") else {
      return .failed
    }
    components.queryItems = [URLQueryItem(name: "embedId", value: embedId)] + channelQuery(channel)
    guard let url = components.url else { return .failed }
    var request = URLRequest(url: url, timeoutInterval: timeout / 1_000)
    request.httpShouldHandleCookies = false
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
    let response: HTTPResponse
    do {
      response = try await transport(request)
    } catch {
      return .failed
    }
    if Task.isCancelled { return .failed }
    let serverNow = serverTime(response.headers)
    if response.status == 304 { return .unchanged(serverNow: serverNow) }
    let body = JSONValue.parse(response.body)
    // The playback API answers only the spec's outcomes, so a refusal names no record.
    if response.status == 403 {
      return .refused(
        reason: tagOf(body) == "PlaybackDisabled" ? .disabled : .forbidden, serverNow: serverNow)
    }
    guard response.ok, let body, Guards.isPlayerConfig(body), let config = PlayerConfig(json: body)
    else { return .failed }
    return .loaded(config: config, etag: response.header("etag"), serverNow: serverNow)
  }

  /// The spec's outcomes a session request may be refused with, by the error's tag.
  static let refusals: [String: SessionRefusal] = [
    "PlaybackForbidden": .forbidden,
    "PlaybackDisabled": .disabled,
    "PlaybackUnauthenticated": .unauthenticated,
    "PlaybackExpired": .expired,
    "PlaybackReplayed": .replayed,
  ]

  /// Opens a session for the embed, or renews one: with a grant from `grants` where the site asks
  /// for one, and none otherwise, calling `granted` once it has the grant, and with which player
  /// asks (`client`), for telemetry. No provider, or none from it, is `noGrant`.
  public static func openSession(
    host: String, embedId: String, request: SessionRequest, timeout: Double,
    grants: GrantProvider?, transport: HTTPTransport, client: PlayerClient? = nil,
    granted: @escaping @MainActor () -> Void = {}
  ) async -> SessionResult {
    var grant: String?
    if request.grant {
      guard let grants else { return .refused(reason: .noGrant) }
      let given = await grants(
        GrantRequest(
          embedId: embedId, channel: request.channel,
          reason: request.renew == nil ? .start : .renew))
      if Task.isCancelled { return .failed }
      guard let given, !given.isEmpty else { return .refused(reason: .noGrant) }
      await granted()
      grant = given
    }
    let path = request.renew == nil ? "/playback/sessions" : "/playback/sessions/renew"
    var body: [String: JSONValue] =
      request.renew.map { ["session": .string($0)] }
      ?? ["embedId": .string(embedId), "channelId": .string(request.channelId)]
    if let grant { body["grant"] = .string(grant) }
    if let client { body["client"] = client.json }
    guard let url = URL(string: "\(base(host))\(prefix)\(path)"),
      let data = try? JSONEncoder().encode(JSONValue.object(body))
    else { return .failed }
    var urlRequest = URLRequest(url: url, timeoutInterval: timeout / 1_000)
    urlRequest.httpMethod = "POST"
    urlRequest.httpShouldHandleCookies = false
    urlRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
    urlRequest.httpBody = data
    let response: HTTPResponse
    do {
      response = try await transport(urlRequest)
    } catch {
      return .failed
    }
    if Task.isCancelled { return .failed }
    guard let answer = JSONValue.parse(response.body) else { return .failed }
    if !response.ok {
      guard let tag = tagOf(answer), let reason = refusals[tag] else { return .failed }
      return .refused(reason: reason)
    }
    guard Guards.isPlaybackSession(answer), let session = PlaybackSession(json: answer) else {
      return .failed
    }
    return .opened(session: session, serverNow: serverTime(response.headers))
  }
}
