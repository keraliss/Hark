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

  func present<V: View>(_ view: V, in area: CGRect) {
    host.rootView = AnyView(view)
    host.invalidateIntrinsicContentSize()
    let fit = host.fittingSize
    let width = min(area.width, max(50, ceil(fit.width)))
    let height = max(20, ceil(fit.height))
    setFrame(
      NSRect(
        x: floor(area.midX - width / 2), y: area.minY + max(12, 26 - height / 2),
        width: width, height: height), display: true)
    layoutIfNeeded()
    orderFrontRegardless()
  }
}
