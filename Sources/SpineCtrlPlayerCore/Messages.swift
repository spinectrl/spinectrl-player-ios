import Foundation

/// The languages the player speaks to viewers: English and Turkish.
public enum Language: String, Equatable, Sendable, CaseIterable {
  case en, tr

  /// The language a BCP 47 tag names, if the player speaks it: `tr-TR` is Turkish.
  public static func of(_ tag: String?) -> Language? {
    guard let tag else { return nil }
    let base = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      .split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
    return Language(rawValue: base)
  }

  /// The player's language: the one the app asks for, else the first of the device's languages
  /// the player speaks, else English.
  public static func resolve(_ asked: String?, preferred: [String] = Locale.preferredLanguages)
    -> Language
  {
    if let asked = of(asked) { return asked }
    for tag in preferred {
      if let language = of(tag) { return language }
    }
    return .en
  }

  /// The locales to format dates in: the device's own tags in this language first, so an English
  /// player keeps a British viewer's 24-hour clock, then the language alone.
  public func formatLocales(_ preferred: [String] = Locale.preferredLanguages) -> [String] {
    preferred.filter { Language.of($0) == self } + [rawValue]
  }
}

/// What the player says over the video, word for word as the web's
/// (`packages/player-sdk/src/messages.ts`, `mobile/conformance/shell-messages.json`).
public struct ShellMessages: Equatable, Sendable {
  public let loading: String
  public let reconnecting: String
  public let offAir: String
  /// "Back at {time}", on the same day.
  public let backAtSameDay: String
  /// "Back on {time}", on another day.
  public let backAtOtherDay: String
  public let unavailable: String
  public let unavailableNote: String
  public let disabled: String
  public let protectedStream: String
  public let forbidden: String
  public let unreachable: String
  public let unreachableNote: String
  public let stopped: String
  public let tryAgain: String
  public let misconfigured: String

  public func backAt(_ time: String, sameDay: Bool) -> String {
    (sameDay ? backAtSameDay : backAtOtherDay).replacingOccurrences(of: "{time}", with: time)
  }

  public static func of(_ language: Language) -> ShellMessages {
    language == .tr ? tr : en
  }

  public static let en = ShellMessages(
    loading: "Loading",
    reconnecting: "Reconnecting",
    offAir: "Off air",
    backAtSameDay: "Back at {time}",
    backAtOtherDay: "Back on {time}",
    unavailable: "This stream isn't available right now",
    unavailableNote: "It will start here by itself.",
    disabled: "Playback is turned off for this site",
    protectedStream: "Your access to this stream couldn't be confirmed",
    forbidden: "This player can't play this channel",
    unreachable: "Can't reach the stream",
    unreachableNote: "Check your connection.",
    stopped: "The stream stopped playing",
    tryAgain: "Try again",
    misconfigured: "This player isn't set up correctly.")

  public static let tr = ShellMessages(
    loading: "Yükleniyor",
    reconnecting: "Yeniden bağlanıyor",
    offAir: "Yayın dışı",
    // A suffix on the time would follow how it's read, so it follows a colon.
    backAtSameDay: "Yeniden yayında: {time}",
    backAtOtherDay: "Yeniden yayında: {time}",
    unavailable: "Bu yayın şu anda kullanılamıyor",
    unavailableNote: "Yayın başladığında burada kendiliğinden açılacak.",
    disabled: "Bu sitede oynatma kapalı",
    protectedStream: "Bu yayına erişiminiz doğrulanamadı",
    forbidden: "Bu oynatıcı bu kanalı oynatamıyor",
    unreachable: "Yayına ulaşılamıyor",
    unreachableNote: "Bağlantınızı kontrol edin.",
    stopped: "Yayın durdu",
    tryAgain: "Tekrar dene",
    misconfigured: "Bu oynatıcı doğru kurulmamış.")

  /// "Back at 14:00" ("Yeniden yayında: 14:00"), on the device's clock, with the day when it isn't
  /// within a day, in the player's language. `current` is the device's locale, which tests set.
  public static func backAt(
    until: Double?, now: Double, language: Language,
    preferred: [String] = Locale.preferredLanguages, timeZone: TimeZone = .current,
    current: Locale = .current
  ) -> String? {
    guard let until, until.isFinite else { return nil }
    let sameDay = until - now < 20 * 60 * 60 * 1_000
    let formatter = DateFormatter()
    formatter.locale = formatLocale(language, preferred: preferred, current: current)
    formatter.timeZone = timeZone
    // Two-digit hour and minute in the locale's own cycle, with the weekday on another day.
    formatter.setLocalizedDateFormatFromTemplate(sameDay ? "jjmm" : "EEEEjjmm")
    let time = formatter.string(from: Date(timeIntervalSince1970: until / 1_000))
    return of(language).backAt(time, sameDay: sameDay)
  }

  /// The locale a language formats in: the device's own where it speaks the language, so the
  /// viewer's 12- or 24-hour setting holds, else the first matching tag, else the language.
  static func formatLocale(_ language: Language, preferred: [String], current: Locale = .current)
    -> Locale
  {
    if Language.of(current.identifier) == language,
      Language.of(preferred.first) == language || preferred.isEmpty
    {
      return current
    }
    return Locale(identifier: language.formatLocales(preferred).first ?? language.rawValue)
  }
}

