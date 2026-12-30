import AVFoundation
import Foundation
import Testing

@testable import Hark

@Test func damagedModelIsNotInstalled() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let download = folder.appendingPathComponent("download")
  let file = folder.appendingPathComponent("models/model.bin")
  try Data("abc".utf8).write(to: download)
  #expect(throws: HarkError.self) {
    try LocalModel.install(download, to: file, sha256: "wrong")
  }
  #expect(!FileManager.default.fileExists(atPath: file.path))
  try LocalModel.install(
    download, to: file,
    sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  #expect(try Data(contentsOf: file) == Data("abc".utf8))
}

@MainActor @Test func localFailureNeverFallsBackToGoogle() async {
  let missing = URL(fileURLWithPath: "/nonexistent/model.bin")
  let session = LocalSession(engine: WhisperEngine(missing))
  session.append(Data(count: 64000))
  var retried = false
  let result = await session.resolve(allowRetry: true) {
    retried = true
    return ("cloud", "Gemini")
  }
  #expect(!retried)
  #expect(result.0 == nil)
  #expect(result.1 != nil)
  #expect(result.2 == LocalModel.title)
}

@MainActor @Test func cancelledLocalSessionReturnsNoText() async {
  let session = LocalSession(engine: WhisperEngine(URL(fileURLWithPath: "/nonexistent")))
  session.cancel()
  #expect(await session.resolve(allowRetry: false) { (nil, "") }.0 == nil)
}

@MainActor @Test func localSamplesKeepAmplitude() {
  let pcm = [Int16(0), 16384, -32768].withUnsafeBufferPointer { Data(buffer: $0) }
  #expect(LocalSession.samples(pcm) == [0, 0.5, -1])
}

private let clips = ProcessInfo.processInfo.environment["HARK_TEST_AUDIO"]

/// Real model on 16 kHz mono WAV files: HARK_TEST_AUDIO=a.wav:b.wav swift test --filter localModel
@Test(.enabled(if: clips != nil)) func localModelTranscribesAudio() async throws {
  let engine = WhisperEngine(LocalModel.file)
  defer { engine.unload() }
  func megabytes() -> UInt64 {
    var info = rusage_info_v4()
    _ = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
      }
    }
    return info.ri_phys_footprint / 1_000_000
  }
  print("before:", megabytes(), "MB")
  for path in clips!.split(separator: ":") {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: String(path)))
    let buffer = try #require(
      AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    let samples = Array(
      UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    for language in SpeechLanguage.allCases {
      let start = ContinuousClock.now
      let text = try await engine.transcribe(samples, language: language, dictionary: "")
      print(
        URL(fileURLWithPath: String(path)).lastPathComponent, language.rawValue,
        "\(samples.count / 16000)s audio in", start.duration(to: .now), megabytes(), "MB:", text)
    }
  }
}
