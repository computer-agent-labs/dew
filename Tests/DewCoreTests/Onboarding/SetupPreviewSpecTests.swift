import XCTest
@testable import DewCore

/// The setup card's app preview, built from the user's library (after an import, or Start fresh).
@MainActor
final class SetupPreviewSpecTests: XCTestCase {
  /// An Arc import as it lands: three workspaces, the first current, with three pinned pages, a folder of two pages, two
  /// more pages (one a subpage) and a new page; four favorites.
  private func arcLibrary() -> (BrowserLibrary, Workspace) {
    let library = Fixture.library()
    let personal = Workspace(title: "Personal", icon: "🌿")
    library.addToWorkspaces(personal)
    library.addToWorkspaces(Workspace(title: "Work", icon: "💼"))
    library.addToWorkspaces(Workspace(title: "Design", icon: "paintbrush"))
    library.currentWorkspace = personal
    for (url, title) in [("https://github.com/", "GitHub"), ("https://linear.app/", "Linear"), ("https://www.notion.so/", "Notion")] {
      Fixture.tab(url, title: title, in: personal).pinned = true
    }
    let verge = Fixture.tab("https://www.theverge.com/", title: "The Verge", in: personal)
    let cooking = Fixture.tab("https://cooking.nytimes.com/", title: "NYT Cooking", in: personal)
    let folder = PageFolder(name: "Reading", icon: "📁")
    personal.insertFolder(folder)
    verge.setMembership(FolderMembership(folderID: folder.id))
    cooking.setMembership(FolderMembership(folderID: folder.id))
    let x = Fixture.tab("https://x.com/home", title: "Home / X", in: personal)
    Fixture.tab("https://x.com/notifications", title: "Notifications", in: personal, parent: x)
    Fixture.tab(BrowserTab.newPageURL.absoluteString, title: "New Page", in: personal)
    FolderLayout.normalize(personal)
    personal.primaryTab = verge
    for url in ["https://mail.google.com/", "https://calendar.google.com/", "https://web.whatsapp.com/", "https://open.spotify.com/"] {
      library.insertFavorite(BrowserTab(url: URL(string: url)!, title: ""), in: .shared)
    }
    return (library, personal)
  }

  func testLibrarySpec() throws {
    let (library, _) = arcLibrary()
    let spec = SetupPreviewSpec.library(library)
    XCTAssertEqual(spec.title, "Personal")
    XCTAssertEqual(spec.titleIcon, "🌿")
    XCTAssertEqual(spec.workspaces, ["🌿", "💼", "paintbrush"], "the current workspace first, lit")
    XCTAssertEqual(spec.favorites.count, BrowserLibrary.defaultFavoriteLimit, "six places")
    XCTAssertEqual(spec.favorites.compactMap { $0 }.count, 4, "the four applets, then two empty places")
    XCTAssertEqual(spec.favorites.first, .asset("gmail"), "a well-known site that never loaded: its bundled icon")
    XCTAssertEqual(spec.page, .newPage, "Dew's new page in the page area")

    XCTAssertEqual(spec.items.count, 7, "three locked pages, New Page, the folder, Home / X, its subpage")
    guard case let .page(icon, title, pinned, selected, child) = spec.items[0] else { return XCTFail("a page first") }
    XCTAssertEqual(icon, .asset("github"))
    XCTAssertEqual(title, "GitHub")
    XCTAssertTrue(pinned)
    XCTAssertFalse(selected)
    XCTAssertFalse(child)
    XCTAssertEqual(spec.items[3], .newPage, "New Page right under the locked pages; the workspace's own new page isn't a row")
    guard case let .folder(folderIcon, name, pages) = spec.items[4] else { return XCTFail("the folder after New Page") }
    XCTAssertEqual(folderIcon, "📁")
    XCTAssertEqual(name, "Reading")
    XCTAssertEqual(pages.count, 2)
    if case let .page(_, title, _, selected, _) = pages[0] {
      XCTAssertEqual(title, "The Verge")
      XCTAssertTrue(selected, "the page shown is selected")
    } else { XCTFail("a page in the folder") }
    if case let .page(_, title, _, _, child) = spec.items[6] {
      XCTAssertEqual(title, "Notifications")
      XCTAssertTrue(child, "a subpage")
    } else { XCTFail("the subpage") }
  }

