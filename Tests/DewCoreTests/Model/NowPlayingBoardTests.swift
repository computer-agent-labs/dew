import XCTest
@testable import DewCore

/// Which page a window's player card is for (`NowPlayingBoard`).
final class NowPlayingBoardTests: XCTestCase {
  private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
  private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
  private func playing(_ title: String = "") -> PageMediaSession { PageMediaSession(isPlaying: true, title: title) }
  private func paused(_ title: String = "") -> PageMediaSession { PageMediaSession(isPlaying: false, title: title) }

  /// A page playing out of sight, with its card already up.
  private func boardWithCard(for id: UUID, startedAt: Date? = nil) -> NowPlayingBoard {
    var board = NowPlayingBoard()
    let page = NowPlayingBoard.Page(id: id, session: playing(), startedAt: startedAt ?? t0)
    _ = board.update([page], now: t0)
    XCTAssertEqual(board.update([page], now: at(NowPlayingBoard.showDelay)).card?.id, id)
    return board
  }

  func testAPagePlayingOutOfSightGetsTheCardAfterTheDelay() {
    var board = NowPlayingBoard()
    let id = UUID()
    let page = NowPlayingBoard.Page(id: id, session: playing("Song"), startedAt: t0)
    let first = board.update([page], now: t0)
    XCTAssertNil(first.card, "a quick hop through pages shows no card")
    XCTAssertEqual(first.next, at(NowPlayingBoard.showDelay))
    XCTAssertNil(board.update([page], now: at(0.2)).card)
    let shown = board.update([page], now: at(NowPlayingBoard.showDelay))
    XCTAssertEqual(shown.card, NowPlayingBoard.Card(id: id, session: playing("Song")))
    XCTAssertNil(shown.next)
  }

  func testThePageOnScreenHasNoCardAndLeavingItPlayingBringsOne() {
    var board = NowPlayingBoard()
    let id = UUID()
    var page = NowPlayingBoard.Page(id: id, session: playing(), startedAt: t0, isShownHere: true)
    XCTAssertNil(board.update([page], now: at(10)).card)
    XCTAssertNil(board.update([page], now: at(20)).next, "nothing to wait for while it's on screen")
    page.isShownHere = false
    XCTAssertNil(board.update([page], now: at(30)).card)
    XCTAssertEqual(board.update([page], now: at(30.4)).card?.id, id)
    // Back on the page: the card goes at once.
    page.isShownHere = true
    XCTAssertNil(board.update([page], now: at(40)).card)
  }

  func testAPagePausedBeforeItWasLeftGetsNoCard() {
    var board = NowPlayingBoard()
    let page = NowPlayingBoard.Page(id: UUID(), session: paused(), startedAt: t0, pausedAt: at(5))
    XCTAssertNil(board.update([page], now: at(6)).card)
    XCTAssertNil(board.update([page], now: at(60)).card)
    XCTAssertTrue(board.trackedIDs.isEmpty)
  }

  func testTheCardStaysThroughAPauseForItsLifeOnly() {
    let id = UUID()
    var board = boardWithCard(for: id)
    let page = NowPlayingBoard.Page(id: id, session: paused(), startedAt: t0, pausedAt: at(10))
    let kept = board.update([page], now: at(11))
    XCTAssertEqual(kept.card?.session.isPlaying, false)
    XCTAssertEqual(kept.next, at(10 + NowPlayingBoard.pausedLife))
    XCTAssertNotNil(board.update([page], now: at(10 + NowPlayingBoard.pausedLife - 1)).card)
    XCTAssertNil(board.update([page], now: at(10 + NowPlayingBoard.pausedLife)).card)
    XCTAssertTrue(board.trackedIDs.isEmpty)
  }

  func testPlayedAgainFromTheCardItKeepsIt() {
    let id = UUID()
    var board = boardWithCard(for: id)
    _ = board.update([NowPlayingBoard.Page(id: id, session: paused(), startedAt: t0, pausedAt: at(10))], now: at(10))
    let again = board.update([NowPlayingBoard.Page(id: id, session: playing(), startedAt: at(20))], now: at(20))
    XCTAssertEqual(again.card?.session.isPlaying, true, "no delay again: the card never left")
  }

