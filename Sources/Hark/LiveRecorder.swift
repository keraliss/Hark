import AVFoundation
import CoreAudio
import HarkCore
import IOKit

/// Resample to 16 kHz mono. A Bluetooth headset may change its format while recording.
final class LivePCM {
  private var converter: AVAudioConverter?
  private let format = AVAudioFormat(
    commonFormat: .pcmFormatInt16, sampleRate: 16000,
    channels: 1, interleaved: false)!

  /// Pass nil to flush the end of the recording.
  func convert(_ input: AVAudioPCMBuffer?) -> Data? {
    guard let input else { return converter.flatMap { run($0, nil) } }
    var data = Data()
    if converter?.inputFormat.isEqual(input.format) != true {
      if let converter, let tail = run(converter, nil) { data = tail }
      converter = AVAudioConverter(from: input.format, to: format)
    }
    guard let converter, let next = run(converter, input) else { return nil }
    return data + next
  }

  private func run(_ converter: AVAudioConverter, _ input: AVAudioPCMBuffer?) -> Data? {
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

/// Capture only the input. AVAudioEngine also binds the output device, so a Bluetooth headset
/// switching from music to call mode stops the engine, and restarting it switches the headset back.
final class Microphone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
  /// Prefer the Mac's own microphone so a connected headset stays in music mode. A closed lid
  /// mutes it, and some Macs have none, so fall back to the input chosen in Sound settings.
  static var device: AVCaptureDevice? {
    let builtIn = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.microphone], mediaType: .audio, position: .unspecified
    ).devices.first(where: isBuiltIn)
    return (lidClosed ? nil : builtIn) ?? AVCaptureDevice.default(for: .audio)
  }

  static func isBuiltIn(_ device: AVCaptureDevice) -> Bool {
    device.transportType == Int32(kAudioDeviceTransportTypeBuiltIn)
  }

  private static var lidClosed: Bool {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != 0 else { return false }
    defer { IOObjectRelease(root) }
    let state = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0)
    return state?.takeRetainedValue() as? Bool ?? false
  }

  private let session = AVCaptureSession()
  // Starting a headset can block for over a second. Keep it off the main thread.
  private let control = DispatchQueue(label: "com.keraliss.hark.microphone")
  private let samples = DispatchQueue(label: "com.keraliss.hark.samples")
  private let lock = NSLock()
  private var pcm: LivePCM?
  private var pending = Data()
  private var deliver: @MainActor () -> Void = {}
  private var fail: @MainActor (String) -> Void = { _ in }

  override init() {
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(interrupted), name: .AVCaptureSessionRuntimeError, object: session)
  }

  /// Also adopts a microphone kept open after a tap. Audio from before this call is dropped.
  func start(
    deliver: @escaping @MainActor () -> Void, fail: @escaping @MainActor (String) -> Void
  ) {
    attach(deliver: deliver, fail: fail)
    control.async { [self] in
      guard !session.isRunning else { return }
      do { try configure() } catch { return report(error.localizedDescription) }
      session.startRunning()
      if !session.isRunning { report("Could not start the microphone. Check Sound → Input.") }
    }
  }

  func attach(
    deliver: @escaping @MainActor () -> Void, fail: @escaping @MainActor (String) -> Void
  ) {
    lock.withLock {
      pcm = LivePCM()
      pending = Data()
      self.deliver = deliver
      self.fail = fail
    }
  }

  private func configure() throws {
    guard session.inputs.isEmpty else { return }
    guard let device = Self.device else {
      throw HarkError("No microphone found. Check Sound → Input.")
    }
    let input = try AVCaptureDeviceInput(device: device)
    let output = AVCaptureAudioDataOutput()
    output.setSampleBufferDelegate(self, queue: samples)
    session.beginConfiguration()
    defer { session.commitConfiguration() }
    guard session.canAddInput(input), session.canAddOutput(output) else {
      throw HarkError("Could not open the microphone. Check Sound → Input.")
    }
    session.addInput(input)
    session.addOutput(output)
  }

  /// Stop delivering audio and return what has not been taken yet.
  func detach() -> Data {
    lock.withLock {
      if let tail = pcm?.convert(nil) { pending.append(tail) }
      pcm = nil
      deliver = {}
      fail = { _ in }
      defer { pending = Data() }
      return pending
    }
  }

  func stop() {
    _ = detach()
    control.async { [session] in session.stopRunning() }
  }

  func take() -> Data {
    lock.withLock {
      defer { pending = Data() }
      return pending
    }
  }

  func captureOutput(
    _ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection
  ) {
    receive(sample)
  }

  func receive(_ sample: CMSampleBuffer) {
    guard let buffer = Self.buffer(sample) else { return }
    let deliver: (@MainActor () -> Void)? = lock.withLock {
      guard let data = pcm?.convert(buffer) else { return nil }
      pending.append(data)
      return self.deliver
    }
    if let deliver { DispatchQueue.main.async { deliver() } }
  }

  private static func buffer(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
    let frames = CMSampleBufferGetNumSamples(sample)
    guard frames > 0, let description = CMSampleBufferGetFormatDescription(sample) else {
      return nil
    }
    let format = AVAudioFormat(cmAudioFormatDescription: description)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(frames)) else {
      return nil
    }
    buffer.frameLength = UInt32(frames)
    let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
      sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
    return status == noErr ? buffer : nil
  }

  @objc private func interrupted(_ notification: Notification) {
    report("Microphone interrupted. Check your input.")
  }

  private func report(_ reason: String) {
    let fail = lock.withLock { self.fail }
    DispatchQueue.main.async { fail(reason) }
  }
}

