import HarkCore
import Testing

@Test func dictationBoundaries() {
  #expect(!SpeechTiming.shouldSplit(duration: 2.95, quiet: 0.8, continuous: false))
  #expect(!SpeechTiming.shouldSplit(duration: 3, quiet: 0.4, continuous: false))
  #expect(SpeechTiming.shouldSplit(duration: 3, quiet: 0.45, continuous: false))
  #expect(SpeechTiming.shouldSplit(duration: 12, quiet: 0.25, continuous: false))
  #expect(!SpeechTiming.shouldSplit(duration: 90, quiet: 0.2, continuous: false))
  #expect(SpeechTiming.shouldSplit(duration: 8, quiet: 0.30, continuous: false))
  #expect(SpeechTiming.shouldSplit(duration: 2, quiet: 0.4, continuous: true))
}

@Test func bilingualAssembly() {
  #expect(SpeechTiming.assemble([" আমি ", " ", "English বলছি।"]) == "আমি English বলছি।")
  #expect(SpeechTiming.assemble(["please", nil, "send"]) == nil)
  #expect(SpeechTiming.assemble(["", " "]) == "")
}

@Test func retryAudioPreservesEverySample() {
  var samples = [Float](repeating: 0.2, count: 16000 * 34)
  #expect(RetryAudio.ranges(samples) == [samples.indices])
  samples[250000..<254000] = ArraySlice(repeating: 0, count: 4000)
  let parts = RetryAudio.ranges(samples)
  #expect(parts.count == 2)
  #expect(parts.first?.upperBound == parts.last?.lowerBound)
  #expect(parts.map(\.count).reduce(0, +) == samples.count)
  #expect(RetryAudio.ranges(Array(samples.prefix(11200))) == [0..<11200])
}

@Test func releaseTailProtectsWirelessAudioAndCreditsSilence() {
  #expect(SpeechTiming.tailMS(builtIn: true, quiet: 0) == 150)
  #expect(SpeechTiming.tailMS(builtIn: true, quiet: 0.10) == 50)
  #expect(SpeechTiming.tailMS(builtIn: true, quiet: 0.20) == 0)
  #expect(SpeechTiming.tailMS(builtIn: false, quiet: 0.10) == 220)
  #expect(SpeechTiming.tailMS(builtIn: false, quiet: 0.50) == 0)
  #expect(SpeechTiming.tailMS(builtIn: false, quiet: -1) == 320)
}
