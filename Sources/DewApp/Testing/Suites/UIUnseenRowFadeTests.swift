
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A freed page's row greys its icon over half a second (`TabRowIcon`), only while Dew is in front or a Dew window is
/// on screen (`UnseenRowFade`): pages freed while Dew is hidden take their new look at once. The suspension pass
/// decides the same pages either way. Counts and times only.
///
/// The fade plays in Core Animation and lays the row out once, so the check is the icon's fade as Core Animation got it
/// (`iconLooks`), not a count of row layouts.
extension UISuites {
  func addUnseenRowFadeTests(_ s: E2ESuite) {
    s.test("sidebar: pages freed while Dew is unseen and not in front grey their icons at once, without the half-second fade's frames; on screen the fade plays as before; the suspension pass frees the same pages (DEW_UNSEEN_ROW_FADE_OLD=1 arm too)",
           timeout: 300, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      try await UnseenRowFadeE2E.run(ctx)
    }
  }
}

@MainActor
enum UnseenRowFadeE2E {
  /// The main run loop's turns while it runs: the longest, and their sum.
  @MainActor final class Turns {
    private(set) var longestMs = 0.0
    private(set) var busyMs = 0.0
    private var awokeAt: CFTimeInterval?
    private var observer: CFRunLoopObserver?

    func start() {
      let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue,
                                                 true, 0) { [weak self] _, activity in
        MainActor.assumeIsolated {
          guard let self else { return }
          let now = CACurrentMediaTime()
          if activity == .afterWaiting { self.awokeAt = now; return }
          guard let t = self.awokeAt else { return }
          let ms = (now - t) * 1000
          self.busyMs += ms
          self.longestMs = max(self.longestMs, ms)
          self.awokeAt = nil
        }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
      observer = o
    }

    func stop() {
      if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
      observer = nil
    }
  }

  struct Frames { var root: Int; var rows: Int; var longestMs: Double; var busyMs: Double }

  /// A page row's icon taking a new look, and the fade it got (nil: at once), where the renderer records it
  /// (`iconLooks`).
  struct IconLook { var page: UUID; var grey: Bool; var fadeSeconds: Double? }

  /// `TabRowIcon`'s fade, `.easeInOut(duration: 0.5)`, as it plays: at the app's motion length (`Motion.duration`, 0.75 of
  /// it by default; the policy's animations run at `Motion.speed`).
  static var fadeSeconds: Double { Motion.duration(0.5) }

  /// The fade played on `page`'s row among `looks`: it greyed, and each greying was the half-second fade.
  static func faded(_ page: UUID, _ looks: ArraySlice<IconLook>) -> Bool {
    let greys = looks.filter { $0.page == page && $0.grey }
    return !greys.isEmpty && greys.allSatisfy { abs(($0.fadeSeconds ?? 0) - fadeSeconds) < 0.05 }
  }

  /// `page`'s row greyed at once among `looks`: it greyed, never on a fade.
  static func greyedAtOnce(_ page: UUID, _ looks: ArraySlice<IconLook>) -> Bool {
    let greys = looks.filter { $0.page == page && $0.grey }
    return !greys.isEmpty && greys.allSatisfy { $0.fadeSeconds == nil }
  }

  static func describe(_ page: UUID, _ looks: ArraySlice<IconLook>) -> String {
    let mine = looks.filter { $0.page == page }
    guard !mine.isEmpty else { return "no new look" }
    return mine.map { "\($0.grey ? "grey" : "colour") \($0.fadeSeconds.map { String(format: "%.2f s", $0) } ?? "at once")" }
      .joined(separator: ", ")
  }

  /// `work`, then 1.5 s: the main window's root layouts (one a frame while a row animates), the rows' layouts, the
  /// longest main turn and the main thread's busy time.
  static func frames(_ work: () -> Void, _ ctx: E2EContext) async -> Frames {
    let root0 = SidebarCellCounters.rootLayouts, rows0 = SidebarCellCounters.layouts
    let turns = Turns()
    turns.start()
    work()
    await ctx.sleep(1.5)
    turns.stop()
    return Frames(root: SidebarCellCounters.rootLayouts - root0, rows: SidebarCellCounters.layouts - rows0,
                  longestMs: turns.longestMs, busyMs: turns.busyMs)
  }

