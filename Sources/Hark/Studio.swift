import AVFoundation
import AppKit
import HarkCore

@MainActor final class Studio: ObservableObject {
  enum Mode { case idle, hold, continuous }
  @Published private(set) var mode = Mode.idle
  @Published private(set) var pending = 0
  @Published var notice = ""
  @Published var configured = GeminiSpeech.installed
  @Published var access = DictationAccess.current
  private var manual = ManualTranscript()
  @Published var mic = AVCaptureDevice.authorizationStatus(for: .audio)
  @Published var key = DictationKey.saved { didSet { DictationKey.saved = key } }
  let history: DictationHistory
  let transcriber = GeminiSpeech()
  let meter = VoiceMeter()
  private var live: LiveRecorder?
  private var openInput: Microphone?
  private var expireInput: Task<Void, Never>?

  private func takeInput() -> Microphone? {
    expireInput?.cancel()
    expireInput = nil
    defer { openInput = nil }
    return openInput
  }
  private var inFlight: [UUID: [Part]] = [:]
  private let recorder = DictationRecorder()
  private var hide: Task<Void, Never>?
  private var tail: Task<Void, Never>?
  private var token = UUID()
  private var epoch = UUID()
  private var chain: Task<Void, Never>?
  private var inserted: UUID?
  private struct Part {
    let clip: DictationClip
    let task: Task<(String?, String?, String), Never>
  }
  private var parts: [Part] = []
  var ready: Bool {
    (LocalModel.enabled ? LocalModel.shared.installed : configured) && mic == .authorized
  }
  var active: Bool { mode != .idle }
  var busy: Bool { pending > 0 || tail != nil }

  init(history: DictationHistory? = nil) {
    self.history = history ?? DictationHistory()
    recorder.onLevel = { [weak self] in self?.meter.record($0) }
    recorder.onFailure = { [weak self] error in
      self?.cancel()
      self?.notify(error)
    }
    recorder.onPauseChunk = { [weak self] clip in
      guard let self, self.active else { return }
      if self.mode == .continuous {
        self.queue([self.upload(clip)], continuous: true)
      } else {
        self.parts.append(self.upload(clip))
      }
    }
  }

  func notify(_ message: String) {
    hide?.cancel()
    notice = message
    hide = Task { [weak self] in
      try? await sleepMS(5500)
      if !Task.isCancelled { self?.notice = "" }
    }
  }

  func begin(_ next: Mode) {
    guard !active else { return }
    if tail != nil { finishTail() }
    guard !QuotaPause.shared.blocking else { return notify(QuotaPause.message) }
    let local = LocalModel.enabled
    if local {
      guard LocalModel.shared.installed else {
        return notify("Download the local model in Hark settings.")
      }
      WhisperEngine.shared.warm()
    } else if !configured {
      return notify("Add your Gemini key in Hark settings.")
    }
    notice = ""
    mode = next
    token = UUID()
    let id = token
    Task { [self] in
      if NSApp.isActive { NSApp.hide(nil) }
      let ok = await AVCaptureDevice.requestAccess(for: .audio)
      guard id == token, active else { return }
      guard ok else {
        cancel()
        return notify("Allow microphone access in System Settings.")
      }
      do {
        let key = GeminiLive.enabled ? GeminiSpeech.geminiKey : nil
        if local || key != nil {
          let capture = LiveRecorder(
            continuous: next == .continuous, microphone: takeInput() ?? Microphone(),
            session: { started in
              if !local, let key { return GeminiLive(key: key, started: started) }
              return LocalSession()
            })
          capture.onListening = { [weak self] listening in
            if listening { self?.meter.start() } else { self?.meter.stop() }
          }
          capture.onLevel = recorder.onLevel
          capture.onFailure = { [weak self, weak capture] reason in
            guard let self, let capture, self.live === capture, self.active else { return }
            // No more samples can arrive. Preserve any pending speech without a fake tail.
            self.stop(interrupted: true)
            self.notify(reason)
          }
          capture.onSegment = { [weak self] clip, session in
            guard let self else {
              session.cancel()
              return
            }
            let part = Part(
              clip: clip,
              task: Task {
                let enabled = UserDefaults.standard.bool(forKey: "retryLiveAutomatically")
                return await session.resolve(allowRetry: enabled && clip.hadSpeech) {
                  let service = GeminiSpeech()
                  let text = await service.hearAudio(
                    clip.data, mimeType: clip.mimeType, seconds: clip.duration, singleAttempt: true)
                  return (text, service.engineTitle)
                }
              })
            if self.mode == .continuous {
              self.queue([part], continuous: true)
            } else {
              self.parts.append(part)
            }
          }
          live = capture
          capture.start()
        } else {
          try recorder.start(continuous: next == .continuous)
          meter.start()
        }
      } catch {
        cancel()
        notify(error.localizedDescription)
      }
    }
  }

