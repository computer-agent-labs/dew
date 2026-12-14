#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
// The top rows' controls (Side Page, the stoplights, the sidebar button) as the sidebar docks, leaves Focus, a Peek opens
// and the strip comes and goes (UISuite's "ui").

import AppKit
import DewCore
import QuartzCore

/// Reads, after Core Animation's commit on every run-loop turn (its observer's order is 2000000, so the turn's changes are
/// in) and every 4 ms between turns (a turn can be long while the shell lays out): when, the surfaces' frames as drawn (the
/// sidebar, the strip), and the top rows' controls as drawn (`SidebarControlsMotion.controls`).
@MainActor
private final class ControlSampler {
  var list: [(time: TimeInterval, surfaces: [CGRect], controls: [SidebarControlsMotion.Control])] = []
  private let window: NSWindow
  private let band: CGFloat
  private let surfaces: () -> [CGRect]
  private var observer: CFRunLoopObserver?
  private var timer: Timer?

  init(window: NSWindow, band: CGFloat, surfaces: @escaping () -> [CGRect]) {
    self.window = window
    self.band = band
    self.surfaces = surfaces
  }

  func sample() {
    list.append((ProcessInfo.processInfo.systemUptime, surfaces(), SidebarControlsMotion.controls(in: window, band: band)))
  }

  func start() {
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.sample() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    self.observer = observer
    let timer = Timer(timeInterval: 0.004, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sample() } }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func stop() {
    if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    observer = nil
    timer?.invalidate()
    timer = nil
  }
}

/// One view's left edge as drawn, every 4 ms while it runs.
@MainActor
private final class EdgeSampler {
  var points: [(time: TimeInterval, x: CGFloat)] = []
  private let read: () -> CGFloat?
  private var timer: Timer?

  init(_ read: @escaping () -> CGFloat?) { self.read = read }

