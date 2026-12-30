import AVFoundation
import SwiftUI

extension Color {
  static let ink = Color(red: 0.065, green: 0.073, blue: 0.105)
  static let iris = Color(red: 0.67, green: 0.61, blue: 1)
  static let sea = Color(red: 0.39, green: 0.92, blue: 0.80)
}

enum Page: String, CaseIterable {
  case home = "Home"
  case history = "History"
  case words = "Dictionary"
  case settings = "Settings"
  var symbol: String {
    switch self {
    case .home: "house.fill"
    case .history: "clock.arrow.circlepath"
    case .words: "book.closed"
    case .settings: "gearshape"
    }
  }
}

struct Ribbon: View {
  var body: some View {
    Canvas { ctx, size in
      let w = size.width
      let h = size.height
      for n in 0..<40 {
        let f = Double(n) / 39
        var path = Path()
        for i in 0...240 {
          let t = Double(i) / 240
          let envelope = sin(t * .pi)
          let a = sin(11 * t + f * 2.6)
          let b = cos(5 * t - f * 4)
          let point = CGPoint(
            x: t * w, y: h * (0.51 + envelope * (a * 0.24 + b * 0.14 + (f - 0.5) * 0.14)))
          if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        ctx.opacity = 0.22 + 0.55 * pow(abs(f - 0.5) * 2, 4)
        ctx.stroke(
          path,
          with: .linearGradient(
            Gradient(colors: [.clear, .sea, .cyan, .iris, .purple, .clear]),
            startPoint: .zero, endPoint: CGPoint(x: w, y: 0)), lineWidth: 0.95)
      }
    }.accessibilityHidden(true)
  }
}

extension View {
  func surface(_ padding: CGFloat = 18) -> some View {
    self.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
      .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.08)))
  }
  func actionLabel() -> some View {
    font(.system(size: 13, weight: .semibold)).padding(.horizontal, 17).frame(height: 37)
      .foregroundStyle(Color.ink).background(Color.sea, in: Capsule())
  }
}

struct Workspace: View {
  @ObservedObject private var quota = QuotaPause.shared
  @ObservedObject var studio: Studio
  @ObservedObject var history: DictationHistory
  @State var page: Page = .home
  @State private var search = ""
  @State private var copied: UUID?
  @State private var retrying: UUID?
  @State private var errors: [UUID: String] = [:]
  @State private var clear = false
  @State private var draft = ""
  @State private var secret = ""
  @State private var result = ""
  @State private var testing = false
  @AppStorage("speechLanguage") var language = SpeechLanguage.banglish.rawValue
  @ObservedObject private var localModel = LocalModel.shared
  @AppStorage("localTranscription") var local = true
  @AppStorage("liveTranscription") var live = GeminiLive.enabled
  @AppStorage("retryLiveAutomatically") var retryLive = false
  @AppStorage("earlyDictation") var early = true
  @AppStorage("fastSpeech") var fast = false
  @AppStorage("speechVocabulary") var vocabulary = ""
  @AppStorage("geminiSpeechModel") var model = ""

