#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import IOSurface
import MachO

/// Pixel captures, area "shell" (19 Nov 2026): the same spec runs in today's app and
/// the AppKit twin, and every capture is diffed exactly. Each test drives one surface through the app's own actions and
/// captures each state as `pixel/shell/<surface>/<state>/<appearance>` (light, dark, and Magic where the frame follows
/// the page). It checks nothing about the looks itself; a capture that didn't come is a "missing" row in the diff.
///
/// Fixed so both apps draw the same: the window's frame (1200×760 at one place on the screen), the workspace's title (no
/// random suffix), solid-colour fixture pages (`/tab?n=`), carets hidden in pages, and the pointer parked on the page's
/// middle for every state that isn't a hover.
final class PixelShellSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel", explicitOnly: true) { s in
      s.summary = "Pixel sweep captures: run in both apps, diffed with pixel_diff.py"
      PixelShell.add(s)
    }]
  }
}

/// The part of the screen every pixel suite places its windows in, the same all run long.
///
/// Not `visibleFrame` at that moment: it moves while a run goes on. The Dock shrinks as apps show in it, so
/// the visible height went 696 → 699 → 705 pt, and a first test that came before the Dock settled got another window
/// size. Here the Dock's room is a fixed allowance instead: the screen's frame less the menu bar (the visible frame's
/// top, which the Dock never moves) and `dockAllowance` at the bottom. On a test Mac (1280×800, menu bar 30) that is
/// 699 pt, the height a run starts with: shell windows 683 pt, the modals' 659.
@MainActor
enum PixelScreen {
  /// The bottom room kept for the Dock, in points: a test Mac's Dock with no app of ours in it yet (71 pt).
  static let dockAllowance: CGFloat = 71

  static func area(_ screen: NSScreen) -> NSRect {
    let full = screen.frame
    let top = min(full.maxY, screen.visibleFrame.maxY)
    let bottom = full.minY + dockAllowance
    return NSRect(x: full.minX, y: bottom, width: full.width, height: max(0, top - bottom))
  }

  /// `area` of this window's screen (or the main one), or `fallback` with no screen. In a 2x run (`twoX`), the 2x
  /// screen's, so the window is placed there.
  static func area(of w: NSWindow?, fallback: NSRect) -> NSRect {
    guard let screen = twoXScreen ?? w?.screen ?? NSScreen.main else { return fallback }
    return area(screen)
  }

  /// The 2x screen in use: the host's (`hostScreen`), else the one made for the run; nil before `twoX` gave one.
  private static var twoXScreen: NSScreen? {
    switch inUse {
    case .host(let id):
      return NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
    case .main: return NSScreen.screens.first
    case .made: return retina?.screen
    case nil: return nil
    }
  }

  /// `DEW_E2E_PIXEL_2X=1` in the app's environment: the sweep's windows go on a Retina screen made for the run (a
  /// `CGVirtualDisplay` at 2x), so a 1x test Mac captures the app at 2x. Off by default.
  static let wantsTwoX = ProcessInfo.processInfo.environment["DEW_E2E_PIXEL_2X"] == "1"
  private static var retina: E2EVirtualDisplay?

  /// The test that asked for the 2x screen (`twoX`). Its captures claim 2x, so each grab of a window's pixels in it is
  /// checked (`grabbed`): a window not at backing scale 2 ends the test ENV, and it keeps no pictures from then on
  /// (`E2EContext.blockEnvironment`), never a pass or a failure on 1x pixels filed as 2x: a background run can move
  /// the window back to its 1x desktop a second after the move.
  private static weak var asking: E2EContext?
  private static var lastLine: String?

  /// In a 2x run, the Retina screen (made once, kept for the run), once AppKit lists it; nil otherwise. In a 2x run the
  /// calling test's grabs claim 2x from here on, with or without the screen (`grabbed`).
  static func twoX(_ ctx: E2EContext) async -> NSScreen? {
    guard wantsTwoX else { return nil }
    asking = ctx
    // A hidden-display run stops at any change to the display list: no Retina screen there, so 2x tests end ENV.
    if E2EHiddenDisplay.current != nil {
      ctx.log("pixel 2x: no Retina screen in a hidden-display run")
      return nil
    }
    // A test Mac's own 2x screen (`hostScreen`): in a background run its windows go to its hidden desktop, in a foreground
    // one they sit on its shown desktop (the run has the front anyway). No run there makes a screen of its own.
    if let screen = hostScreen(ctx) { return screen }
    // A Mac whose main screen is already 2x (a Retina Mac): that screen, with the test desktop on it in a background run.
    if let main = NSScreen.screens.first, main.backingScaleFactor == 2 {
      inUse = .main
      ctx.log("pixel 2x: the main screen \(main.localizedName) is 2x already")
      return main
    }
    // A background run keeps every window on its test desktop, a desktop no screen shows on the 1x main display, and a
    // window put on another screen went back there about a second later: without a 2x screen of the host's, its 2x tests
    // end ENV.
    if backgroundKeepsOneScale {
      ctx.log("pixel 2x: no Retina screen in a background run (its windows stay on the 1x test desktop)")
      return nil
    }
    if retina == nil {
      retina = E2EVirtualDisplay.firstFree(2...9, width: 1600, height: 1000, name: "Dew pixel 2x", hiDPI: true)
    }
    guard retina != nil else {
      ctx.log("pixel 2x: macOS made no Retina display (CGVirtualDisplay); capturing on the window's own screen")
      return nil
    }
    inUse = .made
    try? await ctx.waitUntil("the 2x screen", timeout: 5) { retina?.screen != nil }
    if let screen = retina?.screen { ctx.log("pixel 2x: \(NSStringFromRect(screen.frame)) at \(screen.backingScaleFactor)x") }
    return retina?.screen
  }

  /// In a 2x run, `w` moved onto the Retina screen (its top left 8 pt into `area`, its size kept), so the suite's own
  /// placing and sizing after it happen there; nothing otherwise. The shell, top bar and sidebar suites call it first.
  /// Throws ENV when the window isn't there at 2x (no Retina screen); one put back later is caught at its next grab.
  static func moveToTwoX(_ w: NSWindow, _ ctx: E2EContext) async throws {
    guard wantsTwoX else { return }
    if let screen = await twoX(ctx) {
      let v = area(screen)
      w.setFrameOrigin(NSPoint(x: v.minX + 8, y: v.maxY - w.frame.height - 8))
      // On a host's 2x screen background mode hides the window while moving it to the screen's hidden desktop: shown again
      // there, at 2x.
      try? await ctx.waitUntil("the window on the 2x screen", timeout: 5) { w.screen == screen && problem(w) == nil }
    }
    ctx.log("pixel 2x: window \(NSStringFromRect(w.frame)) \(describe(w))")
    if let problem = problem(w) { try ctx.envBlocked(problem + " (after the move)") }
  }

  /// A grab of `w`'s pixels for `name` (`ctx.capture`, `E2ESettledCapture`, motion frames, `image`) in the test that
  /// asked for the 2x screen: logged with its scale (`pixel 2x: <name>: at 2.0x on Dew pixel 2x`; a repeat of the same
  /// line once), and at 1x the test ends ENV. Popovers, tooltips and child windows grabbed on their own count as the
  /// main window does.
  static func grabbed(_ w: NSWindow, _ name: String? = nil) {
    guard wantsTwoX, let ctx = asking else { return }
    let line = "pixel 2x: \(name ?? "grab of \(type(of: w))"): \(describe(w))"
    if line != lastLine { ctx.log(line) }
    lastLine = line
    if let problem = problem(w) { ctx.blockEnvironment(problem + " (\(name ?? "grabbed"))") }
  }

  /// `w`'s own pixels (`E2ECapture.windowImage`), checked as a 2x grab (`grabbed`).
  static func image(_ w: NSWindow, _ name: String? = nil) -> CGImage? {
    grabbed(w, name)
    return E2ECapture.windowImage(w)
  }

  /// Where `w` is and at what scale, as the checks log it: `at 2.0x on Dew pixel 2x`.
  static func describe(_ w: NSWindow) -> String {
    String(format: "at %.1fx on %@", w.backingScaleFactor, w.screen?.localizedName ?? "no screen")
  }

  /// A background run with a test desktop: it keeps every window on a desktop no screen shows, the test desktop on the 1x
  /// main display unless the host gave a 2x screen with a hidden desktop of its own (`hostScreen`).
  static var backgroundKeepsOneScale: Bool { E2EBackground.enabled && E2EBackground.spaceID != nil }

  /// A test Mac's own 2x screen and its hidden desktop, as its runner passes them when it has one:
  /// `--e2e-pixel-display=<display UUID>` to every run and `--e2e-pixel-space=<ManagedSpaceID>` to background ones
  /// (scripts/run-e2e.sh makes them from `DEW_E2E_PIXEL_DISPLAY` / `DEW_E2E_PIXEL_SPACE` for --exec runs). Only a 2x run
  /// uses them.
  static let hostDisplay: (uuid: String, space: UInt64?)? = {
    guard let uuid = TestLaunch.value("e2e-pixel-display") else { return nil }
    return (uuid.uppercased(), TestLaunch.value("e2e-pixel-space").flatMap { UInt64($0) })
  }()

  /// The 2x screen in use: the host's (`hostScreen`), the main screen on a Retina Mac, or the one made for the run.
  private enum InUse: Equatable { case host(CGDirectDisplayID), main, made }
  private static var inUse: InUse?

