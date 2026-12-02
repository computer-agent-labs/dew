#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Closing a browser window frees its workspace's pages when no other window is on that workspace, and leaves no
/// page process behind. ⌘N and ⇧⌘W
/// are real key presses; a window's workspace and the pages warmed in it are setup. On a private copy of a real profile
/// (`scripts/run-e2e.sh --profile`) the windows show its four largest workspaces and warm its own pages; elsewhere they
/// show fixture workspaces. Results hold counts, sizes and timings only.
extension UISuites {
  func addClosedWindowMemoryTests(_ s: E2ESuite) {
    s.test("windows: closing 3 of 4 windows frees their workspaces' pages after a few seconds, their renderers exit, and what's typed in or in a mini-window stays; a page playing sound stops with its window",
           timeout: 300, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      try await ClosedWindowMemory.run(ctx, settle: [0, 15])
    }

    // Editors in about:blank / about:srcdoc iframes (CKEditor 4, older TinyMCE) never reported text that came without
    // a key, so a draft pasted there was freed 10 s after its window closed.
    s.test("windows: text pasted from the Edit menu into a srcdoc iframe's field keeps its page when its window closes",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      try await ClosedWindowMemory.pasteIntoFrameKeepsPage(ctx)
    }

    s.test("memory: no helper process outlives its page (⌘W, undo, a workspace switch, a closed window and a new one)",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      try await ClosedWindowMemory.zombieChecks(ctx)
    }
  }
}

/// Before / after numbers for the closed-window change, three launches per build (explicit only):
/// `scripts/run-e2e.sh perf-closed-windows --profile <snapshot>`.
final class ClosedWindowMemorySuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-closed-windows", explicitOnly: true) { s in
      s.summary = "4 windows on the largest workspaces, 3 closed with ⇧⌘W: footprint and helper processes at 0/15/60 s."
      s.test("4 windows → 1: memory and processes at 0, 15 and 60 s", timeout: 600,
             requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
        try await ClosedWindowMemory.run(ctx, settle: [0, 15, 60], expectFreed: false)
      }
    }]
  }
}

@MainActor
enum ClosedWindowMemory {
  /// The renderer processes of `tabs`' pages (each page's frames, iframes included).
  static func rendererPIDs(_ app: AppState, _ tabs: [BrowserTab]) async -> [UUID: Set<Int32>] {
    var out: [UUID: Set<Int32>] = [:]
    for tab in tabs {
      guard let browser = app.runtime.browser(for: tab) else { continue }
      out[tab.id] = Set(await browser.rendererProcessIDs())
    }
    return out
  }

  /// Every loaded page's and favorite's renderer processes.
  static func liveRendererPIDs(_ app: AppState) async -> Set<Int32> {
    let tabs = (app.library.workspaces + app.library.archivedWorkspaces).flatMap(\.tabs) + app.library.allFavorites
    return await rendererPIDs(app, tabs).values.reduce(into: Set<Int32>()) { $0.formUnion($1) }
  }

  /// The app's helpers: running ones by `--type`, and zombies (exited, never reaped by the app).
  static func helpers() -> (byType: [String: Int], zombies: Int) {
    var byType: [String: Int] = [:]
    for p in E2EProcess.snapshot().processes where p.pid != getpid() { byType[p.type.isEmpty ? "other" : p.type, default: 0] += 1 }
    var zombies = 0
    var queue = E2EProcess.children(of: getpid())
    var seen = Set<pid_t>()
    while let pid = queue.popLast() {
      guard seen.insert(pid).inserted else { continue }
      var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
      var info = kinfo_proc()
      var size = MemoryLayout<kinfo_proc>.stride
      if sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_stat == SZOMB { zombies += 1 }
      queue.append(contentsOf: E2EProcess.children(of: pid))
    }
    return (byType, zombies)
  }

  /// No helper stays a zombie: one that just exited is reaped by Chromium within moments, so it gets 5 s. Records how
  /// long the app had one.
  static func expectNoZombie(_ ctx: E2EContext, _ what: String) async {
    let start = Date()
    let clear = await ctx.poll(timeout: 5, interval: 0.05) { helpers().zombies == 0 }
    ctx.metric("zombie.\(what.replacingOccurrences(of: " ", with: "_")).reaped_s", Date().timeIntervalSince(start), unit: "s")
    ctx.expect(clear, "\(what): no zombie helper (reaped within 5 s)", "\(helpers().zombies) left")
  }