  func testHighlightsFollowTheList() {
    let (library, _) = arcLibrary()
    let spec = SetupPreviewSpec.library(library)
    XCTAssertEqual(spec.highlights(for: [.workspaces, .favorites, .pinnedPages, .folders]),
                   [.workspaces(count: 3), .favorites, .pinned(rows: 3), .folder(at: 4, pages: 2)])
    XCTAssertEqual(spec.highlights(for: [.favorites]), [.favorites])
    XCTAssertEqual(SetupPreviewSpec.example.highlights(for: [.pinnedPages, .folders]), [.pinned(rows: 3), .folder(at: 4, pages: 3)],
                   "the example profile's locked pages and its trip folder")
  }

  /// The workspace row's sidebar has the Pinned section's line right before New Page: a folder under it moves down by
  /// the line's room, the pinned pages above it don't; with nothing pinned, "Drop here to lock" over the line takes room too.
  func testThePinnedLineMovesWhatsUnderIt() {
    var spec = SetupPreviewSpec.example
    XCTAssertNil(spec.pinLineIndex, "the column's sidebar has no line drawn")
    spec.workspaceRow = true
    XCTAssertEqual(spec.pinLineIndex, 3, "under the three locked pages")
    XCTAssertTrue(spec.pinsAboveLine)
    let line = SetupPreviewSpec.pinLineHeight + 2 * SetupPreviewSpec.pinLineRoomAround
    XCTAssertEqual(spec.lineRoom(for: .folder(at: 4, pages: 3)), line)
    XCTAssertEqual(spec.lineRoom(for: .pinned(rows: 3)), 0)
    XCTAssertEqual(SetupPreviewSpec.Highlight.folder(at: 4, pages: 3).rect(row: true, lineRoom: line).minY,
                   SetupPreviewSpec.Highlight.folder(at: 4, pages: 3).rect(row: true).minY + line)
    spec.items = [.newPage, .folder(icon: "✈️", name: "Lisbon trip", pages: [.page(icon: .dew, title: "Stays")]),
                  .page(icon: .dew, title: "The Verge")]
    XCTAssertEqual(spec.pinLineIndex, 0)
    XCTAssertFalse(spec.pinsAboveLine, "nothing locked")
    XCTAssertEqual(spec.pinLineRoom, line)
    spec.items = [.newPage]
    XCTAssertNil(spec.pinLineIndex, "nothing to be under a line")
  }

  func testPicksFillTheEmptyPlaces() {
    let (library, _) = arcLibrary()
    let spec = SetupPreviewSpec.library(library).withFavorites(adding: [.asset("slack"), .asset("notion"), .asset("figma")])
    XCTAssertEqual(spec.favorites.count, 6)
    XCTAssertEqual(Array(spec.favorites.suffix(2)), [.asset("slack"), .asset("notion")], "two places left: the first two picks")
  }

