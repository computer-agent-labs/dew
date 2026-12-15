#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CoreImage
import DewCore

/// Diagnostics (explicit only): the pictures' Core Image contexts (`PictureContext`, the New Page frost's, the agent
/// glow's) through the app's own drawing code, once the launch has settled: footprint kept and let go, each one's draw
/// times, a theme switch's frame after a release, and the footprint after a real idle stretch.
final class UIGlassMemoryProbes: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiprobe-glass-memory", explicitOnly: true) { s in
      s.test("glass pictures: all seven contexts", timeout: 120, requires: [.shellDriver]) { ctx in
        _ = try await ctx.shell()
        // `keep`: each context held for the run, as one kept for the app's life would be; `free` (default): let go once idle.
        let keep = ProcessInfo.processInfo.arguments.contains("--glass-seven=keep")
        await ctx.sleep(6)
        let base = GlassProbe.footprintMB()
        let first = Seven.draw(keep: keep)
        let after = GlassProbe.footprintMB()
        // As past the release time (kept ones stay: `kept` holds them).
        Seven.letGoAll()
        await ctx.sleep(3)
        let idle = GlassProbe.footprintMB()
        let held = Seven.held.map { $0 ? "y" : "n" }.joined()
        // Again: `free` makes each context again.
        let again = Seven.draw(keep: keep)
        var line = String(format: "seven %@: MB base %.1f, after drawing %.1f (+%.1f), idle %.1f (+%.1f), held %@; first vs again:",
                          keep ? "keep" : "free", base, after, after - base, idle, idle - base, held)
        for (name, (a, b)) in zip(Seven.names, zip(first, again)) {
          let ra = a.map(Seven.rgba), rb = b.map(Seven.rgba)
          let worst = zip(ra ?? [], rb ?? []).map { abs(Int($0) - Int($1)) }.max() ?? -1
          line += " \(name) \(ra == nil || rb == nil ? "missing" : "max \(worst)")"
          if let a, let png = E2ECapture.pngData(a) { _ = ctx.attach(png, name: "seven-\(name).png", allowedWhenPrivate: true) }
          if let ra { _ = ctx.attach(Data(ra), name: "seven-\(name)-\(a!.width)x\(a!.height).rgba", allowedWhenPrivate: true) }
        }
        // The archived card's rest picture as a hover's end draws it: grayed off the main thread (`restLookOffMain`).
        if let drawing = ArchivedWorkspaceCard.restDrawing(Seven.card, size: Seven.card.bounds.size, scale: 2) {
          let offMain = await withCheckedContinuation { (done: CheckedContinuation<Seven.Picture, Never>) in
            ArchivedWorkspaceCard.restLookOffMain(drawing) { done.resume(returning: Seven.Picture(image: $0)) }
          }
          let ra = first[2].map(Seven.rgba), rb = offMain.image.map(Seven.rgba)
          let worst = zip(ra ?? [], rb ?? []).map { abs(Int($0) - Int($1)) }.max() ?? -1
          line += "; archived-rest off main vs on main \(ra == nil || rb == nil ? "missing" : "max \(worst)")"
        }
        ctx.log(line)
        ctx.metric("probe.seven.after_mb", after - base, unit: "MB")
        ctx.metric("probe.seven.idle_mb", idle - base, unit: "MB")
      }
      s.test("glass pictures: one context's timing", timeout: 120, requires: [.shellDriver]) { ctx in
        _ = try await ctx.shell()
        // `--glass-one=NAME`: one of `Seven.names`, or `archived-rest-main` (what a hover's end draws on the main thread).
        let name = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--glass-one=") }.map { String($0.dropFirst(12)) } ?? "glass"
        await ctx.sleep(6)
        let heldBefore = Seven.heldLine
        let first = Seven.time(name)
        // As past the release time: every one of the seven let go.
        Seven.letGoAll()
        await ctx.sleep(3)
        let heldLetGo = Seven.heldLine
        let again = Seven.time(name)
        let warm = Seven.time(name)
        ctx.log(String(format: "one %@: main thread %@, first %.1f ms, after release %.1f ms, warm %.1f ms; held before %@, after letting go %@",
                       name, GlassProbe.onMainThread() ? "yes" : "no", first, again, warm, heldBefore, heldLetGo))
        ctx.metric("probe.one.first_ms", first, unit: "ms")
        ctx.metric("probe.one.again_ms", again, unit: "ms")
        ctx.metric("probe.one.warm_ms", warm, unit: "ms")
      }
      s.test("glass pictures: one frame after a quiet minute", timeout: 120, requires: [.shellDriver]) { ctx in
        _ = try await ctx.shell()
        await ctx.sleep(6)
        _ = Seven.draw(keep: false)
        // As past the release time, then what a theme switch redraws in one frame: the carve, the glass, a placeholder
        // and Settings' still, back to back.
        Seven.letGoAll()
        await ctx.sleep(3)
        let parts = ["carve", "glass", "archived-placeholder", "settings"].map { ($0, Seven.time($0)) }
        // A second context with the same options, made while the shared one lives: what one context each would add.
        let t0 = Date()
        let srgb = Seven.srgb
        let second = CIContext(options: [.workingColorSpace: srgb, .outputColorSpace: srgb])
        let extent = CGRect(x: 0, y: 0, width: 8, height: 8)
        _ = second.createCGImage(CIImage(color: .black).cropped(to: extent).applyingGaussianBlur(sigma: 3).cropped(to: extent), from: extent)
        let secondMs = Date().timeIntervalSince(t0) * 1000
        let total = parts.map(\.1).reduce(0, +)
        ctx.log(String(format: "frame: %@; total %.1f ms; a second context made beside it %.1f ms", parts.map { String(format: "%@ %.1f ms", $0.0, $0.1) }
          .joined(separator: ", "), total, secondMs))
        ctx.metric("probe.frame.total_ms", total, unit: "ms")
        ctx.metric("probe.frame.second_context_ms", secondMs, unit: "ms")
      }
      s.test("glass pictures: real idle after ordinary use", timeout: 180, requires: [.shellDriver]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        await ctx.sleep(6)
        let base = GlassProbe.footprintMB()
        let madeBefore = PictureContext.sRGB.made
        // Ordinary use: a folder's card with two pages in the sidebar (its carve drawn), then every picture once.
        let t = try await ctx.workspace(d, "Probe", tree: [("a", []), ("b", []), ("c", [])])
        let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
        let pages = workspace.tabs.filter { $0.id.uuidString == t["a"] || $0.id.uuidString == t["b"] }
        _ = try ctx.unwrap(app.actions.group(pages), "a folder of two pages")
        try await ctx.waitUntil("the folder's card", timeout: 5) { CardSlice.drewCarves }
        await ctx.sleep(1)
        _ = Seven.draw(keep: false)
        let used = GlassProbe.footprintMB()
        let carves = CardSlice.drewCarves
        // Then 75 s with no picture drawn, the pointer passing over the sidebar's divider every 2 s as on the way to
        // the page (in, a step, out, quicker than the pill's dwell).
        let divider = try ctx.unwrap(GlassProbe.find(SidebarDivider.self, in: w.contentView), "the sidebar's divider")
        let madeUsed = PictureContext.sRGB.made
        let start = Date()
        var passes = 0
        while Date().timeIntervalSince(start) < 75 {
          let mid = divider.convert(CGPoint(x: divider.bounds.midX, y: divider.bounds.midY), to: nil)
          for (i, x) in [-1.0, 0, 1].enumerated() {
            guard let e = NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: mid.x + x, y: mid.y), modifierFlags: [], timestamp: 0,
                                             windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { continue }
            if i == 0 { divider.mouseEntered(with: e) } else if i == 1 { divider.mouseMoved(with: e) } else { divider.mouseExited(with: e) }
            await ctx.sleep(0.03)
          }
          passes += 1
          await ctx.sleep(2)
        }
        let idle = GlassProbe.footprintMB()
        ctx.log(String(format: "idle: MB base %.1f, after use %.1f (+%.1f), after 75 s and %d divider passes %.1f (+%.1f); carves drawn %@; made in use %d, in the idle stretch %d; held %@",
                       base, used, used - base, passes, idle, idle - base, carves ? "yes" : "no", madeUsed - madeBefore,
                       PictureContext.sRGB.made - madeUsed, Seven.heldLine))
        ctx.metric("probe.idle.used_mb", used - base, unit: "MB")
        ctx.metric("probe.idle.idle_mb", idle - base, unit: "MB")
      }
    }]
  }
}

