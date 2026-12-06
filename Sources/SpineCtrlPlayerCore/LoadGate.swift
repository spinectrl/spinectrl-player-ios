import Foundation

/// Which of the SDK's reports belong to the source playing now. Each assignment of a source to
/// the player, a reload of the same one included, starts a load. A report counts only if it
/// arrived during the current load and the SDK made it at or after that load began: THEOplayer
/// dates every event when it makes it, so an error the last source raised before a switch, but
/// delivered after it, is the last source's, and can't tear down the next.
///
/// A report the last source makes after the switch can't be told apart by its date; THEOplayer
/// gives no source on its error events. Such a report still counts for no older generation, as
/// the reducer checks.
public struct LoadGate: Sendable, Equatable {
  public private(set) var load = 0
  public private(set) var startedAt = Date.distantPast

  public init() {}

  /// A new load begins at `date`; reports from before it no longer count.
  public mutating func begin(at date: Date) -> Int {
    load += 1
    startedAt = date
    return load
  }

  /// No load plays: nothing counts until the next begins.
  public mutating func end(at date: Date) {
    load += 1
    startedAt = date
  }

  /// Whether a report made at `created`, which arrived during load `arrived`, is the current load's.
  public func admits(created: Date, arrived: Int) -> Bool {
    arrived == load && created >= startedAt
  }
}
