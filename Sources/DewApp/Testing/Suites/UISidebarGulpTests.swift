#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private struct Tick {
  var at: CFTimeInterval; var bodies: Int; var rootLayouts: Int; var rowLayouts: Int
  var sample: DragPreviewPanel.E2EGulpSample?; var icon: CGPoint?
}

private final class Ticks { var all: [Tick] = [] }

private struct Gulp {
  var landing: Double; var end: Double; var frames: Int; var bodies: Int; var rootLayouts: Int; var rowLayouts: Int
  var dropped: Int; var debtMs: Double; var steps: Int; var ticks: Int; var retargets: Int; var resizes: Int
  var pathError: CGFloat; var scaleError: CGFloat; var opacityError: Double
}

/// A page dropped into a closed folder is swallowed by its icon as a Core
/// Animation move (`DragPreviewPanel.gulp`): the same path and curve (`FolderGulpPath`), heading for the icon's latest
/// place, landing `FolderDropIn.landsAt` of the way through, and a new drag cuts it short with the page in.
/// `DEW_GULP_SWIFTUI=1` (or an earlier switch of the ladder, `SidebarDragFixes.gulpSwiftUI`) steps it from the main
/// thread as before: run both arms. Per gulp it logs the root's bodies and layouts and the row layouts per frame, the
/// frames dropped, and when it landed and ended. Counters are a provisional diagnostic, never a score.
extension UISuites {
  func addSidebarGulpTests(_ s: E2ESuite) {
    s.test("drag gulp: a page dropped into a closed folder 6 times goes in on the same path and lands on time, logging the root's bodies and the row layouts per gulp frame; a new drag cuts a gulp short with the page in",
           timeout: 120, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      await ctx.pinnedSectionOn()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.require(FolderDropIn.plays(app), "animations on, Reduce Motion off")
      if !E2EViewFrames.enabled { try ctx.skip("--e2e-frames=off: the folder's row has no frame to drop on") }
      let swiftUI = SidebarDragFixes.gulpSwiftUI
      ctx.log(swiftUI ? "DEW_GULP_SWIFTUI=1 (or an earlier switch of the ladder): the main thread steps the gulp"
                      : "Core Animation runs the gulp")
      let names = ["a", "b", "c1", "c2", "c3", "c4", "c5", "c6", "f", "g", "e"]
      let t = try await ctx.workspace(d, "Gulp", tree: names.map { ($0, []) })
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
      let pages = try t.order.map { id in try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == id }, "page") }
      guard case .folder(let folder)? = app.actions.group([pages[0], pages[1]]) else { try ctx.fail("a folder") }
      folder.name = "Reading"
      app.actions.goToTab(pages[10])
      app.actions.toggleCollapse(folder)
      let rowTag = "folderRow.\(folder.id.uuidString)"
      try await ctx.waitUntil("the closed folder's row", timeout: 3) {
        folder.isCollapsed && E2EViewFrames.frame(rowTag, in: w) != nil
      }
      @MainActor func panel() -> DragPreviewPanel? {
        let panels = NSApp.windows.compactMap { $0 as? DragPreviewPanel }
        return panels.first { $0.isVisible } ?? panels.first
      }
      @MainActor func previewShown() -> Bool { panel()?.isVisible == true }
      let content = try ctx.unwrap(w.contentView, "content view")
      let duration = Motion.duration(FolderDropIn.gulpDuration)  // the gulp at the app's length, as DragController passes it

      var gulps: [Gulp] = []

