import Foundation

/// Interpret physical modifier edges using the event clock, independent of microphone startup.
public struct VoiceShortcut {
  public enum Action { case begin, cancelTap, finish, enable, disable }
  private var pressed: TimeInterval?
  private var tapped: TimeInterval?
  private var consumed = false

  private var observedDown = false
  private var firstMissing: TimeInterval?
  public var isPressed: Bool { pressed != nil }

  public init() {}

  /// A lost modifier release must not leave every future down edge looking like a repeat.
  /// Use the first missing sample as the release time so a quick tap still counts.
  public mutating func recoverRelease(
    physicallyDown: Bool, at time: TimeInterval,
    requireObservedDown: Bool = false
  ) -> Action? {
    // A filtered Globe event can be absent from HID flags throughout the hold.
    // Only infer its release after seeing a positive sample for this press.
    guard let pressed else { return nil }
    if physicallyDown { observedDown = true }
    if physicallyDown || (requireObservedDown && !observedDown && time - pressed < 600) {
      firstMissing = nil
      return nil
    }
    guard let firstMissing else {
      self.firstMissing = time
      return nil
    }
    return update(down: false, at: firstMissing, active: false)
  }

  public mutating func update(down: Bool, at time: TimeInterval, active: Bool) -> Action? {
    firstMissing = nil
    if down {
      guard pressed == nil else { return nil }
      observedDown = false
      pressed = time
      defer { tapped = nil }
      if active {
        consumed = true
        return .disable
      }
      if let tapped, (0...0.60).contains(time - tapped) {
        consumed = true
        return .enable
      }
      return .begin
    }
    guard let start = pressed else { return nil }
    pressed = nil
    if consumed {
      consumed = false
      return nil
    }
    if time - start < 0.35 {
      tapped = time
      return .cancelTap
    }
    return .finish
  }
}
