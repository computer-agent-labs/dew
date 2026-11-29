import SwiftUI

// SwiftUI's side of the tokens (Tokens.swift): the animation curves, the policy's gate on them and the view modifier;
// kept apart so the AppKit twin compiles the metrics and the policy without SwiftUI.

/// `Motion`'s SwiftUI part (the rest, Foundation only, is in `Tokens.swift`).
public extension Motion {
  /// `animation` played at `effectiveFactor` of its length: the same curve and bounce, `speed` times as fast. SwiftUI's
  /// own clock also takes developer mode's Slow motion here (`developerClockFactor`): SwiftUI doesn't run on the layer
  /// clock Slow motion slows.
  static func scaled(_ animation: Animation) -> Animation {
    let factor = effectiveFactor * developerClockFactor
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

// MARK: - Animations

public extension Animation {
  /// Critically damped ~120 ms spring. Same maths as
  /// `interpolatingSpring(duration:bounce:)`: stiffness (2π/d)², damping 4π(1−bounce)/d.
  static let fastSnap = Animation.interpolatingSpring(stiffness: pow(2 * .pi / fastSnapResponse, 2), damping: 4 * .pi / fastSnapResponse)
  /// Critically damped ~400 ms spring.
  static let slowSmooth = Animation.interpolatingSpring(stiffness: pow(2 * .pi / slowSmoothResponse, 2), damping: 4 * .pi / slowSmoothResponse)
  /// `.instant`: no animation.
  static let instant: Animation? = nil

  /// `fastSnap`'s and `slowSmooth`'s responses as designed (their Core Animation twins take `Motion.response(_:)`).
  static let fastSnapResponse: Double = 0.12
  static let slowSmoothResponse: Double = 0.4
}

public extension AnimationPolicy {
  /// The animation to use: `animation` at the app's length (`Motion`) when enabled, nil (instant) otherwise.
  func callAsFunction(_ animation: Animation?) -> Animation? {
    enabled ? Motion.scaled(animation) : nil
  }

  /// `animation` as designed when enabled, nil otherwise: for a loop, whose period isn't a move's length (`Motion`).
  func loop(_ animation: Animation?) -> Animation? {
    enabled ? animation : nil
  }
}

public extension EnvironmentValues {
  /// Set once near the root from the preference: `.environment(\.animationPolicy, policy)`.
  @Entry var animationPolicy = AnimationPolicy()
}

private struct PolicyAnimationModifier<Value: Equatable>: ViewModifier {
  @Environment(\.animationPolicy) private var policy
  let animation: Animation?
  let value: Value
  var loop = false

  func body(content: Content) -> some View {
    content.animation(loop ? policy.loop(animation) : policy(animation), value: value)
  }
}

public extension View {
  /// `.animation(_:value:)` gated by the environment's `AnimationPolicy`, at the app's length
  /// (`Motion`).
  func animationWrapper<Value: Equatable>(_ animation: Animation?, value: Value) -> some View {
    modifier(PolicyAnimationModifier(animation: animation, value: value))
  }

  /// `animationWrapper` for a loop: gated the same, its period as designed (`AnimationPolicy.loop`).
  func loopAnimationWrapper<Value: Equatable>(_ animation: Animation?, value: Value) -> some View {
    modifier(PolicyAnimationModifier(animation: animation, value: value, loop: true))
  }
}

/// `withAnimation` gated by the app's "Allow Animations" preference.
@MainActor
public func withAppAnimation<Result>(_ animation: Animation? = .default, _ body: () throws -> Result) rethrows -> Result {
  try withAnimation(AnimationPolicy.app(animation), body)
}

/// `withAnimation` gated by an `AnimationPolicy`.
@MainActor
public func withAnimationWrapper<Result>(_ policy: AnimationPolicy, _ animation: Animation? = .default, _ body: () throws -> Result) rethrows -> Result {
  try withAnimation(policy(animation), body)
}

/// `withAnimation` that calls `completion` once the change is logically complete (SwiftUI's `.logicallyComplete`): for
/// state that waits for a motion (the AppKit twin has the same function, TwinAnimation.swift).
@MainActor
public func withAnimationCompletion(_ animation: Animation?, _ body: () -> Void, completion: @escaping @Sendable () -> Void) {
  // motion: the caller's animation, as given (EdgeReveal passes Motion.scaled(.fastSnap))
  withAnimation(animation, completionCriteria: .logicallyComplete, body, completion: completion)
}
