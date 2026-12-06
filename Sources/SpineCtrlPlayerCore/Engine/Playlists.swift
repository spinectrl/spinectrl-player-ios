import Foundation

/// Reads HLS playlists as the engine receives them, a port of
/// `packages/player-dolby/src/engine/playlists.ts`: what a media playlist says about its delivery,
/// which renditions a multivariant playlist offers, and a playlist's identity.
public enum Playlists {
  static let attributePattern = try! NSRegularExpression(pattern: "([A-Z0-9-]+)=(\"[^\"]*\"|[^,]*)")

  /// A tag's attribute list, `KEY=value,KEY="quoted, value"`, with quotes removed.
  public static func parseAttributes(_ list: String) -> [String: String] {
    var attributes: [String: String] = [:]
    let range = NSRange(list.startIndex..., in: list)
    for match in attributePattern.matches(in: list, range: range) {
      guard let key = Range(match.range(at: 1), in: list),
        let raw = Range(match.range(at: 2), in: list)
      else { continue }
      let value = String(list[raw])
      attributes[String(list[key])] =
        value.hasPrefix("\"") ? String(value.dropFirst().dropLast()) : value
    }
    return attributes
  }

  /// `Number(value)`, or nil for an empty or unreadable one.
  static func numberOrNull(_ value: String?) -> Double? {
    guard let value else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return nil }
    guard let number = Double(trimmed), number.isFinite else { return nil }
    return number
  }

  static func tagValue(_ line: String, _ tag: String) -> String? {
    line.hasPrefix("\(tag):") ? String(line.dropFirst(tag.count + 1)) : nil
  }

  public struct Encryption: Equatable, Sendable {
    public let method: String
    public let keyFormat: String?
  }

  public struct MediaFacts: Equatable, Sendable {
    public let live: Bool
    public let lowLatency: Bool
    public let targetDuration: Double
    public let partTarget: Double?
    public let partHoldBack: Double?
    public let holdBack: Double?
    public let canBlockReload: Bool
    public let preloadHint: Bool
    public let canSkipUntil: Double?
    public let windowSeconds: Double
    public let segmentCount: Int
    public let programDateTime: Bool
    public let discontinuities: Int
    public let dateRanges: Int
    public let scte35: Int
    public let encryption: Encryption?
    public let version: Double?
    public let independentSegments: Bool
    public let startOffset: Double?
  }

  public struct MediaPlaylist: Equatable, Sendable {
    public let head: PlaylistHead?
    public let facts: MediaFacts
    /// The newest segment's end by its program date time, epoch milliseconds.
    public let newestEnd: Double?
    public let segments: [(uri: String, duration: Double)]

    public static func == (a: MediaPlaylist, b: MediaPlaylist) -> Bool {
      a.head == b.head && a.facts == b.facts && a.newestEnd == b.newestEnd
        && a.segments.map(\.uri) == b.segments.map(\.uri)
        && a.segments.map(\.duration) == b.segments.map(\.duration)
    }
  }

  /// A media playlist's facts, or nil when the text isn't one.
  public static func parseMediaPlaylist(_ text: String) -> MediaPlaylist? {
    guard CdnGuards.targetDurationTag.matches(text) else { return nil }
    var targetDuration = 0.0
    var partTarget: Double?
    var partHoldBack: Double?
    var holdBack: Double?
    var canBlockReload = false
    var canSkipUntil: Double?
    var preloadHint = false
    var programDateTime = false
    var discontinuities = 0
    var dateRanges = 0
    var scte35 = 0
    var encryption: Encryption?
    var version: Double?
    var independentSegments = false
    var startOffset: Double?
    var ended = false
    var parts = false
    var segments: [(uri: String, duration: Double)] = []
    var duration: Double?
    // nil: no date for this segment; .some(nil): a date that didn't parse.
    var date: Double??
    var end: Double?
    for raw in text.components(separatedBy: "\n") {
      let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if line.isEmpty { continue }
      if !line.hasPrefix("#") {
        segments.append((line, duration ?? 0))
        let start: Double? = date == nil ? end : date!
        end = start == nil || duration == nil ? nil : start! + duration! * 1000
        duration = nil
        date = nil
        continue
      }
      if let v = tagValue(line, "#EXTINF") {
        duration = numberOrNull(v.split(separator: ",", omittingEmptySubsequences: false).first.map(String.init))
      } else if let v = tagValue(line, "#EXT-X-TARGETDURATION") {
        targetDuration = numberOrNull(v) ?? 0
      } else if let v = tagValue(line, "#EXT-X-PROGRAM-DATE-TIME") {
        programDateTime = true
        date = .some(parseInstant(v))
      } else if let v = tagValue(line, "#EXT-X-PART-INF") {
        partTarget = numberOrNull(parseAttributes(v)["PART-TARGET"])
      } else if let v = tagValue(line, "#EXT-X-SERVER-CONTROL") {
        let attributes = parseAttributes(v)
        partHoldBack = numberOrNull(attributes["PART-HOLD-BACK"])
        holdBack = numberOrNull(attributes["HOLD-BACK"])
        canBlockReload = attributes["CAN-BLOCK-RELOAD"] == "YES"
        canSkipUntil = numberOrNull(attributes["CAN-SKIP-UNTIL"])
      } else if line.hasPrefix("#EXT-X-PART:") {
        parts = true
      } else if line.hasPrefix("#EXT-X-PRELOAD-HINT:") {
        preloadHint = true
      } else if line == "#EXT-X-DISCONTINUITY" {
        discontinuities += 1
      } else if let v = tagValue(line, "#EXT-X-DATERANGE") {
        dateRanges += 1
        let attributes = parseAttributes(v)
        if attributes["SCTE35-OUT"] != nil || attributes["SCTE35-IN"] != nil
          || attributes["SCTE35-CMD"] != nil
        {
          scte35 += 1
        }
      } else if let v = tagValue(line, "#EXT-X-KEY") {
        let attributes = parseAttributes(v)
        let method = attributes["METHOD"] ?? "NONE"
        if method != "NONE" && encryption == nil {
          encryption = Encryption(method: method, keyFormat: attributes["KEYFORMAT"])
        }
      } else if let v = tagValue(line, "#EXT-X-VERSION") {
        version = numberOrNull(v)
      } else if line == "#EXT-X-INDEPENDENT-SEGMENTS" {
        independentSegments = true
      } else if let v = tagValue(line, "#EXT-X-START") {
        startOffset = numberOrNull(parseAttributes(v)["TIME-OFFSET"])
      } else if line == "#EXT-X-ENDLIST" {
        ended = true
      }
    }
    let windowSeconds = segments.reduce(0) { $0 + $1.duration }
    return MediaPlaylist(
      head: CdnGuards.playlistHead(text),
      facts: MediaFacts(
        live: !ended, lowLatency: parts || (partTarget != nil && partTarget! > 0),
        targetDuration: targetDuration, partTarget: partTarget, partHoldBack: partHoldBack,
        holdBack: holdBack, canBlockReload: canBlockReload, preloadHint: preloadHint,
        canSkipUntil: canSkipUntil, windowSeconds: windowSeconds, segmentCount: segments.count,
        programDateTime: programDateTime, discontinuities: discontinuities,
        dateRanges: dateRanges, scte35: scte35, encryption: encryption, version: version,
        independentSegments: independentSegments, startOffset: startOffset),
      newestEnd: end, segments: segments)
  }

  /// One `#EXT-X-STREAM-INF` rendition.
  public struct Variant: Equatable, Sendable {
    public let bandwidth: Double
    public let averageBandwidth: Double?
    public let width: Double?
    public let height: Double?
    public let frameRate: Double?
    public let codecs: String?
    public let videoRange: String?
    public let hdcpLevel: String?
    public let score: Double?
  }

  public struct MediaRendition: Equatable, Sendable {
    public let type: String
    public let name: String?
    public let language: String?
    public let channels: String?
    public let isDefault: Bool
    public let forced: Bool
    public let instreamId: String?
  }

  public struct MultivariantFacts: Equatable, Sendable {
    public let version: Double?
    public let independentSegments: Bool
    public let renditions: [MediaRendition]
    public let iFramePlaylists: Int
    public let contentSteering: Bool
    public let sessionData: [String]
  }

  public struct Multivariant: Equatable, Sendable {
    public let facts: MultivariantFacts
    public let variants: [Variant]
  }

  static let streamInfTag = lineRegex("^#EXT-X-STREAM-INF:")

  /// A multivariant playlist's renditions and facts, or nil when the text isn't one.
  public static func parseMultivariant(_ text: String) -> Multivariant? {
    guard streamInfTag.matches(text) else { return nil }
    var variants: [Variant] = []
    var renditions: [MediaRendition] = []
    var sessionData: [String] = []
    var version: Double?
    var independentSegments = false
    var iFramePlaylists = 0
    var contentSteering = false
    for raw in text.components(separatedBy: "\n") {
      let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if let v = tagValue(line, "#EXT-X-STREAM-INF") {
        let a = parseAttributes(v)
        let size = (a["RESOLUTION"] ?? "").split(separator: "x", omittingEmptySubsequences: false)
          .map { numberOrNull(String($0)) }
        variants.append(
          Variant(
            bandwidth: numberOrNull(a["BANDWIDTH"]) ?? 0,
            averageBandwidth: numberOrNull(a["AVERAGE-BANDWIDTH"]),
            width: size.first ?? nil, height: size.count > 1 ? size[1] : nil,
            frameRate: numberOrNull(a["FRAME-RATE"]), codecs: a["CODECS"],
            videoRange: a["VIDEO-RANGE"], hdcpLevel: a["HDCP-LEVEL"], score: numberOrNull(a["SCORE"])))
      } else if let v = tagValue(line, "#EXT-X-MEDIA") {
        let a = parseAttributes(v)
        if let type = a["TYPE"], ["AUDIO", "SUBTITLES", "CLOSED-CAPTIONS"].contains(type) {
          renditions.append(
            MediaRendition(
              type: type, name: a["NAME"], language: a["LANGUAGE"], channels: a["CHANNELS"],
              isDefault: a["DEFAULT"] == "YES", forced: a["FORCED"] == "YES",
              instreamId: a["INSTREAM-ID"]))
        }
      } else if line.hasPrefix("#EXT-X-I-FRAME-STREAM-INF:") {
        iFramePlaylists += 1
      } else if line.hasPrefix("#EXT-X-CONTENT-STEERING:") {
        contentSteering = true
      } else if let v = tagValue(line, "#EXT-X-SESSION-DATA") {
        if let id = parseAttributes(v)["DATA-ID"] { sessionData.append(id) }
      } else if let v = tagValue(line, "#EXT-X-VERSION") {
        version = numberOrNull(v)
      } else if line == "#EXT-X-INDEPENDENT-SEGMENTS" {
        independentSegments = true
      }
    }
    return Multivariant(
      facts: MultivariantFacts(
        version: version, independentSegments: independentSegments, renditions: renditions,
        iFramePlaylists: iFramePlaylists, contentSteering: contentSteering,
        sessionData: sessionData),
      variants: variants)
  }

  /// A playlist that came from a redirect, with each URI it lists, its URI lines and each tag's
  /// `URI` attribute, placed where the redirect ended (`answered`) rather than where it was asked
  /// for (`asked`): a relative URI resolves against `answered`, and an absolute one in `asked`'s
  /// folder moves to `answered`'s folder. The rest of the text stays as it is.
  ///
  /// Dolby's discovery answers a distribution's HLS URL with a redirect to its CDN, whose
  /// playlists list relative URIs, and Dolby has nothing at them under discovery's folder (404).
  /// THEOplayer iOS resolves them against the URL it asked for before its interceptor sees the
  /// text, so they arrive absolute, in discovery's folder; AVFoundation would do the same with
  /// relative ones.
  public static func redirected(_ text: String, asked: URL, answered: URL) -> String {
    let askedFolder = URL(string: "./", relativeTo: asked)?.absoluteString
    let answeredFolder = URL(string: "./", relativeTo: answered)?.absoluteString
    func place(_ uri: String) -> String {
      if let askedFolder, let answeredFolder, uri.hasPrefix(askedFolder) {
        return answeredFolder + uri.dropFirst(askedFolder.count)
      }
      return URL(string: uri, relativeTo: answered)?.absoluteString ?? uri
    }
    var lines = text.components(separatedBy: "\n")
    for index in lines.indices {
      let line = lines[index]
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty { continue }
      if !trimmed.hasPrefix("#") {
        lines[index] = place(trimmed) + (line.hasSuffix("\r") ? "\r" : "")
        continue
      }
      guard let start = line.range(of: "URI=\""),
        let end = line[start.upperBound...].firstIndex(of: "\"")
      else { continue }
      let uri = String(line[start.upperBound..<end])
      lines[index] = String(line[..<start.upperBound]) + place(uri) + String(line[end...])
    }
    return lines.joined(separator: "\n")
  }

  /// A playlist's or segment's identity: its URL without the fragment, the media token, LL-HLS's
  /// reload directives or the parameters named in `ignoring`, its other query parameters sorted.
  /// The rest of the query stays, since a CDN may tell renditions on one path apart by it.
  public static func playlistKey(_ url: String, ignoring: Set<String> = []) -> String {
    guard let components = URLComponents(string: url), let scheme = components.scheme,
      components.host != nil
    else { return url }
    let kept = SearchParams(components.percentEncodedQuery ?? "").pairs.enumerated()
      .filter {
        !$0.element.0.hasPrefix("_HLS_") && $0.element.0 != "token" && !ignoring.contains($0.element.0)
      }
      .sorted { a, b in
        a.element.0 == b.element.0 ? a.offset < b.offset : Array(a.element.0.utf16).lexicographicallyPrecedes(b.element.0.utf16)
      }
      .map(\.element)
    var params = SearchParams("")
    for (name, value) in kept { params.append(name, value) }
    let query = params.serialized
    let origin = "\(scheme.lowercased())://\(Credentials.hostOf(components).lowercased())"
    let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
    return "\(origin)\(path)\(query.isEmpty ? "" : "?\(query)")"
  }
}
