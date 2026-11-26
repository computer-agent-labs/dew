import AppKit
import DewCore
import QuartzCore

// The AppKit twin's side of what the motion-length specs read (MotionLengthSuite.swift; today's is
// MotionLengthSuite+SwiftUI.swift).
extension MotionMeasure {
  /// `fastSnap`'s and `slowSmooth`'s responses as designed (s).
  static var fastSnapResponse: Double { Animation.fastSnapResponse }
  static var slowSmoothResponse: Double { Animation.slowSmoothResponse }

  /// The ⌘T / ⌘K backdrop's opacity on screen now (the render server's, mid-fade); nil before the layer is made.
  static func backdropOpacity(in w: NSWindow) -> Double? {
    find(TwinModalLayer.self, in: w.contentView?.superview).map { Double($0.e2eBackdropOpacity) }
  }

  /// `view`'s left edge in its window as drawn now. The twin sets a view's frame to its end at once and moves its layer on
  /// the render server (`TwinLayerMotion`, additive), so the frame alone never moves: add each layer's offset on screen
  /// (presentation against model: position, and a transform's or sublayer transform's translation) up to the window.
  static func onScreenMinX(of view: NSView) -> Double {
    var x = Double(view.convert(view.bounds, to: nil).minX)
    var layer = view.layer
    while let l = layer {
      if let shown = l.presentation() {
        x += Double(shown.position.x - l.position.x) + Double(shown.transform.m41 - l.transform.m41)
        if let parent = l.superlayer, let up = parent.presentation() { x += Double(up.sublayerTransform.m41 - parent.sublayerTransform.m41) }
      }
      layer = l.superlayer
    }
    return x
  }

  /// The toast stack's slide-in, a value per frame (0 → 1, past 1 with its bounce) while armed.
  static var toastSlide: MotionProbeLog { TwinToastSlideProbe.log }
}

/// E2E (`motion-length/toast*`): the toast stack coming up from below the window, as today's `ToastSlideProbe` reports
/// SwiftUI's spring: its progress on screen (0 below the window, 1 in place, past 1 with the bounce), read from the
/// render server's presentation once a frame. Runs only while the log is armed, for the length of the stack's motion.
@MainActor
final class TwinToastSlideProbe: NSObject {
  static let log = MotionProbeLog()
  private static var running: TwinToastSlideProbe?
  private weak var view: NSView?
  private let from: CGFloat, to: CGFloat, until: CFTimeInterval
  private var link: CADisplayLink?

  private init(view: NSView, from: CGFloat, to: CGFloat, until: CFTimeInterval) {
    self.view = view
    self.from = from
    self.to = to
    self.until = until
    super.init()
  }

  /// Follows `view`'s top (its frame's minY in its superview, `from` → `to`) for `duration` s, if the log is armed.
  static func follow(_ view: NSView, from: CGFloat, to: CGFloat, for duration: CFTimeInterval) {
    guard log.armed, abs(to - from) > 0.5 else { return }
    running?.stop()
    let probe = TwinToastSlideProbe(view: view, from: from, to: to, until: CACurrentMediaTime() + duration)
    running = probe
    log.note(0)
    let link = view.displayLink(target: probe, selector: #selector(tick(_:)))
    link.add(to: .main, forMode: .common)
    probe.link = link
  }

  @objc private func tick(_ link: CADisplayLink) {
    guard let layer = view?.layer, CACurrentMediaTime() < until else { return stop() }
    let shown = layer.presentation() ?? layer
    // The layer's position is its anchor's: back to the frame's top (the same height at both ends).
    let top = shown.position.y - layer.anchorPoint.y * shown.bounds.height
    Self.log.note(Double((top - from) / (to - from)))
  }

  private func stop() {
    link?.invalidate()
    link = nil
    if Self.running === self { Self.running = nil }
  }
}

/// The twin's rig for `motion-length-raw` (MotionLengthRawSuite.swift; today's is a SwiftUI value in
/// MotionLengthRawSuite+SwiftUI.swift): a small layer's position run 0 → 100 pt with `TwinLayerMotion` on the curve
/// through `Motion.scaled`, not gated (as the raw places are), read from the render server once a frame.
@MainActor
final class MotionRawProbeRig: NSObject {
  private let view = NSView(frame: NSRect(x: 2, y: 2, width: 8, height: 8))
  private let dot = CALayer()
  private let log = MotionProbeLog()
  private var link: CADisplayLink?

  init(in content: NSView) {
    super.init()
    view.wantsLayer = true
    dot.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
    view.layer?.addSublayer(dot)
    content.addSubview(view)
  }

  func remove() {
    link?.invalidate()
    link = nil
    log.armed = false
    view.removeFromSuperview()
  }

  /// One run of `curve` through `Motion.scaled` (raw, `gated: false`): the samples from 0 to 1.
  func run(_ curve: MotionRawCurve, _ ctx: E2EContext) async -> [(t: CFTimeInterval, v: Double)] {
    let animation: Animation = switch curve {
    case .ease: .easeOut(duration: 0.35)
    case .bouncy: .spring(response: 0.3, dampingFraction: 0.5)
    }
    TwinLayerMotion.set(dot, "position.x", to: CGFloat(0), animation: nil, gated: false)
    await ctx.sleep(0.3)
    log.samples = []
    log.armed = true
    if link == nil {
      let link = view.displayLink(target: self, selector: #selector(tick(_:)))
      link.add(to: .main, forMode: .common)
      self.link = link
    }
    log.note(0)
    TwinLayerMotion.set(dot, "position.x", to: CGFloat(100), animation: Motion.scaled(animation), gated: false)
    await ctx.sleep(1.4)
    log.armed = false
    return log.samples.map { (t: $0.t, v: $0.value) }
  }

  @objc private func tick(_ link: CADisplayLink) {
    log.note(Double((dot.presentation() ?? dot).position.x) / 100)
  }
}
