import Foundation

/// Runtime checks for what the player receives, in its JSON form: a port of
/// `packages/player-core/src/guards.ts`. They accept whatever the contracts' Schemas accept, refuse
/// what the player couldn't use, and ignore properties they don't know. `guards.json` in
/// `mobile/conformance/` holds them to the web's verdicts.
public enum Guards {
  /// A session, as `POST /v1/playback/sessions` and its renewal answer it.
  public static func isPlaybackSession(_ value: JSONValue?) -> Bool { isSession(value) }

  /// The config, as `GET /v1/player/config` answers it.
  public static func isPlayerConfig(_ value: JSONValue?) -> Bool {
    guard let value, value.isRecord else { return false }
    let slug = value["channelSlug"]
    return value["schemaVersion"] == .number(1)
      && isId("chan", value["channelId"])
      // A server from before it sends none.
      && (slug == nil || slug == .null || isSlug(slug))
      && isOneOf(["customerGrants", "playerGrants", "off"], value["protection"])
      && isInt(value["revision"])
      && isPlaybackNow(value["now"])
      && (value["session"] == .null || isSession(value["session"]))
      && isRefresh(value["refresh"])
      && isPlayerDefaults(value["playerDefaults"])
      && isChannels(value["channels"])
      && isLicense(value["license"])
      && isNativeLicenses(value["nativeLicenses"])
  }

  // MARK: - The pieces

  static func isString(_ value: JSONValue?) -> Bool { value?.stringValue != nil }

  static func isInt(_ value: JSONValue?, minimum: Double = -9_007_199_254_740_991) -> Bool {
    guard let number = value?.numberValue else { return false }
    return number.isFinite && number.rounded(.towardZero) == number && number >= minimum
  }

  static func isOneOf(_ values: [String], _ value: JSONValue?) -> Bool {
    guard let text = value?.stringValue else { return false }
    return values.contains(text)
  }

  /// Crockford's base32 alphabet, lowercase, as TypeIDs write it: `[0-9a-hjkmnp-tv-z]`.
  private static func isBase32(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar {
    case "0"..."9", "a"..."h", "j", "k", "m", "n", "p"..."t", "v"..."z": return true
    default: return false
    }
  }

  /// A TypeID of one kind, such as `chan_01h455vb4pex5vsknk084sn02q` (docs/decisions/ids.md).
  static func isId(_ prefix: String, _ value: JSONValue?) -> Bool {
    guard let text = value?.stringValue else { return false }
    return isTypeId(prefix, text)
  }

  public static func isTypeId(_ prefix: String, _ text: String) -> Bool {
    let scalars = Array(text.unicodeScalars)
    let head = Array((prefix + "_").unicodeScalars)
    guard scalars.count == head.count + 26, Array(scalars[0..<head.count]) == head else {
      return false
    }
    let suffix = scalars[head.count...]
    guard let first = suffix.first, ("0"..."7").contains(first) else { return false }
    return suffix.dropFirst().allSatisfy(isBase32)
  }

  /// What JavaScript's `trim` removes.
  private static let trimmed = CharacterSet.whitespacesAndNewlines.union(
    CharacterSet(charactersIn: "\u{FEFF}"))

  /// A provider's ID: any text, trimmed and not empty.
  static func isProviderId(_ value: JSONValue?) -> Bool {
    guard let text = value?.stringValue, !text.isEmpty else { return false }
    return text.trimmingCharacters(in: trimmed) == text
  }

  /// An instant in ISO 8601, as the server writes it.
  static func isInstant(_ value: JSONValue?) -> Bool {
    guard let text = value?.stringValue else { return false }
    let scalars = Array(text.unicodeScalars)
    guard scalars.count >= 11 else { return false }
    let digit: (Unicode.Scalar) -> Bool = { $0.value >= 48 && $0.value <= 57 }
    let shape =
      scalars[0..<4].allSatisfy(digit) && scalars[4] == "-" && scalars[5..<7].allSatisfy(digit)
      && scalars[7] == "-" && scalars[8..<10].allSatisfy(digit) && scalars[10] == "T"
    return shape && parseInstant(text) != nil
  }

  static func isInstantOrNull(_ value: JSONValue?) -> Bool { value == .null || isInstant(value) }

