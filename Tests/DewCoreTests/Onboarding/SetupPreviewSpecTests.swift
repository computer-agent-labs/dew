import XCTest
@testable import DewCore

/// The setup card's app preview, built from the user's library (after an import, or Start fresh).
@MainActor
final class SetupPreviewSpecTests: XCTestCase {
  /// An Arc import as it lands: three workspaces, the first current, with three locked pages, a folder of two pages, two
  /// more pages (one a subpage) and a new page; four applets.
  private func arcLibrary() -> (BrowserLibrary, Workspace) {
    let library = Fixture.library()
    let personal = Workspace(title: "Personal", icon: "🌿")
    library.addToWorkspaces(personal)
    library.addToWorkspaces(Workspace(title: "Work", icon: "💼"))
    library.addToWorkspaces(Workspace(title: "Design", icon: "paintbrush"))
    library.currentWorkspace = personal
    for (url, title) in [("https://github.com/", "GitHub"), ("https://linear.app/", "Linear"), ("https://www.notion.so/", "Notion")] {
      Fixture.tab(url, title: title, in: personal).locked = true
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
      library.insertApplet(BrowserTab(url: URL(string: url)!, title: ""), in: .shared)
    }
    return (library, personal)
  }

  func testLibrarySpec() throws {
    let (library, _) = arcLibrary()
    let spec = SetupPreviewSpec.library(library)
    XCTAssertEqual(spec.title, "Personal")
    XCTAssertEqual(spec.titleIcon, "🌿")
    XCTAssertEqual(spec.workspaces, ["🌿", "💼", "paintbrush"], "the current workspace first, lit")
    XCTAssertEqual(spec.applets.count, BrowserLibrary.maxApplets, "six places")
    XCTAssertEqual(spec.applets.compactMap { $0 }.count, 4, "the four applets, then two empty places")
    XCTAssertEqual(spec.applets.first, .asset("gmail"), "a well-known site that never loaded: its bundled icon")
    XCTAssertEqual(spec.page, .newPage, "Dew's new page in the page area")

    XCTAssertEqual(spec.items.count, 7, "three locked pages, the folder, Home / X, its subpage, then New Page")
    guard case let .page(icon, title, locked, selected, child) = spec.items[0] else { return XCTFail("a page first") }
    XCTAssertEqual(icon, .asset("github"))
    XCTAssertEqual(title, "GitHub")
    XCTAssertTrue(locked)
    XCTAssertFalse(selected)
    XCTAssertFalse(child)
    guard case let .folder(folderIcon, name, pages) = spec.items[3] else { return XCTFail("the folder fourth") }
    XCTAssertEqual(folderIcon, "📁")
    XCTAssertEqual(name, "Reading")
    XCTAssertEqual(pages.count, 2)
    if case let .page(_, title, _, selected, _) = pages[0] {
      XCTAssertEqual(title, "The Verge")
      XCTAssertTrue(selected, "the page shown is selected")
    } else { XCTFail("a page in the folder") }
    if case let .page(_, title, _, _, child) = spec.items[5] {
      XCTAssertEqual(title, "Notifications")
      XCTAssertTrue(child, "a subpage")
    } else { XCTFail("the subpage") }
    XCTAssertEqual(spec.items.last, .newPage, "the list ends with New Page; the workspace's own new page isn't a row")
  }

  func testHighlightsFollowTheList() {
    let (library, _) = arcLibrary()
    let spec = SetupPreviewSpec.library(library)
    XCTAssertEqual(spec.highlights(for: [.workspaces, .applets, .lockedPages, .folders]),
                   [.workspaces(count: 3), .applets, .locked(rows: 3), .folder(at: 3, pages: 2)])
    XCTAssertEqual(spec.highlights(for: [.applets]), [.applets])
    XCTAssertEqual(SetupPreviewSpec.example.highlights(for: [.lockedPages, .folders]), [.locked(rows: 3), .folder(at: 3, pages: 3)],
                   "the example profile's locked pages and its trip folder")
  }

  func testPicksFillTheEmptyPlaces() {
    let (library, _) = arcLibrary()
    let spec = SetupPreviewSpec.library(library).withApplets(adding: [.asset("slack"), .asset("notion"), .asset("figma")])
    XCTAssertEqual(spec.applets.count, 6)
    XCTAssertEqual(Array(spec.applets.suffix(2)), [.asset("slack"), .asset("notion")], "two places left: the first two picks")
  }

  func testExcludedAppletsAreLeftOut() {
    let (library, _) = arcLibrary()
    let mail = library.applets(for: library.currentWorkspace)[0]
    let spec = SetupPreviewSpec.library(library, excludingApplets: [mail.id])
    XCTAssertEqual(spec.applets.compactMap { $0 }.count, 3)
    XCTAssertEqual(spec.applets.first, .asset("calendar"))
  }

