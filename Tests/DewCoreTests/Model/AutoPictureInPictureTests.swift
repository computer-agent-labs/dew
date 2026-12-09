import XCTest
@testable import DewCore

/// When a page's video floats by itself, and when it comes back (`AutoPictureInPicture`).
final class AutoPictureInPictureTests: XCTestCase {
  private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
  private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
  private let delay = AutoPictureInPicture.delay

  /// A page playing a video with sound, heard.
  private func video(_ id: UUID, startedAt: Date? = nil) -> AutoPictureInPicture.Page {
    AutoPictureInPicture.Page(id: id, isPlaying: true, hasVideo: true, startedAt: startedAt)
  }

  /// `id` on screen, then left for `other` at t0.
  private func left(_ id: UUID, for other: UUID = UUID()) -> AutoPictureInPicture {
    var auto = AutoPictureInPicture()
    XCTAssertEqual(auto.update(onScreen: [id], left: [], at: at(-10)), [])
    XCTAssertEqual(auto.update(onScreen: [other], left: [id], at: t0), [])
    return auto
  }

  func testALeftVideoFloatsAfterTheDelayAndComingBackClosesIt() {
    let id = UUID(), other = UUID()
    var auto = left(id, for: other)
    XCTAssertEqual(auto.nextDue, at(delay))
    XCTAssertEqual(auto.takeDue(at: at(delay / 2), enabled: true, anyPictureInPicture: false) { _ in self.video(id) }, [],
                   "not before the delay")
    XCTAssertEqual(auto.takeDue(at: at(delay), enabled: true, anyPictureInPicture: false) { _ in self.video(id) }, [.enter(id)])
    XCTAssertNil(auto.nextDue)
    XCTAssertEqual(auto.answered(id, entered: true), [])
    XCTAssertEqual(auto.opened, [id])
    XCTAssertEqual(auto.update(onScreen: [id], left: [other], at: at(5)), [.exit(id)], "back on screen: Dew's window closes")
    XCTAssertEqual(auto.opened, [])
  }

  func testAQuickHopFloatsNothing() {
    let id = UUID(), other = UUID()
    var auto = left(id, for: other)
    XCTAssertEqual(auto.update(onScreen: [id], left: [], at: at(0.2)), [], "back within the delay")
    XCTAssertNil(auto.nextDue)
    XCTAssertEqual(auto.takeDue(at: at(1), enabled: true, anyPictureInPicture: false) { _ in self.video(id) }, [])
  }

  /// Going off screen in a way that doesn't count (the page or its window closing, a mini-window ending, quit).
  func testOnlyALeaveThatCountsFloats() {
    let id = UUID()
    var auto = AutoPictureInPicture()
    _ = auto.update(onScreen: [id], left: [], at: t0)
    _ = auto.update(onScreen: [], left: [], at: at(1))
    XCTAssertNil(auto.nextDue)
    XCTAssertEqual(auto.takeDue(at: at(5), enabled: true, anyPictureInPicture: false) { _ in self.video(id) }, [])
  }

  /// Only a video playing with sound, in a page that may float.
  func testWhichPagesQualify() {
    let id = UUID()
    let cases: [(String, (inout AutoPictureInPicture.Page) -> Void, Bool)] = [
      ("a video playing with sound", { _ in }, true),
      ("paused", { $0.isPlaying = false }, false),
      ("sound with no video (music)", { $0.hasVideo = false }, false),
      ("muted in Dew", { $0.isMuted = true }, false),
      ("private or an agent's", { $0.isExcluded = true }, false),
      ("a call (camera or microphone)", { $0.usesCameraOrMicrophone = true }, false),
      ("in full screen", { $0.isFullscreen = true }, false),
      ("already in Picture in Picture", { $0.isInPictureInPicture = true }, false),
    ]
    for (name, change, floats) in cases {
      var page = video(id)
      change(&page)
      var auto = left(id)
      let actions = auto.takeDue(at: at(delay), enabled: true, anyPictureInPicture: false) { _ in page }
      XCTAssertEqual(actions, floats ? [.enter(id)] : [], name)
    }
    var gone = left(id)
    XCTAssertEqual(gone.takeDue(at: at(delay), enabled: true, anyPictureInPicture: false) { _ in nil }, [], "the page went away")
  }

  func testTheSettingOffFloatsNothing() {
    let id = UUID()
    var auto = left(id)
    XCTAssertEqual(auto.takeDue(at: at(delay), enabled: false, anyPictureInPicture: false) { _ in self.video(id) }, [])
    XCTAssertNil(auto.nextDue, "dropped, not kept for later")
  }

  /// One already floating stays, whoever opened it: leaving another video floats nothing.
  func testAnOpenPictureInPictureIsKept() {
    let id = UUID()
    var auto = left(id)
    XCTAssertEqual(auto.takeDue(at: at(delay), enabled: true, anyPictureInPicture: true) { _ in self.video(id) }, [])
    // Nor while Dew still waits for another page's answer.
    let first = UUID(), second = UUID()
    var both = AutoPictureInPicture()
    _ = both.update(onScreen: [first], left: [], at: at(-10))
    _ = both.update(onScreen: [second], left: [first], at: t0)
    XCTAssertEqual(both.takeDue(at: at(delay), enabled: true, anyPictureInPicture: false) { self.video($0) }, [.enter(first)])
    _ = both.update(onScreen: [], left: [second], at: at(1))
    XCTAssertEqual(both.takeDue(at: at(1 + delay), enabled: true, anyPictureInPicture: false) { self.video($0) }, [])
  }

  /// A workspace with a video on each side: the one started last floats, alone.
  func testOfSeveralLeftTogetherTheLastStartedFloats() {
    let a = UUID(), b = UUID()
    var auto = AutoPictureInPicture()
    _ = auto.update(onScreen: [a, b], left: [], at: at(-10))
    _ = auto.update(onScreen: [], left: [a, b], at: t0)
    let pages = [a: video(a, startedAt: at(-8)), b: video(b, startedAt: at(-3))]
    XCTAssertEqual(auto.takeDue(at: at(delay), enabled: true, anyPictureInPicture: false) { pages[$0] }, [.enter(b)])
  }

  /// What the person opened is theirs: coming back never closes it, and nor does one Dew asked for that didn't open.
  func testComingBackClosesOnlyWhatDewOpened() {
    let id = UUID(), other = UUID()
    var auto = left(id, for: other)
    _ = auto.takeDue(at: at(delay), enabled: true, anyPictureInPicture: false) { _ in self.video(id) }
    XCTAssertEqual(auto.answered(id, entered: false), [], "nothing floated")
    XCTAssertEqual(auto.update(onScreen: [id], left: [other], at: at(2)), [])

    var closed = left(id, for: other)
    _ = closed.takeDue(at: at(delay), enabled: true, anyPictureInPicture: false) { _ in self.video(id) }
    _ = closed.answered(id, entered: true)
    closed.ended(id)  // its window's ✕, then the person's own from the player card
    XCTAssertEqual(closed.update(onScreen: [id], left: [other], at: at(5)), [], "theirs now")
  }

  /// Back on screen before the page answered: what opens closes at once.
  func testBackBeforeTheAnswerClosesAtOnce() {
    let id = UUID(), other = UUID()
    var auto = left(id, for: other)
    _ = auto.takeDue(at: at(delay), enabled: true, anyPictureInPicture: false) { _ in self.video(id) }
    XCTAssertEqual(auto.update(onScreen: [id], left: [other], at: at(0.5)), [])
    XCTAssertEqual(auto.answered(id, entered: true), [.exit(id)])
    XCTAssertEqual(auto.opened, [])
  }
}