  /// In a 2x run on a host with a 2x screen of its own (`hostDisplay`), that screen, once it's there at backing scale 2.
  /// In a background run its windows go to its hidden desktop (`E2EBackground.useDesktop`), at 2x and on no screen
  /// shown, so a background run needs that desktop too; a foreground run uses the screen's shown desktop. Nil without
  /// one, or when it isn't there or isn't 2x.
  static func hostScreen(_ ctx: E2EContext) -> NSScreen? {
    guard let host = hostDisplay else { return nil }
    if backgroundKeepsOneScale, host.space == nil {
      ctx.log("pixel 2x: the host's 2x screen came without its hidden desktop (--e2e-pixel-space): not used in background")
      return nil
    }
    func uuid(_ screen: NSScreen) -> String? {
      guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
            let id = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
      return (CFUUIDCreateString(nil, id) as String).uppercased()
    }
    guard let screen = NSScreen.screens.first(where: { uuid($0) == host.uuid }),
          let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
      ctx.log("pixel 2x: the host's 2x screen \(host.uuid) isn't there")
      return nil
    }
    guard screen.backingScaleFactor == 2 else {
      ctx.log("pixel 2x: the host's screen \(screen.localizedName) is at \(screen.backingScaleFactor)x, not 2x")
      return nil
    }
    if backgroundKeepsOneScale, let space = host.space { E2EBackground.useDesktop(space, for: number.uint32Value) }
    inUse = .host(number.uint32Value)
    ctx.log("pixel 2x: the host's \(screen.localizedName) \(NSStringFromRect(screen.frame)) at 2.0x, "
            + (backgroundKeepsOneScale ? "hidden desktop \(host.space.map(String.init) ?? "-")" : "its shown desktop (foreground)"))
    return screen
  }

  /// Why `w` isn't a 2x capture, or nil when it is: not at backing scale 2, or held hidden by background mode while it
  /// moves to its screen's hidden desktop (`E2EBackground.isHeldHidden`: a grab of it then comes out blank).
  static func problem(_ w: NSWindow) -> String? {
    if w.backingScaleFactor != 2 {
      let why = E2EHiddenDisplay.current != nil ? "no Retina screen in a hidden-display run"
        : inUse != nil ? "the 2x screen didn't hold"
        : backgroundKeepsOneScale ? "the 2x screen can't hold in a background run (its windows stay on the 1x test desktop; 2x "
          + "needs a foreground run, or a host with a 2x screen of its own)"
        : "macOS made no Retina screen"
      return "\(why): window \(describe(w))"
    }
    if E2EBackground.isHeldHidden(w) {
      return "background mode holds the window hidden while it moves to its screen's hidden desktop (its grab would be "
        + "blank): window \(describe(w))"
    }
    return nil
  }
}

private final class Once: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<CGImage?, Never>?
  init(_ continuation: CheckedContinuation<CGImage?, Never>) { self.continuation = continuation }
  func finish(_ image: CGImage?) {
    lock.lock()
    let c = continuation
    continuation = nil
    lock.unlock()
    c?.resume(returning: image)
  }
}

@MainActor
enum PixelShell {
  static let size = NSSize(width: 1200, height: 760)

  struct Rig {
    let ctx: E2EContext
    let d: any E2EShellDriving
    let w: NSWindow
    let app: AppState
    let savedScheme: ColorSchemeSetting
  }

  static func rig(_ ctx: E2EContext) async throws -> Rig {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let rig = Rig(ctx: ctx, d: d, w: w, app: app, savedScheme: app.colorScheme)
    try await PixelScreen.moveToTwoX(w, ctx)
    // The symbols' route in this launch (an A/A pass drew the twin's glyphs one way in one launch, another in the next).
    ctx.log("symbols route: \(PixelSymbols.note); \(PixelSymbols.routeProbe(scale: w.backingScaleFactor))")
    ctx.onCleanup { app.colorScheme = rig.savedScheme }
    await dismissCommandBar(rig)
    ctx.onCleanup { await dismissCommandBar(rig) }
    // Placed, and still at that size a moment later: right after launch the window's own frame restore can land after
    // the first place (the first test's window came out 680 or 682 pt tall).
    for attempt in 0..<10 {
      let wanted = place(w)
      await ctx.sleep(0.2)
      let frameWanted = w.frameRect(forContentRect: NSRect(origin: .zero, size: wanted)).size
      ctx.log("place \(attempt): wanted \(wanted), window \(w.frame), content \(w.contentView?.frame ?? .zero)")
      if w.contentView?.frame.size == wanted, w.frame.size == frameWanted { break }
    }
    return rig
  }

  /// Puts away the command bar (a New Page's search, Lazy Search) if it's up: Esc, as a person would.
  static func dismissCommandBar(_ r: Rig) async {
    for _ in 0..<3 where E2EDrivers.commands?.e2eIsCommandBarOpen == true {
      await E2EInput.press(.escape, in: r.w)
      await r.ctx.sleep(0.4)
    }
  }

  /// The window at one size and place (glass shows what's behind it, so the place matters too). No taller than the
  /// screen leaves room for: a 1280×800 screen has less than 760 pt, and a window macOS clamps came out 696 or 698 pt.
  /// The room is `PixelScreen.area`, never the live visible frame (it grows as the Dock settles).
  @discardableResult
  static func place(_ w: NSWindow, size: NSSize = size) -> NSSize {
    guard let screen = w.screen ?? NSScreen.main else { return size }
    let v = PixelScreen.area(screen)
    let fitted = NSSize(width: min(size.width, (v.width - 16).rounded(.down)), height: min(size.height, (v.height - 16).rounded(.down)))
    let frame = w.frameRect(forContentRect: NSRect(origin: .zero, size: fitted))
    let origin = NSPoint(x: v.minX + max(0, (v.width - frame.width) / 2).rounded(.down), y: v.maxY - frame.height - 8)
    w.setFrame(NSRect(origin: origin, size: frame.size), display: true)
    return fitted
  }

  /// A workspace with a fixed title and these pages, made current; deleted after the test.
  static func workspace(_ r: Rig, _ title: String, _ urls: [URL]) async throws -> (ws: String, tabs: [String]) {
    let ws = await r.d.e2eCreateWorkspace(title: title)
    r.ctx.onLateCleanup { [d = r.d] in await d.e2eDeleteWorkspace(id: ws) }
    await r.d.e2eSelectWorkspace(id: ws)
    try await r.ctx.waitUntil("workspace \(title) current", timeout: 3) { r.d.e2eCurrentWorkspaceID() == ws }
    let ids = await r.d.e2eCreateTabs(urls: urls, parents: urls.map { _ in nil }, workspaceID: ws)
    try r.ctx.require(ids.count == urls.count, "created \(urls.count) pages", "\(ids.count)")
    let ours = Set(ids)
    for extra in r.d.e2eWorkspaces().first(where: { $0.id == ws })?.tabs.map(\.id) ?? [] where !ours.contains(extra) {
      await r.d.e2eCloseTab(id: extra)
    }
    return (ws, ids)
  }

  static func tabPage(_ r: Rig, _ n: Int) throws -> URL { try r.ctx.fixture("/tab", ["n": "\(n)"]) }

  static func tab(_ r: Rig, _ id: String) throws -> BrowserTab {
    try r.ctx.unwrap(UUID(uuidString: id).flatMap { r.app.library.tab(withID: $0) }, "page \(id)")
  }

  /// Shows the page in the main card and waits for it to load; carets hidden.
  @discardableResult
  static func show(_ r: Rig, _ id: String, ready: Bool = false) async throws -> any BrowserHandle {
    await r.d.e2eSelectTab(id: id)
    let b = try await r.ctx.readyBrowser(r.d, r.w, id, fixtureReady: ready)
    _ = try? await r.ctx.js(b, "(() => { const s = document.createElement('style'); s.textContent = '*{caret-color:transparent !important}'; document.documentElement.appendChild(s); return true })()")
    return b
  }

  static func park(_ r: Rig, in window: NSWindow? = nil) async {
    let w = window ?? r.w
    guard let content = w.contentView else { return }
    await E2EInput.hover(to: NSPoint(x: content.bounds.midX + 120, y: content.bounds.midY - 60), in: w)
  }

  /// Every backdrop layer in `window` (its glass's), with what decides what a capture shows of it: to tell two runs'
  /// glass apart in the log (the mini-window's glass captures differently). Also what reaches RenderBox
  /// for a 33-stop gradient fill (the New Page's): its call, centre/points, radius, flags and the stops' colours as
  /// Float bits, and the display list's transforms around it. Hooks RBFill / RBDisplayList once per run; lines go to
  /// `renderBoxLines`.
  nonisolated(unsafe) static var renderBoxLines: [String] = []
  nonisolated(unsafe) private static var renderBoxHooked = false
  /// Display-list calls still to log after a 33-stop fill (its transforms and draw), so other views' calls stay out.
  nonisolated(unsafe) private static var renderBoxFollow = 0

  static func hookRenderBox() {
    guard !renderBoxHooked else { return }
    renderBoxHooked = true
    // Only where RenderBox is already loaded (today's app, through SwiftUI; the twin under DEW_TWIN_RENDER=renderbox):
    // the twin's default never loads it, and the suite mustn't either ("twin: no RenderBox by default").
    guard dlopen("/System/Library/PrivateFrameworks/RenderBox.framework/RenderBox", RTLD_NOW | RTLD_NOLOAD) != nil else { return }
    guard let fill = NSClassFromString("RBFill"), let list = NSClassFromString("RBDisplayList") else { return }
    func stops(_ count: Int, _ colors: UnsafeRawPointer, _ locations: UnsafePointer<Double>) -> String {
      let f = colors.assumingMemoryBound(to: Float.self)
      return (0..<count).map { i in
        String(format: "%.5f:%08x,%08x,%08x,%08x", locations[i], f[i * 4].bitPattern, f[i * 4 + 1].bitPattern, f[i * 4 + 2].bitPattern, f[i * 4 + 3].bitPattern)
      }.joined(separator: " ")
    }
    typealias Radial = @convention(c) (AnyObject, Selector, CGPoint, Double, Double, Int, UnsafeRawPointer, UnsafePointer<Double>, UInt32) -> Void
    typealias Axial = @convention(c) (AnyObject, Selector, CGPoint, CGPoint, Int, UnsafeRawPointer, UnsafePointer<Double>, UInt32) -> Void
    typealias Concat = @convention(c) (AnyObject, Selector, CGAffineTransform) -> Void
    typealias Shape = @convention(c) (AnyObject, Selector, AnyObject, AnyObject, Float, Int32) -> Void
    let radialSel = NSSelectorFromString("setRadialGradientCenter:startRadius:endRadius:stopCount:colors:locations:flags:")
    if let m = class_getInstanceMethod(fill, radialSel) {
      let orig = unsafeBitCast(method_getImplementation(m), to: Radial.self)
      let block: @convention(block) (AnyObject, CGPoint, Double, Double, Int, UnsafeRawPointer, UnsafePointer<Double>, UInt32) -> Void = { o, c, r0, r1, n, colors, locs, flags in
        if n == 33, renderBoxLines.count < 40 { renderBoxLines.append("radial c \(c) r0 \(r0) r1 \(r1) flags \(flags) stops \(stops(n, colors, locs))"); renderBoxFollow = 4 }
        orig(o, radialSel, c, r0, r1, n, colors, locs, flags)
      }
      method_setImplementation(m, imp_implementationWithBlock(block))
    }
    let axialSel = NSSelectorFromString("setAxialGradientStartPoint:endPoint:stopCount:colors:locations:flags:")
    if let m = class_getInstanceMethod(fill, axialSel) {
      let orig = unsafeBitCast(method_getImplementation(m), to: Axial.self)
      let block: @convention(block) (AnyObject, CGPoint, CGPoint, Int, UnsafeRawPointer, UnsafePointer<Double>, UInt32) -> Void = { o, a, b, n, colors, locs, flags in
        if n == 33, renderBoxLines.count < 40 { renderBoxLines.append("axial \(a) -> \(b) flags \(flags) stops \(stops(n, colors, locs))"); renderBoxFollow = 4 }
        orig(o, axialSel, a, b, n, colors, locs, flags)
      }
      method_setImplementation(m, imp_implementationWithBlock(block))
    }
    let concatSel = NSSelectorFromString("concat:")
    if let m = class_getInstanceMethod(list, concatSel) {
      let orig = unsafeBitCast(method_getImplementation(m), to: Concat.self)
      let block: @convention(block) (AnyObject, CGAffineTransform) -> Void = { o, t in
        let follow = renderBoxFollow > 0 && renderBoxLines.count < 40
        let list = o as? NSObject
        let before = follow ? "deviceScale \(list?.value(forKey: "deviceScale") ?? "-") CTM \(list?.value(forKey: "CTM") ?? "-")" : ""
        orig(o, concatSel, t)
        if follow {
          renderBoxFollow -= 1
          renderBoxLines.append("list concat \(t) | before: \(before) | after CTM \(list?.value(forKey: "CTM") ?? "-")")
        }
      }
      method_setImplementation(m, imp_implementationWithBlock(block))
    }
    let shapeSel = NSSelectorFromString("drawShape:fill:alpha:blendMode:")
    if let m = class_getInstanceMethod(list, shapeSel) {
      let orig = unsafeBitCast(method_getImplementation(m), to: Shape.self)
      let block: @convention(block) (AnyObject, AnyObject, AnyObject, Float, Int32) -> Void = { o, shape, f, alpha, mode in
        if renderBoxFollow > 0, renderBoxLines.count < 40 { renderBoxFollow = 0; renderBoxLines.append("list drawShape alpha \(alpha) mode \(mode)") }
        orig(o, shapeSel, shape, f, alpha, mode)
      }
      method_setImplementation(m, imp_implementationWithBlock(block))
    }
  }

