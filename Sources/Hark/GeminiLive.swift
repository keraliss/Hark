import Foundation

protocol LiveSocket: AnyObject, Sendable {
  var rejectionCode: Int? { get }
  var rejectionReason: String? { get }
  func resume()
  func send(_ message: URLSessionWebSocketTask.Message) async throws
  func receive() async throws -> URLSessionWebSocketTask.Message
  func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
}

extension URLSessionWebSocketTask: LiveSocket {
  var rejectionCode: Int? { (response as? HTTPURLResponse)?.statusCode }
  var rejectionReason: String? { closeReason.flatMap { String(data: $0, encoding: .utf8) } }
}

/// One manual activity per shortcut hold or continuous dictation segment.
@MainActor final class GeminiLive {
  static let model = "gemini-transcribe-live-1"
  static var enabled: Bool {
    let defaults = UserDefaults.standard
    return defaults.object(forKey: "liveTranscription") as? Bool
      ?? (defaults.object(forKey: "earlyDictation") as? Bool != false
        && GeminiSpeech.modelOverride.isEmpty && !GeminiSpeech.fastSpeech)
  }

  static func setup(language: SpeechLanguage, dictionary: String) -> [String: Any] {
    let codes: [String]
    switch language {
    case .english: codes = ["en-US"]
    case .banglish: codes = ["bn-IN", "en-IN"]
    case .auto: codes = []
    }
    let terms = dictionary.split { $0 == "," || $0 == "\n" }.map { String($0).trimmed }
      .filter { !$0.isEmpty }.prefix(80)
    return [
      "setup": [
        "model": "models/" + model,
        "generationConfig": ["responseModalities": ["TEXT"]],
        "realtimeInputConfig": ["automaticActivityDetection": ["disabled": true]],
        "inputAudioTranscription": [
          "mode": "VERBATIM", "languageCodes": codes, "customVocabulary": Array(terms),
        ] as [String: Any],
      ] as [String: Any]
    ]
  }

  struct Reply: Decodable {
    struct Ready: Decodable {}
    struct Rejection: Decodable {
      let code: Int?
      let message, status: String?
    }
    let error: Rejection?
    struct Content: Decodable {
      struct Transcript: Decodable { let text: String? }
      let inputTranscription: Transcript?
      let turnComplete: Bool?
      let generationComplete: Bool?
    }
    struct Usage: Decodable { let promptTokenCount: Int? }
    let usageMetadata: Usage?
    let setupComplete: Ready?
    let serverContent: Content?
  }

  private let socket: any LiveSocket
  private let input: AsyncStream<Data>.Continuation
  private let result: Task<String, Error>
  private var deadline: Task<Void, Never>?
  private(set) var failure: String?
  private var timedOut = false

  convenience init(key: String, probe: Bool = false, started: Date = Date()) {
    var url = URLComponents(
      string:
        "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
    )!
    url.queryItems = [URLQueryItem(name: "key", value: key)]
    self.init(
      socket: URLSession.shared.webSocketTask(with: url.url!), probe: probe,
      started: started, usage: probe ? nil : .shared,
      dictionary: probe ? "" : GeminiSpeech.vocabulary)
  }

