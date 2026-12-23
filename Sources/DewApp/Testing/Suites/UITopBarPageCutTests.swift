#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import QuartzCore

/// The pages' rows in the top bar as a side page slides in and out: each row draws only inside its own page's card, its
/// cut is that card's edge on every frame, and the pinned extensions, resting at the same place in either row, never
/// move. They're the focused page's: with the main page focused they ride its row's edge beside Copy link; focus moving
/// between the pages crossfades them between the rows while both rows' own buttons glide; and a side row too narrow for
/// them has them in its "…". Read frame by frame under the window's held animation clock (`captureMotion`): each card's edge (the main
/// card's layer, the side card's host translation) and each row's cut (its pill's mask, or its whole pill) as drawn.
/// The frames go to `artifacts/topbar-page-cut/<case>/`, the right end of the bar.
private struct CutFrame {
  /// The main card's right edge and the side card's left edge (nil: no side card on screen), window points.
  var mainEdge: CGFloat
  var sideEdge: CGFloat?
  /// What each row can draw, left to right (nil: nothing: hidden, or cut to nothing), and whether a mask cuts it.
  var main: ClosedRange<CGFloat>?
  var mainMasked = false
  var side: ClosedRange<CGFloat>?
  var sideMasked = false
  /// Each pinned icon's and the puzzle's left edge, width and opacity as drawn.
  var pins: [String: (x: CGFloat, width: CGFloat, opacity: Double)] = [:]
  /// What every extensions cluster in sight draws of its icons and puzzle, left to right: the live one and any handed
  /// off, wherever it is, each cut by every mask above it.
  var drawnIcons: [ClosedRange<CGFloat>] = []
  /// Each cluster in sight, where it is (the main row, the side row, or over both rows as it's handed off) and what it draws.
  var clusters: [String] = []
  /// What the clusters before the one being read draw (`drawnIcons`, by cluster), to find two drawing one place.
  var drawnByCluster: [ClosedRange<CGFloat>] = []
  /// An extension's side panel's title as drawn (nil: none in sight).
  var title: ClosedRange<CGFloat>?
  /// A row drawing two extensions clusters in sight at once (one handed off and one arriving in the same row).
  var doubled = false
  /// Clusters in sight of a workspace not in front.
  var stray = 0
  /// Each row's Copy link's left edge as drawn.
  var links: [String: CGFloat] = [:]
}

/// What a case's pinned icons do between its two rests.
private enum CutPins { case holdStill, rideWithLink, crossfade, crossfadeAtOnce, any }

extension UISuites {
  func addTopBarPageCutTests(_ s: E2ESuite) {
    s.test("topbar page cut: as a side page opens and closes, each page's row draws only in its card and the pinned extensions hold still",
           timeout: 240, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let model = try ctx.unwrap(app.extensions?.model, "extensions")
      let panel = app.rightPanel
      let savedLayout = app.preferences.buttonLayout
      let savedPlacement = app.sidebarPlacement
      let savedInSidebar = app.preferences.addressBarInSidebar
      let savedAutoHide = app.preferences.enableAutoHideTopBar
      // The side page's width is the person's and kept: the test drags it to its least, which the next test would open at.
      let savedPanelWidth = panel.savedWidth
      ctx.onCleanup {
        app.setBoolPreference(.enableAutoHideTopbar, savedAutoHide)
        Motion.reduceMotionOverride = nil
        panel.width = savedPanelWidth
        if panel.isShowingOrOpening { panel.showing = false }
        app.preferences.buttonLayout = savedLayout
        app.sidebarPlacement = savedPlacement
        app.setBoolPreference(.addressBarInSidebar, savedInSidebar)
      }
      app.preferences.buttonLayout = .standard
      app.sidebarPlacement = .left
      app.setBoolPreference(.addressBarInSidebar, false)
      app.setLeftPanel(showing: true, floating: false)
      let ids = try await ctx.workspace(d, "Page cut", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      _ = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["main"], "main page"))
      // Four pinned: all four show in the main page's row while it has room.
      let made = [try await ctx.probeExtension(),
                  try await Self.madeExtension(ctx, name: "Reading List", symbol: "bookmark.fill", color: .systemOrange),
                  try await Self.madeExtension(ctx, name: "Night Owl", symbol: "moon.fill", color: .systemPurple),
                  try await Self.madeExtension(ctx, name: "Clip Notes", symbol: "paperclip", color: .systemGreen)]
      for info in made {
        try await ctx.waitUntil("Dew lists \(info.name)", timeout: 10) { model.installed.contains { $0.id == info.id } }
        model.setPinned(info.id, in: workspace.id, pinned: true)
      }
      ctx.onCleanup { for info in made { model.setPinned(info.id, in: workspace.id, pinned: false) } }
      if panel.isShowingOrOpening { panel.showing = false }
      let content = try ctx.unwrap(w.contentView, "content view")
      // The pointer off the bar: no hover plates, no tooltips.
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w)
      // The top bar hiding as a whole (auto-hide here; Focus and a Peek's cover hide it the same way): the pinned icons
      // keep reporting where they are, so a popup open from one keeps pointing at it. Only a row folding them into its
      // "…" drops them (below).
      let extensions = try ctx.unwrap(app.extensions, "extensions")
      try await ctx.waitUntil("the pinned icons report where they are", timeout: 4) {
        made.filter { extensions.iconFrames[$0.id] != nil }.count >= 3
      }
      let framesShown = made.map { extensions.iconFrames[$0.id] }
      app.setBoolPreference(.enableAutoHideTopbar, true)
      try await ctx.waitUntil("the top bar hides", timeout: 8) { !app.chrome.topBarShowing }
      await ctx.sleep(0.25)
      ctx.expect(made.map { extensions.iconFrames[$0.id] } == framesShown,
                 "the top bar hiding keeps the pinned icons where a popup hangs from")
      app.setBoolPreference(.enableAutoHideTopbar, false)
      try await ctx.waitUntil("the top bar shows again", timeout: 4) { app.chrome.topBarShowing }
      await ctx.sleep(0.25)
      let pinIDs = made.map { "extension.pinned.\(ids.ws).\($0.id)" } + ["extension.overflow.\(ids.ws)"]
      let links = ["topbar.button.link", "topbar.side.button.link"]

