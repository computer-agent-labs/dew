import Foundation

/// What a `dew` request gets while Settings › Advanced "Allow AI agents and the dew command" is off: the real app
/// keeps its socket open then, only so Dew can ask the person "Let Claude Code use
/// Dew?" (Allow turns the switch on and the command goes ahead; Not now refuses it, exit 4). One question at a time,
/// whoever asks, and after a Not now nobody is asked again for `quietPeriod`.
public struct AgentSwitchGate: Sendable, Equatable {
  /// After Not now (or the question closed without an answer), commands are refused at once for this long.
  public static let quietPeriod: TimeInterval = 300

  /// What describes Dew and touches nothing of the person's: answered while off without asking, so `dew mcp` starting
  /// with its client (which reads the catalogue) or an agent's `dew help` doesn't bring up a question.
  public static let answeredWhileOff: Set<String> = ["help", "version", "catalogue"]

  public enum Decision: Sendable, Equatable {
    /// The switch is on, or the request is one Dew answers anyway.
    case run
    /// Ask the person (or wait on the question already open).
    case ask
    /// Exit 4 at once, without asking.
    case refuse(Refusal)
  }

  public enum Refusal: Sendable, Equatable {
    /// This Dew doesn't ask (dev copies and test runs, `AgentPermissions.asks`): off means off, as before.
    case off
    /// The person said Not now a moment ago.
    case notNow
    /// Dew is signed out: the window is the sign-in card, which draws no questions over it (exit 5, as for any command).
    case signedOut
  }

  /// Until when Not now holds.
  public private(set) var quietUntil: Date?

  public init(quietUntil: Date? = nil) { self.quietUntil = quietUntil }

  /// `argv` is the request's, its command first; `asks` whether this Dew asks agents at all; `signedOut` whether Dew
  /// shows its sign-in card.
  public func decide(_ argv: [String], isOn: Bool, asks: Bool, signedOut: Bool = false, now: Date = Date()) -> Decision {
    if isOn || Self.isAnsweredWhileOff(argv) { return .run }
    guard asks else { return .refuse(.off) }
    if signedOut { return .refuse(.signedOut) }
    if let quietUntil, now < quietUntil { return .refuse(.notNow) }
    return .ask
  }

  /// `dew`, `dew help`, `dew version`, `dew catalogue`, and any command's `--help`, read as `DewCommands.handle` reads
  /// it: by the same parser, so a `--help` that is an option's value (`--tab --help`) isn't help.
  public static func isAnsweredWhileOff(_ argv: [String]) -> Bool {
    guard let name = argv.first?.lowercased() else { return true }
    if answeredWhileOff.contains(name) { return true }
    guard let args = try? DewArguments(parsing: Array(argv.dropFirst())) else { return false }
    return args.has("help") || args.has("h")
  }

  /// Not now, or the question closed without an answer: quiet for `quietPeriod`.
  public mutating func declined(at now: Date = Date()) { quietUntil = now.addingTimeInterval(Self.quietPeriod) }

  /// The switch went on (Allow, or Settings): a later Off asks again at once.
  public mutating func turnedOn() { quietUntil = nil }

  /// Whole minutes of quiet left, rounded up, for the refusal ("for 4 more minutes").
  public func minutesLeft(at now: Date = Date()) -> Int {
    guard let quietUntil else { return 0 }
    return max(1, Int((quietUntil.timeIntervalSince(now) / 60).rounded(.up)))
  }
}
