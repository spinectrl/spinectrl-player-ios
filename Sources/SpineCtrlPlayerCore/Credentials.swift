import Foundation

/// How a route's credentials reach its media requests, a port of
/// `packages/player-dolby/src/credentials.ts`, with what iOS adds:
///
/// - **A Dolby HESP source:** THEOplayer's own `theoLive.authToken`, renewed in place.
/// - **A Dolby HLS source:** the token as `Authorization: Bearer` on each playlist request to
///   Dolby's own domain and its subdomains over `https`, and to the source's own origin exactly
///   (scheme, host and port). iOS lets the player reach playlists only (`MediaPlaylistInterceptor`),
///   never segments, so each media playlist's URIs there also carry the token as Dolby's `token`
///   query parameter (`playlistURL(_:_:)`): segments carry the token current when they were first
///   listed.
/// - **A signed third-party source:** its query on the playlist URL, and on each later playlist
///   request in the playlist's folder; each media playlist's URIs in that folder are rewritten to
///   carry it too, so segments listed after a renewal carry the renewed query.
///
/// Either way a segment already listed keeps the URI it was first listed with for a while after a
/// renewal (`rewritePlaylist(_:base:auth:listed:now:)`), as HLS requires.
public enum RequestAuth: Equatable, Sendable {
  /// A Dolby HLS source's token, for its own origin (nil where its URL has none) and Dolby's domain.
  case bearer(source: RequestOrigin?, token: String)
  case query(origin: RequestOrigin, folder: String, query: String)
}

/// Where a request goes with its route's credentials: its URL, a signed query on it, and its
/// headers, a bearer token among them. Its description never shows either.
public struct AuthorizedRequest: Equatable, Sendable {
  public let url: String
  public let headers: [String: String]
}

/// A URL's origin as the credentials compare it: its scheme, its host lowercased, and its
/// effective port. A URL without an `http` or `https` scheme, or without a host, has none, and so
/// matches nothing: an unreadable host never compares equal to another.
public struct RequestOrigin: Equatable, Sendable {
  public let scheme: String
  public let host: String
  public let port: Int

  public init?(_ components: URLComponents) {
    guard let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
      let host = components.host?.lowercased(), !host.isEmpty
    else { return nil }
    self.scheme = scheme
    self.host = host
    self.port = components.port ?? (scheme == "https" ? 443 : 80)
  }
}

public enum Credentials {
  /// OptiView Live's hosts, which serve Dolby's media.
  public static let dolbyHosts = ["theo.live"]