  func start() {
    let timer = Timer(timeInterval: 0.004, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let x = self.read() else { return }
        self.points.append((ProcessInfo.processInfo.systemUptime, x))
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  func stop() {
    timer?.invalidate()
    timer = nil
  }
}

@MainActor
enum SidebarControlsMotion {
  /// One control as the render server draws it: which view (`key`), what it is (`id`), its whole frame in the window's
  /// content (from the top left, past the window's edge too), its opacity down from the content, and how much of it shows.
  struct Control {
    let key: ObjectIdentifier
    let id: String
    let frame: CGRect
    let opacity: Float
    /// How much of it shows: its opacity times the part of it in the window and not cut away (a wipe's mask).
    let presence: Float
    /// Drawn: some of it shows.
    var drawn: Bool { presence > 0.05 }
  }

  /// `layer` as drawn now (the presentation tree: the model already has every move's end): its whole frame in `root`'s
  /// coordinates from the top left, its opacity down from `root`, and that opacity times the part of it its ancestors'
  /// masks (a wiped segment) and the window leave. Nil while it or an ancestor is hidden.
  static func presented(_ layer: CALayer, in root: CALayer, height: CGFloat,
                        flipped: Bool) -> (frame: CGRect, opacity: Float, presence: Float)? {
    let shown = layer.presentation() ?? layer
    let top = root.presentation() ?? root
    var opacity: Float = 1
    let whole = shown.convert(shown.bounds, to: top)
    var visible = whole
    var current: CALayer? = shown
    while let l = current, l !== top {
      if l.isHidden { return nil }
      opacity *= l.opacity
      if let mask = l.mask {
        let m = mask.presentation() ?? mask
        visible = visible.intersection(m.convert(m.bounds, to: top))
      }
      current = l.superlayer
    }
    guard current === top else { return nil }
    visible = visible.intersection(top.bounds)
    let shownArea = visible.isNull ? 0 : visible.width * visible.height
    let part = whole.width * whole.height > 0 ? Float(shownArea / (whole.width * whole.height)) : 0
    let y = flipped ? whole.minY : height - whole.maxY
    return (CGRect(x: whole.minX, y: y, width: whole.width, height: whole.height), opacity, opacity * part)
  }

  /// The controls that change homes: the page buttons' Side Page, every set of stoplights and the sidebar buttons, in the
  /// window's top `band` points (as laid out).
  static func controls(in window: NSWindow, band: CGFloat) -> [Control] {
    guard let content = window.contentView, let root = content.layer else { return [] }
    let height = content.bounds.height
    var found: [Control] = []
    func walk(_ v: NSView) {
      if v.isHidden { return }
      let id = v is TrafficLights ? "lights" : v.accessibilityIdentifier()
      if v is TrafficLights || (v is TopBarButton && ["topbar.splitScreen", "topbar.sidebarToggle", "topbar.focusMode"].contains(id)) {
        let model = v.convert(v.bounds, to: content)
        let top = content.isFlipped ? model.minY : height - model.maxY
        if top < band, let layer = v.layer, let p = presented(layer, in: root, height: height, flipped: root.isGeometryFlipped) {
          found.append(Control(key: ObjectIdentifier(v), id: id.replacingOccurrences(of: "topbar.", with: ""), frame: p.frame,
                               opacity: p.opacity, presence: p.presence))
        }
        return
      }
      for sub in v.subviews { walk(sub) }
    }
    walk(content)
    return found.sorted { $0.frame.minX < $1.frame.minX }
  }

  static func describe(_ controls: [Control]) -> String {
    controls.filter(\.drawn).map { String(format: "%@ %.0f,%.0f %.2f", $0.id, $0.frame.minX, $0.frame.minY, $0.presence) }
      .joined(separator: " | ")
  }
}

extension UISuites {
  func addSidebarControlsMotionTests(_ s: E2ESuite) {
    // The page's Side Page button and the window's stoplights change homes as the sidebar changes: the page's row, the
    // floating panel's header, the docked column's header, the strip. Each one moves with the surface it belongs to.
    // Read on every run-loop turn (and every 4 ms) from before the change until everything is still, from the
    // presentation tree (what the render server draws). Each change, as the sidebar's shortcut and Focus run it:
    // - pinning the hover-shown sidebar with the address in it (it docks in place), left and right;
    // - leaving Focus with the address in the sidebar (the sidebar's shortcut) after the edge showed it, left and right;
    // - hiding the docked sidebar with the address in it (into Focus), and bringing it back mid-slide, left and right;
    // - a Peek opening and closing over the page, the sidebar docked on the right with the address in it;
    // - the strip (Top placement) hiding and showing.
    // On every sample: Side Page and each set of stoplights is drawn only where it was before the change or where it
    // ends, in the window or as far from the sidebar's edge as it ends (carried by its surface): never part way across
    // (the bug: Side Page flew from where its frame was in its old home, 700 to 950 pt across the page, and the panel's
    // stoplights slid in from over its sidebar button). One set of stoplights at a time, never over a sidebar button. And
    // in the hide, Peek and strip changes, Side Page, Focus, the sidebar button and the stoplights fade or move with their
    // surface: never whole on one sample and gone on the next where they stand (they hid and showed at once).
    s.test("sidebar controls: Side Page and the stoplights move with the surface they belong to as the sidebar docks, hides, leaves Focus, a Peek opens and the strip hides (left and right, address in the sidebar)",
           timeout: 360, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let layout = app.layout
      let ids = try await ctx.workspace(d, "Controls", tree: [("t", []), ("a", [])],
                                        urls: [try ctx.fixture("/theme/red.html"), try ctx.fixture("/tab", ["n": "alpha"])])
      let tabID = try ctx.unwrap(ids["t"], "tab")
      try await ctx.clickRow(d, w, tabID)
      try await ctx.waitUntil("page displayed", timeout: 10) { ctx.isDisplayed(d, w, tabID) }
      let savedLayout = E2ESidebarLayout(layout)
      let (savedAddress, savedPlacement) = (app.preferences.addressBarInSidebar, app.sidebarPlacement)
      defer {
        if app.focus.focusMode { app.setFocusMode(false) }
        app.setBoolPreference(.addressBarInSidebar, savedAddress)
        app.sidebarPlacement = savedPlacement
        savedLayout.restore(layout)
      }
      let content = try ctx.unwrap(w.contentView, "window content")
      let windowWidth = content.bounds.width
      let height = content.bounds.height
      @MainActor func view(_ matches: (NSView) -> Bool) -> NSView? {
        var found: NSView?
        func walk(_ v: NSView) {
          if matches(v) { found = v; return }
          for sub in v.subviews where found == nil { walk(sub) }
        }
        walk(content)
        return found
      }
      let sidebar = try ctx.unwrap(view { $0 is Sidebar } as? Sidebar, "the sidebar's view")
      let topBar = try ctx.unwrap(view { $0 is TopBar }, "the top bar's view")
      @MainActor func moving(_ v: NSView) -> Bool {
        func runs(_ layer: CALayer) -> Bool {
          if layer.animationKeys()?.isEmpty == false { return true }
          return layer.sublayers?.contains(where: runs) ?? false
        }
        return v.layer.map(runs) ?? false
      }
      @MainActor func still() -> Bool { !sidebar.isDockingInPlace && !moving(sidebar) && !moving(topBar) }
      /// `view`'s frame as drawn, past the window's edge too, with the slide its layer gives its insides
      /// (`sublayerTransform`: the sidebar's slide out and in, a top bar segment's).
      @MainActor func drawnFrame(_ view: NSView) -> CGRect {
        guard let layer = view.layer, let root = content.layer else { return .null }
        let shown = layer.presentation() ?? layer
        let r = shown.convert(shown.bounds, to: root.presentation() ?? root)
          .offsetBy(dx: shown.sublayerTransform.m41, dy: shown.sublayerTransform.m42)
        return CGRect(x: r.minX, y: root.isGeometryFlipped ? r.minY : height - r.maxY, width: r.width, height: r.height)
      }
      @MainActor func sidebarFrame() -> CGRect { drawnFrame(sidebar) }
      /// The strip's row as drawn (it slides in and out at the top), or nothing without a strip.
      @MainActor func stripFrame() -> CGRect {
        guard let row = view({ $0 is StripRow }), !row.isHiddenOrHasHiddenAncestor, let layer = row.layer, let root = content.layer
        else { return .null }
        let shown = layer.presentation() ?? layer
        let r = shown.convert(shown.bounds, to: root.presentation() ?? root)
        return CGRect(x: r.minX, y: root.isGeometryFlipped ? r.minY : height - r.maxY, width: r.width, height: r.height)
      }
      /// The right column's top bar segment (it slides in and out with the column).
      let column = topBar.subviews.first { $0 is FlippedSegment }
      @MainActor func columnFrame() -> CGRect {
        guard let column, !column.isHidden else { return .null }
        return drawnFrame(column)
      }
      @MainActor func surfaces() -> [CGRect] { [sidebarFrame(), stripFrame(), drawnFrame(topBar), columnFrame()] }
      let band: CGFloat = 100
      let slack: CGFloat = 3
      /// The controls that leave or arrive by fading or with their surface, in the changes that check it.
      let fadeChecked: Set<String> = ["splitScreen", "focusMode", "sidebarToggle", "lights"]

      /// Records `change` from a little before it until everything is still, and checks the samples.
      /// `fades`: the controls that may leave or arrive only by fading or with their surface (Peek, strip).
      @MainActor func record(_ way: String, file: String, fades: Bool = false, _ change: () async throws -> Void) async throws {
        await ctx.sleep(0.2)
        let before = SidebarControlsMotion.controls(in: w, band: band)
        let surfacesBefore = surfaces()
        let stream = E2EWindowStream.isAvailable ? try? await E2EWindowStream.start(w, maxFrames: 120) : nil
        if let stream {
          ctx.onCleanup { _ = await stream.stop() }
          _ = await ctx.poll(timeout: 3) { stream.frameCount > 0 }
        }
        let taken = ControlSampler(window: w, band: band, surfaces: { surfaces() })
        taken.start()
        let t0 = ProcessInfo.processInfo.systemUptime
        do {
          try await change()
          await ctx.sleep(0.15)
          try await ctx.waitUntil("\(way): still", timeout: 4) { still() }
          await ctx.sleep(0.15)
        } catch {
          taken.stop()
          throw error
        }
        taken.stop()
        let after = SidebarControlsMotion.controls(in: w, band: band)
        let surfacesAfter = surfaces()
        ctx.log("\(way): before \(SidebarControlsMotion.describe(before))")
        ctx.log("\(way): after  \(SidebarControlsMotion.describe(after))")
        ctx.capture(w, "controls-\(file)-after")

        // Where a control of its kind may be drawn: where one was or where one ends (the stoplights hand over between twin
        // views, the panel's and the column's), in the window or as carried by a surface (the sidebar, the strip): as far
        // from it as there, across or along it.
        func places(_ id: String) -> [(frame: CGRect, surfaces: [CGRect])] {
          before.filter { $0.id == id && $0.drawn }.map { ($0.frame, surfacesBefore) }
            + after.filter { $0.id == id && $0.drawn }.map { ($0.frame, surfacesAfter) }
        }
        func near(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.midX - b.midX) <= slack && abs(a.midY - b.midY) <= slack }
        var lines: [String] = [], off: [String] = [], doubled: [String] = [], popped: [String] = []
        // From what showed before the change (a pop in the change's first turn is before the first sample).
        var last: [ObjectIdentifier: (id: String, presence: Float, frame: CGRect)] = [:]
        for control in before where fadeChecked.contains(control.id) {
          last[control.key] = (control.id, control.presence, control.frame)
        }
        var lastTime = t0
        for (i, sample) in taken.list.enumerated() {
          let ms = (sample.time - t0) * 1000
          // A pop can't be told from a fade across a gap longer than two frames (the main thread busy, no sample taken):
          // across one, what it shows is only where things ended.
          let gapped = sample.time - lastTime > 0.034
          lastTime = sample.time
          let sidebarNow = sample.surfaces[0]
          lines.append(String(format: "%7.1fms sidebar %.0f..%.0f strip y %.0f bar %.0f,%.0f column %@  %@ / not drawn: %@", ms,
                              sidebarNow.minX, sidebarNow.maxX, sample.surfaces[1].isNull ? -1 : sample.surfaces[1].minY,
                              sample.surfaces[2].minX, sample.surfaces[2].minY,
                              sample.surfaces[3].isNull ? "hidden" : String(format: "%.0f", sample.surfaces[3].minX), SidebarControlsMotion.describe(sample.controls),
                              sample.controls.filter { !$0.drawn }.map { String(format: "%@ %.0f,%.0f %.2f", $0.id, $0.frame.minX, $0.frame.minY, $0.opacity) }
                                .joined(separator: " | ")))
          let drawn = sample.controls.filter(\.drawn)
          for control in drawn where control.id == "splitScreen" || control.id == "lights" {
            let fits = places(control.id).contains { place in
              if near(control.frame, place.frame) { return true }
              for (now, then) in zip(sample.surfaces, place.surfaces) where !now.isNull && !then.isNull {
                let (dx, dy) = (now.minX - then.minX, now.minY - then.minY)
                for shift in [CGPoint(x: dx, y: 0), CGPoint(x: 0, y: dy), CGPoint(x: dx, y: dy)]
                  where near(control.frame, place.frame.offsetBy(dx: shift.x, dy: shift.y)) { return true }
              }
              return false
            }
            if !fits {
              off.append(String(format: "#%d %.0fms %@ at %.0f,%.0f", i, ms, control.id, control.frame.minX, control.frame.minY))
            }
          }
          let lights = drawn.filter { $0.id == "lights" }
          if lights.count > 1 {
            doubled.append(String(format: "#%d %.0fms %d sets", i, ms, lights.count))
          }
          for set in lights {
            if let button = drawn.first(where: { $0.id == "sidebarToggle" && $0.frame.insetBy(dx: 4, dy: 4).intersects(set.frame) }) {
              doubled.append(String(format: "#%d %.0fms stoplights over the sidebar button at %.0f", i, ms, button.frame.minX))
            }
          }
          if fades {
            // Whole on one sample and not drawn on the next (or the reverse) where it stands: a pop. Leaving or arriving
            // with its surface (moving as it goes) is not.
            var seen = Set<ObjectIdentifier>()
            for control in sample.controls where fadeChecked.contains(control.id) {
              seen.insert(control.key)
              if !gapped, let was = last[control.key], abs(was.presence - control.presence) > 0.9,
                 abs(was.frame.midX - control.frame.midX) < 2, abs(was.frame.midY - control.frame.midY) < 2 {
                popped.append(String(format: "#%d %.0fms %@ %.2f→%.2f", i, ms, control.id, was.presence, control.presence))
              }
              last[control.key] = (control.id, control.presence, control.frame)
            }
            for (key, was) in last where !seen.contains(key) {
              if !gapped, was.presence > 0.9 { popped.append(String(format: "#%d %.0fms %@ %.2f→gone", i, ms, was.id, was.presence)) }
              last[key] = (was.id, 0, was.frame)
            }
          }
        }
        ctx.attach(Data(lines.joined(separator: "\n").utf8), name: "controls-\(file)-samples.txt", allowedWhenPrivate: true)
        ctx.log("\(way): \(taken.list.count) samples, \(off.count) off, \(doubled.count) doubled, \(popped.count) popped")
        ctx.expect(taken.list.count >= 10, "\(way): sampled through the change", "\(taken.list.count)")
        ctx.expect(off.isEmpty, "\(way): Side Page and the stoplights are drawn only where they were or where they end, never part way across",
                   "\(off.count) of \(taken.list.count) off, first \(off.prefix(4).joined(separator: "; "))")
        ctx.expect(doubled.isEmpty, "\(way): one set of stoplights at a time, never over a sidebar button",
                   "\(doubled.count), first \(doubled.prefix(4).joined(separator: "; "))")
        ctx.expect(popped.isEmpty, "\(way): the top rows' controls fade or move with their surface, not at once",
                   "\(popped.count), first \(popped.prefix(4).joined(separator: "; "))")
        if let stream {
          let frames = await stream.stop().filter { $0.time >= t0 - 0.05 }
          let topRows = CGRect(x: 0, y: 0, width: windowWidth, height: band)
          for (i, frame) in frames.enumerated() where i % 2 == 0 {
            let scale = CGFloat(frame.image.width) / w.frame.width
            if let part = frame.image.cropping(to: CGRect(x: 0, y: 0, width: topRows.width * scale, height: topRows.height * scale).integral),
               let png = E2ECapture.pngData(part) {
              ctx.attach(png, name: String(format: "controls-%@-%03d-%.0fms.png", file, i, (frame.time - t0) * 1000))
            }
          }
        }
      }

      @MainActor func settle(_ what: String, _ condition: @escaping @MainActor () -> Bool) async throws {
        try await ctx.waitUntil(what, timeout: 4) { condition() && still() }
        await E2EInput.hover(to: NSPoint(x: windowWidth / 2, y: height / 2), in: w)
        await ctx.sleep(0.3)
      }
      @MainActor func setUp(_ side: SidebarPlacement, address: Bool) async throws {
        if app.focus.focusMode { app.setFocusMode(false) }
        if app.rightPanel.showing { app.toggleSplitScreen() }
        app.sidebarPlacement = side
        app.setBoolPreference(.addressBarInSidebar, address)
        app.setLeftPanel(showing: true, floating: false)
        try await settle("\(side.rawValue): docked and shown") { layout.showLeftPanel && !layout.leftPanelFloatingEnabled }
      }

      for side in [SidebarPlacement.left, .right] {
        let onRight = side == .right
        func x(_ inFromEdge: CGFloat) -> CGFloat { onRight ? windowWidth - inFromEdge : inFromEdge }
        let name = side.rawValue

        // Pinning the hover-shown sidebar: hidden floating (not Focus), shown by its edge, pinned by the shortcut's command.
        try await setUp(side, address: true)
        app.setLeftPanel(showing: false, floating: true)
        try await settle("\(name): hidden, floating") { !layout.showLeftPanel && layout.leftPanelFloatingEnabled }
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: x(0.5), y: height / 2), in: w)
          _ = await ctx.poll(timeout: 0.6, interval: 0.01) { layout.showLeftPanel }
        }
        if !layout.showLeftPanel {
          ctx.log("\(name): the edge didn't reveal it: shown as the edge does")
          withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
          app.updateMouseShield()
        }
        await E2EInput.hover(to: NSPoint(x: x(ShellGeometry.floatingSidebarInset + layout.savedLeftPanelWidth / 2), y: height / 2), in: w)
        try await ctx.waitUntil("\(name): the panel is in", timeout: 3) { layout.showLeftPanel && still() }
        try await record("\(name), pinning the hover-shown sidebar", file: "\(name)-pin") {
          env.run(.toggleLeftPanel)
          try await ctx.waitUntil("\(name): pinned", timeout: 2) { layout.showLeftPanel && !layout.leftPanelFloatingEnabled }
        }

        // Leaving Focus: collapsed by the shortcut (enters Focus here), shown by its edge and gone again (the floating
        // panel's header takes the page's buttons meanwhile), then the shortcut again.
        try await setUp(side, address: true)
        env.run(.toggleLeftPanel)
        try await settle("\(name): collapsing enters Focus") { app.focus.focusMode && !layout.showLeftPanel }
        withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
        app.updateMouseShield()
        try await settle("\(name): the edge's panel in Focus") { app.focus.focusMode && layout.showLeftPanel }
        withAppAnimation(.fastSnap) { layout.showLeftPanel = false }
        app.updateMouseShield()
        try await settle("\(name): the panel gone again") { app.focus.focusMode && !layout.showLeftPanel }
        try await record("\(name), leaving Focus", file: "\(name)-focus-off") {
          env.run(.toggleLeftPanel)
          try await ctx.waitUntil("\(name): out of Focus", timeout: 2) { !app.focus.focusMode && layout.showLeftPanel }
        }

        // Hiding the docked sidebar with the address in it (the shortcut enters Focus, the top bar goes): the controls
        // heading its column leave with it.
        try await setUp(side, address: true)
        try await record("\(name), hiding", file: "\(name)-hide", fades: true) {
          env.run(.toggleLeftPanel)
          try await ctx.waitUntil("\(name): hidden, in Focus", timeout: 2) { app.focus.focusMode && !layout.showLeftPanel }
        }
        // And brought back before its slide is over: they come back with it from where they are.
        try await setUp(side, address: true)
        try await record("\(name), hiding and back mid-slide", file: "\(name)-hide-back", fades: true) {
          env.run(.toggleLeftPanel)
          await ctx.sleep(0.04)
          env.run(.toggleLeftPanel)
          try await ctx.waitUntil("\(name): back", timeout: 2) { !app.focus.focusMode && layout.showLeftPanel }
        }
      }