/// What the controls say, word for word as the web's
/// (`packages/player-dolby/src/ui/messages.ts`, `mobile/conformance/controls-messages.json`).
public struct ControlsMessages: Equatable, Sendable {
  public struct Buttons: Equatable, Sendable {
    public let playAria: String
    public let pauseAria: String
    public let replayAria: String
    public let muteAria: String
    public let unmuteAria: String
    public let volumeAria: String
    public let fullscreenAria: String
    public let fullscreenExitAria: String
    public let live: String
    public let seekToLiveAria: String
  }

  public let liveBadge: String
  public let live: String
  public let goToLive: String
  /// "Live, {seconds} seconds behind. Go to live".
  public let liveBehindNameTemplate: String
  /// The name behind the edge with the delay unknown.
  public let liveBehindNameUnknown: String
  /// "{seconds} s behind".
  public let behindTemplate: String
  public let quality: String
  public let auto: String
  public let lowLatency: String
  public let standardLatency: String
  public let streamInformation: String
  public let channel: String
  /// "Channel: {name}".
  public let channelNameTemplate: String
  /// What the web's Open Video UI buttons say, which the native controls say too.
  public let buttons: Buttons

  public func liveBehindName(_ seconds: String?) -> String {
    seconds.map { liveBehindNameTemplate.replacingOccurrences(of: "{seconds}", with: $0) }
      ?? liveBehindNameUnknown
  }

  public func behind(_ seconds: String) -> String {
    behindTemplate.replacingOccurrences(of: "{seconds}", with: seconds)
  }

  public func channelName(_ name: String) -> String {
    channelNameTemplate.replacingOccurrences(of: "{name}", with: name)
  }

  public func latency(_ latency: Latency) -> String {
    latency == .lowLatency ? lowLatency : standardLatency
  }

  public static func of(_ language: Language) -> ControlsMessages {
    language == .tr ? tr : en
  }

  public static let en = ControlsMessages(
    liveBadge: "LIVE",
    live: "Live",
    goToLive: "Go to live",
    liveBehindNameTemplate: "Live, {seconds} seconds behind. Go to live",
    liveBehindNameUnknown: "Live, Go to live",
    behindTemplate: "{seconds} s behind",
    quality: "Quality",
    auto: "Auto",
    lowLatency: "Low latency",
    standardLatency: "Standard latency",
    streamInformation: "Stream information",
    channel: "Channel",
    channelNameTemplate: "Channel: {name}",
    buttons: Buttons(
      playAria: "play", pauseAria: "pause", replayAria: "replay", muteAria: "mute",
      unmuteAria: "unmute", volumeAria: "volume", fullscreenAria: "enter fullscreen",
      fullscreenExitAria: "exit fullscreen", live: "LIVE", seekToLiveAria: "seek to live"))

  public static let tr = ControlsMessages(
    liveBadge: "CANLI",
    live: "Canlı",
    goToLive: "Canlı yayına git",
    liveBehindNameTemplate: "Canlı, {seconds} saniye geride. Canlı yayına git",
    liveBehindNameUnknown: "Canlı, Canlı yayına git",
    behindTemplate: "{seconds} sn geride",
    quality: "Kalite",
    auto: "Otomatik",
    lowLatency: "Düşük gecikme",
    standardLatency: "Standart gecikme",
    streamInformation: "Yayın bilgileri",
    channel: "Kanal",
    channelNameTemplate: "Kanal: {name}",
    buttons: Buttons(
      playAria: "oynat", pauseAria: "duraklat", replayAria: "yeniden oynat",
      muteAria: "sesi kapat", unmuteAria: "sesi aç", volumeAria: "ses düzeyi",
      fullscreenAria: "tam ekran", fullscreenExitAria: "tam ekrandan çık", live: "CANLI",
      seekToLiveAria: "canlı yayına git"))

  /// A delay in seconds, to a tenth, as the language writes it: "4.2" in English, "4,2" in Turkish.
  public static func formatSeconds(_ language: Language, _ seconds: Double) -> String {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: language.rawValue)
    formatter.numberStyle = .decimal
    formatter.minimumFractionDigits = 1
    formatter.maximumFractionDigits = 1
    return formatter.string(from: NSNumber(value: seconds)) ?? String(format: "%.1f", seconds)
  }
}

/// Whether the overlay covers the controls (spec §3, "Player states"): opaque while nothing plays,
/// and dimmed while the player reconnects or switches channel with nothing attached. The channel
/// selector moves over it then. A port of `packages/player-sdk/src/cover.ts`.
public func coversControls(_ state: PlayerState) -> Bool {
  switch state.status {
  case .idle, .offAir, .unavailable, .denied, .error, .reconnecting:
    return true
  case .switching:
    return !state.attached
  case .loading, .playing, .paused, .disposed:
    return false
  }
}

extension ShellMessages {
  /// What the old unmute button said, kept so an app that reads it still compiles.
  @available(*, deprecated, message: "The player no longer shows it: while muted, its sound button stays in the corner.")
  public var unmute: String { self == .tr ? "Sesi açmak için dokunun" : "Tap to unmute" }
}

extension ControlsMessages {
  /// What the quality button said beside its quality while Auto picked it, kept so an app that
  /// reads it still compiles.
  @available(*, deprecated, message: "The quality button is an icon alone.")
  public var autoBadge: String { self == .tr ? "OTO" : "AUTO" }
}
