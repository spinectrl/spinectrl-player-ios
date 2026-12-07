import Foundation

/// Media tokens, signed queries, renewal tokens, response bodies, playlists and licences never
/// reach a log, a crash report, a test failure or a debugger's summary through a value's
/// description or mirror. Types that hold them say what they are and redact the rest; a type that
/// holds one of these prints it through the one below, so a session or a state is covered too.

let redacted = "<redacted>"

extension RouteCredentials: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    switch self {
    case .dolbyToken(_, let expiresAt): return "DolbyToken(token: \(redacted), expiresAt: \(expiresAt))"
    case .signedQuery(_, let expiresAt): return "SignedQuery(query: \(redacted), expiresAt: \(expiresAt))"
    }
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}

extension MediaCredentials: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "MediaCredentials(token: \(redacted), expiresAt: \(expiresAt))" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}

extension SessionRenewal: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    "SessionRenewal(token: \(redacted), renewAfter: \(renewAfter), expiresAt: \(expiresAt))"
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}

extension RequestAuth: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    switch self {
    case .bearer(let source, _):
      return "RequestAuth.bearer(source: \(source.map { "\($0.scheme)://\($0.host):\($0.port)" } ?? "nil"), token: \(redacted))"
    case .query(let origin, _, _):
      return "RequestAuth.query(origin: \(origin.scheme)://\(origin.host):\(origin.port), folder: \(redacted), query: \(redacted))"
    }
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}

extension AuthorizedRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    "AuthorizedRequest(url: \(redacted), headers: \(headers.keys.sorted()))"
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}

extension SessionRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    "SessionRequest(channelId: \(channelId), channel: \(channel), renew: \(renew == nil ? "nil" : redacted), grant: \(grant))"
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}

extension PlayerCommand: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    switch self {
    case .fetchConfig(let etag, let timeout): return "fetchConfig(etag: \(etag ?? "nil"), timeout: \(timeout))"
    case .checkAt(let at): return "checkAt(\(at))"
    case .attach(let source, let credentials, let generation, let autoplay):
      return "attach(\(source.tag), credentials: \(credentials.map(\.description) ?? "nil"), generation: \(generation), autoplay: \(autoplay))"
    case .credentials(let credentials, let generation):
      return "credentials(\(credentials), generation: \(generation))"
    case .openSession(let channelId, let channel, let renew, let grant, let timeout):
      return "openSession(channelId: \(channelId), channel: \(channel), renew: \(renew == nil ? "nil" : redacted), grant: \(grant), timeout: \(timeout))"
    case .renewAt(let at): return "renewAt(\(at))"
    case .release: return "release"
    case .dispose: return "dispose"
    }
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["command": description]) }
}

extension PlayerConfig: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    "PlayerConfig(channelId: \(channelId), protection: \(protection.rawValue), revision: \(revision), now: \(now.tag), session: \(session.map(String.init(describing:)) ?? "nil"), license: \(license == nil ? "nil" : redacted), nativeLicenses: \(nativeLicenses.map(String.init(describing:)) ?? "nil"))"
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}

extension NativeLicenses: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    "NativeLicenses(android: \(android == nil ? "nil" : redacted), ios: \(ios == nil ? "nil" : redacted))"
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}

extension SpinePlayerOptions: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    "SpinePlayerOptions(host: \(host), embedId: \(embedId), channel: \(channel ?? "nil"), license: \(license == nil ? "nil" : redacted))"
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}

extension HTTPResponse: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    "HTTPResponse(status: \(status), headers: \(headers.keys.sorted()), body: \(body.count) bytes)"
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}

/// Raw JSON may be a session or a config: its shape alone. `text` writes it out on purpose.
extension JSONValue: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    switch self {
    case .null: return "JSONValue.null"
    case .bool: return "JSONValue.bool"
    case .number: return "JSONValue.number"
    case .string(let value): return "JSONValue.string(\(value.count) characters)"
    case .array(let items): return "JSONValue.array(\(items.count) items)"
    case .object(let members): return "JSONValue.object(\(members.keys.sorted()))"
    }
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}

extension CdnGuards.StaleFilterAnswer: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    "StaleFilterAnswer(text: \(redacted), stale: \(stale), restart: \(restart), notes: \(notes))"
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}

extension Playlists.MediaPlaylist: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String {
    "MediaPlaylist(head: \(head.map { "\($0.msn)…\($0.end)" } ?? "nil"), segments: \(segments.count), uris: \(redacted))"
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["redacted": description]) }
}
