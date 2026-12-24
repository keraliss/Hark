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
    node.installTap(onBus: 0, bufferSize: 2048, format: nil) { [self] buffer, _ in
      guard buffer.frameLength > 0 else { return }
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
    // A Bluetooth route switch can change the tap format before the notification.
    if let input, !input.format.isEqual(converter.inputFormat) { return nil }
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
  private var engine: AVAudioEngine
  private var watch: Task<Void, Never>?
  private var lastBuffer: ContinuousClock.Instant?
  private(set) var receivedAudio = false
  var onListening: (Bool) -> Void = { _ in }
  private let recovery = InputRecovery()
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
  var onFailure: (String) -> Void = { _ in }

  init(key: String, continuous: Bool, engine: AVAudioEngine = AVAudioEngine()) {
    self.engine = engine
    self.key = key
    self.continuous = continuous
  }

  var tailMS: Int {
    let transport = AVCaptureDevice.default(for: .audio)?.transportType
    return SpeechTiming.tailMS(
      builtIn: transport == Int32(kAudioDeviceTransportTypeBuiltIn), quiet: quiet)
  }

  func start() {
    running = true
    do { try attachInput() } catch { recover(error.localizedDescription) }
  }

  private func attachInput() throws {
    let node = engine.inputNode
    let format = node.outputFormat(forBus: 0)
    let converter = try LivePCM(format)
    source = converter
    converter.install(on: node) { [weak self] success in
      guard let self, self.running, self.source === converter else { return }
      guard success else {
        self.recover("Microphone format changed. Check the selected input.")
        return
      }
      let data = converter.take()
      guard !data.isEmpty else { return }
      if self.lastBuffer == nil { self.onListening(true) }
      self.recovery.receivedBuffer(at: .now)
      self.lastBuffer = .now
      self.receivedAudio = true
      self.consume(data)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(configurationChanged),
      name: .AVAudioEngineConfigurationChange, object: engine)
    lastBuffer = nil
    do { try engine.start() } catch {
      detachInput(discard: true)
      throw error
    }
    // An engine may report isRunning without delivering any buffers.
    watch = Task { [weak self] in
      let start = ContinuousClock.now
      while !Task.isCancelled {
        do { try await sleepMS(250) } catch { return }
        guard let self, self.source === converter else { return }
        if Self.stalled(start: start, lastBuffer: self.lastBuffer, now: .now) {
          self.recover("No audio from the microphone. Check Sound → Input.")
          return
        }
      }
    }
  }

  static func stalled(
    start: ContinuousClock.Instant, lastBuffer: ContinuousClock.Instant?,
    now: ContinuousClock.Instant
  ) -> Bool {
    if let lastBuffer { return lastBuffer.duration(to: now) >= .seconds(1) }
    return start.duration(to: now) >= .seconds(2)
  }

  @objc nonisolated private func configurationChanged(_ notification: Notification) {
    guard let changed = notification.object as? AVAudioEngine else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.engine === changed, !changed.isRunning else { return }
      self.recover("Microphone interrupted. Check your input.")
    }
  }

  private func recover(_ reason: String) {
    guard running else { return }
    recovery.interrupt(
      disconnect: {
        onListening(false)
        detachInput(discard: false)
      },
      reconnect: { [weak self] in
        guard let self, self.running else { return }
        self.engine = AVAudioEngine()
        try self.attachInput()
      },
      failed: { [weak self] in self?.onFailure(reason) })
  }

  func prepareToStop() {
    recovery.stop()
    continuous = false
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
    prepareToStop()
    running = false
    detachInput(discard: discard)
    if discard { session?.cancel() } else { emit() }
  }

  // A short tap is not dictation. Release the tap and all audio, retaining only
  // the paused engine for a possible second press.
  func pauseAfterTap() -> AVAudioEngine? {
    guard running, source != nil, engine.isRunning else {
      stop(discard: true)
      return nil
    }
    prepareToStop()
    running = false
    session?.cancel()
    detachInput(discard: true, pause: true)
    return engine
  }

  private func detachInput(discard: Bool, pause: Bool = false) {
    watch?.cancel()
    watch = nil
    guard let source else { return }
    self.source = nil
    NotificationCenter.default.removeObserver(self)
    if pause { engine.pause() } else { engine.stop() }
    engine.inputNode.removeTap(onBus: 0)
    if !discard { consume(source.take(final: true)) }
  }
}

/// Bound retries during one route change. A later switch gets a fresh budget.
@MainActor final class InputRecovery {
  private enum State { case ready, waiting, retried, stopped }
  private var state = State.ready
  private var restart: Task<Void, Never>?

  private var attempts = 0
  private var stableSince: ContinuousClock.Instant?

  func receivedBuffer(at time: ContinuousClock.Instant) {
    guard state == .retried else { return }
    if let stableSince {
      if stableSince.duration(to: time) >= .seconds(2) {
        attempts = 0
        state = .ready
      }
    } else {
      stableSince = time
    }
  }

  func interrupt(
    disconnect: () -> Void, reconnect: @escaping () throws -> Void,
    failed: @escaping () -> Void
  ) {
    switch state {
    case .waiting, .stopped: return
    case .ready, .retried:
      // A successful engine.start() does not guarantee that buffers will arrive.
      guard attempts < 3 else {
        state = .stopped
        failed()
        return
      }
      state = .waiting
      disconnect()
      stableSince = nil
      let delays = [250, 500, 1000].dropFirst(attempts)
      restart = Task { [weak self] in
        // Headsets may temporarily expose zero channels while switching audio profiles.
        for delay in delays {
          do { try await sleepMS(delay) } catch { return }
          guard let self, self.state == .waiting else { return }
          do {
            self.attempts += 1
            try reconnect()
            self.state = .retried
            return
          } catch { continue }
        }
        guard let self, self.state == .waiting else { return }
        self.state = .stopped
        failed()
      }
    }
  }

  func stop() {
    state = .stopped
    restart?.cancel()
    restart = nil
  }
}
