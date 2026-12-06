#if os(iOS)
  import UIKit
  #if canImport(SpineCtrlPlayerCore)
    import SpineCtrlPlayerCore
  #endif

  /// A simple debug panel, when `debug` is on: stream information, network and latency, and the
  /// engine's last decisions, in English for developers and Spine's support, as the web's panels.
  /// It shows only numbers and names: never a stream's URL or a token.
  @MainActor
  final class DebugPanelView: UIView {
    private let text = UITextView()
    private let close = UIButton(type: .close)

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = UIColor(white: 0, alpha: 0.78)
      layer.cornerRadius = 8
      text.backgroundColor = .clear
      text.textColor = UIColor(white: 0.9, alpha: 1)
      text.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
      text.isEditable = false
      text.translatesAutoresizingMaskIntoConstraints = false
      addSubview(text)
      close.translatesAutoresizingMaskIntoConstraints = false
      close.addAction(UIAction { [weak self] _ in self?.isHidden = true }, for: .touchUpInside)
      addSubview(close)
      NSLayoutConstraint.activate([
        text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
        text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        text.topAnchor.constraint(equalTo: topAnchor, constant: 4),
        text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        close.topAnchor.constraint(equalTo: topAnchor, constant: 4),
        close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      ])
      isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(diagnostics: PlayerDiagnostics, snapshot: Engine.Snapshot?, decisions: [String], error: String?) {
      guard !isHidden else { return }
      func number(_ value: Double?, _ digits: Int = 1) -> String {
        value.map { String(format: "%.\(digits)f", $0) } ?? "–"
      }
      var lines = [
        "STREAM INFO",
        "release      \(diagnostics.release) (\(diagnostics.integration))",
        "embed        \(diagnostics.embedId)",
        "channel      \(diagnostics.channelId ?? "–")",
        "status       \(diagnostics.status.rawValue)",
        "route        \(diagnostics.routeId ?? "–")",
        "source       \(diagnostics.sourceVersion ?? "–")",
        "latency      \(diagnostics.contentLatency?.rawValue ?? "–")",
        "alternative  \(diagnostics.alternative.map { "\($0.latency.rawValue) \($0.routeId)" } ?? "–")",
        "chosen       \(diagnostics.chosen?.rawValue ?? "–")",
        "config read  \(diagnostics.configReadAt.map { DateFormatter.localizedString(from: Date(timeIntervalSince1970: $0 / 1000), dateStyle: .none, timeStyle: .medium) } ?? "–")",
      ]
      if let error { lines.append("error        \(error)") }
      if let s = snapshot {
        lines += [
          "",
          "NETWORK & LATENCY",
          "protocol     \(s.protocol ?? (s.hesp ? "hesp" : "hls"))",
          "behind live  \(number(s.latency)) s (target \(number(s.target)) s)\(s.behind ? ", behind by choice" : "")",
          "latency mode \(s.latencyMode.rawValue) (not applied: AVFoundation keeps its own)",
          "buffer       \(number(s.buffer)) s",
          "video        \(s.videoWidth)×\(s.videoHeight)",
          "bandwidth    \(s.bandwidthEstimate.map { "\(Int(clamping: $0 / 1000)) kbps" } ?? "–")",
          "frames       \(number(s.framesPerSecond)) fps, \(s.droppedFrames) dropped",
          "target dur.  \(number(s.targetDuration)) s\(s.lowLatency ? " (LL-HLS)" : "")",
          "quality cap  \(s.cap.map { "\($0.height)p (\($0.reason?.rawValue ?? "viewer"))" } ?? "none")",
          "renditions   \(s.renditions.map { "\($0.height)p" }.joined(separator: " "))",
          "data saver   \(s.dataSaver ? s.saver.rawValue : "off")",
          "live pause   \(s.livePause.rawValue)",
          "stalls       \(s.stalls), watchdog reloads \(s.reloads)",
        ]
      }
      lines += ["", "DECISIONS"] + decisions.suffix(12).reversed()
      text.text = lines.joined(separator: "\n")
    }
  }
#endif
