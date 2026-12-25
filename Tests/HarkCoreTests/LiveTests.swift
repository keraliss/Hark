import AVFoundation
import Foundation
import Testing

@testable import Hark

private final class FakeSocket: LiveSocket, @unchecked Sendable {
  let rejectionCode: Int?
  let rejectionReason: String?
  let rejection: String?
  let dropAfterAudio: Bool
  init(code: Int? = nil, reason: String? = nil, rejection: String? = nil, dropAfterAudio: Bool = false) {
    self.dropAfterAudio = dropAfterAudio
    self.rejectionCode = code
    self.rejectionReason = reason
    self.rejection = rejection
  }
  private let lock = NSLock()
  private var messages: [String] = []
  private let (events, feed) = AsyncStream<String>.makeStream()
  var sent: [String] { lock.withLock { messages } }
  func resume() {}
  func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) { feed.finish() }
  func send(_ message: URLSessionWebSocketTask.Message) async throws {
    guard case .string(let json) = message else { throw HarkError("Expected JSON") }
    lock.withLock { messages.append(json) }
    if json.contains("setup"), let rejection {
      feed.yield(rejection)
      return
    }
    if json.contains("setup"), rejectionCode != nil || rejectionReason != nil {
      feed.finish()
      return
    }
    if json.contains("setup") { feed.yield(#"{"setupComplete":{}}"#) }
    if dropAfterAudio && json.contains("AQI=") {
      feed.yield(#"{"serverContent":{"inputTranscription":{"text":"partial"}}}"#)
      feed.finish()
      return
    }
    if json.contains("activityEnd") {
      feed.yield(#"{"serverContent":{"interimInputTranscription":{"text":"discard"}}}"#)
      feed.yield(#"{"serverContent":{"inputTranscription":{"text":"আজ"}}}"#)
      feed.yield(#"{"serverContent":{"inputTranscription":{"text":"meeting আছে।"}}}"#)
      feed.yield(#"{"serverContent":{"turnComplete":true}}"#)
    }
  }
  func receive() async throws -> URLSessionWebSocketTask.Message {
    for await event in events { return .data(Data(event.utf8)) }
    if dropAfterAudio { throw URLError(.networkConnectionLost) }
    throw CancellationError()
  }
}

@MainActor @Test func liveProtocol() async throws {
  let socket = FakeSocket()
  let live = GeminiLive(socket: socket)
  live.append(Data([1, 2]))
  live.append(Data([3, 4]))
  let text = await live.finish()
  #expect(text == "আজ meeting আছে।")
  let sent = socket.sent
  try #require(sent.count == 5)
  #expect(sent[0].contains(GeminiLive.model))
  #expect(sent[1].contains("activityStart"))
  #expect(sent[2].contains("AQI="))
  #expect(sent[3].contains("AwQ="))
  #expect(sent[4].contains("activityEnd"))
}

@MainActor @Test func liveProbeAndCancellation() async {
  let socket = FakeSocket()
  let check = await GeminiLive(socket: socket, probe: true).finish()
  #expect(check != nil)
  #expect(socket.sent.count == 1)
  let live = GeminiLive(socket: FakeSocket())
  live.cancel()
  let text = await live.finish()
  #expect(text == nil)
}

@MainActor @Test func liveBilingualSetup() throws {
  let json = GeminiLive.setup(language: .banglish, dictionary: " Hark, SwiftUI\nCodex")
  #expect(JSONSerialization.isValidJSONObject(json))
  let setup = try #require(json["setup"] as? [String: Any])
  let config = try #require(setup["inputAudioTranscription"] as? [String: Any])
  #expect(config["languageCodes"] as? [String] == ["bn-IN", "en-IN"])
  #expect(config["customVocabulary"] as? [String] == ["Hark", "SwiftUI", "Codex"])
}

@MainActor @Test func livePCMAndRecovery() throws {
  let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
  let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
  buffer.frameLength = 4800
  for i in 0..<4800 { buffer.floatChannelData?[0][i] = sin(Float(i) * 0.05) }
  let converter = LivePCM()
  var pcm = Data()
  for _ in 0..<10 { pcm.append(try #require(converter.convert(buffer))) }
  pcm.append(try #require(converter.convert(nil)))
  #expect(pcm.count == 32000)
  #expect(pcm.contains { $0 != 0 })
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appendingPathComponent("dictations.json")
  let entry = DictationHistory(fileURL: file).recordFailed(
    audioData: WAVEncoder.wrap(pcm),
    error: "offline", engine: GeminiLive.model)
  let history = DictationHistory(fileURL: file)
  let path = try #require(history.entries.first?.audioFile)
  #expect(path.hasSuffix(".wav"))
  let audio = try AVAudioFile(forReading: URL(fileURLWithPath: path))
  #expect(audio.length == pcm.count / 2)
  #expect(audio.processingFormat.sampleRate == 16000)
  history.delete(entry.id)
  #expect(!FileManager.default.fileExists(atPath: path))
}

@Test func mixedScriptKeepsBengaliGrammar() {
  let phrase = "আজ ডাবল ট্যাপ করলে ডিক্টেশনটা চালু হয়। ট্রান্সক্রিপশন স্পিড আর রেট লিমিট, ফাইলে মিটিংগুলো।"
  #expect(
    MixedScript.restore(phrase, dictionary: "")
      == "আজ double tap করলে dictation-টা চালু হয়। transcription speed আর rate limit, file-এ meeting-গুলো।"
  )
  #expect(
    MixedScript.restore("🎙️ কোডের মধ্যে কোডিং, অ্যাপটা, বার, হার।", dictionary: "অ্যাপ")
      == "🎙️ code-এর মধ্যে কোডিং, অ্যাপটা, বার, হার।")
}

@Test func liveMeterRollsAcrossLocalMidnight() throws {
  let start = Calendar.current.startOfDay(for: Date())
  var usage = LiveUsage()
  usage.record(
    bytes: 32000, at: start.addingTimeInterval(-1), started: start.addingTimeInterval(-2))
  usage.record(bytes: 16000, at: start, started: start)
  usage.record(bytes: 16000, at: start, started: start)
  let restored = try JSONDecoder().decode(LiveUsage.self, from: JSONEncoder().encode(usage))
  #expect(restored.latest == 25)
  #expect(restored.minute(at: start) == 50)
  #expect(restored.today(at: start) == 25)
  #expect(restored.minute(at: start.addingTimeInterval(59)) == 25)
  #expect(restored.minute(at: start.addingTimeInterval(60)) == 0)
  #expect(restored.today(at: start.addingTimeInterval(90000)) == 0)
}

@MainActor @Test func stalledRestartsShareOneBudgetAndIgnoreDuplicateNotifications() async throws {
  let recovery = InputRecovery()
  var events: [String] = []
  func interrupt() {
    recovery.interrupt(
      disconnect: { events.append("detach") },
      reconnect: { events.append("restart") },
      failed: { events.append("failed") })
  }
  interrupt()
  interrupt()
  #expect(events == ["detach"])
  try await sleepMS(400)
  #expect(events == ["detach", "restart"])
  interrupt()
  interrupt()
  try await sleepMS(650)
  #expect(events == ["detach", "restart", "detach", "restart"])
  interrupt()
  try await sleepMS(1150)
  interrupt()
  interrupt()
  #expect(events == ["detach", "restart", "detach", "restart", "detach", "restart", "failed"])
}

@MainActor @Test func stoppedRecordingCannotReopenMicrophone() async throws {
  let recovery = InputRecovery()
  var restarts = 0
  recovery.interrupt(disconnect: {}, reconnect: { restarts += 1 }, failed: {})
  recovery.stop()
  recovery.interrupt(disconnect: {}, reconnect: { restarts += 1 }, failed: {})
  try await sleepMS(400)
  #expect(restarts == 0)
}

@MainActor @Test func quotaBlocksAudioAndSurvivesRestartUntilResume() async throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let gate = QuotaPause(defaults: defaults)
  for socket in [
    FakeSocket(code: 429), FakeSocket(code: 402), FakeSocket(reason: "Quota exceeded"),
    FakeSocket(rejection: #"{"error":{"status":"RESOURCE_EXHAUSTED","code":429}}"#),
  ] {
    let session = GeminiLive(socket: socket, quota: gate)
    session.append(Data([1, 2]))
    let result = await session.finish()
    #expect(result == nil)
    #expect(socket.sent.count == 1)
    #expect(gate.paused)
    let blocked = FakeSocket()
    _ = await GeminiLive(socket: blocked, probe: true, quota: QuotaPause(defaults: defaults))
      .finish()
    #expect(blocked.sent.isEmpty)
    gate.resume()
    #expect(!QuotaPause(defaults: defaults).paused)
  }
  #expect(!gate.check(code: 503, detail: "Service unavailable"))
  #expect(!gate.check(code: 403, detail: "Invalid key"))
}

@MainActor @Test func inputStallTracksBuffersRatherThanVoiceLevel() {
  let start = ContinuousClock.now
  #expect(!LiveRecorder.stalled(start: start, lastBuffer: nil, now: start + .milliseconds(2900)))
  #expect(LiveRecorder.stalled(start: start, lastBuffer: nil, now: start + .seconds(3)))
  let silentBuffer = start + .seconds(5)
  #expect(
    !LiveRecorder.stalled(
      start: start, lastBuffer: silentBuffer, now: silentBuffer + .milliseconds(900)))
  #expect(
    LiveRecorder.stalled(start: start, lastBuffer: silentBuffer, now: silentBuffer + .seconds(1)))
}

@MainActor @Test func liveWaitsForLateTranscript() async throws {
  var replies = [
    #"{"serverContent":{"generationComplete":true}}"#,
    #"{"serverContent":{"inputTranscription":{"text":"আজ meeting"}}}"#,
    #"{"serverContent":{"turnComplete":true}}"#,
  ]
  let words = try await GeminiLive.collect(
    {
      guard !replies.isEmpty else { throw CancellationError() }
      return try JSONDecoder().decode(GeminiLive.Reply.self, from: Data(replies.removeFirst().utf8))
    }, usage: nil)
  #expect(words == "আজ meeting")
}

@MainActor @Test func liveFailureHidesServerDetails() async {
  let socket = FakeSocket(rejection: #"{"error":{"message":"private request details","code":400}}"#)
  let live = GeminiLive(socket: socket)
  let text = await live.finish()
  #expect(text == nil)
  #expect(live.failure == "Google rejected the Live request.")
}

@MainActor @Test func lateSpeechAfterTurnCompleteIsNotLost() async throws {
  let replies = [
    #"{"serverContent":{"turnComplete":true}}"#,
    #"{"serverContent":{"inputTranscription":{}}}"#,
    #"{"serverContent":{"inputTranscription":{"text":"late text"}}}"#,
  ]
  let (stream, feed) = AsyncStream<String>.makeStream()
  for event in replies { feed.yield(event) }
  let words = try await GeminiLive.collect(
    {
      for await event in stream {
        return try JSONDecoder().decode(GeminiLive.Reply.self, from: Data(event.utf8))
      }
      throw CancellationError()
    }, usage: nil
  ) { feed.finish() }
  #expect(words == "late text")
}

@MainActor @Test func emptyTurnStopsWaitingAndDoesNotPasteInterimWords() async {
  let (stream, continuation) = AsyncStream<String>.makeStream()
  continuation.yield(
    #"{"serverContent":{"interimInputTranscription":{"text":"guess"},"turnComplete":true}}"#)
  do {
    _ = try await GeminiLive.collect(
      {
        for await event in stream {
          return try JSONDecoder().decode(GeminiLive.Reply.self, from: Data(event.utf8))
        }
        throw CancellationError()
      }, usage: nil
    ) { continuation.finish() }
    Issue.record("Unexpected transcript")
  } catch {
    #expect(error as? HarkError == HarkError("Gemini did not finalize the last phrase."))
  }
}

@MainActor @Test func inputRecoversAfterTransientFailureAndLaterDeviceSwitch() async throws {
  let recovery = InputRecovery()
  var attempts = 0
  func interrupt() {
    recovery.interrupt(
      disconnect: {},
      reconnect: {
        attempts += 1
        if attempts == 1 { throw HarkError("No headset channels yet") }
      }, failed: { Issue.record("Recovery stopped prematurely") })
  }
  interrupt()
  try await sleepMS(950)
  #expect(attempts == 2)
  let now = ContinuousClock.now
  recovery.receivedBuffer(at: now)
  recovery.receivedBuffer(at: now + .seconds(2))
  interrupt()
  try await sleepMS(400)
  #expect(attempts == 3)
}

private func sample(rate: Double, channels: AVAudioChannelCount) throws -> CMSampleBuffer {
  let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
  let frames = AVAudioFrameCount(rate / 10)
  let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
  buffer.frameLength = frames
  for channel in 0..<Int(channels) {
    for i in 0..<Int(frames) {
      buffer.floatChannelData?[channel][i] = 0.5 * sin(Float(i) * 2 * .pi * 440 / Float(rate))
    }
  }
  var timing = CMSampleTimingInfo(
    duration: CMTime(value: 1, timescale: Int32(rate)), presentationTimeStamp: .zero,
    decodeTimeStamp: .invalid)
  var result: CMSampleBuffer?
  try #require(
    CMSampleBufferCreate(
      allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
      formatDescription: format.formatDescription, sampleCount: Int(frames), sampleTimingEntryCount: 1,
      sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
      sampleBufferOut: &result) == noErr)
  let made = try #require(result)
  try #require(
    CMSampleBufferSetDataBufferFromAudioBufferList(
      made, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0,
      bufferList: buffer.audioBufferList) == noErr)
  return made
}

@Test func headsetFormatChangeKeepsRecording() throws {
  let converter = LivePCM()
  var pcm = Data()
  for (rate, channels) in [(44100.0, 2), (16000.0, 1), (48000.0, 1)] as [(Double, UInt32)] {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
    let buffer = try #require(
      AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(rate / 10)))
    buffer.frameLength = buffer.frameCapacity
    for channel in 0..<Int(channels) {
      buffer.floatChannelData?[channel].update(repeating: 0.25, count: Int(buffer.frameLength))
    }
    pcm.append(try #require(converter.convert(buffer)))
  }
  pcm.append(try #require(converter.convert(nil)))
  #expect(abs(pcm.count - 9600) <= 8)
}

@MainActor @Test func microphoneKeptOpenDropsAudioBetweenTaps() async throws {
  let microphone = Microphone()
  microphone.receive(try sample(rate: 16000, channels: 1))
  #expect(microphone.take().isEmpty)
  await confirmation(expectedCount: 2) { delivered in
    microphone.attach(deliver: { delivered() }, fail: { _ in })
    // The headset starts in music mode and switches to call mode while recording.
    microphone.receive(try! sample(rate: 44100, channels: 2))
    microphone.receive(try! sample(rate: 16000, channels: 1))
    try? await sleepMS(50)
  }
  let pcm = microphone.detach()
  #expect(abs(pcm.count - 6400) <= 8)
  let peak = pcm.withUnsafeBytes { $0.bindMemory(to: Int16.self).map { abs(Int($0)) }.max() ?? 0 }
  #expect((14000...20000).contains(peak))
  microphone.receive(try sample(rate: 16000, channels: 1))
  #expect(microphone.detach().isEmpty)
}

@MainActor @Test func transientSetupFailureSendsAudioOnlyOnSecondConnection() async {
  let first = FakeSocket(code: 503)
  let next = FakeSocket()
  let session = GeminiLive(socket: first, reconnect: { next })
  session.append(Data([1, 2]))
  let result = await session.finish()
  #expect(result == "আজ meeting আছে।")
  #expect(first.sent.count == 1)
  #expect(next.sent.filter { $0.contains("AQI=") }.count == 1)
}

@MainActor @Test func setupRetryIsBoundedAndSkipsAuthenticationErrors() async {
  for code in [403, 503] {
    var attempts = 0
    let session = GeminiLive(
      socket: FakeSocket(code: code),
      reconnect: {
        attempts += 1
        return FakeSocket(code: 503)
      })
    let result = await session.finish()
    #expect(result == nil)
    #expect(attempts == (code == 503 ? 1 : 0))
  }
}

@MainActor @Test func finalWordsAfterGenerationAreIncluded() async throws {
  let replies = [
    #"{"serverContent":{"inputTranscription":{"text":"আজ"}}}"#,
    #"{"serverContent":{"generationComplete":true}}"#,
    #"{"serverContent":{"interimInputTranscription":{"text":"wrong"}}}"#,
    #"{"serverContent":{"turnComplete":true}}"#,
    #"{"serverContent":{"inputTranscription":{"text":"meeting"}}}"#,
    #"{"serverContent":{"inputTranscription":{"text":"আছে।"}}}"#,
  ]
  let (stream, feed) = AsyncStream<String>.makeStream()
  for event in replies { feed.yield(event) }
  let text = try await GeminiLive.collect(
    {
      for await event in stream {
        return try JSONDecoder().decode(GeminiLive.Reply.self, from: Data(event.utf8))
      }
      throw CancellationError()
    }, usage: nil
  ) { feed.finish() }
  #expect(text == "আজ meeting আছে।")
}

@MainActor @Test func networkLossCannotFinalizePartialText() async {
  var delivered = false
  do {
    _ = try await GeminiLive.collect(
      {
        if delivered { throw URLError(.networkConnectionLost) }
        delivered = true
        let json =
          #"{"serverContent":{"inputTranscription":{"text":"partial"},"generationComplete":true}}"#
        return try JSONDecoder().decode(GeminiLive.Reply.self, from: Data(json.utf8))
      }, usage: nil)
    Issue.record("Disconnected socket produced partial text")
  } catch {
    #expect((error as? URLError)?.code == .networkConnectionLost)
  }
}

@MainActor @Test func failedLiveClipRecoversOnceWithoutReplacingSuccess() async {
  var calls = 0
  for code in [nil, 503] as [Int?] {
    let session = GeminiLive(socket: FakeSocket(code: code))
    session.append(Data([1, 2]))
    let result = await session.resolve(allowRetry: true) {
      calls += 1
      return ("পরে meeting", "standard")
    }
    #expect(result.0 == (code == nil ? "আজ meeting আছে।" : "পরে meeting"))
    #expect(result.1 == nil)
    #expect(result.2 == (code == nil ? GeminiLive.model : "standard"))
  }
  #expect(calls == 1)
}

@MainActor @Test func recoveryHonorsPermissionCancellationAndQuota() async throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let gate = QuotaPause(defaults: defaults)
  for code in [503, 403, 401, 429] {
    let session = GeminiLive(socket: FakeSocket(code: code), quota: gate)
    let result = await session.resolve(allowRetry: code != 503) {
      Issue.record("Unexpected audio retry")
      return ("unexpected", "standard")
    }
    #expect(result.0 == nil)
  }
  #expect(gate.paused)
  gate.resume()
  let cancelled = GeminiLive(socket: FakeSocket(), quota: gate)
  cancelled.cancel()
  _ = await cancelled.resolve(allowRetry: true) {
    Issue.record("Retried cancelled audio")
    return (nil, "standard")
  }
}

@MainActor @Test func emptyRecoveryKeepsFailedClipEligibleForHistory() async {
  let session = GeminiLive(socket: FakeSocket(code: 503))
  let result = await session.resolve(allowRetry: true) { (" ", "standard") }
  #expect(result.0 == nil)
  #expect(result.1 != nil)
}

@MainActor @Test func lostConnectionAfterAudioUsesOnlyCompleteRecovery() async {
  let socket = FakeSocket(dropAfterAudio: true)
  let live = GeminiLive(socket: socket)
  live.append(Data([1, 2]))
  var attempts = 0
  let result = await live.resolve(allowRetry: true) {
    attempts += 1
    return ("Complete transcript", "standard")
  }
  #expect(socket.sent.contains { $0.contains("AQI=") })
  #expect(live.failure == "Gemini Live connection failed.")
  #expect(result.0 == "Complete transcript")
  #expect(attempts == 1)
}
