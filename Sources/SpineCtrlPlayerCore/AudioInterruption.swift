import Foundation

/// What the iOS player does when the system's audio interruption ends: a call, Siri or an alarm
/// took the audio session, and AVFoundation paused the player for it. THEOplayer iOS reactivates
/// its audio session afterwards but never plays again, whatever the system says, so the player
/// decides, as Android does after a transient loss of the audio focus.
public enum AudioInterruption {
  public enum Action: Equatable, Sendable {
    /// Left as it is: paused, or stopped by the data saver.
    case stay
    /// Plays on from where the interruption paused it.
    case play
    /// The data saver stopped its downloads meanwhile: the source loads again, and plays.
    case reload
  }

  /// The interruption is over. It plays again only where the system asks for it
  /// (`.shouldResume`), the interruption paused a player meant to play (not one the viewer
  /// paused, before or during it), and someone can see or hear it: a muted player out of sight
  /// stays as it is, to play when it's seen again, as the data saver would stop it anyway.
  public static func ended(
    pausedByIt: Bool, shouldResume: Bool, meantToPlay: Bool, heard: Bool, seen: Bool,
    suspended: Bool
  ) -> Action {
    guard pausedByIt, shouldResume, meantToPlay, heard || seen else { return .stay }
    return suspended ? .reload : .play
  }
}