      // The floating right sidebar with the address on top, as the left: its header shows the docked header's buttons
      // (its own copies) and rides in and out with the panel, while the page's bar keeps its buttons where they are and
      // fades them out under the panel and back as it goes (no pop), and nothing in the page's row moves. Pinned, they
      // stay in its header as it glides into place.
      try await setUp(.right, address: false)
      app.setLeftPanel(showing: false, floating: true)
      try await settle("right, address on top: hidden, floating") { !layout.showLeftPanel && layout.leftPanelFloatingEnabled }
      @MainActor func revealRight() async {
        for _ in 0..<3 where !layout.showLeftPanel {
          await E2EInput.hover(to: NSPoint(x: windowWidth - 0.5, y: height / 2), in: w)
          _ = await ctx.poll(timeout: 0.6, interval: 0.01) { layout.showLeftPanel }
        }
        if !layout.showLeftPanel {
          ctx.log("right, address on top: the edge didn't reveal it: shown as the edge does")
          withAppAnimation(.fastSnap) { layout.showLeftPanel = true }
          app.updateMouseShield()
        }
      }
      // The page's row's last control (copy link, a pinned extension, the extensions button), as drawn.
      let trailing = (UIAnchors.ids(prefix: "topbar.button.", in: w) + UIAnchors.ids(prefix: "extension.", in: w))
        .compactMap { id in UIAnchors.tagged(id, in: w).map { (id: id, view: $0.view, frame: $0.frame) } }
        .filter { $0.frame.minY > height - 70 && $0.frame.maxX < windowWidth - layout.savedLeftPanelWidth }
        .max { $0.frame.maxX < $1.frame.maxX }
      let trailView = trailing?.view
      @MainActor func rowStill(_ way: String, _ change: () async throws -> Void) async throws {
        let sampler = EdgeSampler {
          guard let layer = trailView?.layer else { return nil }
          var root = layer
          while let up = root.superlayer { root = up }
          return SidebarControlsMotion.presented(layer, in: root, height: height, flipped: false)?.frame.minX
        }
        sampler.start()
        do { try await change() } catch { sampler.stop(); throw error }
        sampler.stop()
        let xs = sampler.points.map(\.x)
        let moved = (xs.max() ?? 0) - (xs.min() ?? 0)
        ctx.log(String(format: "\(way): the row's last control (\(trailing?.id ?? "none")) moved %.1f pt over %d samples", moved, xs.count))
        ctx.expect(trailing != nil && xs.count >= 10 && moved <= 1, "\(way): nothing in the page's row moves",
                   String(format: "%d samples, %.1f pt", xs.count, moved))
      }
      try await rowStill("right, address on top, revealing") {
        try await record("right, address on top, revealing the floating sidebar", file: "right-top-reveal", fades: true) {
          await revealRight()
          try await ctx.waitUntil("right, address on top: revealed", timeout: 2) { layout.showLeftPanel }
        }
      }
      await E2EInput.hover(to: NSPoint(x: windowWidth - ShellGeometry.floatingSidebarInset - layout.savedLeftPanelWidth / 2, y: height / 2), in: w)
      try await ctx.waitUntil("right, address on top: the panel is in", timeout: 3) { layout.showLeftPanel && still() }
      // Tips find focus mode in the panel's header while it shows (the bar's is faded out under it).
      if let tipFocus = HintAnchors.visibleFrame(.focusModeButton, in: w), let panelRect = E2EViewFrames.frame("sidebar", in: w) {
        ctx.expect(panelRect.contains(NSPoint(x: tipFocus.midX, y: tipFocus.midY)),
                   "right, address on top: a tip finds focus mode in the panel's header", "tip \(NSStringFromRect(tipFocus)), panel \(NSStringFromRect(panelRect))")
      } else {
        ctx.expect(false, "right, address on top: a tip finds focus mode while the panel shows")
      }
      // The bar's own Side Page is out of sight under the panel (faded, then hidden): the one found is the panel's.
      ctx.expect(UIAnchors.tagged("topbar.splitScreen", in: w).map { page in
        sequence(first: page.view, next: \.superview).contains { $0 is PanelHeader } } ?? false,
                 "right, address on top: the Side Page found is the panel's, the bar's under it")
      try await rowStill("right, address on top, dismissing") {
        try await record("right, address on top, dismissing the floating sidebar", file: "right-top-dismiss", fades: true) {
          await E2EInput.hover(to: NSPoint(x: windowWidth / 3, y: height / 2), in: w)
          if !(await ctx.poll(timeout: 0.6, interval: 0.01) { !layout.showLeftPanel }) {
            // In background mode the pointer leaving doesn't reach the edge's watch: hidden as leaving it does.
            ctx.log("right, address on top: the pointer leaving didn't dismiss it: hidden as leaving does")
            withAppAnimation(.fastSnap) { layout.showLeftPanel = false }
            app.updateMouseShield()
          }
          try await ctx.waitUntil("right, address on top: dismissed", timeout: 3) { !layout.showLeftPanel }
        }
      }
      ctx.expect(UIAnchors.tagged("topbar.splitScreen", in: w).map { page in
        page.frame.minX > windowWidth / 2 && !sequence(first: page.view, next: \.superview).contains { $0 is PanelHeader } } ?? false,
                 "right, address on top: the bar's Side Page shows at its right end once the panel is gone")
      await revealRight()
      await E2EInput.hover(to: NSPoint(x: windowWidth - ShellGeometry.floatingSidebarInset - layout.savedLeftPanelWidth / 2, y: height / 2), in: w)
      try await ctx.waitUntil("right, address on top: the panel is in again", timeout: 3) { layout.showLeftPanel && still() }
      try await record("right, address on top, pinning the floating sidebar", file: "right-top-pin") {
        env.run(.toggleLeftPanel)
        try await ctx.waitUntil("right, address on top: pinned", timeout: 2) { layout.showLeftPanel && !layout.leftPanelFloatingEnabled }
      }

