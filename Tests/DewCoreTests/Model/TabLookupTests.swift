import XCTest
@testable import DewCore

/// `BrowserLibrary.tab(withID:)` remembers the page it found; what it gives must always be what a walk of every workspace
/// (then the favorites) would give.
@MainActor
final class TabLookupTests: XCTestCase {
  private var library: BrowserLibrary!
  private var ws: Workspace!
  private var other: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    ws = Fixture.workspace("W", in: library)
    other = Fixture.workspace("O", in: library)
  }

  private func walk(_ id: UUID) -> BrowserTab? {
    for w in library.workspaces { if let t = w.tabs.first(where: { $0.id == id }) { return t } }
    for set in library.favoriteSets.values { if let t = set.first(where: { $0.id == id }) { return t } }
    return nil
  }

  func testFindsAPageAndAgainFromMemory() {
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    XCTAssertTrue(library.tab(withID: a.id) === a)
    XCTAssertTrue(library.tab(withID: a.id) === a)
  }

  func testAPageMovedToAnotherWorkspaceIsStillFound() {
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    _ = library.tab(withID: a.id)
    other.addToTabs(a)
    XCTAssertTrue(library.tab(withID: a.id) === a)
    XCTAssertTrue(a.workspace === other)
  }

  func testARemovedPageIsNotFound() {
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    _ = library.tab(withID: a.id)
    ws.removeFromTabs(a)
    XCTAssertNil(library.tab(withID: a.id))
    XCTAssertNil(walk(a.id))
  }

  func testAPageOfAnArchivedWorkspaceIsNotFound() {
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    _ = library.tab(withID: a.id)
    library.removeFromWorkspaces(ws)
    library.addToArchivedWorkspaces(ws)
    XCTAssertNil(library.tab(withID: a.id), "archived pages stay out, as the walk leaves them out")
    XCTAssertNil(walk(a.id))
  }

  func testAFavoriteIsFoundAndAnUnfavoritedOneWhereItWent() {
    let a = Fixture.tab("https://a.com", title: "a", in: ws)
    ws.removeFromTabs(a)
    library.insertFavorite(a, in: .shared)
    XCTAssertTrue(library.tab(withID: a.id) === a)
    library.removeFavorite(a)
    other.addToTabs(a)
    XCTAssertTrue(library.tab(withID: a.id) === a)
    XCTAssertTrue(walk(a.id) === a)
  }

  func testAgreesWithTheWalkThroughManyChanges() {
    var tabs: [BrowserTab] = []
    for i in 0..<30 { tabs.append(Fixture.tab("https://\(i).com", title: "\(i)", in: i % 2 == 0 ? ws : other)) }
    for (i, t) in tabs.enumerated() {
      _ = library.tab(withID: t.id)
      switch i % 3 {
      case 0:
        let target: Workspace = t.workspace === ws ? other : ws
        target.addToTabs(t)
      case 1: t.workspace?.removeFromTabs(t)
      default: break
      }
    }
    for (i, t) in tabs.enumerated() { XCTAssertTrue(library.tab(withID: t.id) === walk(t.id), "page \(i)") }
  }
}
