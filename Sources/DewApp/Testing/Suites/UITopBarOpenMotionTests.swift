#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
// The top bar's controls over the sidebar's column, as the sidebar opens from closed (UISuite's "ui").

import AppKit
import DewCore

/// What the open's run-loop observer read on each turn: when, the sidebar's leading or trailing edge as drawn, and the top
/// bar's controls as drawn (`TopBarOpenMotion.presented`).
private final class OpenSamples {
  var list: [(time: TimeInterval, edge: CGFloat, controls: [TopBarOpenMotion.Control])] = []
}

@MainActor
enum TopBarOpenMotion {
  struct Control { let id: String; let x: CGFloat; let opacity: Float }

  /// `layer` as the render server draws it now: its frame in `root`'s coordinates and its opacity down from `root`, from
  /// the presentation tree (the model already has the end of every move).
  static func presented(_ layer: CALayer, in root: CALayer) -> (frame: CGRect, opacity: Float)? {
    let shown = layer.presentation() ?? layer
    let top = root.presentation() ?? root
    var opacity: Float = 1
    var current: CALayer? = shown
    while let l = current, l !== top {
      if l.isHidden { return nil }
      opacity *= l.opacity
      current = l.superlayer
    }
    guard current === top else { return nil }
    return (shown.convert(shown.bounds, to: top), opacity)
  }

  /// The top bar's buttons and the stoplights drawn in the window's top `band` points, left to right.
  static func controls(in window: NSWindow, band: CGFloat) -> [Control] {
    guard let content = window.contentView, let root = content.layer else { return [] }
    var found: [Control] = []
    func walk(_ v: NSView) {
      if v.isHidden { return }
      if v is TopBarButton || v is TrafficLights, let layer = v.layer, let p = presented(layer, in: root) {
        let model = v.convert(v.bounds, to: content)
        let top = content.isFlipped ? model.minY : content.bounds.height - model.maxY
        if top < band, p.frame.width > 1 {
          let id = v is TrafficLights ? "lights" : v.accessibilityIdentifier().replacingOccurrences(of: "topbar.", with: "")
          found.append(Control(id: id, x: p.frame.midX, opacity: p.opacity))
        }
        return
      }
      for sub in v.subviews { walk(sub) }
    }
    walk(content)
    return found.sorted { $0.x < $1.x }
  }
}

