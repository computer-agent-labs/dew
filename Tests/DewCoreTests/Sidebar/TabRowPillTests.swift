import Observation
import os
import XCTest
@testable import DewCore

/// A page row's pill and emboss (`TabRowPill`; selected pages embossed like the favorite tiles).
@MainActor
final class TabRowPillTests: XCTestCase {
  private func pill(active: Bool = false, primary: Bool = false, secondary: Bool = false, current: Bool = true,
                    favoriteOpen: Bool = false, sideShown: Bool = false, hovered: Bool = false, placeholder: Bool = false,
                    agentsHub: Bool = false) -> TabRowPill {
    TabRowPill(isActive: active, isPrimary: primary, isSecondary: secondary, inCurrentWorkspace: current, favoriteOpen: favoriteOpen,
               sideShown: sideShown, hovered: hovered, isDragPlaceholder: placeholder, agentsHub: agentsHub)
  }

  func testTheActivePageIsTintedAndEmbossed() {
    XCTAssertEqual(pill(active: true, primary: true), TabRowPill(fill: .tint, isEmbossed: true))
    XCTAssertEqual(pill(active: true, primary: true, hovered: true), TabRowPill(fill: .tint, isEmbossed: true))
    // The side page, focused in the split screen.
    XCTAssertEqual(pill(active: true, secondary: true, sideShown: true), TabRowPill(fill: .tint, isEmbossed: true))
  }

  func testAHoveredPageIsLifted() {
    XCTAssertEqual(pill(hovered: true), TabRowPill(fill: .hover, isEmbossed: true))
    XCTAssertEqual(pill(), TabRowPill(fill: .none, isEmbossed: false))
  }

  func testTheOtherPageOnScreenIsGrayAndEmbossed() {
    // Focus on the side page: the main page.
    XCTAssertEqual(pill(primary: true), TabRowPill(fill: .gray, isEmbossed: true))
    // Focus on the main page: the side page while the split screen shows it.
    XCTAssertEqual(pill(secondary: true, sideShown: true), TabRowPill(fill: .gray, isEmbossed: true))
  }

  func testTheOtherPageOnScreenStaysLitWhileHovered() {
    XCTAssertEqual(pill(primary: true, sideShown: true, hovered: true), TabRowPill(fill: .gray, isEmbossed: true))
    XCTAssertEqual(pill(secondary: true, sideShown: true, hovered: true), TabRowPill(fill: .gray, isEmbossed: true))
    // Not on screen: a hovered row like any other.
    XCTAssertEqual(pill(secondary: true, sideShown: false, hovered: true).fill, .hover)
    XCTAssertEqual(pill(primary: true, favoriteOpen: true, hovered: true).fill, .hover)
  }

  func testTheAgentsHubLightsOnlyThePageWithTheKeyboard() {
    // Focus on the side page: the chat's row is plain.
    XCTAssertEqual(pill(primary: true, sideShown: true, agentsHub: true), TabRowPill(fill: .none, isEmbossed: false))
    XCTAssertEqual(pill(active: true, secondary: true, sideShown: true, agentsHub: true), TabRowPill(fill: .tint, isEmbossed: true))
    // Focus on the chat: the side page's row is plain.
    XCTAssertEqual(pill(secondary: true, sideShown: true, agentsHub: true), TabRowPill(fill: .none, isEmbossed: false))
    XCTAssertEqual(pill(active: true, primary: true, sideShown: true, agentsHub: true), TabRowPill(fill: .tint, isEmbossed: true))
    // Still lifted under the pointer.
    XCTAssertEqual(pill(primary: true, sideShown: true, hovered: true, agentsHub: true), TabRowPill(fill: .hover, isEmbossed: true))
    // The split screen closed with the keyboard left on the side pane (⌘→): the chat, the page on screen, is the lit one.
    XCTAssertEqual(pill(primary: true, sideShown: false, agentsHub: true), TabRowPill(fill: .tint, isEmbossed: true))
    XCTAssertEqual(pill(active: true, secondary: true, sideShown: false, agentsHub: true), TabRowPill(fill: .none, isEmbossed: false))
  }

  func testTheSidePageWithTheSplitScreenClosedKeepsItsGrayFlat() {
    XCTAssertEqual(pill(secondary: true, sideShown: false), TabRowPill(fill: .gray, isEmbossed: false))
  }

  func testTheMainPageUnderAnOpenFavoriteShowsNothing() {
    XCTAssertEqual(pill(primary: true, favoriteOpen: true), TabRowPill(fill: .none, isEmbossed: false))
  }

  func testTheDragPlaceholderIsTintedAndFlat() {
    XCTAssertEqual(pill(placeholder: true), TabRowPill(fill: .tint, isEmbossed: false))
    XCTAssertEqual(pill(active: true, primary: true, placeholder: true), TabRowPill(fill: .tint, isEmbossed: false))
  }

