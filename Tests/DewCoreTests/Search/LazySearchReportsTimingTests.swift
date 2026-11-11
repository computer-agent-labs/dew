import XCTest
@testable import DewCore

/// What Lazy Search's reports cost with 500 of them: the bar's copy, made when it opens
/// (`ReportSummary.of`), and `matchingReports`, run on each keystroke. Prints the median and p95 ("TIMING …"); fails only
/// far past what a keystroke can afford.
@MainActor
final class LazySearchReportsTimingTests: XCTestCase {
  private var env: CommandEnvironment!

  override func setUp() async throws {
    env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
  }

  /// `count` reports with titles of 4 to 8 everyday words and codes from Crockford's alphabet, the same every run.
  private func reports(_ count: Int) -> [DewReport] {
    let words = ["sync", "tabs", "video", "stutters", "download", "stalls", "pinned", "pages", "lose", "icons", "sidebar",
                 "crashes", "after", "sleep", "workspace", "history", "search", "slow", "dewAgent", "answers", "split", "screen",
                 "password", "login", "theme", "dark", "mode", "youtube", "audio", "mute", "between", "window", "opens"]
    let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    var seed: UInt64 = 0x5EED
    func next(_ n: Int) -> Int {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return Int((seed >> 33) % UInt64(n))
    }
    return (0..<count).map { i in
      let title = (0..<(4 + next(5))).map { _ in words[next(words.count)] }.joined(separator: " ").capitalized
      let code = "DEW-" + String((0..<4).map { _ in alphabet[next(alphabet.count)] })
      return DewReport(code: code, kind: i % 4 == 0 ? .idea : .problem, title: title, text: title,
                       status: [.received, .planned, .fixing, .fixed][i % 4], fixedInBuild: i % 4 == 3 ? 41 : nil,
                       fixedInVersion: i % 4 == 3 ? "0.0.41" : nil, createdAt: Double(i), updatedAt: Double(i),
                       app: .init(version: "0.0.40", build: 40), mac: .init(model: "Macmini9,1", macOS: "26.7"))
    }
  }

  /// "median 12.3 µs, p95 20.1 µs (n=…)", and the p95 in microseconds.
  private func stats(_ samples: [UInt64]) -> (line: String, p95: Double) {
    let sorted = samples.sorted()
    func us(_ ns: UInt64) -> Double { Double(ns) / 1000 }
    let median = us(sorted[sorted.count / 2]), p95 = us(sorted[min(sorted.count - 1, sorted.count * 95 / 100)])
    return (String(format: "median %.1f µs, p95 %.1f µs (n=%d)", median, p95, sorted.count), p95)
  }

  private func time(_ body: () -> Void) -> UInt64 {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    return DispatchTime.now().uptimeNanoseconds - start
  }

  func testFiveHundredReportsCostLittleWhenTheBarOpensAndOnEachKeystroke() {
    let all = reports(500)
    var copies: [LazySearchSnapshot.ReportSummary] = []
    var opening: [UInt64] = []
    for _ in 0..<60 { opening.append(time { copies = LazySearchSnapshot.ReportSummary.of(all) }) }
    let open = stats(opening)
    print("TIMING reports: bar opens, 500 reports mapped and tokenised: \(open.line)")

    var snapshot = LazySearchSnapshot.capture(env)
    snapshot.reports = copies
    env.modals.present(.lazySearch(LazySearchRequest()))
    let model = LazySearchModel(env: env, snapshot: snapshot)
    var keystrokes: [UInt64] = []
    var found = 0
    // Typed a character at a time: by title after a report word, by code, and everyday text that lists none.
    for query in ["report sync tabs", "dew-7k2m", "bug video stutters", "sync tabs between", "how do i pin a tab"] {
      for end in 1...query.count {
        model.searchText = String(query.prefix(end))
        let terms = LazySearchRanking.topHitTerms(model.text)
        for _ in 0..<20 {
          keystrokes.append(time { found = LazySearchOptionsBuilder(model: model).matchingReports(terms).count })
        }
      }
    }
    let key = stats(keystrokes)
    print("TIMING reports: each keystroke's matchingReports over 500 reports: \(key.line); last found \(found)")
    XCTAssertLessThan(open.p95, 50_000, "the bar's copy of 500 reports in well under 50 ms")
    // Generous: Debug, on a shared Mac, beside other runs (2.2 ms p95 measured on a test Mac); a regression shows here.
    XCTAssertLessThan(key.p95, 20_000, "a keystroke's reports in well under 20 ms")
  }
}
