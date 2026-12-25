import XCTest
@testable import DewCore

/// "Protected playback failed" (`ProtectedPlaybackClassifier`, positive only), the visit's funnel
/// (`ProtectedVideoFunnel`) and the saved WebKit failures (`WebKitPlaybackFailures`).
@MainActor
final class ProtectedPlaybackTests: XCTestCase {
  private let page = URL(string: "https://www.netflix.com/watch/1")!

  private func classify(_ r: ProtectedPlaybackReport, _ engine: PageEngine = .chromium, frame: String? = nil) -> ProtectedPlaybackFailure? {
    ProtectedPlaybackClassifier.classify(r, engine: engine, frameURL: frame.map { URL(string: $0)! } ?? page,
                                         isMainFrame: frame == nil, pageURL: page)
  }

  private let wv = "com.widevine.alpha", fps = "com.apple.fps", ck = "org.w3.clearkey"

  func testFires() {
    let rows: [(ProtectedPlaybackReport, PageEngine, String?, ProtectedPlaybackFailure)] = [
      (.init(kind: .accessRejected, keySystem: wv, media: true, granted: false), .chromium, nil, .accessRejected),
      (.init(kind: .accessRejected, keySystem: fps, media: true, granted: false), .chromium, nil, .accessRejected),
      (.init(kind: .generateRejected, keySystem: wv), .chromium, nil, .generateRejected),
      (.init(kind: .updateRejected, keySystem: wv), .chromium, nil, .updateRejected),
      (.init(kind: .keyStatus, keySystem: wv, status: "output-restricted", usable: 0), .chromium, nil, .keyStatus),
      (.init(kind: .keyStatus, keySystem: wv, status: "internal-error", usable: 0), .chromium, nil, .keyStatus),
      (.init(kind: .mediaError, keySystem: wv, code: 3, keys: true), .chromium, nil, .mediaError),
      (.init(kind: .mediaError, keySystem: fps, code: 4, keys: true, source: true), .webkit, nil, .mediaError),
      (.init(kind: .mediaError, keySystem: wv, code: 4, keys: true), .chromium, nil, .mediaError),
      (.init(kind: .mediaError, initDataType: "sinf", code: 3, keys: true), .webkit, nil, .mediaError),
      (.init(kind: .legacyKeyError, keySystem: "com.apple.fps.1_0"), .webkit, nil, .legacyKeyError),
      (.init(kind: .stall, initDataType: "skd", stalledMs: 15_000, advanced: false, paused: false, hidden: false), .webkit, nil, .stall),
      (.init(kind: .stall, keySystem: wv, stalledMs: 12_000, advanced: false, paused: false, hidden: false, updated: false), .chromium, nil, .stall),
      // A license request no update answered (a license server's 403 the player turned into its own error).
      (.init(kind: .licenseUnanswered, keySystem: wv, waitedMs: 15_050, everUsable: false), .chromium, nil, .licenseUnanswered),
      // The player emptied the request's element and nothing followed for 3 s: it gave up, no 15 s to wait.
      (.init(kind: .licenseUnanswered, keySystem: wv, waitedMs: 3_200, everUsable: false, droppedMs: 3_050), .chromium, nil, .licenseUnanswered),
      // A frame of the page's own site (the player in an iframe on assets.netflix.com).
      (.init(kind: .generateRejected, keySystem: wv), .chromium, "https://assets.netflix.com/player", .generateRejected),
    ]
    for (report, engine, frame, failure) in rows {
      XCTAssertEqual(classify(report, engine, frame: frame), failure, "\(report.kind) \(engine) \(frame ?? "main")")
    }
  }

