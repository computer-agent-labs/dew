#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Pixel sweep, the top bar's area: every state of the top bar and the title pill, driven
/// through the app's own commands and posted pointer moves and captured the same way every run. Each capture is named
/// `pixel/topbar/<surface>/<state>/<appearance>` and is the top bar's strip (the window's top 55 pt: the bar and 6 pt
/// of the page card) unless it says otherwise, so the sidebar's rows and the page below don't count here. Window 1200 ×
/// 760, fixed workspace and page names, no times shown. Compares nothing itself: a pixel diff
/// does, on the two runs' artifacts.
final class PixelTopBarSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-topbar", explicitOnly: true) { s in
      s.summary = "Pixel sweep: the top bar and title pill in every state, light and dark, for a pixel diff."
      PixelTopBar.add(s)
    }, E2ESuite("pixel-topbar-hover", explicitOnly: true) { s in
      s.summary = "Pixel sweep guard: a top-bar button's hover follows the posted pointer, not the real one left on it."
      PixelTopBar.addHoverGuard(s)
    }]
  }
}

@MainActor
enum PixelTopBar {
  static let size = NSSize(width: 1200, height: 760)
  static let appearances: [ColorSchemeSetting] = [.light, .dark]
  static let requires: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures, .realEngine, .captures]

  enum Region { case strip, window, card, top(CGFloat), bottom(CGFloat), rect(NSRect) }

  struct Scene {
    let d: any E2EShellDriving
    let w: NSWindow
    let app: AppState
    let tab: BrowserTab
    let browser: any BrowserHandle
    let tree: E2ETree
  }

  /// A fresh workspace "Pixel" with one page at `url`, shown, in a 1200 × 760 window with the standard buttons;
  /// everything it changes is put back when the test ends.
  static func scene(_ ctx: E2EContext, _ url: URL, waitLoaded: Bool = true) async throws -> Scene {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    E2ECommandDriver.system?.env.modals.dismiss()
    let frame = w.frame
    let scheme = app.preferences.colorScheme
    let layout = app.preferences.buttonLayout
    let showsURL = app.preferences.showURLInTitleBar
    ctx.onCleanup {
      E2ECommandDriver.system?.env.modals.dismiss()
      app.buttonEditing.done()
      app.preferences.buttonLayout = layout
      app.preferences.showURLInTitleBar = showsURL
      app.colorScheme = scheme
      w.setFrame(frame, display: true)
    }
    app.preferences.buttonLayout = .standard
    app.preferences.showURLInTitleBar = false
    app.colorScheme = .light
    try await PixelScreen.moveToTwoX(w, ctx)
    w.setContentSize(size)
    let tree = try await ctx.workspace(d, "Pixel", tree: [("page", [])], urls: [url])
    // The harness's workspace names carry a random number; the sidebar and the breadcrumb would show it.
    if let ws = UUID(uuidString: tree.ws).flatMap({ app.library.workspace(withID: $0) }) { ws.title = "Pixel" }
    try await ctx.clickRow(d, w, tree["page"])
    let browser = try await ctx.readyBrowser(d, w, tree["page"], fixtureReady: waitLoaded)
    let tab = try ctx.unwrap(UUID(uuidString: tree["page"]).flatMap { app.library.tab(withID: $0) }, "page")
    if waitLoaded {
      try await ctx.waitUntil("the page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
    }
    if app.localProjects.isOn, url.host == "127.0.0.1" || url.host == "localhost" {
      _ = await ctx.poll(timeout: 2, interval: 0.05) {
        app.localProjects.found(for: url) != nil && E2EViewFrames.frame("topbar.localProject", in: w) != nil
      }
    }
    let sc = Scene(d: d, w: w, app: app, tab: tab, browser: browser, tree: tree)
    await park(sc)
    return sc
  }

  /// The pointer on the page, well below the bar: nothing in the bar is hovered.
  static func park(_ sc: Scene) async {
    let page = sc.browser.view.convert(sc.browser.view.bounds, to: nil)
    await E2EInput.hover(to: NSPoint(x: page.midX, y: page.minY + 60), in: sc.w)
  }

  static func center(_ ctx: E2EContext, _ id: String, in w: NSWindow) throws -> NSPoint {
    let f = try ctx.unwrap(E2EViewFrames.frame(id, in: w), id)
    return NSPoint(x: f.midX, y: f.midY)
  }

  /// The pointer onto `id`, until the window shows it hovered: a posted move doesn't always reach the view (seen on one
  /// test Mac: no hover all run), so it steps off and on again, up to four times.
  static func hover(_ ctx: E2EContext, _ sc: Scene, _ id: String) async throws {
    let p = try center(ctx, id, in: sc.w)
    let before = PixelScreen.image(sc.w)
    for attempt in 0..<4 {
      await E2EInput.hover(to: NSPoint(x: p.x + (attempt.isMultiple(of: 2) ? 0 : 1), y: p.y), in: sc.w)
      let changed = await ctx.poll(timeout: 1.5, interval: 0.08) {
        guard let a = before, let b = PixelScreen.image(sc.w) else { return false }
        return !E2ESettledCapture.same(a, b)
      }
      if changed { return }
      await park(sc)
      await ctx.sleep(0.2)
    }
    ctx.log("hover on \(id): the window didn't change")
  }

  /// The region's rect in window points (bottom-left origin).
  static func rect(_ region: Region, _ sc: Scene) -> NSRect {
    let h = sc.w.frame.height, wd = sc.w.frame.width
    let page = sc.browser.view.convert(sc.browser.view.bounds, to: nil)
    switch region {
    case .window: return NSRect(x: 0, y: 0, width: wd, height: h)
    // The top bar plus 9 pt of the card under it (fixed from Metrics.topBarHeight, not from the page's view).
    case .strip:
      let stripH = Metrics.topBarHeight + 9
      return NSRect(x: 0, y: h - stripH, width: wd, height: stripH)
    case .card: return page.insetBy(dx: -14, dy: -14).intersection(NSRect(x: 0, y: 0, width: wd, height: h))
    case .top(let height):
      let clamped = min(h, max(1, height))
      return NSRect(x: 0, y: h - clamped, width: wd, height: clamped)
    case .bottom(let height):
      let clamped = min(h, max(1, height))
      return NSRect(x: 0, y: 0, width: wd, height: clamped)
    case .rect(let r):
      return r.intersection(NSRect(x: 0, y: 0, width: wd, height: h))
    }
  }

  /// `region` cropped from the window's own pixels, as a `CGImage`.
  static func grabImage(_ sc: Scene, _ region: Region) -> CGImage? {
    guard let image = PixelScreen.image(sc.w) else { return nil }
    let r = rect(region, sc)
    let scale = CGFloat(image.width) / sc.w.frame.width
    let crop = CGRect(x: r.minX * scale, y: (sc.w.frame.height - r.maxY) * scale, width: r.width * scale, height: r.height * scale).integral
    return image.cropping(to: crop)
  }

  /// `region` cropped from the window's own pixels, as PNG bytes.
  static func grab(_ sc: Scene, _ region: Region) -> (Data, Int, Int)? {
    guard let cut = grabImage(sc, region), let png = E2ECapture.pngData(cut) else { return nil }
    return (png, cut.width, cut.height)
  }

  /// One capture of `region` as `name`, once it has settled: two grabs 0.1 s apart byte-equal (a hover's spring, a
  /// fade), at most ~2.5 s, so of two runs' captures one never catches it mid-motion and the other at rest.
  static func shot(_ ctx: E2EContext, _ sc: Scene, _ name: String, _ region: Region = .strip, settles: Bool = true) async {
    var last = grabImage(sc, region)
    var settled = false
    for _ in 0..<(settles ? 25 : 0) {
      await ctx.sleep(0.1)
      let next = grabImage(sc, region)
      if let a = last, let b = next, E2ESettledCapture.same(a, b) {
        last = b
        settled = true
        break
      }
      last = next
    }
    guard let cut = last, let png = E2ECapture.pngData(cut) else { ctx.log("capture \(name): no image"); return }
    _ = ctx.attach(png, name: E2EContext.slug(name) + ".png")
    ctx.log("captured \(name) \(cut.width)x\(cut.height)\(settled ? "" : " (still changing)")")
  }

  /// Another of our windows (a popover's), whole, once it has settled (as `shot`).
  static func windowShot(_ ctx: E2EContext, _ window: NSWindow, _ name: String) async {
    var last = PixelScreen.image(window)
    var settled = false
    for _ in 0..<25 {
      await ctx.sleep(0.1)
      let next = PixelScreen.image(window)
      if let a = last, let b = next, E2ESettledCapture.same(a, b) {
        last = b
        settled = true
        break
      }
      last = next
    }
    guard let image = last, let png = E2ECapture.pngData(image) else { ctx.log("capture \(name): no image"); return }
    _ = ctx.attach(png, name: E2EContext.slug(name) + ".png")
    ctx.log("captured \(name) (window)\(settled ? "" : " (still changing)")")
  }

  /// Focus mode's button hovered (the real pointer warped onto it), then a move to the page posted with the real
  /// pointer left on the button: the button is back at rest, as a person's move off it leaves it. The hover follows the
  /// events: it once went by the hardware pointer and stayed lit (the ◎ in "Your buttons"' own-new-page
  /// and editor captures was its hovered look, 237 / 241 px).
  static func addHoverGuard(_ s: E2ESuite) {
    s.test("topbar: a hovered button lets go on a move off it, the real pointer still on it", timeout: 90, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      let id = "topbar.focusMode"
      let frame = try ctx.unwrap(E2EViewFrames.frame(id, in: sc.w), id)
      @MainActor func button() -> Data? {
        guard let image = PixelScreen.image(sc.w) else { return nil }
        let scale = CGFloat(image.width) / sc.w.frame.width
        let r = frame.insetBy(dx: -4, dy: -4)
        let crop = CGRect(x: r.minX * scale, y: (sc.w.frame.height - r.maxY) * scale, width: r.width * scale, height: r.height * scale).integral
        return image.cropping(to: crop).flatMap { E2ECapture.pngData($0) }
      }
      @MainActor func settled() async -> Data? {
        var last = button()
        for _ in 0..<20 {
          await ctx.sleep(0.15)
          let next = button()
          if next == last { return next }
          last = next
        }
        return last
      }
      let rest = try ctx.unwrap(await settled(), "the button at rest")
      try await hover(ctx, sc, id)
      let hovered = try ctx.unwrap(await settled(), "the button hovered")
      guard hovered != rest else { try ctx.envBlocked("the hover didn't take (the pointer can't reach the bar here)") }
      let page = sc.browser.view.convert(sc.browser.view.bounds, to: nil)
      await E2EInput.move(to: NSPoint(x: page.midX, y: page.minY + 60), in: sc.w)
      await ctx.sleep(0.6)
      let after = try ctx.unwrap(await settled(), "the button after the move")
      _ = ctx.attach(rest, name: "pixel-topbar-hover-guard-rest.png")
      _ = ctx.attach(hovered, name: "pixel-topbar-hover-guard-hovered.png")
      _ = ctx.attach(after, name: "pixel-topbar-hover-guard-after.png")
      ctx.log("hover guard: after the posted move the button is \(after == rest ? "at rest" : after == hovered ? "still hovered" : "neither at rest nor hovered")")
      await park(sc)
      ctx.expect(after == rest, "focus mode's button is at rest after a posted move off it (the real pointer still on it)")
    }
  }

  /// `surface/state` in light and dark, `settle` seconds after each change of appearance.
  static func shoot(_ ctx: E2EContext, _ sc: Scene, _ surface: String, _ state: String, _ region: Region = .strip,
                    settle: Double = 0.45) async {
    // The pill's and the title's frames, so a difference can be read as a layout one.
    @MainActor func f(_ id: String) -> String { E2EViewFrames.frame(id, in: sc.w).map { "\($0)" } ?? "none" }
    ctx.log("frames \(surface)/\(state): titleBar \(f("topbar.titleBar")) title \(f("topbar.title.\(sc.tab.id.uuidString)")) side \(f("topbar.side.titleBar"))")
    for scheme in appearances {
      sc.app.colorScheme = scheme
      await ctx.sleep(settle)
      await shot(ctx, sc, "pixel/topbar/\(surface)/\(state)/\(scheme.rawValue)", region)
    }
    sc.app.colorScheme = .light
    await ctx.sleep(0.15)
  }

  static func add(_ s: E2ESuite) {
    s.test("topbar: the bar at rest, the left segment's buttons hovered, a stoplight hovered, the window not key", timeout: 120, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      await shoot(ctx, sc, "bar", "rest")
      // Each button's frame and the drawn layers in it, to the thousandth (the glyphs sat a device pixel off the
      // reference capture at 2x, not at 1x).
      for id in ["topbar.sidebarToggle", "topbar.dewAgent", "topbar.focusMode", "topbar.splitScreen"] {
        ctx.log("bar layout \(Int(sc.w.backingScaleFactor))x \(PixelLayers.frameLine(id, in: sc.w))")
        if let r = E2EViewFrames.frame(id, in: sc.w) {
          for line in PixelLayers.layers(in: sc.w, rect: r) { ctx.log("bar layout   \(id) \(line)") }
        }
      }
      try await hover(ctx, sc, "topbar.sidebarToggle")
      await shoot(ctx, sc, "sidebar-toggle", "hover")
      // The close light: horizontally `stoplightCenterInset` in, vertically centered on the top bar row.
      let lightY = Metrics.appMargin + (Metrics.topBarHeight - Metrics.appMargin) / 2 - Metrics.topBarRowLift
      await E2EInput.hover(to: NSPoint(x: Metrics.stoplightCenterInset, y: sc.w.frame.height - lightY), in: sc.w)
      await shoot(ctx, sc, "stoplights", "close-hover")
      await park(sc)
      // Another window takes key: the stoplights go gray.
      let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
      other.isReleasedWhenClosed = false
      other.setFrameOrigin(NSPoint(x: sc.w.frame.maxX + 400, y: sc.w.frame.minY))
      other.makeKeyAndOrderFront(nil)
      ctx.onCleanup { other.orderOut(nil) }
      try? await ctx.waitUntil("the other window is key", timeout: 2) { !sc.w.isKeyWindow }
      await shoot(ctx, sc, "bar", "window-not-key")
      other.orderOut(nil)
      sc.w.makeKeyAndOrderFront(nil)
      try? await ctx.waitUntil("the main window is key again", timeout: 2) { sc.w.isKeyWindow }
    }

    s.test("topbar: the band in Magic over a red page", timeout: 90, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/theme/red.html"))
      sc.app.colorScheme = .magic
      try? await ctx.waitUntil("the band takes the page's red", timeout: 8) {
        guard case .solid(let c)? = sc.tab.liveState.toolbarAppearance else { return false }
        return c.r > 0.9 && c.g < 0.1 && c.b < 0.1
      }
      await ctx.sleep(1)
      await shot(ctx, sc, "pixel/topbar/bar/rest/magic-red")
    }

    s.test("topbar: back, then back and forward, hovered and held", timeout: 120, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      let next = try ctx.fixture("/nav/b.html")
      _ = try await ctx.js(sc.browser, "(location.href = '\(next.absoluteString)', true)")
      try await ctx.waitUntil("on page b, back shown", timeout: 10) {
        sc.tab.url?.lastPathComponent == "b.html" && sc.tab.liveState.loadState == .loaded(nil)
          && E2EViewFrames.frame("topbar.back", in: sc.w) != nil
      }
      await park(sc)
      await shoot(ctx, sc, "back", "shown")
      try await hover(ctx, sc, "topbar.back")
      await shoot(ctx, sc, "back", "hover")
      // Held (light only: held past 0.5 s it opens the history menu), then let go: back to a, forward shows.
      let gesture = await E2EDragGesture.begin(at: try center(ctx, "topbar.back", in: sc.w), in: sc.w, hold: 0.05)
      await ctx.sleep(0.25)
      // At once: held past 0.5 s, back opens its history menu, whose tracking holds the app.
      await shot(ctx, sc, "pixel/topbar/back/held/light", settles: false)
      await gesture.release()
      if !(await ctx.poll(timeout: 3, { sc.tab.url?.lastPathComponent == "a.html" })) {
        ctx.log("the release didn't go back: history.back()")
        _ = try? await ctx.js(sc.browser, "(history.back(), true)")
      }
      try await ctx.waitUntil("back on page a, forward shown", timeout: 10) {
        sc.tab.url?.lastPathComponent == "a.html" && E2EViewFrames.frame("topbar.forward", in: sc.w) != nil
      }
      await park(sc)
      await shoot(ctx, sc, "back-forward", "shown")
      try await hover(ctx, sc, "topbar.forward")
      await shoot(ctx, sc, "forward", "hover")
    }

    s.test("topbar: the title pill hovered, its reload and copy link hovered, the title held, editing the address", timeout: 120, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      try await hover(ctx, sc, "topbar.titleBar")
      try await ctx.waitUntil("reload shows on the hovered pill", timeout: 3) {
        E2EViewFrames.frame("topbar.button.arrow.clockwise", in: sc.w) != nil
      }
      await shoot(ctx, sc, "pill", "hover")
      try await hover(ctx, sc, "topbar.button.arrow.clockwise")
      await shoot(ctx, sc, "reload", "hover")
      if E2EViewFrames.frame("topbar.button.link", in: sc.w) != nil {
        try await hover(ctx, sc, "topbar.button.link")
        await shoot(ctx, sc, "copy-link", "hover")
      } else {
        ctx.log("no topbar.button.link frame: copy-link/hover not captured")
      }
      let titleID = "topbar.title.\(sc.tab.id.uuidString)"
      let title = E2EViewFrames.frame(titleID, in: sc.w) != nil ? titleID : "topbar.titleBar"
      await E2EInput.hover(to: try center(ctx, title, in: sc.w), in: sc.w)
      await ctx.sleep(0.6)
      let gesture = await E2EDragGesture.begin(at: try center(ctx, title, in: sc.w), in: sc.w, hold: 0.05)
      await ctx.sleep(0.3)
      await shot(ctx, sc, "pixel/topbar/title/held/light", settles: false)
      await gesture.release()
      let env = try ctx.unwrap(sc.app.commandSystem?.env, "command environment")
      try? await ctx.waitUntil("the command bar edits the address", timeout: 4) { env.modals.isPresented }
      await shoot(ctx, sc, "editing", "open", .window, settle: 1.0)
      env.modals.dismiss()
    }

    s.test("topbar: the pill while the page loads (Stop)", timeout: 90, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      ctx.onCleanup { sc.app.runtime.stop(sc.tab) }
      let hang = try ctx.fixture("/hang")
      _ = try? await ctx.js(sc.browser, "(setTimeout(() => { location.href = '\(hang.absoluteString)' }, 10), true)")
      try await ctx.waitUntil("the page loads (Stop)", timeout: 8) { sc.tab.liveState.displaysLoading }
      try await hover(ctx, sc, "topbar.titleBar")
      try await ctx.waitUntil("Stop shows on the hovered pill", timeout: 3) { E2EViewFrames.frame("topbar.button.xmark", in: sc.w) != nil }
      await shoot(ctx, sc, "pill", "loading-hover")
      try await hover(ctx, sc, "topbar.button.xmark")
      await shoot(ctx, sc, "stop", "hover")
    }

    s.test("topbar: the pill showing the website address, at rest and hovered", timeout: 90, requires: requires) { ctx in
      // Not a fixture: their port changes each run and would show. The page never loads (its error card is below the strip).
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      _ = try? await ctx.js(sc.browser, "(setTimeout(() => { location.href = 'http://pixel.invalid/docs/page?id=7#top' }, 10), true)")
      try? await ctx.waitUntil("on the address", timeout: 10) { sc.tab.url?.host == "pixel.invalid" }
      sc.app.preferences.showURLInTitleBar = true
      try? await ctx.waitUntil("the load ended", timeout: 15) { !sc.tab.liveState.displaysLoading }
      await ctx.sleep(1)
      await park(sc)
      await shoot(ctx, sc, "address", "rest")
      try await hover(ctx, sc, "topbar.titleArea")
      await shoot(ctx, sc, "address", "hover")
    }

    // Background: posted moves and the window's own capture need no front (no key presses, no focus).
    s.test("topbar: the pill showing a website address with a port, at rest and hovered",
           timeout: 120, requires: requires.subtracting([.foreground])) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      sc.app.preferences.showURLInTitleBar = true
      // Not loaded (nothing answers there): the address stays, its error card below the strip. The scheme's own port
      // first, to log what the engine commits for it.
      for (surface, address, shown) in [("address-default-port", "http://pixel.invalid:80/docs/page", false),
                                        ("address-port", "http://pixel.invalid:8080/docs/page?id=7#top", true),
                                        ("address-ipv6-port", "http://[::1]:9/docs/page", true)] {
        sc.app.runtime.navigate(sc.tab, to: try ctx.unwrap(URL(string: address), address))
        // A load that fails at once can be over before a poll sees it start.
        _ = await ctx.poll(timeout: 3, interval: 0.05) { sc.tab.liveState.displaysLoading }
        try? await ctx.waitUntil("the load ended", timeout: 15) { !sc.tab.liveState.displaysLoading }
        ctx.log("\(surface): the page's address \(sc.tab.url?.absoluteString ?? "none")")
        guard shown else { continue }
        await ctx.sleep(1)
        await park(sc)
        await shoot(ctx, sc, surface, "rest")
        try await hover(ctx, sc, "topbar.titleArea")
        await shoot(ctx, sc, surface, "hover")
        await park(sc)
      }
    }

    s.test("topbar: the workspace breadcrumb with the sidebar hidden, at rest and with the title hovered", timeout: 90, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      // Not "Pixel": a breadcrumb once cut that one name to "Pi…" with room to spare (its crumb measured 58 pt where
      // every other name measures its words + 37; reproduced alone on a test Mac). "Work" compares the layout.
      if let ws = UUID(uuidString: sc.tree.ws).flatMap({ sc.app.library.workspace(withID: $0) }) { ws.title = "Work" }
      let env = try ctx.unwrap(sc.app.commandSystem?.env, "command environment")
      env.run(.toggleLeftPanel)
      ctx.onCleanup { if !sc.app.layout.showLeftPanel { env.run(.toggleLeftPanel) } }
      try await ctx.waitUntil("the sidebar hidden", timeout: 3) { !sc.app.layout.showLeftPanel }
      await ctx.sleep(0.8)
      await park(sc)
      await shoot(ctx, sc, "breadcrumb", "rest")
      try await hover(ctx, sc, "topbar.titleArea")
      await shoot(ctx, sc, "breadcrumb", "title-hover")
    }

    s.test("topbar: a field focused in the page: the focus indicator and the typing look over the card", timeout: 90, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/keyboard/typing.html"), waitLoaded: false)
      _ = try await ctx.waitForJS(sc.browser, "window.__ready === true", timeout: 15)
      // No caret: its blink would make every capture differ.
      _ = try await ctx.js(sc.browser, "(() => { const s = document.createElement('style'); s.textContent = '* { caret-color: transparent !important }'; document.head.appendChild(s); return true })()")
      try await ctx.focusField("plain", in: sc.browser, window: sc.w)
      try await ctx.waitUntil("the field focused", timeout: 4) { sc.browser.state.isEditableFocused }
      await ctx.sleep(0.8)
      await shoot(ctx, sc, "focus-indicator", "typing")
      await shoot(ctx, sc, "typing-look", "focused", .card)
    }

    s.test("topbar: an incognito page's pill", timeout: 90, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      let app = sc.app
      let from = try ctx.unwrap(app.currentWorkspace, "current workspace")
      let ws = app.actions.createPrivateWorkspace()
      // One name and emoji every run: a private workspace's are picked at random.
      ws.title = "Pixel private"
      ws.icon = "🎨"
      ctx.onCleanup {
        app.actions.goToWorkspace(from)
        await sc.d.e2eDeleteWorkspace(id: ws.id.uuidString)
      }
      let tab = try ctx.unwrap(app.actions.createTab(in: ws, url: try ctx.fixture("/nav/a.html"), switchToTab: true), "incognito page")
      app.actions.goToWorkspace(ws)
      app.runtime.ensureBrowser(for: tab)
      try await ctx.waitUntil("the incognito page loaded", timeout: 15) { tab.liveState.loadState == .loaded(nil) }
      try await ctx.waitUntil("the incognito page shown", timeout: 8) { ctx.isDisplayed(sc.d, sc.w, tab.id.uuidString) }
      await ctx.sleep(0.6)
      await park(sc)
      // The page shown is the incognito one: the strip's bottom is measured from its card.
      let b = try ctx.unwrap(sc.d.e2eBrowser(tabID: tab.id.uuidString), "incognito browser")
      let shown = Scene(d: sc.d, w: sc.w, app: app, tab: tab, browser: b, tree: sc.tree)
      await shoot(ctx, shown, "incognito", "rest")
    }

    // The translator (Dew Agent's translation): its own captures.
    s.addTests(at: "topbar.translator")

    s.test("topbar: the right-hand buttons hovered, focus mode on, Dew Agent's chat open", timeout: 120, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      let env = try ctx.unwrap(sc.app.commandSystem?.env, "command environment")
      for (id, name) in [("topbar.focusMode", "focus-mode"), ("topbar.dewAgent", "dewAgent"), ("topbar.splitScreen", "side-page")] {
        guard E2EViewFrames.frame(id, in: sc.w) != nil else { ctx.log("no \(id) frame: \(name)/hover not captured"); continue }
        try await hover(ctx, sc, id)
        await shoot(ctx, sc, name, "hover")
      }
      await park(sc)
      env.run(.focusMode)
      ctx.onCleanup { if sc.app.focus.focusMode { env.run(.focusMode) } }
      try await ctx.waitUntil("focus mode on", timeout: 3) { sc.app.focus.focusMode }
      await ctx.sleep(1.2)
      await park(sc)
      await shoot(ctx, sc, "focus-mode", "on")
      env.run(.focusMode)
      try await ctx.waitUntil("focus mode off", timeout: 3) { !sc.app.focus.focusMode }
      await ctx.sleep(1.2)
      if E2EViewFrames.frame("topbar.dewAgent", in: sc.w) != nil {
        env.run(.toggleAssistant)
        ctx.onCleanup { if sc.app.rightPanel.showing { env.run(.toggleRightPanel) } }
        try await ctx.waitUntil("Dew Agent's chat open", timeout: 4) { sc.app.rightPanel.showing && sc.app.rightPanel.sideViewType == .assistant }
        await ctx.sleep(1.2)
        await park(sc)
        await shoot(ctx, sc, "dewAgent", "open")
      }
    }

    s.test("topbar: split screen's side row", timeout: 90, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      let app = sc.app
      let side = try ctx.unwrap(app.actions.createTab(in: try ctx.unwrap(app.currentWorkspace, "workspace"), url: try ctx.fixture("/nav/b.html"),
                                                      switchToTab: true, displayInSideView: true), "side page")
      app.effects.setSplitScreen(open: true)
      ctx.onCleanup { app.effects.setSplitScreen(open: false) }
      try await ctx.waitUntil("the side page's row", timeout: 8) { E2EViewFrames.frame("topbar.side.titleBar", in: sc.w) != nil }
      try? await ctx.waitUntil("the side page loaded", timeout: 10) { side.liveState.loadState == .loaded(nil) }
      await ctx.sleep(1.2)
      await park(sc)
      await shoot(ctx, sc, "split", "side-row")
    }

    s.test("topbar: the tooltips of the bar's buttons and the title", timeout: 180, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      @MainActor func tip() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.alphaValue > 0.95 && String(describing: type(of: $0)).contains("ToolTip") }
      }
      let titleID = "topbar.title.\(sc.tab.id.uuidString)"
      let targets: [(String, String)] = [("topbar.sidebarToggle", "sidebar-toggle"),
                                         (E2EViewFrames.frame(titleID, in: sc.w) != nil ? titleID : "topbar.titleBar", "title"),
                                         ("topbar.button.link", "copy-link"), ("topbar.focusMode", "focus-mode"),
                                         ("topbar.dewAgent", "dewAgent"), ("topbar.splitScreen", "side-page")]
      for (id, name) in targets {
        for scheme in appearances {
          sc.app.colorScheme = scheme
          await park(sc)
          try? await ctx.waitUntil("no tooltip", timeout: 3) { tip() == nil }
          await ctx.sleep(0.6)
          guard E2EViewFrames.frame(id, in: sc.w) != nil else { ctx.log("no \(id) frame: tooltip \(name) not captured"); continue }
          try await hover(ctx, sc, id)
          guard await ctx.poll(timeout: 4, { tip() != nil }), let window = tip() else {
            ctx.log("no tooltip for \(id) (\(scheme.rawValue))"); continue
          }
          await windowShot(ctx, window, "pixel/topbar/tooltip-\(name)/shown/\(scheme.rawValue)")
        }
      }
      sc.app.colorScheme = .light
    }

    // Your buttons' area: captured and listed, not fixed here. The first rounded field this process
    // focuses: macOS draws its focus ring (a wide light halo settling into a ring) through AppKit's renderer for
    // system-drawn controls, which loads with the first one shown. Run as its own spec, so nothing before it in the
    // process has focused a rounded field. Logs when the field's surroundings first change after the click, frame by
    // frame, and keeps a few frames.
    s.test("topbar: the editor's search on its first focus after launch (the halo's timing)", timeout: 90, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      // Past the launch's idle: the window has drawn and the launch's later steps have run.
      await ctx.sleep(3)
      let env = try ctx.unwrap(sc.app.commandSystem?.env, "command environment")
      env.run(.editButtons)
      try await ctx.waitUntil("the editor's search", timeout: 3) { E2EViewFrames.frame("buttonEditor.search", in: sc.w) != nil }
      await ctx.sleep(1.0)
      let field = try ctx.unwrap(E2EViewFrames.frame("buttonEditor.search", in: sc.w), "the search's frame")
      let area = field.insetBy(dx: -10, dy: -10)
      @MainActor func pixels() -> (CGImage, [UInt8])? {
        guard let image = PixelScreen.image(sc.w) else { return nil }
        let scale = CGFloat(image.width) / sc.w.frame.width
        let crop = CGRect(x: area.minX * scale, y: (sc.w.frame.height - area.maxY) * scale, width: area.width * scale,
                          height: area.height * scale).integral
        guard let cut = image.cropping(to: crop), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: cut.width * cut.height * 4)
        guard let context = CGContext(data: &bytes, width: cut.width, height: cut.height, bitsPerComponent: 8, bytesPerRow: cut.width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(cut, in: CGRect(x: 0, y: 0, width: cut.width, height: cut.height))
        return (cut, bytes)
      }
      let base = try ctx.unwrap(pixels(), "the search before the click")
      await E2EInput.click(at: NSPoint(x: field.midX, y: field.midY), in: sc.w)
      let t0 = CACurrentMediaTime()
      var firstChange: Double?
      var line: [String] = []
      var kept = 0
      while CACurrentMediaTime() - t0 < 1.2 {
        await ctx.sleep(0.008)
        guard let (image, bytes) = pixels(), bytes.count == base.1.count else { continue }
        let ms = (CACurrentMediaTime() - t0) * 1000
        var changed = 0
        for i in stride(from: 0, to: bytes.count, by: 4) where abs(Int(bytes[i]) - Int(base.1[i])) > 6 || abs(Int(bytes[i + 2]) - Int(base.1[i + 2])) > 6 {
          changed += 1
        }
        line.append(String(format: "%.0f:%d", ms, changed))
        if changed > 0, firstChange == nil { firstChange = ms }
        if kept < 16, Int(ms) / 75 >= kept, let png = E2ECapture.pngData(image) {
          _ = ctx.attach(png, name: E2EContext.slug(String(format: "pixel/topbar/first-focus/f%02d-%04.0fms", kept, ms)) + ".png")
          kept += 1
        }
      }
      ctx.log("first focus: frames (ms:changed px) " + line.joined(separator: " "))
      ctx.log("first focus: the field's surroundings first changed \(firstChange.map { String(format: "%.0f", $0) } ?? "never") ms after the click")
      if let firstChange { ctx.metric("firstFocus.firstChange", firstChange) }
      sc.app.buttonEditing.done()
    }

    s.test("topbar: Your buttons: an own button on the pill, the editor, the top bar's … on a narrow window", timeout: 120, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      let app = sc.app
      var layout = ButtonLayout.standard
      _ = layout.add(.newPage, to: .titleBar)
      app.preferences.buttonLayout = layout
      try? await ctx.waitUntil("the pill's own button", timeout: 3) { E2EViewFrames.frame("topbar.button.own.\(CommandID.newPage.rawValue)", in: sc.w) != nil }
      await ctx.sleep(0.8)
      await park(sc)
      await shoot(ctx, sc, "your-buttons", "own-new-page")
      app.preferences.buttonLayout = .standard
      await ctx.sleep(0.6)
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      env.run(.editButtons)
      try await ctx.waitUntil("customizing", timeout: 3) { app.buttonEditing.isEditing && E2EViewFrames.frame("buttonEditor.panel", in: sc.w) != nil }
      await ctx.sleep(0.8)
      await park(sc)
      await shoot(ctx, sc, "your-buttons", "editor", .window)
      app.buttonEditing.done()
      await ctx.sleep(0.6)
      // With the sidebar hidden the page's pill follows the band's buttons, so at 640 pt Dew's own buttons all
      // fit: four of the person's own in each place give the narrow window a "…", as the ui suite's narrow window has.
      app.preferences.buttonLayout = .dewAgentInTopBar
      for id: CommandID in [.pinMainPage, .renameMainPage, .copyLinkMainPage, .moveMainPage] {
        app.preferences.buttonLayout.add(id, to: .topBar)
        app.preferences.buttonLayout.add(id, to: .titleBar)
      }
      sc.w.setContentSize(NSSize(width: 640, height: size.height))
      try? await ctx.waitUntil("the top bar's …", timeout: 3) {
        E2EViewFrames.frame("topbar.overflow.topBar", in: sc.w) != nil || E2EViewFrames.frame("topbar.overflow.titleBar", in: sc.w) != nil
      }
      await ctx.sleep(0.8)
      await park(sc)
      await shoot(ctx, sc, "your-buttons", "overflow-narrow")
      sc.w.setContentSize(size)
      app.preferences.buttonLayout = .standard
    }

    s.test("topbar: sidebar placements (left, right, top strip, bottom strip) and split", timeout: 240, requires: requires) { ctx in
      let sc = try await scene(ctx, try ctx.fixture("/nav/a.html"))
      let app = sc.app
      let savedPlacement = app.sidebarPlacement
      let wsID = try ctx.unwrap(UUID(uuidString: sc.tree.ws), "workspace id")
      let system = app.extensions
      var made: [ExtensionInfo] = []
      if let system {
        made = [
          try await UISuites.madeExtension(ctx, name: "Reading List", symbol: "bookmark.fill", color: .systemOrange),
          try await UISuites.madeExtension(ctx, name: "Password Keeper", symbol: "key.fill", color: .systemBlue),
          try await UISuites.madeExtension(ctx, name: "Night Owl", symbol: "moon.fill", color: .systemPurple),
          try await UISuites.madeExtension(ctx, name: "Clip Notes", symbol: "paperclip", color: .systemGreen),
        ]
        for info in made {
          try await ctx.waitUntil("Dew lists \(info.name)", timeout: 10) { system.model.installed.contains { $0.id == info.id } }
          system.model.setPinned(info.id, in: wsID, pinned: false)
        }
        // Pin two extensions and leave two unpinned so both bars and the puzzle menu show a real mix.
        for info in made.prefix(2) { system.model.setPinned(info.id, in: wsID, pinned: true) }
      }
      ctx.onCleanup {
        if let system {
          if system.popup != nil { system.closePopup() }
          for info in made { system.model.setPinned(info.id, in: wsID, pinned: false) }
        }
        app.effects.setSplitScreen(open: false)
        app.sidebarPlacement = savedPlacement
      }

      // Open a second tab so horizontal tab strips (top/bottom) show realistic multiple pills.
      if let ws = app.library.workspace(withID: wsID) {
        _ = app.actions.createTab(in: ws, url: try ctx.fixture("/nav/b.html"), switchToTab: false)
      }
      await ctx.sleep(0.5)

      let placements: [(SidebarPlacement, String, Region)] = [
        (.left, "left", .top(112)),
        (.right, "right", .top(112)),
        (.top, "top-strip", .top(132)),
        (.bottom, "bottom-strip", .top(96)),
      ]
      for (placement, label, region) in placements {
        app.sidebarPlacement = placement
        await ctx.sleep(0.9)
        await park(sc)
        await shoot(ctx, sc, "placement-\(label)", "rest", region, settle: 0.7)
        if placement == .bottom {
          app.colorScheme = .dark
          await ctx.sleep(0.7)
          await shot(ctx, sc, "pixel/topbar/placement-bottom-strip/window/dark", .window)
          app.colorScheme = .light
          await ctx.sleep(0.5)
        }
      }

      // Split screen with left sidebar (dark + light) and right sidebar (dark).
      app.sidebarPlacement = .left
      let side = try ctx.unwrap(app.actions.createTab(in: try ctx.unwrap(app.currentWorkspace, "workspace"), url: try ctx.fixture("/nav/b.html"),
                                                      switchToTab: true, displayInSideView: true), "side page")
      app.effects.setSplitScreen(open: true)
      try await ctx.waitUntil("the side page's row", timeout: 8) { E2EViewFrames.frame("topbar.side.titleBar", in: sc.w) != nil }
      try? await ctx.waitUntil("the side page loaded", timeout: 10) { side.liveState.loadState == .loaded(nil) }
      await ctx.sleep(0.9)
      await park(sc)
      await shoot(ctx, sc, "placement-split-left", "rest", .top(112), settle: 0.7)
      app.sidebarPlacement = .right
      await ctx.sleep(0.9)
      await park(sc)
      app.colorScheme = .dark
      await ctx.sleep(0.7)
      await shot(ctx, sc, "pixel/topbar/placement-split-right/rest/dark", .top(112))
      app.effects.setSplitScreen(open: false)
      app.sidebarPlacement = .left
      await ctx.sleep(0.8)

      // Open the extensions puzzle menu if present (always present after our cleanup).
      let puzzleID = "extension.overflow.\(sc.tree.ws)"
      if let puzzle = E2EViewFrames.frame(puzzleID, in: sc.w) {
        app.colorScheme = .dark
        await ctx.sleep(0.6)
        await E2EInput.hover(to: NSPoint(x: puzzle.midX, y: puzzle.midY), in: sc.w)
        await ctx.sleep(0.2)
        await E2EInput.click(at: NSPoint(x: puzzle.midX, y: puzzle.midY), in: sc.w)
        await ctx.sleep(0.7)
        await shot(ctx, sc, "pixel/topbar/placement-extensions/open/dark", .top(320))
        if let list = NSApp.windows.first(where: { $0.isVisible && E2EViewFrames.frame("extension.overflow.list", in: $0) != nil }) {
          await windowShot(ctx, list, "pixel/topbar/placement-extensions/popover/dark")
        }
        await park(sc)
        await E2EInput.click(at: NSPoint(x: sc.w.frame.width / 2, y: sc.w.frame.height / 2), in: sc.w)
      }

      // Close-up of the uniform 32 pt trailing icon spacing on Right sidebar (light + dark) and trailing bar crop.
      app.sidebarPlacement = .right
      await ctx.sleep(0.7)
      await park(sc)
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.55)
        if let puzzle = E2EViewFrames.frame(puzzleID, in: sc.w), let toggle = E2EViewFrames.frame("topbar.sidebarToggle", in: sc.w) {
          let gapCrop = NSRect(x: puzzle.minX - 10, y: sc.w.frame.height - 62, width: (toggle.maxX + 12) - (puzzle.minX - 10), height: 62)
          await shot(ctx, sc, "pixel/topbar/spacing/right-uniform/\(scheme.rawValue)", .rect(gapCrop))
        }
      }
      app.sidebarPlacement = .left
      app.colorScheme = .light
    }
  }
}
