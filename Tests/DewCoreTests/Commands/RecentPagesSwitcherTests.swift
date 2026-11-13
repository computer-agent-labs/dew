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
    for mapping in [DefaultShortcuts.modern, DefaultShortcuts.traditional] {
      XCTAssertTrue(mapping[.recentPageNext]?.contains(Shortcut(.tab, .control)) == true)
      XCTAssertTrue(mapping[.recentPagePrevious]?.contains(Shortcut(.tab, [.control, .shift])) == true)
    }
  }
  func testShortcutDispatchAndRemapping() {
    for mode in [ShortcutMappingMode.modern, .traditional] {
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