  func testNeverFires() {
    let rows: [(ProtectedPlaybackReport, PageEngine, String?, String)] = [
      (.init(kind: .generateRejected, keySystem: ck), .chromium, nil, "Clear Key"),
      (.init(kind: .mediaError, initDataType: "keyids", code: 3, keys: true), .webkit, nil, "Clear Key's init data in WebKit"),
      (.init(kind: .mediaError, initDataType: "cenc", code: 3, keys: true), .webkit, nil, "WebKit, cenc init data: not proven FairPlay"),
      (.init(kind: .mediaError, code: 3, keys: true), .webkit, nil, "WebKit, no key system proven"),
      (.init(kind: .stall, stalledMs: 20_000, advanced: false, paused: false, hidden: false), .webkit, nil, "WebKit, a stall not proven FairPlay"),
      (.init(kind: .stall, keySystem: fps, stalledMs: 14_999, advanced: false, paused: false, hidden: false), .webkit, nil,
       "WebKit, a key wait under 15 s (it can't see a license's update: a slow license)"),
      (.init(kind: .mediaError, keySystem: wv, code: 4, keys: true, source: false), .chromium, nil, "a player emptying its element (src = '')"),
      (.init(kind: .mediaError, keySystem: fps, code: 4, keys: true, source: false), .webkit, nil, "the same in WebKit"),
      (.init(kind: .accessRejected, keySystem: wv, media: false, granted: false), .chromium, nil, "a probe without media"),
      (.init(kind: .accessRejected, keySystem: fps, media: true, granted: true), .chromium, nil, "a refusal, then a grant (players try in turn)"),
      (.init(kind: .generateRejected, keySystem: wv), .chromium, "https://ads.doubleclick.net/player", "another site's (ad) frame"),
      (.init(kind: .keyStatus, keySystem: wv, status: "output-restricted", usable: 1), .chromium, nil, "a quality cap: one key restricted, one usable"),
      (.init(kind: .keyStatus, keySystem: wv, status: "expired", usable: 0), .chromium, nil, "an expired key"),
      (.init(kind: .mediaError, keySystem: wv, code: 3, keys: false), .chromium, nil, "a media error without keys"),
      (.init(kind: .mediaError, keySystem: wv, code: 1, keys: true), .chromium, nil, "an abort"),
      (.init(kind: .mediaError, keySystem: wv, code: 2, keys: true), .chromium, nil, "a network error"),
      (.init(kind: .mediaError, code: 3, keys: true), .chromium, nil, "Chromium keys it didn't see made"),
      (.init(kind: .legacyKeyError, keySystem: fps), .chromium, nil, "a legacy event Chromium has none of"),
      (.init(kind: .stall, keySystem: wv, stalledMs: 9_999, advanced: false, paused: false, hidden: false), .chromium, nil, "a slow start"),
      (.init(kind: .stall, keySystem: wv, stalledMs: 20_000, advanced: true, paused: false, hidden: false), .chromium, nil, "it played on"),
      (.init(kind: .stall, keySystem: wv, stalledMs: 20_000, advanced: false, paused: true, hidden: false), .chromium, nil, "paused"),
      (.init(kind: .stall, keySystem: wv, stalledMs: 20_000, advanced: false, paused: false, hidden: true), .chromium, nil, "hidden"),
      (.init(kind: .stall, keySystem: wv, stalledMs: 20_000, advanced: false, paused: false, hidden: false, updated: true), .chromium, nil,
       "a license arrived: buffering, not keys"),
      (.init(kind: .generateRejected, keySystem: wv, trusted: false), .chromium, nil, "a page's own event"),
      (.init(kind: .licenseUnanswered, keySystem: wv, waitedMs: 14_999, everUsable: false), .chromium, nil, "a license under 15 s: slow"),
      (.init(kind: .licenseUnanswered, keySystem: wv, waitedMs: 5_000, everUsable: false, droppedMs: 2_999), .chromium, nil,
       "a request dropped under 3 s ago: maybe a song skipped"),
      (.init(kind: .licenseUnanswered, keySystem: wv, waitedMs: 5_000, everUsable: true, droppedMs: 4_000), .chromium, nil,
       "a dropped request in a document that played"),
      (.init(kind: .licenseUnanswered, keySystem: wv, waitedMs: 20_000, everUsable: true), .chromium, nil,
       "a document that played (a spare session it never used)"),
      (.init(kind: .licenseUnanswered, keySystem: ck, waitedMs: 20_000, everUsable: false), .chromium, nil, "Clear Key"),
      (.init(kind: .licenseUnanswered, keySystem: fps, waitedMs: 20_000, everUsable: false), .webkit, nil, "WebKit's watcher sends none"),
      (.init(kind: .licenseUnanswered, keySystem: wv, hidden: true, waitedMs: 20_000, everUsable: false), .chromium, nil, "a hidden page's"),
      (.init(kind: .licenseAnswered, keySystem: wv), .chromium, nil, "the license came: no failure"),
    ]
    for (report, engine, frame, why) in rows {
      XCTAssertNil(classify(report, engine, frame: frame), why)
    }
  }

