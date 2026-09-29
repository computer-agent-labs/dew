import XCTest
@testable import DewCore

/// Preferences › External links + Websites › External links: where a link opened from another app goes.
@MainActor
final class ExternalLinkPlanTests: XCTestCase {
  private var library: BrowserLibrary!
  private var shared: Workspace!
  private var work: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    shared = Fixture.sharedWithMe(in: library)
    work = Fixture.workspace("Work", in: library)
  }

  private func plan(_ url: String) -> OpenInWorkspaceUseCase.Plan {
    OpenInWorkspaceUseCase.externalLinkPlan(for: URL(string: url), in: library)
  }

  func testDefaultsMiniWindowInSharedWithMe() {
    let p = plan("https://example.com/a")
    XCTAssertFalse(p.closePopOut)
    XCTAssertTrue(p.targetWorkspace === shared)
  }

  func testDefaultRowFromTheExternalLinksTab() {
    library.defaultPagePreference.popOutSetting = .off
    library.defaultPagePreference.openInWorkspace = .workspace(workspaceId: work.id.uuidString)
    let p = plan("https://example.com")
    XCTAssertTrue(p.closePopOut, "Preview links in mini-window off: main window")
    XCTAssertTrue(p.targetWorkspace === work)
  }

  func testSiteRowWinsAndFallsBackPerSetting() {
    library.defaultPagePreference.popOutSetting = .off
    let site = PagePreference(host: "github.com")
    site.zoomFactor = 1.25   // a row for another reason: pop-out / workspace inherit
    library.addPagePreference(site)
    let inherited = plan("https://www.github.com/x")
    XCTAssertTrue(inherited.closePopOut, "the site row inherits the default's pop-out setting (the redirect rule didn't)")
    site.popOutSetting = .on
    site.openInWorkspace = .workspace(workspaceId: work.id.uuidString)
    let own = plan("https://github.com")
    XCTAssertFalse(own.closePopOut)
    XCTAssertTrue(own.targetWorkspace === work)
  }

  func testMissingWorkspaceFallsBackToSharedWithMe() {
    library.defaultPagePreference.openInWorkspace = .workspace(workspaceId: UUID().uuidString)
    XCTAssertTrue(plan("https://example.com").targetWorkspace === shared)
  }
}
