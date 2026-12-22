import HarkCore
import Testing

@Test func doubleTapStartsOnceAndNextPressStops() {
  var key = VoiceShortcut()
  #expect(key.update(down: true, at: 0.1, active: false) == .begin)
  #expect(key.update(down: false, at: 0.35, active: false) == .cancelTap)
  #expect(key.update(down: true, at: 0.78, active: false) == .enable)
  #expect(key.update(down: true, at: 0.79, active: true) == nil)
  #expect(key.update(down: false, at: 0.9, active: true) == nil)
  #expect(key.update(down: true, at: 1.1, active: true) == .disable)
  #expect(key.update(down: false, at: 1.2, active: false) == nil)
}

@Test func slowTapsAndLongHoldsStaySeparate() {
  var key = VoiceShortcut()
  #expect(key.update(down: false, at: 0, active: false) == nil)
  #expect(key.update(down: true, at: 1, active: false) == .begin)
  #expect(key.update(down: false, at: 1.12, active: false) == .cancelTap)
  #expect(key.update(down: true, at: 1.8, active: false) == .begin)
  #expect(key.update(down: false, at: 2.6, active: false) == .finish)
  #expect(key.update(down: true, at: 2.7, active: false) == .begin)
}

@Test func shortcutRecoversAfterDroppedRelease() {
  var key = VoiceShortcut()
  for i in 0..<10 {
    let t = Double(i) * 3
    #expect(key.update(down: true, at: t, active: false) == .begin)
    #expect(key.recoverRelease(physicallyDown: false) == nil)
    #expect(key.recoverRelease(physicallyDown: true) == nil)
    #expect(key.recoverRelease(physicallyDown: false) == nil)
    #expect(key.recoverRelease(physicallyDown: false) == .cancelTap)
    #expect(key.update(down: true, at: t + 1, active: false) == .begin)
    #expect(key.update(down: false, at: t + 1.1, active: false) == .cancelTap)
    #expect(key.update(down: true, at: t + 1.2, active: false) == .enable)
    #expect(key.recoverRelease(physicallyDown: false) == nil)
    #expect(key.recoverRelease(physicallyDown: false) == nil)
    #expect(!key.isPressed)
    #expect(key.update(down: true, at: t + 2, active: true) == .disable)
    #expect(key.update(down: false, at: t + 2.1, active: false) == nil)
  }
}
