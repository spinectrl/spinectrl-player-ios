#if os(iOS)
  import Foundation
  import THEOplayerSDK
  #if canImport(SpineCtrlPlayerCore)
    import SpineCtrlPlayerCore
  #endif

  /// What THEOplayer iOS lets the player reach of an HLS source: its playlists, and nothing else
  /// (`MediaPlaylistInterceptor`; segments are AVFoundation's). Through it the player:
  ///
  /// - adds a route's credentials to each playlist request (`Credentials.authorize`): a Dolby HLS
  ///   source's token as `Authorization: Bearer`, a signed source's renewed query in its folder;
  /// - rewrites each media playlist so the segments it lists carry them too, since nothing else can
  ///   (`Credentials.rewritePlaylist`): a renewal reaches the segments listed after it, while those
  ///   already listed keep their URIs, as HLS requires;
  /// - places a redirected playlist's URIs where the redirect ended (`Playlists.redirected`):
  ///   Dolby's discovery redirects to its CDN, and THEOplayer resolves them against the URL it
  ///   asked for, where Dolby has nothing;
  /// - hands THEOplayer the last good copy in place of a stale one (`CdnGuards.StaleFilter`);
  /// - reads what the engine needs: the renditions a multivariant playlist offers, and each video
  ///   playlist's target duration, newest segment and program date times.
  ///
  /// **One per load.** Each assignment of a source to the player, a reload of the same one
  /// included, gets an interceptor of its own, and the adapter invalidates and removes the last one.
  /// Its requests carry its mark as a URL fragment, which is never sent to the server, so a
  /// response is placed by the request it answers, not by a URL a later load may ask for again. A
  /// response it can't claim, or any once it's invalidated, is handed back exactly as it came: no
  /// credentials, no say in the stale filter or the engine. Its stale filter is its own.
  ///
  /// Only video playlists, or a source that's a single media playlist, tell the engine about
  /// timing and progress: an audio or subtitles playlist doesn't. No playlist request gets a timeout
  /// of ours. THEOplayer calls it from its own queues, so its state is behind a lock, and what it
  /// reads goes to the main actor.
  final class PlaylistInterceptor: MediaPlaylistInterceptor, @unchecked Sendable {
    struct MediaReading {
      let facts: Playlists.MediaFacts
      let head: PlaylistHead?
      /// The newest segment's end on the program date time's timeline, in seconds, or nil.
      let newestEnd: Double?
      let stale: Bool
      /// The stale filter took the stream as restarted: what was learned of it no longer holds.
      let restart: Bool
      let notes: [String]
      /// It tells the engine about the video's timing and progress: not an audio or subtitles one.
      let timing: Bool
    }

    /// The load this interceptor serves.
    let load: Int
    private let mark: String
    private let lock = NSLock()
    private var auth: RequestAuth?
    private var valid = true
    private let filter = CdnGuards.StaleFilter()
    /// Each media playlist's segment URIs as first rewritten, by the playlist's identity
    /// (`Credentials.identityOf`, the same before and after a renewal): kept through a renewal
    /// (`Credentials.rewritePlaylist`).
    private var listed: [String: Credentials.ListedURIs] = [:]
    /// Requests still out, as THEOplayer asked for them and as sent (without the mark), for a
    /// response THEOplayer hands back unmarked.
    private var outstanding: [(asked: String, sent: String)] = []
    private var reportedPlacing = false
    private var reportedRedirect = false

    private let onMultivariant: @MainActor (_ load: Int, _ variants: [Playlists.Variant]) -> Void
    private let onMedia: @MainActor (_ load: Int, _ reading: MediaReading) -> Void
    private let onNote: @MainActor (_ load: Int, _ note: String) -> Void

    init(
      load: Int, auth: RequestAuth?,
      onMultivariant: @escaping @MainActor (Int, [Playlists.Variant]) -> Void,
      onMedia: @escaping @MainActor (Int, MediaReading) -> Void,
      onNote: @escaping @MainActor (Int, String) -> Void
    ) {
      self.load = load
      self.auth = auth
      self.mark = "spine-load-\(load)-\(UUID().uuidString.prefix(8))"
      self.onMultivariant = onMultivariant
      self.onMedia = onMedia
      self.onNote = onNote
    }

    /// Renewed credentials: the next requests, and the playlists they bring, carry these.
    func renew(_ auth: RequestAuth?) {
      lock.withLock { if valid { self.auth = auth } }
    }

    /// Another load replaced this one, or the source was released: nothing more of its passes
    /// through with credentials or reaches the engine.
    func invalidate() {
      lock.withLock {
        valid = false
        auth = nil
        outstanding = []
        listed = [:]
        filter.reset()
      }
    }

    static func unmarked(_ url: URL) -> String {
      guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        return url.absoluteString
      }
      components.fragment = nil
      return components.string ?? url.absoluteString
    }

    func shouldInterceptPlaylistRequest(type: HlsPlaylistType) -> Bool { true }
    func shouldInterceptPlaylistResponse(type: HlsPlaylistType) -> Bool { true }

    func didInterceptPlaylistRequest(type: HlsPlaylistType, request: URLRequest) async throws
      -> URLRequest
    {
      let (valid, auth): (Bool, RequestAuth?) = lock.withLock { (self.valid, self.auth) }
      guard valid, let url = request.url else { return request }
      var modified = request
      if let auth, let authorized = Credentials.authorize(auth, url.absoluteString) {
        modified.url = URL(string: authorized.url) ?? url
        for (name, value) in authorized.headers { modified.setValue(value, forHTTPHeaderField: name) }
      }
      if let target = modified.url,
        var components = URLComponents(url: target, resolvingAgainstBaseURL: false)
      {
        let entry = (asked: Self.unmarked(url), sent: Self.unmarked(target))
        lock.withLock {
          outstanding.append(entry)
          if outstanding.count > 64 { outstanding.removeFirst(outstanding.count - 64) }
        }
        components.fragment = mark
        modified.url = components.url ?? target
      }
      return modified
    }

    /// Whether a response answers one of this load's requests while the load is current, and
    /// whether it came back with the mark.
    private func claim(_ url: URL) -> (claimed: Bool, marked: Bool) {
      lock.withLock {
        guard valid else { return (false, false) }
        let key = Self.unmarked(url)
        let index = outstanding.firstIndex { $0.asked == key || $0.sent == key }
        if let fragment = url.fragment, fragment.hasPrefix("spine-load-") {
          // Marked: this load's own, or another's.
          guard fragment == mark else { return (false, true) }
          if let index { outstanding.remove(at: index) }
          return (true, true)
        }
        // Handed back without the mark: claimed only against a request of this load still out.
        guard let index else { return (false, false) }
        outstanding.remove(at: index)
        return (true, false)
      }
    }

    func didInterceptPlaylistResponse(
      type: HlsPlaylistType, url: URL, response: URLResponse, data: Data
    ) async throws -> Data {
      let (claimed, marked) = claim(url)
      // Not this load's, or not current: exactly as it came.
      guard claimed, let text = String(data: data, encoding: .utf8) else { return data }
      let load = self.load
      let first = lock.withLock { () -> Bool in
        defer { reportedPlacing = true }
        return !reportedPlacing
      }
      if first {
        let note =
          marked
          ? "Playlist responses are placed by their request's mark"
          : "Playlist responses come back unmarked: placed by this load's requests still out"
        let onNote = self.onNote
        await MainActor.run { onNote(load, note) }
      }
      // What THEOplayer asked for, and where the answer came from: a redirect's end, as Dolby's
      // discovery redirects a distribution's HLS URL to its CDN. THEOplayer resolves what a
      // playlist lists against the first, so a redirected playlist's URIs are moved to the second.
      let asked = URL(string: Self.unmarked(url)) ?? url
      let answered = Self.answeredURL(response) ?? asked
      let redirected = answered.absoluteString != asked.absoluteString
      if redirected {
        let first = lock.withLock { () -> Bool in
          defer { reportedRedirect = true }
          return !reportedRedirect
        }
        if first {
          let onNote = self.onNote
          await MainActor.run {
            onNote(load, "A playlist came from a redirect: what it lists resolves against where it came from")
          }
        }
      }
      // By what it says, not by what THEOplayer calls it: a source may be one media playlist.
      if let multivariant = Playlists.parseMultivariant(text) {
        let variants = multivariant.variants
        let onMultivariant = self.onMultivariant
        await MainActor.run { onMultivariant(load, variants) }
        return redirected
          ? Data(Playlists.redirected(text, asked: asked, answered: answered).utf8) : data
      }
      guard let playlist = Playlists.parseMediaPlaylist(text) else { return data }
      let base = answered
      var served = text
      var stale = false
      var restart = false
      var notes: [String] = []
      if let head = playlist.head {
        let answer = lock.withLock {
          // By its identity, so a renewal's query on the request doesn't make it another playlist.
          filter.see(
            Credentials.identityOf(asked.absoluteString, self.auth), text, head,
            Date().timeIntervalSince1970 * 1000, playlist.facts.targetDuration)
        }
        served = answer.text
        stale = answer.stale
        restart = answer.restart
        notes = answer.notes
      }
      let reading = MediaReading(
        facts: playlist.facts, head: playlist.head,
        newestEnd: playlist.newestEnd.map { $0 / 1000 }, stale: stale, restart: restart,
        notes: notes, timing: type != .audio && type != .subtitles && type != .iframe)
      let onMedia = self.onMedia
      await MainActor.run { onMedia(load, reading) }
      if redirected { served = Playlists.redirected(served, asked: asked, answered: answered) }
      // The credentials as they stand once the reading is done, and only while still current.
      let auth: RequestAuth? = lock.withLock { valid ? self.auth : nil }
      guard let auth else { return lock.withLock { valid } ? Data(served.utf8) : data }
      // Its identity without the credentials' own parameters: the request for it carries the
      // renewed query from the renewal on, and it's still the same playlist.
      let key = Credentials.identityOf(asked.absoluteString, auth)
      let rewritten = lock.withLock { () -> String in
        let (text, kept) = Credentials.rewritePlaylist(
          served, base: base, auth: auth, listed: listed[key] ?? Credentials.ListedURIs(),
          now: Date().timeIntervalSince1970 * 1000)
        listed[key] = kept
        return text
      }
      return Data(rewritten.utf8)
    }

    /// The URL a response came from, where it's the web's: a redirect's end. Nil for anything
    /// else, such as a scheme of THEOplayer's own.
    static func answeredURL(_ response: URLResponse) -> URL? {
      guard let url = response.url, let scheme = url.scheme?.lowercased(),
        scheme == "https" || scheme == "http", url.host != nil
      else { return nil }
      return URL(string: unmarked(url)) ?? url
    }

    func failedToPerformURLRequest(request: URLRequest, response: URLResponse) {
      guard let url = request.url else { return }
      let key = Self.unmarked(url)
      lock.withLock {
        if let index = outstanding.firstIndex(where: { $0.asked == key || $0.sent == key }) {
          outstanding.remove(at: index)
        }
      }
    }
  }
#endif
