import Foundation

/// Interpret physical modifier edges using the event clock, independent of microphone startup.
public struct VoiceShortcut {
  public enum Action { case begin, cancelTap, finish, enable, disable }
  private var pressed: TimeInterval?
  private var tapped: TimeInterval?
  private var consumed = false

  private var missed = 0
  public var isPressed: Bool { pressed != nil }

  public init() {}

  /// A lost modifier release must not leave every future down edge looking like a repeat.
  /// Cancel the uncertain hold instead of executing an unintended command.
  public mutating func recoverRelease(physicallyDown: Bool) -> Action? {
    guard isPressed, !physicallyDown else {
      missed = 0
      return nil
    }
    missed += 1
    guard missed >= 2 else { return nil }
    let action: Action? = consumed ? nil : .cancelTap
    self = VoiceShortcut()
    return action
  }

  public mutating func update(down: Bool, at time: TimeInterval, active: Bool) -> Action? {
    missed = 0
    if down {
      guard pressed == nil else { return nil }
      pressed = time
      defer { tapped = nil }
      if active {
        consumed = true
        return .disable
      }
      if let tapped, (0...0.48).contains(time - tapped) {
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
    if time - start < 0.28 {
      tapped = time
      return .cancelTap
    }
    return .finish
  }
}