      @MainActor func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
      }
      @MainActor func sample() -> CutFrame? {
        guard let rootLayer = content.layer, let host = views(SideCardHostView.self, in: content).first else { return nil }
        let root = rootLayer.presentation() ?? rootLayer
        let cards = views(PageCard.self, in: content)
        guard let main = cards.first(where: { !$0.isDescendant(of: host) }), let mainLayer = main.layer else { return nil }
        let mainP = mainLayer.presentation() ?? mainLayer
        var frame = CutFrame(mainEdge: mainP.convert(mainP.bounds, to: root).maxX)
        if host.phase == .entering || host.phase == .leaving, let rest = host.given.place?.card, let hostLayer = host.layer {
          // Sliding: where it rests, moved by the host's translation as drawn.
          let shift = ((hostLayer.presentation() ?? hostLayer).value(forKeyPath: SideCardHostView.keyPath) as? NSNumber)
            .map { CGFloat($0.doubleValue) } ?? 0
          frame.sideEdge = host.convert(rest, to: content).minX + shift
        } else if host.phase == .shown {
          // At rest in the host, moved with the main card's edge (a sidebar coming or going, the divider): the handle's
          // gutter past that edge as drawn, as the shell keeps it.
          frame.sideEdge = frame.mainEdge + ShellGeometry.handleColumn
        }
        // The pages' rows in the top bar (not the sidebar's address, with the address in the sidebar).
        for pill in views(TitlePill.self, in: content) where !pill.isHiddenOrHasHiddenAncestor && pill.window != nil && !pill.inSidebar {
          guard let layer = pill.layer else { continue }
          let p = layer.presentation() ?? layer
          var drawn = p.convert(p.bounds, to: root)
          if let mask = layer.mask {
            let m = mask.presentation() ?? mask
            drawn = p.convert(m.frame, to: root)
          }
          let range: ClosedRange<CGFloat>? = drawn.width > 0.5 && p.opacity > 0.01 ? drawn.minX...drawn.maxX : nil
          if let range {
            let inSight = views(ExtensionPillCluster.self, in: pill).filter { cluster in
              guard !cluster.isHidden, let l = cluster.layer else { return false }
              let c = l.presentation() ?? l
              let r = c.convert(c.bounds, to: root)
              return r.maxX > range.lowerBound + 1 && r.minX < range.upperBound - 1 && Double(c.opacity) > 0.05
            }
            if inSight.count > 1 { frame.doubled = true }
            frame.stray += inSight.filter { $0.workspaceID != app.currentWorkspace?.id }.count
          }
          if pill.side {
            frame.side = range
            frame.sideMasked = layer.mask != nil
          } else {
            frame.main = range
            frame.mainMasked = layer.mask != nil
          }
        }
        if let (view, _) = UIAnchors.tagged("extension.sidePanel.title", in: w, pastLeftEdge: true), !view.isHiddenOrHasHiddenAncestor,
           let first = view.layer {
          let p = first.presentation() ?? first
          var drawn = p.convert(p.bounds, to: root)
          var opacity = Double(p.opacity)
          var layer: CALayer? = first
          while let l = layer, l !== rootLayer {
            let lp = l.presentation() ?? l
            if l !== first { opacity *= Double(lp.opacity) }
            if let mask = l.mask {
              let m = mask.presentation() ?? mask
              drawn = drawn.intersection(lp.convert(m.frame, to: root))
            }
            layer = l.superlayer
          }
          frame.title = !drawn.isNull && drawn.width > 0.5 && opacity > 0.05 ? drawn.minX...drawn.maxX : nil
        }
        for id in links {
          guard let (view, _) = UIAnchors.tagged(id, in: w, pastLeftEdge: true), let layer = view.layer else { continue }
          let p = layer.presentation() ?? layer
          frame.links[id] = p.convert(p.bounds, to: root).minX
        }
        for id in pinIDs {
          guard let (view, _) = UIAnchors.tagged(id, in: w, pastLeftEdge: true), var layer = view.layer else { continue }
          let p = layer.presentation() ?? layer
          var opacity = Double(p.opacity)
          while let parent = layer.superlayer, parent !== rootLayer {
            opacity *= Double((parent.presentation() ?? parent).opacity)
            layer = parent
          }
          let r = p.convert(p.bounds, to: root)
          frame.pins[id] = (r.minX, r.width, opacity)
        }
        for cluster in views(ExtensionPillCluster.self, in: content) where !cluster.isHiddenOrHasHiddenAncestor {
          let lifted = cluster.superview.map { "\(type(of: $0))" } == "PinsOverGap"
          let home = lifted ? "over" : ((cluster.superview as? TitlePill)?.side == true ? "side" : "main")
          var drawnHere: [String] = []
          var ranges: [ClosedRange<CGFloat>] = []
          defer {
            frame.clusters.append("\(home) " + (drawnHere.isEmpty ? "-" : drawnHere.joined(separator: ",")))
            // Handed off over both rows: what it draws counts as a row's would (the rows' own are counted above).
            if lifted, !ranges.isEmpty, cluster.workspaceID != app.currentWorkspace?.id { frame.stray += 1 }
            // No two clusters draw the same place at once: the one handed off and the one taking over meet at an edge.
            for r in ranges where frame.drawnByCluster.contains(where: { other in
              min(r.upperBound, other.upperBound) - max(r.lowerBound, other.lowerBound) > 1
            }) { frame.doubled = true }
            frame.drawnByCluster.append(contentsOf: ranges)
          }
          // Its pinned icons and its puzzle, the 28 pt plates (not the views behind them that span the whole cluster).
          for icon in cluster.subviews where !icon.isHidden && (icon is ExtensionIconButton || icon is ExtensionPillOverflowButton) {
            guard let first = icon.layer else { continue }
            let p = first.presentation() ?? first
            var drawn = p.convert(p.bounds, to: root)
            var opacity = 1.0
            var layer: CALayer? = first
            while let l = layer, l !== rootLayer {
              let lp = l.presentation() ?? l
              opacity *= Double(lp.opacity)
              if let mask = l.mask {
                let m = mask.presentation() ?? mask
                drawn = drawn.intersection(lp.convert(m.frame, to: root))
              }
              layer = l.superlayer
            }
            if !drawn.isNull, drawn.width > 0.5, opacity > 0.05 {
              frame.drawnIcons.append(drawn.minX...drawn.maxX)
              ranges.append(drawn.minX...drawn.maxX)
              drawnHere.append(String(format: "%.0f…%.0f", drawn.minX, drawn.maxX))
            }
          }
        }
        return frame
      }

      /// One open, close or focus change, read at every frame from the rest before to the rest after. `turnBack`: done
      /// 50 ms in, while the cards move (the same toggle again). Icons that hold still are read every 10 ms, finer than
      /// the gap between the cards takes to pass one.
      @MainActor func film(_ name: String, pins: CutPins = .holdStill, turnBack: (() -> Void)? = nil, _ action: () -> Void) async throws {
        await ctx.sleep(0.25)
        let before = sample()
        var frames: [Int: CutFrame] = [:]
        var turned = false
        let times = E2EMotionFrames.every(pins == .holdStill ? 10 : 25, through: 450)
        if E2EShots.enabled {
          let barHeight = Metrics.topBarHeight + ShellGeometry.margin + 8
          let rect = NSRect(x: max(0, content.bounds.width - 820), y: content.bounds.height - barHeight,
                            width: min(820, content.bounds.width), height: barHeight)
          try await ctx.captureMotion(w, "topbar-page-cut/\(name)", appearance: "light", frames: times, rect: rect, keep: { ms, _ in
            frames[ms] = sample()
            if ms == 50, !turned, let turnBack {
              turned = true
              turnBack()
            }
          }) { action() }
        } else {
          try await ctx.sampleMotion(w, frames: times, keep: { ms in
            frames[ms] = sample()
            if ms == 50, !turned, let turnBack {
              turned = true
              turnBack()
            }
          }) { action() }
        }
        await ctx.sleep(0.3)
        let after = sample()
        func range(_ r: ClosedRange<CGFloat>?) -> String { r.map { String(format: "%.1f…%.1f", $0.lowerBound, $0.upperBound) } ?? "-" }
        var lines = ["ms\tmain edge\tside edge\tmain row\tside row\textension title\t" + pinIDs.joined(separator: "\t") + "\tclusters"]
        for (ms, f) in frames.sorted(by: { $0.key < $1.key }) {
          let pins = pinIDs.map { f.pins[$0].map { String(format: "%.1f@%.2f", $0.x, $0.opacity) } ?? "-" }
          lines.append("\(ms)\t" + String(format: "%.1f", f.mainEdge) + "\t" + (f.sideEdge.map { String(format: "%.1f", $0) } ?? "-")
                       + "\t\(range(f.main))\(f.mainMasked ? " cut" : "")\t\(range(f.side))\(f.sideMasked ? " cut" : "")\t\(range(f.title))\t"
                       + pins.joined(separator: "\t") + "\t" + f.clusters.joined(separator: " | "))
        }
        let table = lines.joined(separator: "\n")
        ctx.log("\(name):\n\(table)")
        _ = ctx.attach(Data(table.utf8), name: "topbar-page-cut-\(name).tsv")

        let windowRight = content.bounds.width
        for (ms, f) in frames.sorted(by: { $0.key < $1.key }) {
          // The main row draws nothing past its card's right edge.
          if let main = f.main {
            ctx.expect(main.upperBound <= f.mainEdge + 1, "\(name): the main page's row stays in its card",
                       String(format: "%d ms: row to %.1f, card's edge %.1f", ms, main.upperBound, f.mainEdge))
            // A row already in the bar is cut at its card's edge; one arriving (the main page's, from the sidebar's address)
            // is laid out at its end at once, inside its card all the way.
            if f.mainMasked, f.sideEdge != nil, before?.main != nil {
              ctx.expect(abs(main.upperBound - f.mainEdge) <= 1, "\(name): the main page's row is cut at its card's edge",
                         String(format: "%d ms: cut at %.1f, card's edge %.1f", ms, main.upperBound, f.mainEdge))
            }
          }
          ctx.expect(!f.doubled, "\(name): no row draws two extensions clusters at once", "\(ms) ms")
          if turnBack != nil, ms > 50 {
            ctx.expect(f.stray == 0, "\(name): nothing of another workspace's extensions in sight", "\(ms) ms: \(f.stray)")
          }
          // An extension's side panel's title already there goes with its card the same way as it leaves. Coming in it's
          // made after the side card's moving layout (its side view is heard after split screen), so it shows at its place.
          if let title = f.title, before?.title != nil {
            let edge = f.sideEdge ?? windowRight
            ctx.expect(title.lowerBound >= edge - 1, "\(name): the extension's side panel title stays in its card",
                       String(format: "%d ms: title from %.1f, card's edge %.1f", ms, title.lowerBound, edge))
          }
          // The side row draws nothing left of its card's left edge, or anything at all with its card off screen.
          if let side = f.side {
            let edge = f.sideEdge ?? windowRight
            ctx.expect(side.lowerBound >= edge - 1, "\(name): the side page's row stays in its card",
                       String(format: "%d ms: row from %.1f, card's edge %.1f", ms, side.lowerBound, edge))
            if f.sideMasked, let sideEdge = f.sideEdge, side.lowerBound < windowRight {
              ctx.expect(abs(side.lowerBound - sideEdge) <= 1, "\(name): the side page's row is cut at its card's edge",
                         String(format: "%d ms: cut at %.1f, card's edge %.1f", ms, side.lowerBound, sideEdge))
            }
          }
        }
        guard let before, let after else { return }
        let frameList = frames.sorted(by: { $0.key < $1.key })
        switch pins {
        case .any, .holdStill: break
        case .rideWithLink:
          // On the main page's row both ways: beside its Copy link the whole way, never stopping on their own.
          for id in pinIDs {
            guard let b = before.pins[id], let lb = before.links[links[0]] else { continue }
            for (ms, f) in frameList {
              guard let now = f.pins[id], let l = f.links[links[0]] else { continue }
              ctx.expect(abs((now.x - l) - (b.x - lb)) <= 1.5, "\(name): \(id) rides beside Copy link",
                         String(format: "%d ms: offset %.1f, %.1f at rest", ms, now.x - l, b.x - lb))
            }
          }
          return
        case .crossfade, .crossfadeAtOnce:
          // To the other row, fading in there part way at some frame (no edge passes to wipe them), and each row's Copy
          // link that moves glides there on the layout spring: part way at the first frame, not at its end.
          let moved = pinIDs.filter { id in before.pins[id].flatMap { b in after.pins[id].map { abs($0.x - b.x) > 1 } } ?? false }
          ctx.expect(!moved.isEmpty, "\(name): the pinned icons change rows")
          for id in moved {
            let partWay = frameList.contains { _, f in f.pins[id].map { $0.opacity > 0.05 && $0.opacity < 0.95 } ?? false }
            ctx.expect(partWay, "\(name): \(id) fades into its new row rather than popping")
          }
          for id in links {
            guard let b = before.links[id], let a = after.links[id], abs(a - b) > 2, let first = frameList.first(where: { $0.key > 0 })?.value.links[id]
            else { continue }
            if pins == .crossfadeAtOnce {
              // Reduce Motion (design rule M7): at its new place from the first frame, no glide.
              ctx.expect(abs(first - a) <= 0.5, "\(name): \(id) is at its new place at once",
                         String(format: "%.1f → %.1f, %.1f at the first frame", b, a, first))
            } else {
              ctx.expect(abs(first - a) > 0.5 && abs(first - b) > 0.5, "\(name): \(id) glides rather than jumping",
                         String(format: "%.1f → %.1f, %.1f at the first frame", b, a, first))
            }
          }
          return
        }
        guard pins == .holdStill else { return }
        for id in pinIDs {
          guard let b = before.pins[id], let a = after.pins[id], b.opacity > 0.95, a.opacity > 0.95 else { continue }
          ctx.expect(abs(b.x - a.x) <= 1, "\(name): \(id) rests at the same place in either row", "\(b.x) → \(a.x)")
          for (ms, f) in frames.sorted(by: { $0.key < $1.key }) {
            let now = f.pins[id]
            ctx.expect(now.map { abs($0.x - b.x) <= 1 && $0.opacity > 0.95 } ?? false, "\(name): \(id) holds still",
                       now.map { String(format: "%d ms: at %.1f (rest %.1f), opacity %.2f", ms, $0.x, b.x, $0.opacity) } ?? "\(ms) ms: not drawn")
            // Whole on every frame: the gap between the cards passes over it (design rule M14), so each part of it is drawn
            // by the row handing it off or the one taking it, never by neither.
            let slot = b.x...(b.x + b.width)
            let covered = f.drawnIcons.compactMap { r -> ClosedRange<CGFloat>? in
              let lo = max(r.lowerBound, slot.lowerBound), hi = min(r.upperBound, slot.upperBound)
              return hi > lo ? lo...hi : nil
            }.sorted { $0.lowerBound < $1.lowerBound }
            var reach = slot.lowerBound
            var hole: CGFloat = 0
            for r in covered {
              if r.lowerBound > reach { hole += r.lowerBound - reach }
              reach = max(reach, r.upperBound)
            }
            hole += max(0, slot.upperBound - reach)
            ctx.expect(hole <= 1, "\(name): \(id) is whole as the gap passes over it",
                       String(format: "%d ms: %.1f pt of %.1f not drawn (cards' edges %.1f, %@)", ms, hole, b.width, f.mainEdge,
                              f.sideEdge.map { String(format: "%.1f", $0) } ?? "-"))
          }
        }
      }

      // A side page, opened once to make it, with the focus: the pinned extensions are its row's.
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      try await ctx.waitUntil("the side page shows", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: side.id.uuidString).map { !$0.state.isLoading && $0.state.url != nil } == true
      }
      workspace.liveState.focusedOn = .secondary
      // Wide enough that the side row holds as many pinned icons as the main row.
      panel.dragDivider(to: 640)
      panel.endDividerDrag()
      try await film("side-page-close") { app.toggleSplitScreen() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
      // Closing gives the main page the focus: the side page takes it back as it opens.
      try await film("side-page-open") {
        workspace.liveState.focusedOn = .secondary
        app.toggleSplitScreen()
      }
      try await ctx.waitUntil("the side page shows again", timeout: 3) { panel.showing }
      // Closed, and opened again 50 ms in, while the cards still move.
      try await film("side-page-close-reopen", turnBack: {
        workspace.liveState.focusedOn = .secondary
        app.toggleSplitScreen()
      }) { app.toggleSplitScreen() }
      try await ctx.waitUntil("the side page shows again", timeout: 3) { panel.showing }

      // A click from one page to the other: no card moves, the pinned icons go to the focused page's row.
      try await film("focus-to-main", pins: .crossfade) { workspace.liveState.focusedOn = .primary }
      try await film("focus-to-side", pins: .crossfade) { workspace.liveState.focusedOn = .secondary }
      // With Reduce Motion: both rows' own buttons at their new places at once, the pinned icons still crossfading.
      Motion.reduceMotionOverride = true
      try await film("focus-to-main-reduce-motion", pins: .crossfadeAtOnce) { workspace.liveState.focusedOn = .primary }
      try await film("focus-to-side-reduce-motion", pins: .crossfadeAtOnce) { workspace.liveState.focusedOn = .secondary }
      Motion.reduceMotionOverride = nil

      // The main row's extensions rest hidden while the side page has the focus, kept to come back rather than made
      // again. What it shows when the focus comes back is the extensions as they are then: a pin taken away while it
      // rested stays away, and after another workspace (one with a side page of its own, focused, and other pins) comes
      // to the front meanwhile, they're that workspace's.
      await ctx.sleep(0.25)
      @MainActor func mainRow() throws -> TitlePill {
        try ctx.unwrap(views(TitlePill.self, in: content).first { !$0.side && !$0.inSidebar }, "the main page's row")
      }
      @MainActor func shownCluster(_ row: TitlePill) -> ExtensionPillCluster? {
        views(ExtensionPillCluster.self, in: row).first { !$0.isHidden && ($0.layer?.opacity ?? 0) > 0.5 }
      }
      let resting = try ctx.unwrap(views(ExtensionPillCluster.self, in: try mainRow()).first, "the main row's resting extensions")
      ctx.expect(resting.isHidden, "the main row's extensions rest hidden while the side page has the focus")
      @MainActor func pinned(_ ws: String, _ info: ExtensionInfo) -> Bool {
        E2EViewFrames.frame("extension.pinned.\(ws).\(info.id)", in: w) != nil
      }
      let dropped = made[1]
      model.setPinned(dropped.id, in: workspace.id, pinned: false)
      workspace.liveState.focusedOn = .primary
      try await ctx.waitUntil("the main row shows its extensions again", timeout: 4) { (try? mainRow()).flatMap(shownCluster) != nil }
      await ctx.sleep(0.25)
      ctx.expect(shownCluster(try mainRow()) === resting, "the main row's rested extensions come back, not made again")
      ctx.expect(!pinned(ids.ws, dropped), "a pin taken away while the row rested doesn't show")
      ctx.expect(made.filter { $0.id != dropped.id }.contains { pinned(ids.ws, $0) }, "the row shows the pins it has now")
      model.setPinned(dropped.id, in: workspace.id, pinned: true)
      workspace.liveState.focusedOn = .secondary
      await ctx.sleep(0.25)
      let away = try await ctx.workspace(d, "Page cut away", tree: [("main", [])], urls: [try ctx.fixture("/nav/b.html")])
      let awayWS = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == away.ws }, "away workspace")
      let awayPin = made[2]
      model.setPinned(awayPin.id, in: awayWS.id, pinned: true)
      ctx.onCleanup { model.setPinned(awayPin.id, in: awayWS.id, pinned: false) }
      await d.e2eSelectWorkspace(id: away.ws)
      _ = try await ctx.readyBrowser(d, w, try ctx.unwrap(away["main"], "away main page"))
      let awaySide = try ctx.unwrap(app.actions.createTab(in: awayWS, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                          displayInSideView: true), "away side page")
      awayWS.liveState.focusedOn = .secondary
      try await ctx.waitUntil("the away side page shows, focused", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: awaySide.id.uuidString).map { !$0.state.isLoading && $0.state.url != nil } == true
      }
      await ctx.sleep(0.25)
      awayWS.liveState.focusedOn = .primary
      try await ctx.waitUntil("the away main row shows its extensions", timeout: 4) { (try? mainRow()).flatMap(shownCluster) != nil }
      await ctx.sleep(0.25)
      ctx.expect(pinned(away.ws, awayPin), "after another workspace came to the front, the row shows its pin")
      ctx.expect(!made.contains { pinned(ids.ws, $0) }, "and none of the first workspace's")
      await d.e2eSelectWorkspace(id: ids.ws)
      try await ctx.waitUntil("back on the first workspace", timeout: 4) { app.currentWorkspace === workspace }
      try await ctx.waitUntil("its side page shows", timeout: 4) { panel.showing }

      // Another page for the main pane while it has the focus: no focus move, so its row changes at once, nothing in it
      // gliding from the last page's layout.
      workspace.liveState.focusedOn = .primary
      await ctx.sleep(0.25)
      let mainPill = try ctx.unwrap(views(TitlePill.self, in: content).first { !$0.side && !$0.inSidebar }, "the main page's row")
      @MainActor func gliding(_ layer: CALayer) -> Bool {
        (layer.animationKeys() ?? []).contains { $0.hasPrefix("dew.position") || $0.hasPrefix("dew.bounds") }
          || (layer.sublayers ?? []).contains { gliding($0) }
      }
      let next = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/hindsight/article.html"), switchToTab: true),
                                "another main page")
      try await ctx.waitUntil("the main page's row shows the new page", timeout: 4) { mainPill.tab === next }
      var glided = false
      for _ in 0..<30 {
        if let layer = mainPill.layer, gliding(layer) { glided = true }
        await ctx.sleep(0.01)
      }
      ctx.expect(!glided, "another page in the focused main pane changes its row at once, nothing gliding")
      try ctx.require(panel.showing && workspace.liveState.focusedOn == .primary, "still split, the main page focused")

      // The main page keeping the focus: the pinned icons stay in its row, riding its edge with Copy link.
      workspace.liveState.focusedOn = .primary
      try await film("main-focused-close", pins: .rideWithLink) { app.toggleSplitScreen() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
      try await film("main-focused-open", pins: .rideWithLink) { app.toggleSplitScreen() }
      try await ctx.waitUntil("the side page shows again", timeout: 3) { panel.showing }
      workspace.liveState.focusedOn = .secondary

      // A side page narrow enough that its row fits fewer: the pinned icons wipe from one arrangement to the other, and
      // still each row draws only in its card.
      @MainActor func pinsShown() -> Int { pinIDs.dropLast().filter { (sample()?.pins[$0]?.opacity ?? 0) > 0.95 }.count }
      @MainActor func flushNarrowLayout() {
        for _ in 0..<3 {
          RunLoop.main.run(until: Date())
          w.contentView?.layoutSubtreeIfNeeded()
          w.layoutIfNeeded()
          CATransaction.flush()
          if w.contentView?.needsLayout != true { break }
        }
      }
      var narrow: CGFloat?
      for width in stride(from: RightPanelState.minWidth + 20, through: 520, by: 20) {
        panel.dragDivider(to: width)
        panel.endDividerDrag()
        flushNarrowLayout()
        if pinsShown() < 3, sample()?.pins[pinIDs.last!] != nil {
          narrow = width
          break
        }
      }
      try ctx.require(narrow != nil, "a side page width whose row fits fewer pinned icons")
      try await film("narrow-side-page-close", pins: .any) { app.toggleSplitScreen() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
      try await film("narrow-side-page-open", pins: .any) {
        workspace.liveState.focusedOn = .secondary
        app.toggleSplitScreen()
      }
      try await ctx.waitUntil("the side page shows again", timeout: 3) { panel.showing }
      panel.dragDivider(to: 640)
      panel.endDividerDrag()

      // Another workspace, with a side page of its own, 50 ms into an open: what was handed off goes with the switch, so
      // no row shows the first workspace's icons over the second's.
      let other = try await ctx.workspace(d, "Page cut other", tree: [("main", [])], urls: [try ctx.fixture("/nav/b.html")])
      let otherWS = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == other.ws }, "other workspace")
      for info in made { model.setPinned(info.id, in: otherWS.id, pinned: true) }
      ctx.onCleanup { for info in made { model.setPinned(info.id, in: otherWS.id, pinned: false) } }
      await d.e2eSelectWorkspace(id: other.ws)
      _ = try await ctx.readyBrowser(d, w, try ctx.unwrap(other["main"], "other main page"))
      let otherSide = try ctx.unwrap(app.actions.createTab(in: otherWS, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                           displayInSideView: true), "other side page")
      try await ctx.waitUntil("the other side page shows", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: otherSide.id.uuidString).map { !$0.state.isLoading && $0.state.url != nil } == true
      }
      otherWS.liveState.focusedOn = .secondary
      await d.e2eSelectWorkspace(id: ids.ws)
      try await ctx.waitUntil("back on the first workspace", timeout: 4) { app.currentWorkspace === workspace }
      if panel.isShowingOrOpening { app.toggleSplitScreen() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
      workspace.liveState.focusedOn = .secondary
      try await film("workspace-switch-during-open", pins: .any, turnBack: { app.actions.goToWorkspace(otherWS) }) {
        app.toggleSplitScreen()
      }
      await d.e2eSelectWorkspace(id: ids.ws)
      try await ctx.waitUntil("back on the first workspace", timeout: 4) { app.currentWorkspace === workspace }

      // The address in the sidebar: opening a side page brings the main page's row into the top bar (the sidebar's
      // address then shows the focused page's), and each row still draws only in its card.
      app.setBoolPreference(.addressBarInSidebar, true)
      if panel.isShowingOrOpening { app.toggleSplitScreen() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
      await ctx.sleep(0.6)
      try await film("address-in-sidebar-open", pins: .any) {
        workspace.liveState.focusedOn = .secondary
        app.toggleSplitScreen()
      }
      try await ctx.waitUntil("the side page shows again", timeout: 3) { panel.showing }
      try await film("address-in-sidebar-close", pins: .any) { app.toggleSplitScreen() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }

      // With the sidebar on the right too, split screen open: closing the sidebar (the top bar's segment hides with it)
      // moves the main card's edge, but the side card stays, so the side row isn't wiped away; it's there when the
      // sidebar comes back.
      app.sidebarPlacement = .right
      workspace.liveState.focusedOn = .secondary
      app.toggleSplitScreen()
      try await ctx.waitUntil("the side page shows again", timeout: 3) { panel.showing }
      await ctx.sleep(0.6)
      @MainActor func toggleSidebar() {
        if !app.toggleSidebarFocusIfNeeded() { withAppAnimation(.fastSnap) { app.layout.toggleLeftPanel(focusMode: app.focus.focusMode) } }
      }
      try await film("sidebar-right-closed-in-split", pins: .any) { toggleSidebar() }
      toggleSidebar()
      try await ctx.waitUntil("the side page's row is back with the sidebar", timeout: 4) {
        E2EViewFrames.frame("topbar.side.titleArea", in: w) != nil
      }
      app.toggleSplitScreen()
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
      app.sidebarPlacement = .left
      app.setBoolPreference(.addressBarInSidebar, false)
      app.setLeftPanel(showing: true, floating: false)
      await ctx.sleep(0.6)

      // An extension's side panel instead of a page: its title over the side card is wiped by the card's edge as it slides
      // out (it leaves the bar's rows as split screen ends, before the move). Coming in, it shows at its place.
      try await film("extension-side-panel-open", pins: .any) { panel.showExtensionSidePanel("e2e-side-panel") }
      try await ctx.waitUntil("the extension's side panel title shows", timeout: 3) {
        E2EViewFrames.frame("extension.sidePanel.title", in: w) != nil
      }
      try await film("extension-side-panel-close", pins: .any) { panel.hideExtensionSidePanel() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }

      // Back to the first workspace's side page, open and focused, for the narrowest case.
      workspace.liveState.focusedOn = .secondary
      app.toggleSplitScreen()
      try await ctx.waitUntil("the side page shows again", timeout: 3) { panel.showing }

      // The narrowest side page: no room for the puzzle in its row, so the extensions are its "…"'s Extensions row, and no
      // puzzle shows anywhere else in the bar. The top bar's buttons after it keep the side page's, and fold the rest into
      // the same "…": one "…" in the row. That row opens the puzzle's list.
      panel.dragDivider(to: RightPanelState.minWidth)
      panel.endDividerDrag()
      try await ctx.waitUntil("the side row folds the extensions into its \"…\"", timeout: 4) {
        pinIDs.allSatisfy { E2EViewFrames.frame($0, in: w) == nil } && E2EViewFrames.frame("topbar.side.overflow.titleBar", in: w) != nil
      }
      await ctx.sleep(0.6)
      ctx.capture(w, "narrowest-side-page")
      ctx.expect(E2EViewFrames.frame("topbar.overflow.topBar", in: w) == nil,
                 "the top bar's buttons draw no \"…\" of their own beside the side row's")
      let dotsFrame = try ctx.unwrap(E2EViewFrames.frame("topbar.side.overflow.titleBar", in: w), "the side row's \"…\"")
      let split = try ctx.unwrap(E2EViewFrames.frame("topbar.splitScreen", in: w), "the side page's button, kept at the narrowest")
      ctx.expect(dotsFrame.maxX < split.minX, "the one \"…\", then the side page's button",
                 "… \(NSStringFromRect(dotsFrame)), side page \(NSStringFromRect(split))")
      let focusInRow = E2EViewFrames.frame("topbar.focusMode", in: w) != nil
      // An extension opened from that row hangs its popup from the "…" that was clicked (`ExtensionsSystem.popupAnchor`),
      // not from where the puzzle or a pinned icon last showed before the row folded.
      let system = try ctx.unwrap(app.extensions, "extensions")
      let dotsView = try ctx.unwrap(UIAnchors.tagged("topbar.side.overflow.titleBar", in: w)?.0, "the side row's \"…\" view")
      let dotsRect = dotsView.convert(dotsView.bounds, to: nil)
      let dotsInWindow = CGRect(x: dotsRect.minX, y: content.bounds.height - dotsRect.maxY, width: dotsRect.width, height: dotsRect.height)
      try await ctx.waitUntil("popups hang from the folded row's \"…\"", timeout: 3) {
        system.puzzleFrame.map { abs($0.midX - dotsInWindow.midX) <= 1 && abs($0.midY - dotsInWindow.midY) <= 1 } == true
      }
      for info in made { ctx.expect(system.iconFrames[info.id] == nil, "no folded pinned icon is where popups hang from", info.name) }
      @MainActor func shownWindow(_ id: String) -> NSWindow? {
        NSApp.windows.first { $0.isVisible && E2EViewFrames.frame(id, in: $0) != nil }
      }
      @MainActor func openDots() async throws -> NSWindow {
        let dots = try ctx.unwrap(E2EViewFrames.frame("topbar.side.overflow.titleBar", in: w), "the side row's \"…\"")
        await E2EInput.click(at: NSPoint(x: dots.midX, y: dots.midY), in: w)
        try await ctx.waitUntil("the \"…\" opens", timeout: 4) { shownWindow("buttonOverflow.editButtons") != nil }
        return try ctx.unwrap(shownWindow("buttonOverflow.editButtons"), "the \"…\" menu")
      }
      let rowID = "buttonOverflow.\(side.id.uuidString):extensions"
      let menu = try await openDots()
      ctx.capture(menu, "narrowest-side-page-menu")
      // Focus folded into it at the narrowest (listed after the row's own), or still in the row.
      let focusListed = E2EViewFrames.frame("buttonOverflow.focusMode", in: menu) != nil
      ctx.expect(focusListed != focusInRow, "Focus is in the row or in its \"…\"", "in the row: \(focusInRow)")
      let row = try ctx.unwrap(E2EViewFrames.frame(rowID, in: menu), "the Extensions row")
      await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: menu)
      try await ctx.waitUntil("Extensions opens the puzzle's list", timeout: 4) { shownWindow("extension.overflow.list") != nil }
      if let list = shownWindow("extension.overflow.list") { ctx.capture(list, "narrowest-side-page-extensions") }
      // One opened from that list hangs its popup under the "…" that opened it, arrow and all, as it would under the puzzle.
      let opened = made[1]
      let tileID = "workspaceSettings.extension.\(opened.id)"
      let tileWindow = try ctx.unwrap(shownWindow(tileID), "\(opened.name)'s tile in the list")
      let tile = try ctx.unwrap(E2EViewFrames.frame(tileID, in: tileWindow), "\(opened.name)'s tile")
      await E2EInput.click(at: NSPoint(x: tile.minX + 24, y: tile.minY + 16), in: tileWindow)
      let dotsShown = try ctx.unwrap(E2EViewFrames.frame("topbar.side.overflow.titleBar", in: w), "the side row's \"…\"")
      let hangs = await ctx.poll(timeout: 10) {
        guard system.popup?.extensionID == opened.id, let card = E2EViewFrames.frame("extension.popover", in: w) else { return false }
        return card.maxY <= dotsShown.minY + 1 && dotsShown.minY - card.maxY < 24 && card.minX <= dotsShown.midX && dotsShown.midX <= card.maxX
      }
      if system.popup?.extensionID == opened.id { try? await self.taggedAtRest(ctx, "extension.popover", "the popup settled", in: w) }
      ctx.capture(w, "narrowest-side-page-popup")
      ctx.expect(hangs, "\(opened.name)'s popup hangs from the side row's \"…\"",
                 "popup \(E2EViewFrames.frame("extension.popover", in: w).map(NSStringFromRect) ?? "none"), … \(NSStringFromRect(dotsShown))")
      system.closePopup()
      try await ctx.waitUntil("the popup closes", timeout: 3) { system.popup == nil }
      if shownWindow("extension.overflow.list") != nil { await E2EInput.press(.escape, in: w) }
      try await ctx.waitUntil("the list closes", timeout: 3) { shownWindow("extension.overflow.list") == nil }

      // Wide again, the extensions unfold: popups hang from the side row's puzzle again, not from the "…" that stood for it.
      // Narrowed once more, the "…" takes it back. The puzzle sliding out under the edge, and then hidden, keeps nothing.
      @MainActor func frameInWindow(_ id: String) -> CGRect? {
        guard let view = UIAnchors.tagged(id, in: w)?.0, view.window != nil, !view.isHiddenOrHasHiddenAncestor else { return nil }
        let r = view.convert(view.bounds, to: nil)
        return CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
      }
      @MainActor func popupsHang(from frame: CGRect?) -> Bool {
        guard let frame, let anchor = system.puzzleFrame else { return false }
        return abs(anchor.midX - frame.midX) <= 1 && abs(anchor.midY - frame.midY) <= 1
      }
      panel.dragDivider(to: 640)
      panel.endDividerDrag()
      try await ctx.waitUntil("unfolded, popups hang from the side row's puzzle again", timeout: 4) {
        popupsHang(from: frameInWindow("extension.overflow.\(ids.ws)")) && made.contains { system.iconFrames[$0.id] != nil }
      }
      panel.dragDivider(to: RightPanelState.minWidth)
      panel.endDividerDrag()
      try await ctx.waitUntil("folded again, popups hang from the side row's \"…\" again", timeout: 4) {
        popupsHang(from: frameInWindow("topbar.side.overflow.titleBar"))
      }

      // Turned back on its way in: widened while the extensions still slide under the edge, they come back out and report
      // again, the puzzle as where popups hang from and each pinned icon that shows as its own.
      let puzzleID = "extension.overflow.\(ids.ws)"
      @MainActor func shownIconsReport() -> Bool {
        let shown = made.filter { E2EViewFrames.frame("extension.pinned.\(ids.ws).\($0.id)", in: w) != nil }
        return !shown.isEmpty && shown.allSatisfy { system.iconFrames[$0.id] != nil }
      }
      panel.dragDivider(to: 640)
      panel.endDividerDrag()
      try await ctx.waitUntil("unfolded, the puzzle and the icons that show report", timeout: 4) {
        popupsHang(from: frameInWindow(puzzleID)) && shownIconsReport()
      }
      panel.dragDivider(to: RightPanelState.minWidth)
      panel.endDividerDrag()
      // (Read from the view tree: past the window's edge on its way, the cluster's tag isn't on screen.)
      @MainActor func clusterLeaving(in view: NSView) -> Bool {
        (view as? ExtensionPillCluster)?.inert == true || view.subviews.contains { clusterLeaving(in: $0) }
      }
      try await ctx.waitUntil("the extensions start sliding under the edge", timeout: 2) {
        w.contentView.map(clusterLeaving) == true
      }
      panel.dragDivider(to: 640)
      panel.endDividerDrag()
      try await ctx.waitUntil("turned back, the puzzle and the icons that show report again", timeout: 4) {
        popupsHang(from: frameInWindow(puzzleID)) && shownIconsReport()
      }
      panel.dragDivider(to: RightPanelState.minWidth)
      panel.endDividerDrag()
      try await ctx.waitUntil("folded once more, popups hang from the side row's \"…\"", timeout: 4) {
        popupsHang(from: frameInWindow("topbar.side.overflow.titleBar"))
      }

      // A right sidebar docked meanwhile takes the top bar's buttons into its header: the side row's "…" no longer lists
      // the ones it held for them.
      try ctx.require(focusListed, "Focus folded into the side row's \"…\" at the narrowest side page")
      let sidePill = try ctx.unwrap(E2EViewFrames.tagged("topbar.side.titleBar", in: w)?.view.superview as? TitlePill, "the side row")
      app.sidebarPlacement = .right
      app.setLeftPanel(showing: true, floating: false)
      try await ctx.waitUntil("the right sidebar docks with the top bar's buttons in its header", timeout: 4) {
        app.layout.sidebarVisible && E2EViewFrames.frame("topbar.focusMode", in: w) != nil
      }
      await ctx.sleep(0.6)
      ctx.capture(w, "narrowest-side-page-right-sidebar-docked")
      ctx.expect(sidePill.barFolded.isEmpty, "the side row holds none of the top bar's buttons once they're in the sidebar",
                 "\(sidePill.barFolded.map(\.token))")
      if E2EViewFrames.frame("topbar.side.overflow.titleBar", in: w) != nil {
        let docked = try await openDots()
        ctx.expect(E2EViewFrames.frame("buttonOverflow.focusMode", in: docked) == nil,
                   "the side row's \"…\" no longer lists Focus once the sidebar shows it")
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("the \"…\" closes", timeout: 3) { shownWindow("buttonOverflow.editButtons") == nil }
      }

      // One page, no split screen, in a narrowing window: the right-hand buttons fold into the page's row's "…" (listed
      // after its own) and draw no "…" of their own; a docked right sidebar taking them into its header takes them out.
      if panel.isShowingOrOpening { app.toggleSplitScreen() }
      try await ctx.waitUntil("split screen ends", timeout: 3) { !panel.isShowingOrOpening }
      app.sidebarPlacement = .left
      app.setLeftPanel(showing: true, floating: false)
      workspace.liveState.focusedOn = .primary
      let savedFrame = w.frame
      ctx.onCleanup { w.setFrame(savedFrame, display: true) }
      @MainActor func pill(_ id: String) -> TitlePill? {
        let view = E2EViewFrames.tagged(id, in: w)?.view
        return (view as? TitlePill) ?? (view?.superview as? TitlePill)
      }
      @MainActor func bar() -> ButtonCluster? { E2EViewFrames.tagged("topbar.buttons", in: w)?.view.superview as? ButtonCluster }
      @MainActor func flushOnePageLayout() {
        for _ in 0..<3 {
          RunLoop.main.run(until: Date())
          w.contentView?.layoutSubtreeIfNeeded()
          w.layoutIfNeeded()
          CATransaction.flush()
          if w.contentView?.needsLayout != true { break }
        }
      }
      var onePageWidth = min(savedFrame.width, 900)
      while onePageWidth >= 420, bar()?.folded.isEmpty != false {
        w.setFrame(NSRect(x: savedFrame.minX, y: savedFrame.minY, width: onePageWidth, height: savedFrame.height), display: true)
        flushOnePageLayout()
        onePageWidth -= 10
      }
      let folded = try ctx.unwrap(bar()?.folded, "the right-hand buttons")
      try ctx.require(!folded.isEmpty, "a window narrow enough for the right-hand buttons to fold", "down to \(Int(onePageWidth)) pt")
      ctx.log("one page at \(Int(w.frame.width)) pt: the right-hand buttons fold \(folded.map(\.token))")
      await ctx.sleep(0.6)
      ctx.capture(w, "one-page-narrow-window")
      ctx.expect(E2EViewFrames.frame("topbar.overflow.topBar", in: w) == nil,
                 "one page: the right-hand buttons draw no \"…\" of their own beside the page's row's")
      let pageRow = try ctx.unwrap(pill("topbar.titleBar"), "the page's row")
      ctx.expectEqual(pageRow.barFolded, folded, "one page: the page's row's \"…\" holds the right-hand buttons that folded")
      if let rowDots = E2EViewFrames.frame("topbar.overflow.titleBar", in: w) {
        await E2EInput.click(at: NSPoint(x: rowDots.midX, y: rowDots.midY), in: w)
        try await ctx.waitUntil("the row's \"…\" opens", timeout: 4) { shownWindow("buttonOverflow.editButtons") != nil }
        let list = try ctx.unwrap(shownWindow("buttonOverflow.editButtons"), "the row's \"…\" menu")
        ctx.capture(list, "one-page-narrow-window-menu")
        for item in folded {
          ctx.expect(E2EViewFrames.frame("buttonOverflow.\(item.token)", in: list) != nil, "one page: the row's \"…\" lists \(item.token)")
        }
        await E2EInput.press(.escape, in: w)
        try await ctx.waitUntil("the \"…\" closes", timeout: 3) { shownWindow("buttonOverflow.editButtons") == nil }
      } else {
        ctx.expect(false, "one page: the page's row shows a \"…\" for the right-hand buttons")
      }
      app.sidebarPlacement = .right
      app.setLeftPanel(showing: true, floating: false)
      try await ctx.waitUntil("the right sidebar docks with the right-hand buttons in its header", timeout: 4) {
        app.layout.sidebarVisible && E2EViewFrames.frame("topbar.focusMode", in: w) != nil
      }
      await ctx.sleep(0.6)
      ctx.expect(pageRow.barFolded.isEmpty, "one page: the row holds none of the buttons once they're in the sidebar",
                 "\(pageRow.barFolded.map(\.token))")
    }
  }
}