  static func isRunning(_ pid: Int32) -> Bool {
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return false }
    return info.kp_proc.p_stat != SZOMB
  }

  /// Footprint by class, helpers by type and zombies, as `<prefix>.*` metrics; returns the renderer count.
  @discardableResult
  static func sample(_ ctx: E2EContext, _ app: AppState, _ prefix: String) -> Int {
    let snapshot = E2EProcess.snapshot()
    ctx.recordFootprintByClass(snapshot, prefix: prefix)
    ctx.metric("\(prefix).total_footprint_mb", Double(snapshot.footprintBytes) / 1_048_576, unit: "MB")
    let census = helpers()
    for (type, count) in census.byType { ctx.metric("\(prefix).helpers.\(type)", Double(count), unit: "count") }
    ctx.metric("\(prefix).helpers", Double(census.byType.values.reduce(0, +)), unit: "count")
    ctx.metric("\(prefix).zombies", Double(census.zombies), unit: "count")
    ctx.metric("\(prefix).live_browsers", Double(app.runtime.loadedTabCount), unit: "count")
    ctx.log(String(format: "%@: %.0f MB, %d helpers (%d renderers), %d browsers, %d zombies", prefix,
                   Double(snapshot.footprintBytes) / 1_048_576, census.byType.values.reduce(0, +), census.byType["renderer"] ?? 0,
                   app.runtime.loadedTabCount, census.zombies))
    return census.byType["renderer"] ?? 0
  }

  /// Pages a window can warm: not a New Page, in Main.
  static func warmable(_ workspace: Workspace) -> [BrowserTab] {
    workspace.tabs.filter { !$0.isNewPage && !$0.displayInSideView && !$0.liveState.pendingDeletion && $0.url != nil }
  }

  /// Opens 4 windows (real ⌘N) on 4 workspaces with warmed pages; windows 2–4 get a page playing sound
  /// (freed: it stops with its window) and protected pages (typed in, in a mini-window); closes windows 4, 3, 2 with real ⇧⌘W and samples at `settle` seconds. `expectFreed`: the
  /// closed windows' pages must be gone by 15 s (the change; false only measures).
  static func run(_ ctx: E2EContext, settle: [Double], expectFreed: Bool = true) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let windows = try ctx.unwrap(app.services.windows, "windows")
    for other in windows.open where other !== app { other.window?.close() }
    try await ctx.waitUntil("one window", timeout: 5) { windows.open.count == 1 }
    // The app's memory passes stay out of the way: past its budget (a third of the Mac's memory, which 4 windows of a
    // large profile's pages can reach) a pass frees hidden pages too, closed windows' ones within their grace period.
    app.runtime.automaticPressureRelief = false
    ctx.onCleanup { app.runtime.automaticPressureRelief = true }
    // So does the minute's suspension pass (`AppServices.startSuspensionTimer`): it keeps the 10 most recently used hidden
    // pages, and this test loads 15, so a pass in its half minute freed the open window's two oldest (seen 23 Nov).
    let suspension = app.runtime.preferences.enableAutomaticPageSuspension
    app.runtime.preferences.enableAutomaticPageSuspension = false
    ctx.onCleanup { app.runtime.preferences.enableAutomaticPageSuspension = suspension }
    let ownProfile = E2EPrivacy.enabled
    var spaces: [Workspace] = []
    if ownProfile {
      spaces = Array(app.library.workspaces.filter { !$0.isSpecial && !$0.isPrivate && warmable($0).count >= 3 }
        .sorted { $0.tabs.count > $1.tabs.count }.prefix(4))
    } else {
      for i in 0..<4 {
        let tree = try await ctx.workspace(d, "Closed \(i)", tree: [("p\(i)a", []), ("p\(i)b", []), ("p\(i)c", [])])
        spaces.append(try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == tree.ws }, "workspace \(i)"))
      }
    }
    try ctx.require(spaces.count == 4, "4 workspaces with pages", "\(spaces.count)")
    ctx.metric("setup.pages_in_workspaces", Double(spaces.reduce(0) { $0 + $1.tabs.count }), unit: "count")
    let added = ClosedWindowCleanup(app)
    ctx.onCleanup { await added.run() }

    var states = [app]
    ctx.onCleanup { for other in states.dropFirst() where !other.isClosed { other.window?.close() } }
    await d.e2eSelectWorkspace(id: spaces[0].id.uuidString)
    var warmed: [[BrowserTab]] = []
    for i in 0..<4 {
      let state: AppState
      if i == 0 {
        state = app
      } else {
        let front = try ctx.unwrap(states.last?.window, "front window")
        try await ctx.env.ensureForeground(front)
        await E2EInput.press("n", modifiers: .command, in: front)
        try await ctx.waitUntil("⌘N opens window \(i + 1)", timeout: 6) { windows.open.count == i + 1 && windows.active !== states.last }
        state = try ctx.unwrap(windows.active, "window \(i + 1)")
        states.append(state)
        if let env = app.commandSystem?.env, env.modals.modal != nil { env.modals.dismiss() }
        state.actions.goToWorkspace(spaces[i], userInitiated: false)
        try await ctx.waitUntil("window \(i + 1) shows its workspace", timeout: 5) { state.currentWorkspace === spaces[i] }
      }
      // Warm 3 pages: each shown in the window, then the next.
      let pages = Array(warmable(spaces[i]).prefix(3))
      for page in pages {
        state.actions.goToTab(page)
        _ = await ctx.poll(timeout: 8) { app.runtime.browser(for: page).map { !$0.state.isLoading } ?? false }
      }
      warmed.append(pages)
    }

    // Window 2: a page playing sound (freed with its window) and a page typed in. Window 3: a page in a mini-window.
    let w2 = states[1]
    let audioID = await d.e2eCreateTab(url: try ctx.fixture("/media/audio.html"), workspaceID: spaces[1].id.uuidString, parentID: nil, select: true)
    let audio = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: audioID)!), "sound page")
    added.tabs.append(audio)
    let audioBrowser = try await readyBrowser(ctx, app, audio)
    _ = try await ctx.js(audioBrowser, "document.getElementById('play-el').click(), true", userGesture: true)
    try await ctx.waitUntil("the sound page plays", timeout: 8) { audio.liveState.isPlayingAudio }
    let formID = await d.e2eCreateTab(url: try ctx.fixture("/nav/a.html"), workspaceID: spaces[1].id.uuidString, parentID: nil, select: true)
    let form = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: formID)!), "typed-in page")
    added.tabs.append(form)
    let formBrowser = try await readyBrowser(ctx, app, form)
    _ = try await ctx.js(formBrowser, "(() => { const i = document.createElement('input'); i.id = 'field'; document.body.prepend(i); i.focus(); return true })()")
    try await ctx.waitUntil("the field has the focus", timeout: 5) { form.liveState.isEditableFocused }
    if let window = w2.window {
      try await ctx.env.ensureForeground(window)
      await E2EInput.type("draft", in: window)
    }
    w2.actions.goToTab(warmed[1][0])
    let miniID = await d.e2eCreateTab(url: try ctx.fixture("/nav/b.html"), workspaceID: spaces[2].id.uuidString, parentID: nil, select: true)
    let mini = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: miniID)!), "mini-window page")
    added.tabs.append(mini)
    _ = try await readyBrowser(ctx, app, mini)
    states[2].effects.openMiniWindows(for: [mini])
    try await ctx.waitUntil("the page is in a mini-window", timeout: 5) { mini.liveState.miniWindowID != nil }
    added.miniWindows.append(mini)
    states[2].actions.goToTab(warmed[2][0])

    windows.bringForward(app)
    try await ctx.env.ensureForeground(w)
    await ctx.sleep(5)
    sample(ctx, app, "before")
    let closedSpaces = Array(spaces.dropFirst())
    let closedPages = closedSpaces.flatMap(\.tabs).filter(\.isLoaded)
    let pidsBefore = await rendererPIDs(app, closedPages)
    ctx.metric("before.closed_workspaces_loaded_pages", Double(closedPages.count), unit: "count")
    ctx.metric("before.closed_workspaces_renderers", Double(pidsBefore.values.reduce(into: Set<Int32>()) { $0.formUnion($1) }.count), unit: "count")
    let renderersBefore = helpers().byType["renderer"] ?? 0

    // ⇧⌘W in windows 4, 3, 2.
    for state in states.dropFirst().reversed() {
      let window = try ctx.unwrap(state.window, "window to close")
      try await ctx.env.ensureForeground(window)
      await E2EInput.press("w", modifiers: [.command, .shift], in: window)
      try await ctx.waitUntil("⇧⌘W closes the window", timeout: 5) { state.isClosed }
    }
    let closedAt = Date()
    try await ctx.env.ensureForeground(w)
    ctx.expect(windows.open.count == 1 && windows.active === app, "one window left, the first")
    ctx.expect(closedPages.allSatisfy { $0.isLoaded || $0.liveState.pendingDeletion },
               "right after closing, the pages are still loaded (grace period)")

    var renderersAfter = renderersBefore
    for at in settle {
      let wait = at - Date().timeIntervalSince(closedAt)
      if wait > 0 { await ctx.sleep(wait) }
      renderersAfter = sample(ctx, app, "closed\(Int(at))")
    }
    // A page kept at its deadline for something that has ended since (a mini-window closed) goes at the next look, a grace
    // period later.
    @MainActor func unexplained() -> Int {
      let reasons = Dictionary(uniqueKeysWithValues: app.runtime.suspensionCandidates.map { ($0.id, SuspensionPolicy.closedWindowKeepReason($0)) })
      return closedPages.filter { $0.isLoaded && reasons[$0.id].flatMap { $0 } == nil }.count
    }
    if expectFreed { _ = await ctx.poll(timeout: max(0, 30 - Date().timeIntervalSince(closedAt)), interval: 0.25) { unexplained() == 0 } }
    let remaining = closedPages.filter(\.isLoaded)
    let keepReasons = Dictionary(uniqueKeysWithValues: app.runtime.suspensionCandidates.map { ($0.id, SuspensionPolicy.closedWindowKeepReason($0)) })
    let freed = closedPages.count - remaining.count
    ctx.metric("after.closed_workspaces_freed", Double(freed), unit: "count")
    ctx.metric("after.closed_workspaces_kept", Double(remaining.count), unit: "count")
    for reason in SuspensionPolicy.KeepReason.allCases {
      ctx.metric("after.kept.\(reason.rawValue)", Double(remaining.filter { keepReasons[$0.id] == reason }.count), unit: "count")
    }
    let live = await liveRendererPIDs(app)
    let freedPIDs = closedPages.filter { !$0.isLoaded }.compactMap { pidsBefore[$0.id] }
      .reduce(into: Set<Int32>()) { $0.formUnion($1) }.subtracting(live)
    // A renderer can outlive its page for a while (a service worker of its site finishing); none stays.
    let exitStart = Date()
    var exitTimes: [Double] = []
    var running = freedPIDs
    _ = await ctx.poll(timeout: 60, interval: 0.25) {
      for pid in running where !isRunning(pid) {
        running.remove(pid)
        exitTimes.append(Date().timeIntervalSince(closedAt))
      }
      return running.isEmpty
    }
    // Before anything else is freed: the open window's pages are all there.
    let openWindowKept = warmed[0].allSatisfy { $0.isLoaded || $0.liveState.pendingDeletion }
    if !expectFreed, !running.isEmpty {
      // Measuring: how long a straggler lives (a service worker of its site can keep its renderer for a while), up to
      // 5 min after the close, and what it is if it's still there.
      _ = await ctx.poll(timeout: max(0, 300 - Date().timeIntervalSince(closedAt)), interval: 1) {
        for pid in running where !isRunning(pid) {
          running.remove(pid)
          exitTimes.append(Date().timeIntervalSince(closedAt))
        }
        return running.isEmpty
      }
      let liveNow = await liveRendererPIDs(app)
      ctx.metric("after.stragglers_at_300s", Double(running.count), unit: "count")
      ctx.metric("after.stragglers_used_by_a_loaded_page", Double(running.intersection(liveNow).count), unit: "count")
      for pid in running {
        let args = E2EProcess.arguments(of: pid)
        ctx.log("straggler: type \(E2EProcess.sample(pid)?.type ?? "?"), extension process \(args.contains("--extension-process")), \(String(format: "%.0f", Double(E2EProcess.sample(pid)?.footprintBytes ?? 0) / 1_048_576)) MB")
      }
    }
    // Chromium may have put another loaded page's iframe in one of them since (it reuses a site's renderer): in use.
    running.subtract(await liveRendererPIDs(app))
    if !running.isEmpty {
      // Still running: another loaded page of the same site may hold it (a worker of the site, a process it reuses).
      // Freeing that site's other pages must let it go; otherwise it's a leak.
      let siteOf = { (tab: BrowserTab) -> String? in tab.url?.host()?.split(separator: ".").suffix(2).joined(separator: ".") }
      let stragglerSites = Set(closedPages.filter { (pidsBefore[$0.id] ?? []).contains(where: running.contains) }.compactMap(siteOf))
      let loaded = (app.library.workspaces.flatMap(\.tabs) + app.library.allFavorites).filter(\.isLoaded)
      let sameSite = loaded.filter { siteOf($0).map(stragglerSites.contains) ?? false }
      ctx.metric("after.stragglers", Double(running.count), unit: "count")
      ctx.metric("after.stragglers_same_site_loaded_pages", Double(sameSite.count), unit: "count")
      for tab in sameSite { app.runtime.unload(tab) }
      let gone = await ctx.poll(timeout: 60, interval: 0.5) { running.allSatisfy { !isRunning($0) } }
      ctx.metric("after.stragglers_gone_with_their_site", gone ? 1 : 0, unit: "bool")
      running = running.filter(isRunning)
    }
    let stillRunning = running.count
    ctx.metric("after.freed_pages_renderers", Double(freedPIDs.count), unit: "count")
    ctx.metric("after.freed_pages_renderers_left", Double(stillRunning), unit: "count")
    if !exitTimes.isEmpty { ctx.metric("after.freed_pages_renderers_exit_s", samples: exitTimes, unit: "s") }
    ctx.log(String(format: "freed pages' renderers: %d, %d exited within %.0f s", freedPIDs.count, exitTimes.count,
                   Date().timeIntervalSince(exitStart)))
    ctx.metric("after.zombies", Double(helpers().zombies), unit: "count")
    ctx.metric("after.pressure_passes_freed", Double(app.runtime.lastPressureRelief?.freed.count ?? 0), unit: "count")

    ctx.expect(!audio.isLoaded && !audio.liveState.isPlayingAudio, "the page playing sound stopped with its window, as in Chrome")
    ctx.expect(form.isLoaded, "the typed-in page stays")
    ctx.expect(mini.isLoaded && mini.liveState.miniWindowID != nil, "the mini-window's page stays")
    await expectNoZombie(ctx, "closed windows")
    guard expectFreed else { return }
    ctx.expect(remaining.allSatisfy { keepReasons[$0.id].flatMap { $0 } != nil },
               "every closed window's page is freed but those kept for a reason", "\(remaining.count) kept")
    ctx.expect(freed > 0, "the closed windows' pages are freed", "\(freed) of \(closedPages.count)")
    ctx.expect(stillRunning == 0, "the freed pages' renderers exited (one a loaded page of its site still used, once that page went too)",
               "\(stillRunning) of \(freedPIDs.count) still running")
    ctx.expect(renderersAfter < renderersBefore, "fewer renderers", "\(renderersBefore) → \(renderersAfter)")
    ctx.expect(openWindowKept, "the open window's pages stay")

    // A closed workspace shown again: its freed page loads again, where it was (an engine that frees pages in place,
    // patch 0009, keeps its history too), else at its URL.
    let reopened = try ctx.unwrap(closedPages.first { page in
      !page.isLoaded && closedSpaces.contains { warmable($0).contains { $0 === page } }
    }, "a freed page")
    let url = reopened.url
    let freedInPlace = reopened.liveState.isDiscarded
    ctx.metric("after.freed_in_place", Double(closedPages.filter { $0.liveState.isDiscarded }.count), unit: "count")
    ctx.expect(freedInPlace == app.runtime.keepsHistoryWhenFreeing, "freed in place exactly when the engine can")
    let workspace = try ctx.unwrap(reopened.workspace, "its workspace")
    await d.e2eSelectWorkspace(id: workspace.id.uuidString)
    app.actions.goToTab(reopened)
    try await ctx.waitUntil("the freed page loads again", timeout: 20) {
      reopened.isLoaded && app.runtime.browser(for: reopened).map { $0.view.window === w && $0.state.url != nil } ?? false
    }
    ctx.expect(reopened.url?.host() == url?.host(), "at its URL")
  }

  static func readyBrowser(_ ctx: E2EContext, _ app: AppState, _ tab: BrowserTab) async throws -> any BrowserHandle {
    try await ctx.waitUntil("the page's browser", timeout: 10) { app.runtime.browser(for: tab) != nil }
    let browser = try ctx.unwrap(app.runtime.browser(for: tab), "browser")
    try await ctx.waitForJS(browser, "window.__ready === true", timeout: 15)
    return browser
  }

  /// A page whose srcdoc iframe field got text from Edit › Paste (no key reaches the app) is typed into: it stays when
  /// its window closes; the workspace's other page goes.
  static func pasteIntoFrameKeepsPage(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let windows = try ctx.unwrap(app.services.windows, "windows")
    let tree = try await ctx.workspace(d, "Pasted", tree: [("editor", []), ("other", [])],
                                       urls: [try ctx.fixture("/focus/editable.html"), try ctx.fixture("/nav/a.html")])
    let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == tree.ws }, "workspace")
    let editor = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: tree["editor"])!), "editor page")
    let other = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: tree["other"])!), "other page")
    // Both loaded; then a second window shows the workspace (the first goes back to the one it showed).
    await d.e2eSelectTab(id: tree["other"])
    _ = try await ctx.readyBrowser(d, w, tree["other"])
    await d.e2eSelectTab(id: tree["editor"])
    _ = try await ctx.readyBrowser(d, w, tree["editor"])
    let back = try ctx.unwrap(app.library.workspaces.first { $0 !== workspace && !$0.isSpecial }, "another workspace")
    await d.e2eSelectWorkspace(id: back.id.uuidString)
    let second = windows.openWindow(showing: workspace, frame: nil)
    let w2 = try ctx.unwrap(second.window, "second window")
    ctx.onCleanup { if !second.isClosed { w2.close() } }
    let browser = try ctx.unwrap(app.runtime.browser(for: editor), "editor's browser")
    try await ctx.waitUntil("the editor page shows in the second window", timeout: 10) { browser.view.window === w2 }

    // The srcdoc iframe's field has the keyboard; Edit › Paste puts the text in.
    let pasteboard = NSPasteboard.general
    let saved = pasteboard.string(forType: .string)
    ctx.onCleanup {
      pasteboard.clearContents()
      if let saved { pasteboard.setString(saved, forType: .string) }
    }
    pasteboard.clearContents()
    pasteboard.setString("pasted draft", forType: .string)
    try await ctx.env.ensureForeground(w2)
    browser.focusContent()
    let field = "document.getElementById('frame-same').contentDocument.getElementById('inner')"
    _ = try await ctx.js(browser, "(() => { const f = document.getElementById('frame-same'); f.contentWindow.focus(); \(field).focus(); return true })()")
    try await ctx.waitUntil("the iframe's field is focused", timeout: 5) {
      (try? await ctx.js(browser, "document.getElementById('frame-same').contentDocument.activeElement === \(field)"))?.bool == true
    }
    let edit = try ctx.unwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.items.contains { $0.action == #selector(NSText.paste(_:)) } },
                              "Edit menu")
    let paste = try ctx.unwrap(edit.items.firstIndex { $0.action == #selector(NSText.paste(_:)) }, "Paste")
    edit.performActionForItem(at: paste)
    try await ctx.waitUntil("the text is in the iframe's field", timeout: 5) {
      (try? await ctx.js(browser, "\(field).value"))?.string == "pasted draft"
    }
    try await ctx.waitUntil("the page counts as typed into", timeout: 5) {
      app.runtime.suspensionCandidates.first { $0.id == editor.id }?.hasEdits == true
    }

    // Its window closes: after the grace period the page with the draft stays, the other page goes.
    windows.close(second)
    try await ctx.waitUntil("the second window closes", timeout: 5) { second.isClosed }
    try await ctx.waitUntil("the other page is freed", timeout: 25) { !other.isLoaded }
    ctx.expect(editor.isLoaded, "the page with the pasted draft keeps its browser")
    ctx.expect((try? await ctx.js(browser, "\(field).value"))?.string == "pasted draft", "and its draft")
  }

  /// ⌘W, undo, a workspace switch, a closed window then a new one on its workspace: after each, the renderers no
  /// remaining page uses have exited and no helper is a zombie.
  static func zombieChecks(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let windows = try ctx.unwrap(app.services.windows, "windows")
    let added = ClosedWindowCleanup(app)
    ctx.onCleanup { await added.run() }

    /// The renderers `pids` that no loaded page uses now have exited (within 10 s).
    @MainActor func expectGone(_ step: String, _ pids: Set<Int32>) async {
      var orphans = Set<Int32>()
      let gone = await ctx.poll(timeout: 10, interval: 0.1) {
        orphans = pids.subtracting(await liveRendererPIDs(app)).filter(isRunning)
        return orphans.isEmpty
      }
      ctx.metric("zombie.\(step).renderers_left", Double(orphans.count), unit: "count")
      ctx.metric("zombie.\(step).zombies", Double(helpers().zombies), unit: "count")
      ctx.expect(gone, "\(step): the page's renderers exited", "\(orphans.count) still running")
      await expectNoZombie(ctx, step)
    }
    @MainActor func pids(_ tab: BrowserTab) async -> Set<Int32> { await rendererPIDs(app, [tab])[tab.id] ?? [] }
    @MainActor func page(_ id: String) throws -> BrowserTab { try ctx.unwrap(app.library.tab(withID: UUID(uuidString: id)!), "page") }

    // ⌘W closes the shown page; its renderer goes.
    let a = try await ctx.workspace(d, "Zombie A", tree: [("za", []), ("zb", [])], urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
    await d.e2eSelectTab(id: a["zb"])
    let pageB = try page(a["zb"])
    _ = try await ctx.readyBrowser(d, w, a["zb"])
    let pidsB = await pids(pageB)
    ctx.expect(!pidsB.isEmpty, "the page reports its renderer")
    try await ctx.env.ensureForeground(w)
    await E2EInput.press("w", modifiers: .command, in: w)
    try await ctx.waitUntil("⌘W closes the page", timeout: 5) { pageB.liveState.pendingDeletion || app.runtime.browser(for: pageB) == nil }
    await expectGone("close", pidsB)

    // Undo brings it back: a new renderer, which goes again when the page is closed.
    try await ctx.env.ensureForeground(w)
    app.undo()
    try await ctx.waitUntil("undo brings the page back", timeout: 5) { !pageB.liveState.pendingDeletion }
    app.actions.goToTab(pageB)
    _ = try await ctx.readyBrowser(d, w, a["zb"])
    let pidsUndo = await pids(pageB)
    ctx.expect(!pidsUndo.isEmpty, "the page reloads after undo")
    await d.e2eCloseTab(id: a["zb"])
    await expectGone("undo-close", pidsUndo)

    // A workspace switch keeps the page left behind (suspension's job), so nothing goes; no zombie either way.
    let pageA = try page(a["za"])
    await d.e2eSelectTab(id: a["za"])
    _ = try await ctx.readyBrowser(d, w, a["za"])
    let pidsA = await pids(pageA)
    let other = try await ctx.workspace(d, "Zombie B", tree: [("zc", [])], urls: [try ctx.fixture("/nav/c.html")])
    await d.e2eSelectTab(id: other["zc"])
    _ = try await ctx.readyBrowser(d, w, other["zc"])
    ctx.expect(pageA.isLoaded && pidsA.allSatisfy(isRunning), "switch: the page left behind keeps its renderer")
    await expectNoZombie(ctx, "switch")

    // A second window on A closes: after the grace period A's page and its renderer go. A new window on A loads it again.
    let second = windows.openWindow(showing: app.library.workspaces.first { $0.id.uuidString == a.ws }, frame: nil)
    let w2 = try ctx.unwrap(second.window, "second window")
    ctx.onCleanup { if !second.isClosed { w2.close() } }
    try await ctx.waitUntil("the second window shows A's page", timeout: 10) { app.runtime.browser(for: pageA)?.view.window === w2 }
    try await ctx.env.ensureForeground(w2)
    await E2EInput.press("w", modifiers: [.command, .shift], in: w2)
    try await ctx.waitUntil("⇧⌘W closes it", timeout: 5) { second.isClosed }
    try await ctx.waitUntil("A's page is freed after the grace period", timeout: 20) { !pageA.isLoaded }
    await expectGone("window-close", pidsA)
    let third = windows.openWindow(showing: app.library.workspaces.first { $0.id.uuidString == a.ws }, frame: nil)
    let w3 = try ctx.unwrap(third.window, "new window")
    ctx.onCleanup { if !third.isClosed { w3.close() } }
    try await ctx.waitUntil("the new window loads A's page again", timeout: 15) {
      app.runtime.browser(for: pageA).map { $0.view.window === w3 && !$0.state.isLoading && pageA.isLoaded } ?? false
    }
    let pidsReopened = await pids(pageA)
    ctx.expect(!pidsReopened.isEmpty && pidsReopened.allSatisfy(isRunning), "reopened: a running renderer")
    windows.close(third)
    try await ctx.waitUntil("the new window closes", timeout: 5) { third.isClosed }
    await expectNoZombie(ctx, "end")
    // Quitting: run-e2e.sh's process drain checks that no helper outlives the app.
  }
}

/// What a test added to a real profile's workspaces goes again (pages, mini-windows).
@MainActor
final class ClosedWindowCleanup {
  let app: AppState
  var tabs: [BrowserTab] = []
  var miniWindows: [BrowserTab] = []
  init(_ app: AppState) { self.app = app }
  func run() async {
    for tab in miniWindows where tab.liveState.miniWindowID != nil { app.services.miniWindows.close(tabID: tab.id) }
    for tab in tabs where !tab.liveState.pendingDeletion && tab.workspace != nil {
      app.actions.removeTab(tab, userInitiated: false, canUndo: false, showLockWarning: false)
    }
  }
}

/// The closed-window change walked through like a person, with captures at each step (explicit only). On a
/// real profile the captures need `--extra --e2e-private-captures` and stay on that person's Macs:
/// `scripts/run-e2e.sh walkthrough-closed-windows --profile <snapshot> --extra --e2e-private-captures`.
final class ClosedWindowWalkthroughSuites: E2ESuiteProvider {
  static let youTubeVideo = "https://www.youtube.com/watch?v=aqz-KE-bpKQ"

  override func suites() -> [E2ESuite] {
    [E2ESuite("walkthrough-closed-windows", explicitOnly: true) { s in
      s.summary = "4 windows by ⌘N and tile clicks, a YouTube video (stops with its window), a mini-window, 3 windows closed by ⇧⌘W, a freed page opened again."
      s.test("4 windows, a video, a mini-window, 3 closed, a freed page reopened", timeout: 400,
             requires: [.shellDriver, .foreground, .realEngine]) { ctx in
        try await Self.walk(ctx)
      }
    }]
  }

  /// `workspace`'s tile in `state`'s window, scrolled into its column's view with the wheel.
  @MainActor static func tile(_ ctx: E2EContext, _ state: AppState, _ workspace: Workspace) async throws -> NSRect {
    let window = try ctx.unwrap(state.window, "window")
    @MainActor func rect(_ f: CGRect?) -> NSRect? {
      guard let f, let content = window.contentView else { return nil }
      return NSRect(x: f.minX, y: content.bounds.height - f.maxY, width: f.width, height: f.height)
    }
    for _ in 0..<30 {
      let frames = state.e2eDropFrames(in: window)
      guard let target = rect(frames.workspaces[workspace.id]) else { break }
      guard let viewport = rect(frames.workspaceListViewport) else { return target }
      if viewport.insetBy(dx: 0, dy: -1).contains(target) { return target }
      let dy = target.minY < viewport.minY ? -(viewport.minY - target.minY + 12) : (target.maxY - viewport.maxY + 12)
      E2EInput.scroll(dy: dy, at: NSPoint(x: viewport.midX, y: viewport.midY), in: window)
      await ctx.sleep(0.12)
    }
    return try ctx.unwrap(rect(state.e2eDropFrames(in: window).workspaces[workspace.id]), "workspace tile")
  }

  /// A real click on `workspace`'s tile in `state`'s window.
  @MainActor static func clickTile(_ ctx: E2EContext, _ state: AppState, _ workspace: Workspace) async throws {
    let window = try ctx.unwrap(state.window, "window")
    try await ctx.env.ensureForeground(window)
    let frame = try await tile(ctx, state, workspace)
    await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: window)
    try await ctx.waitUntil("the window shows the workspace", timeout: 6) { state.currentWorkspace === workspace }
  }

  @MainActor static func walk(_ ctx: E2EContext) async throws {
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let windows = try ctx.unwrap(app.services.windows, "windows")
    let shortcuts = try ctx.unwrap(app.commandSystem?.env.shortcuts, "shortcuts")
    for other in windows.open where other !== app { other.window?.close() }
    let spaces = Array(app.library.workspaces.filter { !$0.isSpecial && !$0.isPrivate && ClosedWindowMemory.warmable($0).count >= 2 }
      .sorted { $0.tabs.count > $1.tabs.count }.prefix(4))
    try ctx.require(spaces.count == 4, "4 workspaces with pages")
    let added = ClosedWindowCleanup(app)
    ctx.onCleanup { await added.run() }
    var states = [app]
    ctx.onCleanup { for other in states.dropFirst() where !other.isClosed { other.window?.close() } }
    @MainActor func press(_ id: CommandID, in window: NSWindow) async throws {
      let shortcut = try ctx.unwrap(shortcuts.displayShortcut(for: id), "\(id) shortcut")
      let key: E2EInput.Key? = switch shortcut.key {
      case .upArrow: .upArrow
      case .downArrow: .downArrow
      case .return: .returnKey
      case .escape: .escape
      default: E2EInput.Key.character(shortcut.key.character)
      }
      await E2EInput.press(try ctx.unwrap(key, "key"), modifiers: NSEvent.ModifierFlags(rawValue: shortcut.modifiers.rawValue), in: window)
    }
    func settle(_ state: AppState) async {
      _ = await ctx.poll(timeout: 12) { state.mainPaneTab.flatMap { app.runtime.browser(for: $0) }.map { !$0.state.isLoading } ?? false }
      await ctx.sleep(1)
    }

    // 1. The first window on the largest workspace (a click on its tile).
    try await clickTile(ctx, app, spaces[0])
    await settle(app)
    ctx.capture(w, "01 window 1")

    var secondPage: BrowserTab?
    // 2.–4. ⌘N three times; each new window goes to its workspace by a click on the tile.
    for i in 1..<4 {
      let front = try ctx.unwrap(states.last?.window, "front window")
      try await ctx.env.ensureForeground(front)
      await E2EInput.press("n", modifiers: .command, in: front)
      try await ctx.waitUntil("⌘N opens window \(i + 1)", timeout: 6) { windows.open.count == i + 1 && windows.active !== states.last }
      let state = try ctx.unwrap(windows.active, "window \(i + 1)")
      states.append(state)
      let window = try ctx.unwrap(state.window, "window \(i + 1)")
      if let env = app.commandSystem?.env, env.modals.modal != nil { await E2EInput.press(.escape, in: window) }
      try await clickTile(ctx, state, spaces[i])
      await settle(state)
      if i == 1, let shown = state.mainPaneTab,
         let other = ClosedWindowMemory.warmable(spaces[1]).first(where: { $0 !== shown && !$0.isLoaded }) {
        // A second page seen in window 2 (setup), then back to the first: a page to open again once freed.
        state.actions.goToTab(other)
        await settle(state)
        state.actions.goToTab(shown)
        await settle(state)
        secondPage = other
      }
      if i == 2 {
        // A YouTube video in window 3: ⌘T, its address typed, Return.
        try await ctx.env.ensureForeground(window)
        await E2EInput.press("t", modifiers: .command, in: window)
        try await ctx.waitUntil("the command bar has the keyboard", timeout: 4) { window.firstResponder is NSTextView }
        await E2EInput.type(youTubeVideo + "\n", in: window, interval: 0.02)
        try await ctx.waitUntil("the video page opens", timeout: 10) { state.mainPaneTab?.url?.host()?.hasSuffix("youtube.com") == true }
        let video = try ctx.unwrap(state.mainPaneTab, "video page")
        added.tabs.append(video)
        if !(await ctx.poll(timeout: 20) { video.liveState.isPlayingAudio }) {
          // Not started by itself (a consent page, autoplay held): a click in the player.
          if let browser = app.runtime.browser(for: video), let point = try? await ctx.windowPoint(for: "video", handle: browser) {
            await E2EInput.click(at: point, in: window)
          }
        }
        let playing = await ctx.poll(timeout: 20) { video.liveState.isPlayingAudio }
        ctx.metric("walk.video_playing", playing ? 1 : 0, unit: "bool")
        await ctx.sleep(3)
      }
      if i == 3 {
        // Window 4's page goes into a mini-window (the pop-out shortcut).
        let page = try ctx.unwrap(state.mainPaneTab, "window 4's page")
        try await ctx.env.ensureForeground(window)
        await E2EInput.press(.escape, in: window)
        try await press(.toggleMainPagePopOut, in: window)
        let popped = await ctx.poll(timeout: 5) { page.liveState.miniWindowID != nil }
        ctx.metric("walk.mini_window", popped ? 1 : 0, unit: "bool")
        if popped {
          added.miniWindows.append(page)
          await ctx.sleep(1)
          if let mini = app.services.miniWindows.window(for: page.id) { ctx.capture(mini, "04b mini-window") }
        }
      }
      ctx.capture(window, "0\(i + 1) window \(i + 1)")
    }
    let closedPages = spaces.dropFirst().flatMap(\.tabs).filter(\.isLoaded)
    ClosedWindowMemory.sample(ctx, app, "walk.before")

    // 5. ⇧⌘W in windows 4, 3, 2.
    for state in states.dropFirst().reversed() {
      let window = try ctx.unwrap(state.window, "window")
      try await ctx.env.ensureForeground(window)
      await E2EInput.press("w", modifiers: [.command, .shift], in: window)
      try await ctx.waitUntil("⇧⌘W closes the window", timeout: 5) { state.isClosed }
    }
    try await ctx.env.ensureForeground(w)
    ctx.capture(w, "05 three windows closed")
    ClosedWindowMemory.sample(ctx, app, "walk.closed0")
    await ctx.sleep(15)
    ClosedWindowMemory.sample(ctx, app, "walk.closed15")
    _ = await ctx.poll(timeout: 15, interval: 0.25) {
      let reasons = Dictionary(uniqueKeysWithValues: app.runtime.suspensionCandidates.map { ($0.id, SuspensionPolicy.closedWindowKeepReason($0)) })
      return closedPages.allSatisfy { !$0.isLoaded || reasons[$0.id].flatMap { $0 } != nil }
    }
    let kept = closedPages.filter(\.isLoaded)
    ctx.metric("walk.closed_pages", Double(closedPages.count), unit: "count")
    ctx.metric("walk.kept_pages", Double(kept.count), unit: "count")
    let reasons = Dictionary(uniqueKeysWithValues: app.runtime.suspensionCandidates.map { ($0.id, SuspensionPolicy.closedWindowKeepReason($0)) })
    for reason in SuspensionPolicy.KeepReason.allCases {
      ctx.metric("walk.kept.\(reason.rawValue)", Double(kept.filter { reasons[$0.id] == reason }.count), unit: "count")
    }
    ctx.expect(kept.allSatisfy { reasons[$0.id].flatMap { $0 } != nil }, "only pages kept for a reason stay")
    ctx.capture(w, "06 after 15 s")
    if let page = added.miniWindows.first, let mini = app.services.miniWindows.window(for: page.id) { ctx.capture(mini, "06b mini-window still open") }
    if let video = added.tabs.first {
      ctx.expect(!video.isLoaded && !video.liveState.isPlayingAudio, "the video stopped with its window, as in Chrome")
    }

    // 6. Window 1 goes to window 2's workspace (a click on its tile), then to a page of it that was freed: it loads again.
    try await clickTile(ctx, app, spaces[1])
    let freed = closedPages.filter { !$0.isLoaded }
    ctx.metric("walk.freed_pages", Double(freed.count), unit: "count")
    let reopened = try ctx.unwrap(secondPage.flatMap { page in freed.contains { $0 === page } ? page : nil } ?? freed.first, "a freed page")
    ctx.expect(!reopened.isLoaded, "the page was freed")
    app.actions.goToTab(reopened)
    try await ctx.waitUntil("the window shows it, loading again", timeout: 10) {
      app.displayedPrimaryTab === reopened && app.runtime.browser(for: reopened)?.view.window === w
    }
    ctx.capture(w, "07 freed page opened again")
    try await ctx.waitUntil("it loads again", timeout: 20) {
      reopened.isLoaded && app.runtime.browser(for: reopened).map { !$0.state.isLoading } ?? false
    }
    await ctx.sleep(1)
    ctx.capture(w, "08 loaded again")
    try await clickTile(ctx, app, spaces[0])
  }
}
