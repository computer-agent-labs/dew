import AppKit
import QuartzCore

/// A window's animation clocks held still and moved on by hand, so a motion can be captured frame by frame at fixed
/// animation times, the same in today's app and the AppKit twin: frame N of one
/// is the same moment of the motion as frame N of the other, however long a capture takes.
///
/// What it steps, together, from one clock:
/// - **Core Animation**: the window's root layer (its frame view's, so the title bar and every modal over the content
///   too) at speed 0, its `timeOffset` moved on by hand, as the typing-look clip does (KeyboardTypingSuites). Every layer
///   animation in the window follows: implicit and explicit, springs, and delays given in a layer's own time
///   (`layer.convertTime(CACurrentMediaTime(), from: nil) + delay`). The window server draws the held moment.
/// - **SwiftUI** (today's app): every `NSHostingView` in the window rendered by hand by the same step
///   (`_renderForTest(interval:)`, SwiftUI's own test hook), which moves its animation clock on by exactly that much
///   and holds it there between steps (`E2EMotionFrames.hostingViews`; the twin has none). The change is taken up by
///   such a render right after the action; `drift()` reports any view whose own renders ran it on in real time first.
/// - **Other clocks** a surface runs on (a display link with its own timeline, e.g. the workspace row's drip): `also`,
///   told the clock's time at every step, through the surface's own hold hook.
///
/// What it can't step (each runs in real time, so its frames depend on how long captures take):
/// - AppKit's `NSAnimationContext.animate(SwiftUI.Animation)`: AppKit sets the view's value itself on each display frame,
///   with no layer animation (measured: alpha 0.38, 0.74, 0.90 at +92, +183, +270 ms with the layer clock held).
///   Today's ⌘T / ⌘K backdrop fades this way (`ModalBackdropNSView`), and `LayerSymbol` takes its curve from it.
/// - A layer animation whose `beginTime` is an absolute `CACurrentMediaTime()` (it starts late by the real time since
///   the hold; the twin's `Animation.caAnimation` delays, TwinTabRow's sweep).
/// - Timers and `asyncAfter` delays, display links read against `CACurrentMediaTime()` (unless the surface has a hold
///   hook for `also`), child windows and popovers (their own root layers), the page's own content (the engine's
///   compositor), and the text caret's blink.
/// For those the closest like-for-like is the sweep's slow-motion pass: `Motion.factor` × 8 in both apps (it scales
/// every Motion length, the AppKit bridge's springs too) with real-time frames at matching fractions of the length.
/// Keep them out of a motion's frames, or hide them in `before`.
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
    // SwiftUI's clocks held too: from its first render by hand it stays at its time until told to move on.
    for view in E2EMotionFrames.hostingViews(in: window) { view._renderForTest(interval: Self.nudge) }
    CATransaction.flush()
    _ = drift()
  }

  /// Right after the motion's action, before the run loop turns: SwiftUI's views take the change up in a render by hand at
  /// time 0 (or stop there, if the action's own layout took it up already).
  func pickUp() { step(by: 0) }

  /// Then a few turns of the run loop (30 ms) for what the action changes later. A change SwiftUI's own render takes up
  /// starts at that render and runs in real time until the next render by hand (measured), so meanwhile
  /// each turn renders by hand first, at the clock's time, before AppKit's display pass and the commit can. Only for this
  /// short while: on every turn of a whole capture it kept the run loop busy (today's app at 100 % CPU, minutes a test).
  func settle(_ ctx: E2EContext) async {
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true,
                                                      Self.observerOrder) { [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self, !self.released else { return }
        for view in E2EMotionFrames.hostingViews(in: self.window) { view._renderForTest(interval: Self.nudge) }
      }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    for _ in 0..<3 {
      await Task.yield()
      step(by: 0)
    }
    await ctx.sleep(0.03)
    CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
    step(by: 0)
  }

  /// Before AppKit's layout and display (order 1999000) and Core Animation's commit (2000000).
  private static let observerOrder: CFIndex = -2_000_000

  /// The least a render by hand moves SwiftUI's clock on. An animation SwiftUI's own render took up keeps running in real
  /// time through renders by hand of 0 s; one of any positive length stops it there (measured: a render
  /// of 1 µs held a move still for 0.3 s, then steps of 0.1 s moved it exactly 20 px each). A few of these a capture add
  /// microseconds, nothing a frame shows.
  // motion: not an animation's length: the smallest step of a test clock
  private static let nudge = 1e-6

  /// How far (s) the SwiftUI view furthest ahead has run past the clock: time its own renders added (real time), which
  /// the frames would show as a motion started early. 0 when every view's clock moved only by the steps (nil: no
  /// SwiftUI view, or its clock can't be read).
  func drift() -> Double? {
    var worst: Double?
    for view in E2EMotionFrames.hostingViews(in: window) {
      guard let now = view.e2eMotionClock else { continue }
      let key = ObjectIdentifier(view)
      let base = bases[key] ?? (now - seconds)
      bases[key] = base
      worst = max(worst ?? 0, now - (base + seconds))
    }
    return worst
  }
  private var bases: [ObjectIdentifier: Double] = [:]

  /// Moves the clock on to `seconds` (never back).
  func advance(to target: Double) {
    let delta = max(0, target - seconds)
    seconds += delta
    step(by: delta)
  }

  private func step(by delta: Double) {
    root.timeOffset = held + seconds
    for view in E2EMotionFrames.hostingViews(in: window) { view._renderForTest(interval: max(delta, Self.nudge)) }
    for clock in also { clock(seconds) }
    CATransaction.flush()
  }

  /// Lets the clocks go: SwiftUI's run their animations to the end (and then follow the display again, as before the
  /// hold), and the window's layer clock is real time again (speed 1, no offset): what was mid-motion jumps to where real
  /// time has it, usually its end. (Resuming from the held moment, as the typing clip does, would leave the window's layer
  /// time behind real time for the rest of the run, and an animation begun at an absolute `CACurrentMediaTime()` would
  /// start that much late.) `also` clocks are the caller's to let go.
  func release() {
    guard !released else { return }
    released = true
    // motion: not an animation's length: renders far enough past every motion's end that SwiftUI's held ones finish
    let past = 10.0
    for view in E2EMotionFrames.hostingViews(in: window) { view._renderForTest(interval: past) }
    root.speed = 1
    root.timeOffset = 0
    root.beginTime = 0
    CATransaction.flush()
  }
}

