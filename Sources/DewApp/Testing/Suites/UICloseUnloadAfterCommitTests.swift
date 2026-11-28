#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import QuartzCore
import DewCore
import DewEngine

private final class Passes { var armed = false; var count = 0; var shownAt: Int?; var closesBefore: [Int] = []; var closesAfter: [Int] = [] }

/// A closed page's browser closes after the window's commit that shows the next page
/// (`TabRuntime.unload(_:afterCommit:)`), so its teardown in Chromium's message pump doesn't run before that frame.
/// The closed page is hidden and muted at once; Undo before the close makes a browser of its own, never closed by it.
/// `DEW_CLOSE_UNLOAD_NOW=1` (or an earlier switch of the lane): closed in the close, as before; then the order is
/// logged, not checked.
extension UISuites {
  func addCloseUnloadAfterCommitTests(_ s: E2ESuite) {
    s.test("close: D on a playing video page shows the next page by the first commit, closes its browser only after it, leaves no sound; Z brings it back",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.env.ensureForeground(w)
      let runtime = app.runtime
      let (done, undo) = try Self.doneAndUndoKeys(ctx, app)
      let t = try await ctx.workspace(d, "Close after commit", tree: [("player", []), ("next", [])],
                                      urls: [try ctx.fixture("/media/session.html", ["mode": "video"]), try ctx.fixture("/tab", ["n": "next"])])
      let player = try ctx.unwrap(UUID(uuidString: t["player"]).flatMap(app.findTab), "the video page")
      let next = try ctx.unwrap(UUID(uuidString: t["next"]).flatMap(app.findTab), "the next page")
      // The next page is loaded too: its view can be attached at once (a cold page's would be made first).
      await d.e2eSelectTab(id: t["next"])
      _ = try await ctx.readyBrowser(d, w, t["next"])
      await d.e2eSelectTab(id: t["player"])
      let browser = try await ctx.readyBrowser(d, w, t["player"])
      try await ctx.waitUntil("the video page shown", timeout: 3) { app.displayedPrimaryTab === player }
      _ = try await ctx.js(browser, "document.getElementById('play').click(), true", userGesture: true)
      try await ctx.waitUntil("the video plays, heard", timeout: 10) {
        player.liveState.mediaSession?.isPlaying == true && player.liveState.isAudible
      }
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      let pagesBefore = try ctx.unwrap(DewEngineBootstrap.openPageCount(app.engine), "the engine's open pages")

      // Just before each commit of the window (order 1,999,999, before Core Animation's): whether the next page is
      // selected, displayed and attached, and how many closes had run. Just after the runtime's own observer
      // (2,000,002): how many had run by then. Counted from D on: the wait before D has run-loop passes of its own,
      // which would use up the eight.
      let passes = Passes()
      @MainActor func nextAttached() -> Bool {
        guard app.mainPaneTab === next, app.displayedPrimaryTab === next, let view = runtime.browser(for: next)?.view else { return false }
        return view.window === w && !view.isHiddenOrHasHiddenAncestor
      }
      let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
      let before = CFRunLoopObserverCreateWithHandler(nil, activities, true, 1_999_999) { _, _ in
        MainActor.assumeIsolated {
          guard passes.armed, passes.count < 8 else { return }
          passes.count += 1
          passes.closesBefore.append(runtime.closesRunAfterCommit)
          if passes.shownAt == nil, nextAttached() { passes.shownAt = passes.count }
        }
      }
      let after = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_002) { _, _ in
        MainActor.assumeIsolated {
          guard passes.closesAfter.count < passes.count else { return }
          passes.closesAfter.append(runtime.closesRunAfterCommit)
        }
      }
      let observers = [before, after]
      for o in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes) }
      ctx.onCleanup { for o in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) } }

      await ctx.sleep(0.15)   // past the selection's 0.1 s: D's refresh is a next-turn one
      let closesAtStart = runtime.closesRunAfterCommit
      passes.armed = true
      LagInput.pressNow(done, in: w)
      try await ctx.waitUntil("the next page shown", timeout: 3, poll: 0.002) { passes.shownAt != nil }
      try await ctx.waitUntil("the closed page's browser closed in the engine", timeout: 5) {
        runtime.closesWaitingForCommit == 0 && DewEngineBootstrap.openPageCount(app.engine) == pagesBefore - 1
      }
      for o in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) }
      ctx.expect(player.liveState.pendingDeletion, "D marked the video page as done")
      let late = !SidebarDragFixes.closeUnloadsNow
      let shownAt = passes.shownAt ?? 0
      let closesBeforeShown = shownAt > 0 ? passes.closesBefore[shownAt - 1] - closesAtStart : -1
      let closesAfterShown = shownAt > 0 && passes.closesAfter.count >= shownAt ? passes.closesAfter[shownAt - 1] - closesAtStart : -1
      ctx.log("next page attached at commit \(shownAt); closes run before it \(closesBeforeShown), right after it \(closesAfterShown); "
              + "before each commit \(passes.closesBefore.map { $0 - closesAtStart }), after \(passes.closesAfter.map { $0 - closesAtStart })"
              + (late ? "" : " (DEW_CLOSE_UNLOAD_NOW: closed in the close, as before)"))
      if late {
        ctx.expectEqual(passes.shownAt, 1, "the next page is selected, displayed and attached by the key's first commit")
        ctx.expectEqual(closesBeforeShown, 0, "the closed page's browser wasn't closed before that commit")
        ctx.expectEqual(closesAfterShown, 1, "and was closed right after it, in the same pass")
      }
      // No sound after: the page, its media card and the engine have nothing of it.
      await ctx.sleep(0.5)
      ctx.expect(!player.liveState.isAudible && player.liveState.mediaSession == nil, "the closed page isn't heard")
      ctx.expect(!runtime.mediaSessionPages.tabIDs.contains(player.id), "no media session left for it")
      ctx.expect(app.nowPlaying.card?.id != player.id, "no player card for it")
      ctx.expect(!(app.currentWorkspace?.tabs ?? []).contains { $0.liveState.isAudible }, "nothing in the workspace is heard")

      // Z: back in its place, shown, with a browser of its own.
      await LagInput.press(undo, in: w)
      try await ctx.waitUntil("Z brings the page back, shown", timeout: 5) {
        !player.liveState.pendingDeletion && app.mainPaneTab === player && app.displayedPrimaryTab === player
          && runtime.browser(for: player) != nil
      }
      _ = try await ctx.readyBrowser(d, w, t["player"])

      // D and Z in one turn, before the commit: the reopened page keeps the browser it got, the old one alone closes.
      await ctx.sleep(0.3)
      let pagesWithIt = try ctx.unwrap(DewEngineBootstrap.openPageCount(app.engine), "the engine's open pages")
      app.actions.removeTab(player)
      let waiting = runtime.closesWaitingForCommit
      app.undo()
      ctx.expect(!late || runtime.closesWaitingForCommit == 1, "the close waits for the commit, Z or not",
                 "\(waiting) waiting after D, \(runtime.closesWaitingForCommit) after Z")
      ctx.expect(!player.liveState.pendingDeletion, "Z reopened it at once")
      try await ctx.waitUntil("the old browser closed, the reopened page has its own", timeout: 5) {
        runtime.closesWaitingForCommit == 0 && runtime.browser(for: player) != nil
          && DewEngineBootstrap.openPageCount(app.engine) == pagesWithIt
      }
      let reopened = runtime.browser(for: player)
      await ctx.sleep(0.5)
      ctx.expect(reopened != nil && runtime.browser(for: player) === reopened, "the reopened page's browser wasn't torn down")
      ctx.expect(player.liveState.hasBrowser, "it still has its browser")
      try await ctx.waitUntil("and shows it", timeout: 3) { app.displayedPrimaryTab === player }
      _ = try await ctx.readyBrowser(d, w, t["player"])
    }

    s.test("close: held D (5 closes in 0.5 s) leaves no browser behind",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try await ctx.env.ensureForeground(w)
      let runtime = app.runtime
      let (done, _) = try Self.doneAndUndoKeys(ctx, app)
      let names = (1...7).map { "p\($0)" }
      let t = try await ctx.workspace(d, "Held D", tree: names.map { ($0, []) })
      let pages = try names.map { name in try ctx.unwrap(UUID(uuidString: t[name]).flatMap(app.findTab), "page \(name)") }
      // Every page loaded, so each close has a browser to close.
      for name in names.reversed() {
        await d.e2eSelectTab(id: t[name])
        _ = try await ctx.readyBrowser(d, w, t[name])
      }
      try await ctx.waitUntil("the first page shown", timeout: 3) { app.displayedPrimaryTab?.id.uuidString == t["p1"] }
      let content = try ctx.unwrap(w.contentView, "content view")
      await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
      let pagesBefore = try ctx.unwrap(DewEngineBootstrap.openPageCount(app.engine), "the engine's open pages")
      await ctx.sleep(0.15)
      for _ in 0..<5 {
        LagInput.pressNow(done, in: w)
        await ctx.sleep(0.1)
      }
      let closed = pages.filter(\.liveState.pendingDeletion)
      ctx.expectEqual(closed.count, 5, "five pages marked as done")
      try await ctx.waitUntil("every closed page's browser closed in the engine", timeout: 5) {
        runtime.closesWaitingForCommit == 0 && DewEngineBootstrap.openPageCount(app.engine) == pagesBefore - 5
      }
      ctx.expect(closed.allSatisfy { runtime.browser(for: $0) == nil && !$0.liveState.hasBrowser }, "none of them has a browser")
      try await ctx.waitUntil("a page still open is shown", timeout: 3) {
        app.displayedPrimaryTab.map { !$0.liveState.pendingDeletion && runtime.browser(for: $0) != nil } ?? false
      }
      await ctx.sleep(0.5)
      ctx.expectEqual(DewEngineBootstrap.openPageCount(app.engine), pagesBefore - 5, "still none left behind")
    }
  }

  /// Mark as done's keys (D) and Undo's (Z, with the same modifiers when it has such keys).
  @MainActor
  static func doneAndUndoKeys(_ ctx: E2EContext, _ app: AppState) throws -> (Shortcut, Shortcut) {
    let system = try ctx.unwrap(app.commandSystem, "command system")
    let done = try ctx.unwrap(system.env.shortcuts.shortcuts(for: .doneMainPage).first, "mark as done's keys")
    let undos = system.env.shortcuts.shortcuts(for: .undoLastAction)
    let undo = try ctx.unwrap(undos.first { $0.modifiers == done.modifiers && $0.key == ShortcutKey("z") } ?? undos.first, "undo's keys")
    return (done, undo)
  }
}
