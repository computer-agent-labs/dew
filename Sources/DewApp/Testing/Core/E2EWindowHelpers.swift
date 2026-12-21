#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CoreImage
import DewCore

/// Window helpers every area's suites use: a tagged view found in any window, a click on it, and review stills of a
/// window with its popovers laid in, light and dark.
@MainActor
enum E2EWindowHelpers {
  /// Clicks a control tagged `.e2eFrame(id)` in `w` with a real click.
  static func click(_ ctx: E2EContext, _ id: String, in w: NSWindow) async throws {
    let frame = try await ctx.visibleControl(id, in: w, id)
    await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
  }

  /// A tagged view in any window (popovers are their own windows).
  static func frameInAnyWindow(_ ctx: E2EContext, _ id: String, timeout: TimeInterval = 5) async throws -> (window: NSWindow, frame: NSRect) {
    var found: (NSWindow, NSRect)?
    try await ctx.waitUntil("\(id) on screen", timeout: timeout) {
      for window in NSApp.windows where window.isVisible {
        if let frame = E2EViewFrames.frame(id, in: window) { found = (window, frame); return true }
      }
      return false
    }
    let (window, frame) = try ctx.unwrap(found, id)
    return (window, frame)
  }

  /// `window` light then dark, for people (review stills), in a shots run only (`E2EShots`): a routine run takes none,
  /// and skips the theme flips and the waits for them.
  static func captureBothAppearances(_ ctx: E2EContext, _ window: NSWindow, _ name: String, always: Bool = false,
                                     includingToolTips: Bool = false, prepare: (@MainActor () async throws -> Void)? = nil) async throws {
    guard always || E2EShots.enabled else { return }
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let saved = app.preferences.colorScheme
    defer { app.colorScheme = saved }
    for scheme in [ColorSchemeSetting.light, .dark] {
      app.colorScheme = scheme
      await ctx.sleep(0.8)
      E2ESettledCapture.recomposite(window)
      try await prepare?()
      captureWithPopovers(ctx, window, "\(name)-\(scheme.rawValue)", extendsCanvas: includingToolTips, includingToolTips: includingToolTips)
    }
  }

  /// `window` as `ctx.capture` takes it, with any of Dew's popovers over it (`DewPopover`: its bubble's window and its
  /// shadow's, child windows a capture of the window alone leaves out) laid in at their frames, back to front. Every
  /// image is one of our own windows taken alone (`windowImage`), as `ctx.capture` takes them: no capture of the screen.
  /// `extendsCanvas`: the picture grows to take in a popover that reaches past the window's edge (a list under a button
  /// at its top right), clear where neither is.
  @discardableResult
  static func captureWithPopovers(_ ctx: E2EContext, _ window: NSWindow, _ name: String, extendsCanvas: Bool = false,
                                  includingToolTips: Bool = false) -> CGImage? {
    // A popover's own popovers too (the model menu's permission picker, a child of its window), back to front.
    func descendants(_ w: NSWindow) -> [NSWindow] { (w.childWindows ?? []).flatMap { [$0] + descendants($0) } }
    let popovers = descendants(window)
      .filter { $0.isVisible && $0.alphaValue > 0.05 && (isPopoverPart($0) || (includingToolTips && $0 is ToolTipWindow)) }
      .sorted { $0.orderedIndex > $1.orderedIndex }
    guard !popovers.isEmpty, !(E2EPrivacy.enabled && !E2EPrivacy.keepsCaptures),
          let base = E2ECapture.windowImage(window) else { return ctx.capture(window, name) }
    let scale = CGFloat(base.width) / window.frame.width
    // The canvas in the window's points (bottom-left origin): the window, and with `extendsCanvas` every popover too.
    var bounds = CGRect(origin: .zero, size: window.frame.size)
    if extendsCanvas {
      for child in popovers { bounds = bounds.union(child.frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)) }
    }
    let shift = CGPoint(x: -bounds.minX * scale, y: -bounds.minY * scale)
    let baseRect = CGRect(x: 0, y: 0, width: base.width, height: base.height)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let canvas = CGContext(data: nil, width: Int((bounds.width * scale).rounded()), height: Int((bounds.height * scale).rounded()),
                                 bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return ctx.capture(window, name) }
    canvas.draw(base, in: baseRect.offsetBy(dx: shift.x, dy: shift.y))
    let blurred = CIImage(cgImage: base).clampedToExtent().applyingGaussianBlur(sigma: glassBlur * scale)
    let renderer = CIContext(options: [.useSoftwareRenderer: false])
    for child in popovers {
      guard let image = E2ECapture.windowImage(child) else { continue }
      // CoreGraphics' origin is the bottom left, as the screen's.
      let frame = child.frame
      let rect = CGRect(x: (frame.minX - window.frame.minX) * scale, y: (frame.minY - window.frame.minY) * scale,
                        width: frame.width * scale, height: frame.height * scale)
      // The bubble's live glass blurs what's under it on screen; a window taken alone has none of that, so the window
      // under its bubble is blurred here, inside the bubble's own pixels (its shadow's window is left as it is).
      if !String(describing: type(of: child)).contains("BubbleShadow") {
        // The blur only where the bubble's own pixels are (its alpha), the window as it was elsewhere. The mask is the
        // whole bubble, laid on its whole `rect` (laid on the part inside the window, a bubble past the
        // window's edge put its tip's mask under the button, a second tip); only the patch is cut to the window.
        let whole = rect.integral
        let area = whole.intersection(baseRect)
        let mask = CIImage(cgImage: image)
          .transformed(by: CGAffineTransform(scaleX: whole.width / CGFloat(image.width), y: whole.height / CGFloat(image.height))
            .concatenating(CGAffineTransform(translationX: whole.minX, y: whole.minY)))
        let under = blurred.applyingFilter("CIBlendWithAlphaMask",
                                           parameters: ["inputBackgroundImage": CIImage(cgImage: base), "inputMaskImage": mask])
        if !area.isEmpty, let patch = renderer.createCGImage(under, from: area) { canvas.draw(patch, in: area.offsetBy(dx: shift.x, dy: shift.y)) }
      }
      canvas.draw(image, in: rect.offsetBy(dx: shift.x, dy: shift.y))
    }
    guard let composed = canvas.makeImage() else { return ctx.capture(window, name) }
    ctx.log("\(name): \(popovers.count) popover window(s) laid in: \(popovers.map { NSStringFromRect($0.frame) })")
    if let png = E2ECapture.pngData(composed) { _ = ctx.attach(png, name: E2EContext.slug(name) + ".png", allowedWhenPrivate: E2EPrivacy.keepsCaptures) }
    return composed
  }

  /// How far the live glass blurs what's under a popover, in points (about the glass recipe's, `MaxGlassMaterial`).
  static let glassBlur: CGFloat = 15

  /// A part of a `DewPopover` on screen: its bubble's window or its shadow's (both DewCore's own classes).
  static func isPopoverPart(_ window: NSWindow) -> Bool {
    let name = String(describing: type(of: window))
    return name.contains("Popover") || name.contains("BubbleShadow")
  }
}
