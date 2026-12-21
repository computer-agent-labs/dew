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
      await ctx.sleep(0.25)
      var stuck: [String] = []
      // Bursts that ran from a pill at rest: one that starts hovered tests nothing, so all of them must run.
      var ran = 0, planned = 0
      for (look, on) in [("website name on", true), ("website name off", false)] {
        let what = "full width (\(Int(w.frame.width)) pt), \(look)"
        app.preferences.showURLInTitleBar = on
        await ctx.sleep(0.25)
        let pill = try ctx.unwrap(pillFrame(), "\(what): the title pill")
        let surfaces = PillHoverSurfaces(w)
        let toScreen = { (p: NSPoint) in w.convertPoint(toScreen: p) }
        let page = toScreen(NSPoint(x: pill.midX, y: pill.minY - 60))
        let center = toScreen(NSPoint(x: pill.midX, y: pill.midY))
        let above = toScreen(NSPoint(x: pill.midX, y: w.frame.height + 12))
        let topStrip = toScreen(NSPoint(x: pill.midX + 10, y: (pill.maxY + w.frame.height) / 2))

        // Real moves reach the hover: onto the pill at a trackpad's pace, then still.
        await TrackpadMoves.swipe(from: page, to: page, steps: 1)
        _ = await ctx.poll(timeout: 1, interval: 0.02) { !hovered() }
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
            _ = await ctx.poll(timeout: 0.4, interval: 0.02) { !hovered() }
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
            // Past HoverIntentTiming.reaction (0.16 s) so a stuck hover-intent timer would have fired by now.
            await ctx.sleep(0.28)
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
        await ctx.sleep(0.25)
        ctx.capture(w, "title-pill-rest-\(on ? "url" : "title")")
      }
      ctx.expect(ran == planned, "every burst ran from a pill at rest", "\(ran) of \(planned)")
      ctx.expect(stuck.isEmpty, "the pill is at rest once a swipe has left it, after every burst",
                 "\(stuck.count) stuck: " + stuck.joined(separator: "; "))
    }

    s.test("topbar: the title's hover area runs from reload through copy link, the project's button and copy link inside it, in the main window and in a mini-window, one look in both",
           timeout: 180, requires: PixelTopBar.requires) { ctx in
      let sc = try await PixelTopBar.scene(ctx, try ctx.fixture("/nav/a.html"))
      _ = try await sc.browser.evaluateJavaScript("history.pushState({}, '', '/nav/a.html?step=2')")
      try await ctx.waitUntil("back shows", timeout: 3) { E2EViewFrames.frame("topbar.back", in: sc.w) != nil }
      let id = sc.tab.id.uuidString
      await TitleBarArea.check(ctx, sc.w, prefix: "topbar", titleID: "topbar.title.\(id)", shots: "main",
                               region: Metrics.topBarHeight + 9, app: sc.app, park: { await PixelTopBar.park(sc) })
      // The sidebar hidden: the plate moves with the band's buttons, the title still in its middle.
      let floating = sc.app.layout.leftPanelFloatingEnabled
      sc.app.layout.showLeftPanel = false
      await ctx.sleep(0.8)
      await TitleBarArea.check(ctx, sc.w, prefix: "topbar", titleID: "topbar.title.\(id)", shots: "main-sidebar-hidden",
                               region: Metrics.topBarHeight + 9, app: sc.app, park: { await PixelTopBar.park(sc) })
      sc.app.layout.leftPanelFloatingEnabled = floating
      sc.app.layout.showLeftPanel = true
      await ctx.sleep(0.8)

      await sc.d.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("mini-window open", timeout: 3) { sc.d.e2eMiniWindow(tabID: id) != nil }
      let mini = try ctx.unwrap(sc.d.e2eMiniWindow(tabID: id), "mini-window")
      ctx.env.registerOwnWindow(mini)
      ctx.onCleanup { (NSApp.delegate as? AppDelegate)?.appState?.effects.returnFromMiniWindow(sc.tab) }
      mini.setContentSize(NSSize(width: 900, height: 600))
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("the mini-window's title", timeout: 3) { E2EViewFrames.frame("miniWindow.titleArea", in: mini) != nil }
      await TitleBarArea.check(ctx, mini, prefix: "miniWindow", titleID: "miniWindow.title.\(id)", shots: "mini",
                               region: MiniWindowHeader.height + 9, app: sc.app, park: {
        await E2EInput.hover(to: NSPoint(x: mini.frame.width / 2, y: 120), in: mini)
      })
    }
  }
}

