#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Settings › Advanced "Unload after" (`PageUnloadDelay`) on the real engine: a page you read for a while and then left
/// gets the whole wait from when you left it, then is freed in place (its renderer exits, the app's footprint drops),
/// and going back to it reloads it with its history. A page whose search box only took the focus (nothing typed) goes
/// too. The pass runs on the test's clock (`runSuspensionPass(now:)`), so the wait doesn't hold the run.
extension UISuites {
  func addUnloadAfterTests(_ s: E2ESuite) {
    s.test("suspension: Unload after 3 minutes frees a page 3 minutes after you left it (not after you opened it), its renderer exits, and it comes back with its history",
           timeout: 240, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      try await UnloadAfterE2E.run(ctx)
    }
  }
}

@MainActor
enum UnloadAfterE2E {
  static func run(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let runtime = app.runtime
    let saved = (on: app.preferences.enableAutomaticPageSuspension, delay: app.preferences.pageUnloadDelay)
    // The app's own passes (its minute's suspension timer, memory pressure) stay out of the way: the test runs its own on
    // its own clock. Off, the switch keeps the timer's pass from freeing anything meanwhile.
    app.preferences.enableAutomaticPageSuspension = false
    runtime.automaticPressureRelief = false
    ctx.onCleanup {
      app.preferences.enableAutomaticPageSuspension = saved.on
      app.preferences.pageUnloadDelay = saved.delay
      runtime.automaticPressureRelief = true
    }
    // Picked as Settings' menu picks it (`CommandContext.pageUnloadDelay`), and as `dew settings` reads it.
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    _ = try DewSettings.set("unload-after", to: "3 minutes", env: env)
    ctx.expectEqual(app.preferences.pageUnloadDelay, .threeMinutes, "Settings' title sets it")
    ctx.expectEqual(DewSettings.setting("unload-after")?.get(env), "3m", "`dew settings` reads its word")

    // "after" follows "shown", so a page loaded ahead as the next one (`TabRuntime.nextUpTabIDs`) is never one of the two.
    let tree = try await ctx.workspace(d, "Unload after", tree: [("read", []), ("focused", []), ("shown", []), ("after", [])],
                                       urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html"), try ctx.fixture("/nav/c.html"),
                                              try ctx.fixture("/nav/a.html")])
    ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
    func page(_ name: String) throws -> BrowserTab { try ctx.unwrap(app.library.tab(withID: UUID(uuidString: tree[name])!), name) }
    let read = try page("read"), focused = try page("focused"), shown = try page("shown")

    // "read": two entries of history, then read for 10 minutes (its last use 10 minutes ago, as after reading it).
    await d.e2eSelectTab(id: tree["read"])
    let readBrowser = try await ctx.readyBrowser(d, w, tree["read"])
    let second = try ctx.fixture("/nav/b.html")
    readBrowser.load(second)
    try await ctx.waitUntil("read's second page loaded", timeout: 15) { readBrowser.state.canGoBack && !readBrowser.state.isLoading }
    // "focused": its field takes the focus by itself, as a search box does as its page loads; nothing is typed.
    await d.e2eSelectTab(id: tree["focused"])
    let focusedBrowser = try await ctx.readyBrowser(d, w, tree["focused"])
    _ = try await ctx.js(focusedBrowser, "(() => { const i = document.createElement('input'); document.body.prepend(i); i.focus(); return true })()")
    try await ctx.waitUntil("the field has the focus", timeout: 5) { focused.liveState.isEditableFocused }
    read.lastAccessed = Date().addingTimeInterval(-600)
    runtime.forgetWhenShown(read)
    // "read" was left as "focused" was shown; "focused" is left now, "shown" on screen.
    let beforeShown = Date()
    await d.e2eSelectTab(id: tree["shown"])
    _ = try await ctx.readyBrowser(d, w, tree["shown"])
    let allLeft = Date()
    await ctx.sleep(2)
    app.preferences.enableAutomaticPageSuspension = true

