#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Captures for a look at Favorites with none yet: nothing above the workspace's title at rest, and the drop
/// area coming in as a page is picked up (as the Pinned section's "Drop here to pin" does), lit over it, then the new
/// tile. The sidebar as a person has it by default (Classic sidebar off: the workspace row and the Pinned section).
/// Stills light and dark: `pixel/favorites-drop/<state>/<look>.png`; a frame every step of the drag for a clip:
/// `pixel/favorites-drop/clip-<look>/fNNN-<ms>.png` (the sidebar, cropped). Run by name only (`pixel-favorites-drop`),
/// at 2x with `DEW_E2E_PIXEL_2X=1`.
final class PixelFavoritesDropSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-favorites-drop", explicitOnly: true) { s in
      s.summary = "Favorites with none yet: hidden at rest, the drop area comes in on a page drag (stills + clip frames)"
      s.test("favorites-drop: none at rest, the drop area on a drag, lit over it, the tile after", timeout: 400,
             requires: [.shellDriver, .fixtures, .captures]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let scheme = app.colorScheme
        let frame = w.frame, shown = app.layout.showLeftPanel, floating = app.layout.leftPanelFloatingEnabled
        ctx.onCleanup {
          app.colorScheme = scheme
          app.setLeftPanel(showing: shown, floating: floating)
          w.setFrame(frame, display: true)
        }
        // No favorite: the set emptied, put back after.
        let original = app.library.allFavorites.compactMap { tab in tab.favoriteScope.map { (tab, $0) } }
        for (tab, _) in original { app.effects.unload(tab); app.library.removeFavorite(tab) }
        ctx.onCleanup {
          for tab in app.library.allFavorites { app.effects.unload(tab); app.library.removeFavorite(tab) }
          for (tab, scope) in original { app.library.insertFavorite(tab, in: scope) }
        }
        app.setLeftPanel(showing: true, floating: false)
        try await PixelScreen.moveToTwoX(w, ctx)
        w.setContentSize(NSSize(width: 1200, height: 760))
        if let screen = w.screen ?? NSScreen.main {
          let v = PixelScreen.area(screen)
          w.setFrameOrigin(NSPoint(x: v.minX + (v.width - w.frame.width) / 2, y: v.minY + (v.height - w.frame.height) / 2))
        }
        app.colorScheme = .light
        await ctx.sleep(0.8)
        let t = try await ctx.workspace(d, "Favorites", tree: [("Design notes", []), ("Inbox", []), ("Roadmap", []),
                                                                ("Standup", []), ("Docs", []), ("Calendar", [])])
        let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "the workspace")
        ws.title = "Work"
        try ctx.require(app.library.favorites(for: ws).isEmpty, "no favorite", "\(app.library.favorites(for: ws).count)")
        let away = NSPoint(x: (w.contentView?.bounds.maxX ?? 1200) - 60, y: (w.contentView?.bounds.midY ?? 380))
        await E2EInput.hover(to: away, in: w)
        await ctx.sleep(1)
        ctx.expect(E2EViewFrames.frame("applets.add", in: w) == nil, "no Add favorites box at rest")

        /// The sidebar's pixels (+1 pt), saved as `name`.
        @MainActor func save(_ name: String, settled: Bool) {
          let full = "pixel/favorites-drop/\(name)"
          guard !E2EPrivacy.enabled else { ctx.log("\(full): not kept (private run)"); return }
          PixelScreen.grabbed(w, full)
          let grabbed = settled ? E2ESettledCapture.image(w, name: full).image : E2ECapture.windowImage(w)
          guard let image = grabbed, ctx.environmentBlock == nil else { ctx.log("\(full): no image"); return }
          let scale = CGFloat(image.width) / w.frame.width
          let sidebar = E2EViewFrames.frame("sidebar", in: w) ?? NSRect(x: 0, y: 0, width: 260, height: w.frame.height)
          let area = CGRect(x: 0, y: (w.frame.height - sidebar.maxY) * scale, width: (sidebar.maxX + 1) * scale,
                            height: sidebar.height * scale).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
          guard let crop = image.cropping(to: area), let png = E2ECapture.pngData(crop) else { return }
          let url = ctx.runner.outputDirectory.appendingPathComponent("artifacts", isDirectory: true)
            .appendingPathComponent(full + ".png")
          try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
          try? png.write(to: url)
          ctx.log("captured \(full) (\(crop.width)×\(crop.height) at \(scale)x)")
        }
        @MainActor func stills(_ state: String) async {
          for (name, setting) in [("light", ColorSchemeSetting.light), ("dark", .dark)] {
            if app.colorScheme != setting { app.colorScheme = setting; await ctx.sleep(0.8) }
            save("\(state)/\(name)", settled: true)
          }
          app.colorScheme = .light
          await ctx.sleep(0.6)
        }

        await stills("1-rest")

        /// Picks up `name`, then holds it over the list, then over the drop area, and drops it there. `clip`: a frame
        /// every step from the press on (light or dark), else stills at each state.
        @MainActor func drag(_ name: String, clip look: String?) async throws {
          let id = try ctx.unwrap(t.byName[name], name)
          let row = try ctx.unwrap(await ctx.rowFrame(d, id), "row \(name)")
          let start0 = ProcessInfo.processInfo.systemUptime
          var n = 0
          @MainActor func frame() {
            guard let look else { return }
            save(String(format: "clip-%@/f%03d-%05d", look, n, Int((ProcessInfo.processInfo.systemUptime - start0) * 1000)), settled: false)
            n += 1
          }
          /// Moves to `target` in `steps` short moves, a frame after each (a clip), else in one.
          @MainActor func glide(_ g: E2EDragGesture, to target: NSPoint, duration: TimeInterval, steps: Int) async {
            guard look != nil else { await g.move(to: target, duration: duration); return }
            let from = g.position
            for i in 1...steps {
              var u = Double(i) / Double(steps)
              u = u < 0.5 ? 2 * u * u : 1 - pow(-2 * u + 2, 2) / 2
              await g.move(to: NSPoint(x: from.x + (target.x - from.x) * u, y: from.y + (target.y - from.y) * u),
                           duration: duration / Double(steps))
              frame()
            }
          }
          let start = NSPoint(x: row.minX + row.width * 0.35, y: row.midY)
          await E2EInput.hover(to: start, in: w)
          await ctx.sleep(0.4)
          for _ in 0..<8 { frame(); await ctx.sleep(0.03) }
          let g = await E2EDragGesture.begin(at: start, in: w)
          ctx.onCleanup { await g.release(); app.dragController.finish() }
          await glide(g, to: NSPoint(x: start.x + 14, y: start.y + 10), duration: 0.12, steps: 4)
          try await ctx.waitUntil("a sidebar drag started", timeout: 2) { d.e2eDragProjection() != nil }
          try await ctx.waitUntil("the zero-shift Favorites pill shows", timeout: 2) { E2EViewFrames.frame("applets.dropTab", in: w) != nil }
          for _ in 0..<12 { frame(); await ctx.sleep(0.03) }
          if look == nil { await ctx.sleep(0.5); await stills("2-dragging") }
          let pill = try ctx.unwrap(E2EViewFrames.frame("applets.dropTab", in: w), "the Favorites pill")
          await glide(g, to: NSPoint(x: pill.midX, y: pill.midY), duration: 0.35, steps: 10)
          try await ctx.waitUntil("hovering the pill expands the drop box", timeout: 2) { E2EViewFrames.frame("applets.add", in: w) != nil }
          if let box = E2EViewFrames.frame("applets.add", in: w) {
            await glide(g, to: NSPoint(x: box.midX, y: box.midY), duration: 0.15, steps: 5)
          }
          await g.hover(0.1)
          for _ in 0..<12 { frame(); await ctx.sleep(0.03) }
          if look == nil { await ctx.sleep(0.4); await stills("3-over-drop-area") }
          await g.release()
          for _ in 0..<24 { frame(); await ctx.sleep(0.03) }
          let page = try ctx.unwrap(UUID(uuidString: id).flatMap(app.library.tab(withID:)), "page \(name)")
          try await ctx.waitUntil("\(name) is a favorite", timeout: 3) { page.isFavorite }
          await E2EInput.hover(to: away, in: w)
          await ctx.sleep(0.8)
          if look == nil { await stills("4-dropped") }
        }

        /// Back to none: the favorite made goes (its page is put back in the list by Unfavorite).
        @MainActor func reset() async {
          for tab in app.library.favorites(for: ws) { app.actions.unfavorite(tab) }
          for tab in app.library.favorites(for: ws) { app.effects.unload(tab); app.library.removeFavorite(tab) }
          await E2EInput.hover(to: away, in: w)
          await ctx.sleep(1)
        }

        try await drag("Roadmap", clip: nil)
        await reset()
        try await drag("Standup", clip: "light")
        await reset()
        app.colorScheme = .dark
        await ctx.sleep(0.8)
        try await drag("Docs", clip: "dark")
        app.colorScheme = .light
        await reset()
        // Back to none: no Favorites pill or drop area.
        ctx.expect(E2EViewFrames.frame("applets.dropTab", in: w) == nil && E2EViewFrames.frame("applets.add", in: w) == nil,
                   "no drop pill or area once the drags are over")
      }
    }]
  }
}