      // A Peek over the page: the sidebar docked on the right, the address in it, Side Page in its header.
      try await setUp(.right, address: true)
      let peekIDs = try await ctx.workspace(d, "Controls peek", tree: [("page", [])])
      let page = try ctx.unwrap(peekIDs["page"], "peek page")
      let tab = try ctx.unwrap(UUID(uuidString: page).flatMap { app.library.tab(withID: $0) }, "peek page's tab")
      try await ctx.clickRow(d, w, page)
      let b = try await ctx.readyBrowser(d, w, page, fixtureReady: false)
      try await ctx.loadFixture(b, "/popup/links.html")
      tab.pinned = true
      tab.pinnedURL = tab.url
      let pinnedOn = app.preferences.peekPinnedPageLinks
      app.preferences.peekPinnedPageLinks = true
      defer {
        app.preferences.peekPinnedPageLinks = pinnedOn
        tab.pinned = false
      }
      @MainActor func peekShown() -> Bool {
        if case .popup(let handle, _)? = app.cards.top { return app.runtime.isPeek(handle) }
        return false
      }
      /// Side Page behind the Peek once its fade is over: hidden, so nothing that looks for a shown control (Help's
      /// pointer, Tips) finds it; back once the Peek has gone.
      @MainActor func sidePageFindable() -> Bool { UIAnchors.visibleFrame("topbar.splitScreen", in: w) != nil }
      @MainActor func peek(_ name: String, file: String) async throws {
        ctx.expect(sidePageFindable(), "\(name): Side Page findable before the Peek")
        let link = try await ctx.windowPoint(for: "#blank", handle: b)
        try await record("\(name), a Peek opening", file: "\(file)-peek-open", fades: true) {
          await E2EInput.click(at: link, in: w)
          try await ctx.waitUntil("a Peek shows", timeout: 4) { peekShown() }
        }
        let hidden = await ctx.poll(timeout: 2) { !sidePageFindable() }
        ctx.expect(hidden, "\(name): Side Page not findable behind the Peek")
        try await record("\(name), a Peek closing", file: "\(file)-peek-close", fades: true) {
          for event in CommandTrackSuites.keyEvents(.escape, in: w) { E2EInput.dispatch(event) }
          try await ctx.waitUntil("the Peek closes", timeout: 4) { !peekShown() }
        }
        let back = await ctx.poll(timeout: 2) { sidePageFindable() }
        ctx.expect(back, "\(name): Side Page findable again after the Peek")
      }
      try await settle("right: the peek page shows") { layout.showLeftPanel }
      try await peek("right", file: "right")
      // The default layout: the sidebar on the left, the address in the top bar. The page's row and its buttons fade.
      try await setUp(.left, address: false)
      try await settle("left: the peek page shows") { layout.showLeftPanel && ctx.isDisplayed(d, w, page) }
      try await peek("left, the address on top", file: "left-top")

      // The strip: hidden and shown by the shortcut's command.
      try await setUp(.top, address: false)
      try await record("strip, hiding", file: "strip-hide", fades: true) {
        env.run(.toggleLeftPanel)
        try await ctx.waitUntil("the strip hides", timeout: 2) { !layout.showLeftPanel }
      }
      try await record("strip, showing", file: "strip-show", fades: true) {
        env.run(.toggleLeftPanel)
        try await ctx.waitUntil("the strip shows", timeout: 2) { layout.showLeftPanel }
      }
    }
  }
}
