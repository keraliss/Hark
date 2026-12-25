import SwiftUI

/// Idle is always visible. It never starts audio capture until explicitly pressed.
struct IdlePill: View {
  let key: String
  var expanded = false
  var hover: (Bool) -> Void = { _ in }
  let start: () -> Void

  var body: some View {
    Button(action: start) {
      ZStack {
        Capsule().fill(.black)
          .overlay(Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 0.7))
        if expanded {
          HStack(spacing: 6) {
            Image(systemName: "mic.fill").foregroundStyle(Color.mint)
            Text("Start")
            if !key.isEmpty {
              Text(key).font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
            }
          }
          .font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
        }
      }
      .frame(width: expanded ? 104 : 42, height: expanded ? 26 : 8)
      // Keep a comfortable target above the bar, with the bar itself at the bottom edge.
      .frame(minWidth: 50, minHeight: 20, alignment: .bottom)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover(perform: hover)
    .accessibilityLabel("Microphone off. Start continuous dictation")
    .help(key.isEmpty ? "Click to dictate continuously" : "Click to dictate continuously or hold \(key) for one phrase")
    .fixedSize()
  }
}

/// Dedicated capture surface. An older upload cannot replace the live microphone.
struct RecordingPill: View {
  @ObservedObject var meter: VoiceMeter
  private var active: Bool { meter.listening }
  let continuous: Bool
  let key: String
  let processing: Bool
  let notice: String
  var stop: () -> Void = {}
  @Environment(\.accessibilityReduceMotion) private var still

  private var title: String {
    if !active { return "Starting mic…" }
    return continuous ? "Continuous" : "Listening"
  }

  private var issue: String? {
    guard continuous, !notice.isEmpty else { return nil }
    return notice
  }

  var body: some View {
    VStack(spacing: 5) {
      if let issue {
        Text(issue).font(.system(size: 12)).foregroundStyle(.white)
          .lineLimit(2).frame(maxWidth: 320).padding(9)
          .background(Color.ink, in: RoundedRectangle(cornerRadius: 12))
      }
      if continuous {
        Button(action: stop) { microphone.contentShape(Capsule()) }
          .buttonStyle(.plain).help("Stop dictation")
          .accessibilityLabel("Stop continuous dictation")
      } else {
        microphone
      }
    }
    .fixedSize()
  }

  private var microphone: some View {
    HStack(spacing: 7) {
      Image(systemName: active ? "mic.fill" : "mic")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(active ? Color.mint : .white.opacity(0.7))
      if active {
        HStack(spacing: 2) {
          ForEach(Array(meter.samples.suffix(12).enumerated()), id: \.offset) { index, level in
            Capsule().fill(index < 6 ? Color.mint : Color.iris)
              .frame(width: 2, height: 3 + 13 * level)
          }
        }
        .animation(still ? nil : .linear(duration: 0.07), value: meter.samples)
      } else {
        Text("Starting…").font(.system(size: 10)).foregroundStyle(.white)
      }
      if processing { ProgressView().controlSize(.mini).accessibilityLabel("Transcribing") }
      if continuous {
        Image(systemName: "stop.fill").font(.system(size: 8))
          .foregroundStyle(.white).frame(width: 17, height: 17)
          .background(.white.opacity(0.16), in: Circle())
      }
    }
    .padding(.leading, 10).padding(.trailing, continuous ? 6 : 10)
    .frame(height: 28)
    .background(.black, in: Capsule())
    .overlay(Capsule().strokeBorder(.white.opacity(0.2)))
    .environment(\.colorScheme, .dark)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(processing ? "\(title), transcribing" : title)
    .help(continuous ? "Click to stop" : "Release \(key) to finish")
    .fixedSize()
  }
}

struct DictationProgress: View {
  let status: String
  let canCancel: Bool
  var body: some View {
    HStack(spacing: 6) {
      ProgressView().controlSize(.mini).tint(Color.mint)
      Text(status).font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
    }
    .padding(.horizontal, 10).frame(height: 26)
    .background(.black, in: Capsule())
    .overlay(Capsule().strokeBorder(.white.opacity(0.2)))
    .environment(\.colorScheme, .dark)
    .accessibilityHint(canCancel ? "Press Escape to cancel" : "")
    .fixedSize()
  }
}
