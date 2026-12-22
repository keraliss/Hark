import Foundation

public enum SpeechTiming {
  public static func shouldSplit(duration: Double, quiet: Double, continuous: Bool) -> Bool {
    if continuous { return quiet >= 0.40 }
    // Keep short phrases together. Accept a briefer breath as the unsent clip grows.
    switch duration {
    case ..<3: return false
    case ..<8: return quiet >= 0.45
    case ..<12: return quiet >= 0.30
    default: return quiet >= 0.25
    }
  }

  /// Keep the longer capture margin for Bluetooth and unrecognized input routes.
  public static func tailMS(builtIn: Bool, quiet: Double) -> Int {
    let margin = builtIn ? 150 : 320
    return margin - Int(min(Double(margin), max(0, quiet * 1000)))
  }

  /// A failed part invalidates the paste. Empty results are silence.
  public static func assemble(_ parts: [String?]) -> String? {
    var words: [String] = []
    for part in parts {
      guard let text = part?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
      if !text.isEmpty { words.append(text) }
    }
    return words.joined(separator: " ")
  }
}
