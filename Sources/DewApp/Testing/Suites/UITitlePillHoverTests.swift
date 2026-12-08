#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The title pill's hover follows the pointer: swiped through at a trackpad's pace (real moves, 8 ms apart, the app not
/// waited for), up and down, out of the window's top into the menu bar and back, onto it and off again while its hover
/// lays the title out, it's back at rest (no reload) once the pointer has left, with the website name in the top bar
/// and without, in a full-width window (found by hand: "the title pill stuck").
extension UISuites {
  func addTitlePillHoverTests(_ s: E2ESuite) {
    s.test("topbar: the title pill swiped through at a trackpad's pace is back at rest once the pointer has left, the website name shown or not",
           timeout: 300, requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let showsURL = app.preferences.showURLInTitleBar
      let frame = w.frame
      let t = try await ctx.workspace(d, "Title pill swipes", tree: [("page", [])], urls: [try ctx.fixture("/nav/a.html")])
      ctx.onCleanup {
        app.preferences.showURLInTitleBar = showsURL
        w.setFrame(frame, display: true)
        await d.e2eDeleteWorkspace(id: t.ws)
      }
      try await ctx.clickRow(d, w, t["page"])
      _ = try await ctx.readyBrowser(d, w, t["page"])
      @MainActor func hovered() -> Bool { (SettingsStills.view("topbar.titleBar", in: w) as? TitlePill)?.isTitleHovered == true }
      @MainActor func pillFrame() -> NSRect? { E2EViewFrames.frame("topbar.titleArea", in: w) ?? E2EViewFrames.frame("topbar.titleBar", in: w) }

      // Full width, its top at the menu bar.
      w.setFrame((w.screen ?? NSScreen.main)?.visibleFrame ?? frame, display: true)
      await ctx.sleep(0.5)
      var stuck: [String] = []
      // Bursts that ran from a pill at rest: one that starts hovered tests nothing, so all of them must run.
      var ran = 0, planned = 0
      for (look, on) in [("website name on", true), ("website name off", false)] {
        let what = "full width (\(Int(w.frame.width)) pt), \(look)"
        app.preferences.showURLInTitleBar = on
        await ctx.sleep(0.8)
        let pill = try ctx.unwrap(pillFrame(), "\(what): the title pill")
        let surfaces = PillHoverSurfaces(w)
        let toScreen = { (p: NSPoint) in w.convertPoint(toScreen: p) }
        let page = toScreen(NSPoint(x: pill.midX, y: pill.minY - 60))
        let center = toScreen(NSPoint(x: pill.midX, y: pill.midY))
        let above = toScreen(NSPoint(x: pill.midX, y: w.frame.height + 12))
        let topStrip = toScreen(NSPoint(x: pill.midX + 10, y: (pill.maxY + w.frame.height) / 2))

        // Real moves reach the hover: onto the pill at a trackpad's pace, then still.
        await TrackpadMoves.swipe(from: page, to: page, steps: 1)
        await ctx.sleep(0.4)
        await TrackpadMoves.swipe(from: page, to: center, steps: 8)
        try await ctx.waitUntil("\(what): reload shows on the pill a real move reached", timeout: 3) { hovered() }
        ctx.log("\(what): hovered: \(surfaces.describe())")
        await TrackpadMoves.swipe(from: center, to: page, steps: 8)
        try await ctx.waitUntil("\(what): a real move off takes reload away", timeout: 3) { !hovered() }

        // Each burst: legs (from, to, moves, then a wait in ms), the moves at 8 ms without waiting for the app, as a hand
        // gives them; they queue while the hover lays the title out.
        var bursts: [(String, [(NSPoint, NSPoint, Int, Double)])] = [
          ("up and out the top into the menu bar", [(page, above, 10, 0)]),
          ("down from the menu bar into the page", [(above, page, 10, 0)]),
          ("up and down three times, out the top", [(page, above, 6, 0), (above, page, 6, 0), (page, above, 6, 0),
                                                    (above, page, 6, 0), (page, above, 6, 0)]),
          ("up and down three times, ending in the page", [(above, page, 6, 0), (page, above, 6, 0), (above, page, 6, 0),
                                                           (page, above, 6, 0), (above, page, 6, 0)]),
          ("up to the strip above it and back", [(page, topStrip, 6, 0), (topStrip, page, 6, 0), (page, topStrip, 6, 0)]),
        ]
        // Off it again while the hover lays the title out: out of the top in two moves, or one jump.
        for wait in [16.0, 33, 60] {
          bursts.append(("onto it, out the top \(Int(wait)) ms later in 2 moves", [(page, center, 4, wait), (center, above, 2, 0)]))
        }
        for wait in [50.0, 120] {
          bursts.append(("onto it, one jump to the menu bar \(Int(wait)) ms later", [(page, center, 4, wait), (center, above, 1, 0)]))
          bursts.append(("onto it, one jump into the page \(Int(wait)) ms later", [(page, center, 4, wait), (center, page, 1, 0)]))
        }
        planned += 3 * bursts.count
        for round in 1...3 {
          for (name, legs) in bursts {
            await TrackpadMoves.swipe(from: legs[0].0, to: legs[0].0, steps: 1)
            await ctx.sleep(0.4)
            guard !hovered() else {
              ctx.log("\(what), round \(round): \(name) not run, the pill hovered at its start; \(surfaces.describe())")
              continue
            }
            ran += 1
            surfaces.mark()
            for (a, b, n, wait) in legs {
              await TrackpadMoves.swipe(from: a, to: b, steps: n) { surfaces.sample() }
              if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000)) }
              surfaces.sample()
            }
            await ctx.sleep(0.9)
            surfaces.sample()
            guard hovered() else { continue }
            let label = "\(what), round \(round): \(name)"
            ctx.log("stuck hovered after \(label); during it \(surfaces.sinceMark()); now \(surfaces.describe())")
            if !stuck.contains(where: { $0.hasPrefix(what) }) { ctx.capture(w, "title-pill-stuck-\(on ? "url" : "title")") }
            stuck.append(label)
            await TrackpadMoves.swipe(from: legs.last?.1 ?? page, to: center, steps: 8)
            await ctx.sleep(0.2)
            await TrackpadMoves.swipe(from: center, to: page, steps: 8)
            let rested = await ctx.poll(timeout: 2) { !hovered() }
            if !rested { ctx.log("\(what): still hovered after a slow pass on and off it") }
          }
        }
        ctx.log("\(what): over the bursts \(surfaces.total())")
        await TrackpadMoves.swipe(from: page, to: page, steps: 1)
        await ctx.sleep(0.6)
        ctx.capture(w, "title-pill-rest-\(on ? "url" : "title")")
      }
      ctx.expect(ran == planned, "every burst ran from a pill at rest", "\(ran) of \(planned)")
      ctx.expect(stuck.isEmpty, "the pill is at rest once a swipe has left it, after every burst",
                 "\(stuck.count) stuck: " + stuck.joined(separator: "; "))
    }
  }
}

