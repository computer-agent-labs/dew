import Foundation

/// What WindowServer's log says about an app taking the keyboard (a menu tracking, say): the ui click specs' check that
/// `dew ui` never takes the person's keyboard while Dew is in the background. It logs it two ways:
/// - macOS 26 and later, at the default level: a policy update whose last line is
///   `} for reason: key thief updated <connection> <ASN> (<name>)`, and `… key thief updated 0` when it goes back;
/// - macOS 15, at the info level only: `<connection>[StealKeyFocusReturningID]: Telling connection … that it has lost
///   key focus to <private>` when the app takes it, `<connection>[ReleaseKeyFocusWithID]: releaseKeyFocus: …` when it
///   gives it back. The app is known by its WindowServer connection alone (its main connection, in hex as the log
///   writes it), seen in the macOS 15 VM, 2026-11-14.
/// Where lines of the first kind are there, the second kind is ignored, so a system logging both counts a steal once.
public enum KeyFocusLog {
  public struct Tally: Equatable, Sendable {
    public var taken: Int
    public var back: Bool
    /// Which lines it came from: "key thief" (26 and later) or "key focus" (15).
    public var format: String
  }

  /// For `log show --info`: the lines of both kinds.
  public static let predicate = "process == \"WindowServer\" AND (eventMessage CONTAINS \"key thief updated\" OR "
    + "eventMessage CONTAINS \"[StealKeyFocusReturningID]: Telling connection\" OR eventMessage CONTAINS \"[ReleaseKeyFocusWithID]: releaseKeyFocus:\")"

  /// How often the app with `asn` (26 and later) or `connection` (15) took the keyboard in lines logged at or after
  /// `from` (whole milliseconds, `LogLineTime`), and whether it went back after (a later release, or another app's).
  public static func tally(_ text: String, asn: String, connection: String?, from: Int) -> Tally {
    let times = LogLineTime()
    var at: Int?
    var thief = Tally(taken: 0, back: true, format: "key thief")
    var focus = Tally(taken: 0, back: true, format: "key focus")
    var thiefLines = 0
    for line in text.split(separator: "\n") {
      // A message's first line has its time; the thief is on a later line of the same message.
      if let time = times.milliseconds(ofLine: line) { at = time }
      guard let at, at >= from else { continue }
      if line.hasPrefix("} for reason: key thief updated") {
        thiefLines += 1
        let ours = line.contains(" \(asn) (")
        if ours { thief.taken += 1 }
        thief.back = !ours
      } else if let steal = line.range(of: "[StealKeyFocusReturningID]: Telling connection") {
        let ours = connection.map { line[..<steal.lowerBound].hasSuffix(" \($0)") } ?? false
        if ours { focus.taken += 1 }
        focus.back = !ours
      } else if let connection, line.contains(" \(connection)[ReleaseKeyFocusWithID]: releaseKeyFocus:") {
        focus.back = true
      }
    }
    return thiefLines > 0 || connection == nil ? thief : focus
  }
}
