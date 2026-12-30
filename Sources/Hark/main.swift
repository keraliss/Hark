import AVFoundation
import Combine
import HarkCore
import SwiftUI

@MainActor final class App: NSObject, NSApplicationDelegate {
  let studio = Studio()
  var panel: VoicePanel!
  var window: NSWindow!
  var expanded = false
  var icon: NSStatusItem!
  var shortcut = VoiceShortcut()
  private var releaseWatch: Timer?
  private var monitors: [Any] = []
  private var nextTapAttempt = 0.0
  var tap: CFMachPort?
  var bag = Set<AnyCancellable>()

  func applicationDidFinishLaunching(_ notification: Notification) {
    if NSRunningApplication.runningApplications(withBundleIdentifier: "com.keraliss.hark")
      .contains(where: { $0.processIdentifier != getpid() })
    {
      let alert = NSAlert()
      alert.messageText = "Quit the other copy of Hark before opening this one."
      alert.runModal()
      NSApp.terminate(nil)
      return
    }
    let menu = NSMenu()
    for (name, entries) in [
      ("Hark", [("Hide Hark", "hide:", "h"), ("Quit Hark", "terminate:", "q")]),
      (
        "Edit",
        [
          ("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
          ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a"),
        ]
      ),
      ("Window", [("Close", "performClose:", "w"), ("Minimize", "performMiniaturize:", "m")]),
    ] {
      let item = NSMenuItem()
      let sub = NSMenu(title: name)
      for (label, sel, key) in entries {
        sub.addItem(withTitle: label, action: NSSelectorFromString(sel), keyEquivalent: key)
      }
      item.submenu = sub
      menu.addItem(item)
    }
    NSApp.mainMenu = menu
    icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    icon.button?.toolTip = "Hark"
    let tray = NSMenu()
    tray.addItem(withTitle: "Open Hark", action: #selector(open), keyEquivalent: "").target = self
    tray.addItem(withTitle: "Start dictation", action: #selector(toggle), keyEquivalent: "")
      .target = self
    tray.addItem(.separator())
    tray.addItem(
      withTitle: "Quit Hark", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
    )
    .target = NSApp
    icon.menu = tray
    panel = VoicePanel()
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 920, height: 650),
      styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.title = "Hark"
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = NSHostingView(
      rootView: Workspace(studio: studio, history: studio.history).ignoresSafeArea())
    window.minSize = NSSize(width: 820, height: 575)
    window.center()
    window.setFrameAutosaveName("HarkStudio")
    studio.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.place() }
      .store(in: &bag)
    studio.meter.$listening.removeDuplicates().receive(on: DispatchQueue.main).sink {
      [weak self] _ in self?.place()
    }.store(in: &bag)
    Timer.publish(every: 0.35, on: .main, in: .common).autoconnect().sink { [weak self] _ in
      self?.check()
    }.store(in: &bag)
    let center = NSWorkspace.shared.notificationCenter
    for event in [
      NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
    ] {
      center.publisher(for: event).receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.studio.cancel()
      }.store(in: &bag)
    }
    for event in [NSWorkspace.didWakeNotification, NSWorkspace.activeSpaceDidChangeNotification] {
      center.publisher(for: event).receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.place()
      }.store(in: &bag)
    }
    // A window reaches its full-screen size only after the transition ends.
    center.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
      .debounce(for: .seconds(1), scheduler: DispatchQueue.main).sink { [weak self] _ in
        self?.place()
      }.store(in: &bag)
    QuotaPause.shared.$paused.dropFirst().receive(on: DispatchQueue.main).sink {
      [weak self] paused in
      guard let self else { return }
      if paused && !LocalModel.enabled {
        self.studio.pauseForQuota()
        self.open()
      } else {
        self.studio.notice = ""
      }
    }.store(in: &bag)
    check()
    place()
    if !studio.ready || QuotaPause.shared.blocking { open() }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    open()
    return true
  }
  func applicationWillTerminate(_ notification: Notification) {
    studio.cancel()
    WhisperEngine.shared.unload()
  }
  @objc func open() {
    NSApp.unhide(nil)
    NSApp.activate()
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
  }
  @objc func toggle() {
    if QuotaPause.shared.blocking {
      open()
      return
    }
    if studio.active { studio.stop() } else { studio.begin(.continuous) }
  }
  func place() {
    icon.button?.image = NSImage(
      systemSymbolName: studio.active ? "mic.fill" : "waveform", accessibilityDescription: "Hark")
    icon.menu?.item(at: 1)?.title =
      QuotaPause.shared.blocking
      ? "Review Google limits…" : studio.active ? "Stop dictation" : "Start dictation"
    guard
      let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
        ?? NSScreen.main
    else { return }
    let area = VoicePanel.area(on: screen)
    panel.ignoresMouseEvents = false
    if studio.active {
      expanded = false
      panel.ignoresMouseEvents = studio.mode == .hold
      panel.present(
        RecordingPill(
          meter: studio.meter, continuous: studio.mode == .continuous, key: studio.access.shortcuts ? studio.key.cap : "",
          processing: studio.pending > 0, notice: studio.notice, stop: studio.stop), in: area)
    } else if studio.busy {
      panel.ignoresMouseEvents = true
      panel.present(DictationProgress(status: "Transcribing…", canCancel: studio.access.autoPaste), in: area)
    } else if !studio.notice.isEmpty {
      panel.present(
        Button {
          self.studio.notice = ""
        } label: {
          HStack {
            Text(studio.notice)
            Image(systemName: "xmark")
          }.font(.system(size: 12)).foregroundStyle(.white)
            .padding(10).background(.black, in: Capsule())
        }.buttonStyle(.plain), in: area)
    } else {
      panel.present(
        IdlePill(
          key: studio.access.shortcuts ? studio.key.cap : "", expanded: expanded,
          hover: { [weak self] inside in
            guard let self, inside != expanded else { return }
            expanded = inside
            place()
          }, start: { [weak self] in self?.toggle() }), in: area)
    }
  }
  func check() {
    let access = DictationAccess.current
    let mic = AVCaptureDevice.authorizationStatus(for: .audio)
    if access != studio.access {
      if let tap { CFMachPortInvalidate(tap) }
      tap = nil
      nextTapAttempt = 0
      if shortcut.isPressed && studio.mode == .hold { studio.stop() }
      shortcut = VoiceShortcut()
      releaseWatch?.invalidate()
      releaseWatch = nil
      studio.access = access
    }
    if mic != studio.mic { studio.mic = mic }
    if let tap, !CFMachPortIsValid(tap) { self.tap = nil }
    let now = ProcessInfo.processInfo.systemUptime
    if access.shortcuts && tap == nil && now >= nextTapAttempt {
      nextTapAttempt = now + 5
      installTap()
      if access.autoPaste && tap == nil && monitors.isEmpty { installFallback() }
    }
    if !access.autoPaste || tap != nil {
      for monitor in monitors { NSEvent.removeMonitor(monitor) }
      monitors.removeAll()
    }
    if let tap, !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
    if !panel.isVisible || !NSScreen.screens.contains(where: { $0.frame.intersects(panel.frame) }) {
      place()
    }
  }
  func edge(_ down: Bool, _ time: Double) {
    handle(shortcut.update(down: down, at: time, active: studio.mode == .continuous))
    guard shortcut.isPressed, releaseWatch == nil else { return }
    // macOS may swallow a Globe release. Sample only during a press, before the next tap.
    let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let key = self.studio.key
        let down =
          CGEventSource.flagsState(.hidSystemState).contains(key.cgFlag)
          || CGEventSource.keyState(.hidSystemState, key: key.keyCode)
        self.handle(
          self.shortcut.recoverRelease(
            physicallyDown: down, at: ProcessInfo.processInfo.systemUptime,
            requireObservedDown: self.studio.key == .fn))
      }
    }
    releaseWatch = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  private func handle(_ action: VoiceShortcut.Action?) {
    if !shortcut.isPressed {
      releaseWatch?.invalidate()
      releaseWatch = nil
    }
    switch action {
    case .begin: studio.begin(.hold)
    case .cancelTap: if studio.mode == .hold { studio.cancel(all: false) }
    case .finish, .disable: studio.stop()
    case .enable: studio.begin(.continuous)
    case nil: break
    }
  }
  // A passive monitor can still receive shortcut edges if macOS refuses the active tap.
  private func installFallback() {
    let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
    let handler: (NSEvent) -> Void = { [weak self] event in
      guard let self, self.tap == nil else { return }
      if event.type == .flagsChanged && event.keyCode == self.studio.key.keyCode {
        self.edge(event.modifierFlags.contains(self.studio.key.nsFlag), event.timestamp)
      } else if event.type == .keyDown && event.keyCode == 53 {
        self.studio.cancel()
      }
    }
    if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) {
      monitors.append(global)
    }
    if let local = NSEvent.addLocalMonitorForEvents(
      matching: mask,
      handler: { event in
        handler(event)
        return event
      })
    {
      monitors.append(local)
    }
  }
  func installTap() {
    let access = studio.access
    tap = CGEvent.tapCreate(
      tap: .cgSessionEventTap, place: .headInsertEventTap, options: access.autoPaste ? .defaultTap : .listenOnly,
      eventsOfInterest: access.eventMask,
      callback: { _, type, event, ref in
        guard let ref else { return Unmanaged.passUnretained(event) }
        let app = Unmanaged<App>.fromOpaque(ref).takeUnretainedValue()
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyDown && code == 53 {
          DispatchQueue.main.async { app.studio.cancel() }
        } else if type == .flagsChanged {
          let key = DictationKey.saved
          if code == key.keyCode {
            let down = event.flags.contains(key.cgFlag)
            let time = Double(event.timestamp) / 1e9
            DispatchQueue.main.async { app.edge(down, time) }
            if app.studio.access.autoPaste && key == .fn
              && event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
                .isEmpty
            {
              return nil
            }
          }
        }
        return Unmanaged.passUnretained(event)
      }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    if let tap {
      CFRunLoopAddSource(
        CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
      CGEvent.tapEnable(tap: tap, enable: true)
    }
  }
}

let application = NSApplication.shared
if CommandLine.arguments.contains("--preview") {
  application.setActivationPolicy(.prohibited)
  DispatchQueue.main.async {
    MainActor.assumeIsolated {
      renderPreview()
      exit(0)
    }
  }
  application.run()
}
let delegate = MainActor.assumeIsolated { App() }
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