@MainActor final class LiveRecorder {
  private var microphone: Microphone
  private var watch: Task<Void, Never>?
  private var lastBuffer: ContinuousClock.Instant?
  private(set) var receivedAudio = false
  var onListening: (Bool) -> Void = { _ in }
  private let recovery = InputRecovery()
  // The microphone delivering audio to this recording, if any.
  private var source: Microphone?
  private var session: (any SpeechSession)?
  private var pcm = Data()
  private var voiced = 0.0
  private var quiet = 0.0
  private var elapsed = 0.0
  private var running = false
  private let started = Date()
  private let makeSession: (Date) -> any SpeechSession
  var continuous: Bool
  var onLevel: (Float) -> Void = { _ in }
  var onSegment: (DictationClip, any SpeechSession) -> Void = { _, _ in }
  var onFailure: (String) -> Void = { _ in }

  init(
    continuous: Bool, microphone: Microphone = Microphone(),
    session: @escaping (Date) -> any SpeechSession
  ) {
    self.microphone = microphone
    makeSession = session
    self.continuous = continuous
  }

  var tailMS: Int {
    SpeechTiming.tailMS(
      builtIn: Microphone.device.map(Microphone.isBuiltIn) ?? false, quiet: quiet)
  }

  func start() {
    running = true
    attachInput()
  }

  private func attachInput() {
    let current = microphone
    source = current
    lastBuffer = nil
    current.start(
      deliver: { [weak self] in
        guard let self, self.running, self.source === current else { return }
        let data = current.take()
        guard !data.isEmpty else { return }
        if self.lastBuffer == nil { self.onListening(true) }
        self.recovery.receivedBuffer(at: .now)
        self.lastBuffer = .now
        self.receivedAudio = true
        self.consume(data)
      },
      fail: { [weak self] reason in
        guard let self, self.source === current else { return }
        self.recover(reason)
      })
    // A session may report isRunning without delivering any buffers.
    watch = Task { [weak self] in
      let start = ContinuousClock.now
      while !Task.isCancelled {
        do { try await sleepMS(250) } catch { return }
        guard let self, self.source === current else { return }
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
    // Leave a Bluetooth headset time to enter call mode. Restarting makes it begin again.
    return start.duration(to: now) >= .seconds(3)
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
        self.microphone = Microphone()
        self.attachInput()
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
      session = makeSession(started)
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

  // A short tap is not dictation. Drop its audio, but leave the microphone open for a possible
  // second press. Closing it would switch a Bluetooth headset back and forth.
  func detachAfterTap() -> Microphone? {
    guard running, let source else {
      stop(discard: true)
      return nil
    }
    prepareToStop()
    running = false
    session?.cancel()
    detachInput(discard: true, keepOpen: true)
    return source
  }

  private func detachInput(discard: Bool, keepOpen: Bool = false) {
    watch?.cancel()
    watch = nil
    guard let source else { return }
    self.source = nil
    let rest = source.detach()
    if !keepOpen { source.stop() }
    if !discard { consume(rest) }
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
