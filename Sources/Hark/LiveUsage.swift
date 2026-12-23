import SwiftUI

/// Audio sent by this installation only. Quota is project-wide and not exposed by the socket.
struct LiveUsage: Codable {
  static let freeTPM = 50_000
  private var seconds: [Int: Int] = [:]
  private var day = Date.distantPast
  private var dailyBytes = 0
  private var latestStart = Date.distantPast
  private var latestBytes = 0
  var latest: Int { Int((Double(latestBytes) / 1280).rounded()) }
  var lastPrompt: Int?

  mutating func record(bytes: Int, at date: Date, started: Date) {
    let second = Int(date.timeIntervalSince1970)
    if seconds[second] == nil { seconds = seconds.filter { $0.key > second - 60 } }
    seconds[second, default: 0] += bytes
    let start = Calendar.current.startOfDay(for: date)
    if day != start {
      day = start
      dailyBytes = 0
    }
    dailyBytes += bytes
    if started > latestStart {
      latestStart = started
      latestBytes = 0
    }
    if started == latestStart { latestBytes += bytes }
  }

  // 16 kHz signed mono PCM at 25 audio tokens per second.
  func minute(at date: Date) -> Int {
    let now = Int(date.timeIntervalSince1970)
    let bytes = seconds.filter { (now - 59...now).contains($0.key) }.values.reduce(0, +)
    return Int((Double(bytes) / 1280).rounded())
  }

  func today(at date: Date) -> Int {
    Calendar.current.isDate(day, inSameDayAs: date) ? Int((Double(dailyBytes) / 1280).rounded()) : 0
  }
}

@MainActor final class UsageStore {
  private static let key = "geminiLiveAudioUsage"
  static let shared = UsageStore()
  private(set) var totals =
    UserDefaults.standard.data(forKey: key)
    .flatMap { try? JSONDecoder().decode(LiveUsage.self, from: $0) } ?? LiveUsage()
  private var savedSecond = 0

  func sent(_ bytes: Int, started: Date) {
    let now = Date()
    totals.record(bytes: bytes, at: now, started: started)
    let second = Int(now.timeIntervalSince1970)
    if second != savedSecond {
      savedSecond = second
      save()
    }
  }

  func save(prompt: Int? = nil) {
    if let prompt { totals.lastPrompt = prompt }
    if let data = try? JSONEncoder().encode(totals) {
      UserDefaults.standard.set(data, forKey: Self.key)
    }
  }
}

struct LiveUsageMeter: View {
  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let usage = UsageStore.shared.totals
      let used = usage.minute(at: context.date)
      let free = LiveUsage.freeTPM
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("Gemini Live · Last 60 seconds").fontWeight(.semibold)
          Spacer()
          Link(
            "Project limits ↗", destination: URL(string: "https://aistudio.google.com/rate-limit")!
          )
          .foregroundStyle(Color.sea)
        }
        ProgressView(value: Double(min(used, free)), total: Double(free)).tint(Color.sea)
        HStack {
          if QuotaPause.shared.paused {
            Text("≈\(used) audio tokens used")
          } else {
            Text("≈\(used) used · ≈\(max(0, free-used)) left of \(free) TPM")
          }
          Spacer()
          Text("Latest ≈\(usage.latest) · Today ≈\(usage.today(at: context.date))")
        }.monospacedDigit()
        if let prompt = usage.lastPrompt {
          Text("Last Google report · \(prompt) input tokens")
        }
        Text(
          "Estimated audio tokens on this Mac against the free tier. Other project usage excluded."
        )
        .font(.caption).foregroundStyle(.secondary)
      }.surface(16)
    }
  }
}