  func testAnotherWorkspacesList() {
    XCTAssertEqual(pill(active: true, primary: true, current: false), TabRowPill(fill: .gray, isEmbossed: true))
    XCTAssertEqual(pill(active: true, primary: true, current: false, hovered: true), TabRowPill(fill: .tint, isEmbossed: true))
    XCTAssertEqual(pill(current: false, hovered: true), TabRowPill(fill: .tint, isEmbossed: false))
    // Its side page isn't on screen.
    XCTAssertEqual(pill(secondary: true, current: false, sideShown: true), TabRowPill(fill: .none, isEmbossed: false))
  }

  func testTheSplitScreenStateIsOnlyReadForTheSidePage() {
    var reads = 0
    func shown() -> Bool { reads += 1; return true }
    _ = TabRowPill(isActive: false, isPrimary: false, isSecondary: false, inCurrentWorkspace: true, favoriteOpen: false,
                   sideShown: shown(), hovered: false, isDragPlaceholder: false)
    _ = TabRowPill(isActive: true, isPrimary: true, isSecondary: false, inCurrentWorkspace: true, favoriteOpen: false,
                   sideShown: shown(), hovered: false, isDragPlaceholder: false)
    XCTAssertEqual(reads, 0)
    _ = TabRowPill(isActive: false, isPrimary: false, isSecondary: true, inCurrentWorkspace: true, favoriteOpen: false,
                   sideShown: shown(), hovered: false, isDragPlaceholder: false)
    XCTAssertEqual(reads, 1)
  }

  func testInactiveRowDoesNotObserveFocusedOnFavoriteOrCurrentWorkspace() {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    library.currentWorkspace = ws
    let main = Fixture.tab("https://main.com", in: ws)
    let side = Fixture.tab("https://side.com", in: ws)
    side.displayInSideView = true
    let inactive = Fixture.tab("https://inactive.com", in: ws)
    ws.primaryTab = main
    ws.secondaryTab = side

    var currentReads = 0
    var favoriteReads = 0
    var sideReads = 0
    let focusedChanged = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
      _ = inactive.isActiveInTabList(favoriteOpen: { favoriteReads += 1; return false }())
      _ = TabRowPill(tab: inactive, inCurrentWorkspace: { currentReads += 1; return true }(),
                     favoriteOpen: { favoriteReads += 1; return false }(),
                     sideShown: { sideReads += 1; return true }(),
                     hovered: false, isDragPlaceholder: false)
    } onChange: {
      focusedChanged.withLock { $0 = true }
    }
    ws.liveState.focusedOn = .secondary
    XCTAssertEqual(currentReads, 0)
    XCTAssertEqual(favoriteReads, 0)
    XCTAssertEqual(sideReads, 0)
    XCTAssertFalse(focusedChanged.withLock { $0 }, "inactive row must not observe workspace.liveState.focusedOn")
  }

  /// From the model: the main and side pages, focus, an open favorite, another workspace.
  func testFromTheModel() {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    let other = Fixture.workspace("Other", in: library)
    library.currentWorkspace = ws
    let main = Fixture.tab("https://main.com", in: ws)
    let side = Fixture.tab("https://side.com", in: ws)
    side.displayInSideView = true
    let page = Fixture.tab("https://page.com", in: ws)
    ws.primaryTab = main
    ws.secondaryTab = side
    let elsewhere = Fixture.tab("https://elsewhere.com", in: other)
    other.primaryTab = elsewhere
    func of(_ tab: BrowserTab, sideShown: Bool = true) -> TabRowPill {
      TabRowPill(tab: tab, currentWorkspace: ws, sideShown: sideShown, hovered: false, isDragPlaceholder: false)
    }

    XCTAssertEqual(of(main), TabRowPill(fill: .tint, isEmbossed: true))
    XCTAssertEqual(of(side), TabRowPill(fill: .gray, isEmbossed: true))
    XCTAssertEqual(of(side, sideShown: false), TabRowPill(fill: .gray, isEmbossed: false))
    XCTAssertEqual(of(page), TabRowPill(fill: .none, isEmbossed: false))
    XCTAssertEqual(of(elsewhere), TabRowPill(fill: .gray, isEmbossed: true))

    ws.liveState.focusedOn = .secondary
    XCTAssertEqual(of(side), TabRowPill(fill: .tint, isEmbossed: true))
    XCTAssertEqual(of(main), TabRowPill(fill: .gray, isEmbossed: true))
    // Side attached to main: one row for both, which keeps its tint with the side page in front.
    side.attachedToID = main.id
    XCTAssertEqual(of(main), TabRowPill(fill: .tint, isEmbossed: true))
    side.attachedToID = nil

    ws.liveState.focusedOn = .primary
    library.activeFavorite = Fixture.tab("https://applet.com", in: other)
    XCTAssertEqual(of(main), TabRowPill(fill: .none, isEmbossed: false))
    XCTAssertEqual(of(side), TabRowPill(fill: .gray, isEmbossed: true))
  }
}