      for i in 0..<6 {
        let page = pages[2 + i]
        FolderGulpCounters.reset()
        let landings = FolderDropIn.landings(of: folder.id, app)
        let ticks = Ticks()
        let timer = E2EFrameTimer()
        timer.onTick = { now in
          ticks.all.append(Tick(at: now, bodies: RootView.bodies, rootLayouts: SidebarCellCounters.rootLayouts,
                                rowLayouts: SidebarCellCounters.layouts, sample: panel()?.e2eGulpSample(),
                                icon: FolderIconAnchors.screenCenter(of: folder.id, in: w)))
        }
        timer.start(on: content, capacity: 600)
        let r = try await ctx.dragOnto(d, w, page.id.uuidString, onto: { E2EViewFrames.frame(rowTag, in: w) },
                                       label: "the closed folder's row", lighting: nil)
        try await ctx.waitUntil("drop \(i + 1): the page landed", timeout: 1.5) {
          FolderDropIn.landings(of: folder.id, app) == landings + 1 && app.sidebar.dropIn == nil
        }
        try await ctx.waitUntil("drop \(i + 1): the preview swallowed and gone", timeout: 1.5) { !previewShown() }
        await ctx.sleep(0.05)
        timer.stop()
        ctx.expectEqual(FolderLayout.pages(in: folder).last?.id, page.id, "drop \(i + 1): the page at the folder's end")
        ctx.expect(folder.isCollapsed, "drop \(i + 1): the folder stays closed")
        ctx.expectEqual(FolderGulpCounters.gulps, 1, "drop \(i + 1): one gulp")
        ctx.expectEqual(FolderGulpCounters.cancels, 0, "drop \(i + 1): not cut short")
        let (began, landed, ended) = (FolderGulpCounters.began, FolderGulpCounters.landed, FolderGulpCounters.ended)
        guard began > 0, landed >= began, ended >= landed else {
          ctx.expect(false, "drop \(i + 1): the gulp began, landed and ended", "began \(began), landed \(landed), ended \(ended)")
          continue
        }
        let inside = ticks.all.filter { $0.at >= began && $0.at <= ended }
        let before = ticks.all.last { $0.at < began } ?? inside.first
        let after = inside.last
        let frames = max(1, inside.count)
        let intervals = timer.intervals(from: began, to: ended)
        let threshold = timer.refreshMs * 1.5
        // The path: in the Core Animation arm, what's shown against `FolderGulpPath` with the icon's latest place.
        var pathError: CGFloat = 0, scaleError: CGFloat = 0, opacityError = 0.0, sampled = 0
        for tick in inside {
          guard let sample = tick.sample, sample.t.isFinite, sample.t > 0, sample.t < 1 else { continue }
          sampled += 1
          // Against the icon's latest place, or the one before when this frame doesn't show the latest move yet.
          let off = [sample.end, sample.previousEnd].map { end -> CGFloat in
            let want = FolderGulpPath.pivot(from: sample.cursor, to: end, at: sample.t)
            return hypot(sample.pivot.x - want.x, sample.pivot.y - want.y)
          }.min() ?? 0
          pathError = max(pathError, off)
          scaleError = max(scaleError, abs(sample.scale - FolderGulpPath.scale(at: sample.t)))
          opacityError = max(opacityError, abs(sample.opacity - FolderGulpPath.opacity(at: sample.t)))
        }
        let gulp = Gulp(landing: landed - began, end: ended - began, frames: frames,
                        bodies: (after?.bodies ?? 0) - (before?.bodies ?? 0),
                        rootLayouts: (after?.rootLayouts ?? 0) - (before?.rootLayouts ?? 0),
                        rowLayouts: (after?.rowLayouts ?? 0) - (before?.rowLayouts ?? 0),
                        dropped: intervals.filter { $0 > threshold }.count, debtMs: timer.debt(intervals),
                        steps: FolderGulpCounters.steps, ticks: FolderGulpCounters.ticks, retargets: FolderGulpCounters.retargets,
                        resizes: FolderGulpCounters.resizes, pathError: pathError, scaleError: scaleError, opacityError: opacityError)
        gulps.append(gulp)
        ctx.log(String(format: "gulp %d: landed %.3f s, ended %.3f s, %d frames; per frame: root bodies %.2f, root layouts %.2f, row layouts %.2f; dropped %d (debt %.1f ms); steps %d, icon checks %d, icon moves %d, panel grown %d; path off by ≤ %.2f pt, scale ≤ %.3f, opacity ≤ %.3f",
                       i + 1, gulp.landing, gulp.end, frames, Double(gulp.bodies) / Double(frames),
                       Double(gulp.rootLayouts) / Double(frames), Double(gulp.rowLayouts) / Double(frames), gulp.dropped,
                       gulp.debtMs, gulp.steps, gulp.ticks, gulp.retargets, gulp.resizes, gulp.pathError, gulp.scaleError,
                       gulp.opacityError))
        // Both arms: in at `landsAt` of the way, gone at its end (the step loop's clock can only run late).
        ctx.expect(gulp.landing >= duration * FolderDropIn.landsAt - 0.017, "drop \(i + 1): lands no earlier than \(FolderDropIn.landsAt) of the way",
                   String(format: "%.3f s", gulp.landing))
        ctx.expect(gulp.end >= duration - 0.017, "drop \(i + 1): ends no earlier than its duration", String(format: "%.3f s", gulp.end))
        if !swiftUI {
          // Core Animation's clock is the wall clock: on time unless the main thread is held past it.
          ctx.expect(gulp.landing <= duration * FolderDropIn.landsAt + 0.05, "drop \(i + 1): lands on time",
                     String(format: "%.3f s", gulp.landing))
          ctx.expectEqual(gulp.steps, 0, "drop \(i + 1): no main-thread step")
          ctx.expect(sampled >= 3, "drop \(i + 1): the gulp sampled on screen", "\(sampled) frames")
          ctx.expect(gulp.pathError <= 1, "drop \(i + 1): on the path to the icon's latest place", String(format: "%.2f pt", gulp.pathError))
          ctx.expect(gulp.scaleError <= 0.01 && gulp.opacityError <= 0.01, "drop \(i + 1): the shrink and the fade on their curves",
                     String(format: "scale %.3f, opacity %.3f", gulp.scaleError, gulp.opacityError))
          if let last = inside.last(where: { $0.sample != nil }), let sample = last.sample, let icon = last.icon {
            ctx.expect(hypot(sample.end.x - icon.x, sample.end.y - icon.y) <= 2, "drop \(i + 1): heading for where the icon is",
                       "end \(sample.end), icon \(icon)")
          }
        } else {
          ctx.expect(gulp.steps > 0, "drop \(i + 1): the main thread steps it")
        }
        if i == 5 { await ctx.afterDrop(d, r, "six pages into a closed folder", persisted: true) }
      }
      func mean(_ key: (Gulp) -> Double) -> Double { gulps.isEmpty ? 0 : gulps.map(key).reduce(0, +) / Double(gulps.count) }
      ctx.log(String(format: "%@ over %d gulps: per frame root bodies %.2f, root layouts %.2f, row layouts %.2f; dropped %.1f a gulp; landed %.3f s, ended %.3f s",
                     swiftUI ? "SwiftUI arm" : "Core Animation arm", gulps.count, mean { Double($0.bodies) / Double($0.frames) },
                     mean { Double($0.rootLayouts) / Double($0.frames) }, mean { Double($0.rowLayouts) / Double($0.frames) },
                     mean { Double($0.dropped) }, mean(\.landing), mean(\.end)))

