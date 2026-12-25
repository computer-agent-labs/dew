import AppKit
import XCTest
@testable import DewCore

/// Preferences › Advanced "Preview URL" (`LinkPreview`): the text of the pill, where it sits, and the hovered
/// link reaching the tab's live state.
@MainActor
final class LinkPreviewTests: XCTestCase {
  private func texts(_ link: String, page: String? = "https://example.com/docs", _ modifiers: ShortcutModifiers = []) -> [String] {
    LinkPreview.segments(link: URL(string: link)!, page: page.flatMap(URL.init(string:)), modifiers: modifiers).map(\.text)
  }

  func testOriginPathQueryAndFragment() {
    XCTAssertEqual(texts("https://github.com/dewbrowser/app/pulls?q=is%3Aopen#top"),
                   ["https://github.com", "/dewbrowser/app", "/pulls", "?q=is:open", "#top"], "decoded query (URLComponents.query)")
    XCTAssertEqual(texts("https://github.com/"), ["https://github.com"])
    XCTAssertEqual(texts("https://github.com"), ["https://github.com"])
    XCTAssertEqual(texts("https://news.ycombinator.com/item"), ["https://news.ycombinator.com", "/item"])
    let segments = LinkPreview.segments(link: URL(string: "https://a.com/x/y/z?long=query")!, page: nil)
    XCTAssertEqual(segments[0].style, .emphasis)
    XCTAssertEqual(segments[1].truncation, .middle, "the directory shrinks from the middle")
    XCTAssertEqual(segments.last?.truncation, .tail, "the query shrinks from the end, first")
    XCTAssertGreaterThan(segments.last!.shrinkPriority, segments[1].shrinkPriority)
  }

  func testMailtoAndSamePageFragment() {
    XCTAssertEqual(texts("mailto:hello@dewbrowser.com"), ["Send email to ", "hello@dewbrowser.com"])
    XCTAssertEqual(texts("https://example.com/docs#install"), ["Go to ", "#install", " on this page"])
    XCTAssertEqual(texts("https://example.com/docs#install", .command), ["Go to ", "#install", " on this page", " as a subpage"])
    XCTAssertEqual(texts("https://example.com/docs#install", page: "https://example.com/docs#top"), ["Go to ", "#install", " on this page"],
                   "the page's own fragment doesn't count")
    XCTAssertEqual(texts("https://example.com/docs2#install"), ["https://example.com", "/docs2", "#install"],
                   "another page whose URL starts with this one's")
    XCTAssertEqual(texts("https://example.com/docs?a=1#install"), ["https://example.com", "/docs", "?a=1", "#install"], "another query")
    XCTAssertEqual(texts("https://example.com/docs"), ["https://example.com", "/docs"], "same page, no fragment")
  }

  func testModifiersNameWhereTheLinkOpens() {
    XCTAssertEqual(texts("https://a.com/b", .command).last, " as a subpage")
    XCTAssertEqual(texts("https://a.com/b", .shift).last, " as a side page")
    XCTAssertEqual(texts("https://a.com/b", [.command, .shift]).last, " as a subpage", "⌘ wins")
  }

  func testPillMovesRightWhenThePointerIsInTheBottomLeftCorner() {
    let size = CGSize(width: 1000, height: 800)
    XCTAssertTrue(LinkPreview.movesRight(pointer: CGPoint(x: 100, y: 780), in: size))
    XCTAssertFalse(LinkPreview.movesRight(pointer: CGPoint(x: 100, y: 700), in: size), "above the 40 pt strip")
    XCTAssertFalse(LinkPreview.movesRight(pointer: CGPoint(x: 600, y: 780), in: size), "right half")
    XCTAssertFalse(LinkPreview.movesRight(pointer: nil, in: size))
  }

  func testHoveredLinkReachesTheTab() throws {
    let engine = MockBrowserEngine(loadDuration: .zero)
    let library = BrowserLibrary()
    let ws = Workspace(title: "W")
    library.addToWorkspaces(ws)
    library.currentWorkspace = ws
    let prefs = Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("link-"))!)
    XCTAssertFalse(prefs.showLinksOnHover, "default: off")
    let actions = BrowserActions(library: library, preferences: prefs)
    let runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: prefs, history: nil)
    let tab = try XCTUnwrap(actions.createTab(in: ws, url: URL(string: "https://example.com")!, switchToTab: true))
    runtime.ensureBrowser(for: tab)
    let handle = try XCTUnwrap(runtime.browser(for: tab) as? MockBrowserHandle)
    handle.simulateHoverLink(URL(string: "https://dewbrowser.com/about"))
    XCTAssertEqual(tab.liveState.hoveredLinkURL?.absoluteString, "https://dewbrowser.com/about")
    handle.simulateHoverLink(nil)
    XCTAssertNil(tab.liveState.hoveredLinkURL)
  }
}
