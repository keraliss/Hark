import AppKit
import Foundation

/// Which modifier key triggers Dictation mode (hold for phrase, double-tap for continuous, single-tap to stop).
enum DictationKey: String, CaseIterable, Codable, Sendable {
  case fn, leftControl, leftOption

  var title: String {
    switch self {
    case .fn: "Left fn (Globe)"
    case .leftControl: "Left Control (⌃)"
    case .leftOption: "Left Option (⌥)"
    }
  }

  var cap: String {
    switch self {
    case .fn: "fn"
    case .leftControl: "left ⌃"
    case .leftOption: "left ⌥"
    }
  }

  var keyCode: UInt16 {
    switch self {
    case .fn: 63
    case .leftControl: 59
    case .leftOption: 58
    }
  }

  var cgFlag: CGEventFlags {
    switch self {
    case .fn: .maskSecondaryFn
    case .leftControl: .maskControl
    case .leftOption: .maskAlternate
    }
  }

  var nsFlag: NSEvent.ModifierFlags {
    switch self {
    case .fn: .function
    case .leftControl: .control
    case .leftOption: .option
    }
  }

  var conflictsWithDictation: Bool {
    self == .fn
      && UserDefaults.standard.persistentDomain(forName: "com.apple.HIToolbox")?["AppleFnUsageType"]
        as? Int == 3
  }

  static var saved: DictationKey {
    get {
      if let raw = UserDefaults.standard.string(forKey: "dictationKey"),
        let k = DictationKey(rawValue: raw)
      {
        return k
      }
      return .fn
    }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: "dictationKey") }
  }
}

/// A single saved dictation entry so spoken text is NEVER lost.
struct DictationEntry: Codable, Identifiable, Equatable {
  let id: UUID
  let date: Date
  var text: String
  let engine: String
  var pasted: Bool
  /// Saved audio file path if cloud transcription failed (e.g. HTTP 503), so the user can 1-click Retry without re-recording!
  var audioFile: String?

  init(
    id: UUID = UUID(), date: Date = Date(), text: String, engine: String, pasted: Bool = true,
    audioFile: String? = nil
  ) {
    self.id = id
    self.date = date
    self.text = text
    self.engine = engine
    self.pasted = pasted
    self.audioFile = audioFile
  }
}

/// Persists the last 100 dictations to ~/Library/Application Support/Hark/dictations.json.
/// Every dictation is saved BEFORE attempting to paste so nothing is ever lost.
@MainActor final class DictationHistory: ObservableObject {
  @Published private(set) var entries: [DictationEntry] = []
  @Published private(set) var storageWarning: String?
  private var loadFailed = false
  private var pendingRemoval = Set<URL>()
  private let fileURL: URL
  private let audioDir: URL
  private let maxEntries = 100

  init(fileURL: URL? = nil) {
    let support = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/Hark", isDirectory: true)
    self.fileURL = fileURL ?? support.appendingPathComponent("dictations.json")
    self.audioDir = self.fileURL.deletingLastPathComponent().appendingPathComponent(
      "failed-audio", isDirectory: true)
    load()
  }

  private func audioURL(_ id: UUID, wav: Bool) -> URL {
    audioDir.appendingPathComponent(id.uuidString).appendingPathExtension(wav ? "wav" : "m4a")
  }

  private func scheduleRemoval(_ entry: DictationEntry) {
    if let file = entry.audioFile {
      pendingRemoval.insert(audioURL(entry.id, wav: file.hasSuffix(".wav")))
    }
  }

  private func insert(_ entry: DictationEntry) {
    entries.insert(entry, at: 0)
    while entries.count > maxEntries { scheduleRemoval(entries.removeLast()) }
    save()
  }

  @discardableResult
  func record(_ text: String, engine: String, pasted: Bool = true) -> DictationEntry {
    let entry = DictationEntry(text: text, engine: engine, pasted: pasted)
    insert(entry)
    return entry
  }

  /// Saves failed audio (.m4a or .wav) to disk so the user can 1-click Retry if Google returns 503/network error.
  @discardableResult
  func recordFailed(audioData: Data, error: String, engine: String) -> DictationEntry {
    let id = UUID()
    let path = audioURL(id, wav: audioData.starts(with: "RIFF".utf8))
    do {
      try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
      try audioData.write(to: path, options: .atomic)
    } catch {
      return record(
        "Could not save audio. " + error.localizedDescription, engine: engine, pasted: false)
    }
    let entry = DictationEntry(
      id: id, text: error, engine: engine, pasted: false, audioFile: path.path)
    insert(entry)
    return entry
  }

  func resolveFailed(_ id: UUID, text: String) {
    guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
    scheduleRemoval(entries[idx])
    entries[idx].text = text
    entries[idx].audioFile = nil
    entries[idx].pasted = false
    save()
  }

  func markPasted(_ id: UUID, pasted: Bool) {
    guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
    entries[idx].pasted = pasted
    save()
  }

  func copy(_ entry: DictationEntry) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(entry.text, forType: .string)
  }

  func delete(_ id: UUID) {
    if let entry = entries.first(where: { $0.id == id }) { scheduleRemoval(entry) }
    entries.removeAll { $0.id == id }
    save()
  }

  func clear() {
    entries.forEach(scheduleRemoval)
    entries.removeAll()
    save()
  }

  private func load() {
    let decoded: [DictationEntry]
    do {
      decoded = try JSONDecoder().decode([DictationEntry].self, from: Data(contentsOf: fileURL))
    } catch CocoaError.fileReadNoSuchFile {
      return
    } catch {
      loadFailed = true
      storageWarning =
        "Hark couldn’t read History. New entries are temporary. Copy them before quitting."
      return
    }
    // Migrated records can still point at the previous app’s support directory.
    entries = decoded.map { entry in
      var local = entry
      if let file = entry.audioFile {
        local.audioFile = audioURL(entry.id, wav: file.hasSuffix(".wav")).path
      }
      return local
    }
  }

  private func save() {
    guard !loadFailed else { return }
    do {
      try FileManager.default.createDirectory(
        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
      storageWarning = nil
    } catch {
      storageWarning = "History changes couldn’t be saved. Copy recent dictations before quitting."
      return
    }
    // Keep retry audio until its replacement or deletion is committed to disk.
    for url in pendingRemoval { try? FileManager.default.removeItem(at: url) }
    pendingRemoval.removeAll()
  }
}
