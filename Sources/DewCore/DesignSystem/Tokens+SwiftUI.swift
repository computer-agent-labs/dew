import SwiftUI

// SwiftUI's side of the tokens (Tokens.swift): the animation curves, the policy's gate on them and the view modifier;
// kept apart so the AppKit twin compiles the metrics and the policy without SwiftUI.

// MARK: - Animations

public extension Animation {
  /// Critically damped ~120 ms spring. Same maths as
  /// `interpolatingSpring(duration:bounce:)`: stiffness (2π/d)², damping 4π(1−bounce)/d.
  static let fastSnap = Animation.interpolatingSpring(stiffness: pow(2 * .pi / 0.12, 2), damping: 4 * .pi / 0.12)
  /// Critically damped ~400 ms spring.
  static let slowSmooth = Animation.interpolatingSpring(stiffness: pow(2 * .pi / 0.4, 2), damping: 4 * .pi / 0.4)
  /// `.instant`: no animation.
  static let instant: Animation? = nil
}

public extension AnimationPolicy {
  /// The animation to use: `animation` when enabled, nil (instant) otherwise.
  func callAsFunction(_ animation: Animation?) -> Animation? {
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

  func body(content: Content) -> some View {
    content.animation(policy(animation), value: value)
  }
}

public extension View {
  /// `.animation(_:value:)` gated by the environment's `AnimationPolicy`.
  func animationWrapper<Value: Equatable>(_ animation: Animation?, value: Value) -> some View {
    modifier(PolicyAnimationModifier(animation: animation, value: value))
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
  withAnimation(animation, completionCriteria: .logicallyComplete, body, completion: completion)
}