  /// The folder a path's signed link opens: everything before its last slash.
  public static func folderOf(_ path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "" }
    return String(path[..<slash])
  }

  /// `URL.host` as JavaScript reads it, for a playlist's identity: the host lowercased, with its
  /// port unless it's the scheme's default. Never for deciding where credentials go
  /// (`RequestOrigin`).
  static func hostOf(_ components: URLComponents) -> String {
    let host = (components.percentEncodedHost ?? "").lowercased()
    guard let port = components.port else { return host }
    let standard = components.scheme == "https" ? 443 : components.scheme == "http" ? 80 : nil
    return port == standard ? host : "\(host):\(port)"
  }

  /// What the requests for `source` carry beyond what THEOplayer does itself.
  public static func requestAuthOf(_ source: PlaybackSource, _ credentials: RouteCredentials?)
    -> RequestAuth?
  {
    guard let credentials else { return nil }
    switch source {
    case .dolbyHesp:
      return nil
    case .dolbyHls(_, _, let url):
      guard case .dolbyToken(let token, _) = credentials else { return nil }
      return .bearer(source: URLComponents(string: url).flatMap(RequestOrigin.init), token: token)
    case .thirdPartyHls(let url):
      guard case .signedQuery(let query, _) = credentials,
        let components = URLComponents(string: url), let origin = RequestOrigin(components)
      else { return nil }
      return .query(origin: origin, folder: folderOf(components.percentEncodedPath), query: query)
    }
  }

  /// Whether a bearer token goes to `target`: the source's own origin exactly, so an `https`
  /// source's token never goes to `http`, or Dolby's own domain and its subdomains, over `https`.
  /// A source host's subdomains aren't its origin.
  static func coversBearer(_ source: RequestOrigin?, _ target: RequestOrigin) -> Bool {
    if let source, target == source { return true }
    return target.scheme == "https"
      && dolbyHosts.contains { target.host == $0 || target.host.hasSuffix(".\($0)") }
  }

  /// Where a request goes with `auth`, or nil where `auth` doesn't cover it.
  public static func authorize(_ auth: RequestAuth, _ url: String) -> AuthorizedRequest? {
    guard var components = URLComponents(string: url) else { return nil }
    switch auth {
    case .bearer(let source, let token):
      guard let target = RequestOrigin(components), coversBearer(source, target) else { return nil }
      return AuthorizedRequest(url: url, headers: ["Authorization": "Bearer \(token)"])
    case .query(let origin, let folder, let query):
      // The origin first, then the folder: a URL whose host can't be read is never in it.
      guard RequestOrigin(components) == origin, folderOf(components.percentEncodedPath) == folder
      else { return nil }
      var params = SearchParams(components.percentEncodedQuery ?? "")
      for (name, value) in SearchParams(query).pairs { params.set(name, value) }
      let serialized = params.serialized
      components.percentEncodedQuery = serialized.isEmpty ? nil : serialized
      return AuthorizedRequest(url: components.string ?? url, headers: [:])
    }
  }

  /// A source's URL as the player first loads it: a signed source's carries its query.
  public static func sourceUrlOf(_ source: PlaybackSource, _ credentials: RouteCredentials?)
    -> String
  {
    switch source {
    case .dolbyHesp(_, let dolby): return dolby
    case .dolbyHls(_, _, let url): return url
    case .thirdPartyHls(let url):
      guard case .signedQuery(let query, _) = credentials else { return url }
      return "\(url)\(url.contains("?") ? "&" : "?")\(query)"
    }
  }

  /// The query parameters `auth` writes into `url`, whose values change with each renewal: a
  /// signed query's own names (Erstream's `st` and `e`) in its folder, Dolby's `token` where the
  /// token goes. None where `auth` doesn't cover `url`.
  static func signingParameters(_ auth: RequestAuth, _ url: String) -> Set<String> {
    guard let components = URLComponents(string: url), let target = RequestOrigin(components)
    else { return [] }
    switch auth {
    case .bearer(let source, _):
      return coversBearer(source, target) ? ["token"] : []
    case .query(let origin, let folder, let query):
      guard target == origin, folderOf(components.percentEncodedPath) == folder else { return [] }
      return Set(SearchParams(query).pairs.map(\.0))
    }
  }

  /// A playlist's or segment's identity while `auth` reaches it (`Playlists.playlistKey`), the
  /// same before and after a renewal: without the parameters `auth` writes into it, which the CDN
  /// may copy into what it lists, as Erstream does with `st` and `e`. Its path and the rest of its
  /// query still tell renditions and segments apart.
  public static func identityOf(_ url: String, _ auth: RequestAuth?) -> String {
    Playlists.playlistKey(url, ignoring: auth.map { signingParameters($0, url) } ?? [])
  }

  /// Where a URI a media playlist lists goes on iOS, which can't add headers to segment requests:
  /// a signed source's in its folder with the current query, a Dolby HLS source's on Dolby's hosts
  /// with the token as Dolby's `token` parameter. Nil where `auth` doesn't cover it.
  public static func playlistURL(_ auth: RequestAuth, _ url: String) -> String? {
    switch auth {
    case .query:
      return authorize(auth, url)?.url
    case .bearer(let source, let token):
      guard var components = URLComponents(string: url), let target = RequestOrigin(components),
        coversBearer(source, target)
      else { return nil }
      var params = SearchParams(components.percentEncodedQuery ?? "")
      params.set("token", token)
      components.percentEncodedQuery = params.serialized
      return components.string
    }
  }

  /// A media playlist with each URI `auth` covers made absolute and carrying the credentials:
  /// segment lines, and the `URI` attributes of `EXT-X-MAP`, `EXT-X-KEY`, `EXT-X-PART` and
  /// `EXT-X-PRELOAD-HINT`. Other URIs, and the rest of the text, stay as they are.
  public static func rewritePlaylist(_ text: String, base: URL, auth: RequestAuth) -> String {
    rewritePlaylist(text, base: base, auth: auth, listed: ListedURIs(), now: 0).text
  }

  /// How long a segment's URI keeps the credentials it was first listed with: no longer than the
  /// minute a session renews before its credentials expire (a Dolby token, a signed link's `e`),
  /// so a kept URI never carries expired ones. A live playlist's window (50 s at Dolby) passes
  /// within it.
  public static let LISTED_KEEP_MS: Double = 60_000

  /// What each segment URI of one media playlist was rewritten to, by its identity
  /// (`identityOf`, which leaves out the parameters the credentials write: Dolby's `token`, a
  /// signed query's `st` and `e`), and when.
  public struct ListedURIs: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
      let url: String
      let at: Double
    }
    var entries: [String: Entry] = [:]
    public init() {}
    public var count: Int { entries.count }
  }

  /// `rewritePlaylist`, with each segment's URI, and each part's, kept as it was first rewritten
  /// (`listed`) for `LISTED_KEEP_MS`: HLS requires a listed segment's URI to stay the same from one
  /// reload to the next, so a renewal reaches the segments listed after it. AVFoundation stalled
  /// for 8 s just after a renewal while every listed URI changed. `EXT-X-MAP` and `EXT-X-KEY` URIs
  /// always carry the current credentials, since a player may ask for them again long after. The
  /// returned `listed` holds this playlist's segments alone.
  public static func rewritePlaylist(
    _ text: String, base: URL, auth: RequestAuth, listed: ListedURIs, now: Double
  ) -> (text: String, listed: ListedURIs) {
    var next = ListedURIs()
    func rewrite(_ uri: String, keep: Bool) -> String? {
      guard let absolute = URL(string: uri, relativeTo: base)?.absoluteString else { return nil }
      guard keep else { return playlistURL(auth, absolute) }
      // The credentials' own parameters left out: Dolby, and Erstream, copy the renewed ones into
      // what they list, and a segment listed again is still the same segment.
      let key = identityOf(absolute, auth)
      if let entry = listed.entries[key], now - entry.at < LISTED_KEEP_MS {
        next.entries[key] = entry
        return entry.url
      }
      guard let url = playlistURL(auth, absolute) else { return nil }
      next.entries[key] = ListedURIs.Entry(url: url, at: now)
      return url
    }
    let tags = ["#EXT-X-MAP:", "#EXT-X-KEY:", "#EXT-X-PART:", "#EXT-X-PRELOAD-HINT:"]
    let kept = ["#EXT-X-PART:", "#EXT-X-PRELOAD-HINT:"]
    var lines = text.components(separatedBy: "\n")
    for index in lines.indices {
      let line = lines[index]
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty { continue }
      if !trimmed.hasPrefix("#") {
        if let rewritten = rewrite(trimmed, keep: true) {
          lines[index] = rewritten + (line.hasSuffix("\r") ? "\r" : "")
        }
        continue
      }
      guard tags.contains(where: { trimmed.hasPrefix($0) }),
        let start = line.range(of: "URI=\""),
        let end = line[start.upperBound...].firstIndex(of: "\"")
      else { continue }
      let uri = String(line[start.upperBound..<end])
      if let rewritten = rewrite(uri, keep: kept.contains(where: { trimmed.hasPrefix($0) })) {
        lines[index] = String(line[..<start.upperBound]) + rewritten + String(line[end...])
      }
    }
    return (lines.joined(separator: "\n"), next)
  }
}

