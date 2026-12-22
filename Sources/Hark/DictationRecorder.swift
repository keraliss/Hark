import AVFoundation
import CoreAudio
import Foundation
import HarkCore

/// A finished dictation recording ready to upload to Gemini Cloud.
struct DictationClip: Sendable {
  let data: Data
  let mimeType: String
  let duration: TimeInterval
  /// Seconds the level stayed clearly above the room's noise floor.
  let voiced: TimeInterval
  let speechEnd: ContinuousClock.Instant
  /// Enough voice that this is worth sending. Silence sent to Gemini can come back as invented words.
  var hadSpeech: Bool { voiced >= 0.2 }
}

/// Audio recorder for Dictation mode built on Apple's AVAudioRecorder.
/// Records 32 kbps AAC (.m4a), about 4 KB a second, so uploads are small.
///
/// Continuous mode cuts the recording into one clip per pause. The next segment starts BEFORE the old one
/// stops, so the first word after a pause is never lost while a new recorder spins up.
@MainActor final class DictationRecorder {
  private final class Segment {
    let recorder: AVAudioRecorder
    let url: URL
    let startedAt = Date()
    var voiced: TimeInterval = 0
    var nextIdleRoll = Date().addingTimeInterval(8)
    var hadVoice = false
    var quietSince: Date?
    var speechEnd: ContinuousClock.Instant?
    init(recorder: AVAudioRecorder, url: URL) {
      self.recorder = recorder
      self.url = url
    }
  }

  private var current: Segment?
  private var meterTimer: Timer?
  /// Slowly tracks the quietest level heard, so the voice threshold adapts to the room and the microphone.
  private var noiseFloor: Float = -60

  var onLevel: (Float) -> Void = { _ in }
  /// Fired when speech is followed by a natural pause.
  var onPauseChunk: (DictationClip) -> Void = { _ in }
  var continuous = false
  /// The microphone could not be restarted between chunks.
  var onFailure: (String) -> Void = { _ in }
  var splitHeld = false

  var remainingTailMS: Int {
    guard let current else { return 0 }
    let quiet = current.quietSince.map { Date().timeIntervalSince($0) } ?? 0
    guard quiet < 0.32 else { return 0 }
    let transport = AVCaptureDevice.default(for: .audio)?.transportType
    return SpeechTiming.tailMS(
      builtIn: transport == Int32(kAudioDeviceTransportTypeBuiltIn), quiet: quiet)
  }

  private static let settings: [String: Any] = [
    AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
    AVSampleRateKey: 16000.0,
    AVNumberOfChannelsKey: 1,
    AVEncoderBitRateKey: 32000,
    AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
  ]

  // A delayed release must never finish a newer dictation session.
  private(set) var generation: UInt = 0
  var isRecording: Bool { current != nil }

  func start(continuous: Bool = false) throws {
    stopAndDiscard()
    self.continuous = continuous
    splitHeld =
      !continuous && UserDefaults.standard.object(forKey: "earlyDictation") as? Bool != false
    noiseFloor = -60
    current = try makeSegment()
    meterTimer?.invalidate()
    let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.tickMeter() }
    }
    meterTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  private func makeSegment() throws -> Segment {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("hark-dictation-\(UUID().uuidString).m4a")
    let rec = try AVAudioRecorder(url: url, settings: Self.settings)
    rec.isMeteringEnabled = true
    guard rec.prepareToRecord(), rec.record() else {
      try? FileManager.default.removeItem(at: url)
      throw HarkError("Could not start microphone recording. Check Microphone permission.")
    }
    return Segment(recorder: rec, url: url)
  }

  /// Voice is a level well above the noise floor, and never below -55 dB.
  private var threshold: Float { max(-55, min(-34, noiseFloor + 12)) }

  private func tickMeter() {
    guard let seg = current else { return }
    guard seg.recorder.isRecording else {
      stopAndDiscard()
      onFailure("Microphone disconnected. Check your input and try again.")
      return
    }
    seg.recorder.updateMeters()
    let db = seg.recorder.averagePower(forChannel: 0)
    guard db.isFinite else { return }
    if db < noiseFloor { noiseFloor = db } else { noiseFloor = min(-30, noiseFloor + 0.03) }
    onLevel(db <= -60 ? 0 : pow(10.0, db / 20.0))

    let now = Date()
    if db > threshold {
      seg.voiced += 0.05
      if seg.voiced >= 0.15 { seg.hadVoice = true }
      seg.quietSince = nil
      seg.speechEnd = nil
    } else if seg.hadVoice {
      if seg.quietSince == nil {
        seg.quietSince = now
        seg.speechEnd = .now
      }
    }
    // Bound leading silence. Only roll over while quiet and after the next recorder starts.
    if continuous, !seg.hadVoice, db <= threshold, now >= seg.nextIdleRoll {
      seg.nextIdleRoll = now.addingTimeInterval(8)
      guard let next = try? makeSegment() else { return }
      current = next
      seg.recorder.stop()
      try? FileManager.default.removeItem(at: seg.url)
      return
    }
    guard continuous || splitHeld, seg.voiced >= 0.2, let q = seg.quietSince,
      SpeechTiming.shouldSplit(
        duration: now.timeIntervalSince(seg.startedAt),
        quiet: now.timeIntervalSince(q), continuous: continuous)
    else { return }
    rotate()
  }

  /// Hands the finished chunk over and keeps listening. The new recorder is already running before the old stops.
  private func rotate() {
    guard let old = current else { return }
    let clip: DictationClip?
    if let next = try? makeSegment() {
      current = next
      clip = close(old)
    } else {
      if splitHeld {
        splitHeld = false
        return
      }  // Preserve the original recording.
      // Two recorders at once refused: stop first, then start again (a short gap, as before).
      clip = close(old)
      current = try? makeSegment()
    }
    if current == nil {
      meterTimer?.invalidate()
      meterTimer = nil
      onFailure("The microphone stopped. Start dictation again.")
    }
    if let clip, clip.duration >= 0.25, clip.hadSpeech { onPauseChunk(clip) }
  }

  /// Stops recording and returns the whole clip (hold mode) or the last chunk (continuous mode).
  func finish() -> DictationClip? {
    continuous = false
    splitHeld = false
    meterTimer?.invalidate()
    meterTimer = nil
    guard let seg = current else { return nil }
    current = nil
    return close(seg)
  }

  private func close(_ seg: Segment) -> DictationClip? {
    let duration = Date().timeIntervalSince(seg.startedAt)
    seg.recorder.stop()
    defer { try? FileManager.default.removeItem(at: seg.url) }
    guard let data = try? Data(contentsOf: seg.url), data.count > 256 else { return nil }
    return DictationClip(
      data: data, mimeType: "audio/mp4", duration: duration, voiced: seg.voiced,
      speechEnd: seg.speechEnd ?? .now)
  }

  func stopAndDiscard() {
    generation &+= 1
    continuous = false
    splitHeld = false
    meterTimer?.invalidate()
    meterTimer = nil
    if let seg = current {
      seg.recorder.stop()
      try? FileManager.default.removeItem(at: seg.url)
    }
    current = nil
  }
}
