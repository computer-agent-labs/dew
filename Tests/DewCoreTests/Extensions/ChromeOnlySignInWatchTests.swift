@testable import DewCore
import XCTest

@MainActor
final class ChromeOnlySignInWatchTests: XCTestCase {
  private var clock: ManualScheduler!
  /// Chromium's count, nil while no page can be asked.
  private var count: Int?
  private var reads = 0
  private var showing: [String] = []
  private var watch: ChromeOnlySignInWatch!

  override func setUp() async throws {
    clock = ManualScheduler()
    count = 0
    reads = 0
    showing = []
    watch = ChromeOnlySignInWatch(scheduler: clock, read: { [unowned self] _, done in
      reads += 1
      done(count)
    }, show: { [unowned self] in showing.append($0) }, hide: { [unowned self] id in showing.removeAll { $0 == id } })
  }

  private func refuse(after delay: Duration = .milliseconds(100)) {
    clock.advance(by: delay)
    count = (count ?? 0) + 1
  }

  func testToldOnceTheExtensionHadTimeToOpenASignInOfItsOwn() {
    count = 4   // earlier refusals aren't this use's
    watch.used("a")
    refuse()
    clock.advance(by: .milliseconds(400))
    XCTAssertEqual(showing, [])
    clock.advance(by: .milliseconds(1499))
    XCTAssertEqual(showing, [])
    clock.advance(by: .milliseconds(1))
    XCTAssertEqual(showing, ["a"])
  }

  func testOnlyWhatComesWithinTheClickCounts() {
    watch.used("a")
    refuse(after: .milliseconds(2900))
    clock.advance(by: .seconds(5))
    XCTAssertEqual(showing, ["a"])

    showing = []
    watch.used("b")
    refuse(after: .milliseconds(3100))
    clock.advance(by: .seconds(60))
    XCTAssertEqual(showing, [])
    XCTAssertEqual(clock.pendingCount, 0)
  }

  func testNothingIsReadButAroundAUse() {
    clock.advance(by: .seconds(60))
    XCTAssertEqual(reads, 0)
    watch.used("a")
    XCTAssertEqual(reads, 1, "before the extension hears of the use")
    clock.advance(by: .seconds(60))
    XCTAssertEqual(reads, 1 + ChromeOnlySignInWatch.reads.count)
  }

  /// Typing in its popup is one use that goes on, not a read for each key.
  func testUsedAgainTheSameWatchGoesOn() {
    watch.used("a")
    for _ in 0..<20 {
      clock.advance(by: .milliseconds(200))
      watch.used("a")
    }
    XCTAssertEqual(reads, 1)
    refuse()
    clock.advance(by: .seconds(2))
    XCTAssertEqual(showing, ["a"])
  }

  func testAPageItOpensInsteadKeepsItQuiet() {
    for (name, opener, told) in [("its own", "a", false), ("no one says whose", nil, false), ("another extension's", "b", true)] {
      showing = []
      // Before the refusal is seen, and while it waits.
      for delay in [Duration.milliseconds(200), .milliseconds(900)] {
        showing = []
        watch.used("a")
        refuse()
        clock.advance(by: delay)
        watch.pageOpened(by: opener)
        clock.advance(by: .seconds(10))
        XCTAssertEqual(showing, told ? ["a"] : [], "\(name), \(delay)")
      }
    }
  }

  func testAPageItOpensLaterTakesItBack() {
    watch.used("a")
    refuse()
    clock.advance(by: .seconds(5))
    watch.pageOpened(by: "b")
    XCTAssertEqual(showing, ["a"])
    watch.pageOpened(by: "a")
    XCTAssertEqual(showing, [])
  }

  func testAnotherExtensionUsedIsNotGivenTheFirstOnesRefusal() {
    watch.used("a")
    refuse()
    watch.used("b")
    clock.advance(by: .seconds(10))
    XCTAssertEqual(showing, [])
  }

  func testACountThatCannotBeReadTellsNothing() {
    count = nil
    watch.used("a")
    count = 3
    clock.advance(by: .seconds(10))
    XCTAssertEqual(showing, [])
    XCTAssertEqual(clock.pendingCount, 0)
  }

  func testGoneExtensionsAreNotTold() {
    watch.used("a")
    refuse()
    clock.advance(by: .seconds(5))
    watch.keep(["b"])
    XCTAssertEqual(showing, [])
  }

  func testRefusalsInTheHistogram() {
    let json = #"{"histogram":{"name":"x","sum":54,"count":3,"buckets":[{"low":14,"high":15,"count":1},{"low":20,"high":21,"count":2}]}}"#
    XCTAssertEqual(ChromeOnlySignInWatch.refusals(inHistogram: json), 2)
    XCTAssertEqual(ChromeOnlySignInWatch.refusals(inHistogram: #"{"histogram":{"buckets":[{"low":14,"high":15,"count":1}]}}"#), 0)
    XCTAssertNil(ChromeOnlySignInWatch.refusals(inHistogram: "{}"))
  }

  func testWhichExtensionsCanAskForIt() {
    let client = #""oauth2": {"client_id": "1.apps.googleusercontent.com", "scopes": []}"#
    for (manifest, uses) in [
      (#"{"permissions": ["storage", "identity"], \#(client)}"#, true),
      (#"{"permissions": [{"socket": ["x"]}, "identity"], \#(client)}"#, true),
      (#"{"permissions": ["identity"]}"#, false),
      (#"{"permissions": ["storage"], \#(client)}"#, false),
      (#"{"optional_permissions": ["identity"], \#(client)}"#, false),
      ("not json", false),
    ] {
      XCTAssertEqual(ChromeOnlySignInWatch.usesChromeSignIn(manifest: Data(manifest.utf8)), uses, manifest)
    }
  }
}