  var words: [String] {
    vocabulary.split(whereSeparator: { $0 == "," || $0 == "\n" }).map { String($0).trimmed }.filter
    { !$0.isEmpty }
  }
  var filtered: [DictationEntry] {
    history.entries.filter { search.isEmpty || $0.text.localizedStandardContains(search) }
  }
  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 9) {
          Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
          Text("Hark").font(.system(size: 25, weight: .bold, design: .rounded))
        }.padding(.leading, 4).padding(.bottom, 27)
        ForEach(Page.allCases, id: \.self) { item in
          Button {
            page = item
          } label: {
            HStack(spacing: 11) {
              Image(systemName: item.symbol).frame(width: 19)
              Text(item.rawValue).fontWeight(.medium)
              Spacer()
            }.padding(.horizontal, 13).frame(height: 40)
              .foregroundStyle(page == item ? Color.sea : .white.opacity(0.68))
              .background(
                page == item ? Color.sea.opacity(0.11) : .clear,
                in: RoundedRectangle(cornerRadius: 10)
              )
              .contentShape(Rectangle())
          }.buttonStyle(.plain)
        }
        Spacer()
        Button {
          page = .settings
        } label: {
          HStack {
            Circle().fill(!quota.blocking && studio.ready ? Color.sea : .orange).frame(
              width: 7, height: 7)
            Text(
              quota.blocking ? "Dictation paused" : studio.ready ? "Ready to dictate" : "Finish setup"
            ).font(
              .system(size: 12, weight: .medium))
          }.padding(10)
        }.buttonStyle(.plain)
      }.padding(.horizontal, 14).padding(.top, 49).padding(.bottom, 18).frame(width: 196)
        .background(.white.opacity(0.026))
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 21) {
          HStack {
            Text(page == .home ? "Dictation" : page.rawValue).font(
              .system(size: 30, weight: .bold, design: .rounded))
            Spacer()
            if page == .home {
              Button {
                page = .settings
              } label: {
                Label(
                  language == "bn"
                    ? "Bengali + English" : language == "en" ? "English" : "Auto-detect",
                  systemImage: "globe"
                )
                .foregroundStyle(.white.opacity(0.8)).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 12).padding(.vertical, 7).background(
                  .white.opacity(0.065), in: Capsule())
              }.buttonStyle(.plain)
            }
          }
          QuotaWarning()
          if let warning = history.storageWarning {
            Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
          }
          switch page {
          case .home: home
          case .history: archive
          case .words: dictionary
          case .settings: settings
          }
        }.padding(.horizontal, 34).padding(.top, 54).padding(.bottom, 28)
      }.id(page).id(quota.paused)
    }
    .frame(minWidth: 820, minHeight: 575)
    .background(
      LinearGradient(
        colors: [
          Color(red: 0.073, green: 0.085, blue: 0.119),
          Color(red: 0.046, green: 0.049, blue: 0.075),
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
    )
    .foregroundStyle(.white).tint(.sea).environment(\.colorScheme, .dark)
  }

  var startCard: some View {
    ZStack(alignment: .leading) {
      LinearGradient(
        colors: [Color.sea.opacity(0.09), Color.iris.opacity(0.12)], startPoint: .leading,
        endPoint: .trailing)
      GeometryReader { bounds in
        Ribbon().frame(width: bounds.size.width * 0.59, height: 210)
          .offset(x: bounds.size.width * 0.45)
      }
      VStack(alignment: .leading, spacing: 13) {
        Text(
          studio.active
            ? "Listening"
            : studio.busy
              ? "Transcribing…" : studio.ready ? "Ready when you are" : "Set up dictation"
        )
        .font(.system(size: 23, weight: .semibold, design: .rounded))
        Text(
          studio.ready
            ? (studio.access.autoPaste ? "Speak naturally in any text field."
              : "Stop dictation, then press ⌘V to paste.")
            : local
              ? "Download the local model and allow microphone access."
              : "Connect Gemini and allow microphone access."
        )
        .foregroundStyle(.white.opacity(0.66)).lineSpacing(3)
        Button {
          if studio.active {
            studio.stop()
          } else if studio.ready {
            studio.begin(.continuous)
          } else {
            page = .settings
          }
        } label: {
          Label(
            studio.active ? "Stop dictation" : studio.ready ? "Start dictation" : "Finish setup",
            systemImage: studio.active ? "stop.fill" : studio.ready ? "mic.fill" : "arrow.right"
          ).actionLabel()
        }.buttonStyle(.plain).padding(.top, 9)
      }.padding(26)
    }.frame(height: 200).clipShape(RoundedRectangle(cornerRadius: 21))
      .overlay(RoundedRectangle(cornerRadius: 21).strokeBorder(.white.opacity(0.11)))
  }

  @ViewBuilder var home: some View {
    if !quota.blocking { startCard }
    if live && !local { LiveUsageMeter() }
    if studio.access.shortcuts {
      HStack(spacing: 18) {
        hint("Hold", studio.access.autoPaste ? "Release to type" : "Release to copy", "mic")
        Divider().frame(height: 34)
        hint("Double-tap", "Tap once to stop", "waveform")
      }.surface()
    }
    HStack {
      Text("Recent dictations").font(.system(size: 17, weight: .semibold))
      Spacer()
      Button("View history →") { page = .history }.buttonStyle(.plain).foregroundStyle(Color.sea)
    }.padding(.top, 6)
    if history.entries.isEmpty { empty }
    ForEach(history.entries.prefix(3)) { row($0) }
  }

  func hint(_ verb: String, _ info: String, _ icon: String) -> some View {
    HStack(spacing: 12) {
      Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Color.iris).frame(width: 22)
      VStack(alignment: .leading, spacing: 5) {
        HStack {
          Text(verb).fontWeight(.semibold)
          Text(studio.key.cap).font(.system(size: 11, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 6).padding(.vertical, 2).background(
              .white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
        }
        Text(info).foregroundStyle(.secondary).font(.system(size: 12))
      }
      Spacer()
    }
  }
  var empty: some View {
    HStack(spacing: 14) {
      Image(systemName: "text.quote").font(.title2).foregroundStyle(Color.iris)
      Text("Your first dictation will appear here.").foregroundStyle(.secondary)
    }.surface(22)
  }

  @ViewBuilder var archive: some View {
    HStack {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      TextField("Search dictations", text: $search).textFieldStyle(.plain)
      if !search.isEmpty {
        Button {
          search = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
        }.buttonStyle(.plain)
      }
      Divider().frame(height: 15)
      Button("Clear all…") { clear = true }.buttonStyle(.plain).foregroundStyle(.secondary)
        .disabled(history.entries.isEmpty || retrying != nil)
        .confirmationDialog("Delete all saved dictations and recordings?", isPresented: $clear) {
          Button("Delete all", role: .destructive) {
            history.clear()
            search = ""
          }
        }
    }.surface(14)
    if history.entries.isEmpty {
      empty
    } else if filtered.isEmpty {
      Text("No matches").foregroundStyle(.secondary)
    }
    LazyVStack(spacing: 12) { ForEach(filtered) { row($0) } }
  }

  func row(_ entry: DictationEntry) -> some View {
    VStack(alignment: .leading, spacing: 11) {
      HStack(spacing: 12) {
        Text(entry.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
        if let file = entry.audioFile {
          Button("Show audio") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)])
          }
          .foregroundStyle(.orange)
          Spacer()
          Button(retrying == entry.id ? "Retrying…" : "Retry") {
            retrying = entry.id
            Task {
              errors[entry.id] = await studio.retryDictation(entry)
              retrying = nil
            }
          }.foregroundStyle(Color.sea).disabled(quota.blocking || retrying != nil)
        } else {
          if !entry.pasted { Text("Not pasted").foregroundStyle(.orange) }
          Spacer()
          Button {
            history.copy(entry)
            copied = entry.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
              if copied == entry.id { copied = nil }
            }
          } label: {
            Label(
              copied == entry.id ? "Copied" : "Copy",
              systemImage: copied == entry.id ? "checkmark" : "doc.on.doc")
          }.foregroundStyle(Color.sea)
        }
        Button {
          history.delete(entry.id)
        } label: {
          Image(systemName: "trash")
        }
        .disabled(retrying == entry.id).foregroundStyle(.secondary).accessibilityLabel("Delete")
      }.font(.system(size: 12, weight: .medium)).buttonStyle(.plain)
      Text(errors[entry.id] ?? entry.text).font(.system(size: 14)).lineSpacing(4).lineLimit(
        page == .home ? 2 : nil
      ).textSelection(.enabled)
    }.surface(16)
  }

  @ViewBuilder var dictionary: some View {
    Text(
      "Help Hark spell names, places and technical terms. Hints go to Gemini only when you use it."
    ).foregroundStyle(.secondary)
    HStack {
      TextField("Add a word or phrase", text: $draft).textFieldStyle(.plain).onSubmit(add)
      Button("Add", action: add).disabled(draft.trimmed.isEmpty || words.count >= 80)
    }.surface(14)
    HStack {
      Text("Saved hints").font(.headline)
      Spacer()
      Text("\(words.count) / 80").monospacedDigit().foregroundStyle(.secondary)
    }
    if words.isEmpty {
      VStack(spacing: 12) {
        Image(systemName: "character.book.closed").font(.system(size: 27)).foregroundStyle(
          Color.iris)
        Text("Add a name you use often").font(.headline)
        Text("Separate multiple names with commas.").foregroundStyle(.secondary)
      }.frame(maxWidth: .infinity).surface(32)
    }
    ForEach(Array(words.enumerated()), id: \.offset) { index, word in
      HStack {
        Text(word)
        Spacer()
        Button {
          var list = words
          list.remove(at: index)
          vocabulary = list.joined(separator: ", ")
        } label: {
          Image(systemName: "xmark")
        }.buttonStyle(.plain).accessibilityLabel("Remove \(word)")
      }.surface(14)
    }
  }
  func add() {
    guard words.count < 80 else { return }
    var list = words
    for value in draft.split(separator: ",").map({ String($0).trimmed })
    where !value.isEmpty && !list.contains(value) && list.count < 80 { list.append(value) }
    vocabulary = list.joined(separator: ", ")
    draft = ""
  }
  func access(_ label: String, _ granted: Bool, _ action: @escaping () -> Void) -> some View {
    HStack {
      Label(label, systemImage: granted ? "checkmark.circle.fill" : "circle")
        .foregroundStyle(granted ? Color.sea : .white)
      Spacer()
      if granted {
        Text("Allowed").foregroundStyle(.secondary)
      } else {
        Button("Allow", action: action)
      }
    }
  }
  @ViewBuilder var settings: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("System access").font(.headline)
      access("Microphone", studio.mic == .authorized) {
        if studio.mic == .notDetermined {
          Task { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        } else {
          privacy("Microphone")
        }
      }
      TimelineView(.periodic(from: .now, by: 2)) { _ in
        HStack {
          Label(
            AVCaptureDevice.default(for: .audio)?.localizedName ?? "No input device",
            systemImage: "mic")
          Spacer()
          Button("Sound settings") {
            NSWorkspace.shared.open(
              URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
          }
        }.font(.callout).foregroundStyle(.secondary)
      }
      if !studio.access.autoPaste {
        Text("Use the floating mic and paste with ⌘V. Each pause updates the clipboard with the full dictation.")
          .font(.callout).foregroundStyle(.secondary)
        access("Optional modifier shortcuts", studio.access.listening) {
          _ = CGRequestListenEventAccess()
        }
        Text("Input Monitoring allows keyboard observation. Hark listens only for modifier changes in this mode. macOS still handles Globe.")
          .font(.caption).foregroundStyle(.secondary)
      }
      access("Optional automatic paste", studio.access.autoPaste) {
        privacy("Accessibility")
      }
      Text("Automatic paste requires broad control of your Mac. Hark checks focus, saves and restores clipboard contents when possible, and sends ⌘V. Leave this off to paste manually.")
        .font(.caption).foregroundStyle(.secondary)
    }.surface()
    LocalModelSettings(enabled: $local, locked: studio.active || studio.busy)
    if !local { gemini }
    VStack(alignment: .leading, spacing: 16) {
      Picker("Shortcut", selection: $studio.key) {
        ForEach(DictationKey.allCases, id: \.self) { Text($0.title).tag($0) }
      }.disabled(studio.active)
      if studio.key.conflictsWithDictation {
        Label(
          "macOS also uses double-Fn for Dictation. In System Settings → Keyboard, set the Globe key to Do Nothing and choose a different Dictation shortcut.",
          systemImage: "exclamationmark.triangle"
        ).font(.callout).foregroundStyle(.orange)
      }
      Picker("Language", selection: $language) {
        ForEach(SpeechLanguage.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
      }
      if !local { geminiOptions }
    }.toggleStyle(.switch).surface()
  }
  @ViewBuilder var geminiOptions: some View {
    Divider()
    Toggle("Gemini Transcribe Live 1", isOn: $live).disabled(studio.active || studio.busy)
    if live {
      Toggle("Retry Live failures automatically", isOn: $retryLive)
        .disabled(studio.active || studio.busy)
      Text(
        "Live streams audio to Google. Automatic retry resends a failed speech clip once to standard Gemini and delivers the result normally. This uses extra quota and may incur charges."
      ).font(.callout).foregroundStyle(.secondary)
    } else {
      HStack {
        Text("Transcribe during pauses")
        Spacer()
        Toggle("Transcribe during pauses", isOn: $early).labelsHidden()
      }
      Text("Send sections before you release the key. This may use more Gemini requests.").font(
        .callout
      ).foregroundStyle(.secondary)
      HStack {
        Text("Try Flash-Lite first")
        Spacer()
        Toggle("Try Flash-Lite first", isOn: $fast).labelsHidden()
      }
      Text("Can be faster, but may change spelling in mixed Bengali and English.").font(.callout)
        .foregroundStyle(.secondary)
      TextField("Custom model (optional)", text: $model)
        .textFieldStyle(.plain).padding(10).background(
          .black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
    }
  }
  var gemini: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Gemini").font(.headline)
        Spacer()
        if studio.configured { Text("Key saved").foregroundStyle(Color.sea) }
        Link("Get API key ↗", destination: URL(string: "https://aistudio.google.com/apikey")!)
      }
      Text(
        "Google receives audio and spelling hints. Billed projects may charge from the first request. Hark keeps the last 100 dictations and failed recordings on this Mac."
      ).foregroundStyle(.secondary).font(.callout)
      HStack {
        SecureField(studio.configured ? "Replace API key" : "Paste Gemini API key", text: $secret)
          .textFieldStyle(.plain).padding(9).background(
            .black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
        Button("Save") {
          do {
            try GeminiSpeech.saveGeminiKey(secret)
            secret = ""
            studio.configured = true
            result = "Key saved"
          } catch { result = error.localizedDescription }
        }.disabled(secret.trimmed.isEmpty || testing)
        Button(testing ? "Checking…" : "Test") {
          testing = true
          Task {
            if live, let key = GeminiSpeech.geminiKey {
              result =
                await GeminiLive(key: key, probe: true).finish()
                ?? "Live unavailable. Check your key, connection and Google AI Studio quota."
            } else {
              result = await studio.transcriber.testGeminiKey()
            }
            testing = false
          }
        }.disabled(quota.paused || !studio.configured || testing)
      }
      if !result.isEmpty { Text(result).font(.caption).textSelection(.enabled) }
    }.surface()
  }
  func privacy(_ pane: String) {
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)")!)
  }
}