extension UISuites {
  func addTopBarOpenMotionTests(_ s: E2ESuite) {
    // Opened from closed (the shortcut's command, as the toggle runs it), the sidebar slides in from its edge, and the top
    // bar's controls that head its column (the stoplights on the left, the sidebar button and the buttons beside it) arrive
    // with it. Those that weren't on screen (the address in the sidebar, where closing it entered Focus and hid the top
    // bar) slide in with it: drawn whole on every frame once in the window, each as far from where it lands as the
    // sidebar's edge is from where that lands. Those already on screen (the address on top: on the page's band) stay drawn
    // and glide to their places on the sidebar's curve, never away from them. Left and right. Read on every run-loop turn
    // from the command until it has landed, from the presentation tree (what the render server draws). The bugs this
    // guards: on the left they came in a third faster than the sidebar (their slide's length scaled twice); on the right
    // they were drawn at their places from the first frame, the sidebar still sliding in under them.
    s.test("top bar: opening the sidebar from closed, its controls over the column slide in with it and land with it (left or right, the address on top or in the sidebar)",
           timeout: 240, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      if app.layout.isSmallWindow { try ctx.skip("small window: the sidebar is forced floating") }
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let layout = app.layout
      let ids = try await ctx.workspace(d, "Open", tree: [("t", [])], urls: [try ctx.fixture("/tab", ["n": "alpha"])])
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
      @MainActor func still() -> Bool { !moving(sidebar) && !moving(topBar) }
      let band: CGFloat = 48

      for onRight in [false, true] {
        for inSidebar in [false, true] {
          let way = "\(onRight ? "right" : "left"), address \(inSidebar ? "in the sidebar" : "on top")"
          let file = "\(onRight ? "right" : "left")-\(inSidebar ? "sidebar" : "top")"
          // Docked and shown, then closed by the same command (with the address in the sidebar, that enters Focus).
          if app.focus.focusMode { app.setFocusMode(false) }
          app.sidebarPlacement = onRight ? .right : .left
          app.setBoolPreference(.addressBarInSidebar, inSidebar)
          app.setLeftPanel(showing: true, floating: false)
          try await ctx.waitUntil("\(way): docked and shown", timeout: 4) {
            layout.showLeftPanel && !layout.leftPanelFloatingEnabled && app.showsSidebarAddress == inSidebar && still()
          }
          // The pointer mid-page, away from the edge that would reveal the panel.
          await E2EInput.hover(to: NSPoint(x: windowWidth / 2, y: height / 2), in: w)
          env.run(.toggleLeftPanel)
          try await ctx.waitUntil("\(way): closed", timeout: 4) { !layout.showLeftPanel && still() }
          // The controls' own glide (a frame the app moves, no layer animation) done too, so the open starts from rest.
          try await ctx.waitUntilSteady("\(way): its controls at rest, closed", timeout: 3) {
            TopBarOpenMotion.controls(in: w, band: band).map { "\($0.id) \($0.x) \($0.opacity)" }
          }
          let closed = TopBarOpenMotion.controls(in: w, band: band)

          let taken = OpenSamples()
          @MainActor func edge() -> CGFloat {
            guard let layer = sidebar.layer, let root = content.layer,
                  let p = TopBarOpenMotion.presented(layer, in: root) else { return .nan }
            return onRight ? p.frame.minX : p.frame.maxX
          }
          // After Core Animation's commit in the same turn (its observer's order is 2000000), so the turn's changes are in.
          let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { _, _ in
            MainActor.assumeIsolated {
              taken.list.append((ProcessInfo.processInfo.systemUptime, edge(), TopBarOpenMotion.controls(in: w, band: band)))
            }
          }
          CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
          let t0 = ProcessInfo.processInfo.systemUptime
          env.run(.toggleLeftPanel)
          do {
            try await ctx.waitUntil("\(way): open, docked", timeout: 3) {
              layout.showLeftPanel && !layout.leftPanelFloatingEnabled && !app.focus.focusMode
            }
            try await ctx.waitUntil("\(way): the open's motion is over", timeout: 3) { still() }
            await ctx.sleep(0.1)
          } catch {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            throw error
          }
          CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
          let samples = taken.list
          let landedEdge = edge()
          let landed = TopBarOpenMotion.controls(in: w, band: band)
          // The controls that head the column: landed over it.
          let column = onRight ? (windowWidth - layout.savedLeftPanelWidth)...windowWidth : 0...layout.savedLeftPanelWidth
          let heads = landed.filter { column.contains($0.x) }
          @MainActor func describe(_ list: [TopBarOpenMotion.Control]) -> String {
            list.map { String(format: "%@ %.1f@%.2f", $0.id, $0.x, $0.opacity) }.joined(separator: " | ")
          }
          ctx.log("\(way): closed: \(describe(closed))")
          ctx.log("\(way): landed: \(describe(landed)); edge \(landedEdge)")

          // Each sample: every heading control that wasn't on screen drawn where the sidebar's edge puts it (its landed
          // place plus the edge's distance from where it lands), at full opacity once the column it heads is in the window;
          // every one that was, drawn whole and no farther from its place than on the turn before.
          let wasShown = Set(closed.filter { $0.opacity > 0.95 }.map(\.id))
          var lines: [String] = [], off: [String] = [], worst: CGFloat = 0
          var lastGap: [String: CGFloat] = [:]
          var edgeLands: TimeInterval?, controlLands: [String: TimeInterval] = [:]
          for (i, sample) in samples.enumerated() {
            let ms = (sample.time - t0) * 1000
            let shift = sample.edge - landedEdge
            lines.append(String(format: "%7.1fms edge %.1f (%+.1f)  %@", ms, sample.edge, shift, describe(sample.controls)))
            if abs(shift) > 0.5 { edgeLands = nil } else if edgeLands == nil { edgeLands = sample.time }
            var bad: [String] = []
            for head in heads {
              let drawn = sample.controls.filter { $0.id == head.id }
              let match = drawn.min { abs($0.x - (head.x + shift)) < abs($1.x - (head.x + shift)) }
              let gap = match.map { abs($0.x - (head.x + shift)) } ?? .infinity
              if let match, abs(match.x - head.x) <= 0.5, match.opacity > 0.95 {
                if controlLands[head.id] == nil { controlLands[head.id] = sample.time }
              } else {
                controlLands[head.id] = nil
              }
              if wasShown.contains(head.id) {
                let nearest = drawn.min { abs($0.x - head.x) < abs($1.x - head.x) }
                let away = nearest.map { abs($0.x - head.x) } ?? .infinity
                if let nearest, nearest.opacity > 0.95, away <= (lastGap[head.id] ?? .infinity) + 0.5 {
                  lastGap[head.id] = away
                  continue
                }
                bad.append(nearest.map { String(format: "%@ %.1f@%.2f (was %.1f from %.1f)", head.id, $0.x, $0.opacity,
                                                lastGap[head.id] ?? .nan, head.x) } ?? "\(head.id) not drawn")
                continue
              }
              // Inside the window (some of the column showing): drawn whole, where the edge puts it.
              let inWindow = onRight ? head.x + shift < windowWidth : head.x + shift > 0
              guard inWindow else { continue }
              if let match, match.opacity > 0.95, gap <= 3 { worst = max(worst, gap); continue }
              bad.append(match.map { String(format: "%@ %.1f@%.2f (wants %.1f)", head.id, $0.x, $0.opacity, head.x + shift) }
                         ?? String(format: "%@ not drawn (wants %.1f)", head.id, head.x + shift))
            }
            if !bad.isEmpty { off.append(String(format: "#%d at %.0fms: %@", i, ms, bad.joined(separator: ", "))) }
          }
          ctx.attach(Data(lines.joined(separator: "\n").utf8), name: "open-\(file)-samples.txt", allowedWhenPrivate: true)
          let landings = heads.map { head in
            String(format: "%@ %.0fms", head.id, ((controlLands[head.id] ?? .nan) - t0) * 1000)
          }.joined(separator: ", ")
          ctx.log(String(format: "%@: %d samples, %d off, worst %.1f pt; the edge lands at %.0fms; %@", way, samples.count,
                         off.count, worst, ((edgeLands ?? .nan) - t0) * 1000, landings))
          ctx.expect(samples.count >= 6, "\(way): sampled through the open", "\(samples.count)")
          ctx.expect(heads.contains { $0.id == "sidebarToggle" }, "\(way): the sidebar button heads the column", describe(landed))
          ctx.expect(off.isEmpty, "\(way): the controls heading the column come in with its edge and land with it",
                     "\(off.count) of \(samples.count) samples off, first \(off.prefix(4).joined(separator: "; "))")
        }
      }
    }
  }
}
