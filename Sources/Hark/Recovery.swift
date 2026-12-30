import AVFoundation
import AppKit
import HarkCore

extension Studio {
  /// Return the actual failure for this row. Keep the original until every part succeeds.
  func retryDictation(_ entry: DictationEntry) async -> String? {
    guard let path = entry.audioFile, history.entries.contains(entry) else {
      return "Recording unavailable."
    }
    let url = URL(fileURLWithPath: path)
    let samples = await Task.detached(priority: .userInitiated) { () -> [Float]? in
      guard let file = try? AVAudioFile(forReading: url), file.length > 0,
        file.length <= 16_000 * 600, file.processingFormat.sampleRate == 16000,
        file.processingFormat.channelCount == 1,
        let buffer = AVAudioPCMBuffer(
          pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
        (try? file.read(into: buffer)) != nil, let channel = buffer.floatChannelData?[0]
      else { return nil }
      return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }.value
    var texts: [String] = []
    if let samples, samples.count > 3200 {
      let ranges = await Task.detached { RetryAudio.ranges(samples) }.value
      for range in ranges {
        let text: String
        if LocalModel.enabled {
          do {
            text = try await WhisperEngine.shared.transcribe(
              Array(samples[range]), language: .saved, dictionary: GeminiSpeech.vocabulary)
          } catch { return error.localizedDescription }
        } else if let words = await transcriber.hear(Array(samples[range])) {
          text = words
        } else {
          return transcriber.lastError ?? "Could not transcribe the recording."
        }
        guard !text.isEmpty else {
          return "No clear speech detected. The original audio is still available in Finder."
        }
        texts.append(text)
      }
    } else if LocalModel.enabled {
      return "Cannot read the saved audio."
    } else {
      guard let data = try? Data(contentsOf: url), !data.isEmpty else {
        return "Cannot read the saved audio."
      }
      guard
        let text = await transcriber.hearAudio(
          data, mimeType: url.pathExtension == "wav" ? "audio/wav" : "audio/mp4"), !text.isEmpty
      else {
        return transcriber.lastError ?? "No clear speech detected."
      }
      texts.append(text)
    }
    guard let cleaned = SpeechTiming.assemble(texts.map(Optional.some)), !cleaned.isEmpty,
      history.entries.contains(entry)
    else { return "Recording unavailable." }
    history.resolveFailed(entry.id, text: cleaned)
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(cleaned, forType: .string)
    notify("Copied to clipboard")
    return nil
  }

}
