import Foundation

/// Whether WebKit's load of an extension will use the rule list it compiled before, or compile one again.
///
/// WebKit keys its compiled list on a hash of every rule it has at load: the static rulesets turned on (read from the
/// clone's files), the dynamic rules (which it keeps across launches) and the session rules (which it never keeps). It
/// reuses the list when the hash is the one it last compiled, so a load compiles again when the last compile had session
/// rules, when the clone or the static rules Chromium's copy turned off changed, or under another WebKit. Dew can't read
/// that hash ahead of WebKit, so after each state the relay applied it records what the next load's hash depends on
/// besides WebKit's own store (`Inputs`), and at the load compares it with what's there now.
///
/// The record goes when a state is sent and comes back only once that state applied, so a quit in the middle (a call
/// still compiling) leaves none, and the load counts as compiling. It's kept beside the extension's clones, not in one:
/// a clone goes when the extension is turned off, while WebKit's store and its list stay.
public enum WebKitListReuse {
  /// The record's file name (with the extension's id after it), beside the clones.
  public static let fileName = ".dew-list-inputs"

  /// What the next load's rule list depends on besides the rules WebKit stores itself.
  public struct Inputs: Codable, Equatable, Sendable {
    /// The WebKit the list was compiled by.
    public var webkit: String
    /// The clone's stamp: the extension's folder and Dew's scripts in it.
    public var clone: String
    /// The static rules Chromium's copy turned off, as the clone's record of them has it.
    public var disabled: String
    /// The session rules WebKit held after the apply; nil when the apply's session step didn't finish.
    public var sessionRules: Int?

    public init(webkit: String, clone: String, disabled: String, sessionRules: Int?) {
      self.webkit = webkit
      self.clone = clone
      self.disabled = disabled
      self.sessionRules = sessionRules
    }
  }

  /// The session rules WebKit held after an apply, from the relay's report: what it held after its session call
  /// (`held.session.count`), none when the step ran with no rules to send or hold, nil when the step didn't run or failed.
  public static func sessionRulesHeld(report: [String: Any]) -> Int? {
    guard (report["ms"] as? [String: Any])?["session"] != nil else { return nil }
    if (report["errors"] as? [String: Any])?["session"] != nil { return nil }
    guard let held = (report["held"] as? [String: Any])?["session"] as? [String: Any] else { return 0 }
    return (held["count"] as? NSNumber)?.intValue
  }

  /// Whether a load with these inputs now (`current`, its session rules unused) will use the list compiled before:
  /// there is one, the record of the last apply matches everything but the session rules, and that apply left WebKit
  /// with none (a load starts with none).
  public static func expectsReuse(recorded: Inputs?, current: Inputs, listExists: Bool) -> Bool {
    guard listExists, let recorded, recorded.sessionRules == 0 else { return false }
    return recorded.webkit == current.webkit && recorded.clone == current.clone && recorded.disabled == current.disabled
  }

  /// The record at `file`, if it reads.
  public static func read(at file: URL) -> Inputs? {
    guard let data = try? Data(contentsOf: file) else { return nil }
    return try? JSONDecoder().decode(Inputs.self, from: data)
  }

  /// `inputs` as the record at `file`.
  public static func write(_ inputs: Inputs, at file: URL) {
    guard let data = try? JSONEncoder().encode(inputs) else { return }
    try? data.write(to: file, options: .atomic)
  }

  /// No record at `file` (a state is on its way, or WebKit's store went).
  public static func clear(at file: URL) {
    try? FileManager.default.removeItem(at: file)
  }
}