  func testReportsDecode() throws {
    let r = try XCTUnwrap(ProtectedPlaybackReport.decode(#"{"kind":"key-status","keySystem":"com.widevine.alpha","status":"output-restricted","usable":0,"trusted":true}"#))
    XCTAssertEqual(r.kind, .keyStatus)
    XCTAssertEqual(r.usable, 0)
    let unanswered = try XCTUnwrap(ProtectedPlaybackReport.decode(
      #"{"kind":"license-unanswered","keySystem":"com.widevine.alpha","waitedMs":15050,"everUsable":false,"trusted":true}"#))
    XCTAssertEqual(unanswered.kind, .licenseUnanswered)
    XCTAssertEqual(unanswered.waitedMs, 15050)
    XCTAssertNil(ProtectedPlaybackReport.decode(#"{"kind":"no-license"}"#), "an unknown kind (\"no license seen\" never fires)")
    XCTAssertNil(ProtectedPlaybackReport.decode(String(repeating: " ", count: 5000)))
  }

  // MARK: The funnel

  func testWebKitFailureReloadsInChromiumOnceThenBothFailedGoesBackWithReport() {
    var f = ProtectedVideoFunnel()
    f.documentCommitted(page, engine: .webkit)
    XCTAssertEqual(f.failed(in: .webkit, failure: .stall, automaticWebKit: true, hasUnsavedInput: false), .reloadInChromium)
    f.switched(to: .chromium)
    XCTAssertNil(f.documentCommitted(page, engine: .chromium))
    // Both engines failed: back to WebKit, where the visit started, and its document shows the bar with Report.
    XCTAssertEqual(f.failed(in: .chromium, failure: .updateRejected, automaticWebKit: false, hasUnsavedInput: false), .returnTo(.webkit))
    XCTAssertEqual(f.failures, [.webkit: .stall, .chromium: .updateRejected], "what failed where, for the report")
    XCTAssertEqual(f.documentCommitted(page, engine: .webkit), .init(report: true), "the returned document's bar")
    XCTAssertEqual(f.failed(in: .webkit, failure: .mediaError, automaticWebKit: false, hasUnsavedInput: false), .none, "the bar once per attempt")
    f.documentCommitted(URL(string: "https://www.netflix.com/watch/2")!, engine: .webkit)
    XCTAssertEqual(f.failed(in: .webkit, failure: .mediaError, automaticWebKit: true, hasUnsavedInput: false), .showBar(.init(report: true)),
                   "each document its own bar; back where it started: nothing to load again, no loop")
    XCTAssertTrue(f.switchedToChromium, "the visit's switches stay")
  }

  func testChromiumFailureOffersWebKitWhenNotTried() {
    var f = ProtectedVideoFunnel()
    f.documentCommitted(page, engine: .chromium)
    XCTAssertEqual(f.failed(in: .chromium, failure: .mediaError, automaticWebKit: false, hasUnsavedInput: false), .showBar(.init(tryWebKit: true)))
    f.switched(to: .webkit)  // Try in WebKit
    XCTAssertEqual(f.failed(in: .webkit, failure: .mediaError, automaticWebKit: false, hasUnsavedInput: false), .returnTo(.chromium),
                   "both failed: back to Chromium, where the visit started")
    XCTAssertNil(f.documentCommitted(page, engine: .webkit), "a document in another engine than the start: no bar of its own")
  }

  /// The switch off (only the automatic switch: failures are still watched): Dew starts nothing by itself, the bar offers
  /// what would have; both failed undoes the person's own Try, back where the visit started with Report.
  func testAutomaticSwitchOffOffersInstead() {
    var f = ProtectedVideoFunnel()
    f.documentCommitted(page, engine: .chromium)
    XCTAssertEqual(f.failed(in: .chromium, failure: .mediaError, automaticWebKit: false, hasUnsavedInput: false, automatic: false), .showBar(.init(tryWebKit: true)))
    f.switched(to: .webkit)
    XCTAssertEqual(f.failed(in: .webkit, failure: .mediaError, automaticWebKit: false, hasUnsavedInput: false, automatic: false),
                   .returnTo(.chromium), "both failed, off: back to Chromium")
    XCTAssertEqual(f.documentCommitted(page, engine: .chromium), .init(report: true), "with Report there")
    var g = ProtectedVideoFunnel()
    g.documentCommitted(page, engine: .webkit)
    XCTAssertEqual(g.failed(in: .webkit, failure: .mediaError, automaticWebKit: true, hasUnsavedInput: false, automatic: false), .showBar(.init(tryChromium: true)),
                   "a listed WebKit page off: no reload by itself")
  }

  /// Both failed with something typed: it stays, with Report.
  func testBothFailedWithUnsavedInputStaysWithReport() {
    var f = ProtectedVideoFunnel()
    f.documentCommitted(page, engine: .webkit)
    XCTAssertEqual(f.failed(in: .webkit, failure: .mediaError, automaticWebKit: true, hasUnsavedInput: false), .reloadInChromium)
    f.switched(to: .chromium)
    f.documentCommitted(page, engine: .chromium)
    XCTAssertEqual(f.failed(in: .chromium, failure: .mediaError, automaticWebKit: false, hasUnsavedInput: true), .showBar(.init(report: true)))
  }

  func testUnsavedInputHoldsTheSwitch() {
    var f = ProtectedVideoFunnel()
    f.documentCommitted(page, engine: .webkit)
    XCTAssertEqual(f.failed(in: .webkit, failure: .mediaError, automaticWebKit: true, hasUnsavedInput: true), .showBar(.init(tryChromium: true)))
    XCTAssertFalse(f.switchedToChromium)
  }

  func testAnotherSiteIsANewVisit() {
    var f = ProtectedVideoFunnel()
    f.documentCommitted(page, engine: .webkit)
    _ = f.failed(in: .webkit, failure: .mediaError, automaticWebKit: true, hasUnsavedInput: false)
    f.documentCommitted(URL(string: "https://www.netflix.com/browse")!, engine: .chromium)
    XCTAssertTrue(f.switchedToChromium, "the same site: the same visit")
    f.documentCommitted(URL(string: "https://www.disneyplus.com/")!, engine: .webkit)
    XCTAssertFalse(f.switchedToChromium)
    XCTAssertEqual(f.failed(in: .webkit, failure: .mediaError, automaticWebKit: true, hasUnsavedInput: false), .reloadInChromium)
  }

  // MARK: Saved failures

  func testSavedFailuresArePerProfileAndClearedWhenDewUpdates() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: TestDefaults.name("webkit-failures-")))
    let a = WebKitPlaybackFailures(defaults: defaults, build: "1.0(10)")
    a.save(site: "netflix.com", profile: .shared)
    XCTAssertTrue(a.failed(site: "netflix.com", profile: .shared))
    XCTAssertFalse(a.failed(site: "netflix.com", profile: .isolated(id: "W")), "another profile's")
    XCTAssertTrue(WebKitPlaybackFailures(defaults: defaults, build: "1.0(10)").failed(site: "netflix.com", profile: .shared), "kept")
    let updated = WebKitPlaybackFailures(defaults: defaults, build: "1.1(11)")
    XCTAssertFalse(updated.failed(site: "netflix.com", profile: .shared), "an update tries WebKit again")
    XCTAssertNil(defaults.dictionary(forKey: WebKitPlaybackFailures.defaultsKey))
    // Private pages: in memory only.
    let priv = ProfileKind.incognito(id: "p1")
    updated.save(site: "netflix.com", profile: priv)
    XCTAssertTrue(updated.failed(site: "netflix.com", profile: priv))
    XCTAssertFalse(updated.failed(site: "netflix.com", profile: .incognito(id: "p2")))
    XCTAssertNil(defaults.dictionary(forKey: WebKitPlaybackFailures.defaultsKey), "nothing of a private page is written")
    updated.save(site: "disneyplus.com", profile: .shared)
    updated.forget(site: "disneyplus.com", profile: .shared)
    XCTAssertFalse(updated.failed(site: "disneyplus.com", profile: .shared), "a manual choice clears it")
  }
}
