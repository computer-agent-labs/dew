import AppKit
import XCTest
@testable import DewCore

@MainActor
final class RecentPagesSwitcherTests: XCTestCase {
  func testOrderVisibilityPrivacyAndCap() {
    let visible = WorkspaceSummary(title: "Work")
    let archived = WorkspaceSummary(title: "Archived", archivedAt: Date())
    let secret = WorkspaceSummary(title: "Private", isPrivate: true)
    let pages = (0..<15).map { TabSummary(workspaceID: visible.id, title: "\($0)", lastAccessed: Date(timeIntervalSince1970: Double($0))) }
    let privatePage = TabSummary(workspaceID: secret.id, isPrivate: true)
    let archivedPage = TabSummary(workspaceID: archived.id)
    let ordered = RecentPagesSwitcher.ordered(tabs: pages + [privatePage, archivedPage], workspaces: [visible, archived, secret], currentWorkspaceID: visible.id, activeTabID: pages[0].id)
    XCTAssertEqual(ordered.count, 12)
    XCTAssertEqual(ordered.first?.id, pages[0].id)
    XCTAssertEqual(ordered[1].id, pages[14].id)
    XCTAssertFalse(ordered.contains { $0.id == privatePage.id || $0.id == archivedPage.id })
    XCTAssertTrue(RecentPagesSwitcher.ordered(tabs: [privatePage], workspaces: [secret], currentWorkspaceID: secret.id, activeTabID: nil).contains { $0.id == privatePage.id })
  }

  /// An agent's page in front is its row here: first, however recent the others, so one ⌃⇥ goes to another page.
  func testAnAgentsPageInFrontIsItsRow() {
    let work = WorkspaceSummary(title: "Work"), other = WorkspaceSummary(title: "Other"), page = UUID()
    let row = TabSummary(workspaceID: work.id, url: DewPage.agentPageURL(page), lastAccessed: Date(timeIntervalSince1970: 10))
    let elsewhere = TabSummary(workspaceID: other.id, url: DewPage.agentPageURL(page), lastAccessed: Date(timeIntervalSince1970: 5))
    let mine = TabSummary(workspaceID: work.id, title: "Mine", lastAccessed: Date(timeIntervalSince1970: 20))
    // Its row in Main from before, now that it's beside its chat.
    let earlier = TabSummary(workspaceID: work.id, url: DewPage.agentPageURL(page), lastAccessed: Date(timeIntervalSince1970: 7))
    let ordered = RecentPagesSwitcher.ordered(tabs: [elsewhere, earlier, mine, row], workspaces: [work, other],
                                              currentWorkspaceID: work.id, activeTabID: page)
    XCTAssertEqual(ordered.map(\.id), [row.id, mine.id, earlier.id, elsewhere.id])
  }

  /// Pinned pages are in no workspace: they join the pages by when each was last open, and committing one opens it as
  /// the pinned page (an unpinned one, or another set's after a workspace switch, opens nothing).
  func testPinnedPagesJoinTheOrderAndOpenAsPinned() {
    let context = PreviewCommandContext.sample()
    let workspace = context.currentWorkspaceID
    let page = TabSummary(workspaceID: workspace, title: "Page", lastAccessed: Date(timeIntervalSince1970: 10))
    let pinned = TabSummary(title: "Pinned", lastAccessed: Date(timeIntervalSince1970: 20))
    let closing = TabSummary(title: "Closing", lastAccessed: Date(timeIntervalSince1970: 30), isPendingDeletion: true)
    let ordered = RecentPagesSwitcher.ordered(tabs: [page], favorites: [pinned, closing], workspaces: context.workspaces,
                                              currentWorkspaceID: workspace, activeTabID: nil)
    XCTAssertEqual(ordered.map(\.id), [pinned.id, page.id])

    context.favorites = [pinned]
    context.favoriteIDs = [pinned.id]
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    env.cycleRecentPages(backwards: false, keyboardShortcut: true)
    let index = env.recentPages.pages.firstIndex { $0.id == pinned.id }
    XCTAssertNotNil(index, "the pinned page is in the switcher")
    env.commitRecentPage(index: index)
    XCTAssertEqual(context.activeFavoriteID, pinned.id)
    XCTAssertFalse(context.log.contains { $0.hasPrefix("goToTab") })

    // Unpinned while the switcher was held: nothing opens.
    let before = context.log.count
    env.cycleRecentPages(backwards: false, keyboardShortcut: true)
    let again = env.recentPages.pages.firstIndex { $0.id == pinned.id }
    context.favoriteIDs = []
    env.commitRecentPage(index: again)
    XCTAssertFalse(context.log.dropFirst(before).contains { $0.hasPrefix("goToFavorite") || $0.hasPrefix("goToTab") })
  }