  /// The backdrop's RenderBox layer's own pixels (`RBLayer copyImageInRect:`), before anything is composited over
  /// it, attached as `rb-backdrop-<what>.png`, so two runs' RenderBox output can be diffed apart from dims and glass.
  static func attachRenderBoxBackdrop(_ ctx: E2EContext, _ window: NSWindow, _ what: String) async {
    guard let frame = E2EViewFrames.frame("content.newPageBackground", in: window), let rbLayer = NSClassFromString("RBLayer"),
          let root = window.contentView?.superview?.layer ?? window.contentView?.layer else { return }
    // A picture look: the bitmap the picture layer holds, under the same name (the backdrop's own pixels, before the
    // sheet's dim and glass).
    if let art = backdropPictureArt {
      guard let layer = backdropPictureLayer(window, frame, art), let png = pictureLayerPNG(layer, scale: window.backingScaleFactor) else {
        ctx.log("picture backdrop \(what): no picture layer"); return
      }
      ctx.log("picture backdrop \(what): \(describePicture(layer, root))")
      ctx.attach(png, name: "rb-backdrop-\(E2EContext.slug(what)).png")
      return
    }
    var target: CALayer?
    func walk(_ l: CALayer) {
      guard target == nil else { return }
      if l.isKind(of: rbLayer), !l.isHidden {
        let f = l.convert(l.bounds, to: root)
        if abs(f.minX - frame.minX) <= 1, abs(f.width - frame.width) <= 1 { target = l; return }
      }
      for s in l.sublayers ?? [] { walk(s) }
    }
    walk(root)
    if target == nil, twinRoute != "renderbox" {
      attachPublicBackdrop(ctx, root, frame, what)
      return
    }
    let sel = NSSelectorFromString("copyImageInRect:options:completionQueue:handler:")
    guard let layer = target, layer.responds(to: sel) else { ctx.log("rb backdrop \(what): no RenderBox layer"); return }
    typealias CopyImage = @convention(c) (AnyObject, Selector, CGRect, AnyObject?, AnyObject, AnyObject) -> Void
    let image: CGImage? = await withCheckedContinuation { (done: CheckedContinuation<CGImage?, Never>) in
      let once = Once(done)
      let handler: @convention(block) (AnyObject?) -> Void = { object in
        once.finish(object.flatMap { CFGetTypeID($0 as CFTypeRef) == CGImage.typeID ? unsafeBitCast($0 as CFTypeRef, to: CGImage.self) : nil })
      }
      unsafeBitCast(layer.method(for: sel), to: CopyImage.self)(layer, sel, layer.bounds, nil, DispatchQueue.main, handler as AnyObject)
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { once.finish(nil) }
    }
    guard let image, let png = E2ECapture.pngData(image) else { ctx.log("rb backdrop \(what): no image"); return }
    let layerSpace = layer.responds(to: NSSelectorFromString("colorspace")) ? layer.value(forKey: "colorspace").map { "\($0)" } ?? "nil" : "-"
    ctx.log("rb backdrop \(what): \(type(of: layer)) \(image.width)x\(image.height) scale \(layer.contentsScale) image space "
            + "\(image.colorSpace?.name.map { $0 as String } ?? "unnamed") layer colorspace \(layerSpace) window space "
            + "\(window.colorSpace?.localizedName ?? "-") screen \(window.screen?.colorSpace?.localizedName ?? "-") "
            + "(\(window.screen?.colorSpace?.cgColorSpace?.name.map { $0 as String } ?? "unnamed"))")
    ctx.attach(png, name: "rb-backdrop-\(E2EContext.slug(what)).png")
    // What Core Animation does with the layer's and its sublayers' pixels: every key that could change how they're
    // matched into the display's colour space or filtered.
    let keys = ["contentsDither", "contentsFormat", "contentsGravity", "contentsScale", "isOpaque", "opaque", "drawsAsynchronously",
                "wantsExtendedDynamicRangeContent", "allowsEdgeAntialiasing", "edgeAntialiasingMask", "minificationFilter",
                "magnificationFilter", "shouldRasterize", "allowsGroupOpacity", "colorspace", "contentsMultiplyColor",
                "contentsSwizzle", "contentsOpaque", "preferredDynamicRange", "toneMapMode", "contentsHeadroom",
                "colorMode", "pixelFormat", "clearsBackground", "allowsPackedDrawable", "promotesFramebuffer", "HDRMode",
                "rendersAsynchronously", "maxDrawableCount", "clearColor"]
    func describe(_ l: CALayer) -> String {
      keys.compactMap { key -> String? in
        guard l.responds(to: NSSelectorFromString(key)) else { return nil }
        return "\(key)=\(l.value(forKey: key).map { "\($0)" } ?? "nil")"
      }.joined(separator: " ")
    }
    ctx.log("rb backdrop \(what) layer \(type(of: layer)): \(describe(layer)) contents \(layer.contents.map { "\(type(of: $0))" } ?? "nil")")
    for sub in layer.sublayers ?? [] {
      ctx.log("rb backdrop \(what) sublayer \(type(of: sub)) frame \(sub.frame): \(describe(sub)) contents \(sub.contents.map { "\(type(of: $0))" } ?? "nil")")
    }
  }

  /// Guard: the New Page / empty workspace backdrop must be drawn by RenderBox in both apps (today's Canvas through
  /// SwiftUI's RBDrawingLayer, the twin's `TwinSwiftUIGradient`, an RBLayer too). A macOS that drops a RenderBox class or
  /// method sends the twin to its Core Graphics fallback (1-2 levels off everywhere): this fails the test and says so.
  @discardableResult
  static func expectRenderBoxBackdrop(_ ctx: E2EContext, _ window: NSWindow, _ what: String) -> Bool {
    guard let frame = E2EViewFrames.frame("content.newPageBackground", in: window) else {
      ctx.log("backdrop path \(what): no backdrop shown")
      return true
    }
    let root = window.contentView?.superview?.layer ?? window.contentView?.layer
    // A look with a dithered picture draws that picture, not the gradient (`backdropPicture`): no RBLayer and no gradient
    // surface to find, so the guard checks the picture is the thing on screen instead.
    if let art = backdropPictureArt {
      let shown = backdropPictureLayer(window, frame, art)
      ctx.log("backdrop path \(what): \(shown.map { "picture (\(describePicture($0, root)))" } ?? "picture NOT drawn") frame \(frame)")
      return ctx.expect(shown != nil, "the New Page backdrop (\(what)) shows the look's dithered picture (\(art.image.width)x\(art.image.height))",
                        "no visible layer with the picture's bitmap covers \(frame); layers with contents there: \(layersWithContents(window, frame))")
    }
    // The twin's public route (its default; `DEW_TWIN_RENDER`) draws the same bytes with its own Metal shader into a
    // surface: a plain layer with contents at the backdrop's frame, no RBLayer. A pair run hands the variable to today's
    // app too, which still draws through RenderBox: either passes then.
    if twinRoute != "renderbox", !hasRenderBoxBackdrop(window, frame) {
      var shown: String?
      func find(_ l: CALayer) {
        guard shown == nil else { return }
        if let root, l.contents != nil || l is CAMetalLayer, !l.isHidden {
          let f = l.convert(l.bounds, to: root)
          if abs(f.minX - frame.minX) <= 1, abs(f.width - frame.width) <= 1, abs(f.height - frame.height) <= 1 {
            shown = l is CAMetalLayer ? "CAMetalLayer" : String(describing: type(of: l.contents!))
          }
        }
        for s in l.sublayers ?? [] { find(s) }
      }
      if let root { find(root) }
      ctx.log("backdrop path \(what): \(shown.map { "public (contents \($0))" } ?? "NOT drawn") frame \(frame)")
      return ctx.expect(shown != nil, "the New Page backdrop (\(what)) is drawn by the public route", "no layer with contents at \(frame)")
    }
    let rbLayer: AnyClass? = NSClassFromString("RBLayer")
    var found: String?
    func walk(_ l: CALayer) {
      guard found == nil else { return }
      if let rbLayer, l.isKind(of: rbLayer), !l.isHidden, let root {
        let f = l.convert(l.bounds, to: root)
        if abs(f.minX - frame.minX) <= 1, abs(f.width - frame.width) <= 1, abs(f.height - frame.height) <= 1 {
          found = String(describing: type(of: l))
        }
      }
      for s in l.sublayers ?? [] { walk(s) }
    }
    if let root { walk(root) }
    // `DEW_TWIN_GRADIENT_PUBLIC=1` asks the twin for its public Core Graphics path: no RBLayer is
    // then expected there. Without it, a missing RBLayer is the silent fallback this guard exists to catch.
    let publicAsked = ProcessInfo.processInfo.environment["DEW_TWIN_GRADIENT_PUBLIC"] == "1"
    let path = found.map { "RenderBox (\($0))" } ?? (publicAsked ? "public (DEW_TWIN_GRADIENT_PUBLIC=1)" : "fallback (NOT RenderBox)")
    ctx.log("backdrop path \(what): \(path) frame \(frame); app reports \(E2EBackdropPath.current)")
    return ctx.expect(found != nil || publicAsked, "the New Page backdrop (\(what)) is drawn by RenderBox or the asked-for public path",
                      "no RBLayer at the backdrop's frame \(frame) and DEW_TWIN_GRADIENT_PUBLIC unset: the twin fell back to Core Graphics (a RenderBox class or method missing?)")
  }

