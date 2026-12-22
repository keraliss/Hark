import Foundation

/// Saved microphone clips are mono at 16 kHz. Cut long retries only inside a quiet gap.
public enum RetryAudio {
  public static func ranges(_ samples: [Float]) -> [Range<Int>] {
    let second = 16_000
    var start = 0
    var result: [Range<Int>] = []
    var quiet = 0
    for i in samples.indices {
      quiet = abs(samples[i]) < 0.006 ? quiet + 1 : 0
      if quiet >= second / 5, i - start >= 15 * second, samples.count - i >= 3 * second {
        let cut = i - second / 10
        result.append(start..<cut)
        start = cut
        quiet = 0
      }
    }
    if start < samples.count { result.append(start..<samples.count) }
    return result
  }
}