/// `URLSearchParams`, as the web reads, sets and writes a query: form-decoded pairs, `set`
/// replacing the first of a name and dropping the rest, and form-encoded output.
struct SearchParams {
  private(set) var pairs: [(String, String)]

  init(_ query: String) {
    let text = query.hasPrefix("?") ? String(query.dropFirst()) : query
    pairs = text.split(separator: "&", omittingEmptySubsequences: true).map { part in
      let piece = String(part)
      if let equals = piece.firstIndex(of: "=") {
        return (
          Self.decode(String(piece[..<equals])), Self.decode(String(piece[piece.index(after: equals)...]))
        )
      }
      return (Self.decode(piece), "")
    }
  }

  mutating func append(_ name: String, _ value: String) { pairs.append((name, value)) }

  mutating func set(_ name: String, _ value: String) {
    guard let first = pairs.firstIndex(where: { $0.0 == name }) else {
      pairs.append((name, value))
      return
    }
    pairs[first].1 = value
    var index = pairs.index(after: first)
    while index < pairs.endIndex {
      if pairs[index].0 == name { pairs.remove(at: index) } else { index = pairs.index(after: index) }
    }
  }

  var serialized: String {
    pairs.map { "\(Self.encode($0.0))=\(Self.encode($0.1))" }.joined(separator: "&")
  }

  static func decode(_ text: String) -> String {
    let spaced = text.replacingOccurrences(of: "+", with: " ")
    var bytes: [UInt8] = []
    let utf8 = Array(spaced.utf8)
    var index = 0
    while index < utf8.count {
      if utf8[index] == 0x25, index + 2 < utf8.count,
        let byte = UInt8(String(decoding: utf8[(index + 1)...(index + 2)], as: UTF8.self), radix: 16)
      {
        bytes.append(byte)
        index += 3
      } else {
        bytes.append(utf8[index])
        index += 1
      }
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  static func encode(_ text: String) -> String {
    var output = ""
    for byte in text.utf8 {
      switch byte {
      case 0x20: output.append("+")
      case 0x2A, 0x2D, 0x2E, 0x5F, 0x30...0x39, 0x41...0x5A, 0x61...0x7A:
        output.unicodeScalars.append(Unicode.Scalar(byte))
      default: output.append(String(format: "%%%02X", byte))
      }
    }
    return output
  }
}
