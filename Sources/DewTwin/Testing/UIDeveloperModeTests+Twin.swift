#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import QuartzCore

// The AppKit app's side of developer mode's Slow motion check (UIDeveloperModeTests; today's is
// UIDeveloperModeTests+SwiftUI.swift): a slowed window's layer clock falls behind the media clock the longer it's slowed,
// so a delayed `TwinLayerMotion` move must start its delay on its layer's clock (`Animation.caAnimation(keyPath:in:)`).
// On the media clock it would also wait that lag, played slowed.
extension UISuites {
  @MainActor
  static func expectDelayedMoveOnLayerClock(_ ctx: E2EContext, in window: NSWindow) {
    guard let host = window.contentView?.layer else {
      ctx.expect(false, "a layer-backed window")
      return
    }
    let probe = CALayer()
    probe.frame = CGRect(x: 0, y: 0, width: 4, height: 4)
    probe.opacity = 0
    host.addSublayer(probe)
    defer { probe.removeFromSuperlayer() }
    let delay = 0.3
    TwinLayerMotion.set(probe, "opacity", to: 1, animation: Animation.easeOut(duration: 0.2).delay(delay), gated: false)
    let media = CACurrentMediaTime()
    let now = probe.convertTime(media, from: nil)
    let begins = (probe.animationKeys() ?? []).compactMap { probe.animation(forKey: $0)?.beginTime }.max() ?? 0
    let wait = begins - now
    ctx.expect(wait >= 0 && wait <= delay + 0.05, "a delayed move starts its delay on the layer's clock",
               "it starts in \(wait) s of the layer's time; the layer's clock is \(media - now) s behind the media clock")
  }
}
