import XCTest
@testable import DewCore

/// A WebKit page's media session from its documents' reports, chosen as a Chromium page's: the playing one (the latest
/// to start), else the one that played last; a frame's video never offers Picture in Picture; a document's `null` ends
/// its session; a new main document ends them all.
final class WebKitMediaSessionsTests: XCTestCase {
  private func report(_ doc: String, playing: Bool, title: String = "", video: Bool = false) -> String {
    #"{"d":"\#(doc)","s":{"p":\#(playing ? 1 : 0),"t":"\#(title)","a":"","c":\#(video ? 1 : 0)}}"#
  }

  func testThePlayingSessionIsThePagesLatestToStartElseTheOneThatPlayedLast() {
    var sessions = WebKitMediaSessions()
    XCTAssertTrue(sessions.apply(report("main", playing: true, title: "Song"), isMainFrame: true))
    XCTAssertTrue(sessions.apply(report("frame", playing: true, title: "Clip"), isMainFrame: false))
    XCTAssertEqual(sessions.current?.document, "frame", "the latest to start")
    sessions.apply(report("frame", playing: false, title: "Clip"), isMainFrame: false)
    XCTAssertEqual(sessions.current?.document, "main", "the playing one before a paused one")
    sessions.apply(report("main", playing: false, title: "Song"), isMainFrame: true)
    XCTAssertEqual(sessions.current?.document, "frame", "none plays: the one that played last")
    XCTAssertEqual(sessions.current?.session, PageMediaSession(isPlaying: false, title: "Clip"))
  }

  func testOnlyTheMainFramesVideoOffersPictureInPicture() {
    var sessions = WebKitMediaSessions()
    sessions.apply(report("frame", playing: true, video: true), isMainFrame: false)
    XCTAssertEqual(sessions.current?.session.hasVideo, false)
    sessions.apply(report("main", playing: true, video: true), isMainFrame: true)
    XCTAssertEqual(sessions.current?.session.hasVideo, true)
    XCTAssertEqual(sessions.current?.session.canGoNext, false, "the page's handlers aren't seen: no next or previous")
  }

  func testADocumentsNullEndsItsSessionAndANewMainDocumentEndsThemAll() {
    var sessions = WebKitMediaSessions()
    sessions.apply(report("a", playing: true), isMainFrame: true)
    sessions.apply(report("b", playing: false), isMainFrame: false)
    XCTAssertTrue(sessions.apply(#"{"d":"a","s":null}"#, isMainFrame: true))
    XCTAssertEqual(sessions.current?.document, "b")
    XCTAssertFalse(sessions.apply(#"{"d":"a","s":null}"#, isMainFrame: true), "already over: nothing changed")
    sessions.reset()
    XCTAssertNil(sessions.current)
  }

  func testTheSameReportAgainOrOneThatIsNoReportChangesNothing() {
    var sessions = WebKitMediaSessions()
    XCTAssertTrue(sessions.apply(report("a", playing: true), isMainFrame: true))
    XCTAssertFalse(sessions.apply(report("a", playing: true), isMainFrame: true))
    XCTAssertFalse(sessions.apply("not json", isMainFrame: true))
    XCTAssertFalse(sessions.apply(#"{"s":null}"#, isMainFrame: true))
  }
}
