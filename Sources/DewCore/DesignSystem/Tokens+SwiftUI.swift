import SwiftUI

/// `Motion`'s SwiftUI part (the rest, Foundation only, is in `Tokens.swift`).
public extension Motion {
  /// `animation` played at `effectiveFactor` of its length: the same curve and bounce, `speed` times as fast.
  static func scaled(_ animation: Animation) -> Animation {
    let factor = effectiveFactor
    return factor == 1 ? animation : animation.speed(1 / factor)
  }

  /// `scaled(_:)` for an optional animation (nil stays nil: no animation).
  @_disfavoredOverload
  static func scaled(_ animation: Animation?) -> Animation? { animation.map { scaled($0) } }

  /// `fastSnap` / `slowSmooth` rebuilt at the app's length (response × `factor`, still critically damped), for AppKit's
  /// `NSAnimationContext.animate(_:)`, which takes the spring's own terms rather than a `.speed`.
  static var fastSnap: Animation { spring(response: Animation.fastSnapResponse) }
  static var slowSmooth: Animation { spring(response: Animation.slowSmoothResponse) }

  private static func spring(response designed: Double) -> Animation {
    let d = response(designed)
    return Animation.interpolatingSpring(stiffness: pow(2 * .pi / d, 2), damping: 4 * .pi / d)
  }
}
