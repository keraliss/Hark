import CryptoKit
import SwiftUI
import whisper

/// One recording being transcribed, by Google or on this Mac.
@MainActor protocol SpeechSession: AnyObject {
  func append(_ data: Data)
  func cancel()
  func resolve(
    allowRetry: Bool, retry: () async -> (String?, String)
  ) async -> (String?, String?, String)
}

extension GeminiLive: SpeechSession {}

/// The Whisper weights. Downloaded once, then dictation needs no network.
@MainActor final class LocalModel: ObservableObject {
  static let shared = LocalModel()
  nonisolated static let title = "Whisper small"
  nonisolated static let bytes = 190_085_487
  nonisolated static let sha256 = "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"
  nonisolated static let source = URL(
    string:
      "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small-q5_1.bin"
  )!
  nonisolated static let file = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Hark/models/ggml-small-q5_1.bin")

  /// Local is the default. Nothing is sent to Google unless this is turned off.
  nonisolated static var enabled: Bool {
    UserDefaults.standard.object(forKey: "localTranscription") as? Bool ?? true
  }

  @Published private(set) var installed: Bool
  @Published private(set) var percent: Int?
  @Published private(set) var problem = ""
  private var watch: NSKeyValueObservation?

  private init() {
    let size = try? FileManager.default.attributesOfItem(atPath: Self.file.path)[.size] as? Int
    installed = size == Self.bytes
  }

  func download() {
    guard percent == nil, !installed else { return }
    percent = 0
    problem = ""
    let task = URLSession.shared.downloadTask(with: Self.source) { file, _, error in
      // URLSession deletes the file when this returns, so check and move it here.
      var problem = ""
      do {
        guard let file else { throw error ?? HarkError("Download failed.") }
        try Self.install(file, to: Self.file, sha256: Self.sha256)
      } catch { problem = error.localizedDescription }
      Task { @MainActor [problem] in
        self.watch = nil
        self.percent = nil
        self.problem = problem
        self.installed = problem.isEmpty
      }
    }
    watch = task.progress.observe(\.fractionCompleted) { progress, _ in
      let percent = Int(progress.fractionCompleted * 100)
      Task { @MainActor in
        if let old = self.percent, percent > old { self.percent = percent }
      }
    }
    task.resume()
  }

  nonisolated static func install(_ download: URL, to file: URL, sha256: String) throws {
    let data = try Data(contentsOf: download, options: .mappedIfSafe)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    guard digest == sha256 else { throw HarkError("The model download is damaged. Try again.") }
    let files = FileManager.default
    try files.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    if files.fileExists(atPath: file.path) { try files.removeItem(at: file) }
    try files.moveItem(at: download, to: file)
  }
}

/// Runs Whisper on a private queue, one clip at a time.
final class WhisperEngine: @unchecked Sendable {
  static let shared = WhisperEngine(LocalModel.file)

