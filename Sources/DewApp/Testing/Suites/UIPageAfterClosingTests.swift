#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Marking the page on screen as done shows the next page loaded (a tester's report: closing pages one after the
/// other showed each next one blank or half drawn for 1-8 s while it loaded from nothing). The page after the one on
/// screen is a slow fixture page (its server answers after 2.5 s, as a heavy site's first load): without loading ahead it
/// shows blank that long; loaded ahead it's there at once. Both ways run, in that order; captures of each just after the
/// close.
extension UISuites {
  func addPageAfterClosingTests(_ s: E2ESuite) {
    s.test("page after closing: marking a page as done shows the next page already loaded (loaded ahead, hidden, unstamped); without it the next page loads from nothing",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      try await PageAfterClosingE2E.run(ctx)
    }
  }
}

@MainActor
enum PageAfterClosingE2E {
  static let serverDelay = 2500

  static func run(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let runtime = app.runtime
    let memoryIsShort = runtime.memoryIsShort, sinceLastInput = runtime.sinceLastInput, loadsAhead = runtime.loadsPageAfterClosing
    ctx.log("memory short on this Mac now: \(memoryIsShort())")
    // The flow, whatever this Mac's memory says and with the person's input long past (the run drives the app without
    // input; both gates have unit tests).
    runtime.memoryIsShort = { false }
    runtime.sinceLastInput = { 60 }
    ctx.onCleanup {
      runtime.loadsPageAfterClosing = loadsAhead
      runtime.memoryIsShort = memoryIsShort
      runtime.sinceLastInput = sinceLastInput
    }
    let cold = try await arm(ctx, d, w, app, loadsAhead: false)
    let ahead = try await arm(ctx, d, w, app, loadsAhead: true)
    ctx.metric("close.next_page_ready.cold", cold * 1000)
    ctx.metric("close.next_page_ready.ahead", ahead * 1000)
    ctx.expect(cold * 1000 >= Double(serverDelay) - 100, "without loading ahead the next page waits for its server",
               String(format: "%.0f ms", cold * 1000))
    ctx.expect(ahead < 0.3, "loaded ahead it's there at once", String(format: "%.0f ms", ahead * 1000))
  }

  /// Seconds from marking the page on screen as done until the next page is loaded and shown.
  private static func arm(_ ctx: E2EContext, _ d: any E2EShellDriving, _ w: NSWindow, _ app: AppState,
                          loadsAhead: Bool) async throws -> TimeInterval {
    let runtime = app.runtime
    runtime.loadsPageAfterClosing = loadsAhead
    let label = loadsAhead ? "ahead" : "cold"
    let slow = { (title: String) in try ctx.fixture("/slow", ["ms": "\(serverDelay)", "title": title]) }
    let tree = try await ctx.workspace(d, "Next \(label)", tree: [("first", []), ("next", []), ("after", [])],
                                       urls: [try ctx.fixture("/nav/a.html"), try slow("Next page"), try slow("After it")])
    let first = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: tree["first"])!), "first page")
    let next = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: tree["next"])!), "next page")
    let after = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: tree["after"])!), "page after it")
    ctx.expect(runtime.browser(for: next) == nil && runtime.browser(for: after) == nil, "\(label): the other pages aren't loaded")
    let stamp = next.lastAccessed
    await d.e2eSelectTab(id: tree["first"])
    _ = try await ctx.readyBrowser(d, w, tree["first"])
    ctx.expect(runtime.browser(for: next) == nil, "\(label): nothing loads ahead while the page on screen loads")
    // The page on screen stays as it is: the 2 s wait, then the next page's load.
    try await ctx.waitUntil("\(label): the next page is the one after the page on screen", timeout: 10) {
      runtime.nextUpTabIDs == [next.id]
    }
    if loadsAhead {
      try await ctx.waitUntil("loaded ahead, hidden", timeout: 10 + Double(serverDelay) / 1000) {
        runtime.browser(for: next).map { !$0.state.isLoading && $0.state.url?.path == "/slow" } == true
      }
      ctx.expect(runtime.browser(for: after) == nil, "only the next page")
      ctx.expect(next.lastAccessed == stamp, "not stamped as used")
    } else {
      await ctx.sleep(2.5 + Double(serverDelay) / 1000 + 1)
      ctx.expect(runtime.browser(for: next) == nil, "cold: not loaded")
    }

    let closed = Date()
    app.actions.removeTab(first)
    ctx.expect(app.currentWorkspace?.primaryTab === next, "\(label): the next page is shown")
    var ready: Date?
    let shot = Task { @MainActor in
      await ctx.sleep(0.4)
      ctx.capture(w, "page-after-closing-\(label)-0.4s")
    }
    try await ctx.waitUntil("\(label): the next page loaded and shown", timeout: 20) {
      guard ready == nil else { return true }
      guard let browser = runtime.browser(for: next), !browser.state.isLoading, browser.state.url?.path == "/slow",
            next.liveState.startedFirstLoad, runtime.visibleTabIDs.contains(next.id) else { return false }
      ready = Date()
      return true
    }
    await shot.value
    let took = try ctx.unwrap(ready, "ready").timeIntervalSince(closed)
    ctx.log("\(label): next page ready \(Int(took * 1000)) ms after the close")
    return took
  }
}