/// What can render a SwiftUI hierarchy by hand: `NSHostingView` (E2EMotionFrames+SwiftUI.swift).
@MainActor
protocol E2EMotionRendering: AnyObject {
  func _renderForTest(interval: Double)
  /// The view's own animation clock now (s), for `E2EMotionClock.drift`; nil when it can't be read.
  var e2eMotionClock: Double? { get }
}

@MainActor
enum E2EMotionFrames {
  /// Frame times every `step` ms from 0 to `through` ms (included).
  static func every(_ step: Int = 15, through: Int) -> [Int] { Array(stride(from: 0, through: through, by: step)) }

  /// The capture name of frame `index` of a motion: `<name>/f<NN>-<appearance>`.
  static func frameName(_ name: String, _ index: Int, _ appearance: String) -> String {
    String(format: "%@/f%02d-%@", name, index, appearance)
  }
}

extension E2EContext {
  /// A motion captured frame by frame at fixed animation times (`E2EMotionClock`): the window's clocks held, `action`
  /// run, then at each of `frames` (ms of animation from the action) the clock moved on and the window (or `rect` of it,
  /// window points, origin bottom left) written to `artifacts/<name>/f<NN>-<appearance>.png`, where `name` is
  /// `pixel/<area>/<surface>/<state>`. `also`: other clocks the motion runs on (told the time in seconds at each step);
  /// `before`: run before each capture (e.g. the caret hidden). The clocks are let go after the last frame (also when it
  /// throws). Returns the names written.
  @discardableResult
  func captureMotion(_ window: NSWindow, _ name: String, appearance: String, frames: [Int], rect: NSRect? = nil,
                     also: [(Double) -> Void] = [], before: (() -> Void)? = nil,
                     action: () async throws -> Void) async throws -> [String] {
    let clock = try unwrap(E2EMotionClock(window), "the window's animation clock held")
    clock.also = also
    defer { clock.release() }
    for c in also { c(0) }
    try await action()
    clock.pickUp()
    await clock.settle(self)
    var written: [String] = []
    var drifts: [String] = []
    var firstDrift: Double?
    for (i, ms) in frames.sorted().enumerated() {
      clock.advance(to: Double(ms) / 1000)
      before?()
      window.contentView?.superview?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      before?()
      CATransaction.flush()
      // The window server draws the held moment (the clock doesn't move while it waits).
      await sleep(0.05)
      if let d = clock.drift() {
        // A view's clock jumps when its own render takes a change up (time since its last render): harmless at the
        // start, where the motion begins at that render. Time added after the first frame is real time in the frames.
        firstDrift = firstDrift ?? d
        drifts.append(String(format: "%.1f", (d - (firstDrift ?? d)) * 1000))
      }
      let frame = E2EMotionFrames.frameName(name, i, appearance)
      if writeMotionFrame(window, frame, rect: rect) { written.append(frame) }
    }
    log("motion \(name) \(appearance): \(written.count) frames at " + frames.sorted().map(String.init).joined(separator: " ") + " ms; "
        + "\(E2EMotionFrames.hostingViews(in: window).count) SwiftUI views, real time they ran after f00 (ms) "
        + (drifts.isEmpty ? "none" : drifts.joined(separator: " ")))
    return written
  }

  /// `window` (or `rect` of it) at `artifacts/<name>.png`.
  private func writeMotionFrame(_ window: NSWindow, _ name: String, rect: NSRect?) -> Bool {
    if E2EPrivacy.enabled && !E2EPrivacy.keepsCaptures { log("\(name): not kept (private run)"); return false }
    guard let image = E2ECapture.windowImage(window) else { log("\(name): no image"); return false }
    var out = image
    if let rect {
      // A titled window's image has its title bar above the content: measure from the image's bottom.
      let scale = CGFloat(image.width) / window.frame.width
      let height = CGFloat(image.height) / scale
      let px = CGRect(x: rect.minX * scale, y: (height - rect.maxY) * scale, width: rect.width * scale,
                      height: rect.height * scale).integral
        .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
      guard let cut = image.cropping(to: px) else { log("\(name): no crop"); return false }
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
