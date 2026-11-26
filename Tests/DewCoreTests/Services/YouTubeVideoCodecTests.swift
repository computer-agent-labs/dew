import JavaScriptCore
import VideoToolbox
import XCTest
@testable import DewCore

/// The "Hardware video on YouTube" script (`YouTubeVideoCodec`), run in JavaScriptCore over stand-ins for the browser's
/// media APIs that say yes to everything.
@MainActor
final class YouTubeVideoCodecTests: XCTestCase {
  private func context() -> JSContext {
    let js = JSContext()!
    js.evaluateScript("""
      var window = this, calls = [];
      function MediaSource() {}
      MediaSource.isTypeSupported = function (t) { calls.push(t); return true; };
      function HTMLMediaElement() {}
      HTMLMediaElement.prototype.canPlayType = function (t) { calls.push(t); return 'probably'; };
      var navigator = { mediaCapabilities: { decodingInfo: function (c) { calls.push(c.video.contentType); return Promise.resolve({ supported: true, smooth: true, powerEfficient: true }); } } };
      """)
    js.evaluateScript(YouTubeVideoCodec.source)
    return js
  }

  func testAV1IsUnsupportedAndEveryOtherTypeGetsTheBrowsersAnswer() {
    let js = context()
    let av1 = ["video/webm; codecs=\"av01.0.05M.08\"", "video/mp4; codecs=\"av01.0.08M.08\"", "video/mp4; codecs=av01.0.12M.10.0.110.09"]
    let others = ["video/webm; codecs=\"vp9\"", "video/webm; codecs=\"vp09.00.51.08\"", "video/mp4; codecs=\"avc1.640028\"",
                  "audio/webm; codecs=\"opus\"", "audio/mp4; codecs=\"mp4a.40.2\""]
    for type in av1 {
      XCTAssertEqual(js.evaluateScript("MediaSource.isTypeSupported('\(type)')").toBool(), false, type)
      XCTAssertEqual(js.evaluateScript("new HTMLMediaElement().canPlayType('\(type)')").toString(), "", type)
    }
    for type in others {
      XCTAssertEqual(js.evaluateScript("MediaSource.isTypeSupported('\(type)')").toBool(), true, type)
      XCTAssertEqual(js.evaluateScript("new HTMLMediaElement().canPlayType('\(type)')").toString(), "probably", type)
    }
    XCTAssertEqual(js.evaluateScript("calls.length").toInt32(), Int32(others.count * 2), "AV1 questions never reach the browser")
  }

  func testMediaCapabilitiesSayNoToAV1Only() {
    let js = context()
    js.evaluateScript("""
      var results = {};
      navigator.mediaCapabilities.decodingInfo({ type: 'media-source', video: { contentType: 'video/webm; codecs="av01.0.05M.08"' } }).then(function (r) { results.av1 = r.supported; });
      navigator.mediaCapabilities.decodingInfo({ type: 'media-source', video: { contentType: 'video/webm; codecs="vp9"' } }).then(function (r) { results.vp9 = r.supported; });
      """)
    XCTAssertEqual(js.evaluateScript("results.av1").toBool(), false)
    XCTAssertEqual(js.evaluateScript("results.vp9").toBool(), true)
  }

  func testRunningTwiceWrapsOnce() {
    let js = context()
    js.evaluateScript(YouTubeVideoCodec.source)
    js.evaluateScript("MediaSource.isTypeSupported('video/webm; codecs=\"vp9\"')")
    XCTAssertEqual(js.evaluateScript("calls.length").toInt32(), 1)
  }

  func testOnlyYouTubeOnlyWhenTurnedOnOnlyWithoutAV1Hardware() {
    XCTAssertTrue(YouTubeVideoCodec.applies(preferenceOn: true, hardwareDecodesAV1: false))
    XCTAssertFalse(YouTubeVideoCodec.applies(preferenceOn: false, hardwareDecodesAV1: false), "turned off")
    XCTAssertFalse(YouTubeVideoCodec.applies(preferenceOn: true, hardwareDecodesAV1: true), "an M3 or later plays AV1 in hardware")
    let script = YouTubeVideoCodec.userScript
    XCTAssertEqual(script.injectionTime, .documentStart)
    XCTAssertTrue(script.allFrames, "embedded players too")
    XCTAssertTrue(script.matches.allSatisfy { $0.contains("youtube") }, "YouTube only")
    XCTAssertTrue(Preferences(defaults: UserDefaults(suiteName: "yt-\(UUID())")!).preferHardwareVideoOnYouTube, "on by default")
  }

  func testProbeCacheHandlesUncachedSeededStaleAndHardwareKeyChanges() {
    let suite = "yt-probe-\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

    // 1. Uncached launch: cachedValue is nil (caller stays conservative); warm resolves asynchronously and writes disk cache.
    let exp1 = expectation(description: "probe1")
    let p1 = YouTubeVideoCodec.AV1Probe(suiteName: suite, hardwareKeyProvider: { "Mac15,6|26.0" }, probe: { true })
    XCTAssertNil(p1.cachedValue, "no cached value on first launch")
    let immediate1 = p1.warm { supported in
      XCTAssertTrue(supported)
      exp1.fulfill()
    }
    XCTAssertNil(immediate1)
    wait(for: [exp1], timeout: 5)
    XCTAssertEqual(p1.cachedValue, true)

    // 2. Subsequent launch on same hardware/OS: seeded value is available immediately, AND warm still probes live to catch stale values.
    let exp2 = expectation(description: "probe2")
    let p2 = YouTubeVideoCodec.AV1Probe(suiteName: suite, hardwareKeyProvider: { "Mac15,6|26.0" }, probe: { false })
    XCTAssertEqual(p2.cachedValue, true, "seeded from previous launch without blocking")
    let immediate2 = p2.warm { supported in
      XCTAssertFalse(supported, "live probe overrides stale cached seed")
      exp2.fulfill()
    }
    XCTAssertEqual(immediate2, true)
    wait(for: [exp2], timeout: 5)
    XCTAssertEqual(p2.cachedValue, false, "live probe result replaces stale seed")

    // 3. Hardware or OS change invalidates the disk cache key.
    let p3 = YouTubeVideoCodec.AV1Probe(suiteName: suite, hardwareKeyProvider: { "Mac16,1|27.0" }, probe: { true })
    XCTAssertNil(p3.cachedValue, "different hardware/OS ignores previous cache entry")
    XCTAssertTrue(p3.resolvedValue)
    XCTAssertEqual(p3.cachedValue, true)
  }

  func testDynamicVideoToolboxProbeMatchesDirectAPI() {
    XCTAssertEqual(YouTubeVideoCodec.probeHardwareAV1Decode(), VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1))
  }
}
