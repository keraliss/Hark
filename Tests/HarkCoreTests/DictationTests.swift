import Foundation
import Testing
@testable import Hark

@MainActor @Test func unreadableHistoryIsPreserved() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: dir) }
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let file = dir.appendingPathComponent("dictations.json")
  let original = Data("[{\"unknown\":true}]".utf8)
  try original.write(to: file)
  let history = DictationHistory(fileURL: file)
  history.record("new", engine: "test")
  #expect(history.storageWarning != nil)
  #expect(try Data(contentsOf: file) == original)
}

@MainActor @Test func retryKeepsAudioUntilHistoryIsSaved() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let manager = FileManager.default
  defer { try? manager.removeItem(at: dir) }
  let file = dir.appendingPathComponent("dictations.json")
  let history = DictationHistory(fileURL: file)
  let entry = history.recordFailed(audioData: Data([1]), error: "offline", engine: "test")
  let audio = try #require(entry.audioFile)
  #expect(DictationHistory(fileURL: file).entries == [entry])
  try manager.removeItem(at: file)
  try manager.createDirectory(at: file, withIntermediateDirectories: false)
  history.resolveFailed(entry.id, text: "আজ meeting")
  #expect(history.storageWarning != nil)
  #expect(manager.fileExists(atPath: audio))
  try manager.removeItem(at: file)
  history.record("next", engine: "test")
  #expect(history.storageWarning == nil)
  #expect(!manager.fileExists(atPath: audio))
  #expect(DictationHistory(fileURL: file).entries.map(\.text) == ["next", "আজ meeting"])
}

@MainActor @Test func onlyPasteCompleteTranscripts() {
  #expect(GeminiSpeech.transcript(from: #"{"speech_detected":true,"transcript":" আজ meeting "}"#) == "আজ meeting")
  #expect(GeminiSpeech.transcript(from: #"{"speech_detected":false,"transcript":"noise"}"#) == "")
  #expect(GeminiSpeech.transcript(from: #"{"speech_detected":true,"transcript":"hel"#) == nil)
  #expect(GeminiSpeech.transcript(from: #"{"transcript":"missing flag"}"#) == nil)
}
