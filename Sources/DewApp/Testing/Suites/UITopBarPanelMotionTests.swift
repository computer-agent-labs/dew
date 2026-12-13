#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import QuartzCore

/// The top bar's right-hand buttons while the right panel slides in and out: each one goes with the surface it rests on.
/// Read frame by frame under the window's held animation clock (`captureMotion`), where each button is shown (its
/// layers' presentation, and the still a leaving one fades as), between its two rests (panel shut, panel open):
/// - one whose rest doesn't change (Focus and the panel toggle at the window's edge) doesn't move;
/// - one that rests on the page's row both ways but somewhere else (Copy link, a pinned extension, the puzzle, with the
///   page's edge) keeps its place beside Copy link the whole way, never stopping anywhere on its own;
/// - one handed between the two pages' pills (the extensions, as a side page opens or closes) where it rests at the same
///   place shows there the whole way; somewhere else, it crossfades;
/// - one shown at only one rest fades in or out with the slide, never there or gone in a single frame.
/// The frames go to `artifacts/topbar-panel-motion/<case>-<open|close>/`, the right end of the bar.
/// Where a button is shown: its left edge (window points) and its opacity as drawn (its layers' and its ancestors'), or
/// the still it fades out as where it was.
private struct Shown {
  var x: CGFloat
  var opacity: Double
  /// Its width (a still's: it may hold several buttons).
  var width: CGFloat = 0
  /// A still whose image draws nothing (taken of a copy held clear): it covers nothing, whatever its opacity.
  var blank = false
  /// The page pill that draws it (the main page's or the side page's), nil for the bar's own.
  var pill: ObjectIdentifier? = nil
}

extension UISuites {
  func addTopBarPanelMotionTests(_ s: E2ESuite) {
    s.test("topbar panel motion: opening and closing the right panel, each top-bar button follows the surface it rests on",
           timeout: 240, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.extensions, "extensions")
      let model = system.model
      let panel = app.rightPanel
      let savedLayout = app.preferences.buttonLayout
      let savedPlacement = app.sidebarPlacement
      let savedInSidebar = app.preferences.addressBarInSidebar
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      ctx.onCleanup {
        if panel.isShowingOrOpening { panel.showing = false }
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
        app.preferences.buttonLayout = savedLayout
        app.sidebarPlacement = savedPlacement
        app.setBoolPreference(.addressBarInSidebar, savedInSidebar)
      }
      app.preferences.buttonLayout = .standard
      app.sidebarPlacement = .left
      app.setBoolPreference(.addressBarInSidebar, false)
      app.setLeftPanel(showing: true, floating: false)
      let ids = try await ctx.workspace(d, "Panel motion", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      _ = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["main"], "main page"))
      let pin = try await ctx.probeExtension()
      // More pinned ones for the narrow side page (case 7): pinned after the probe, so the probe stays nearest the
      // puzzle and folds last.
      let more = [try await Self.madeExtension(ctx, name: "Reading List", symbol: "bookmark.fill", color: .systemOrange),
                  try await Self.madeExtension(ctx, name: "Night Owl", symbol: "moon.fill", color: .systemPurple),
                  try await Self.madeExtension(ctx, name: "Clip Notes", symbol: "paperclip", color: .systemGreen)]
      for info in [pin] + more {
        try await ctx.waitUntil("Dew lists \(info.name)", timeout: 10) { model.installed.contains { $0.id == info.id } }
        model.setPinned(info.id, in: workspace.id, pinned: false)
      }
      model.setPinned(pin.id, in: workspace.id, pinned: true)
      ctx.onCleanup { for info in [pin] + more { model.setPinned(info.id, in: workspace.id, pinned: false) } }
      if panel.isShowingOrOpening { panel.showing = false }
      panel.sideViewType = .home
      let content = try ctx.unwrap(w.contentView, "content view")
      // The pointer off the bar: no hover plates, no tooltips.
      await E2EInput.hover(to: NSPoint(x: content.bounds.midX, y: content.bounds.midY), in: w)

      let link = "topbar.button.link"
      let puzzle = "extension.overflow.\(ids.ws)"
      let pinnedIDs = ([pin] + more).map { "extension.pinned.\(ids.ws).\($0.id)" }
      // The right-hand cluster's: Focus, Downloads (when there are any), Ask Dew, the panel's toggle.
      let buttons = [link] + pinnedIDs + [puzzle, "topbar.focusMode", "topbar.downloads", "topbar.dewAgent", "topbar.splitScreen"]