    // The earliest wait to end is read's: 3 minutes after it was left (before "shown" was picked), not 3 minutes after its
    // last use 10 minutes ago, which would be past already.
    // Read's own deadline (other workspaces' pages may be due sooner: the timer takes the soonest of all).
    let due = try ctx.unwrap(SuspensionPolicy.nextDeadline(runtime.suspensionCandidates.filter { $0.id == read.id }, now: Date(),
                                                           maxIdle: PageUnloadDelay.threeMinutes.seconds), "read waits")
    let soonest = try ctx.unwrap(runtime.nextSuspensionDeadline(), "the timer knows when the next wait ends")
    ctx.expect(soonest <= due, "the timer wakes by read's deadline")
    let firstLeft = due.addingTimeInterval(-180)
    ctx.metric("unload_after.deadline_after_shown_s", due.timeIntervalSince(beforeShown), unit: "s")
    ctx.expect(firstLeft > read.lastAccessed!.addingTimeInterval(60) && firstLeft <= allLeft,
               "due 3 minutes after leaving the page, not after its last use", String(format: "%.0f s from picking shown", due.timeIntervalSince(beforeShown)))

    let pids = await runtime.rendererProcessIDsByPage()
    let renderersBefore = ClosedWindowMemory.sample(ctx, app, "unload_after.before")
    let footprintBefore = E2EProcess.snapshot().footprintBytes

    runtime.runSuspensionPass(now: firstLeft.addingTimeInterval(170))
    ctx.expect(read.isLoaded && focused.isLoaded, "2 minutes 50 after leaving them, both stay (read was last used 10 minutes ago)")

    runtime.runSuspensionPass(now: allLeft.addingTimeInterval(185))
    ctx.expect(!read.isLoaded, "3 minutes after leaving it, it's freed")
    ctx.expect(!focused.isLoaded, "a page whose field only had the focus is freed too")
    ctx.expect(shown.isLoaded, "the page on screen stays")
    ctx.expect(read.liveState.isDiscarded == runtime.keepsHistoryWhenFreeing, "freed in place exactly when the engine can")
    ctx.metric("unload_after.freed_in_place", runtime.keepsHistoryWhenFreeing ? 1 : 0, unit: "count")

    // Their own renderers exit (one another loaded page doesn't use too).
    let freedAt = Date()
    let live = await ClosedWindowMemory.liveRendererPIDs(app)
    var running = (pids[read.id] ?? []).union(pids[focused.id] ?? []).subtracting(live)
    let own = running.count
    _ = await ctx.poll(timeout: 30, interval: 0.25) {
      running = running.filter(ClosedWindowMemory.isRunning)
      return running.isEmpty
    }
    ctx.metric("unload_after.own_renderers", Double(own), unit: "count")
    ctx.metric("unload_after.renderers_exit_s", Date().timeIntervalSince(freedAt), unit: "s")
    ctx.expect(own > 0, "the freed pages had renderers of their own")
    ctx.expect(running.isEmpty, "their renderers exited", "\(running.count) still running")
    await ctx.sleep(1)
    let renderersAfter = ClosedWindowMemory.sample(ctx, app, "unload_after.after")
    let footprintAfter = E2EProcess.snapshot().footprintBytes
    ctx.metric("unload_after.renderers_dropped", Double(renderersBefore - renderersAfter), unit: "count")
    ctx.metric("unload_after.footprint_dropped_mb", (Double(footprintBefore) - Double(footprintAfter)) / 1_048_576, unit: "MB")
    // Other helpers may grow meanwhile: the renderers' exit is the check, the footprint a reading.
    ctx.expect(renderersAfter < renderersBefore, "fewer renderers", "\(renderersBefore) → \(renderersAfter)")

    // Back to it: it loads again where it was, with its history.
    app.preferences.enableAutomaticPageSuspension = false
    await d.e2eSelectTab(id: tree["read"])
    let back = try await ctx.readyBrowser(d, w, tree["read"])
    try await ctx.waitUntil("read loaded again", timeout: 15) { read.isLoaded && !back.state.isLoading }
    ctx.expectEqual(back.state.url?.path, second.path, "on the page it was on")
    if runtime.keepsHistoryWhenFreeing {
      ctx.expect(back.state.canGoBack, "with its history")
      back.goBack()
      try await ctx.waitUntil("Back reached the first page", timeout: 15) { back.state.url?.path.hasSuffix("/nav/a.html") == true && !back.state.isLoading }
    }
  }
}
