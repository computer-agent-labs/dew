#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// Today's probe for `motion-length-raw` (MotionLengthRawSuite.swift): a SwiftUI value animated with `withAnimation`
// through `Motion.scaled`, as the raw places write it. The AppKit twin's is in MotionLengthSuite+Twin.swift.

/// Reports the value SwiftUI hands it on each frame of an animation (0 → 1) while armed; draws nothing visible. Off the
/// main thread too: its log is locked (`ToastSlideProbe.ProbeLog`).
nonisolated struct MotionRawProbe: ViewModifier, Animatable {
  var progress: Double
  static let log = ToastSlideProbe.ProbeLog()

  var animatableData: Double {
    get { progress }
    set {
      progress = newValue
      Self.log.note(newValue)
    }
  }

  func body(content: Content) -> some View {
    Self.log.note(progress)
    return content.opacity(progress > 10 ? 0.99 : 1)
  }
}

@MainActor @Observable
final class RawProbeModel {
  var on = false
}

struct RawProbeView: View {
  let model: RawProbeModel
  var body: some View {
    Color.clear.frame(width: 8, height: 8).modifier(MotionRawProbe(progress: model.on ? 1 : 0))
  }
}

/// Today's rig: the probe's view in the window's content, its value run 0 → 1 on a curve.
@MainActor
final class MotionRawProbeRig {
  private let model = RawProbeModel()
  private let host: NSHostingView<RawProbeView>

  init(in content: NSView) {
    host = NSHostingView(rootView: RawProbeView(model: model))
    host.frame = NSRect(x: 2, y: 2, width: 8, height: 8)
    content.addSubview(host)
  }

  func remove() {
    host.removeFromSuperview()
    MotionRawProbe.log.armed = false
  }

  /// One run of `curve` through `Motion.scaled` (`withAnimation`, raw): the samples from 0 to 1.
  func run(_ curve: MotionRawCurve, _ ctx: E2EContext) async -> [(t: CFTimeInterval, v: Double)] {
    let animation: Animation = switch curve {
    case .ease: .easeOut(duration: 0.35)
    case .bouncy: .spring(response: 0.3, dampingFraction: 0.5)
    }
    model.on = false
    await ctx.sleep(0.3)
    MotionRawProbe.log.samples = []
    MotionRawProbe.log.armed = true
    withAnimation(Motion.scaled(animation)) { model.on = true }
    await ctx.sleep(1.4)
    MotionRawProbe.log.armed = false
    return MotionRawProbe.log.samples.map { (t: $0.t, v: $0.value) }
  }
}
