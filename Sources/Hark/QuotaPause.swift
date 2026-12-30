import SwiftUI

/// A provider refusal is a stop signal, not evidence that the next request will be free.
@MainActor final class QuotaPause: ObservableObject {
  static let shared = QuotaPause(defaults: .standard)
  static let message = "Google limit or billing issue. Paused. Open Hark before resuming."
  private let defaults: UserDefaults
  private let key = "googleQuotaPaused"
  @Published private(set) var paused: Bool
  /// Google limits do not affect transcription on this Mac.
  var blocking: Bool { paused && !LocalModel.enabled }

  init(defaults: UserDefaults) {
    self.defaults = defaults
    paused = defaults.bool(forKey: key)
  }

  @discardableResult
  func check(code: Int?, detail: String?) -> Bool {
    let text = detail?.lowercased() ?? ""
    let markers = [
      "resource_exhausted", "resource exhausted", "quota", "rate limit",
      "rate_limit", "billing", "payment required", "free tier", "insufficient credits",
      "credit balance", "too many requests",
    ]
    if !paused && (code == 429 || code == 402 || markers.contains(where: text.contains)) {
      defaults.set(true, forKey: key)
      paused = true
    }
    return paused
  }

  func resume() {
    defaults.set(false, forKey: key)
    paused = false
  }
}

struct QuotaWarning: View {
  @ObservedObject private var quota = QuotaPause.shared
  @State private var confirm = false
  @AppStorage("localTranscription") private var local = true
  var body: some View {
    if quota.paused && !local {
      VStack(alignment: .leading, spacing: 10) {
        Label("Google limit or billing issue · Dictation paused", systemImage: "pause.circle.fill")
          .foregroundStyle(.orange).font(.headline)
        Text(
          "Wait for the limit to reset or check your project. A billed project may charge for the next request. Hark cannot check your balance."
        )
        HStack {
          Link(
            "Check limits ↗", destination: URL(string: "https://aistudio.google.com/rate-limit")!)
          Link("Billing ↗", destination: URL(string: "https://aistudio.google.com/billing")!)
          Spacer()
          Button("Resume…") { confirm = true }
            .alert("Resume Google requests?", isPresented: $confirm) {
              Button("Stay paused", role: .cancel) {}
              Button("Resume") { quota.resume() }
            } message: {
              Text(
                "Charges may apply if billing is enabled. Resuming does not upgrade your plan or resend recordings."
              )
            }
        }
      }.surface(16)
    }
  }
}