      @MainActor func shown(_ id: String) -> Shown? {
        guard let rootLayer = content.layer else { return nil }
        let root = rootLayer.presentation() ?? rootLayer
        if let (view, _) = UIAnchors.tagged(id, in: w, pastLeftEdge: true), var layer = view.layer {
          let p = layer.presentation() ?? layer
          let rect = p.convert(p.bounds, to: root)
          var opacity = Double(p.opacity)
          while let parent = layer.superlayer, parent !== rootLayer {
            opacity *= Double((parent.presentation() ?? parent).opacity)
            layer = parent
          }
          var pill: ObjectIdentifier?
          var ancestor: NSView? = view
          while let a = ancestor, pill == nil {
            if a is TitlePill { pill = ObjectIdentifier(a) }
            ancestor = a.superview
          }
          return Shown(x: rect.minX, opacity: opacity, pill: pill)
        }
        return nil
      }
      /// Whether a still's image is clear in every pixel (or it has none).
      func drawsNothing(_ layer: CALayer) -> Bool {
        guard let contents = layer.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return true }
        let image = contents as! CGImage  // swiftlint:disable:this force_cast
        let w = max(1, image.width / 4), h = max(1, image.height / 4)
        var alpha = [UInt8](repeating: 0, count: w * h)
        let drawn = alpha.withUnsafeMutableBytes { raw -> Bool in
          guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
          c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
          return true
        }
        return drawn && !alpha.contains { $0 > 8 }
      }
      /// `LayerMotion`'s fading stills in the bar (a view leaving as it was), their left edges and opacity.
      @MainActor func fadingStills() -> [Shown] {
        guard let rootLayer = content.layer else { return [] }
        let root = rootLayer.presentation() ?? rootLayer
        var out: [Shown] = []
        func walk(_ layer: CALayer) {
          if layer.name == "dew.fading" {
            let p = layer.presentation() ?? layer
            let r = p.convert(p.bounds, to: root)
            if r.height < 60 { out.append(Shown(x: r.minX, opacity: Double(p.opacity), width: r.width, blank: drawsNothing(layer))) }
          }
          layer.sublayers?.forEach(walk)
        }
        walk(rootLayer)
        return out
      }

      /// One open or close, filmed: each button's place at every frame, from the rest before to the rest after.
      /// `turnBack`: done 50 ms in, while the move is under way (the same toggle again, say).
      @MainActor func film(_ name: String, turnBack: (() -> Void)? = nil, _ action: () -> Void) async throws -> [Int: [String: Shown]] {
        var turned = false
        await ctx.sleep(0.6)
        var samples: [Int: [String: Shown]] = [-1: Dictionary(uniqueKeysWithValues: buttons.compactMap { id in shown(id).map { (id, $0) } })]
        var stills: [Int: [Shown]] = [:]
        let barHeight = Metrics.topBarHeight + ShellGeometry.margin + 8
        let rect = NSRect(x: max(0, content.bounds.width - 820), y: content.bounds.height - barHeight,
                          width: min(820, content.bounds.width), height: barHeight)
        try await ctx.captureMotion(w, "topbar-panel-motion/\(name)", appearance: "light",
                                    frames: E2EMotionFrames.every(25, through: 450), rect: rect,
                                    keep: { ms, _ in
          samples[ms] = Dictionary(uniqueKeysWithValues: buttons.compactMap { id in shown(id).map { (id, $0) } })
          stills[ms] = fadingStills()
          if ms == 50, !turned, let turnBack {
            turned = true
            turnBack()
          }
        }) { action() }
        await ctx.sleep(0.8)
        samples[Int.max] = Dictionary(uniqueKeysWithValues: buttons.compactMap { id in shown(id).map { (id, $0) } })
        var lines = ["ms\t" + buttons.joined(separator: "\t") + "\tfading stills"]
        for ms in samples.keys.sorted() {
          let row = samples[ms] ?? [:]
          let cells = buttons.map { id in row[id].map { String(format: "%.1f@%.2f", $0.x, $0.opacity) } ?? "-" }
          let fading = (stills[ms] ?? []).map { String(format: "%.1f+%.0f@%.2f%@", $0.x, $0.width, $0.opacity, $0.blank ? " blank" : "") }
            .joined(separator: " ")
          lines.append("\(ms == -1 ? "before" : ms == Int.max ? "after" : String(ms))\t" + cells.joined(separator: "\t") + "\t" + fading)
        }
        let table = lines.joined(separator: "\n")
        ctx.log("\(name):\n\(table)")
        _ = ctx.attach(Data(table.utf8), name: "topbar-panel-motion-\(name).tsv")
        check(name, samples, stills)
        return samples
      }

      /// The three rules, from the rests before and after (shown at full opacity: a covered one counts as absent).
      @MainActor func check(_ name: String, _ samples: [Int: [String: Shown]], _ stills: [Int: [Shown]]) {
        let frames = samples.keys.filter { $0 >= 0 && $0 != Int.max }.sorted()
        func rest(_ key: Int, _ id: String) -> Shown? { samples[key]?[id].flatMap { $0.opacity > 0.95 ? $0 : nil } }
        /// How fully it shows at `x` at `ms`: itself there, or a still over its whole plate (the bar's still holds the
        /// pinned icons and the puzzle together).
        func coverage(_ id: String, at x: CGFloat, _ ms: Int) -> (own: Double, still: Double) {
          let own = samples[ms]?[id].flatMap { abs($0.x - x) <= 1 ? $0.opacity : nil } ?? 0
          let still = (stills[ms] ?? []).filter { !$0.blank && $0.x - 2 <= x && x + Metrics.topBarButtonMaxWidth <= $0.x + $0.width + 2 }
            .map(\.opacity).max() ?? 0
          return (own, still)
        }
        // The set of pinned icons shown changes between the rests (a narrow side page fits fewer): the extensions may
        // crossfade from one pill's to the other's, but never leave a frame with none of them.
        let pinsShown = { (key: Int) in pinnedIDs.filter { rest(key, $0) != nil }.count }
        let setChanges = pinsShown(-1) != pinsShown(Int.max)
        ctx.log("\(name): \(pinsShown(-1)) pinned icons shown before, \(pinsShown(Int.max)) after")
        for id in buttons where id != link {
          let before = rest(-1, id), after = rest(Int.max, id)
          let linkBefore = rest(-1, link), linkAfter = rest(Int.max, link)
          let isExtension = id == puzzle || pinnedIDs.contains(id)
          switch (before, after) {
          case let (b?, a?) where abs(b.x - a.x) <= 1 && setChanges && isExtension:
            for ms in frames {
              let c = coverage(id, at: b.x, ms)
              ctx.expect(max(c.own, c.still) > 0.3, "\(name): \(id) never gone as the pinned icons change",
                         String(format: "%d ms: own %.2f, still %.2f at %.1f", ms, c.own, c.still, b.x))
            }
          case let (b?, a?) where abs(b.x - a.x) <= 1:
            // Rests at the same place (in the same pill, or handed between the pages' pills): it shows there the whole
            // way, as itself or as the still the bar holds over it, never moving or blinking.
            for ms in frames {
              let c = coverage(id, at: b.x, ms)
              ctx.expect(max(c.own, c.still) > 0.95, "\(name): \(id) stays put",
                         String(format: "%d ms: own %.2f, still %.2f at %.1f", ms, c.own, c.still, b.x))
            }
          case let (b?, a?) where b.pill != a.pill:
            // Handed from one page's pill to the other's somewhere else: one fades out as the other fades in, never
            // both gone or there at once in a single frame.
            let partWay = frames.contains { ms in
              let own = samples[ms]?[id].map { $0.opacity > 0.05 && $0.opacity < 0.95 } ?? false
              let still = (stills[ms] ?? []).contains { $0.opacity > 0.05 && $0.opacity < 0.95 }
              return own || still
            }
            ctx.expect(partWay, "\(name): \(id) crossfades from one page's pill to the other's", "rests \(b.x) → \(a.x)")
          case let (b?, a?):
            // It moves: on the page's row, beside Copy link the whole way.
            guard let lb = linkBefore, let la = linkAfter, abs((b.x - lb.x) - (a.x - la.x)) <= 1 else {
              ctx.expect(false, "\(name): \(id) moves but not with Copy link", "before \(b.x) link \(linkBefore?.x ?? -1), after \(a.x) link \(linkAfter?.x ?? -1)")
              continue
            }
            for ms in frames {
              guard let now = samples[ms]?[id], let l = samples[ms]?[link] else {
                ctx.expect(false, "\(name): \(id) and Copy link are drawn at \(ms) ms")
                continue
              }
              ctx.expect(abs((now.x - l.x) - (b.x - lb.x)) <= 1.5, "\(name): \(id) rides beside Copy link",
                         String(format: "%d ms: x %.1f, Copy link %.1f, offset %.1f at rest", ms, now.x, l.x, b.x - lb.x))
            }
          case (nil, nil):
            ctx.log("\(name): \(id) shows at neither rest")
          default:
            // Comes or goes: some frame shows it part way, as itself or as a fading still over it.
            let restX = (before ?? after)!.x
            let partWay = frames.contains { ms in
              let own = samples[ms]?[id].map { $0.opacity > 0.05 && $0.opacity < 0.95 } ?? false
              let still = coverage(id, at: restX, ms).still
              return own || (still > 0.05 && still < 0.95)
            }
            ctx.expect(partWay, "\(name): \(id) \(before == nil ? "fades in" : "fades out") rather than popping")
          }
        }
      }

      // 1. The side home, from the panel's button (Side Page), then closed by it.
      _ = try await film("home-button-open") { app.toggleSidePage() }
      try await ctx.waitUntil("the side home shows", timeout: 3) { panel.showing }
      _ = try await film("home-button-close") { app.toggleSidePage() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }

      // 2. The same from the shortcut (⌘→).
      _ = try await film("home-shortcut-open") { app.toggleSplitScreen() }
      try await ctx.waitUntil("the side home shows", timeout: 3) { panel.showing }
      _ = try await film("home-shortcut-close") { app.toggleSplitScreen() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }

      // 3. The sidebar on the right.
      app.sidebarPlacement = .right
      app.setLeftPanel(showing: true, floating: false)
      await ctx.sleep(0.6)
      _ = try await film("right-sidebar-open") { app.toggleSidePage() }
      try await ctx.waitUntil("the side home shows", timeout: 3) { panel.showing }
      _ = try await film("right-sidebar-close") { app.toggleSidePage() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
      app.sidebarPlacement = .left
      app.setLeftPanel(showing: true, floating: false)

      // 4. The address bar in the sidebar.
      app.setBoolPreference(.addressBarInSidebar, true)
      await ctx.sleep(0.6)
      _ = try await film("address-in-sidebar-open") { app.toggleSidePage() }
      try await ctx.waitUntil("the side home shows", timeout: 3) { panel.showing }
      _ = try await film("address-in-sidebar-close") { app.toggleSidePage() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
      app.setBoolPreference(.addressBarInSidebar, false)

      // 5. Every built-in the top bar's cluster can hold (Customize Buttons): Ask Dew moved in beside Focus and the toggle.
      var withAsk = ButtonLayout.standard
      try ctx.require(withAsk.place(.builtIn(.dewAgent), in: .topBar, before: .builtIn(.splitScreen)) == nil, "Ask Dew goes in the top bar")
      app.preferences.buttonLayout = withAsk
      await ctx.sleep(0.6)
      _ = try await film("ask-in-top-bar-open") { app.toggleSidePage() }
      try await ctx.waitUntil("the side home shows", timeout: 3) { panel.showing }
      _ = try await film("ask-in-top-bar-close") { app.toggleSidePage() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
      app.preferences.buttonLayout = .standard

      // 6. A side page: the panel shows a page of its own, with its own row.
      let side = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/c.html"), switchToTab: true,
                                                      displayInSideView: true), "side page")
      try await ctx.waitUntil("the side page shows", timeout: 10) {
        panel.showing && d.e2eBrowser(tabID: side.id.uuidString).map { !$0.state.isLoading && $0.state.url != nil } == true
      }
      workspace.liveState.focusedOn = .primary
      _ = try await film("side-page-close") { app.toggleSplitScreen() }
      try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
      _ = try await film("side-page-open") { app.toggleSplitScreen() }
      try await ctx.waitUntil("the side page shows again", timeout: 3) { panel.showing }

      // 7. Turned back mid-slide: closed, and opened again 50 ms in, before the first handoff's move has ended.
      _ = try await film("side-page-close-reopen", turnBack: { app.toggleSplitScreen() }) { app.toggleSplitScreen() }
      try await ctx.waitUntil("the side page shows again", timeout: 3) { panel.showing }

      // 8. Four pinned (three show in the main page's row, the fourth in the puzzle's menu) and a side page narrow
      // enough that its row fits fewer, but still holds the extensions (narrower still, the bar's own puzzle takes
      // over: not this case). The widths are stepped up from the narrowest until one does.
      for info in more { model.setPinned(info.id, in: workspace.id, pinned: true) }
      let openWidth = panel.width
      ctx.onCleanup {
        if panel.showing {
          panel.dragDivider(to: openWidth)
          panel.endDividerDrag()
        }
      }
      @MainActor func sidePinsShown() -> Int { pinnedIDs.filter { shown($0).map { $0.opacity > 0.95 } ?? false }.count }
      var narrow: CGFloat?
      for width in stride(from: RightPanelState.minWidth + 20, through: 520, by: 20) {
        panel.dragDivider(to: width)
        panel.endDividerDrag()
        await ctx.sleep(0.4)
        if let p = shown(puzzle), p.pill != nil, sidePinsShown() < 3 {
          narrow = width
          break
        }
      }
      if let narrow {
        ctx.log("narrow side page: \(Int(narrow)) pt, \(sidePinsShown()) pinned icons in its row")
        _ = try await film("narrow-side-page-close") { app.toggleSplitScreen() }
        try await ctx.waitUntil("closed", timeout: 3) { !panel.isShowingOrOpening }
        _ = try await film("narrow-side-page-open") { app.toggleSplitScreen() }
        try await ctx.waitUntil("the side page shows again", timeout: 3) { panel.showing }
      } else {
        ctx.expect(false, "a side page width whose row holds the extensions but fits fewer pinned icons")
      }
    }
  }
}
