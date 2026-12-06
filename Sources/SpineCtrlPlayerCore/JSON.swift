import Foundation

/// A JSON value as the server sent it. The guards check these before anything acts on them, as the
/// web player's guards check its parsed JSON (`packages/player-core/src/guards.ts`), and the site's
/// `playerDefaults` stay in this form, so a default this player doesn't know never costs the config.
public enum JSONValue: Equatable, Sendable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  /// Parses JSON text, or nil where it isn't JSON.
  public static func parse(_ data: Data) -> JSONValue? {
    try? JSONDecoder().decode(JSONValue.self, from: data)
  }

  public static func parse(_ text: String) -> JSONValue? {
    parse(Data(text.utf8))
  }

  /// The member `key` of an object, or nil where it's missing or this isn't an object.
  public subscript(key: String) -> JSONValue? {
    if case .object(let members) = self { return members[key] }
    return nil
  }

  public var isRecord: Bool {
    if case .object = self { return true }
    return false
  }

  public var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  public var numberValue: Double? {
    if case .number(let value) = self { return value }
    return nil
  }

  public var boolValue: Bool? {
    if case .bool(let value) = self { return value }
    return nil
  }

  public var arrayValue: [JSONValue]? {
    if case .array(let value) = self { return value }
    return nil
  }

  public var objectValue: [String: JSONValue]? {
    if case .object(let value) = self { return value }
    return nil
  }

  public var isNull: Bool { self == .null }

  /// Compact JSON text, keys sorted.
  public var text: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(self) else { return "null" }
    return String(decoding: data, as: UTF8.self)
  }
}

extension JSONValue: Codable {
  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else {
      self = .object(try container.decode([String: JSONValue].self))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .number(let value):
      // Whole numbers as integers, as JavaScript writes them.
      if value.rounded() == value, abs(value) < 9_007_199_254_740_992 {
        try container.encode(Int64(value))
      } else {
        try container.encode(value)
      }
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }
}

extension JSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral,
  ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByStringLiteral,
  ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral
{
  public init(nilLiteral: ()) { self = .null }
  public init(booleanLiteral value: Bool) { self = .bool(value) }
  public init(integerLiteral value: Int) { self = .number(Double(value)) }
  public init(floatLiteral value: Double) { self = .number(value) }
  public init(stringLiteral value: String) { self = .string(value) }
  public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
  public init(dictionaryLiteral elements: (String, JSONValue)...) {
    self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
  }
}

/// `Date.parse` for the instants the server writes (ISO 8601, as `toISOString` writes them, with or
/// without fractional seconds or an offset), in epoch milliseconds, or nil where it isn't one. A
/// date-time without an offset is local time, as in JavaScript.
public func parseInstant(_ text: String) -> Double? {
  let scalars = Array(text.unicodeScalars)
  var index = 0
  func digits(_ count: Int) -> Int? {
    guard index + count <= scalars.count else { return nil }
    var value = 0
    for offset in 0..<count {
      let scalar = scalars[index + offset]
      guard scalar.value >= 48, scalar.value <= 57 else { return nil }
      value = value * 10 + Int(scalar.value - 48)
    }
    index += count
    return value
  }
  func take(_ character: Character) -> Bool {
    guard index < scalars.count, Character(scalars[index]) == character else { return false }
    index += 1
    return true
  }
  guard let year = digits(4), take("-"), let month = digits(2), take("-"), let day = digits(2)
  else { return nil }
  var hour = 0
  var minute = 0
  var second = 0
  var millisecond = 0.0
  var offsetMinutes: Int?
  if take("T") {
    guard let h = digits(2), take(":"), let m = digits(2) else { return nil }
    hour = h
    minute = m
    if take(":") {
      guard let s = digits(2) else { return nil }
      second = s
      if take(".") {
        var fraction = ""
        while index < scalars.count, scalars[index].value >= 48, scalars[index].value <= 57 {
          fraction.unicodeScalars.append(scalars[index])
          index += 1
        }
        guard !fraction.isEmpty else { return nil }
        // Milliseconds, the rest dropped, as JavaScript does.
        let padded = (fraction + "00").prefix(3)
        millisecond = Double(padded) ?? 0
      }
    }
    if take("Z") {
      offsetMinutes = 0
    } else if index < scalars.count, scalars[index] == "+" || scalars[index] == "-" {
      let sign = scalars[index] == "-" ? -1 : 1
      index += 1
      // `+03:00`, or `+0300` as some encoders write program date times.
      guard let oh = digits(2) else { return nil }
      _ = take(":")
      guard let om = digits(2) else { return nil }
      offsetMinutes = sign * (oh * 60 + om)
    }
  } else {
    // A date alone is UTC, as in JavaScript.
    offsetMinutes = 0
  }
  guard index == scalars.count else { return nil }
  guard (1...12).contains(month), (1...31).contains(day), hour <= 24, minute <= 59, second <= 59
  else { return nil }
  if hour == 24, minute != 0 || second != 0 || millisecond != 0 { return nil }
  var components = DateComponents()
  components.year = year
  components.month = month
  components.day = day
  components.hour = hour
  components.minute = minute
  components.second = second
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone =
    offsetMinutes.map { TimeZone(secondsFromGMT: $0 * 60) ?? TimeZone(identifier: "UTC")! }
    ?? TimeZone.current
  guard let date = calendar.date(from: components) else { return nil }
  // A day past the month's end, such as 31 June, isn't a date.
  if calendar.component(.day, from: date) != day, hour != 24 { return nil }
  return (date.timeIntervalSince1970 * 1000).rounded() + millisecond
}
