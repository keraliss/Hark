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
    #expect(key.recoverRelease(physicallyDown: false, at: t + 0.03) == nil)
    #expect(key.recoverRelease(physicallyDown: true, at: t + 0.06) == nil)
    #expect(key.recoverRelease(physicallyDown: false, at: t + 0.09) == nil)
    #expect(key.recoverRelease(physicallyDown: false, at: t + 0.12) == .cancelTap)
    #expect(key.update(down: true, at: t + 1, active: false) == .begin)
    #expect(key.update(down: false, at: t + 1.1, active: false) == .cancelTap)
    #expect(key.update(down: true, at: t + 1.2, active: false) == .enable)
    #expect(key.recoverRelease(physicallyDown: false, at: t + 1.3) == nil)
    #expect(key.recoverRelease(physicallyDown: false, at: t + 1.33) == nil)
    #expect(!key.isPressed)
    #expect(key.update(down: true, at: t + 2, active: true) == .disable)
    #expect(key.update(down: false, at: t + 2.1, active: false) == nil)
  }
}

@Test func droppedFirstReleaseStillEnablesContinuous() {
  var key = VoiceShortcut()
  #expect(key.update(down: true, at: 0, active: false) == .begin)
  #expect(key.recoverRelease(physicallyDown: false, at: 0.31) == nil)
  #expect(key.recoverRelease(physicallyDown: false, at: 0.34) == .cancelTap)
  #expect(key.update(down: false, at: 0.35, active: false) == nil)
  #expect(key.update(down: true, at: 0.84, active: false) == .enable)
  #expect(key.update(down: false, at: 0.91, active: true) == nil)
  #expect(key.update(down: true, at: 2, active: true) == .disable)
}

@Test func recoveredHoldFinishesNormally() {
  var key = VoiceShortcut()
  _ = key.update(down: true, at: 0, active: false)
  _ = key.recoverRelease(physicallyDown: false, at: 2)
  #expect(key.recoverRelease(physicallyDown: false, at: 2.03) == .finish)
}

@Test func filteredFnFlagsCannotEndAHoldOrConsumeTheNextTap() {
  var key = VoiceShortcut()
  #expect(key.update(down: true, at: 0, active: false) == .begin)
  for tick in 1...100 {
    #expect(
      key.recoverRelease(physicallyDown: false, at: Double(tick) * 0.03, requireObservedDown: true)
        == nil)
  }
  #expect(key.update(down: false, at: 3.1, active: false) == .finish)
  #expect(key.update(down: true, at: 4, active: false) == .begin)
  #expect(key.update(down: false, at: 4.13, active: false) == .cancelTap)
  #expect(key.update(down: true, at: 4.23, active: false) == .enable)
  #expect(key.update(down: false, at: 4.33, active: true) == nil)
}

@Test func fnReleaseRecoveryNeedsEvidenceForEachPress() {
  var key = VoiceShortcut()
  _ = key.update(down: true, at: 0, active: false)
  _ = key.recoverRelease(physicallyDown: true, at: 0.03, requireObservedDown: true)
  _ = key.recoverRelease(physicallyDown: false, at: 0.1, requireObservedDown: true)
  #expect(
    key.recoverRelease(physicallyDown: false, at: 0.13, requireObservedDown: true) == .cancelTap)
  #expect(key.update(down: true, at: 0.25, active: false) == .enable)
  _ = key.recoverRelease(physicallyDown: false, at: 0.28, requireObservedDown: true)
  _ = key.recoverRelease(physicallyDown: false, at: 0.31, requireObservedDown: true)
  #expect(key.isPressed)
}
