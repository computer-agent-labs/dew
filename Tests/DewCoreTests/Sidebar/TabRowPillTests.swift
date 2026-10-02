import XCTest
@testable import DewCore

/// A page row's pill and emboss (`TabRowPill`; 2026-10-02: selected pages embossed like the applet tiles).
@MainActor
final class TabRowPillTests: XCTestCase {
  private func pill(active: Bool = false, primary: Bool = false, secondary: Bool = false, current: Bool = true,
                    appletOpen: Bool = false, sideShown: Bool = false, hovered: Bool = false, placeholder: Bool = false) -> TabRowPill {
    TabRowPill(isActive: active, isPrimary: primary, isSecondary: secondary, inCurrentWorkspace: current, appletOpen: appletOpen,
               sideShown: sideShown, hovered: hovered, isDragPlaceholder: placeholder)
  }

  func testTheActivePageIsTintedAndEmbossed() {
    XCTAssertEqual(pill(active: true, primary: true), TabRowPill(fill: .tint, isEmbossed: true))
    XCTAssertEqual(pill(active: true, primary: true, hovered: true), TabRowPill(fill: .tint, isEmbossed: true))
    // The side page, focused in the split screen.
    XCTAssertEqual(pill(active: true, secondary: true, sideShown: true), TabRowPill(fill: .tint, isEmbossed: true))
  }

  func testAHoveredPageIsHalfTintedAndFlat() {
    XCTAssertEqual(pill(hovered: true), TabRowPill(fill: .halfTint, isEmbossed: false))
    XCTAssertEqual(pill(), TabRowPill(fill: .none, isEmbossed: false))
  }

  func testTheOtherPageOnScreenIsGreyAndEmbossed() {
    // Focus on the side page: the main page.
    XCTAssertEqual(pill(primary: true), TabRowPill(fill: .grey, isEmbossed: true))
    // Focus on the main page: the side page while the split screen shows it.
    XCTAssertEqual(pill(secondary: true, sideShown: true), TabRowPill(fill: .grey, isEmbossed: true))
  }

  func testTheSidePageWithTheSplitScreenClosedKeepsItsGreyFlat() {
    XCTAssertEqual(pill(secondary: true, sideShown: false), TabRowPill(fill: .grey, isEmbossed: false))
  }

  func testTheMainPageUnderAnOpenAppletShowsNothing() {
    XCTAssertEqual(pill(primary: true, appletOpen: true), TabRowPill(fill: .none, isEmbossed: false))
  }

  func testTheDragPlaceholderIsTintedAndFlat() {
    XCTAssertEqual(pill(placeholder: true), TabRowPill(fill: .tint, isEmbossed: false))
    XCTAssertEqual(pill(active: true, primary: true, placeholder: true), TabRowPill(fill: .tint, isEmbossed: false))
  }

  func testAnotherWorkspacesList() {
    XCTAssertEqual(pill(active: true, primary: true, current: false), TabRowPill(fill: .grey, isEmbossed: true))
    XCTAssertEqual(pill(active: true, primary: true, current: false, hovered: true), TabRowPill(fill: .tint, isEmbossed: true))
    XCTAssertEqual(pill(current: false, hovered: true), TabRowPill(fill: .tint, isEmbossed: false))
    // Its side page isn't on screen.
    XCTAssertEqual(pill(secondary: true, current: false, sideShown: true), TabRowPill(fill: .none, isEmbossed: false))
  }

  func testTheSplitScreenStateIsOnlyReadForTheSidePage() {
    var reads = 0
    func shown() -> Bool { reads += 1; return true }
    _ = TabRowPill(isActive: false, isPrimary: false, isSecondary: false, inCurrentWorkspace: true, appletOpen: false,
                   sideShown: shown(), hovered: false, isDragPlaceholder: false)
    _ = TabRowPill(isActive: true, isPrimary: true, isSecondary: false, inCurrentWorkspace: true, appletOpen: false,
                   sideShown: shown(), hovered: false, isDragPlaceholder: false)
    XCTAssertEqual(reads, 0)
    _ = TabRowPill(isActive: false, isPrimary: false, isSecondary: true, inCurrentWorkspace: true, appletOpen: false,
                   sideShown: shown(), hovered: false, isDragPlaceholder: false)
    XCTAssertEqual(reads, 1)
  }

  /// From the model: the main and side pages, focus, an open applet, another workspace.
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
    XCTAssertEqual(of(side), TabRowPill(fill: .grey, isEmbossed: true))
    XCTAssertEqual(of(side, sideShown: false), TabRowPill(fill: .grey, isEmbossed: false))
    XCTAssertEqual(of(page), TabRowPill(fill: .none, isEmbossed: false))
    XCTAssertEqual(of(elsewhere), TabRowPill(fill: .grey, isEmbossed: true))

    ws.liveState.focusedOn = .secondary
    XCTAssertEqual(of(side), TabRowPill(fill: .tint, isEmbossed: true))
    XCTAssertEqual(of(main), TabRowPill(fill: .grey, isEmbossed: true))

    ws.liveState.focusedOn = .primary
    library.activeApplet = Fixture.tab("https://applet.com", in: other)
    XCTAssertEqual(of(main), TabRowPill(fill: .none, isEmbossed: false))
    XCTAssertEqual(of(side), TabRowPill(fill: .grey, isEmbossed: true))
  }
}
