#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

/// `probed`: the run-loop probe read the card's commit (it fires once the bar's field is in the window).
private struct Click { var oneFrame: Bool; var probed: Bool; var first: Double; var still: Double; var settled: [UInt8]? }

private final class Box { var cardPass: (pane: Bool, row: Bool)?; var whole = false; var frame: CGImage? }

/// A click on the sidebar's New Page row shows the command bar's card, the New Page in the pane and its row in the list
/// in one frame (`AppEffects.openCommandBarForNewPage`), as ⌘T does. Before (`DEW_NEWPAGE_OLD=1`, flipped in process
/// here as `AppEffects.newPageOld`), the click's frame had the card alone over the page left behind, and the pane, the
/// palette and the row came a commit later: the whole window changed again ~100 ms after the card (4.01).
///
/// 1,714 pages in 21 workspaces (`wso-speed`'s seed) + a front workspace of 31 pages, a loaded page shown. Both sidebar
/// modes as timing runs have them (Classic sidebar on: column; off: row), both arms interleaved, first with no
/// assistive app, then with the app's accessibility tree read before every click (an AX client, as a timing tool's).
extension UISuites {
  func addNewPageClickTests(_ s: E2ESuite) {
    s.test("sidebar: a click on New Page shows its command bar, the New Page and its row in one frame, column and row, AX off and on (DEW_NEWPAGE_OLD=1 arm too: card first, the rest a commit later); same settled look, the field has the keyboard, Esc goes back",
           timeout: 300, requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      try await Self.newPageClick(ctx)
    }
  }

  @MainActor private static func axReadAll() -> Int {
    var count = 0
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    func walk(_ e: AXUIElement, _ depth: Int) {
      guard depth < 80 else { return }
      count += 1
      _ = attr(e, kAXRoleAttribute)
      _ = attr(e, "AXIdentifier")
      for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
    }
    walk(AXUIElementCreateApplication(getpid()), 0)
    return count
  }

  /// The AppKit twin runs this test (its sidebar is `TwinSidebar`), as `AXDumpSuite.appKind` tells the apps apart.
  private static var newPageClickInTwin: Bool { NSClassFromString("Dew.TwinSidebar") != nil }

  /// `layer`'s tree as committed, rendered into a bitmap at its scale.
  private static func layerImage(_ layer: CALayer) -> CGImage? {
    let scale = max(1, layer.contentsScale), size = layer.bounds.size
    guard size.width > 0, size.height > 0,
          let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
    // The list's layers are flipped (top-left origin), the bitmap's origin is bottom-left.
    context.translateBy(x: 0, y: size.height * scale)
    context.scaleBy(x: scale, y: -scale)
    layer.render(in: context)
    return context.makeImage()
  }

  /// Window: the first capture that changed (≥ 2 of 64-wide cells by > 6 luma levels), and still: the last capture whose
  /// change, at the rate of a 120 Hz frame, moved ≥ 2 cells by > 6 (the rig's rule). Ms after `t0`; NaN: none.
  private static func changes(_ samples: [E2EScreenSampler.Sample], since t0: TimeInterval) -> (first: Double, still: Double) {
    func luma(_ thumb: [UInt8]?) -> [Double]? {
      guard let thumb, thumb.count >= 4 else { return nil }
      return stride(from: 0, to: thumb.count - 3, by: 4).map { 0.299 * Double(thumb[$0]) + 0.587 * Double(thumb[$0 + 1]) + 0.114 * Double(thumb[$0 + 2]) }
    }
    var first = Double.nan, still = Double.nan
    let lumas = samples.map { luma($0.thumb) }
    if let baseIndex = samples.lastIndex(where: { $0.time < t0 }), let base = lumas[baseIndex], baseIndex + 1 < samples.count {
      for i in (baseIndex + 1)..<samples.count {
        guard let a = lumas[i - 1], let b = lumas[i] else { continue }
        let scale = 8.333 / max(1, (samples[i].time - samples[i - 1].time) * 1000)
        if first.isNaN, zip(base, b).filter({ abs($0 - $1) > 6 }).count >= 2 { first = (samples[i].time - t0) * 1000 }
        if zip(a, b).filter({ abs($0 - $1) * scale > 6 }).count >= 2 { still = (samples[i].time - t0) * 1000 }
      }
    }
    return (first, still)
  }

  private static func median(_ xs: [Double]) -> Double {
    let s = xs.filter { !$0.isNaN }.sorted()
    guard !s.isEmpty else { return .nan }
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
  }

