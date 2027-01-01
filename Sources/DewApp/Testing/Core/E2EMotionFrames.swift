#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import QuartzCore

/// A window's animation clocks held still and moved on by hand, so a motion can be captured frame by frame at fixed
/// animation times: frame N of one run is the same moment of the motion as frame N of another, however long a capture
/// takes.
///
/// What it steps, together, from one clock:
/// - **Core Animation**: the window's root layer (its frame view's, so the title bar and every modal over the content
///   too) at speed 0, its `timeOffset` moved on by hand, as the typing-look clip does (KeyboardTypingSuites). Every layer
///   animation in the window follows: implicit and explicit, springs, and delays given in a layer's own time
///   (`layer.convertTime(CACurrentMediaTime(), from: nil) + delay`). The window server draws the held moment.
/// - **Other clocks** a surface runs on (a display link with its own timeline, e.g. the workspace row's drip): `also`,
///   told the clock's time at every step, through the surface's own hold hook.
///
/// What it can't step (each runs in real time, so its frames depend on how long captures take):
/// - A layer animation whose `beginTime` is an absolute `CACurrentMediaTime()` (it starts late by the real time since
///   the hold). None of Dew's own: since developer mode's Slow motion, every delayed move starts on its layer's clock
///   (`Animation.caAnimation(keyPath:in:)` takes the layer; TabRow's sweep, the hint connector, the
///   overview's glide and the preview spray convert their start), so they step with the rest.
/// - Timers and `asyncAfter` delays, display links read against `CACurrentMediaTime()` (unless the surface has a hold
///   hook for `also`), child windows and popovers (their own root layers), the page's own content (the engine's
///   compositor), and the text caret's blink.
/// For those, slow the motion down instead: `Motion.factor` × 8 (it scales every Motion length, the springs too) with
/// real-time frames at matching fractions of the length. Keep them out of a motion's frames, or hide them in `before`.
@MainActor
final class E2EMotionClock {
  let window: NSWindow
  private let root: CALayer
  private let held: CFTimeInterval
  /// The clock's time now: seconds of animation since the hold.
  private(set) var seconds: Double = 0
  /// Told the clock's time at every step (and 0 when the hold starts).
  var also: [(Double) -> Void] = []
  private var released = false

  /// Holds `window`'s clocks at the present moment.
  init?(_ window: NSWindow) {
    guard let root = window.contentView?.superview?.layer ?? window.contentView?.layer else { return nil }
    self.window = window
    self.root = root
    held = root.convertTime(CACurrentMediaTime(), from: nil)
    root.speed = 0
    root.timeOffset = held
    CATransaction.flush()
  }

  /// Right after the motion's action, before the run loop turns: the change committed at time 0.
  func pickUp() { step(by: 0) }

  /// Then a few turns of the run loop (30 ms) for what the action changes later, each followed by a commit.
  func settle(_ ctx: E2EContext) async {
    for _ in 0..<3 {
      await Task.yield()
      step(by: 0)
    }
    await ctx.sleep(0.03)
    step(by: 0)
  }

  /// Moves the clock on to `seconds` (never back).
  func advance(to target: Double) {
    let delta = max(0, target - seconds)
    seconds += delta
    step(by: delta)
  }

  private func step(by delta: Double) {
    root.timeOffset = held + seconds
    for clock in also { clock(seconds) }
    CATransaction.flush()
  }

  /// Lets the clocks go: the window's layer clock is real time again (speed 1, no offset): what was mid-motion jumps to where real
  /// time has it, usually its end. (Resuming from the held moment, as the typing clip does, would leave the window's layer
  /// time behind real time for the rest of the run, and an animation begun at an absolute `CACurrentMediaTime()` would
  /// start that much late.) `also` clocks are the caller's to let go.
  func release() {
    guard !released else { return }
    released = true
    root.speed = 1
    root.timeOffset = 0
    root.beginTime = 0
    CATransaction.flush()
  }
}

@MainActor
enum E2EMotionFrames {
  /// Frame times every `step` ms from 0 to `through` ms (included).
  static func every(_ step: Int = 15, through: Int) -> [Int] { Array(stride(from: 0, through: through, by: step)) }

  /// The capture name of frame `index` of a motion: `<name>/f<NN>-<appearance>`.
  static func frameName(_ name: String, _ index: Int, _ appearance: String) -> String {
    String(format: "%@/f%02d-%@", name, index, appearance)
  }