/// The AppKit surfaces in the top bar that report a hover (`TopBarTrackingNSView`s: the title's handle, back and forward,
/// the strip), read by name and reflection, as the AppKit app has none of them: whether each says it's hovered, whether
/// the pointer is on it, and how often its tracking area was made anew (AppKit sends no exit for one taken away).
@MainActor private final class PillHoverSurfaces {
  private weak var window: NSWindow?
  private var seen: [ObjectIdentifier: ObjectIdentifier] = [:]
  private var swapsTotal: [String: Int] = [:]
  private var swapsMark: [String: Int] = [:]

  init(_ window: NSWindow) {
    self.window = window
    sample()
  }

  private var views: [NSView] {
    guard let root = window?.contentView?.superview ?? window?.contentView else { return [] }
    var found: [NSView] = []
    func walk(_ v: NSView) {
      if Self.reflected(v, "isHovering") != nil, String(describing: type(of: v)).contains("NSView") { found.append(v) }
      v.subviews.forEach(walk)
    }
    walk(root)
    return found
  }

  private static func reflected(_ value: Any, _ label: String) -> Any? {
    var mirror: Mirror? = Mirror(reflecting: value)
    while let m = mirror {
      if let child = m.children.first(where: { $0.label == label }) { return child.value }
      mirror = m.superclassMirror
    }
    return nil
  }

  private func name(_ v: NSView) -> String { String(describing: type(of: v)) }

  private func area(of v: NSView) -> NSTrackingArea? {
    v.trackingAreas.first { $0.owner === v && $0.options.contains(.mouseEnteredAndExited) }
  }

  func sample() {
    for v in views {
      guard let a = area(of: v) else { continue }
      let key = ObjectIdentifier(v), id = ObjectIdentifier(a)
      if let was = seen[key], was != id {
        swapsTotal[name(v), default: 0] += 1
        swapsMark[name(v), default: 0] += 1
      }
      seen[key] = id
    }
  }

  func mark() {
    sample()
    swapsMark = [:]
  }

  private func counts(_ c: [String: Int]) -> String {
    c.isEmpty ? "no tracking area made anew" : "tracking areas made anew: " + c.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)×" }.joined(separator: ", ")
  }
  func sinceMark() -> String { counts(swapsMark) }
  func total() -> String { counts(swapsTotal) }

  /// Each surface that says it's hovered, or is under the pointer; "none" when no AppKit surface thinks so.
  func describe() -> String {
    guard let window else { return "no window" }
    let pointer = window.mouseLocationOutsideOfEventStream
    let lines = views.compactMap { v -> String? in
      let hovering = Self.reflected(v, "isHovering") as? Bool ?? false
      let inside = v.bounds.contains(v.convert(pointer, from: nil))
      guard hovering || inside else { return nil }
      return "\(name(v)) at \(v.convert(v.bounds, to: nil)) says hovered \(hovering), pointer on it \(inside)"
    }
    return "pointer at \(pointer): " + (lines.isEmpty ? "no AppKit surface hovered or under it" : lines.joined(separator: "; "))
  }
}

/// A trackpad's moves: HID-level, one every 8 ms along the line (screen points, origin bottom left), each going through
/// the window server as a person's would, the app not waited for between them.
@MainActor private enum TrackpadMoves {
  static let source = CGEventSource(stateID: .hidSystemState)
  static func swipe(from a: NSPoint, to b: NSPoint, steps: Int, each: (() -> Void)? = nil) async {
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    for i in 1...max(1, steps) {
      let f = CGFloat(i) / CGFloat(max(1, steps))
      let p = CGPoint(x: a.x + (b.x - a.x) * f, y: top - (a.y + (b.y - a.y) * f))
      CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
      try? await Task.sleep(nanoseconds: 8_000_000)
      each?()
    }
  }
}
