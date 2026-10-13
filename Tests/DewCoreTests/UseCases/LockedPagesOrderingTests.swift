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

  /// Unlocking a subpage whose siblings are all locked keeps it a subpage, below them, instead of sending it after the
  /// workspace's last page (where it showed as that page's subpage).
  func testUnlockingASubpageKeepsItInItsGroup() {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    let a1 = Fixture.tab("https://a1.com", title: "a1", in: ws, parent: a)
    let a2 = Fixture.tab("https://a2.com", title: "a2", in: ws, parent: a)
    Fixture.tab("https://b.com", title: "b", in: ws)
    Fixture.tab("https://c.com", title: "c", in: ws)
    for tab in [a, a1, a2] { tab.locked = true }
    let prefs = Preferences(defaults: defaults)
    prefs.orderedLockedTabList = true
    let actions = BrowserActions(library: library, preferences: prefs)
    actions.toggleLock(a1, notify: false)
    XCTAssertEqual(ws.tabs.map(\.title), ["a", "a2", "a1", "b", "c"])
    XCTAssertEqual(a1.parent, a)
    XCTAssertFalse(a1.locked)
  }

  /// Locking a subpage with no locked siblings moves it to the top of its group.
  func testLockingASubpageMovesItToTheTopOfItsGroup() {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    Fixture.tab("https://a1.com", title: "a1", in: ws, parent: a)
    Fixture.tab("https://a2.com", title: "a2", in: ws, parent: a)
    let a3 = Fixture.tab("https://a3.com", title: "a3", in: ws, parent: a)
    Fixture.tab("https://b.com", title: "b", in: ws)
    let prefs = Preferences(defaults: defaults)
    prefs.orderedLockedTabList = true
    let actions = BrowserActions(library: library, preferences: prefs)
    actions.toggleLock(a3, notify: false)
    XCTAssertEqual(ws.tabs.map(\.title), ["a", "a3", "a1", "a2", "b"])
    XCTAssertEqual(a3.parent, a)
  }

  /// Unlocking a page moves it (with its subpages) below the last locked page's subpages.
  func testUnlockingAPageMovesItBelowTheLockedPagesSubpages() {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    Fixture.tab("https://a1.com", title: "a1", in: ws, parent: a)
    let b = Fixture.tab("https://b.com", title: "b", in: ws)
    Fixture.tab("https://b1.com", title: "b1", in: ws, parent: b)
    Fixture.tab("https://c.com", title: "c", in: ws)
    a.locked = true
    b.locked = true
    let prefs = Preferences(defaults: defaults)
    prefs.orderedLockedTabList = true
    let actions = BrowserActions(library: library, preferences: prefs)
    actions.toggleLock(a, notify: false)
    XCTAssertEqual(ws.tabs.map(\.title), ["b", "b1", "a", "a1", "c"])
  }

  /// A subpage out of place (above its parent) doesn't pull an unlocked page above the locked pages.
  func testUnlockingAPageGoesBelowTheLockedPageEvenWithASubpageOutOfPlace() {
    let library = Fixture.library()
    let ws = Fixture.workspace("W", in: library)
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    let b = Fixture.tab("https://b.com", title: "b", in: ws)
    Fixture.tab("https://c.com", title: "c", in: ws)
    let b1 = Fixture.tab("https://b1.com", title: "b1", in: ws, parent: b)
    ws.insertIntoTabs(b1, at: 1)
    a.locked = true
    b.locked = true
    let prefs = Preferences(defaults: defaults)
    prefs.orderedLockedTabList = true
    let actions = BrowserActions(library: library, preferences: prefs)
    actions.toggleLock(a, notify: false)
    XCTAssertEqual(ws.tabs.map(\.title), ["b1", "b", "a", "c"])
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