/// The title's plate in a title bar (the main window's or a mini-window's): from reload's right edge through copy link's
/// end, the title's zone up to the local project's button (or copy link), lit from a spot just after reload as from the
/// words, and still lit with copy link hovered; the page's other buttons after copy link; the title centered in the
/// plate. The bar captured at rest, the
/// title hovered and copy link hovered, light and dark, as `titlebar-<shots>-<state>-<appearance>`.
@MainActor private enum TitleBarArea {
  static func check(_ ctx: E2EContext, _ w: NSWindow, prefix: String, titleID: String, shots: String, region: CGFloat,
                    app: AppState, park: () async -> Void) async {
    @MainActor func frame(_ id: String) -> NSRect? { E2EViewFrames.frame(id, in: w) }
    // The window's title pills (the main row's, a mini-window's), found in its views.
    @MainActor func pills(_ view: NSView) -> [TitlePill] { ((view as? TitlePill).map { [$0] } ?? []) + view.subviews.flatMap(pills) }
    @MainActor func lit() -> Bool { pills(w.contentView?.superview ?? NSView()).contains { $0.isTitleHovered } }
    @MainActor func plateLit() -> Bool { pills(w.contentView?.superview ?? NSView()).contains { $0.isPlateLit } }
    @MainActor func shoot(_ state: String) async {
      guard E2EShots.enabled else { return }
      for scheme in PixelTopBar.appearances {
        app.colorScheme = scheme
        await ctx.sleep(0.35)
        guard let image = PixelScreen.image(w) else { ctx.log("titlebar-\(shots)-\(state): no image"); continue }
        let scale = CGFloat(image.width) / w.frame.width
        let crop = CGRect(x: 0, y: 0, width: CGFloat(image.width), height: (region * scale).rounded())
        if let cut = image.cropping(to: crop), let png = E2ECapture.pngData(cut) {
          _ = ctx.attach(png, name: "titlebar-\(shots)-\(state)-\(scheme.rawValue).png")
        }
      }
      app.colorScheme = .light
      await ctx.sleep(0.2)
    }
    await park()
    if !E2EShots.enabled {
      // Wait for async local-project discovery on local pages, then for reload/link/titleArea frames to stabilize
      // with no active `dew.*` pill animations (matching what `shoot("rest")` previously waited out).
      if prefix == "topbar", app.localProjects.isOn,
         let url = app.displayedPrimaryTab?.url, url.host == "127.0.0.1" || url.host == "localhost" {
        _ = await ctx.poll(timeout: 1.5, interval: 0.05) { app.localProjects.found(for: url) != nil }
      }
      @MainActor func pillAnimating() -> Bool {
        func hasDewKey(_ layer: CALayer) -> Bool {
          if let keys = layer.animationKeys(), keys.contains(where: { $0.hasPrefix("dew.") }) { return true }
          return (layer.sublayers ?? []).contains(where: hasDewKey)
        }
        return pills(w.contentView?.superview ?? NSView()).contains { $0.layer.map(hasDewKey) == true }
      }
      @MainActor func snapshot() -> (NSRect, NSRect, NSRect)? {
        guard let r = frame("\(prefix).button.arrow.clockwise"),
              let l = [frame("\(prefix).localProject"), frame("\(prefix).button.link")].compactMap({ $0 }).min(by: { $0.minX < $1.minX }),
              let a = frame("\(prefix).titleArea") else { return nil }
        return (r, l, a)
      }
      var last: (NSRect, NSRect, NSRect)?
      var stable = 0
      _ = await ctx.poll(timeout: 2, interval: 0.05) {
        guard !pillAnimating(), let now = snapshot() else { last = nil; stable = 0; return false }
        if let prev = last, prev.0 == now.0, prev.1 == now.1, prev.2 == now.2 {
          stable += 1
          return stable >= 3
        }
        last = now
        stable = 0
        return false
      }
    }
    await shoot("rest")
    // Read once the bar has settled (the workspace's extensions and a local page's project button come in after load).
    let reload = frame("\(prefix).button.arrow.clockwise")
    // Copy link, or the local project's button before it (the fixtures' server is a local project's).
    let link = [frame("\(prefix).localProject"), frame("\(prefix).button.link")].compactMap { $0 }.min { $0.minX < $1.minX }
    let area = frame("\(prefix).titleArea")
    let detail = "reload \(reload.map(NSStringFromRect) ?? "none"), first right-hand button \(link.map(NSStringFromRect) ?? "none"), "
      + "title area \(area.map(NSStringFromRect) ?? "none")"
    ctx.log("\(shots): \(detail)")
    // The title hovered in its middle, as most hovers are.
    if let area {
      await E2EInput.hover(to: NSPoint(x: area.midX, y: area.midY), in: w)
      _ = await ctx.poll(timeout: 2) { lit() }
      if E2EShots.enabled { await ctx.sleep(0.3) }
      await shoot("hover")
      await park()
      _ = await ctx.poll(timeout: 2) { !lit() }
    }
    guard let reload, let link, let area else {
      ctx.expect(false, "\(shots): reload, copy link and the title's area all show at rest", detail)
      return
    }
    ctx.expect(abs(area.minX - reload.maxX) <= Metrics.topBarPlateGap + 0.5, "\(shots): the title's area starts at reload's right edge", detail)
    // The title (the workspace, favicon and words) centered in the plate, from the title's area through copy link's end,
    // while it has room to be.
    if let title = frame(titleID), let copy = frame("\(prefix).button.link"), title.width < area.width - 40 {
      let plate = (area.minX + copy.maxX) / 2
      ctx.expect(abs(title.midX - plate) <= 1, "\(shots): the title centered in the plate",
                 "title \(NSStringFromRect(title)), plate's middle \(plate)")
    }
    ctx.expect(abs(link.minX - area.maxX) <= Metrics.topBarPlateGap + 0.5,
               "\(shots): the title's area ends at the first right-hand button's left edge (copy link's)", detail)
    // Just after reload, well away from the words.
    await E2EInput.hover(to: NSPoint(x: area.minX + 6, y: area.midY), in: w)
    let near = await ctx.poll(timeout: 2) { lit() }
    ctx.expect(near, "\(shots): the title lights from just after reload", detail)
    if E2EShots.enabled { await ctx.sleep(0.3) }
    await shoot("hover-near-reload")
    // Lit, the bar may take in more buttons on its right (the extensions'): the zone as it is now.
    let litArea = frame("\(prefix).titleArea") ?? area
    await park()
    _ = await ctx.poll(timeout: 2) { !lit() }
    await E2EInput.hover(to: NSPoint(x: litArea.maxX - 6, y: litArea.midY), in: w)
    let nearLink = await ctx.poll(timeout: 2) { lit() }
    ctx.expect(nearLink, "\(shots): and from just before the first right-hand button", "\(detail); lit \(NSStringFromRect(litArea))")
    await park()
    _ = await ctx.poll(timeout: 2) { !plateLit() }
    // Copy link hovered: its own hover, the plate still lit around it, the title not taking the click.
    if let copy = frame("\(prefix).button.link") {
      await E2EInput.hover(to: NSPoint(x: copy.midX, y: copy.midY), in: w)
      let onPlate = await ctx.poll(timeout: 2) { plateLit() }
      ctx.expect(onPlate && !lit(), "\(shots): copy link hovered keeps the plate lit, the title's zone not hovered",
                 "plate lit \(onPlate), title hovered \(lit())")
      if E2EShots.enabled { await ctx.sleep(0.3) }
      await shoot("hover-copy-link")
      // The page's other buttons in the pill (the "…" of folded ones) come after copy link, outside the plate.
      if let more = frame(prefix == "topbar" ? "topbar.overflow.titleBar" : "\(prefix).overflow.titleBar") {
        ctx.expect(more.minX >= copy.maxX - 0.5, "\(shots): \"…\" after copy link", "\(NSStringFromRect(more)) vs \(NSStringFromRect(copy))")
      }
      await park()
    } else {
      ctx.expect(false, "\(shots): copy link shows", detail)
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
      E2ERealInput.post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
      try? await Task.sleep(nanoseconds: 8_000_000)
      each?()
    }
  }
}