@MainActor func renderPreview() {
  NSApp.applicationIconImage = NSImage(contentsOfFile: "Support/Hark.icns")
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let history = DictationHistory(fileURL: scratch.appendingPathComponent("demo.json"))
  let studio = Studio(history: history)
  studio.configured = true
  studio.access = DictationAccess(fullAccess: true, posting: true, listening: false)
  studio.mic = .authorized
  history.record("আজকের meeting-এর notes আমি বিকেলে পাঠিয়ে দেব।", engine: "Gemini")
  history.record("Let's move the design review to Thursday morning.", engine: "Gemini")
  for (index, page) in (Page.allCases + [.home]).enumerated() {
    if index == Page.allCases.count {
      studio.configured = false
      history.clear()
    }
    let host = NSHostingView(
      rootView: Workspace(studio: studio, history: history, page: page).frame(
        width: 920, height: 650))
    let window = NSWindow(
      contentRect: NSRect(x: -30000, y: -30000, width: 920, height: 650), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFrontRegardless()
    RunLoop.current.run(until: Date().addingTimeInterval(0.4))
    host.layoutSubtreeIfNeeded()
    if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
      host.cacheDisplay(in: host.bounds, to: rep)
      try? rep.representation(using: .png, properties: [:])?.write(
        to: URL(fileURLWithPath: ".build/\(studio.configured ? page.rawValue : "Welcome").png"))
    }
    window.close()
  }
}