  /// JavaScript's `\s`.
  private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
      0xFEFF:
      return true
    default: return false
    }
  }

  /// Only `https` URLs, with a host and a path: a source is never fetched without TLS.
  /// `^https:\/\/[^\s/?#@]+\/\S*$`
  static func isHttpsUrl(_ value: JSONValue?) -> Bool {
    guard let text = value?.stringValue, text.hasPrefix("https://") else { return false }
    let rest = Array(text.unicodeScalars.dropFirst(8))
    var index = 0
    while index < rest.count, !isSpace(rest[index]), !"/?#@".unicodeScalars.contains(rest[index]) {
      index += 1
    }
    guard index > 0, index < rest.count, rest[index] == "/" else { return false }
    return rest[(index + 1)...].allSatisfy { !isSpace($0) }
  }

  static func isLatency(_ value: JSONValue?) -> Bool { isOneOf(["lowLatency", "standard"], value) }

  static func isSource(_ value: JSONValue?) -> Bool {
    guard let value, value.isRecord else { return false }
    switch value["_tag"]?.stringValue {
    case "DolbyHesp":
      return isId("dist", value["distributionId"]) && isProviderId(value["dolbyDistributionId"])
    case "DolbyHls":
      return isId("dist", value["distributionId"]) && isProviderId(value["dolbyDistributionId"])
        && isString(value["url"])
    case "ThirdPartyHls":
      return isHttpsUrl(value["url"])
    default:
      return false
    }
  }

  /// A route's credentials, or none.
  static func isRouteCredentials(_ value: JSONValue?) -> Bool {
    guard let value, value != .null else { return true }
    guard value.isRecord, isInstant(value["expiresAt"]) else { return false }
    switch value["_tag"]?.stringValue {
    case "DolbyToken":
      guard let token = value["token"]?.stringValue else { return false }
      return !token.isEmpty
    case "SignedQuery":
      guard let query = value["query"]?.stringValue else { return false }
      return !query.isEmpty && !query.hasPrefix("?")
    default:
      return false
    }
  }

  static func isRoute(_ value: JSONValue?) -> Bool {
    guard let value, value.isRecord else { return false }
    return isId("route", value["id"]) && isSource(value["source"])
      && isRouteCredentials(value["credentials"])
  }

  /// The other latency's route, or none.
  private static func isAlternative(
    _ value: JSONValue?, _ check: ([String: JSONValue]) -> Bool
  ) -> Bool {
    guard let value, value != .null else { return true }
    guard let members = value.objectValue else { return false }
    return isLatency(members["latency"]) && check(members)
  }

  static func isSessionPlayback(_ value: JSONValue?) -> Bool {
    guard let value, value.isRecord, isInstantOrNull(value["until"]) else { return false }
    switch value["_tag"]?.stringValue {
    case "Playing":
      return isLatency(value["latency"]) && isRoute(value["route"])
        && isAlternative(value["alternative"]) { isRoute($0["route"]) }
    case "FallingBack":
      return isLatency(value["wanted"]) && isLatency(value["latency"]) && isRoute(value["route"])
    case "OffAir", "Unavailable":
      return true
    default:
      return false
    }
  }

  /// Whether Dolby says the stream is down; a server from before it sends none.
  static func isStreamDown(_ value: JSONValue?) -> Bool { value == nil || value?.boolValue != nil }

  static func isPlaybackNow(_ value: JSONValue?) -> Bool {
    guard let value, value.isRecord, isInstantOrNull(value["until"]) else { return false }
    switch value["_tag"]?.stringValue {
    case "Playing":
      return isLatency(value["latency"]) && isId("route", value["routeId"])
        && isString(value["sourceVersion"]) && isStreamDown(value["streamDown"])
        && isAlternative(value["alternative"]) {
          isId("route", $0["routeId"]) && isString($0["sourceVersion"])
        }
    case "FallingBack":
      return isLatency(value["wanted"]) && isLatency(value["latency"])
        && isId("route", value["routeId"]) && isString(value["sourceVersion"])
        && isStreamDown(value["streamDown"])
    case "OffAir", "Unavailable":
      return true
    default:
      return false
    }
  }

  static func isCredentials(_ value: JSONValue?) -> Bool {
    guard let value else { return false }
    if value == .null { return true }
    return value.isRecord && isString(value["token"]) && isInstant(value["expiresAt"])
  }

  static func isRenewal(_ value: JSONValue?) -> Bool {
    guard let value else { return false }
    if value == .null { return true }
    return value.isRecord && isString(value["token"]) && isInstant(value["renewAfter"])
      && isInstant(value["expiresAt"])
  }

  static func isSession(_ value: JSONValue?) -> Bool {
    guard let value, value.isRecord else { return false }
    return value["schemaVersion"] == .number(1) && isId("cus", value["customerId"])
      && isId("site", value["siteId"]) && isId("asgn", value["assignmentId"])
      && isId("chan", value["channelId"]) && isInt(value["revision"])
      && isSessionPlayback(value["playback"]) && isCredentials(value["credentials"])
      && isRenewal(value["renewal"])
  }

  static func isRefresh(_ value: JSONValue?) -> Bool {
    guard let value, value.isRecord else { return false }
    return isInt(value["intervalSeconds"], minimum: 1) && isInt(value["spreadSeconds"], minimum: 0)
  }

  /// The site's defaults: `PlayerSettings` takes each it knows and leaves the rest.
  static func isPlayerDefaults(_ value: JSONValue?) -> Bool { value == nil || value!.isRecord }

  /// How embeds name a channel: lowercase words joined by single hyphens.
  public static func isSlug(_ value: JSONValue?) -> Bool {
    guard let text = value?.stringValue, text.utf16.count <= 60, !text.isEmpty else { return false }
    var lastHyphen = true
    for scalar in text.unicodeScalars {
      switch scalar {
      case "a"..."z", "0"..."9": lastHyphen = false
      case "-":
        if lastHyphen { return false }
        lastHyphen = true
      default: return false
      }
    }
    return !lastHyphen
  }

  /// The channels a viewer may switch to; a server from before the selector sends none.
  static func isChannels(_ value: JSONValue?) -> Bool {
    guard let value else { return true }
    guard let channels = value.arrayValue else { return false }
    return channels.allSatisfy { channel in
      guard channel.isRecord, isId("chan", channel["id"]) else { return false }
      guard channel["slug"] == .null || isSlug(channel["slug"]) else { return false }
      guard let name = channel["name"]?.stringValue else { return false }
      return !name.isEmpty
    }
  }

  /// THEOplayer's licence for the site's players, or none.
  static func isLicense(_ value: JSONValue?) -> Bool {
    value == nil || value == .null || value?.stringValue != nil
  }

  /// THEOplayer's licences for an app's native players: both platforms, each a string or null. A
  /// website's config carries none, and so does one from a server before them.
  static func isNativeLicenses(_ value: JSONValue?) -> Bool {
    guard let value, value != .null else { return true }
    guard value.isRecord else { return false }
    return ["android", "ios"].allSatisfy { platform in
      value[platform] == .null || value[platform]?.stringValue != nil
    }
  }
}
