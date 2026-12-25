import GRDB
import XCTest
@testable import DewCore

/// Folders saved with their workspace (`WorkspaceRecord.folders`) and each page's folder and divider (`TabRecord`).
@MainActor
final class FolderPersistenceTests: XCTestCase {
  func testFoldersDividersAndPagesComeBackAfterARelaunch() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let ws = Fixture.workspace("W", in: library)
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    let b = Fixture.tab("https://b.com", title: "b", in: ws)
    let b1 = Fixture.tab("https://b.com/1", title: "b1", in: ws, parent: b)
    let side = Fixture.tab("https://s.com", title: "s", in: ws)
    let folder = PageFolder(name: "Projects", icon: "📁", isCollapsed: true)
    ws.insertFolder(folder)
    let divider = PageDivider(name: "Reading", icon: "book", isCollapsed: true)
    folder.insertDivider(divider, at: 0)
    let later = PageDivider(name: "Later")
    folder.insertDivider(later, at: 1)
    let empty = PageFolder(name: "Empty")
    ws.insertFolder(empty)
    b.setMembership(FolderMembership(folderID: folder.id, dividerID: divider.id))
    side.setMembership(FolderMembership(folderID: folder.id))
    side.displayInSideView = true
    FolderLayout.normalize(ws)
    await store.waitForWrites()

    let restored = try XCTUnwrap(try SessionStore.loadLibrary(from: db).workspace(withID: ws.id))
    XCTAssertEqual(restored.folders.map(\.id), [folder.id, empty.id])
    let f = restored.folders[0]
    XCTAssertEqual(f.name, "Projects")
    XCTAssertEqual(f.icon, "📁")
    XCTAssertTrue(f.isCollapsed)
    XCTAssertEqual(f.dividers.map(\.id), [divider.id, later.id])
    XCTAssertEqual(f.dividers[1].anchor, FolderAnchor(after: b.id), "an empty divider keeps its place")
    XCTAssertEqual(f.dividers[0].icon, "book")
    XCTAssertTrue(f.dividers[0].isCollapsed)
    XCTAssertEqual(restored.folders[1].anchor, empty.anchor, "an empty folder keeps its place")
    XCTAssertEqual(FolderLayout.pages(in: f).map(\.id), [b.id, b1.id])
    XCTAssertEqual(restored.tabs.first { $0.id == b1.id }?.dividerID, divider.id, "a subpage with its page")
    XCTAssertEqual(restored.tabs.first { $0.id == side.id }?.folderID, folder.id, "a split screen page keeps its folder")
    _ = a
  }

  /// A folder moved to another workspace (`BrowserActions.moveFolder`) is there after a relaunch: its record names the
  /// new workspace, its dividers stay its own, its pages are in it there.
  func testAFolderMovedToAnotherWorkspaceIsThereAfterARelaunch() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let ws = Fixture.workspace("W", in: library)
    let other = Fixture.workspace("Other", in: library)
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    let b = Fixture.tab("https://b.com", title: "b", in: ws)
    Fixture.tab("https://c.com", title: "c", in: ws)
    let folder = PageFolder(name: "Projects", icon: "📁", isCollapsed: true)
    ws.insertFolder(folder)
    let divider = PageDivider(name: "Reading")
    folder.insertDivider(divider, at: 0)
    a.setMembership(FolderMembership(folderID: folder.id))
    b.setMembership(FolderMembership(folderID: folder.id, dividerID: divider.id))
    FolderLayout.normalize(ws)
    await store.waitForWrites()
    let actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("folders-"))!),
                                 effects: RecordingEffects())
    XCTAssertTrue(actions.moveFolder(folder, to: other))
    await store.waitForWrites()

    let restored = try SessionStore.loadLibrary(from: db)
    let w = try XCTUnwrap(restored.workspace(withID: ws.id))
    let o = try XCTUnwrap(restored.workspace(withID: other.id))
    XCTAssertTrue(w.folders.isEmpty)
    XCTAssertEqual(o.folders.map(\.id), [folder.id])
    let f = o.folders[0]
    XCTAssertTrue(f.isCollapsed)
    XCTAssertEqual(f.dividers.map(\.id), [divider.id])
    XCTAssertEqual(FolderLayout.pages(in: f).map(\.id), [a.id, b.id])
    XCTAssertEqual(FolderLayout.pages(under: f.dividers[0]).map(\.id), [b.id])
    XCTAssertEqual(w.tabs.map(\.title), ["c"])
  }

  func testAnIncognitoWorkspaceKeepsItsFolders() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let ws = Fixture.workspace("Secret", in: library)
    ws.isPrivate = true
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    let folder = PageFolder(name: "F")
    ws.insertFolder(folder)
    a.setMembership(FolderMembership(folderID: folder.id))
    await store.waitForWrites()
    let restored = try XCTUnwrap(try SessionStore.loadLibrary(from: db).workspace(withID: ws.id))
    XCTAssertEqual(restored.folders.map(\.name), ["F"], "where its pages are: kept like their order")
    XCTAssertEqual(restored.tabs.first?.folderID, folder.id)
  }

  func testLoadingDropsFoldersAPageNamesThatArentThere() async throws {
    let db = try AppDatabase.inMemory()
    let library = BrowserLibrary()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let ws = Fixture.workspace("W", in: library)
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    a.setMembership(FolderMembership(folderID: UUID()))
    await store.waitForWrites()
    let restored = try XCTUnwrap(try SessionStore.loadLibrary(from: db).workspace(withID: ws.id))
    XCTAssertNil(restored.tabs.first?.folderID)
  }
}
