import AVFoundation
import CoreAudio
import HarkCore

/// Resample on the audio callback queue. Only owned PCM bytes cross into the UI.
final class LivePCM {
  private let converter: AVAudioConverter
  private let lock = NSLock()
  private var pending = Data()
  private var finished = false

  func install(on node: AVAudioInputNode, deliver: @escaping @MainActor (Bool) -> Void) {
    node.installTap(onBus: 0, bufferSize: 2048, format: converter.inputFormat) { [self] buffer, _ in
      let success = lock.withLock {
        guard !finished, let data = convert(buffer) else { return false }
        pending.append(data)
        return true
      }
      DispatchQueue.main.async { deliver(success) }
    }
  }

  func take(final: Bool = false) -> Data {
    lock.withLock {
      if final {
        finished = true
        if let tail = convert(nil) { pending.append(tail) }
      }
      defer { pending = Data() }
      return pending
    }
  }

  private let format = AVAudioFormat(
    commonFormat: .pcmFormatInt16, sampleRate: 16000,
    channels: 1, interleaved: false)!

  init(_ source: AVAudioFormat) throws {
    guard source.sampleRate > 0, source.channelCount > 0,
      let converter = AVAudioConverter(from: source, to: format)
    else { throw HarkError("Check the microphone input format.") }
    self.converter = converter
  }

  func convert(_ input: AVAudioPCMBuffer?) -> Data? {
    let capacity =
      input.map { ceil(Double($0.frameLength) * 16000 / $0.format.sampleRate) + 64 } ?? 4096
    guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(capacity))
    else { return nil }
    var supplied = false
    let status = converter.convert(to: output, error: nil) { _, state in
      guard let input else {
        state.pointee = .endOfStream
        return nil
      }
      if supplied {
        state.pointee = .noDataNow
        return nil
      }
      supplied = true
      state.pointee = .haveData
      return input
    }
    guard status != .error, let channel = output.int16ChannelData?[0] else { return nil }
    return Data(bytes: channel, count: Int(output.frameLength) * 2)
  }
}

@MainActor final class LiveRecorder {
  private let engine = AVAudioEngine()
  private var source: LivePCM?
  private var session: GeminiLive?
  private var pcm = Data()
  private var voiced = 0.0
  private var quiet = 0.0
  private var elapsed = 0.0
  private var running = false
  private let started = Date()
  private let key: String
  var continuous: Bool
  var onLevel: (Float) -> Void = { _ in }
  var onSegment: (DictationClip, GeminiLive) -> Void = { _, _ in }
  var onFailure: () -> Void = {}

  init(key: String, continuous: Bool) {
    self.key = key
    self.continuous = continuous
  }

  var tailMS: Int {
    let transport = AVCaptureDevice.default(for: .audio)?.transportType
    return SpeechTiming.tailMS(
      builtIn: transport == Int32(kAudioDeviceTransportTypeBuiltIn), quiet: quiet)
  }

  func start() throws {
    let node = engine.inputNode
    let format = node.outputFormat(forBus: 0)
    let converter = try LivePCM(format)
    source = converter
    converter.install(on: node) { [weak self] success in
      guard let self, self.running else { return }
      guard success else {
        self.onFailure()
        return
      }
      self.consume(converter.take())
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(configurationChanged),
      name: .AVAudioEngineConfigurationChange, object: engine)
    running = true
    do { try engine.start() } catch {
      stop(discard: true)
      throw error
    }
  }

  @objc nonisolated private func configurationChanged(_ notification: Notification) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.running, !self.engine.isRunning else { return }
      self.onFailure()
    }
  }

  private func consume(_ data: Data) {
    guard !data.isEmpty else { return }
    let rms = data.withUnsafeBytes { bytes -> Float in
      let samples = bytes.bindMemory(to: Int16.self)
      let sum = samples.reduce(Float.zero) { $0 + Float($1) * Float($1) }
      return sqrt(sum / Float(samples.count)) / 32768
    }
    onLevel(rms)
    let seconds = Double(data.count) / 32000
    elapsed += seconds
    if rms > 0.0018 {
      voiced += seconds
      quiet = 0
    } else {
      quiet += seconds
    }
    pcm.append(data)
    if let session {
      session.append(data)
    } else if voiced >= 0.16 && (elapsed >= 0.35 || !running) {
      session = GeminiLive(key: key, started: started)
      for offset in stride(from: 0, to: pcm.count, by: 3200) {
        session?.append(pcm.subdata(in: offset..<min(offset + 3200, pcm.count)))
      }
    } else if quiet > 0.5 {
      voiced = 0
      pcm = Data(pcm.suffix(12800))
    }
    // Stay below Google's ten-minute session limit even on uninterrupted speech.
    if pcm.count >= 32000 * 540 || (continuous && quiet >= 0.4 && session != nil) {
      emit()
    }
  }

  private func emit() {
    guard let session else { return }
    let clip = DictationClip(
      data: WAVEncoder.wrap(pcm), mimeType: "audio/wav",
      duration: Double(pcm.count) / 32000, voiced: voiced, speechEnd: .now)
    self.session = nil
    pcm = Data()
    elapsed = 0
    voiced = 0
    quiet = 0
    onSegment(clip, session)
  }

  func stop(discard: Bool) {
    guard running else { return }
    running = false
    NotificationCenter.default.removeObserver(self)
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    if discard {
      session?.cancel()
    } else {
      if let source { consume(source.take(final: true)) }
      emit()
    }
    source = nil
  }
}
