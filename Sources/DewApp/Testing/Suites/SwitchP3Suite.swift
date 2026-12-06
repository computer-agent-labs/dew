#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import ScreenCaptureKit

/// Settings' on switches in the accent's own Display P3 colour (`SwitchTrackP3`, DewCore): AppKit clips a switch's tint to sRGB,
/// so mandarin drew duller than every other mandarin fill. Explicit: it needs the active look, so a background run
/// passes `--screenshots-appear-active` (or it runs in front).
final class SwitchP3Suites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("switch-p3", explicitOnly: true) { s in
      s.test("Settings' on switches draw the accent in Display P3 (General and Advanced, light and dark)", requires: [.shellDriver]) { ctx in
        try await Self.settingsSwitches(ctx)
      }
    }]
  }

  @MainActor static func settingsSwitches(_ ctx: E2EContext) async throws {
    if E2EBackground.enabled && !E2EScreenshotsAppearActive.enabled {
      try ctx.skip("needs the active look: --screenshots-appear-active in background mode")
    }
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    // The window in Display P3 for the takes, so its pixels keep colours past sRGB; its style and behaviour as they were
    // after (setting the colour space back turns `.resizable` on again).
    let style = w.styleMask, behavior = w.collectionBehavior, space = w.colorSpace
    w.colorSpace = .displayP3
    defer {
      w.colorSpace = space
      w.styleMask = style
      w.collectionBehavior = behavior
      env.modals.dismiss()
      app.colorScheme = .light
    }
    for dark in [false, true] {
      app.colorScheme = dark ? .dark : .light
      for (name, pane) in [("general", PreferencesCategory.general), ("advanced", .advanced)] {
        let take = "\(name)-\(dark ? "dark" : "light")"
        env.modals.present(.accountPreferences(pane))
        await ctx.sleep(1.5)
        E2EScreenshotsAppearActive.refresh()
        await ctx.sleep(0.5)
        let toggle = try ctx.unwrap(onSwitches(in: w).first, "an on switch in \(take)")
        let accent = app.palette.accent
        let want = try ctx.unwrap(p3Levels(resolved(accent, toggle.effectiveAppearance)), "the accent in P3")
        // In process: the track's fills, as the window server is handed them.
        let fills = (toggle.subviews.first?.layer?.sublayers ?? []).compactMap(\.backgroundColor).filter { $0.alpha > 0.5 }
        let fillLevels = fills.compactMap(p3Levels)
        ctx.log("\(take): accent P3 \(want); track fills P3 \(fillLevels) (alphas \(fills.map(\.alpha)))")
        ctx.expect(fillLevels.contains(want), "\(take): a track fill is the accent in P3 \(want)", "fills \(fillLevels)")
        // On screen, for people: beside the switch, inside Settings, a plain layer of the accent the same size, and the
        // window through ScreenCaptureKit in Display P3. `CGWindowListCreateImage` (`ctx.capture`) clips to the screen's
        // sRGB on a test Mac, a plain P3 fill included.
        let host = try ctx.unwrap(toggle.superview, "the switch's row")
        let reference = NSView(frame: toggle.frame.offsetBy(dx: -(toggle.frame.width + 8), dy: 0))
        reference.wantsLayer = true
        reference.layer?.backgroundColor = resolved(accent, toggle.effectiveAppearance)
        host.addSubview(reference)
        await ctx.sleep(0.3)
        let shot = Shot()
        let outcome = await withTimeout(8) { shot.image = try await screenCaptureP3(w) }
        if let image = shot.image {
          if let png = E2ECapture.pngData(image) { _ = ctx.attach(png, name: "switch-p3-\(take)-sck.png") }
          let frame = toggle.convert(toggle.bounds, to: nil), r = reference.convert(reference.bounds, to: nil)
          ctx.log("\(take): ScreenCaptureKit P3: track \(pixelP3(image, w, NSPoint(x: frame.minX + frame.width * 0.25, y: frame.midY)) ?? []), reference \(pixelP3(image, w, NSPoint(x: r.midX, y: r.midY)) ?? []) (image space \(image.colorSpace?.name as String? ?? "-"))")
        } else {
          ctx.log("\(take): ScreenCaptureKit P3: none (\(outcome); Screen Recording?)")
        }
        reference.removeFromSuperview()
        env.modals.dismiss()
        try await ctx.waitUntil("Settings closed", timeout: 3) { env.modals.modal == nil }
        await ctx.sleep(0.4)
      }
    }
  }

  /// `color` as `appearance` draws it, opaque, in extended sRGB.
  @MainActor static func resolved(_ color: NSColor, _ appearance: NSAppearance) -> CGColor? {
    var out: NSColor?
    appearance.performAsCurrentDrawingAppearance { out = color.usingColorSpace(.extendedSRGB) }
    return out?.withAlphaComponent(1).cgColor
  }

  @MainActor final class Shot { var image: CGImage? }

  /// `window` as the window server has it, through ScreenCaptureKit in Display P3.
  @MainActor static func screenCaptureP3(_ window: NSWindow) async throws -> CGImage? {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let scWindow = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else { return nil }
    let config = SCStreamConfiguration()
    config.width = Int(scWindow.frame.width * window.backingScaleFactor)
    config.height = Int(scWindow.frame.height * window.backingScaleFactor)
    config.scalesToFit = false
    config.showsCursor = false
    config.colorSpaceName = CGColorSpace.displayP3
    config.pixelFormat = kCVPixelFormatType_64RGBAHalf
    return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: scWindow), configuration: config)
  }

  /// Visible switches that are on, top to bottom.
  @MainActor static func onSwitches(in window: NSWindow) -> [NSSwitch] {
    var found: [NSSwitch] = []
    func walk(_ view: NSView) {
      if let s = view as? NSSwitch, s.state == .on, s.isEnabled, !s.isHiddenOrHasHiddenAncestor, s.visibleRect.width >= s.bounds.width - 1 {
        found.append(s)
        return
      }
      view.subviews.forEach(walk)
    }
    if let content = window.contentView { walk(content) }
    return found.sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
  }

  static func p3Levels(_ color: CGColor?) -> [Int]? {
    guard let p3 = CGColorSpace(name: CGColorSpace.displayP3),
          let c = color?.converted(to: p3, intent: .defaultIntent, options: nil)?.components, c.count >= 3 else { return nil }
    return c.prefix(3).map { Int(($0 * 255).rounded()) }
  }

  /// The pixel at `point` (window coordinates, bottom-left) of a capture of `window`, in Display P3.
  @MainActor static func pixelP3(_ image: CGImage, _ window: NSWindow, _ point: NSPoint) -> [Int]? {
    let scale = CGFloat(image.width) / window.frame.width
    let x = Int(point.x * scale), y = Int((window.frame.height - point.y) * scale)
    guard x >= 0, y >= 0, x < image.width, y < image.height, let crop = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
          let space = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
    var buf = [UInt8](repeating: 0, count: 4)
    guard let context = CGContext(data: &buf, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return buf.prefix(3).map(Int.init)
  }
}