  static func run(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let runtime = app.runtime
    // One window: the row counts are this window's list, this workspace's rows in view.
    let windows = try ctx.unwrap(app.services.windows, "windows")
    for other in windows.open where other !== app { other.window?.close() }
    await ctx.sleep(0.5)
    try ctx.require(windows.open.count == 1, "one Dew window")
    try ctx.require(runtime.keepsHistoryWhenFreeing, "the engine frees pages in place")
    try ctx.require(app.preferences.onlyColorLoadedTabIcons, "only loaded pages' icons in colour (the default)")
    try ctx.require(app.preferences.enableAnimations, "animations on (the default)")
    try ctx.require(runtime.preferences.enableAutomaticPageSuspension, "page suspension on (the default)")
    let old = UnseenRowFade.old
    ctx.log("arm: \(old ? "DEW_UNSEEN_ROW_FADE_OLD=1 (the fade always plays)" : "default (no fade while Dew is unseen and not in front)")")
    let layouts = fadeLaysOutRowEachFrame
    ctx.log(layouts ? "yardstick: the row's layouts (one a frame while it fades)" : "yardstick: the icon's fade in Core Animation")
    recordIconLooks(true)
    ctx.onCleanup { UnseenRowFadeE2E.recordIconLooks(false) }
    // The app's own memory and suspension passes stay out of the way: the test runs the pass itself, once.
    let relief = runtime.automaticPressureRelief
    runtime.automaticPressureRelief = false
    runtime.preferences.enableAutomaticPageSuspension = false
    ctx.onCleanup {
      runtime.automaticPressureRelief = relief
      runtime.preferences.enableAutomaticPageSuspension = true
    }

    // Six fixture pages, each shown once so it loads, then the first again: five hidden and loaded, their rows in view.
    let names = (0..<6).map { "f\($0)" }
    let tree = try await ctx.workspace(d, "Unseen", tree: names.map { ($0, []) })
    for name in names {
      await d.e2eSelectTab(id: tree[name])
      _ = try await ctx.readyBrowser(d, w, tree[name])
    }
    await d.e2eSelectTab(id: tree["f0"])
    _ = try await ctx.readyBrowser(d, w, tree["f0"])
    func page(_ name: String) throws -> BrowserTab {
      try ctx.unwrap(app.library.allTabs.first { $0.id.uuidString == tree[name] }, "page \(name)")
    }
    let hidden = try (1..<6).map { try page("f\($0)") }
    try await ctx.env.ensureForeground(w)
    w.makeFirstResponder(nil)
    await ctx.sleep(1.5)

    // On screen: one page freed (the pass's in-place free). Its icon greys over half a second, in both arms. The rows
    // laid out are this workspace's only (the list makes cells for the rows in view): a frame's worth for the fade.
    try ctx.require(NSApp.occlusionState.contains(.visible) && NSApp.isActive, "Dew in front, its window on screen")
    let seenMark = iconLooks.count
    let seen = await frames({ _ = runtime.discard(hidden[0]) }, ctx)
    ctx.log(String(format: "on screen, one page freed: %d root layouts, %d row layouts, longest turn %.1f ms, main busy %.1f ms",
                   seen.root, seen.rows, seen.longestMs, seen.busyMs))
    ctx.metric("unseen.on_screen.row_layouts", Double(seen.rows), unit: "count")
    ctx.metric("unseen.on_screen.longest_turn_ms", seen.longestMs)
    ctx.expect(hidden[0].liveState.isDiscarded, "on screen: the page was freed")
    if layouts {
      ctx.expect(seen.rows >= 20, "on screen: the fade plays (its row laid out a frame for its half second)", "\(seen.rows) row layouts")
    } else {
      let looks = iconLooks.dropFirst(seenMark)
      ctx.expect(faded(hidden[0].id, looks), "on screen: the fade plays (its icon's half-second fade in Core Animation)",
                 describe(hidden[0].id, looks))
    }

    // Dew hidden: the suspension pass, its clock 13 h on (every hidden page idle past `SuspensionPolicy.maxIdle`).
    let later = Date().addingTimeInterval(13 * 3600)
    let before = Set(runtime.suspensionCandidates.map(\.id))
    let eligible = Set(SuspensionPolicy.tabsToSuspend(runtime.suspensionCandidates, now: later))
    let expected = Set(hidden.dropFirst().map(\.id))
    let shownID = try page("f0").id
    ctx.expect(expected.isSubset(of: eligible) && !eligible.contains(shownID),
               "the pass would free the four hidden loaded pages, not the shown one", "\(eligible.count) eligible")
    NSApp.hide(nil)
    ctx.onCleanup {
      if NSApp.isHidden { NSApp.unhide(nil) }
      try? await ctx.env.ensureForeground(w)
    }
    try await ctx.waitUntil("Dew hidden, not in front, no window on screen", timeout: 5) {
      NSApp.isHidden && !NSApp.isActive && !NSApp.occlusionState.contains(.visible)
    }
    await ctx.sleep(0.5)
    let unseenMark = iconLooks.count
    let unseen = await frames({
      runtime.preferences.enableAutomaticPageSuspension = true
      runtime.runSuspensionPass(now: later)
      runtime.preferences.enableAutomaticPageSuspension = false
    }, ctx)
    // Freed: candidates before the pass that aren't now (freed in place or closed). The policy decided them.
    let freedAll = before.subtracting(runtime.suspensionCandidates.map(\.id))
    let freed = freedAll.intersection(expected)
    ctx.log(String(format: "Dew hidden, the pass freed %d page(s): %d root layouts, %d row layouts, longest turn %.1f ms, main busy %.1f ms",
                   freed.count, unseen.root, unseen.rows, unseen.longestMs, unseen.busyMs))
    ctx.metric("unseen.hidden.root_layouts", Double(unseen.root), unit: "count")
    ctx.metric("unseen.hidden.pages_decided", Double(eligible.count), unit: "count")
    ctx.metric("unseen.hidden.pages_freed", Double(freedAll.count), unit: "count")
    ctx.metric("unseen.hidden.row_layouts_per_page", Double(unseen.rows) / Double(max(1, freed.count)), unit: "count")
    ctx.metric("unseen.hidden.longest_turn_ms", unseen.longestMs)
    ctx.metric("unseen.hidden.main_busy_ms", unseen.busyMs)
    // The policy's decision (both arms): this workspace's four freed, and nothing it didn't decide on (a page loaded by an
    // earlier test that the engine wouldn't free in place may keep its browser; that's the pass's rule, not this change).
    ctx.expect(expected.isSubset(of: freedAll) && freedAll.isSubset(of: eligible),
               "Dew hidden: the pass freed the pages its policy decided on, and only those",
               "\(freedAll.count) freed, \(eligible.count) decided")
    ctx.expect(expected.allSatisfy { id in hidden.first { $0.id == id }?.liveState.isDiscarded == true },
               "this workspace's four were freed in place (history kept)")
    // This workspace's rows only (the shown list): a frame's worth each with the fade, one or two without.
    let perPage = Double(unseen.rows) / Double(max(1, freed.count))
    if old && layouts {
      ctx.expect(perPage >= 20, "old arm: the fade's frames run while no one sees them", String(format: "%.1f row layouts a page", perPage))
    } else if !old {
      ctx.expect(perPage <= 4, "the rows took their new look without the fade's frames", String(format: "%.1f row layouts a page", perPage))
    }

    // Back on screen: the rows show their freed look (as after a fade), and the fade plays again for the next one.
    NSApp.unhide(nil)
    try await ctx.env.ensureForeground(w)
    try await ctx.waitUntil("a Dew window on screen again", timeout: 5) { NSApp.occlusionState.contains(.visible) }
    await ctx.sleep(1)
    ctx.expect(hidden.allSatisfy { $0.liveState.loadState == .notLoaded }, "every freed page reads as not loaded")
    if !layouts {
      // The icons' looks from the pass until now (a row laid out only once Dew shows again counts too): this
      // workspace's four greyed at once, none on a fade; the old arm's each on the half-second fade.
      let looks = iconLooks.dropFirst(unseenMark)
      let pages = hidden.filter { expected.contains($0.id) }
      let detail = pages.map { describe($0.id, looks) }.joined(separator: "; ")
      if old {
        ctx.expect(pages.allSatisfy { faded($0.id, looks) }, "old arm: each freed page's icon faded on the half-second fade", detail)
      } else {
        ctx.expect(pages.allSatisfy { greyedAtOnce($0.id, looks) }, "the rows took their new look without the fade", detail)
      }
    }
    let next = try page("f0")
    await d.e2eSelectTab(id: tree["f1"])
    _ = try await ctx.readyBrowser(d, w, tree["f1"])
    let f1 = try page("f1")
    try await ctx.waitUntil("f1 loaded again", timeout: 10) { !f1.liveState.loadState.isLoading }
    await ctx.sleep(2)
    let againMark = iconLooks.count
    let again = await frames({ _ = runtime.discard(next) }, ctx)
    ctx.log(String(format: "on screen again, one page freed: %d root layouts, %d row layouts, longest turn %.1f ms", again.root, again.rows, again.longestMs))
    ctx.expect(next.liveState.isDiscarded, "on screen again: the page was freed")
    if layouts {
      ctx.expect(again.rows >= 20, "on screen again: the fade plays", "\(again.rows) row layouts")
    } else {
      let looks = iconLooks.dropFirst(againMark)
      ctx.expect(faded(next.id, looks), "on screen again: the fade plays", describe(next.id, looks))
    }
  }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// UIUnseenRowFadeTests' yardstick: the icon's fade plays in Core Animation (`TabRow.layoutFaviconLook`), and the row
// lays out once, so the row layouts can't show it. Each new look of a row's icon is recorded with the opacity motion
// Core Animation got for it (`UnseenRowFade.iconLooksForTesting`): the half-second fade on screen, none while Dew is
// unseen and not in front.
extension UnseenRowFadeE2E {
  static var fadeLaysOutRowEachFrame: Bool { false }

  static func recordIconLooks(_ on: Bool) {
    UnseenRowFade.iconLooksForTesting = on ? [] : nil
  }

  static var iconLooks: [IconLook] {
    (UnseenRowFade.iconLooksForTesting ?? []).map { IconLook(page: $0.page, grey: $0.grey, fadeSeconds: $0.fadeSeconds) }
  }
}
