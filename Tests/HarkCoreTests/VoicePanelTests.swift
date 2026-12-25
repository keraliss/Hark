import CoreGraphics
import Testing

@testable import Hark

@MainActor @Test func panelUsesDockSpaceOnlyInFullScreen() {
  let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
  let visible = CGRect(x: 0, y: 62, width: 1470, height: 861)
  func area(_ windows: [CGRect]) -> CGRect {
    VoicePanel.area(screen: screen, visible: visible, windows: windows)
  }
  #expect(area([]) == visible)
  // Maximized above the Dock, then a menu bar strip.
  #expect(area([visible, CGRect(x: 0, y: 923, width: 1470, height: 33)]) == visible)
  // Full screen, with and without the strip beside the camera housing.
  #expect(area([CGRect(x: 0, y: 0, width: 1470, height: 923)]) == screen)
  #expect(area([screen]) == screen)
  // Full screen on another display.
  #expect(area([screen.offsetBy(dx: 1470, dy: 0)]) == visible)
}