  /// Pick your apps' drop on the preview's places: two favorites already there (places 0 and 1), four places for picks.
  func testADroppedTileLandsInThePlaceItIsDroppedOn() {
    func drop(_ id: String, _ slot: Int, _ picks: [String], places: Int = 4) -> ([String], Int)? {
      SetupPickDrop.place(id, onSlot: slot, picks: picks, places: places).map { ($0.picks, $0.slot) }
    }
    let rows: [(String, String, Int, [String], ([String], Int)?)] = [
      ("on the first free place", "slack", 2, [], (["slack"], 2)),
      ("on a later free place: after the last pick, no gap", "slack", 5, ["gmail"], (["gmail", "slack"], 3)),
      ("on a pick's place: there, the picks after it moved along", "slack", 2, ["gmail", "figma"], (["slack", "gmail", "figma"], 2)),
      ("a pick moved to another pick's place", "figma", 2, ["gmail", "figma"], (["figma", "gmail"], 2)),
      ("a pick moved to a free place: after the others", "gmail", 5, ["gmail", "figma"], (["figma", "gmail"], 3)),
      ("a pick dropped on its own place: nothing moves", "figma", 3, ["gmail", "figma"], (["gmail", "figma"], 3)),
      ("on an applet that was there before setup", "slack", 1, [], nil),
      ("outside the six", "slack", 6, [], nil),
      ("a new pick with every place taken", "slack", 5, ["gmail", "figma", "notion", "linear"], nil),
    ]
    for (what, id, slot, picks, want) in rows {
      let got = drop(id, slot, picks)
      XCTAssertEqual(got?.0, want?.0, what)
      XCTAssertEqual(got?.1, want?.1, what)
    }
    XCTAssertEqual(drop("figma", 5, ["gmail", "figma", "notion", "linear"])?.0, ["gmail", "notion", "linear", "figma"],
                   "with every place taken, a pick still moves")
    XCTAssertNil(drop("slack", 0, [], places: 0), "no places at all")
  }

  func testExcludedFavoritesAreLeftOut() {
    let (library, _) = arcLibrary()
    let mail = library.favorites(for: library.currentWorkspace)[0]
    let spec = SetupPreviewSpec.library(library, excludingFavorites: [mail.id])
    XCTAssertEqual(spec.favorites.compactMap { $0 }.count, 3)
    XCTAssertEqual(spec.favorites.first, .asset("calendar"))
  }

  func testFreshLibraryShowsItsWorkspaceAndNewPage() {
    let library = Fixture.library()
    let home = Workspace(title: "Home", icon: "🏠")
    library.addToWorkspaces(home)
    library.currentWorkspace = home
    let spec = SetupPreviewSpec.library(library)
    XCTAssertEqual(spec.workspaces, ["🏠"])
    XCTAssertEqual(spec.items, [.newPage])
    XCTAssertEqual(spec.favorites, Array(repeating: nil, count: 6))
  }

  func testPagesShowTheirOwnIconOnceTheyHaveOne() {
    let (library, personal) = arcLibrary()
    let github = personal.tabs[0]
    github.faviconURL = URL(string: "https://github.githubassets.com/favicon.ico")
    let spec = SetupPreviewSpec.library(library)
    guard case let .page(icon, _, _, _, _) = spec.items[0] else { return XCTFail("a page first") }
    XCTAssertEqual(icon, .site(page: URL(string: "https://github.com/"), favicon: github.faviconURL), "the app's own favicon first")
    XCTAssertNil(SetupPreviewSpec.bundledFavicon(for: URL(string: "https://example.com/")))
    XCTAssertEqual(SetupPreviewSpec.bundledFavicon(for: URL(string: "https://www.theverge.com/tech")), "verge")
  }

  func testTagsMarkTheirParts() {
    let rail = SetupPreviewSpec.Highlight.workspaces(count: 3)
    XCTAssertEqual(rail.rect.height, 3 * 38 + 2 * 6 + 10, "the three spaces only, not the rail's +")
    let folder = SetupPreviewSpec.Highlight.folder(at: 3, pages: 2)
    XCTAssertEqual(folder.rect.height, 3 * SetupPreviewSpec.rowPitch + 2, "the folder's part hugs its card")
    XCTAssertEqual([SetupPreviewSpec.Highlight.favorites, rail, .pinned(rows: 3), folder].map(\.place),
                   ["Favorites", "Workspaces", "Pinned pages", "Folders"], "each tag names where it lands in Dew")
  }

