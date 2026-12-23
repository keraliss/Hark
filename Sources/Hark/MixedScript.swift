import Foundation

/// Restore common English dictation terms without romanizing surrounding Bengali.
enum MixedScript {
  private static let spellings = [
    "কনস্ট্যান্টলি": "constantly", "অ্যাকুরেসি": "accuracy", "এক্সটেনশন": "extension",
    "ম্যানুয়ালি": "manually", "ডিক্টেট": "dictate", "ট্রান্সলেশন": "translation",
    "ডাবল": "double", "ট্যাপ": "tap", "অটোমেটিক্যালি": "automatically",
    "ডিক্টেশন": "dictation", "ট্রান্সক্রিপশন": "transcription", "ট্রান্সক্রিপ্ট": "transcript",
    "ট্রান্সক্রাইব": "transcribe", "ট্রান্সলেট": "translate", "স্পিড": "speed",
    "রেট": "rate", "লিমিট": "limit", "ট্র্যাক": "track", "ইউজ": "use", "ইউজার": "user",
    "এপিআই": "API", "টোকেন": "token", "টোকেনস": "tokens", "মডেল": "model",
    "সেটিংস": "settings", "সাবস্ক্রিপশন": "subscription", "ক্যানসেল": "cancel",
    "সিস্টেম": "system", "অ্যাকচুয়ালি": "actually", "একচুয়ালি": "actually",
    "কম্পিউটার": "computer", "সফটওয়্যার": "software", "কোড": "code", "ফাইল": "file",
    "মিটিং": "meeting", "সার্ভার": "server", "গিটহাব": "GitHub", "জেমিনি": "Gemini",
    "ডেভেলপার": "developer", "কীবোর্ড": "keyboard", "শর্টকাট": "shortcut",
    "মাইক্রোফোন": "microphone", "ফিচার": "feature", "অ্যাপ": "app", "আপডেট": "update",
  ]
  private static let suffixes = [
    "গুলোতে", "গুলোর", "গুলো", "টার", "টাতে", "টা", "টির", "টি", "এর", "এ", "কে", "ের", "ে",
  ]
  private static let word = try! NSRegularExpression(
    pattern: #"(?<![\p{L}\p{M}\p{N}_])\p{Bengali}+(?![\p{L}\p{M}\p{N}_])"#)

  static func restore(_ text: String, dictionary: String) -> String {
    let keep = Set(dictionary.split { $0 == "," || $0 == "\n" }.map { String($0).trimmed })
    let source = text as NSString
    let output = NSMutableString(string: text)
    for match in word.matches(in: text, range: NSRange(location: 0, length: source.length))
      .reversed()
    {
      let token = source.substring(with: match.range)
      guard !keep.contains(token) else { continue }
      if let english = spellings[token] {
        output.replaceCharacters(in: match.range, with: english)
        continue
      }
      for suffix in suffixes where (token as NSString).hasSuffix(suffix) {
        let base = (token as NSString).substring(to: token.utf16.count - suffix.utf16.count)
        guard let english = spellings[base], !keep.contains(base) else { continue }
        let ending = suffix.replacingOccurrences(of: "ে", with: "এ", options: .anchored)
        output.replaceCharacters(in: match.range, with: english + "-" + ending)
        break
      }
    }
    return output as String
  }
}
