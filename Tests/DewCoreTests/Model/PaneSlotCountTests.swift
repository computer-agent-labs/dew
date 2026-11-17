import Observation
import XCTest
@testable import DewCore

/// `BrowserTab.isPrimary` / `isSecondary` read the page's own count first (`primaryOf` / `secondaryOf`, kept by the
/// workspace's `primaryTab` / `secondaryTab`): the answers must be what reading the workspace gives, and a page that
/// isn't the main page must not depend on which page is.
@MainActor
final class PaneSlotCountTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var other: Workspace!
  private var shipped = false

  override func setUp() async throws {
    shipped = BrowserTab.readsPaneSlotsEachTime
    BrowserTab.readsPaneSlotsEachTime = false
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    other = Fixture.workspace("O", in: library)
  }

  override func tearDown() async throws {
    BrowserTab.readsPaneSlotsEachTime = shipped
  }

  private func assertSameAsWorkspace(_ tabs: [BrowserTab], file: StaticString = #filePath, line: UInt = #line) {
    for tab in tabs {
      XCTAssertEqual(tab.isPrimary, tab.workspace?.primaryTab === tab, "isPrimary", file: file, line: line)
      XCTAssertEqual(tab.isSecondary, tab.workspace?.secondaryTab === tab, "isSecondary", file: file, line: line)
    }
  }

  func testCountsFollowTheWorkspacesPanePages() {
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    let b = Fixture.tab("https://b.com", title: "b", in: ws)
    let c = Fixture.tab("https://c.com", title: "c", in: ws)
    ws.primaryTab = a
    ws.secondaryTab = c
    XCTAssertEqual([a.primaryOf, b.primaryOf, c.primaryOf], [1, 0, 0])
    XCTAssertEqual([a.secondaryOf, b.secondaryOf, c.secondaryOf], [0, 0, 1])
    assertSameAsWorkspace([a, b, c])
    ws.primaryTab = b
    ws.primaryTab = b  // the same page again: no change
    XCTAssertEqual([a.primaryOf, b.primaryOf], [0, 1])
    ws.secondaryTab = nil
    XCTAssertEqual(c.secondaryOf, 0)
    assertSameAsWorkspace([a, b, c])
    ws.primaryTab = nil
    XCTAssertEqual(b.primaryOf, 0)
    assertSameAsWorkspace([a, b, c])
  }

  /// A page still its old workspace's main page after a move counts there, and is the main page of neither until the
  /// one it's in says so.
  func testAPageMovedAwayIsNotTheMainPageOfTheWorkspaceItIsIn() {
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    let x = Fixture.tab("https://x.com", title: "x", in: other)
    ws.primaryTab = a
    other.primaryTab = x
    ws.removeFromTabs(a)
    other.addToTabs(a)
    XCTAssertEqual(a.primaryOf, 1)
    XCTAssertFalse(a.isPrimary)
    assertSameAsWorkspace([a, x])
    other.primaryTab = a
    XCTAssertEqual(a.primaryOf, 2)
    XCTAssertTrue(a.isPrimary)
    ws.primaryTab = nil
    XCTAssertEqual([a.primaryOf, x.primaryOf], [1, 0])
    assertSameAsWorkspace([a, x])
  }

  /// A page that isn't its workspace's main page is told when it becomes it, and not when another page does.
  func testAPageThatIsNotTheMainPageDependsOnlyOnItself() {
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    let b = Fixture.tab("https://b.com", title: "b", in: ws)
    let quiet = Fixture.tab("https://q.com", title: "q", in: ws)
    ws.primaryTab = a
    let quietChanged = Flag(), bChanged = Flag()
    withObservationTracking { _ = quiet.isPrimary } onChange: { quietChanged.set() }
    withObservationTracking { _ = b.isPrimary } onChange: { bChanged.set() }
    ws.primaryTab = b
    XCTAssertFalse(quietChanged.value, "another page becoming the main page")
    XCTAssertTrue(bChanged.value, "the page becoming the main page")
  }

  /// `DEW_COMMAND_CLOSE_OLD=1`'s switch: every page reads the workspace's page, as before (and gives the same answers).
  func testTheOldSwitchReadsTheWorkspaceEveryTime() {
    BrowserTab.readsPaneSlotsEachTime = true
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    let quiet = Fixture.tab("https://q.com", title: "q", in: ws)
    ws.primaryTab = a
    assertSameAsWorkspace([a, quiet])
    let quietChanged = Flag()
    withObservationTracking { _ = quiet.isPrimary } onChange: { quietChanged.set() }
    ws.primaryTab = nil
    XCTAssertTrue(quietChanged.value)
  }
}

/// A yes/no set from an observation's change handler.
private final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  private var on = false
  func set() { lock.lock(); on = true; lock.unlock() }
  var value: Bool { lock.lock(); defer { lock.unlock() }; return on }
}
