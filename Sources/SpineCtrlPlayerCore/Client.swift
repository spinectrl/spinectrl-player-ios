import Foundation

/// Which player asks the playback API, for telemetry (spec §8, "Session identity"): both session
/// requests carry it, as `PlayerClient` in `packages/contracts/src/playback.ts` describes, and the
/// config request doesn't, since an edge keeps one config for every viewer of an embed. A port of
/// `packages/player-sdk/src/client.ts`. It isn't a credential, but it names a device, so it stays
/// out of logs as the rest of a request's body does.
public struct PlayerClient: Equatable, Sendable {
  /// A random UUID the player keeps on the device for later sessions: never a person, an account
  /// or an advertising ID.
  public let deviceId: String
  public let platform: String
  /// What the app integrates: this library, or a bridge over it.
  public let packageName: String
  public let version: String

  public init(deviceId: String, platform: String, packageName: String, version: String) {
    self.deviceId = deviceId
    self.platform = platform
    self.packageName = packageName
    self.version = version
  }

  /// What a session request's body says of it.
  var json: JSONValue {
    [
      "deviceId": .string(deviceId), "platform": .string(platform),
      "package": .string(packageName), "version": .string(version),
    ]
  }

  /// The package the app integrates when nothing else says: this library itself.
  public static let libraryPackage = "SpineCtrlPlayer"

  /// The package a player's session requests name: its bridge's (`SpinePlayerView.bridgePackage`),
  /// or this library's. A name the playback API wouldn't take, empty or longer than its 64
  /// characters, is this library's, so a session never fails over what only telemetry reads.
  public static func packageName(bridge: String?) -> String {
    guard let bridge, !bridge.isEmpty, bridge.count <= 64 else { return libraryPackage }
    return bridge
  }

  /// This device's player under `packageName`: its kept ID, and this library's version. Every
  /// Spine library shares one version, and a bridge depends on exactly this library's, so the
  /// version is this library's in every case. The first call reads, and may write, a file: call it
  /// off the main thread.
  public static func current(packageName: String) -> PlayerClient {
    current(packageName: packageName, deviceIds: .standard)
  }

  static func current(packageName: String, deviceIds: DeviceIdStore) -> PlayerClient {
    PlayerClient(
      deviceId: deviceIds.deviceId(), platform: "ios", packageName: packageName,
      version: spinePlayerRelease)
  }
}

/// Where the player keeps its device ID: a file of its own in the app's Application Support, read
/// once and from memory after. The file is kept out of backups, so a phone restored from another's
/// backup makes an ID of its own rather than sharing one with a phone still in use. Not
/// `UserDefaults`, which backups carry; not the Keychain, which outlives the app; not
/// `identifierForVendor`, which the app's other code shares. The ID goes when the app does. A
/// stored value that isn't a lowercase version 4 UUID is replaced; where the file can't be
/// written, the ID is the process's alone.
final class DeviceIdStore: @unchecked Sendable {
  static let standard = DeviceIdStore(file: defaultFile)

  /// `Application Support/com.spinectrl.player/device-id`, in the app's own container.
  static var defaultFile: URL? {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("com.spinectrl.player", isDirectory: true)
      .appendingPathComponent("device-id")
  }

  private let lock = NSLock()
  private let file: URL?
  private let random: () -> String
  private var cached: String?

  init(file: URL?, random: @escaping () -> String = { UUID().uuidString.lowercased() }) {
    self.file = file
    self.random = random
  }

  func deviceId() -> String {
    lock.withLock {
      if let cached { return cached }
      let id: String
      if let file, let data = try? Data(contentsOf: file),
        let stored = String(data: data, encoding: .utf8), Self.isUuid(stored)
      {
        id = stored
      } else {
        id = random()
        if let file { Self.keep(id, in: file) }
      }
      cached = id
      return id
    }
  }

  /// Its folder is kept out of backups before anything is written in it, so an ID is never kept
  /// where a backup would carry it: where the folder can't be excluded, nothing is written.
  private static func keep(_ id: String, in file: URL) {
    do {
      var folder = file.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try folder.setResourceValues(values)
      try Data(id.utf8).write(to: file, options: .atomic)
    } catch {
      // The process's own ID, then: the next launch makes another.
    }
  }

  /// Whether `text` is a version 4 UUID in lowercase, as the web keeps it.
  static func isUuid(_ text: String) -> Bool {
    let bytes = Array(text.utf8)
    guard bytes.count == 36 else { return false }
    let hex = Set("0123456789abcdef".utf8)
    for (index, byte) in bytes.enumerated() {
      switch index {
      case 8, 13, 18, 23: if byte != UInt8(ascii: "-") { return false }
      case 14: if byte != UInt8(ascii: "4") { return false }
      case 19: if !"89ab".utf8.contains(byte) { return false }
      default: if !hex.contains(byte) { return false }
      }
    }
    return true
  }
}
