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
      let interimInputTranscription: Transcript?
      let interrupted: Bool?
      let turnComplete: Bool?
      let generationComplete: Bool?
    }
    struct Usage: Decodable { let promptTokenCount: Int? }
    let usageMetadata: Usage?
    let setupComplete: Ready?
    let serverContent: Content?
  }

  @MainActor private final class Connection {
    var socket: any LiveSocket
    var rejected = false
    var setupExpired = false
    init(_ socket: any LiveSocket) { self.socket = socket }
  }
  private let gate: QuotaPause
  private let connection: Connection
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
    let endpoint = url.url!
    self.init(
      socket: URLSession.shared.webSocketTask(with: endpoint), probe: probe,
      started: started, usage: probe ? nil : .shared,
      dictionary: probe ? "" : GeminiSpeech.vocabulary,
      reconnect: { URLSession.shared.webSocketTask(with: endpoint) })
  }

  init(
    socket: any LiveSocket, probe: Bool = false, started: Date = Date(), usage: UsageStore? = nil,
    dictionary: String = "", quota: QuotaPause? = nil, reconnect: (() -> any LiveSocket)? = nil
  ) {
    let link = Connection(socket)
    self.connection = link
    let gate = quota ?? QuotaPause.shared
    self.gate = gate
    let (stream, input) = AsyncStream<Data>.makeStream()
    self.input = input
    let language = SpeechLanguage.saved
    let config = Self.setup(language: language, dictionary: dictionary)
    let setupDeadline = ContinuousClock.now + .seconds(8)
    let setupTimeout = Task {
      try? await sleepMS(8000)
      if !Task.isCancelled {
        link.setupExpired = true
        link.socket.cancel(with: .goingAway, reason: nil)
      }
    }
    result = Task {
      defer {
        gate.check(code: link.socket.rejectionCode, detail: link.socket.rejectionReason)
        usage?.save()
        setupTimeout.cancel()
        input.finish()
        link.socket.cancel(with: .normalClosure, reason: nil)
      }
      @MainActor func send(_ json: [String: Any]) async throws {
        guard !gate.paused else { throw HarkError(QuotaPause.message) }
        let bytes = try JSONSerialization.data(withJSONObject: json)
        try await link.socket.send(.string(String(decoding: bytes, as: UTF8.self)))
      }
      @MainActor @Sendable func receive() async throws -> Reply {
        let data: Data
        let message: URLSessionWebSocketTask.Message
        do { message = try await link.socket.receive() } catch {
          gate.check(code: link.socket.rejectionCode, detail: link.socket.rejectionReason)
          throw error
        }
        switch message {
        case .data(let bytes): data = bytes
        case .string(let string): data = Data(string.utf8)
        @unknown default: throw HarkError("Unknown Live response")
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        if let error = reply.error {
          link.rejected = true
          gate.check(
            code: error.code,
            detail: [error.status, error.message].compactMap { $0 }.joined(separator: " "))
          throw HarkError("Google rejected the Live request.")
        }
        return reply
      }
      // Only the handshake can be repeated. Audio remains buffered until it succeeds.
      for attempt in 0...1 {
        try Task.checkCancellation()
        guard !gate.paused else { throw HarkError(QuotaPause.message) }
        do {
          link.socket.resume()
          try await send(config)
          while true {
            let reply = try await receive()
            if reply.setupComplete != nil { break }
            guard reply.usageMetadata != nil else { throw HarkError("Live setup failed") }
          }
          break
        } catch {
          let code = link.socket.rejectionCode
          let blocked = gate.check(code: code, detail: link.socket.rejectionReason)
          guard attempt == 0, !probe, !blocked, !Task.isCancelled, let reconnect,
            Self.transientHandshake(error, code: code)
          else { throw error }
          link.socket.cancel(with: .goingAway, reason: nil)
          try await sleepMS(150)
          try Task.checkCancellation()
          guard ContinuousClock.now < setupDeadline else { throw URLError(.timedOut) }
          link.socket = reconnect()
        }
      }
      setupTimeout.cancel()
      if probe { return "Connected to " + Self.model }
      try await send(["realtimeInput": ["activityStart": [:] as [String: String]]])
      let activeSocket = link.socket
      async let transcript = Self.collect(receive, usage: usage) {
        activeSocket.cancel(with: .normalClosure, reason: nil)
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

  private static func transientHandshake(_ error: Error, code: Int?) -> Bool {
    if let code, code >= 400 { return [502, 503, 504].contains(code) }
    guard let urlError = error as? URLError else { return false }
    return [.networkConnectionLost, .cannotConnectToHost, .timedOut].contains(urlError.code)
  }

  static func collect(
    _ receive: () async throws -> Reply, usage: UsageStore?,
    closeTurn: @escaping @Sendable () -> Void = {}
  ) async throws -> String {
    var words = [String]()
    var pendingSpeech = false
    var completionSeen = false
    var expired = false
    var grace: Task<Void, Never>?
    defer { grace?.cancel() }
    while true {
      let reply: Reply
      do { reply = try await receive() } catch {
        guard expired, !Task.isCancelled else { throw error }
        if pendingSpeech { throw HarkError("Gemini did not finalize the last phrase.") }
        guard !words.isEmpty else { throw HarkError("Gemini returned no speech for this clip.") }
        return words.joined(separator: " ")
      }
      if let prompt = reply.usageMetadata?.promptTokenCount { usage?.save(prompt: prompt) }
      guard let content = reply.serverContent else { continue }
      if content.interrupted == true { throw HarkError("Gemini interrupted the transcription.") }
      if content.interimInputTranscription?.text?.trimmed.isEmpty == false { pendingSpeech = true }
      if let text = content.inputTranscription?.text?.trimmed, !text.isEmpty {
        words.append(text)
        pendingSpeech = false
      }
      // Google delivers input transcription independently from both completion events.
      if content.generationComplete == true || content.turnComplete == true {
        completionSeen = true
      }
      guard completionSeen else { continue }
      let hasFinal = !words.isEmpty && !pendingSpeech
      if hasFinal && content.turnComplete == true { return words.joined(separator: " ") }
      // Allow additional late fragments to arrive. A disconnected socket is not a
      // successful completion unless we closed it ourselves after the grace period.
      grace?.cancel()
      grace = Task {
        do { try await sleepMS(hasFinal ? 120 : 1200) } catch { return }
        guard !Task.isCancelled else { return }
        expired = true
        closeTurn()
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
    connection.socket.cancel(with: .goingAway, reason: nil)
    result.cancel()
  }

  /// Keep recovery in the original delivery queue, so a later phrase cannot overtake it.
  func resolve(
    allowRetry: Bool, retry: () async -> (String?, String)
  ) async -> (String?, String?, String) {
    if let text = await finish() { return (text, nil, Self.model) }
    let code = connection.socket.rejectionCode
    let blocked = gate.paused || connection.rejected
      || (code.map { (400..<500).contains($0) } ?? false)
    if allowRetry && !blocked && !Task.isCancelled && (!result.isCancelled || timedOut) {
      let (words, engine) = await retry()
      if let words, !words.trimmed.isEmpty { return (words, nil, engine) }
      return (nil, gate.paused ? QuotaPause.message : "Live and standard transcription failed.", engine)
    }
    return (nil, gate.paused ? QuotaPause.message : failure, Self.model)
  }

  func finish() async -> String? {
    input.finish()
    armTimeout()
    defer { deadline?.cancel() }
    return await withTaskCancellationHandler {
      do { return try await result.value } catch {
        // Never put a raw URLSession error (which can contain the key) into History.
        if timedOut || connection.setupExpired || (error as? URLError)?.code == .timedOut {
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
