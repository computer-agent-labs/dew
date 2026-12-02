#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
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

  /// `--e2e-private-captures`: window captures are kept in a private run too, for a walkthrough someone looks at on
  /// their own Macs (they show the profile's pages). Only asked for explicitly; results text is scrubbed as always.
  nonisolated(unsafe) private(set) static var keepsCaptures = false

  static func configure(_ options: LaunchOptions) {
    enabled = options.passthroughSwitches[switchName] != nil || options.passthroughSwitches["rw-real-profile"] != nil
    keepsCaptures = options.passthroughSwitches["e2e-private-captures"] != nil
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
    }
    for tab in (library.workspaces + library.archivedWorkspaces).flatMap(\.tabs) + library.allFavorites {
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

  /// Most result strings cannot contain most profile secrets. Index their first four UTF-16 units once,
  /// then run the existing longest-first redaction only for prefixes actually present in the text.
  /// This avoids scanning thousands of URLs for every assertion/log line on every incremental result write.
  @MainActor
  struct IndexedScrubber {
    private var buckets: [[UInt16]: [(rank: Int, secret: String)]] = [:]
    private var cache: [String: String] = [:]

    init(_ secrets: [String]) {
      for (rank, secret) in secrets.enumerated() {
        let units = Array(secret.utf16.prefix(4))
        // Foundation matching is canonically equivalent for Unicode. Keep those prefixes on the
        // conservative fallback path rather than assuming their UTF-16 spelling is identical.
        let prefix = units.allSatisfy { $0 < 128 } ? units : []
        buckets[prefix, default: []].append((rank, secret))
      }
    }

    mutating func scrub(_ text: String) -> String {
      if let cached = cache[text] { return cached }
      let units = Array((text + E2EPrivacy.redacted).utf16)
      var candidates: [(rank: Int, secret: String)] = []
      var prefixes = Set<[UInt16]>()
      if units.count >= 4 {
        for i in 0...(units.count - 4) {
          let prefix = Array(units[i..<(i + 4)])
          if prefixes.insert(prefix).inserted, let matches = buckets[prefix] { candidates += matches }
        }
      }
      // Unicode prefixes and shorter direct callers use the original full matching path.
      for (prefix, matches) in buckets where prefix.count < 4 { candidates += matches }
      let result = E2EPrivacy.scrub(text, candidates.sorted { $0.rank < $1.rank }.map(\.secret))
      cache[text] = result
      return result
    }
  }

  static func scrub(_ run: E2ERunResult, library: BrowserLibrary?) -> E2ERunResult {
    var scrubber = IndexedScrubber(secrets(from: library))
    var run = run
    run.tests = run.tests.map { t in
      var t = t
      t.reason = t.reason.map { scrubber.scrub($0) }
      t.log = t.log.map { scrubber.scrub($0) }
      t.assertions = t.assertions.map { a in
        var a = a
        a.description = scrubber.scrub(a.description)
        a.detail = a.detail.map { scrubber.scrub($0) }
        return a
      }
      t.steps = t.steps.map { s in var s = s; s.name = scrubber.scrub(s.name); return s }
      if var f = t.focusEvidence {
        f.step = f.step.map { scrubber.scrub($0) }
        f.verdict = scrubber.scrub(f.verdict)
        f.focusLosses = f.focusLosses.map { scrubber.scrub($0) }
        t.focusEvidence = f
      }
      return t
    }
    return run
  }
}
