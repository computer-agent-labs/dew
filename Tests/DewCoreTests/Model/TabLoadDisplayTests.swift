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
    XCTAssertNil(live.loadError)
    XCTAssertTrue(live.isNotLoaded)
    XCTAssertFalse(live.hasCompletedLoad)
    XCTAssertFalse(live.isInitialLoadActive)
    live.loadState = .loading(0.3)
    XCTAssertEqual(live.displayedLoadProgress, 0.3)
    XCTAssertTrue(live.displaysLoading)
    XCTAssertFalse(live.isNotLoaded)
    XCTAssertFalse(live.hasCompletedLoad)
    XCTAssertTrue(live.isInitialLoadActive)
    live.loadState = .loading(0.6)
    XCTAssertEqual(live.displayedLoadProgress, 0.6, "a progress step moves the fill")
    live.mainContentLoadedAt = Date()
    XCTAssertEqual(live.displayedLoadProgress, 1, "main content in: the pill is full")
    XCTAssertFalse(live.displaysLoading, "and Reload is back")
    XCTAssertTrue(live.isInitialLoadActive, "initial load stays active past DOMContentLoaded until first full load")
    live.navigationPendingSince = Date()
    XCTAssertEqual(live.displayedLoadProgress, 0.6, "a new navigation on its way: the load shows again")
    XCTAssertTrue(live.displaysLoading)
    XCTAssertTrue(live.isInitialLoadActive)
    live.navigationPendingSince = nil
    live.loadState = .loaded(nil)
    XCTAssertEqual(live.displayedLoadProgress, 1)
    XCTAssertFalse(live.displaysLoading)
    XCTAssertNil(live.loadError)
    XCTAssertTrue(live.hasCompletedLoad)
    XCTAssertFalse(live.isInitialLoadActive)
    live.documentGeneration += 1
    XCTAssertFalse(live.hasCompletedLoad, "a new document resets completion")
    XCTAssertTrue(live.isInitialLoadActive)
    let err = LoadError(code: -105, description: "ERR_NAME_NOT_RESOLVED", failedURL: nil)
    live.loadState = .loaded(err)
    XCTAssertEqual(live.loadError, err)
    XCTAssertFalse(live.isInitialLoadActive)
    live.loadState = .notLoaded
    live.mainContentLoadedAt = nil
    XCTAssertEqual(live.displayedLoadProgress, 0)
    XCTAssertFalse(live.displaysLoading)
    XCTAssertNil(live.loadError)
    XCTAssertTrue(live.isNotLoaded)
    XCTAssertFalse(live.hasCompletedLoad)
    XCTAssertFalse(live.isInitialLoadActive)
  }

  func testIframeLoadsFlippingThePhaseWriteNeitherValue() {
    let live = TabLiveState()
    live.loadState = .loading(0.5)
    live.mainContentLoadedAt = Date()
    live.loadState = .loaded(nil)
    let count = WriteCount()
    withObservationTracking {
      _ = live.displayedLoadProgress
      _ = live.displaysLoading
      _ = live.loadError
      _ = live.isNotLoaded
      _ = live.hasCompletedLoad
      _ = live.isInitialLoadActive
    } onChange: { count.value += 1 }
    var phaseWrites = 0
    for i in 0..<40 {
      let before = live.isLoading
      live.loadState = i.isMultiple(of: 2) ? .loading(0.9) : .loaded(nil)
      if live.isLoading != before { phaseWrites += 1 }
      if count.value > 0 { break }
    }
    XCTAssertEqual(phaseWrites, 40, "the phase itself flipped at each step")
    XCTAssertEqual(count.value, 0, "the fill, Stop / Reload, error, not-loaded and completion readers were told nothing")
    XCTAssertEqual(live.displayedLoadProgress, 1)
    XCTAssertFalse(live.displaysLoading)
    XCTAssertNil(live.loadError)
    XCTAssertFalse(live.isNotLoaded)
    XCTAssertTrue(live.hasCompletedLoad)
    XCTAssertFalse(live.isInitialLoadActive)
  }

  func testAChangeStillTellsItsReaders() {
    let live = TabLiveState()
    live.loadState = .loaded(nil)
    let count = WriteCount()
    withObservationTracking { _ = live.displaysLoading } onChange: { count.value += 1 }
    live.loadState = .loading(0.1)
    XCTAssertEqual(count.value, 1, "a load starting shows Stop")
    count.value = 0
    withObservationTracking { _ = live.displayedLoadProgress } onChange: { count.value += 1 }
    live.loadState = .loading(0.2)
    XCTAssertEqual(count.value, 1, "a progress step moves the fill")
  }

  func testProgressStepsDoNotWakePhaseReaders() {
    let live = TabLiveState()
    live.loadState = .loading(0.1)
    let count = WriteCount()
    withObservationTracking {
      _ = live.isLoading
      _ = live.loadPhase
      _ = live.loadError
      _ = live.isNotLoaded
      _ = live.displaysLoading
    } onChange: { count.value += 1 }
    for step in stride(from: 0.2, through: 0.9, by: 0.1) {
      live.loadState = .loading(step)
      if count.value > 0 { break }
    }
    XCTAssertEqual(count.value, 0, "intermediate progress steps leave phase, isLoading, error, not-loaded and Stop/Reload readers quiet")
    XCTAssertEqual(live.loadProgress, 0.9, accuracy: 0.001)
    XCTAssertTrue(live.isLoading)
  }
}