  func pauseForQuota() {
    if active { stop(interrupted: true) } else if tail != nil { finishTail() }
    notify(QuotaPause.message)
  }

  func stop() { stop(interrupted: false) }

  private func stop(interrupted: Bool) {
    guard active else { return }
    wasContinuous = mode == .continuous
    recorder.continuous = false
    recorder.splitHeld = false
    live?.prepareToStop()
    let delay = live?.tailMS ?? recorder.remainingTailMS
    mode = .idle
    if interrupted {
      finishTail()
      return
    }
    tail = Task {
      try? await sleepMS(delay)
      if !Task.isCancelled { finishTail() }
    }
  }

  private var wasContinuous = false
  private func finishTail() {
    tail?.cancel()
    tail = nil
    meter.stop()
    live?.stop(discard: false)
    let noBuffers = live?.receivedAudio == false
    live = nil
    if let last = recorder.finish(), last.hadSpeech { parts.append(upload(last)) }
    if !parts.isEmpty {
      queue(parts, continuous: wasContinuous)
    } else if noBuffers {
      notify("No microphone input. Check Sound → Input.")
    } else if !wasContinuous {
      notify("No speech heard")
    }
    parts.removeAll()
    objectWillChange.send()
  }

  func cancel(all: Bool = true) {
    if all {
      epoch = UUID()
      for batch in inFlight.values { for part in batch { part.task.cancel() } }
    }
    takeInput()?.stop()
    if all {
      live?.stop(discard: true)
    } else if let microphone = live?.detachAfterTap() {
      openInput = microphone
      expireInput = Task { [weak self] in
        do { try await sleepMS(600) } catch { return }
        self?.takeInput()?.stop()
      }
    }
    live = nil
    tail?.cancel()
    tail = nil
    token = UUID()
    for part in parts { part.task.cancel() }
    parts.removeAll()
    recorder.stopAndDiscard()
    meter.stop()
    mode = .idle
    notice = ""
  }

  private func upload(_ clip: DictationClip) -> Part {
    let service = GeminiSpeech()
    return Part(
      clip: clip,
      task: Task {
        let text = await service.hearAudio(
          clip.data, mimeType: clip.mimeType, seconds: clip.duration)
        return (text, service.lastError, service.engineTitle)
      })
  }

  private func queue(_ batch: [Part], continuous: Bool) {
    let prior = chain
    let session = token
    let valid = epoch
    let batchID = UUID()
    inFlight[batchID] = batch
    pending += 1
    chain = Task {
      defer {
        inFlight[batchID] = nil
        pending -= 1
      }
      var results: [(String?, String?, String)] = []
      for part in batch { results.append(await part.task.value) }
      await prior?.value
      guard valid == epoch else { return }
      guard let text = SpeechTiming.assemble(results.map { $0.0 }) else {
        for (part, result) in zip(batch, results) {
          if let words = result.0 {
            if !words.isEmpty { history.record(words, engine: result.2, pasted: false) }
          } else {
            let retryHint =
              result.2 == GeminiLive.model && !QuotaPause.shared.paused
              ? " Retry with standard Gemini." : ""
            history.recordFailed(
              audioData: part.clip.data, error: (result.1 ?? "Request failed") + retryHint,
              engine: result.2)
          }
        }
        if QuotaPause.shared.blocking { return notify(QuotaPause.message) }
        if results.count == 1, results[0].2 == GeminiLive.model, let reason = results[0].1 {
          return notify(reason + " See History.")
        }
        return notify("Incomplete dictation. Check History to retry.")
      }
      guard !text.isEmpty else { return notify("No clear speech heard") }
      let entry = history.record(text, engine: results[0].2, pasted: false)
      if !DictationAccess.current.autoPaste {
        let words = manual.append(text, session: session)
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setString(words, forType: .string) else {
          return notify("Copy failed. See History.")
        }
        return notify(active ? "Clipboard updated. Paste after stopping." : "Copied. Press ⌘V to paste.")
      }
      if NSApp.isActive {
        history.copy(entry)
        return notify("Copied. Press ⌘V to paste.")
      }
      do {
        let prefix = continuous && inserted == session ? " " : ""
        let kept = try await Input.insertText(prefix + text, valid: { self.epoch == valid })
        guard epoch == valid else { return }
        if kept {
          notify("Copied. Press ⌘V to paste.")
        } else {
          inserted = session
          history.markPasted(entry.id, pasted: true)
        }
      } catch {
        history.copy(entry)
        notify("Copied. Press ⌘V to paste.")
      }
    }
  }
}