  /// What comes over: an unticked kind leaves the picture, so the picture shows only what comes over.
  func testTheExampleKeepsOnlyWhatsTicked() throws {
    let example = SetupPreviewSpec.example
    XCTAssertEqual(example.keeping([.workspaces, .favorites, .pinnedPages, .folders]), example, "everything ticked: as it is")

    let noFolders = example.keeping([.workspaces, .favorites, .pinnedPages])
    XCTAssertFalse(noFolders.items.contains { if case .folder = $0 { return true } else { return false } }, "the folder goes")
    let selected = noFolders.items.compactMap { item -> String? in
      if case let .page(_, title, _, true, _) = item { return title } else { return nil }
    }
    XCTAssertEqual(selected.count, 1, "the folder's selected page stays, loose: the page shown keeps its row")

    let nothing = example.keeping([])
    XCTAssertEqual(nothing.favorites, Array(repeating: nil, count: example.favorites.count), "the favorites' places empty")
    XCTAssertEqual(nothing.workspaces, Array(example.workspaces.prefix(1)), "one workspace")
    XCTAssertFalse(nothing.items.contains { if case .page(_, _, true, _, _) = $0 { return true } else { return false } }, "no pinned pages")
    XCTAssertFalse(nothing.items.contains { if case .page(_, _, _, _, true) = $0 { return true } else { return false } },
                   "nothing of the sidebar: no page stays indented")
    XCTAssertTrue(nothing.highlights(for: []).isEmpty, "nothing tagged")
  }

  /// Browse in peace: the sidebar's selected row is the article on the page, just above New Page.
  func testTheArticleIsTheSelectedRow() throws {
    let article = SetupPreviewSpec.example.showingArticle(title: "Pastéis de nata at home", icon: .dew)
    XCTAssertEqual(article.page, .adDemo)
    XCTAssertEqual(article.items.count, SetupPreviewSpec.example.items.count + 1, "every other row stays")
    func selected(_ items: [SetupPreviewSpec.Item]) -> [String] {
      items.flatMap { item -> [String] in
        switch item {
        case let .page(_, title, _, isSelected, _): return isSelected ? [title] : []
        case let .folder(_, _, pages): return selected(pages)
        case .newPage: return []
        }
      }
    }
    XCTAssertEqual(selected(article.items), ["Pastéis de nata at home"], "only the article is selected (the example's Airbnb isn't)")
    let newPage = try XCTUnwrap(article.items.firstIndex(of: .newPage), "New Page stays")
    XCTAssertEqual(article.items[newPage - 1], .page(icon: .dew, title: "Pastéis de nata at home", selected: true), "the article above it")
  }

  /// Browse in peace's shortcut cards show the key the app shows for a new page in each mode, and the two differ.
  func testShortcutExamplesAreWhatEachModeShows() {
    let store = ShortcutStore(settings: CommandSettingsStore(persistence: InMemorySettingsPersistence()),
                              remappableOrder: CommandRegistry.standard.remappableOrder)
    for mode in ShortcutMappingMode.allCases {
      store.settings.settings.shortcutMappingMode = mode
      store.rebuild()
      XCTAssertEqual(store.hintShortcut(for: SetupShortcutExample.command(mode)), SetupShortcutExample.shortcut(mode), "\(mode)")
    }
    XCTAssertNotEqual(SetupShortcutExample.shortcut(.modern), SetupShortcutExample.shortcut(.classic))
  }

  func testLongListsFitTheWindow() {
    let items: [SetupPreviewSpec.Item] = (0..<30).map { .page(icon: .dew, title: "\($0)") }
    XCTAssertEqual(SetupPreviewSpec.fitting(items, height: 600).count, 16, "rows of 36 (the app's Default) in 600 points")
    let folder = SetupPreviewSpec.Item.folder(icon: nil, name: "F", pages: Array(items.prefix(20)))
    guard case let .folder(_, _, pages) = SetupPreviewSpec.fitting([folder], height: 600).first else { return XCTFail("the folder") }
    XCTAssertEqual(pages.count, 15, "a folder keeps the pages that fit under its row and card")
  }
}