/// One fixed picture through each of the seven contexts' own drawing code.
@MainActor
private enum Seven {
  static let names = ["glass", "carve", "archived-rest", "archived-placeholder", "settings", "new-page-frost", "agent-glow"]
  static var kept: [CIContext] = []
  /// The contexts the seven draw with: the shared sRGB one (glass, carve, archived rest and placeholder, Settings), the
  /// New Page frost's for sRGB and the agent glow's.
  static var contexts: [IdleShared<CIContext>] { [PictureContext.sRGB, NewPage.frostContext(srgb), AgentGlowPicture.context] }
  static var held: [Bool] { contexts.map(\.isHeld) }
  static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

  static var heldLine: String { held.map { $0 ? "y" : "n" }.joined() }

  /// A picture handed back from another queue.
  struct Picture: @unchecked Sendable {
    let image: CGImage?
  }

  /// Each one let go now, as its release time would (none in use).
  static func letGoAll() {
    for c in contexts { c.letGoIfIdle() }
  }

  /// Milliseconds `name`'s picture takes to draw here.
  static func time(_ name: String) -> Double {
    let t0 = Date()
    _ = one(name)
    return Date().timeIntervalSince(t0) * 1000
  }

  /// A settled-size still (Settings' sheet, a New Page's picture) to blur: 1400 x 1000 px.
  static let still: CGImage = {
    let c = CGContext(data: nil, width: 1400, height: 1000, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.3, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: 1400, height: 1000))
    c.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    c.fill(CGRect(x: 200, y: 300, width: 700, height: 160))
    return c.makeImage()!
  }()

  /// A card's content as a layer (the archived card's rest picture draws one), 240 x 300 pt.
  static let card: CALayer = {
    let layer = CALayer()
    layer.frame = CGRect(x: 0, y: 0, width: 240, height: 300)
    layer.backgroundColor = CGColor(srgbRed: 0.85, green: 0.35, blue: 0.2, alpha: 1)
    let bar = CALayer()
    bar.frame = CGRect(x: 20, y: 20, width: 120, height: 12)
    bar.backgroundColor = CGColor(srgbRed: 0.1, green: 0.4, blue: 0.9, alpha: 1)
    layer.addSublayer(bar)
    return layer
  }()

  /// One fixed picture through `name`'s own drawing code, at the size the app draws it: drawn, not taken from the
  /// pictures kept by look.
  static func one(_ name: String) -> CGImage? {
    switch name {
    case "glass":
      return PressedInGlass.Picture.draw(PressedInGlass.Key(width: 38, height: 38, cornerRadius: 10, dark: false, scale: 2))
    case "carve":
      let box = CGRect(x: 4, y: 4, width: 192, height: 40)
      let outline = CGPath(roundedRect: box, cornerWidth: 12, cornerHeight: 12, transform: nil)
      return CardSlice.bakeCarve(size: CGSize(width: 200, height: 48), scale: 2, outline: outline, clip: outline,
                                 ink: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.25))
    case "archived-rest":
      return ArchivedWorkspaceCard.restPicture(card, size: card.bounds.size, scale: 2)
    case "archived-rest-main":
      return ArchivedWorkspaceCard.restDrawing(card, size: card.bounds.size, scale: 2)
    case "archived-placeholder":
      return ArchivedWorkspacePlaceholder.blurredPicture(
        size: CGSize(width: 240, height: 300), scale: 2,
        fills: (CGColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1), CGColor(srgbRed: 0.6, green: 0.6, blue: 0.65, alpha: 1),
                CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.1)))
    case "settings":
      return SettingsSheetLayer.blurred(still, scale: 2)
    case "new-page-frost":
      return NewPage.frostContext(srgb).use {
        NewPage.renderFrost(still, box: CGSize(width: 1200, height: 800), scale: 2, space: srgb, context: $0)
      }
    case "agent-glow":
      let color = CGColor(srgbRed: 0.4, green: 0.3, blue: 1, alpha: 1)
      return AgentGlowPicture.draw(AgentGlowPicture.Key(color: color, cornerRadius: 12, scale: 2, size: CGSize(width: 80, height: 80)),
                                   color: color)
    default:
      return nil
    }
  }

  static func draw(keep: Bool) -> [CGImage?] {
    let pictures = names.map(one)
    if keep {
      kept += contexts.map { $0.use { $0 } }
    }
    return pictures
  }

  static func rgba(_ image: CGImage) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let c = CGContext(data: &out, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return out
  }
}

@MainActor
private enum GlassProbe {
  /// Whether the probe draws on the main thread (the app draws these pictures there).
  static func onMainThread() -> Bool { Thread.isMainThread }

  /// The first `T` under `view`, depth first.
  static func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
    guard let view else { return nil }
    if let hit = view as? T { return hit }
    for sub in view.subviews { if let hit = find(type, in: sub) { return hit } }
    return nil
  }

  static func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
  }
}