  final class Stop: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var requested: Bool { lock.withLock { value } }
    func request() { lock.withLock { value = true } }
  }

  private let file: URL
  private let queue = DispatchQueue(label: "com.keraliss.hark.whisper", qos: .userInitiated)
  private var context: OpaquePointer?
  private var uses = 0

  init(_ file: URL) { self.file = file }

  /// Load while the user is still speaking.
  func warm() { queue.async { _ = try? self.load() } }

  /// Metal aborts the process at exit if a model is still loaded.
  func unload() { queue.sync { release() } }

  private func release() {
    if let context { whisper_free(context) }
    context = nil
  }

  private func load() throws -> OpaquePointer {
    uses += 1
    let use = uses
    // Give the memory back when dictation has been idle for five minutes.
    queue.asyncAfter(deadline: .now() + 300) { if self.uses == use { self.release() } }
    if let context { return context }
    whisper_log_set({ _, _, _ in }, nil)
    var options = whisper_context_default_params()
    options.flash_attn = true
    guard let loaded = whisper_init_from_file_with_params(file.path, options) else {
      throw HarkError("Could not load the local model. Download it again in Settings.")
    }
    context = loaded
    return loaded
  }

  func transcribe(
    _ samples: [Float], language: SpeechLanguage, dictionary: String, stop: Stop = Stop()
  ) async throws -> String {
    let text = try await withCheckedThrowingContinuation { continuation in
      queue.async {
        continuation.resume(
          with: Result { try self.run(samples, language, dictionary, stop) })
      }
    }
    return language == .banglish ? MixedScript.restore(text, dictionary: dictionary) : text
  }

  private func run(
    _ samples: [Float], _ language: SpeechLanguage, _ dictionary: String, _ stop: Stop
  ) throws -> String {
    guard !stop.requested else { throw CancellationError() }
    let context = try load()
    // Whisper skips clips shorter than a second.
    let audio = samples + [Float](repeating: 0, count: max(0, 17600 - samples.count))
    var options = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
    options.print_progress = false
    options.print_timestamps = false
    options.no_context = true
    options.suppress_nst = true
    options.abort_callback = { Unmanaged<Stop>.fromOpaque($0!).takeUnretainedValue().requested }
    options.abort_callback_user_data = Unmanaged.passUnretained(stop).toOpaque()
    // Forcing Bengali garbles English sentences, so let Whisper detect the language of each clip.
    let status = withExtendedLifetime(stop) {
      (language == .english ? "en" : "auto").withCString { code in
        dictionary.withCString { hints in
          options.language = code
          options.initial_prompt = hints
          return whisper_full(context, options, audio, Int32(audio.count))
        }
      }
    }
    guard !stop.requested else { throw CancellationError() }
    guard status == 0 else { throw HarkError("Local transcription failed.") }
    let text = (0..<whisper_full_n_segments(context)).compactMap {
      whisper_full_get_segment_text(context, $0).map { String(cString: $0) }
    }.joined().trimmed
    return GeminiSpeech.junk(text) ? "" : text
  }
}

@MainActor final class LocalSession: SpeechSession {
  private let engine: WhisperEngine
  private let stop = WhisperEngine.Stop()
  private var pcm = Data()

  init(engine: WhisperEngine = .shared) {
    self.engine = engine
    engine.warm()
  }

  func append(_ data: Data) { pcm.append(data) }
  func cancel() { stop.request() }

  /// Never falls back to Google. A failed clip stays in History.
  func resolve(
    allowRetry: Bool, retry: () async -> (String?, String)
  ) async -> (String?, String?, String) {
    let samples = Self.samples(pcm)
    pcm = Data()
    return await withTaskCancellationHandler {
      do {
        let text = try await engine.transcribe(
          samples, language: .saved, dictionary: GeminiSpeech.vocabulary, stop: stop)
        return (text, nil, LocalModel.title)
      } catch { return (nil, error.localizedDescription, LocalModel.title) }
    } onCancel: {
      stop.request()
    }
  }

  static func samples(_ pcm: Data) -> [Float] {
    pcm.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
  }
}

struct LocalModelSettings: View {
  @ObservedObject private var model = LocalModel.shared
  @Binding var enabled: Bool
  let locked: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Toggle("Transcribe on this Mac", isOn: $enabled).toggleStyle(.switch).disabled(locked)
        .font(.headline)
      Text(
        "Audio stays on this Mac and works offline. Good for English. Bengali is not reliable yet. Turn this off to use Gemini."
      ).font(.callout).foregroundStyle(.secondary)
      if enabled {
        HStack {
          Text(LocalModel.title)
          Spacer()
          if model.installed {
            Text("Downloaded").foregroundStyle(Color.sea)
          } else if let percent = model.percent {
            Text("Downloading… \(percent)%").monospacedDigit().foregroundStyle(.secondary)
          } else {
            Button("Download (190 MB)") { model.download() }
          }
        }
        if !model.problem.isEmpty {
          Text(model.problem).font(.caption).foregroundStyle(.orange)
        }
      }
    }.surface()
  }
}