  func testBetweenTwoTracksTheCardStays() {
    let id = UUID()
    var board = boardWithCard(for: id)
    // The track ended: no session for a moment.
    let gap = board.update([NowPlayingBoard.Page(id: id, session: nil)], now: at(100))
    XCTAssertEqual(gap.card?.id, id)
    XCTAssertEqual(gap.card?.session.isPlaying, false, "nothing plays in the gap: the card shows it paused")
    XCTAssertEqual(gap.next, at(100 + NowPlayingBoard.endGrace))
    // The next one starts within the grace: still the card, with the new title.
    let next = board.update([NowPlayingBoard.Page(id: id, session: playing("Next"), startedAt: at(101))], now: at(101))
    XCTAssertEqual(next.card?.session.title, "Next")
  }

  func testTheCardGoesOnceTheSessionStaysGone() {
    let id = UUID()
    var board = boardWithCard(for: id)
    let page = NowPlayingBoard.Page(id: id, session: nil)
    XCTAssertNotNil(board.update([page], now: at(100)).card)
    XCTAssertNil(board.update([page], now: at(100 + NowPlayingBoard.endGrace)).card)
    XCTAssertTrue(board.trackedIDs.isEmpty)
  }

  func testAClosedPagesCardGoesAtOnce() {
    var board = boardWithCard(for: UUID())
    XCTAssertNil(board.update([], now: at(1)).card)
    XCTAssertTrue(board.trackedIDs.isEmpty)
  }

  func testThePageThatStartedLastHasTheCardAndTheOtherComesBackAfterIt() {
    let first = UUID(), second = UUID()
    var board = NowPlayingBoard()
    let a = NowPlayingBoard.Page(id: first, session: playing("A"), startedAt: t0)
    let b = NowPlayingBoard.Page(id: second, session: playing("B"), startedAt: at(5))
    _ = board.update([a, b], now: at(5))
    XCTAssertEqual(board.update([a, b], now: at(6)).card?.id, second)
    // Paused, the later one keeps the card: it doesn't jump to the other under the pointer.
    let bPaused = NowPlayingBoard.Page(id: second, session: paused("B"), startedAt: at(5), pausedAt: at(7))
    XCTAssertEqual(board.update([a, bPaused], now: at(7)).card?.id, second)
    // Its page closed: the first one's card.
    XCTAssertEqual(board.update([a], now: at(8)).card?.id, first)
  }

  func testAHiddenCardStaysHiddenUntilThePageSaysOtherwise() {
    let id = UUID()
    var board = boardWithCard(for: id)
    var page = NowPlayingBoard.Page(id: id, session: playing(), startedAt: t0, isDismissed: true)
    XCTAssertNil(board.update([page], now: at(1)).card)
    // A new track alone doesn't bring it back.
    page.session = playing("Another")
    XCTAssertNil(board.update([page], now: at(200)).card)
    page.isDismissed = false
    XCTAssertEqual(board.update([page], now: at(201)).card?.id, id, "played again: at once, it was never left")
  }

  func testAHiddenCardLeavesThePlaceToAnotherPage() {
    let first = UUID(), second = UUID()
    var board = NowPlayingBoard()
    let a = NowPlayingBoard.Page(id: first, session: playing(), startedAt: t0)
    var b = NowPlayingBoard.Page(id: second, session: playing(), startedAt: at(5))
    _ = board.update([a, b], now: at(5))
    XCTAssertEqual(board.update([a, b], now: at(6)).card?.id, second)
    b.isDismissed = true
    XCTAssertEqual(board.update([a, b], now: at(7)).card?.id, first)
  }

  func testAPageNotAllowedInThisWindowNeverHasACard() {
    var board = NowPlayingBoard()
    let page = NowPlayingBoard.Page(id: UUID(), session: playing(), startedAt: t0, isAllowedHere: false)
    _ = board.update([page], now: t0)
    XCTAssertNil(board.update([page], now: at(10)).card)
    XCTAssertTrue(board.trackedIDs.isEmpty)
  }
}
