import Foundation
import DewCore

/// Private runs on real user data (`--e2e-private`, implied by `--rw-real-profile`; `scripts/run-perf.sh --realworld
/// --profile`). Nothing identifying the profile's content may leave the app:
/// - no window captures and no attachments (except ones a test marks `allowedWhenPrivate`, e.g. public URLs it chose);
/// - no copies of crash reports (their names are still listed);
/// - every free-text field written to results.json (log lines, assertion descriptions and details, reasons, step names,
///   focus evidence) is scrubbed of the library's workspace titles, page titles, URLs, hosts, paths and queries, and of
///   identifier-like hex tokens, before it is written. Counts, sizes, timings and metric names pass through;
/// - log lines go to the unified log as private.
/// Tests should not put such data into text in the first place; the scrub is the safety net.
@MainActor
enum E2EPrivacy {
  static let switchName = "e2e-private"
  /// Set once when the runner starts (read from any isolation).
  nonisolated(unsafe) private(set) static var enabled = false

  static func configure(_ options: LaunchOptions) {
    enabled = options.passthroughSwitches[switchName] != nil || options.passthroughSwitches["rw-real-profile"] != nil
  }

  static let redacted = "‹redacted›"

  /// Strings to remove from results text: every workspace title (active and archived) and, for every page, its titles
  /// and URL parts (≥ 4 characters), longest first.
  static func secrets(from library: BrowserLibrary?) -> [String] {
    guard let library else { return [] }
    var out = Set<String>()
    func add(_ s: String?) {
      guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), s.count >= 4 else { return }
      out.insert(s)
    }
    for ws in library.workspaces + library.archivedWorkspaces {
      add(ws.title)
      for tab in ws.tabs {
        add(tab.title)
        add(tab.overriddenTitle)
        for url in [tab.url, tab.faviconURL].compactMap({ $0 }) {
          add(url.absoluteString)
          add(url.host())
          if let host = url.host(), host.hasPrefix("www.") { add(String(host.dropFirst(4))) }
          if url.path().count > 1 { add(url.path()) }
          add(url.query())
          add(url.fragment())
        }
      }
    }
    return out.sorted { $0.count > $1.count }
  }

  /// Hex runs of ≥ 6 characters with at least one digit and one letter (tab / workspace id prefixes).
  private static let identifierPattern = try! NSRegularExpression(pattern: "(?=[0-9A-Fa-f]*[A-Fa-f])(?=[0-9A-Fa-f]*[0-9])\\b[0-9A-Fa-f]{6,}(-[0-9A-Fa-f]{2,})*\\b")

  /// Replaces the secrets in `text`. Short ones (< 12 characters: single words, hosts) only as whole tokens, so a title
  /// such as "sett" doesn't cut "rw.launch_settled" in half; long ones anywhere.
  static func scrub(_ text: String, _ secrets: [String]) -> String {
    var s = text
    for secret in secrets where s.contains(secret) {
      guard secret.count < 12 else { s = s.replacingOccurrences(of: secret, with: redacted); continue }
      var out = "", rest = s[...]
      while let r = rest.range(of: secret) {
        let before = r.lowerBound > rest.startIndex ? rest[rest.index(before: r.lowerBound)] : nil
        let after = r.upperBound < rest.endIndex ? rest[r.upperBound] : nil
        let bounded = !(before.map(isWordCharacter) ?? false) && !(after.map(isWordCharacter) ?? false)
        out += rest[..<r.lowerBound]
        out += bounded ? redacted : String(rest[r])
        rest = rest[r.upperBound...]
      }
      s = out + rest
    }
    return identifierPattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "‹id›")
  }

  private static func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }

  static func scrub(_ run: E2ERunResult, library: BrowserLibrary?) -> E2ERunResult {
    let secrets = secrets(from: library)
    var run = run
    run.tests = run.tests.map { t in
      var t = t
      t.reason = t.reason.map { scrub($0, secrets) }
      t.log = t.log.map { scrub($0, secrets) }
      t.assertions = t.assertions.map { a in
        var a = a
        a.description = scrub(a.description, secrets)
        a.detail = a.detail.map { scrub($0, secrets) }
        return a
      }
      t.steps = t.steps.map { s in var s = s; s.name = scrub(s.name, secrets); return s }
      if var f = t.focusEvidence {
        f.step = f.step.map { scrub($0, secrets) }
        f.verdict = scrub(f.verdict, secrets)
        f.focusLosses = f.focusLosses.map { scrub($0, secrets) }
        t.focusEvidence = f
      }
      return t
    }
    return run
  }
}
