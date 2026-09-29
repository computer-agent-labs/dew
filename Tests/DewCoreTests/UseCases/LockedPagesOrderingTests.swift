import XCTest
@testable import DewCore

/// Preferences › Advanced › "Auto-order locked pages": turning it on ("Organize my locked pages") re-orders every
/// workspace.
@MainActor
final class LockedPagesOrderingTests: XCTestCase {
  private var defaults: UserDefaults { UserDefaults(suiteName: "locked-order-\(UUID())")! }

  func testOrganizeMyLockedPagesOrdersEveryWorkspaceLockedFirst() {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    let other = Fixture.workspace("O", in: library)
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    let b = Fixture.tab("https://b.com", title: "b", in: ws)
    let b1 = Fixture.tab("https://b1.com", title: "b1", in: ws, parent: b)
    let b2 = Fixture.tab("https://b2.com", title: "b2", in: ws, parent: b)
    let c = Fixture.tab("https://c.com", title: "c", in: ws)
    let x = Fixture.tab("https://x.com", title: "x", in: other)
    let y = Fixture.tab("https://y.com", title: "y", in: other)
    b.locked = true
    b2.locked = true
    c.locked = true
    y.locked = true
    let prefs = Preferences(defaults: defaults)
    let actions = BrowserActions(library: library, preferences: prefs)
    XCTAssertFalse(prefs.orderedLockedTabList)
    prefs.orderedLockedTabList = true
    actions.orderLockedTabsFirst()
    // Locked b (with its subpages, locked b2 first among them) and c, then unlocked a.
    XCTAssertEqual(ws.tabs.map(\.title), ["b", "b2", "b1", "c", "a"])
    XCTAssertEqual(other.tabs.map(\.title), ["y", "x"])
    XCTAssertEqual(ws.tabs.map(\.sortKey), ws.tabs.map(\.sortKey).sorted(), "persisted order follows")
    XCTAssertEqual(b1.parent, b)
    _ = (a, x)
  }

  func testLockedFirstOrderKeepsOrphansAtTheEnd() {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    let b = Fixture.tab("https://b.com", title: "b", in: ws)
    let elsewhere = Fixture.workspace("E", in: library)
    let parent = Fixture.tab("https://p.com", title: "p", in: elsewhere)
    let orphan = Fixture.tab("https://o.com", title: "o", in: ws, parent: parent)
    b.locked = true
    XCTAssertEqual(LockedTabOrdering.lockedFirstOrder([a, orphan, b]).map(\.title), ["b", "a", "o"])
  }
}
