import Observation
import XCTest
@testable import DewCore

private final class WriteCount: @unchecked Sendable { var value = 0 }

/// The pill's fill and Stop / Reload are stored on the page's live state and written only when they change: a page's
/// iframes flipping its load loading <-> loaded (about 20 times a second on Speedometer) tell their readers nothing.
@MainActor
final class TabLoadDisplayTests: XCTestCase {
  func testTheValuesFollowTheLoad() {
    let live = TabLiveState()
    XCTAssertEqual(live.displayedLoadProgress, 0)
    XCTAssertFalse(live.displaysLoading)
    live.setLoadState(.loading(0.3))
    XCTAssertEqual(live.displayedLoadProgress, 0.3)
    XCTAssertTrue(live.displaysLoading)
    live.setLoadState(.loading(0.6))
    XCTAssertEqual(live.displayedLoadProgress, 0.6, "a progress step moves the fill")
    live.mainContentLoadedAt = Date()
    XCTAssertEqual(live.displayedLoadProgress, 1, "main content in: the pill is full")
    XCTAssertFalse(live.displaysLoading, "and Reload is back")
    live.navigationPendingSince = Date()
    XCTAssertEqual(live.displayedLoadProgress, 0.6, "a new navigation on its way: the load shows again")
    XCTAssertTrue(live.displaysLoading)
    live.navigationPendingSince = nil
    live.setLoadState(.loaded(nil))
    XCTAssertEqual(live.displayedLoadProgress, 1)
    XCTAssertFalse(live.displaysLoading)
    live.setLoadState(.notLoaded)
    live.mainContentLoadedAt = nil
    XCTAssertEqual(live.displayedLoadProgress, 0)
    XCTAssertFalse(live.displaysLoading)
  }

  func testIframeLoadsFlippingThePhaseWriteNeitherValue() {
    let live = TabLiveState()
    live.setLoadState(.loading(0.5))
    live.mainContentLoadedAt = Date()
    live.setLoadState(.loaded(nil))
    let count = WriteCount()
    withObservationTracking {
      _ = live.displayedLoadProgress
      _ = live.displaysLoading
    } onChange: { count.value += 1 }
    var phaseWrites = 0
    for i in 0..<40 {
      let before = live.loadPhase
      live.setLoadState(i.isMultiple(of: 2) ? .loading(0.9) : .loaded(nil))
      if live.loadPhase != before { phaseWrites += 1 }
      if count.value > 0 { break }
    }
    XCTAssertEqual(phaseWrites, 40, "the phase itself flipped at each step")
    XCTAssertEqual(count.value, 0, "the fill and Stop / Reload readers were told nothing")
    XCTAssertEqual(live.displayedLoadProgress, 1)
    XCTAssertFalse(live.displaysLoading)
  }

  func testAChangeStillTellsItsReaders() {
    let live = TabLiveState()
    live.setLoadState(.loaded(nil))
    let count = WriteCount()
    withObservationTracking { _ = live.displaysLoading } onChange: { count.value += 1 }
    live.setLoadState(.loading(0.1))
    XCTAssertEqual(count.value, 1, "a load starting shows Stop")
    count.value = 0
    withObservationTracking { _ = live.displayedLoadProgress } onChange: { count.value += 1 }
    live.setLoadState(.loading(0.2))
    XCTAssertEqual(count.value, 1, "a progress step moves the fill")
  }
}