  func testQuickTapCommitsSecondWithoutShowingCard() {
    let pages = [TabSummary(), TabSummary(), TabSummary()]
    let state = RecentPagesSwitcher()
    state.open(pages: pages, now: 10)
    state.reveal(now: 10.1)
    XCTAssertFalse(state.isVisible)
    XCTAssertEqual(state.commit(), pages[1].id)
    state.reveal(now: 11)
    XCTAssertFalse(state.isVisible)
    XCTAssertFalse(state.isOpen)
  }

  func testCyclesBothWaysAndCancels() {
    let pages = [TabSummary(), TabSummary(), TabSummary()]
    let state = RecentPagesSwitcher()
    state.open(pages: pages, backwards: true, now: 0)
    XCTAssertEqual(state.highlightedIndex, 2)
    state.move(backwards: false)
    XCTAssertEqual(state.highlightedIndex, 0)
    state.move(backwards: true)
    XCTAssertEqual(state.highlightedIndex, 2)
    state.reveal(now: 0.2)
    XCTAssertTrue(state.isVisible)
    state.cancel()
    XCTAssertNil(state.commit())
  }

  func testEmptySingleAndClick() {
    let state = RecentPagesSwitcher()
    state.open(pages: [], now: 0)
    XCTAssertFalse(state.isOpen)
    let page = TabSummary()
    state.open(pages: [page], now: 0)
    state.move(backwards: true)
    XCTAssertEqual(state.commit(index: 0), page.id)
  }

  func testBindingsInBothMappings() {
    for mapping in [DefaultShortcuts.modern, DefaultShortcuts.classicStyle] {
      XCTAssertTrue(mapping[.recentPageNext]?.contains(Shortcut(.tab, .control)) == true)
      XCTAssertTrue(mapping[.recentPagePrevious]?.contains(Shortcut(.tab, [.control, .shift])) == true)
    }
  }
  func testShortcutDispatchAndRemapping() {
    for mode in [ShortcutMappingMode.modern, .classic] {
      let context = PreviewCommandContext.sample()
      context.focusedArea = .primary
      let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
      env.settings.settings.shortcutMappingMode = mode
      let pipeline = KeyEventPipeline(env: env, translator: FakeKeyTranslator())
      let event = KeyEvent(keyCode: 48, modifiers: .control, characters: "\t", timestamp: 10)
      let result = pipeline.handleKeyDown(event, snapshot: KeyboardFocusSnapshot(window: .main,
        responder: .webContent(.primary), editableFocused: true))
      XCTAssertEqual(result, .consume)
      XCTAssertTrue(env.recentPages.isOpen)
      XCTAssertTrue(env.shortcuts.remappableIDs.contains(.recentPageNext))
      env.shortcuts.update(Shortcut("r", .control), replacing: Shortcut(.tab, .control), for: .recentPageNext)
      XCTAssertTrue(env.shortcuts.shortcuts(for: .recentPageNext).contains(Shortcut("r", .control)))
    }
  }

}
