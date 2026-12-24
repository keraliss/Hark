import AppKit

enum Input {
  /// True when some app has a focused text element that macOS Accessibility can see.
  /// Nil when it cannot tell (some Electron and web apps do not report focus).
  @MainActor static func hasFocusedTextField() -> Bool? {
    let system = AXUIElementCreateSystemWide()
    var focused: CFTypeRef?
    guard
      AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused)
        == .success,
      let value = focused, CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    let element = value as! AXUIElement
    var range: CFTypeRef?
    if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range)
      == .success
    {
      return true
    }
    var role: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
    let r = role as? String ?? ""
    if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXWebArea"].contains(r) {
      return true
    }
    var settable: DarwinBoolean = false
    if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable)
      == .success, settable.boolValue
    {
      return true
    }
    return false
  }

  @MainActor private static var clipboardRestore: Task<Void, Never>?

  /// Inserts dictated text into the focused app with a clipboard paste, then puts the owner's clipboard back.
  /// Paste handles Bengali, emoji and long paragraphs, which typed key events do not.
  /// Returns true when the text was deliberately left on the clipboard because no text box seemed focused.
  @MainActor @discardableResult static func insertText(_ text: String, valid: () -> Bool)
    async throws -> Bool
  {
    // Serialize clipboard access only. The HUD and next transcription need not wait for restoration.
    await clipboardRestore?.value
    guard valid() else { return true }
    guard DictationAccess.current.autoPaste else { throw HarkError("Paste access unavailable.") }
    let pb = NSPasteboard.general
    let focus = hasFocusedTextField()
    let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
      var dict: [NSPasteboard.PasteboardType: Data] = [:]
      for t in item.types {
        if let d = item.data(forType: t) { dict[t] = d }
      }
      return dict
    }
    pb.clearContents()
    pb.setString(text, forType: .string)
    let afterSet = pb.changeCount
    // No text box anywhere: leave the words on the clipboard instead of pasting into nothing.
    if focus == false { return true }
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false)
    else { throw HarkError("Could not paste.") }
    for event in [down, up] {
      event.flags = .maskCommand
      event.post(tap: .cghidEventTap)
    }
    // Give slower apps time to read the paste. Never overwrite a newer user copy.
    guard focus == true else { return false }
    clipboardRestore = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 800_000_000)
      guard pb.changeCount == afterSet else { return }
      pb.clearContents()
      if !saved.isEmpty {
        let items = saved.map { dict in
          let item = NSPasteboardItem()
          for (t, d) in dict { item.setData(d, forType: t) }
          return item
        }
        pb.writeObjects(items)
      }
    }
    return false
  }
}

struct DictationAccess: Equatable {
  let fullAccess: Bool
  let posting: Bool
  let listening: Bool
  var autoPaste: Bool { fullAccess && posting }
  var shortcuts: Bool { autoPaste || listening }
  var eventMask: CGEventMask {
    guard shortcuts else { return 0 }
    let modifiers: CGEventMask = 1 << CGEventType.flagsChanged.rawValue
    return autoPaste ? modifiers | (1 << CGEventType.keyDown.rawValue) : modifiers
  }

  static var current: Self {
    let full: Bool
    if #available(macOS 27.3, *) {
      // AXIsProcessTrusted alone can mean only one app is authorized.
      #if compiler(>=6.4.4)
      full = AXIsProcessTrustedWithOptions(
        [kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications]
          as CFDictionary)
      #else
      full = false
      #endif
    } else {
      full = AXIsProcessTrusted()
    }
    let posting = full && CGPreflightPostEventAccess()
    return Self(fullAccess: full, posting: posting, listening: !posting && CGPreflightListenEventAccess())
  }
}

struct ManualTranscript {
  private var session: UUID?
  private var text = ""

  mutating func append(_ fragment: String, session id: UUID) -> String {
    if session != id {
      session = id
      text = ""
    }
    if !text.isEmpty { text += " " }
    text += fragment
    return text
  }
}