      // A new drag cuts the gulp short: the page goes in at once and the new drag's preview is whole.
      FolderGulpCounters.reset()
      let landings = FolderDropIn.landings(of: folder.id, app)
      try await ctx.env.ensureForeground(w)
      let src = try ctx.unwrap(await ctx.rowFrame(d, pages[8].id.uuidString), "f's row")
      let g = await E2EDragGesture.begin(at: NSPoint(x: src.minX + src.width * 0.3, y: src.midY), in: w)
      await g.move(to: NSPoint(x: g.position.x + 12, y: g.position.y + 14), duration: 0.06)
      try await ctx.waitUntil("f's drag", timeout: 1) { d.e2eDragProjection() != nil }
      for attempt in 0..<4 {
        let row = try ctx.unwrap(E2EViewFrames.frame(rowTag, in: w), "the closed folder's row")
        await g.move(to: NSPoint(x: row.midX, y: row.midY), duration: attempt == 0 ? 0.35 : 0.08)
        await g.hover(0.08)
        if E2EViewFrames.frame(rowTag, in: w) == row { break }
      }
      // A closed folder's row takes the page in once it's held there (`TabDragSession.attachDwell`): released before, the
      // row places it beside the folder.
      try await ctx.waitUntil("the closed folder's row holds f", timeout: 1) { app.sidebar.tabDrag?.folderTarget === folder }
      await g.release(hold: 0.02)
      // g's drag begins as soon as f's gulp has begun, well before its landing time (the drag's start, as its row's
      // gesture calls it), so it always cuts the gulp short.
      try await ctx.waitUntil("f's gulp began", timeout: 1) { FolderGulpCounters.began > 0 }
      app.dragController.beginTabDrag(pages[9])
      let cutAt = CACurrentMediaTime()
      let began = FolderGulpCounters.began
      ctx.expect(cutAt - began < duration * FolderDropIn.landsAt, "before its landing time",
                 String(format: "%.3f s into the gulp", cutAt - began))
      try await ctx.waitUntil("f landed as g's drag began", timeout: 0.5) {
        FolderDropIn.landings(of: folder.id, app) == landings + 1 && app.sidebar.dropIn == nil
      }
      ctx.expectEqual(FolderGulpCounters.cancels, 1, "g's drag cut f's gulp short")
      ctx.expect(FolderGulpCounters.landed - began < duration * FolderDropIn.landsAt, "f went in when g's drag began")
      ctx.expectEqual(FolderLayout.pages(in: folder).last?.id, pages[8].id, "f in the folder")
      let preview = try ctx.unwrap(panel(), "the drag's preview")
      ctx.expect(preview.isVisible && preview.alphaValue == 1, "g's preview shows")
      if !swiftUI { ctx.expect(preview.e2eGulpCleared, "no gulp left on g's preview") }
      // Ended with no drop (as a mouse-down elsewhere ends one): nothing changes.
      app.dragController.finish()
      _ = await ctx.poll(timeout: 1.5, interval: 0.01) { d.e2eDragProjection() == nil }
      ctx.expect(FolderLayout.folder(of: pages[9]) == nil, "g stays out of the folder")
    }
  }
}