  /// `rect` (window points, origin bottom left) in pixels of `image`, the window's capture. A titled window's image has
  /// its title bar above the content: measured from the image's bottom.
  static func pixels(of rect: NSRect, in image: CGImage, _ window: NSWindow) -> CGRect {
    let scale = CGFloat(image.width) / window.frame.width
    let height = CGFloat(image.height) / scale
    return CGRect(x: rect.minX * scale, y: (height - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale)
      .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
  }

  /// The share (0…1) of the pixels in `rect` (pixels, from the top left) that differ between `a` and `b` by more than a
  /// rounding step in any channel.
  static func difference(_ a: CGImage, _ b: CGImage, in rect: CGRect) -> Double {
    let w = Int(rect.width), h = Int(rect.height)
    guard w > 0, h > 0 else { return 0 }
    func bytes(_ image: CGImage) -> [UInt8]? {
      guard let cut = image.cropping(to: rect) else { return nil }
      var out = [UInt8](repeating: 0, count: w * h * 4)
      let drawn = out.withUnsafeMutableBytes { raw -> Bool in
        guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        c.draw(cut, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
      }
      return drawn ? out : nil
    }
    guard let x = bytes(a), let y = bytes(b) else { return 0 }
    var differ = 0
    for p in stride(from: 0, to: x.count, by: 4) where (0..<4).contains(where: { abs(Int(x[p + $0]) - Int(y[p + $0])) > 6 }) {
      differ += 1
    }
    return Double(differ) / Double(w * h)
  }
}

/// What `expectMotion` also reads, where every fade is a layer's: the part it checks arriving (the tagged view's own
/// opacity as shown) or leaving (a still fading where it was: `LayerMotion`'s `dew.fading` layers, a view's removal
/// or a card's rebuilt rows). Mid-fade it's neither clear nor full; a port that snaps, or moves it without its fade,
/// isn't.
enum E2EFade {
  case appears
  case leaves

  /// The opacity it shows now (the held clock's moment): an arriving view's with its ancestors', or the leaving view's
  /// own still (a fading still on its frame, `rect` in window points, within 2 pt); nil when there's nothing to read.
  @MainActor
  func shownOpacity(id: String?, rect: NSRect, in window: NSWindow) -> Double? {
    switch self {
    case .appears:
      guard let id, var layer = E2EViewFrames.tagged(id, in: window)?.view.layer else { return nil }
      var opacity = Double((layer.presentation() ?? layer).opacity)
      while let parent = layer.superlayer {
        opacity *= Double((parent.presentation() ?? parent).opacity)
        layer = parent
      }
      return opacity
    case .leaves:
      guard let root = window.contentView?.superview?.layer ?? window.contentView?.layer else { return nil }
      var found: Double?
      func walk(_ layer: CALayer) {
        if layer.name == "dew.fading" {
          var r = layer.convert(layer.bounds, to: root)
          if root.contentsAreFlipped() { r.origin.y = root.bounds.height - r.maxY }
          let same = abs(r.minX - rect.minX) <= 2 && abs(r.maxX - rect.maxX) <= 2 && abs(r.minY - rect.minY) <= 2 && abs(r.maxY - rect.maxY) <= 2
          if same { found = max(found ?? 0, Double((layer.presentation() ?? layer).opacity)) }
        }
        layer.sublayers?.forEach(walk)
      }
      walk(root)
      return found
    }
  }

  /// For an arriving view's failed fade check: the nearest animated layer at or above it, its animations' begin times
  /// against its own time, and whether it is under the window's held root (and that root's speed and offset).
  @MainActor
  func clockReading(id: String?, in window: NSWindow) -> String? {
    guard self == .appears, let id, var layer = E2EViewFrames.tagged(id, in: window)?.view.layer else { return nil }
    while layer.animationKeys()?.isEmpty != false, let parent = layer.superlayer { layer = parent }
    let root = window.contentView?.superview?.layer ?? window.contentView?.layer
    let now = layer.convertTime(CACurrentMediaTime(), from: nil)
    let begins = (layer.animationKeys() ?? []).compactMap { key in layer.animation(forKey: key).map { "\(key) begins \($0.beginTime)" } }
    return "\(layer.name ?? String(describing: type(of: layer))): \(begins.isEmpty ? "no animation" : begins.joined(separator: ", ")); its time \(now); "
      + "under the held root \(root.map { $0 === layer || $0.isAncestor(of: layer) } ?? false); root speed \(root?.speed ?? -1), offset \(root?.timeOffset ?? -1)"
  }
}

private extension CALayer {
  func isAncestor(of layer: CALayer) -> Bool {
    var up = layer.superlayer
    while let l = up { if l === self { return true }; up = l.superlayer }
    return false
  }
}

extension E2EContext {
  /// That a change animates rather than snapping (a port that drops a motion fails here, as an unscaled
  /// length fails `make lint`): `action` run under `window`'s held clocks (`captureMotion`, its frames written
  /// to `artifacts/<name>/`), and the part of the window the view tagged `id` ends in (read after the last frame) compared
  /// between `probe` ms in and the last frame. Mid-fade or mid-move it differs; a change that snapped shows its end at
  /// `probe` already. `probe` sits early in the motion: at the default `Motion.factor` a 0.2 s fade has played 0.15 s.
  /// `steady`: a part that comes with the change but doesn't move (window points, read after the last frame), such as the
  /// card under a bar that slides in: in every frame after the first through `probe` it's at its end already (the first
  /// may still be drawing a page in it). One that moves in from elsewhere isn't.
  /// Returns the share of that part's pixels that differ.
  @discardableResult
  func expectMotion(_ window: NSWindow, _ name: String, of id: String, _ what: String, fade: E2EFade? = nil, probe: Int = 45,
                    frames: [Int] = [0, 15, 30, 45, 60, 90, 120, 150, 200, 300, 450], steady: (() -> NSRect?)? = nil,
                    action: () async throws -> Void) async throws -> Double {
    try await expectMotion(window, name, at: nil, of: id, what, fade: fade, probe: probe, frames: frames, steady: steady, action: action)
  }

  /// `expectMotion` over a part of the window known before the change (`rect`, window points): a view that leaves, read
  /// where it was.
  @discardableResult
  func expectMotion(_ window: NSWindow, _ name: String, at rect: NSRect?, of id: String? = nil, _ what: String, fade: E2EFade? = nil,
                    probe: Int = 45, frames: [Int] = [0, 15, 30, 45, 60, 90, 120, 150, 200, 300, 450],
                    steady: (() -> NSRect?)? = nil, action: () async throws -> Void) async throws -> Double {
    var images: [Int: CGImage] = [:]
    var shown: Double?
    var clock: String?
    var probed = false
    let appearance = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
    let all = Set(frames + [probe]).sorted()
    try await captureMotion(window, name, appearance: appearance, frames: all, keep: { ms, image in
      images[ms] = image
      // Read while the clock still holds this moment.
      if ms == probe, let fade, let part = rect ?? id.flatMap({ E2EViewFrames.frame($0, in: window) }) {
        shown = fade.shownOpacity(id: id, rect: part, in: window)
        clock = fade.clockReading(id: id, in: window)
        probed = true
      }
    }, action: action)
    if let fade {
      expect(probed, "\(what): its part on screen at \(probe) ms for the fade check")
      let opacity = shown
      log("motion \(name): \(fade == .appears ? "arriving" : "leaving") part at \(opacity.map { String(format: "%.2f", $0) } ?? "none") opacity at \(probe) ms")
      expect(opacity.map { $0 > 0.03 && $0 < 0.97 } == true,
             "\(what) fades: at \(probe) ms the \(fade == .appears ? "arriving view" : "leaving view's still") is mid-fade",
             (opacity.map { String(format: "opacity %.2f", $0) } ?? "nothing fading there") + (clock.map { "; \($0)" } ?? ""))
    }
    let end = try unwrap(all.last.flatMap { images[$0] }, "\(what): the last frame")
    let mid = try unwrap(images[probe], "\(what): the frame at \(probe) ms")
    let target = try unwrap(rect ?? id.flatMap { E2EViewFrames.frame($0, in: window) }, "\(what): \(id ?? "its part") on screen")
    let share = E2EMotionFrames.difference(mid, end, in: E2EMotionFrames.pixels(of: target, in: end, window))
    log(String(format: "motion %@: %.1f %% of its part differs at %d ms from the last frame", name, share * 100, probe))
    expect(share > 0.02, "\(what) animates: at \(probe) ms its part of the window isn't at its end yet",
           String(format: "%.1f %% of %@'s pixels differ from the last frame", share * 100, id ?? "its part"))
    if let steady {
      let part = E2EMotionFrames.pixels(of: try unwrap(steady(), "\(what): the part that stays put, on screen"), in: end, window)
      let early = all.filter { $0 > (all.first ?? 0) && $0 <= probe }
      let moved = early.map { ms in (ms, images[ms].map { E2EMotionFrames.difference($0, end, in: part) } ?? 1) }
      let worst = moved.max { $0.1 < $1.1 }
      log("motion \(name): the steady part differs from the last frame by "
          + moved.map { String(format: "%.1f %% at %d ms", $0.1 * 100, $0.0) }.joined(separator: ", "))
      expect((worst?.1 ?? 1) < 0.02, "\(what): what comes with it shows in place at once (at its end from \(early.first ?? probe) ms)",
             worst.map { String(format: "%.1f %% of its pixels differ from the last frame at %d ms", $0.1 * 100, $0.0) } ?? "no frames")
    }
    return share
  }
}

extension E2EContext {
  /// Like `captureMotion`, advancing the held animation clock through `frames` with the same 50 ms per-frame yield so
  /// wall-clock timers and observers fire as in `captureMotion`, but skipping window image capture and PNG encoding
  /// when only layer geometry/presentation state is sampled (e.g. routine runs when `E2EShots.enabled` is false).
  func sampleMotion(_ window: NSWindow, frames: [Int], also: [(Double) -> Void] = [], before: (() -> Void)? = nil,
                    keep: (_ ms: Int) async -> Void, action: () async throws -> Void) async throws {
    let clock = try unwrap(E2EMotionClock(window), "the window's animation clock held")
    clock.also = also
    defer { clock.release() }
    for c in also { c(0) }
    try await action()
    clock.pickUp()
    await clock.settle(self)
    for ms in frames.sorted() {
      clock.advance(to: Double(ms) / 1000)
      before?()
      window.contentView?.superview?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      before?()
      CATransaction.flush()
      // Match captureMotion's per-frame real-time yield so wall-clock timers and observers run between frames.
      await sleep(0.05)
      await keep(ms)
    }
  }

  /// A motion captured frame by frame at fixed animation times (`E2EMotionClock`): the window's clocks held, `action`
  /// run, then at each of `frames` (ms of animation from the action) the clock moved on and the window (or `rect` of it,
  /// window points, origin bottom left) written to `artifacts/<name>/f<NN>-<appearance>.png`, where `name` is
  /// `pixel/<area>/<surface>/<state>`. `also`: other clocks the motion runs on (told the time in seconds at each step);
  /// `before`: run before each capture (e.g. the caret hidden). The clocks are let go after the last frame (also when it
  /// throws). Returns the names written.
  @discardableResult
  func captureMotion(_ window: NSWindow, _ name: String, appearance: String, frames: [Int], rect: NSRect? = nil,
                     also: [(Double) -> Void] = [], before: (() -> Void)? = nil,
                     keep: ((_ ms: Int, _ image: CGImage) -> Void)? = nil,
                     action: () async throws -> Void) async throws -> [String] {
    let clock = try unwrap(E2EMotionClock(window), "the window's animation clock held")
    clock.also = also
    defer { clock.release() }
    for c in also { c(0) }
    try await action()
    clock.pickUp()
    await clock.settle(self)
    var written: [String] = []
    for (i, ms) in frames.sorted().enumerated() {
      clock.advance(to: Double(ms) / 1000)
      before?()
      window.contentView?.superview?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      before?()
      CATransaction.flush()
      // The window server draws the held moment (the clock doesn't move while it waits).
      await sleep(0.05)
      let frame = E2EMotionFrames.frameName(name, i, appearance)
      guard let image = E2ECapture.windowImage(window) else { log("\(frame): no image"); continue }
      keep?(ms, image)
      if writeMotionFrame(image, window, frame, rect: rect) { written.append(frame) }
    }
    log("motion \(name) \(appearance): \(written.count) frames at " + frames.sorted().map(String.init).joined(separator: " ") + " ms")
    return written
  }

  /// `image` (the window's, or `rect` of it) at `artifacts/<name>.png`.
  private func writeMotionFrame(_ image: CGImage, _ window: NSWindow, _ name: String, rect: NSRect?) -> Bool {
    if E2EPrivacy.enabled && !E2EPrivacy.keepsCaptures { log("\(name): not kept (private run)"); return false }
    PixelScreen.grabbed(window, name)   // a 2x test's frame is kept only at 2x
    guard environmentBlock == nil else { log("\(name): not kept (ENV)"); return false }
    var out = image
    if let rect {
      guard let cut = image.cropping(to: E2EMotionFrames.pixels(of: rect, in: image, window)) else { log("\(name): no crop"); return false }
      out = cut
    }
    guard let png = E2ECapture.pngData(out) else { return false }
    let url = runner.outputDirectory.appendingPathComponent("artifacts", isDirectory: true).appendingPathComponent(name + ".png")
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try png.write(to: url)
      return true
    } catch {
      log("\(name): \(error)")
      return false
    }
  }
}