  func testFreshLibraryShowsItsWorkspaceAndNewPage() {
    let library = Fixture.library()
    let home = Workspace(title: "Home", icon: "🏠")
    library.addToWorkspaces(home)
    library.currentWorkspace = home
    let spec = SetupPreviewSpec.library(library)
    XCTAssertEqual(spec.workspaces, ["🏠"])
    XCTAssertEqual(spec.items, [.newPage])
    XCTAssertEqual(spec.applets, Array(repeating: nil, count: 6))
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

  func testRingsHoldTheirPartsAndBadgesTouchThem() {
    let rail = SetupPreviewSpec.Highlight.workspaces(count: 3)
    XCTAssertEqual(rail.rect.height, 3 * 38 + 2 * 6 + 10, "the three spaces only, not the rail's +")
    XCTAssertEqual(rail.badgeCenter.y, rail.rect.maxY + 13, "hanging from the rail's foot")
    let applets = SetupPreviewSpec.Highlight.applets
    XCTAssertEqual(applets.badgeCenter, CGPoint(x: applets.rect.midX, y: applets.rect.minY), "on the applets' top edge")
    let locked = SetupPreviewSpec.Highlight.locked(rows: 3)
    XCTAssertEqual(locked.badgeCenter, CGPoint(x: locked.rect.minX - 8, y: locked.rect.midY), "on its left edge, at its middle")
    let folder = SetupPreviewSpec.Highlight.folder(at: 3, pages: 2)
    XCTAssertEqual(folder.rect.height, 40 + 2 * 40 + 2, "the folder's ring hugs its card")
  }

  func testLongListsFitTheWindow() {
    let items: [SetupPreviewSpec.Item] = (0..<30).map { .page(icon: .dew, title: "\($0)") }
    XCTAssertEqual(SetupPreviewSpec.fitting(items, height: 600).count, 15, "rows of 40 in 600 points")
    let folder = SetupPreviewSpec.Item.folder(icon: nil, name: "F", pages: Array(items.prefix(20)))
    guard case let .folder(_, _, pages) = SetupPreviewSpec.fitting([folder], height: 600).first else { return XCTFail("the folder") }
    XCTAssertEqual(pages.count, 13, "a folder keeps the pages that fit under its row and card")
  }

  // MARK: Variant C's note while macOS asks

  private let window = SetupPreviewSpec.windowSize
  private let noteSize = CGSize(width: 270, height: 54)

  private func noteRect(_ center: CGPoint) -> CGRect {
    CGRect(x: center.x - noteSize.width / 2, y: center.y - noteSize.height / 2, width: noteSize.width, height: noteSize.height)
  }

  func testNoteSitsBesideThePromptWhereMacOS26PutsIt() {
    // A test Mac (1600 × 1000): the prompt at 670,183 260 × 282, the preview drawn at 728,222, 0.593 of its size.
    let scale = 0.593
    let prompt = CGRect(x: (670 - 728) / scale, y: (183 - 222) / scale, width: 260 / scale, height: 282 / scale)
    let note = SetupPreviewSpec.MacOSAsking.note(size: window, noteSize: noteSize, prompt: prompt)
    XCTAssertFalse(noteRect(note.center).intersects(prompt), "never under the prompt")
    XCTAssertTrue(CGRect(origin: .zero, size: window).contains(noteRect(note.center)))
    XCTAssertGreaterThan(note.center.x, prompt.maxX, "to its right, where there's room")
    XCTAssertEqual(note.angle, .pi, accuracy: 0.05, "pointing left, at it")
  }

  func testNoteWithNoPromptSeenSitsAtTheTopPointingUp() {
    let note = SetupPreviewSpec.MacOSAsking.note(size: window, noteSize: noteSize, prompt: nil)
    XCTAssertEqual(note.center.x, window.width / 2)
    XCTAssertLessThan(note.center.y, window.height / 4)
    XCTAssertEqual(note.angle, -.pi / 2)
  }

  func testNoteForAPromptOffTheWindowGoesToTheEdgeTowardIt() {
    let prompt = CGRect(x: 300, y: -500, width: 260, height: 280)
    let note = SetupPreviewSpec.MacOSAsking.note(size: window, noteSize: noteSize, prompt: prompt)
    XCTAssertTrue(CGRect(origin: .zero, size: window).contains(noteRect(note.center)))
    XCTAssertLessThan(note.center.y, window.height / 4, "at the top, toward it")
    XCTAssertLessThan(note.angle, 0, "pointing up")
  }

  func testNoteForAPromptFillingTheWindowStillFitsInside() {
    let prompt = CGRect(x: -100, y: -100, width: 1100, height: 1100)
    let note = SetupPreviewSpec.MacOSAsking.note(size: window, noteSize: noteSize, prompt: prompt)
    XCTAssertTrue(CGRect(origin: .zero, size: window).contains(noteRect(note.center)))
  }
}