  /// The picture today's look draws in the New Page backdrop (`NewPageBackdrop.Look.picture`: every daily look, and the
  /// Custom presets with art), or nil while it draws the gradient (a Custom preset without art, or a picture that didn't
  /// load). Main 9c5c3cd4e / 5cf3d3a35: today's app shows it as a SwiftUI `Image` (aspect fill, clipped, no smoothing),
  /// the twin as `TwinNewPage`'s picture layer reaching up to the window's top (2da493121). Neither is an RBLayer or the
  /// twin's gradient surface at the backdrop's exact frame, which is what the gradient guard looks for.
  static var backdropPictureArt: BackdropArt? {
    (NSApp.delegate as? AppDelegate)?.appState.map { NewPageLook.look($0.palette) }?.picture
  }

  /// The visible layer drawing `art` over the backdrop at `frame`: its contents are the picture's own bitmap (the same
  /// pixel size), and its box covers the backdrop's (aspect fill spills past one pair of edges; the twin's reaches up
  /// under the band). Nil: the picture isn't what's on screen there.
  static func backdropPictureLayer(_ window: NSWindow, _ frame: CGRect, _ art: BackdropArt) -> CALayer? {
    guard let root = window.contentView?.superview?.layer ?? window.contentView?.layer else { return nil }
    func covers(_ f: CGRect) -> Bool {
      // The backdrop's frame is top-left based; the root layer may not be flipped, so either vertical reading counts.
      let flipped = CGRect(x: frame.minX, y: root.bounds.height - frame.maxY, width: frame.width, height: frame.height)
      func within(_ b: CGRect) -> Bool {
        let across = f.minX <= b.minX + 1 && f.maxX >= b.maxX - 1
        let down = f.minY <= b.minY + 1 && f.maxY >= b.maxY - 1
        return across && down
      }
      return within(frame) || within(flipped)
    }
    // The twin hands its layer the picture's own CGImage (`contentsGravity` aspect fill over the card's box). SwiftUI's
    // `Image` hands Core Animation an image of its own (not a CGImage), in a box that is the picture aspect-filled over
    // the backdrop: the picture's proportions, as wide as the backdrop or about as tall (it reaches under the band).
    let artAspect = CGFloat(art.image.width) / CGFloat(art.image.height)
    func isPicture(_ contents: Any, _ box: CGRect) -> Bool {
      if CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
        let image = unsafeBitCast(contents as CFTypeRef, to: CGImage.self)
        return image === art.image || (image.width == art.image.width && image.height == art.image.height)
      }
      guard box.height > 0, abs(box.width / box.height - artAspect) <= artAspect * 0.005 else { return false }
      let asWide = abs(box.width - frame.width) <= 1
      let asTall = box.height >= frame.height - 1 && box.height <= frame.height + 60
      return asWide || asTall
    }
    func find(_ l: CALayer) -> CALayer? {
      guard !l.isHidden, l.opacity > 0 else { return nil }
      if let contents = l.contents {
        let box = l.convert(l.bounds, to: root)
        if covers(box), isPicture(contents, box) { return l }
      }
      for s in l.sublayers ?? [] { if let hit = find(s) { return hit } }
      return nil
    }
    return find(root)
  }

  /// The picture layer's own pixels: its CGImage as it is (the twin), else the layer drawn alone at its box's size
  /// (SwiftUI's image layer), before anything is composited over it.
  static func pictureLayerPNG(_ layer: CALayer, scale: CGFloat) -> Data? {
    if let contents = layer.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID {
      return E2ECapture.pngData(unsafeBitCast(contents as CFTypeRef, to: CGImage.self))
    }
    let w = Int((layer.bounds.width * scale).rounded()), h = Int((layer.bounds.height * scale).rounded())
    guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    cg.scaleBy(x: scale, y: scale)
    layer.render(in: cg)
    return cg.makeImage().flatMap { E2ECapture.pngData($0) }
  }

  /// The picture layer for the log: its box in the window, whether it holds the very bitmap, its scaling and filters.
  static func describePicture(_ l: CALayer, _ root: CALayer?) -> String {
    let box = root.map { l.convert(l.bounds, to: $0) } ?? l.frame
    let same = backdropPictureArt.map { art in l.contents.map { $0 as AnyObject } === art.image } ?? false
    let kind = l.contents.map { CFCopyTypeIDDescription(CFGetTypeID($0 as CFTypeRef)) as String } ?? "none"
    return "\(type(of: l)) box \(box) contents \(kind) same bitmap \(same) gravity \(l.contentsGravity.rawValue) rect \(l.contentsRect) "
      + "filters \(l.magnificationFilter.rawValue)/\(l.minificationFilter.rawValue)"
  }

  /// Every visible layer with contents whose box meets `frame`, for a failed guard's message (at most 8).
  static func layersWithContents(_ window: NSWindow, _ frame: CGRect) -> String {
    guard let root = window.contentView?.superview?.layer ?? window.contentView?.layer else { return "no root layer" }
    var lines: [String] = []
    func walk(_ l: CALayer) {
      guard !l.isHidden, lines.count < 8 else { return }
      if let contents = l.contents {
        let f = l.convert(l.bounds, to: root)
        if f.intersects(frame) { lines.append("\(type(of: l)) \(f) \(CFCopyTypeIDDescription(CFGetTypeID(contents as CFTypeRef)) as String)") }
      }
      for s in l.sublayers ?? [] { walk(s) }
    }
    walk(root)
    return lines.isEmpty ? "none" : lines.joined(separator: "; ")
  }

  /// The twin's public gradient route's own bytes (its layer's IOSurface, sRGB), attached under the same name as
  /// today's RenderBox pixels (`rb-backdrop-<what>.png`) so the two shaders' output can be diffed apart from Core
  /// Animation's compositing.
  static func attachPublicBackdrop(_ ctx: E2EContext, _ root: CALayer, _ frame: CGRect, _ what: String) {
    var found: CALayer?
    func walk(_ l: CALayer) {
      guard found == nil else { return }
      if l.contents != nil, !l.isHidden {
        let f = l.convert(l.bounds, to: root)
        if abs(f.minX - frame.minX) <= 1, abs(f.width - frame.width) <= 1 { found = l; return }
      }
      for s in l.sublayers ?? [] { walk(s) }
    }
    walk(root)
    guard let layer = found, let contents = layer.contents, CFGetTypeID(contents as CFTypeRef) == IOSurfaceGetTypeID() else {
      ctx.log("public backdrop \(what): no surface"); return
    }
    let surface = unsafeBitCast(contents as CFTypeRef, to: IOSurfaceRef.self)
    IOSurfaceLock(surface, .readOnly, nil)
    defer { IOSurfaceUnlock(surface, .readOnly, nil) }
    let w = IOSurfaceGetWidth(surface), h = IOSurfaceGetHeight(surface), bpr = IOSurfaceGetBytesPerRow(surface)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctxImage = CGContext(data: IOSurfaceGetBaseAddress(surface), width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: space,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
          let image = ctxImage.makeImage(), let png = E2ECapture.pngData(image) else { ctx.log("public backdrop \(what): no image"); return }
    ctx.log("public backdrop \(what): \(w)x\(h) scale \(layer.contentsScale) opaque \(layer.isOpaque) gravity \(layer.contentsGravity.rawValue)")
    ctx.attach(png, name: "rb-backdrop-\(E2EContext.slug(what)).png")
  }

  /// The twin's render route as its flag asks (`DEW_TWIN_RENDER`, older `DEW_TWIN_GRADIENT`; `public` by default, as
  /// `TwinRenderPath`). Today's app ignores it and draws through RenderBox.
  static var twinRoute: String {
    let vars = ProcessInfo.processInfo.environment
    return vars["DEW_TWIN_RENDER"] ?? vars["DEW_TWIN_GRADIENT"] ?? "public"
  }

  /// Whether an RBLayer sits at `frame` in `window`.
  static func hasRenderBoxBackdrop(_ window: NSWindow, _ frame: CGRect) -> Bool {
    guard let root = window.contentView?.superview?.layer ?? window.contentView?.layer, let rbLayer = NSClassFromString("RBLayer") else { return false }
    func walk(_ l: CALayer) -> Bool {
      if l.isKind(of: rbLayer), !l.isHidden {
        let f = l.convert(l.bounds, to: root)
        if abs(f.minX - frame.minX) <= 1, abs(f.width - frame.width) <= 1, abs(f.height - frame.height) <= 1 { return true }
      }
      return (l.sublayers ?? []).contains(where: walk)
    }
    return walk(root)
  }

  /// Every RenderBox / gradient layer in `window` with its frame in the window, scale, colour mode and pixel format,
  /// and the layers drawn after it that overlap it (to tell where the New Page gradient is drawn and what is over
  /// it).
  static func logGradientLayers(_ ctx: E2EContext, _ window: NSWindow, _ what: String) {
    guard let root = window.contentView?.superview?.layer ?? window.contentView?.layer else { return }
    var order: [CALayer] = []
    func walk(_ l: CALayer) {
      order.append(l)
      for s in l.sublayers ?? [] { walk(s) }
    }
    walk(root)
    func value(_ l: CALayer, _ key: String) -> String {
      guard l.responds(to: NSSelectorFromString(key)) else { return "-" }
      return l.value(forKey: key).map { "\($0)" } ?? "nil"
    }
    for (index, l) in order.enumerated() {
      let name = String(describing: type(of: l))
      guard name.contains("RB") || name.contains("Gradient"), l.bounds.width >= 200, l.bounds.height >= 200 else { continue }
      let frame = l.convert(l.bounds, to: root)
      ctx.log("gradient layers \(what): #\(index) \(name) frame \(frame) scale \(l.contentsScale) colorMode \(value(l, "colorMode")) "
              + "pixelFormat \(value(l, "pixelFormat")) format \(l.contentsFormat.rawValue) opacity \(l.opacity) hidden \(l.isHidden) "
              + "comp \(l.compositingFilter.map { "\($0)" } ?? "-") filters \(l.filters?.count ?? 0)")
      var above: [String] = []
      for later in order[(index + 1)...] where !later.isHidden && later.opacity > 0 {
        let lf = later.convert(later.bounds, to: root)
        guard lf.intersects(frame), lf.width * lf.height > 2000, later.backgroundColor != nil || later.contents != nil
                || later.compositingFilter != nil || !(later.filters ?? []).isEmpty else { continue }
        above.append("\(type(of: later)) \(lf.integral) op \(later.opacity) bg \(later.backgroundColor.flatMap { $0.components?.map { String(format: "%.3f", $0) }.joined(separator: ",") } ?? "-") comp \(later.compositingFilter.map { "\($0)" } ?? "-")")
        if above.count >= 12 { break }
      }
      ctx.log("gradient layers \(what): over #\(index): \(above.joined(separator: " | "))")
    }
  }

  static func logBackdrops(_ ctx: E2EContext, _ window: NSWindow, _ what: String) {
    guard let root = window.contentView?.superview?.layer ?? window.contentView?.layer else { return }
    var lines: [String] = []
    func walk(_ l: CALayer, _ depth: Int) {
      let name = String(describing: type(of: l))
      if name.contains("Backdrop") {
        let enabled = (l.value(forKey: "enabled") as? Bool).map { "\($0)" } ?? "?"
        let group = (l.value(forKey: "groupName") as? String) ?? "-"
        let aware = (l.value(forKey: "windowServerAware") as? Bool).map { "\($0)" } ?? "?"
        lines.append("\(name) depth \(depth) enabled \(enabled) aware \(aware) hidden \(l.isHidden) opacity \(l.opacity) "
                     + "size \(Int(l.bounds.width))x\(Int(l.bounds.height)) group \(group) filters \(l.filters?.count ?? 0)")
      }
      for s in l.sublayers ?? [] { walk(s, depth + 1) }
    }
    walk(root, 0)
    // What the glass's key look follows (MaxGlassKeyLook: the window key, or its top owner key, or main and the app active).
    var top = window
    while let up = top.parent, up !== window { top = up }
    // The big glass's own layer tree (its backdrop's parent, two levels): what each layer draws.
    func describe(_ l: CALayer) -> String {
      var parts = ["\(type(of: l)) \(Int(l.bounds.width))x\(Int(l.bounds.height)) op \(l.opacity)"]
      if let c = l.backgroundColor, let comps = c.components { parts.append("bg \(comps.map { String(format: "%.3f", $0) }.joined(separator: ","))") }
      if let f = l.compositingFilter { parts.append("comp \(f)") }
      if let fs = l.filters, !fs.isEmpty { parts.append("filters \(fs.map { ($0 as AnyObject).value(forKey: "name") as? String ?? "?" })") }
      if l.isHidden { parts.append("hidden") }
      if String(describing: type(of: l)).contains("Backdrop") {
        for key in ["scale", "marginWidth", "captureOnly", "allowsInPlaceFiltering", "ignoresOffscreenGroups",
                    "disablesOccludedBackdropBlurs", "usesGlobalGroupNamespace", "windowServerAware", "zoom", "reducesCaptureBitDepth"] {
          if let v = l.value(forKey: key) { parts.append("\(key) \(v)") }
        }
      }
      if l.contents != nil { parts.append("contents") }
      if l.mask != nil { parts.append("mask") }
      return parts.joined(separator: " ")
    }
    func biggest(_ l: CALayer) -> CALayer? {
      if String(describing: type(of: l)).contains("Backdrop"), l.bounds.width >= window.frame.width - 1 { return l }
      for s in l.sublayers ?? [] { if let f = biggest(s) { return f } }
      return nil
    }
    ctx.log("window \(what): opaque \(window.isOpaque) bg \(window.backgroundColor.description) style \(window.styleMask.rawValue) "
            + "shadow \(window.hasShadow) alpha \(window.alphaValue) class \(type(of: window))")
    if let big = biggest(root) {
      var chain: [CALayer] = []
      var l: CALayer? = big.superlayer
      while let up = l { chain.append(up); l = up.superlayer }
      for (i, up) in chain.reversed().enumerated() {
        ctx.log("  up\(i): \(describe(up)) opaque \(up.isOpaque) delegate \(up.delegate.map { String(describing: type(of: $0)) } ?? "-") siblings \((up.sublayers ?? []).count)")
      }
    }
    if let big = biggest(root), let parent = big.superlayer {
      ctx.log("glass tree in \(what) (parent \(describe(parent))):")
      for s in parent.sublayers ?? [] {
        ctx.log("  \(describe(s))")
        for t in (s.sublayers ?? []).prefix(6) { ctx.log("    \(describe(t))") }
      }
    }
    ctx.log("backdrops in \(what): \(lines.count); window key \(window.isKeyWindow) main \(window.isMainWindow) parent \(window.parent != nil) "
            + "owner key \(top.isKeyWindow) owner main \(top.isMainWindow) app active \(NSApp.isActive)")
    for line in lines.prefix(12) { ctx.log("  \(line)") }
  }

  enum Look: String { case light, dark, magic }

  /// Captures `window` (the main window by default) in each look, as `pixel/shell/<surface>/<state>/<look>`. The pointer
  /// is parked first unless `hover` puts it on a point (window coordinates of `window`), and it's put there again after
  /// each change of look. Other windows of ours that are up over it (a drag's preview panel) are captured beside it as
  /// `.../<look>-panel<N>`.
  static func snap(_ r: Rig, _ surface: String, _ state: String, looks: [Look] = [.light, .dark], window: NSWindow? = nil,
                   hover: NSPoint? = nil, settle: TimeInterval = 0.9, panels: Bool = false, key: Bool = true) async {
    let w = window ?? r.w
    for look in looks {
      // Key and in front, unless the state is the window not being key (a stray system window can take the focus on a
      // test Mac: a Peek was once captured with its window not key, greyed).
      if key { try? await r.ctx.env.ensureForeground(w) }
      let scheme: ColorSchemeSetting = look == .light ? .light : look == .dark ? .dark : .magic
      if r.app.colorScheme != scheme { r.app.colorScheme = scheme }
      if let hover { await E2EInput.hover(to: hover, in: w) } else { await park(r, in: w) }
      await r.ctx.sleep(settle)
      let name = "pixel/shell/\(surface)/\(state)/\(look.rawValue)"
      r.ctx.log("snap \(name): window \(w.frame) content \(w.contentView?.frame ?? .zero) screen \(w.screen?.visibleFrame ?? .zero) area \(w.screen.map { PixelScreen.area($0) } ?? .zero)")
      if r.ctx.capture(w, name) == nil { r.ctx.log("no capture: \(name)") }
      if panels {
        let others = NSApp.windows.filter { $0 !== w && $0.isVisible && $0.frame.intersects(w.frame) && $0.level >= w.level }
        for (i, panel) in others.enumerated() { r.ctx.capture(panel, "\(name)-panel\(i)") }
      }
    }
    r.app.colorScheme = r.savedScheme
  }

  static func add(_ s: E2ESuite) {
    // 1-2. The window's frame and the page card with a loaded page; the solid frame; focus mode.
    s.test("shell: window frame and loaded page", timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let r = try await rig(ctx)
      let env = try ctx.unwrap(r.app.commandSystem?.env, "command environment")
      let (_, tabs) = try await workspace(r, "Pixel frame", [try tabPage(r, 3), try tabPage(r, 8)])
      try await show(r, tabs[0])
      await snap(r, "frame", "rest", looks: [.light, .dark, .magic])
      r.app.forcesSolidFrame = true
      ctx.onCleanup { r.app.forcesSolidFrame = false }
      await snap(r, "frame", "solid", looks: [.light, .dark, .magic])
      r.app.forcesSolidFrame = false
      env.run(.focusMode)
      ctx.onCleanup { if r.app.focus.focusMode { env.run(.focusMode) } }
      await ctx.sleep(1.2)
      await snap(r, "frame", "focus-mode", looks: [.light, .dark, .magic])
      env.run(.focusMode)
      await ctx.sleep(1.2)
    }

    // 3-5. The page card's contents: loading, New Page, a load error, a focused text field (the typing ring).
    s.test("shell: page card contents", timeout: 150, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let r = try await rig(ctx)
      let env = try ctx.unwrap(r.app.commandSystem?.env, "command environment")
      let urls = [try tabPage(r, 4), try ctx.fixture("/slow", ["ms": "120000", "title": "Slow"]),
                  URL(string: "http://127.0.0.1:9/")!, try tabPage(r, 15)]
      let (_, tabs) = try await workspace(r, "Pixel card", urls)
      try await show(r, tabs[0])

      await r.d.e2eSelectTab(id: tabs[1])
      try await ctx.waitUntil("the slow page is shown, loading", timeout: 10) {
        r.d.e2eBrowser(tabID: tabs[1])?.state.isLoading == true && ctx.isDisplayed(r.d, r.w, tabs[1])
      }
      await ctx.sleep(1.5)
      await snap(r, "page-card", "loading")

      await r.d.e2eSelectTab(id: tabs[2])
      try await ctx.waitUntil("the refused page is shown", timeout: 15) {
        guard let t = try? tab(r, tabs[2]) else { return false }
        return r.app.displayedPrimaryTab?.id == t.id && r.d.e2eBrowser(tabID: tabs[2])?.state.isLoading == false
      }
      await ctx.sleep(1.5)
      await snap(r, "page-card", "error")

      await r.d.e2eSelectTab(id: tabs[3])
      let field = try await ctx.readyBrowser(r.d, r.w, tabs[3], fixtureReady: false)
      _ = try? await ctx.js(field, "(() => { const s = document.createElement('style'); s.textContent = '*{caret-color:transparent !important}'; document.documentElement.appendChild(s); const f = document.createElement('input'); f.style.cssText = 'margin:0 24px;font:16px system-ui;width:240px'; f.value = 'typing'; document.body.appendChild(f); f.focus(); return true })()")
      await ctx.sleep(1.0)
      await snap(r, "page-card", "typing")

      try await show(r, tabs[0])
      hookRenderBox()
      env.run(.newPage)
      try await ctx.waitUntil("New Page shows", timeout: 5) { E2EViewFrames.frame("content.newPageBackground", in: r.w) != nil }
      await ctx.sleep(0.5)
      ctx.log("pixel frames newPageBackground \(E2EViewFrames.frame("content.newPageBackground", in: r.w).map { "\($0)" } ?? "-")")
      logGradientLayers(ctx, r.w, "blank")
      expectRenderBoxBackdrop(ctx, r.w, "blank")
      for line in renderBoxLines { ctx.log("renderbox \(line)") }
      // The New Page's search field takes the keyboard: Esc would put it away, so the page is captured as it opens.
      await snap(r, "page-card", "blank", looks: [.light, .dark, .magic])
      await dismissCommandBar(r)
      if let id = r.d.e2eActiveTabID(), !tabs.contains(id) { await r.d.e2eCloseTab(id: id) }
      await dismissCommandBar(r)
    }

    // The twin draws with public API only unless a run asks for RenderBox
    // (`DEW_TWIN_RENDER=renderbox`, `TwinRenderPath`). After a New Page (its gradient) and the page cards (their shadow
    // slices) have drawn, the twin hasn't touched RenderBox: its two ways in mark the process (`DEW_TWIN_RENDERBOX_TOUCHED`)
    // and the gradient's runtime RBLayer class doesn't exist. Whether RenderBox is loaded is only logged: macOS 26.6.2 loads
    // it into every AppKit process (a 10-line AppKit app included). Today's app draws with it through SwiftUI: logged.
    // The setup preview's New Page backdrop is the other way to the gradient, so setup is opened to its
    // Look step (the preview drawn) before the check, too.
    s.test("twin: no RenderBox by default", timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let r = try await rig(ctx)
      let env = try ctx.unwrap(r.app.commandSystem?.env, "command environment")
      let (_, tabs) = try await workspace(r, "Pixel render", [try tabPage(r, 4)])
      try await show(r, tabs[0])
      env.run(.newPage)
      try await ctx.waitUntil("New Page shows", timeout: 5) { E2EViewFrames.frame("content.newPageBackground", in: r.w) != nil }
      await ctx.sleep(1.0)
      await dismissCommandBar(r)
      ctx.onCleanup {
        r.app.onboarding = nil
        SetupSnapshots.undo()
      }
      let system = try ctx.unwrap(SetupSnapshots.makeSystem(app: r.app), "setup system")
      r.app.onboarding = system
      try await ctx.waitUntil("setup's sources", timeout: 10) { !system.sources.isEmpty }
      system.leaveImport()
      try await ctx.waitUntil("setup preview shows", timeout: 10) { E2EViewFrames.frame("setup.preview", in: r.w) != nil }
      await ctx.sleep(1.0)
      ctx.log("render: setup page \(system.model.page.rawValue), preview \(E2EViewFrames.frame("setup.preview", in: r.w).map { "\($0)" } ?? "-")")
      let images = (0..<_dyld_image_count()).map { String(cString: _dyld_get_image_name($0)) }
      let loaded = images.contains { $0.contains("/RenderBox.framework/") }
      let module = String(reflecting: PixelShellSuites.self).split(separator: ".").first.map(String.init) ?? ""
      let isTwin = NSClassFromString("\(module).TwinRootView") != nil
      let touched = ProcessInfo.processInfo.environment["DEW_TWIN_RENDERBOX_TOUCHED"] ?? getenv("DEW_TWIN_RENDERBOX_TOUCHED").map { String(cString: $0) }
      let gradientLayerClass = NSClassFromString("TwinSwiftUIGradientLayer") != nil
      let asked = twinRoute
      ctx.log("render: \(isTwin ? "twin" : "today's app"), route \(asked), RenderBox \(loaded ? "loaded (by macOS)" : "not loaded"), "
              + "twin touched it: \(touched ?? "no"), runtime RBLayer class \(gradientLayerClass ? "made" : "not made")")
      if isTwin {
        if asked == "renderbox" {
          ctx.expect(touched != nil, "the twin's renderbox arm went through RenderBox")
        } else {
          ctx.expect(touched == nil, "the twin never touched RenderBox (route \(asked))", touched ?? "")
          ctx.expect(!gradientLayerClass, "the twin made no RenderBox layer class (route \(asked))")
        }
      }
      r.app.onboarding = nil
      SetupSnapshots.undo()
      await ctx.sleep(0.6)
      await dismissCommandBar(r)
      if let id = r.d.e2eActiveTabID(), !tabs.contains(id) { await r.d.e2eCloseTab(id: id) }
      await dismissCommandBar(r)
    }

    // What a New Page gradient redraw costs, the same steps in both apps: the window at its largest (the screen's
    // visible frame), the card redrawn at 40 sizes 1 pt apart (each `setFrame(display:)` and its commit timed), then the
    // corner dragged live (the display link's frames: how many, how many held past 1.5 refreshes, the longest). The twin
    // also logs each redraw itself (`DEW_TWIN_GRADIENT_TIMING=1`: `twin.gradient draw …` on stderr).
    s.test("shell: gradient redraw timing", timeout: 150, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let r = try await rig(ctx)
      let env = try ctx.unwrap(r.app.commandSystem?.env, "command environment")
      let (_, tabs) = try await workspace(r, "Pixel timing", [try tabPage(r, 4)])
      try await show(r, tabs[0])
      env.run(.newPage)
      try await ctx.waitUntil("New Page shows", timeout: 5) { E2EViewFrames.frame("content.newPageBackground", in: r.w) != nil }
      let saved = r.w.frame
      defer { r.w.setFrame(saved, display: true) }
      let screen = try ctx.unwrap(r.w.screen ?? NSScreen.main, "screen")
      r.w.setFrame(PixelScreen.area(screen), display: true)
      await ctx.sleep(1.0)
      let card = E2EViewFrames.frame("content.newPageBackground", in: r.w) ?? .zero
      ctx.log("gradient timing: screen \(screen.frame.size) visible \(screen.visibleFrame.size) scale \(r.w.backingScaleFactor), window \(r.w.frame.size), card \(card.size) = \(Int(card.width * r.w.backingScaleFactor))x\(Int(card.height * r.w.backingScaleFactor)) px, \(String(format: "%.0f", 1000.0 / Double(max(30, screen.maximumFramesPerSecond)))) ms frames")
      var steps: [Double] = []
      let big = r.w.frame
      for i in 0..<40 {
        var f = big
        f.size.width -= CGFloat(1 + i % 2)
        let t0 = CACurrentMediaTime()
        r.w.setFrame(f, display: true)
        CATransaction.flush()
        steps.append((CACurrentMediaTime() - t0) * 1000)
        await ctx.sleep(0.05)
      }
      let sorted = steps.sorted()
      ctx.log(String(format: "gradient timing: redraw at the largest card, setFrame+commit ms: median %.2f p90 %.2f max %.2f (n %d)",
                     sorted[sorted.count / 2], sorted[sorted.count * 9 / 10], sorted.last ?? 0, sorted.count))
      ctx.metric("gradient.redraw_largest_ms", samples: steps, unit: "ms")
      r.w.setFrame(big, display: true)
      await ctx.sleep(0.5)
      let timer = E2EFrameTimer()
      timer.start(on: try ctx.unwrap(r.w.contentView, "content view"), capacity: 600)
      let live = await LagInput.dragCorner(of: r.w, through: [CGVector(dx: -400, dy: 200), .zero, CGVector(dx: -400, dy: 200), .zero], stepsPerLeg: 30)
      let frames = timer.stop()
      let held = frames.filter { $0 > timer.refreshMs * 1.5 }
      ctx.log(String(format: "gradient timing: live resize %@, %d frames, %d held past 1.5 refreshes (%.1f ms), longest %.1f ms, total %.0f ms",
                     live ? "ran" : "didn't start", frames.count, held.count, timer.refreshMs * 1.5, frames.max() ?? 0, frames.reduce(0, +)))
      ctx.metric("gradient.live_resize_held_frames", samples: [Double(held.count)], unit: "count")
      ctx.metric("gradient.live_resize_longest_ms", samples: [frames.max() ?? 0], unit: "ms")
      ctx.expect(live, "the corner drag resized the window live")
      await dismissCommandBar(r)
      if let id = r.d.e2eActiveTabID(), !tabs.contains(id) { await r.d.e2eCloseTab(id: id) }
      await dismissCommandBar(r)
    }

    // The page card's levitation shadow during resizes, the same steps in both apps (the twin's slices come from
    // RenderBox under DEW_TWIN_RENDER=renderbox, its own Gaussian under cg): 40 resizes 1 pt apart at the largest card,
    // setFrame + commit timed, then a live corner drag's frames.
    s.test("shell: card shadow redraw timing", timeout: 150, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let r = try await rig(ctx)
      let (_, tabs) = try await workspace(r, "Pixel shadow timing", [try tabPage(r, 4)])
      try await show(r, tabs[0])
      let saved = r.w.frame
      defer { r.w.setFrame(saved, display: true) }
      let screen = try ctx.unwrap(r.w.screen ?? NSScreen.main, "screen")
      r.w.setFrame(PixelScreen.area(screen), display: true)
      await ctx.sleep(1.0)
      ctx.log("shadow timing: scale \(r.w.backingScaleFactor), window \(r.w.frame.size), \(String(format: "%.0f", 1000.0 / Double(max(30, screen.maximumFramesPerSecond)))) ms frames")
      var steps: [Double] = []
      let big = r.w.frame
      for i in 0..<40 {
        var f = big
        f.size.width -= CGFloat(1 + i % 2)
        let t0 = CACurrentMediaTime()
        r.w.setFrame(f, display: true)
        CATransaction.flush()
        steps.append((CACurrentMediaTime() - t0) * 1000)
        await ctx.sleep(0.05)
      }
      let sorted = steps.sorted()
      ctx.log(String(format: "shadow timing: resize at the largest card, setFrame+commit ms: median %.2f p90 %.2f max %.2f (n %d)",
                     sorted[sorted.count / 2], sorted[sorted.count * 9 / 10], sorted.last ?? 0, sorted.count))
      ctx.metric("shadow.resize_largest_ms", samples: steps, unit: "ms")
      r.w.setFrame(big, display: true)
      await ctx.sleep(0.5)
      let timer = E2EFrameTimer()
      timer.start(on: try ctx.unwrap(r.w.contentView, "content view"), capacity: 600)
      let live = await LagInput.dragCorner(of: r.w, through: [CGVector(dx: -400, dy: 200), .zero, CGVector(dx: -400, dy: 200), .zero], stepsPerLeg: 30)
      let frames = timer.stop()
      let held = frames.filter { $0 > timer.refreshMs * 1.5 }
      ctx.log(String(format: "shadow timing: live resize %@, %d frames, %d held past 1.5 refreshes (%.1f ms), longest %.1f ms, total %.0f ms",
                     live ? "ran" : "didn't start", frames.count, held.count, timer.refreshMs * 1.5, frames.max() ?? 0, frames.reduce(0, +)))
      ctx.metric("shadow.live_resize_held_frames", samples: [Double(held.count)], unit: "count")
      ctx.metric("shadow.live_resize_longest_ms", samples: [frames.max() ?? 0], unit: "ms")
      ctx.expect(live, "the corner drag resized the window live")
    }

    // 6. Split pages: both sides, either focused; the divider hovered and pressed.
    s.test("shell: split pages", timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let r = try await rig(ctx)
      let panel = r.app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let (ws, tabs) = try await workspace(r, "Pixel split", [try tabPage(r, 5)])
      let workspace = try ctx.unwrap(r.app.library.workspaces.first { $0.id.uuidString == ws }, "workspace")
      let main = try await show(r, tabs[0])
      let side = try ctx.unwrap(r.app.actions.createTab(in: workspace, url: try tabPage(r, 9), switchToTab: true, displayInSideView: true),
                                "side page")
      let sideID = side.id.uuidString
      ctx.onCleanup {
        workspace.liveState.focusedOn = .primary
        if panel.isShowingOrOpening { r.app.toggleSplitScreen() }
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
      }
      try await ctx.waitUntil("the split shows the side page, loaded", timeout: 15) {
        panel.showing && r.d.e2eBrowser(tabID: sideID)?.view.window === r.w && r.d.e2eBrowser(tabID: sideID)?.state.isLoading == false
      }
      let sideBrowser = try ctx.unwrap(r.d.e2eBrowser(tabID: sideID), "side browser")
      await ctx.sleep(1.0)
      workspace.liveState.focusedOn = .primary
      await snap(r, "split", "main-focused", looks: [.light, .dark, .magic])
      workspace.liveState.focusedOn = .secondary
      await snap(r, "split", "side-focused")
      workspace.liveState.focusedOn = .primary
      // The handle sits in the gutter between the two cards, at their middle height.
      let a = main.view.convert(main.view.bounds, to: nil), b = sideBrowser.view.convert(sideBrowser.view.bounds, to: nil)
      let handle = NSPoint(x: ((a.maxX + b.minX) / 2).rounded(), y: ((max(a.minY, b.minY) + min(a.maxY, b.maxY)) / 2).rounded())
      ctx.log("split handle at \(handle) (main \(a), side \(b))")
      await snap(r, "split", "divider-hover", hover: handle, settle: 0.6)
      await E2EInput.hover(to: handle, in: r.w)
      await ctx.sleep(0.3)
      let press = await E2EDragGesture.begin(at: handle, in: r.w, hold: 0.3)
      for look in [Look.light, .dark] {
        r.app.colorScheme = look == .light ? .light : .dark
        await ctx.sleep(0.9)
        ctx.capture(r.w, "pixel/shell/split/divider-pressed/\(look.rawValue)")
      }
      await press.release()
      r.app.colorScheme = r.savedScheme
      await ctx.sleep(0.5)
    }

    // 7. The find bar: open and empty, with matches, with none, its Done hovered.
    s.test("shell: find bar", timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let r = try await rig(ctx)
      let (_, tabs) = try await workspace(r, "Pixel find", [try ctx.fixture("/find/words.html")])
      try await show(r, tabs[0], ready: true)
      let live = try tab(r, tabs[0]).liveState
      ctx.onCleanup { live.isFinding = false; live.findQuery = "" }
      live.isFinding = true
      await ctx.sleep(0.8)
      await snap(r, "find-bar", "open-empty")
      live.isFinding = false
      await ctx.sleep(0.4)
      live.findQuery = "lantern"
      live.isFinding = true
      try await ctx.waitUntil("3 matches", timeout: 5) { live.findResult?.isFinal == true && live.findResult?.matchCount == 3 }
      await snap(r, "find-bar", "matches")
      if let done = E2EViewFrames.frame("findBar.done.\(tabs[0])", in: r.w) {
        await snap(r, "find-bar", "done-hover", hover: NSPoint(x: done.midX, y: done.midY), settle: 0.6)
      } else { ctx.log("no Done frame") }
      live.isFinding = false
      await ctx.sleep(0.4)
      // No count kept from the last search (the twin kept "1 of 3" past a close by `isFinding` and never searched
      // the new query; a behaviour row in the report, not a look).
      live.findResult = nil
      live.findQuery = "qzxjv"
      live.isFinding = true
      try await ctx.waitUntil("no matches", timeout: 5) { live.findResult?.isFinal == true && live.findResult?.matchCount == 0 }
      await snap(r, "find-bar", "no-matches")
    }

    // 8. Peek: open at rest over a locked page; a button hovered.
    s.test("shell: peek", timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine, .captures]) { ctx in
      let r = try await rig(ctx)
      let system = try ctx.unwrap(r.app.commandSystem, "command system")
      let (_, tabs) = try await workspace(r, "Pixel peek", [try tabPage(r, 6)])
      let page = try tab(r, tabs[0])
      let b = try await show(r, tabs[0])
      try await ctx.loadFixture(b, "/popup/links.html")
      page.locked = true
      page.lockedURL = page.url
      let mode = system.env.shortcuts.mappingMode
      ctx.onCleanup {
        system.env.setMappingMode(mode)
        page.locked = false
        if case .popup(let handle, _)? = r.app.modals.current { r.app.runtime.closePopup(handle); r.app.modals.dismissPopup(browserID: handle.id) }
      }
      system.env.setMappingMode(.modern)
      await E2EInput.click(at: try await ctx.windowPoint(for: "#blank", handle: b), in: r.w)
      @MainActor func peek() -> (any BrowserHandle)? {
        guard case .popup(let handle, _)? = r.app.modals.current, r.app.runtime.isPeek(handle) else { return nil }
        return handle
      }
      try await ctx.waitUntil("Peek shows, loaded", timeout: 10) { peek().map { !$0.state.isLoading && $0.state.url != nil } ?? false }
      try await ctx.waitUntil("its buttons show", timeout: 3) { E2EViewFrames.frame("peek.close", in: r.w) != nil }
      // Its page as still text (the fixture logs its events with times, which never match).
      if let p = peek() {
        _ = try? await ctx.js(p, "(() => { document.body.innerHTML = '<h1 style=\"font:600 24px system-ui;margin:24px\">Peek</h1>'; document.body.style.background = '#f4f0e8'; return true })()")
      }
      await ctx.sleep(1.0)
      await snap(r, "peek", "rest", looks: [.light, .dark, .magic])
      if let keep = E2EViewFrames.frame("peek.keep", in: r.w) {
        await snap(r, "peek", "button-hover", hover: NSPoint(x: keep.midX, y: keep.midY), settle: 0.6)
      } else { ctx.log("no peek.keep frame") }
    }

    // 9 (+ 1 not key, 5 popped out). A mini-window: at rest, its ✓ hovered; the main window behind it (not key) and the
    // popped-out page's placeholder in the main card.
    s.test("shell: mini-window", timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let r = try await rig(ctx)
      let (_, tabs) = try await workspace(r, "Pixel mini", [try tabPage(r, 2), try tabPage(r, 7)])
      try await show(r, tabs[0])
      await r.d.e2eOpenMiniWindow(tabID: tabs[1])
      try await ctx.waitUntil("the mini-window is up", timeout: 5) { r.d.e2eMiniWindow(tabID: tabs[1]) != nil }
      let mini = try ctx.unwrap(r.d.e2eMiniWindow(tabID: tabs[1]), "mini-window")
      ctx.onCleanup { mini.close() }
      if let screen = mini.screen ?? NSScreen.main {
        let v = PixelScreen.area(screen)
        mini.setFrame(NSRect(x: v.minX + 380, y: v.minY + 60, width: 640, height: 520), display: true)
      }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("its page loaded", timeout: 10) { r.d.e2eBrowser(tabID: tabs[1])?.state.isLoading == false }
      await ctx.sleep(1.0)
      logBackdrops(ctx, mini, "mini-window")
      logBackdrops(ctx, r.w, "main window")
      await snap(r, "mini-window", "rest", window: mini)
      // Every drawn layer in the title's middle, with its opacity: the title is the primary at 80 %, not full ink.
      for line in PixelSymbols.layers(in: mini, rect: NSRect(x: 230, y: 6, width: 170, height: 32)) { ctx.log("mini title layer \(line)") }
      // The label showing the page's title ("Tab 7"), if one does (the AppKit app's): its own opacity and its ink's alpha.
      @MainActor func labels(_ view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(labels)
      }
      for label in labels(mini.contentView?.superview ?? NSView()) where label.stringValue == "Tab 7" {
        ctx.log("mini title label \(type(of: label)) alpha \(label.alphaValue) layer \(label.layer?.opacity ?? -1) ink alpha \(label.textColor?.alphaComponent ?? -1) hidden \(label.isHiddenOrHasHiddenAncestor)")
      }
      // The title's ink on hover: it eases from 80 % to full (its colour under the hover's animation); 50 ms in, part
      // way, then settled.
      if let area = E2EViewFrames.frame("miniWindow.titleArea", in: mini) {
        await snap(r, "mini-window", "title-rest", looks: [.light], window: mini)
        // Frames back to back from the move onto the title, each with its time since the move.
        let start = CACurrentMediaTime()
        await E2EInput.hover(to: NSPoint(x: area.midX, y: area.midY), in: mini)
        for i in 0..<30 {
          let ms = Int((CACurrentMediaTime() - start) * 1000)
          ctx.capture(mini, "pixel/shell/mini-window/title-hover-f\(String(format: "%02d", i))-\(ms)ms/light")
          try? await Task.sleep(nanoseconds: 20_000_000)
        }
        r.app.colorScheme = r.savedScheme
      } else { ctx.log("no miniWindow.titleArea frame") }
      if let done = E2EViewFrames.frame("miniWindow.done.\(tabs[1])", in: mini) {
        await snap(r, "mini-window", "done-hover", window: mini, hover: NSPoint(x: done.midX, y: done.midY), settle: 0.6)
      } else { ctx.log("no miniWindow.done frame") }
      mini.makeKeyAndOrderFront(nil)
      await snap(r, "frame", "not-key", looks: [.light, .dark, .magic], key: false)
      await r.d.e2eSelectTab(id: tabs[1])
      mini.makeKeyAndOrderFront(nil)
      await ctx.sleep(0.8)
      await snap(r, "page-card", "popped-out")
    }

    // 9. A mini-window for a link from another app: "Keep in" + ⌄, the first link's tip, the ⌄ list open.
    s.test("shell: mini-window from another app", timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let r = try await rig(ctx)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (_, tabs) = try await workspace(r, "Pixel external", [try tabPage(r, 13)])
      try await show(r, tabs[0])
      let url = try ctx.fixture("/tab", ["n": "14", "via": "pixel-external"])
      if OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: r.app.library).closePopOut {
        try ctx.skip("this profile opens links from other apps in the main window")
      }
      delegate.open(url)
      try await ctx.waitUntil("the link's mini-window is open", timeout: 5) { r.app.effects.miniWindowTabs.contains { $0.url == url } }
      let page = try ctx.unwrap(r.app.effects.miniWindowTabs.first { $0.url == url }, "the link's page")
      let id = page.id.uuidString
      ctx.onCleanup { r.app.actions.removeTab(page, canUndo: false) }
      let mini = try ctx.unwrap(r.d.e2eMiniWindow(tabID: id), "mini-window")
      ctx.env.registerOwnWindow(mini)
      if let screen = mini.screen ?? NSScreen.main {
        let v = PixelScreen.area(screen)
        mini.setFrame(NSRect(x: v.minX + 380, y: v.minY + 60, width: 640, height: 520), display: true)
      }
      mini.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("\"Keep in\" in the header", timeout: 5) { E2EViewFrames.frame("miniWindow.openIn.\(id)", in: mini) != nil }
      try await ctx.waitUntil("its page loaded", timeout: 10) { r.d.e2eBrowser(tabID: id)?.state.isLoading == false }
      await ctx.sleep(1.0)
      let tip = E2EViewFrames.frame("miniWindow.tip.\(id)", in: mini) != nil
      await snap(r, "mini-window", tip ? "external-tip" : "external", window: mini)
      if tip, let dismiss = E2EViewFrames.frame("miniWindow.tip.dismiss", in: mini) {
        await E2EInput.hover(to: NSPoint(x: dismiss.midX, y: dismiss.midY), in: mini)
        await E2EInput.click(at: NSPoint(x: dismiss.midX, y: dismiss.midY), in: mini)
        try await ctx.waitUntil("the tip is gone", timeout: 3) { E2EViewFrames.frame("miniWindow.tip.\(id)", in: mini) == nil }
        await snap(r, "mini-window", "external", window: mini)
      }
      let chevron = try ctx.unwrap(E2EViewFrames.frame("miniWindow.openIn.list.\(id)", in: mini), "⌄")
      await E2EInput.hover(to: NSPoint(x: chevron.midX, y: chevron.midY), in: mini)
      await E2EInput.click(at: NSPoint(x: chevron.midX, y: chevron.midY), in: mini)
      @MainActor func listWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && E2EViewFrames.frame("miniWindow.openIn.popover", in: $0) != nil }
      }
      try await ctx.waitUntil("the workspace list shows", timeout: 3) { listWindow() != nil }
      let list = try ctx.unwrap(listWindow(), "workspace list")
      ctx.env.registerOwnWindow(list)
      await ctx.sleep(0.6)
      // The list holds the keyboard; a change of look while it's open is left out (light only: the run's look).
      ctx.capture(list, "pixel/shell/mini-window/list-open/list")
      ctx.capture(mini, "pixel/shell/mini-window/list-open/window")
      list.close()
    }

    // 1, 4. A private (incognito) workspace: the Ink frame with its outline, its New Page, a page in it.
    s.test("shell: private workspace", timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let r = try await rig(ctx)
      let wsID = try ctx.unwrap(r.app.createPrivateWorkspace(), "private workspace")
      ctx.onLateCleanup { [d = r.d] in await d.e2eDeleteWorkspace(id: wsID.uuidString) }
      try await ctx.waitUntil("the window shows it", timeout: 5) { r.app.showsIncognito }
      await ctx.sleep(1.2)
      await snap(r, "page-card", "incognito-new-page")
      let workspace = try ctx.unwrap(r.app.library.workspaces.first { $0.id == wsID }, "workspace")
      let page = try ctx.unwrap(r.app.actions.createTab(in: workspace, url: try tabPage(r, 12), switchToTab: true, displayInSideView: false), "page")
      _ = try await ctx.readyBrowser(r.d, r.w, page.id.uuidString, fixtureReady: false)
      await ctx.sleep(1.0)
      await snap(r, "frame", "incognito")
    }

    // 10. Toasts: one, two stacked, fanned out by hover, with an action, with key caps.
    s.test("shell: toasts", timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let r = try await rig(ctx)
      let (_, tabs) = try await workspace(r, "Pixel toasts", [try tabPage(r, 1)])
      try await show(r, tabs[0])
      let ids = ["px.toast.1", "px.toast.2", "px.toast.action", "px.toast.keys"]
      ctx.onCleanup { for id in ids { r.app.toasts.dismiss(id: id) } }
      _ = r.app.toasts.post(Toast(id: ids[0], title: "Download complete!", text: "file.dmg", icon: "arrow.down.circle.fill", sticky: true))
      try await ctx.waitUntil("the toast is up", timeout: 3) { E2EViewFrames.frame("toast.\(ids[0])", in: r.w) != nil }
      await snap(r, "toasts", "one", looks: [.light, .dark, .magic])
      _ = r.app.toasts.post(Toast(id: ids[1], title: "Page closed", text: "Tab 1", sticky: true))
      try await ctx.waitUntil("two toasts up", timeout: 3) { E2EViewFrames.frame("toast.\(ids[1])", in: r.w) != nil }
      await snap(r, "toasts", "two")
      if let card = E2EViewFrames.frame("toast.\(ids[1])", in: r.w) {
        await snap(r, "toasts", "fanned", hover: NSPoint(x: card.midX, y: card.midY), settle: 0.9)
      }
      r.app.toasts.dismiss(id: ids[0]); r.app.toasts.dismiss(id: ids[1])
      await park(r)
      await ctx.sleep(0.8)
      _ = r.app.toasts.post(Toast(id: ids[2], title: "Peek closed", sticky: true, action: Toast.Action(title: "Undo", shortcutHint: ["⌘", "Z"]) {}))
      try await ctx.waitUntil("the action toast is up", timeout: 3) { E2EViewFrames.frame("toast.\(ids[2])", in: r.w) != nil }
      await snap(r, "toasts", "action")
      r.app.toasts.dismiss(id: ids[2])
      await ctx.sleep(0.8)
      _ = r.app.toasts.post(Toast(id: ids[3], title: "Next time, try the Dew way!", icon: "keyboard.fill", sticky: true,
                                  keys: Shortcut("n", [.option]).strings, keysLabel: "Hit"))
      try await ctx.waitUntil("the key caps toast is up", timeout: 3) { E2EViewFrames.frame("toast.\(ids[3])", in: r.w) != nil }
      await snap(r, "toasts", "keys")
    }

    // 13. The menu bar item (agents): their tests.
    s.addTests(at: "shell.menuBarItem")

    // 14 (real screen only: a virtual Mac refuses full screen). The main window in macOS full screen, a page in it.
    s.test("shell 2x: full screen", timeout: 90, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let r = try await rig(ctx)
      let (_, tabs) = try await workspace(r, "Pixel full screen", [try tabPage(r, 16)])
      try await show(r, tabs[0])
      r.w.toggleFullScreen(nil)
      ctx.onCleanup {
        if r.w.styleMask.contains(.fullScreen) { r.w.toggleFullScreen(nil); await ctx.sleep(1.5) }
      }
      try await ctx.waitUntil("full screen", timeout: 6) { r.w.styleMask.contains(.fullScreen) }
      await ctx.sleep(1.5)
      await snap(r, "frame", "full-screen", looks: [.light, .dark, .magic])
    }

    // 12. Drag previews: a page row mid-drag over the page, and over the split drop target; one drag per look, the look set
    // before it starts (a preview takes its look as it opens).
    s.test("shell: drag previews", timeout: 150, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let r = try await rig(ctx)
      let (_, tabs) = try await workspace(r, "Pixel drag", [try tabPage(r, 10), try tabPage(r, 11)])
      try await show(r, tabs[0])
      for look in [Look.light, .dark] {
        r.app.colorScheme = look == .light ? .light : .dark
        await park(r)
        await ctx.sleep(0.9)
        let row = try ctx.unwrap(await ctx.rowFrame(r.d, tabs[1]), "row frame")
        let press = NSPoint(x: row.minX + min(70, row.width / 3), y: row.midY)
        let g = try await ctx.pressRow(r.d, r.w, tabs[1], at: press, readAt: row)
        let content = try ctx.unwrap(r.w.contentView?.bounds, "content")
        @MainActor func shot(_ state: String) {
          let name = "pixel/shell/drag/\(state)/\(look.rawValue)"
          ctx.capture(r.w, name)
          let others = NSApp.windows.filter { $0 !== r.w && $0.isVisible && $0.frame.intersects(r.w.frame) }
          for (i, panel) in others.enumerated() { ctx.capture(panel, "\(name)-panel\(i)") }
        }
        await g.move(to: NSPoint(x: content.midX + 40, y: content.midY + 40), duration: 0.4)
        await g.hover(1.0)
        shot("row-over-page")
        if let target = r.d.e2eSplitDropTargetFrame() {
          await g.move(to: NSPoint(x: target.midX, y: target.midY), duration: 0.3)
          await g.hover(1.0)
          shot("over-split-target")
        } else { ctx.log("no split drop target frame") }
        // Back where it started before letting go: nothing moves.
        await g.move(to: press, duration: 0.3)
        await g.hover(0.3)
        await g.release()
        await ctx.sleep(0.6)
      }
      r.app.colorScheme = r.savedScheme
    }
  }
}
