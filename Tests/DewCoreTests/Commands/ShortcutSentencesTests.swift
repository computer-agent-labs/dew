import XCTest
@testable import DewCore

/// Sentences that say what to press (`ShortcutSentences`): the person's keys from `ShortcutStore.glyphs(for:)`, and no
/// key at all when the command has none.
@MainActor
final class ShortcutSentencesTests: XCTestCase {
  private func makeStore(_ mode: ShortcutMappingMode = .modern, singleKeys: Bool = true) -> ShortcutStore {
    var settings = CommandSettings()
    settings.shortcutMappingMode = mode
    settings.enableSingleKeyShortcuts = singleKeys
    return ShortcutStore(settings: CommandSettingsStore(persistence: InMemorySettingsPersistence(settings)),
                         remappableOrder: CommandRegistry.standard.remappableOrder)
  }

  func testQuicksEmptyLineFollowsGoToQuicksKeys() {
    let store = makeStore()
    XCTAssertEqual(ShortcutSentences.quickEmpty(keys: store.glyphs(for: .goToQuick)),
                   "Pages that don't have a home yet. Press Q, or drop one here.", "the default")
    store.setShortcuts([Shortcut("k", [.command, .option])], for: .goToQuick)
    XCTAssertEqual(ShortcutSentences.quickEmpty(keys: store.glyphs(for: .goToQuick)),
                   "Pages that don't have a home yet. Press ⌥⌘K, or drop one here.", "a rebound key")
    store.setShortcuts([], for: .goToQuick)
    XCTAssertEqual(ShortcutSentences.quickEmpty(keys: store.glyphs(for: .goToQuick)),
                   "Pages that don't have a home yet. Drop one here.", "unbound: no key named")
    XCTAssertEqual(ShortcutSentences.quickEmpty(keys: makeStore(.traditional, singleKeys: false).glyphs(for: .goToQuick)),
                   "Pages that don't have a home yet. Press ⌃Q, or drop one here.", "Classic uses ⌃Q even with single keys off")
  }

  func testHistoryNamesItsKeysOnlyWhenItHasSome() {
    let store = makeStore(.traditional)
    XCTAssertEqual(ShortcutSentences.history(keys: store.glyphs(for: .lazySearchHistory)), "History (⌘Y)")
    store.setShortcuts([], for: .lazySearchHistory)
    XCTAssertEqual(ShortcutSentences.history(keys: store.glyphs(for: .lazySearchHistory)), "History")
  }

  func testShelvesLinesFollowSavePagesKeys() {
    let store = makeStore()
    XCTAssertEqual(store.saveGlyphs, "⌘S", "Save page's ⌘ key, not its single key")
    XCTAssertEqual(ShortcutSentences.shelvesEmpty(keys: store.saveGlyphs), "Press ⌘S on a page to keep it here.")
    XCTAssertEqual(ShortcutSentences.shelfEmpty(keys: store.saveGlyphs), "No pages yet. Press ⌘S twice on a page to put it here.")
    XCTAssertEqual(ShortcutSentences.bookmarksEmpty(keys: store.saveGlyphs), "– press ⌘S on a page to keep it")
    store.setShortcuts([Shortcut("k", .control)], for: .savePage)
    XCTAssertEqual(ShortcutSentences.shelvesEmpty(keys: store.saveGlyphs), "Press ⌃K on a page to keep it here.", "rebound")
    store.setShortcuts([], for: .savePage)
    XCTAssertNil(store.saveGlyphs)
    XCTAssertEqual(ShortcutSentences.shelvesEmpty(keys: store.saveGlyphs), "Save a page to keep it here.")
    XCTAssertEqual(ShortcutSentences.shelfEmpty(keys: store.saveGlyphs), "No pages yet. Save a page, then pick this shelf.")
    XCTAssertEqual(ShortcutSentences.bookmarksEmpty(keys: store.saveGlyphs), "– save a page to keep it")
    let traditional = makeStore(.traditional, singleKeys: false)
    XCTAssertEqual(traditional.saveGlyphs, "⌘D", "Classic saves to Shelves with ⌘D")
  }
}
