import AppKit
import Testing

@testable import Hark

@Test func partialAccessNeverEnablesAutomaticPaste() {
  for posting in [true, false] {
    let manual = DictationAccess(fullAccess: false, posting: posting, listening: false)
    #expect(!manual.autoPaste)
    #expect(manual.eventMask == 0)
  }
  let noPost = DictationAccess(fullAccess: true, posting: false, listening: false)
  #expect(!noPost.autoPaste)
  let full = DictationAccess(fullAccess: true, posting: true, listening: false)
  #expect(full.autoPaste && full.shortcuts)
}

@Test func passiveShortcutOnlyReceivesModifierChanges() {
  let passive = DictationAccess(fullAccess: false, posting: false, listening: true)
  #expect(passive.shortcuts && !passive.autoPaste)
  #expect(passive.eventMask == 1 << CGEventType.flagsChanged.rawValue)
}

@Test func copyAccumulatesOnlyWithinOneDictation() {
  var transcript = ManualTranscript()
  let id = UUID()
  #expect(transcript.append("একটা", session: id) == "একটা")
  #expect(transcript.append("test", session: id) == "একটা test")
  #expect(transcript.append("next", session: UUID()) == "next")
}