  init(
    socket: any LiveSocket, probe: Bool = false, started: Date = Date(), usage: UsageStore? = nil,
    dictionary: String = "", quota: QuotaPause? = nil
  ) {
    self.socket = socket
    let gate = quota ?? QuotaPause.shared
    let (stream, input) = AsyncStream<Data>.makeStream()
    self.input = input
    let language = SpeechLanguage.saved
    let config = Self.setup(language: language, dictionary: dictionary)
    let setupTimeout = Task {
      try? await sleepMS(8000)
      if !Task.isCancelled { socket.cancel(with: .goingAway, reason: nil) }
    }
    result = Task {
      defer {
        gate.check(code: socket.rejectionCode, detail: socket.rejectionReason)
        usage?.save()
        setupTimeout.cancel()
        input.finish()
        socket.cancel(with: .normalClosure, reason: nil)
      }
      @MainActor func send(_ json: [String: Any]) async throws {
        guard !gate.paused else { throw HarkError(QuotaPause.message) }
        let bytes = try JSONSerialization.data(withJSONObject: json)
        try await socket.send(.string(String(decoding: bytes, as: UTF8.self)))
      }
      @MainActor @Sendable func receive() async throws -> Reply {
        let data: Data
        let message: URLSessionWebSocketTask.Message
        do { message = try await socket.receive() } catch {
          gate.check(code: socket.rejectionCode, detail: socket.rejectionReason)
          throw error
        }
        switch message {
        case .data(let bytes): data = bytes
        case .string(let string): data = Data(string.utf8)
        @unknown default: throw HarkError("Unknown Live response")
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        if let error = reply.error {
          gate.check(
            code: error.code,
            detail: [error.status, error.message].compactMap { $0 }.joined(separator: " "))
          throw HarkError("Google rejected the Live request.")
        }
        return reply
      }
      guard !gate.paused else { throw HarkError(QuotaPause.message) }
      socket.resume()
      try await send(config)
      guard try await receive().setupComplete != nil else { throw HarkError("Live setup failed") }
      setupTimeout.cancel()
      if probe { return "Connected to " + Self.model }
      try await send(["realtimeInput": ["activityStart": [:] as [String: String]]])
      async let transcript = Self.collect(receive, usage: usage) {
        socket.cancel(with: .normalClosure, reason: nil)
      }
      for await chunk in stream {
        try Task.checkCancellation()
        try await send([
          "realtimeInput": [
            "audio": [
              "mimeType": "audio/pcm;rate=16000", "data": chunk.base64EncodedString(),
            ]
          ]
        ])
        usage?.sent(chunk.count, started: started)
      }
      try await send(["realtimeInput": ["activityEnd": [:] as [String: String]]])
      let text = try await transcript
      return language == .banglish ? MixedScript.restore(text, dictionary: dictionary) : text
    }
  }

  static func collect(
    _ receive: () async throws -> Reply, usage: UsageStore?,
    closeEmptyTurn: @escaping @Sendable () -> Void = {}
  ) async throws -> String {
    var words = [String]()
    var grace: Task<Void, Never>?
    defer { grace?.cancel() }
    while true {
      let reply: Reply
      do { reply = try await receive() } catch {
        if grace != nil { throw HarkError("Gemini returned no speech for this clip.") }
        throw error
      }
      if let prompt = reply.usageMetadata?.promptTokenCount { usage?.save(prompt: prompt) }
      guard let content = reply.serverContent else { continue }
      if let text = content.inputTranscription?.text?.trimmed, !text.isEmpty { words.append(text) }
      // Google delivers input transcription independently from both completion events.
      if !words.isEmpty
        && (grace != nil || content.turnComplete == true || content.generationComplete == true)
      {
        return words.joined(separator: " ")
      }
      if content.turnComplete == true && grace == nil {
        grace = Task {
          do { try await sleepMS(1200) } catch { return }
          closeEmptyTurn()
        }
      }
    }
  }

  private func armTimeout() {
    deadline?.cancel()
    deadline = Task { [weak self] in
      try? await sleepMS(8000)
      if !Task.isCancelled {
        self?.timedOut = true
        self?.cancel()
      }
    }
  }

  func append(_ data: Data) { input.yield(data) }
  func cancel() {
    deadline?.cancel()
    input.finish()
    socket.cancel(with: .goingAway, reason: nil)
    result.cancel()
  }

  func finish() async -> String? {
    input.finish()
    armTimeout()
    defer { deadline?.cancel() }
    return await withTaskCancellationHandler {
      do { return try await result.value } catch {
        // Never put a raw URLSession error (which can contain the key) into History.
        if timedOut || (error as? URLError)?.code == .timedOut {
          failure = "Gemini Live timed out."
        } else if let local = error as? HarkError {
          failure = local.message
        } else if error is DecodingError {
          failure = "Gemini Live returned an unreadable response."
        } else {
          failure = "Gemini Live connection failed."
        }
        return nil
      }
    } onCancel: {
      Task { @MainActor in self.cancel() }
    }
  }
}
