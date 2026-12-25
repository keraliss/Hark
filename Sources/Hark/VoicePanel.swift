import AppKit
import SwiftUI

private final class VoiceHost: NSHostingView<AnyView> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A nonactivating HUD, independent of Hark's settings window and its focus.
@MainActor final class VoicePanel: NSPanel {
  private let host = VoiceHost(rootView: AnyView(EmptyView()))

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 60),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    host.sizingOptions = [.intrinsicContentSize]
    contentView = host
    hidesOnDeactivate = false
    canHide = false
    isReleasedWhenClosed = false
    animationBehavior = .none
    level = .statusBar
    backgroundColor = .clear
    isOpaque = false
    hasShadow = true
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
  }

  /// Stay above the Dock on the desktop. In full screen the Dock is hidden, but visibleFrame
  /// still reserves its space, which would leave the panel over video subtitles.
  static func area(on screen: NSScreen) -> CGRect {
    let top = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
    let windows =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] ?? []
    let frames = windows.compactMap { window -> CGRect? in
      guard window[kCGWindowLayer as String] as? Int == 0,
        (window[kCGWindowAlpha as String] as? Double ?? 0) > 0,
        let bounds = window[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: bounds)
      else { return nil }
      // Window bounds count down from the top of the primary screen.
      return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }
    return area(screen: screen.frame, visible: screen.visibleFrame, windows: frames)
  }

  static func area(screen: CGRect, visible: CGRect, windows: [CGRect]) -> CGRect {
    // A full-screen window may stop below the camera housing at the top.
    let covered = windows.contains {
      abs($0.minX - screen.minX) < 1 && abs($0.width - screen.width) < 1
        && abs($0.minY - screen.minY) < 1 && $0.height >= screen.height * 0.9
    }
    return covered ? screen : visible
  }

  func present<V: View>(_ view: V, in area: CGRect) {
    host.rootView = AnyView(view)
    host.invalidateIntrinsicContentSize()
    let fit = host.fittingSize
    let width = min(area.width, max(50, ceil(fit.width)))
    let height = max(20, ceil(fit.height))
    setFrame(
      NSRect(
        x: floor(area.midX - width / 2), y: area.minY + 3,
        width: width, height: height), display: true)
    layoutIfNeeded()
    orderFrontRegardless()
  }
}
