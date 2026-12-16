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
    XCTAssertEqual(auto.opened, [id: .page])
    XCTAssertEqual(auto.update(onScreen: [id], left: [other], at: at(5)), [.exit(id)], "back on screen: Dew's window closes")
    XCTAssertEqual(auto.opened, [:])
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
    XCTAssertEqual(auto.opened, [:])
  }

  // MARK: Out of sight (another app in front, the window covered or on another desktop)

  /// A page shown in a window that can be seen, with Dew in front.
  private func shown(_ id: UUID) -> AutoPictureInPicture {
    var auto = AutoPictureInPicture()
    XCTAssertEqual(auto.update(seen: [id], back: [id], left: [:], at: at(-10)), [])
    return auto
  }

  func testAVideoOutOfSightFloatsAfterHalfASecondAndOnlyComingBackToDewClosesIt() {
    let id = UUID()
    var auto = shown(id)
    // Another app in front, covering the video.
    XCTAssertEqual(auto.update(seen: [], back: [], left: [id: .sight], at: t0), [])
    XCTAssertEqual(auto.nextDue, at(AutoPictureInPicture.sightDelay))
    // Its float is coming (the player card comes with it); not one that couldn't float then.
    XCTAssertEqual(auto.floatsComing(anyPictureInPicture: false) { _ in self.video(id) }, [id])
    XCTAssertEqual(auto.floatsComing(anyPictureInPicture: true) { _ in self.video(id) }, [], "another already floats")
    var muted = video(id)
    muted.isMuted = true
    XCTAssertEqual(auto.floatsComing(anyPictureInPicture: false) { _ in muted }, [], "a muted page floats nothing")
    XCTAssertEqual(auto.takeDue(at: at(0.3), enabled: true, anyPictureInPicture: false) { _ in self.video(id) }, [])
    XCTAssertEqual(auto.takeDue(at: at(AutoPictureInPicture.sightDelay), enabled: true, anyPictureInPicture: false) { _ in self.video(id) },
                   [.enter(id)])
    XCTAssertEqual(auto.floatsComing(anyPictureInPicture: true) { _ in self.video(id) }, [id], "asked: its own float opening")
    XCTAssertEqual(auto.answered(id, entered: true), [])
    XCTAssertEqual(auto.opened, [id: .sight])
    XCTAssertEqual(auto.floatsComing(anyPictureInPicture: true) { _ in self.video(id) }, [], "floating: no longer coming")
    // The other app's window moves off: in sight again, but the person is still in the other app.
    XCTAssertEqual(auto.update(seen: [id], back: [], left: [:], at: at(3)), [], "it floats on")
    XCTAssertEqual(auto.update(seen: [id], back: [id], left: [:], at: at(5)), [.exit(id)], "back in Dew: it closes")
  }

  func testAGlanceAwayFloatsNothing() {
    let id = UUID()
    var auto = shown(id)
    _ = auto.update(seen: [], back: [], left: [id: .sight], at: t0)
    XCTAssertEqual(auto.update(seen: [id], back: [id], left: [:], at: at(0.3)), [], "⌘-Tab and straight back")
    XCTAssertNil(auto.nextDue)
    XCTAssertEqual(auto.floatsComing(anyPictureInPicture: false) { _ in self.video(id) }, [], "in sight again: no float coming")
    // The same counted from the switch: its windows found over the video a moment after it, and back before the
    // half-second.
    var switched = shown(id)
    _ = switched.update(seen: [], back: [], left: [id: .sight], at: at(0.2), away: t0)
    XCTAssertEqual(switched.update(seen: [id], back: [id], left: [:], at: at(0.45)), [])
    XCTAssertNil(switched.nextDue)
    XCTAssertEqual(switched.takeDue(at: at(0.5), enabled: true, anyPictureInPicture: false) { _ in self.video(id) }, [])
  }

  /// Out of sight after a switch to another app: due `sightDelay` after the switch, however late its windows are found
  /// over the video within that half-second; found later than that, or with Dew still in front, from when it was found.
  func testOutOfSightAfterASwitchCountsFromTheSwitch() {
    let id = UUID()
    var auto = shown(id)
    XCTAssertEqual(auto.update(seen: [], back: [], left: [id: .sight], at: at(0.35), away: t0), [])
    XCTAssertEqual(auto.nextDue, at(AutoPictureInPicture.sightDelay))
    XCTAssertEqual(auto.takeDue(at: at(AutoPictureInPicture.sightDelay), enabled: true, anyPictureInPicture: false) { _ in self.video(id) },
                   [.enter(id)])
    for (found, away, due) in [(0.45, Optional(t0), 0.5), (0.75, Optional(t0), 1.25), (0.7, nil, 1.2), (0.4, Optional(at(0.6)), 0.9)] {
      var auto = shown(id)
      _ = auto.update(seen: [], back: [], left: [id: .sight], at: at(found), away: away)
      XCTAssertEqual(auto.nextDue?.timeIntervalSince(t0) ?? -1, due, accuracy: 0.001, "found at \(found)")
    }
  }

  /// Back with Dew before the page answered: what opens closes at once.
  func testBackWithDewBeforeTheAnswerClosesAtOnce() {
    let id = UUID()
    var auto = shown(id)
    _ = auto.update(seen: [], back: [], left: [id: .sight], at: t0)
    _ = auto.takeDue(at: at(AutoPictureInPicture.sightDelay), enabled: true, anyPictureInPicture: false) { _ in self.video(id) }
    _ = auto.update(seen: [id], back: [id], left: [:], at: at(1.2))
    XCTAssertEqual(auto.answered(id, entered: true), [.exit(id)])
    XCTAssertEqual(auto.opened, [:])
  }

  // MARK: A float the person closes holds the page back

  /// `id` floated out of sight, then the person closed its float by its own minimize or close, at `address`.
  private func closedByPerson(_ id: UUID, at address: String) -> AutoPictureInPicture {
    var auto = shown(id)
    _ = auto.update(seen: [], back: [], left: [id: .sight], at: t0)
    XCTAssertEqual(auto.takeDue(at: at(1), enabled: true, anyPictureInPicture: false) { _ in self.video(id, at: address) },
                   [.enter(id)])
    XCTAssertEqual(auto.answered(id, entered: true), [])
    auto.closedByPerson(id, address: AutoPictureInPicture.address(of: URL(string: address)))
    auto.ended(id)
    return auto
  }

  /// A video playing at `address`, as the app reads a page's address.
  private func video(_ id: UUID, at address: String) -> AutoPictureInPicture.Page {
    var page = video(id)
    page.address = AutoPictureInPicture.address(of: URL(string: address))
    return page
  }

  /// Floats now: `id` out of sight again, its float due.
  private func floatsAgain(_ auto: inout AutoPictureInPicture, _ id: UUID, at address: String, from start: TimeInterval) -> [AutoPictureInPicture.Action] {
    _ = auto.update(seen: [], back: [], left: [id: .sight], at: at(start))
    return auto.takeDue(at: at(start + AutoPictureInPicture.sightDelay), enabled: true, anyPictureInPicture: false) { _ in
      self.video(id, at: address)
    }
  }

  func testAFloatThePersonClosedDoesntFloatAgainUntilTheyComeBackToThePage() {
    let id = UUID(), address = "https://video.test/watch"
    var auto = closedByPerson(id, at: address)
    // The other app's window moves off and back over the video, the person still in that app.
    _ = auto.update(seen: [id], back: [], left: [:], at: at(3))
    _ = auto.update(seen: [], back: [], left: [id: .sight], at: at(4))
    XCTAssertEqual(auto.floatsComing(anyPictureInPicture: false) { _ in self.video(id, at: address) }, [],
                   "held back: no float coming, so no player card for it")
    XCTAssertEqual(auto.takeDue(at: at(5), enabled: true, anyPictureInPicture: false) { _ in self.video(id, at: address) }, [],
                   "held back: it doesn't float on its own")
    // The person comes back to the page in Dew, then leaves it: it floats as usual.
    _ = auto.update(seen: [id], back: [id], left: [:], at: at(6))
    XCTAssertEqual(floatsAgain(&auto, id, at: address, from: 7), [.enter(id)], "back with it once: the hold ended")
  }

  func testTheHoldEndsWhenThePageGoesToAnotherAddress() {
    let id = UUID(), address = "https://video.test/watch?v=1"
    var auto = closedByPerson(id, at: address)
    _ = auto.update(seen: [id], back: [], left: [:], at: at(3))
    XCTAssertEqual(floatsAgain(&auto, id, at: "https://video.test/watch?v=1#t=30", from: 4), [],
                   "a jump within the page is the same address")
    _ = auto.update(seen: [id], back: [], left: [:], at: at(6))
    XCTAssertEqual(floatsAgain(&auto, id, at: "https://video.test/watch?v=2", from: 7), [.enter(id)], "another address")
  }

  /// Closed while the person is with the page (their own float, Dew in front): held until they leave and come back.
  func testAFloatClosedWithThePageInSightHoldsItUntilTheyLeaveAndComeBack() {
    let id = UUID(), address = "https://video.test/watch"
    var auto = shown(id)
    auto.closedByPerson(id, address: AutoPictureInPicture.address(of: URL(string: address)))
    _ = auto.update(seen: [id], back: [id], left: [:], at: at(1))
    XCTAssertEqual(floatsAgain(&auto, id, at: address, from: 2), [], "still the same visit: held back")
    _ = auto.update(seen: [id], back: [id], left: [:], at: at(5))
    XCTAssertEqual(floatsAgain(&auto, id, at: address, from: 6), [.enter(id)], "left and came back: the hold ended")
  }

  func testCoveredFraction() {
    let video = CGRect(x: 0, y: 0, width: 100, height: 100)
    let cases: [(String, [CGRect], Double)] = [
      ("nothing over it", [], 0),
      ("a window clear of it", [CGRect(x: 200, y: 0, width: 50, height: 50)], 0),
      ("a small window over a corner", [CGRect(x: 80, y: 80, width: 100, height: 100)], 0.04),
      ("a large window over all of it", [CGRect(x: -50, y: -50, width: 400, height: 400)], 1),
      ("two windows side by side", [CGRect(x: 0, y: 0, width: 50, height: 100), CGRect(x: 50, y: 0, width: 50, height: 100)], 1),
      ("two overlapping windows count their overlap once",
       [CGRect(x: 0, y: 0, width: 60, height: 100), CGRect(x: 40, y: 0, width: 60, height: 100)], 1),
      ("a band across it (a launcher's bar)", [CGRect(x: -100, y: 40, width: 400, height: 20)], 0.2),
    ]
    for (name, covers, share) in cases {
      XCTAssertEqual(AutoPictureInPicture.coveredFraction(of: video, by: covers), share, accuracy: 0.0001, name)
    }
  }
}

/// v1's tests: every page on screen is in sight and the person is with it; every leave is in Dew.
private extension AutoPictureInPicture {
  mutating func update(onScreen: Set<UUID>, left: Set<UUID>, at date: Date) -> [Action] {
    update(seen: onScreen, back: onScreen, left: Dictionary(uniqueKeysWithValues: left.map { ($0, Leave.page) }), at: date)
  }
}