  /// In each setup a warm-up, then 2 clicks of each arm, each sampled until the window has been still for 300 ms (at most
  /// 1.3 s), except the first of each arm, whose last capture is the arm's settled look (sampled for the whole 1.3 s).
  /// Two old-arm clicks, not one: the probe saw both the pane and the row in about 1 old click in 16 (test runs,
  /// 2026-11-20), and the old arm's check is that not every one of its clicks did.
  @MainActor private static func newPageClick(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let env = try ctx.unwrap(app.commandSystem, "command system").env
    try ctx.require(E2ECapture.isAvailable, "window captures")
    try await ctx.env.ensureForeground(w)
    let undock = LagLayout.dock(app)
    let saved = (classic: app.preferences.classicSidebar, anim: app.preferences.enableAnimations, old: AppEffects.newPageOld)
    ctx.onCleanup {
      AppEffects.newPageOld = saved.old
      app.preferences.enableAnimations = saved.anim
      app.preferences.classicSidebar = saved.classic
      undock()
    }
    app.preferences.enableAnimations = true

    let seeded = try await WorkspaceOverviewSpeedSuites.seed(ctx, app)
    ctx.log("seeded \(seeded.sizes.count) workspaces, \(seeded.sizes.reduce(0, +)) pages")
    // The seed goes with the test: later specs of the same run don't carry its 1,714 pages, nor its lock
    // undo entries (they hold the deleted pages; a later Undo would take one).
    ctx.onCleanup {
      app.undoStack.removeAll { _ in true }
      for workspace in app.library.workspaces where seeded.ids.contains(workspace.id) {
        app.actions.deleteWorkspace(workspace, undoable: false, userInitiated: false)
      }
    }
    // New pages list newest first: made in this order, S is the first page, right under the New Page row (in view).
    let t = try await ctx.workspace(d, "New Page click", tree: (1...30).reversed().map { (String(format: "p%02d", $0), []) } + [("S", [])])
    let pageS = try ctx.unwrap(UUID(uuidString: t["S"]).flatMap(app.findTab), "S")
    let ws = try ctx.unwrap(pageS.workspace, "the front workspace")
    // Read each time: the sidebar's list is made again when the mode changes (Classic sidebar off brings the workspace row).
    @MainActor func tabList() throws -> TabListController { try ctx.unwrap(app.dragController.tabList, "tab list") }
    let content = try ctx.unwrap(w.contentView, "content view")
    let region = content.convert(content.bounds, to: nil)

    @MainActor func live() -> Int { ws.tabs.filter { !$0.liveState.pendingDeletion }.count }
    @MainActor func ready() async throws {
      if env.modals.modal != nil {
        await E2EInput.press(.escape, in: w)
        _ = await ctx.poll(timeout: 3) { env.modals.modal == nil }
      }
      for page in ws.tabs where page.isFreshNewPage { app.actions.removeTab(page, userInitiated: false, canUndo: false) }
      if app.currentWorkspace !== ws || ws.primaryTab !== pageS { await d.e2eSelectTab(id: pageS.id.uuidString) }
      _ = try await ctx.readyBrowser(d, w, pageS.id.uuidString)
      await E2EInput.move(to: NSPoint(x: content.bounds.maxX - 60, y: content.bounds.midY), in: w)
      let list = try tabList()
      _ = await ctx.poll(timeout: 2) {
        list.tables.allSatisfy { table in
          (0..<table.numberOfRows).allSatisfy { table.rowView(atRow: $0, makeIfNecessary: false)?.layer?.animationKeys()?.isEmpty ?? true }
        }
      }
      await ctx.sleep(0.35)
    }
    @MainActor func newPageRow() throws -> NSPoint? {
      let list = try tabList()
      guard let index = list.rows.firstIndex(where: { $0.debugID == "create.main" }), let (table, row) = list.place(ofRow: index) else { return nil }
      if !table.visibleRect.intersects(table.rect(ofRow: row)) { table.scrollRowToVisible(row) }
      let frame = table.convert(table.rect(ofRow: row), to: nil)
      return NSPoint(x: frame.minX + 70, y: frame.midY)
    }

    var settledLooks: [String: [String: [UInt8]]] = [:]
    var failures = 0

    for axOn in [false, true] {
      for (mode, classic) in [("column", true), ("row", false)] {
        app.preferences.classicSidebar = classic
        await ctx.sleep(1.0)
        try await ready()
        if axOn { ctx.log("\(mode): AX elements \(Self.axReadAll())") }
        var clicks: [String: [Click]] = [:]
        // (round, arm): round 0 is the warm-up, not counted.
        let plan: [(Int, Bool)] = [(0, false), (1, false), (1, true), (2, true), (2, false)]
        for (round, old) in plan {
          do {
            let arm = old ? "old" : "new"
            AppEffects.newPageOld = old
            try await ready()
            let point = try ctx.unwrap(try newPageRow(), "\(mode): the New Page row")
            let list = try tabList()
            if axOn { _ = Self.axReadAll() }
            await ctx.sleep(0.2)
            let before = live()

            // The first pass after a Core Animation commit with the card in the window: what else it carried.
            let box = Box()
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                                                              true, 2_000_100) { _, _ in
              MainActor.assumeIsolated {
                guard box.cardPass == nil, let field = CommandBarFieldRegistry.field, field.window === w, !field.isHiddenOrHasHiddenAncestor else { return }
                let page = ws.primaryTab
                // The row made in that pass, in both modes: its row view laid out and in the list's visible part. In row
                // mode it sits right under the New Page button; in column mode the button is the list's last row, kept on
                // the bottom edge as a copy, and the new page's row comes right above it, in sight once the copy lets go
                // (`TabListController.layOutForNewPage`). `whole`: all of it in sight, for the log only: the list can
                // stop with the row's last point just under its bottom edge, on main too.
                let place = page.flatMap { list.rowIndex(ofTab: $0.id) }.flatMap(list.place(ofRow:))
                let made = place.map { place in
                  place.table.rowView(atRow: place.row, makeIfNecessary: false) != nil
                    && place.table.visibleRect.intersects(place.table.rect(ofRow: place.row))
                } == true
                box.whole = place.map { $0.table.visibleRect.contains($0.table.rect(ofRow: $0.row)) } == true
                box.cardPass = (app.displayedPrimaryTab === page && page?.isFreshNewPage == true, page?.isFreshNewPage == true && made)
                // When the new arm's row is missing: the list as that commit left it (its layers, rendered here: no layout,
                // no window server). Only then, so a passing click's timing isn't skewed and no capture is kept.
                if !made, !old, let layer = list.container?.layer { box.frame = Self.layerImage(layer) }
              }
            }!
            let sampler = try ctx.unwrap(E2EScreenSampler(window: w, rect: region, thumbnails: true), "sampler")
            try await ctx.firstCapture(sampler, settle: 0.15)
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            // As the rig clicks: the pointer moved there with it, down and up at once (from the up).
            if let e = E2EInput.mouseEvent(.mouseMoved, at: point, in: w, clickCount: 0, pressure: 0) { E2EInput.dispatch(e, via: .post) }
            if let e = E2EInput.mouseEvent(.leftMouseDown, at: point, in: w) { E2EInput.dispatch(e, via: .post) }
            let up = try ctx.unwrap(E2EInput.mouseEvent(.leftMouseUp, at: point, in: w, pressure: 0), "mouse up")
            E2EInput.dispatch(up, via: .post)
            let opened = await ctx.poll(timeout: 3) { env.modals.modal != nil && live() == before + 1 }
            // The click that gives its arm's settled look (the first of each arm in a setup) samples the whole 1.3 s: the
            // look is the last capture, and a stop at the first still 300 ms caught a window still changing (test runs,
            // 2026-11-20: 75 % of pixels off the other arm's).
            if settledLooks["\(mode)\(axOn)"]?[arm] == nil {
              await ctx.sleep(1.3)
            } else {
              // Until the window has been still for 300 ms after its last change, at most 1.3 s after the click.
              while ProcessInfo.processInfo.systemUptime - up.timestamp < 1.3 {
                let lastChange = Self.changes(sampler.snapshot, since: up.timestamp).still
                // Never before the probe has read the card's commit.
                if box.cardPass != nil, !lastChange.isNaN, (ProcessInfo.processInfo.systemUptime - up.timestamp) * 1000 - lastChange >= 300 { break }
                await ctx.sleep(0.05)
              }
            }
            CFRunLoopObserverInvalidate(observer)
            let samples = sampler.stop()
            guard ctx.expect(opened, "\(mode) \(arm) r\(round): the click made a New Page and opened its bar", "pages \(before) → \(live())") else {
              failures += 1
              continue
            }
            ctx.expect(ws.primaryTab?.isFreshNewPage == true && app.displayedPrimaryTab === ws.primaryTab, "\(mode) \(arm) r\(round): the New Page shows")
            ctx.expect(CommandBarFieldRegistry.field?.tookKeyboard == true, "\(mode) \(arm) r\(round): the bar's field has the keyboard")

            let (first, still) = Self.changes(samples, since: up.timestamp)
            let card = box.cardPass ?? (false, false)
            if let frame = box.frame, let png = E2ECapture.pngData(frame) {
              ctx.attach(png, name: "newpage-card-pass-\(mode)-r\(round)-\(card.row ? "row" : "no-row").png")
            }
            let click = Click(oneFrame: card.pane && card.row, probed: box.cardPass != nil, first: first, still: still, settled: samples.last?.thumb)
            ctx.log(String(format: "%@ %@ %@ r%d: card's commit carried the pane %@, the row %@ (whole %@); first change %.1f, still %.1f ms",
                           mode, axOn ? "AX" : "no AX", arm, round, card.pane ? "yes" : "no", card.row ? "yes" : "no", box.whole ? "yes" : "no", first, still))
            if round > 0 { clicks[arm, default: []].append(click) }
            if settledLooks["\(mode)\(axOn)"]?[arm] == nil, let look = click.settled { settledLooks["\(mode)\(axOn)", default: [:]][arm] = look }

            await E2EInput.press(.escape, in: w)
            try await ctx.waitUntil("\(mode) \(arm) r\(round): Esc gives the New Page up, back on S", timeout: 5) {
              env.modals.modal == nil && live() == before && ws.primaryTab === pageS
            }
          }
        }

        let tag = "\(mode) \(axOn ? "AX" : "no AX")"
        let new = clicks["new"] ?? [], old = clicks["old"] ?? []
        ctx.expect(new.allSatisfy(\.oneFrame), "\(tag): every click's card came in the same commit as the New Page and its row",
                   "\(new.filter(\.oneFrame).count) of \(new.count)")
        // The probe tells the arms apart: before, the card's commit had neither (the row and the pane came a commit later).
        // Today's app only. The AppKit twin's old arm comes in one commit too: its views update in its update cycle's
        // flush, just before the run loop waits (TwinUpdateCycle), after the click's next-turn refresh and row pass, so
        // the bar's card never went out alone there. Logged for the twin, not checked.
        // Only clicks the probe read count: one it never read has neither, which proves nothing about the arms.
        let probedOld = old.filter(\.probed)
        if Self.newPageClickInTwin {
          ctx.log("\(tag): twin, DEW_NEWPAGE_OLD=1: \(probedOld.filter(\.oneFrame).count) of \(probedOld.count) probed in one commit too (its update cycle runs after the next turn's refresh; \(old.count) old clicks)")
        } else {
          ctx.expect(!probedOld.isEmpty && probedOld.filter(\.oneFrame).count < probedOld.count,
                     "\(tag): with DEW_NEWPAGE_OLD=1 the card's commit came without the New Page or its row",
                     "\(probedOld.filter(\.oneFrame).count) of \(probedOld.count) probed had both (\(old.count) old clicks)")
        }
        let (nFirst, oFirst) = (Self.median(new.map(\.first)), Self.median(old.map(\.first)))
        let (nStill, oStill) = (Self.median(new.map(\.still)), Self.median(old.map(\.still)))
        ctx.log(String(format: "%@ medians (n %d / %d): first change %.1f vs old %.1f ms; still %.1f vs old %.1f ms (%+.1f)",
                       tag, new.count, old.count, nFirst, oFirst, nStill, oStill, nStill - oStill))
        let key = "\(mode)_\(axOn ? "ax" : "noax")"
        ctx.metric("newpage_click.\(key).still.new", nStill)
        ctx.metric("newpage_click.\(key).still.old", oStill)
        ctx.metric("newpage_click.\(key).first.new", nFirst)
        ctx.metric("newpage_click.\(key).first.old", oFirst)
        // Timings are metrics only (2 clicks an arm; a late change ~650-740 ms after the click came in both arms on one Mac):
        // the commit probe above tells the arms apart, and timing runs read the gain.
        let looks = settledLooks["\(mode)\(axOn)"] ?? [:]
        let diff = E2EScreenSampler.changedFraction(looks["new"], looks["old"])
        ctx.expect((diff ?? 1) < 0.01, "\(tag): the settled window looks the same in both arms", diff.map { String(format: "%.3f %% of pixels", $0 * 100) } ?? "not compared")
        ctx.metric("newpage_click.\(key).settled_diff_pct", (diff ?? .nan) * 100, unit: "%")
      }
    }
    ctx.expect(failures == 0, "every click opened a New Page")
    AppEffects.newPageOld = saved.old
    try await ready()
  }
}
