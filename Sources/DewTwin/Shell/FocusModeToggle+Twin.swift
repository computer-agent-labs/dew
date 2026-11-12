import DewCore

/// Runs a focus-mode toggle under its animation (RootView.swift's `withFocusModeToggle`): slowSmooth, nil with animations
/// off. In today's app the transaction is also marked so the whole shell keeps that curve; the twin's shell reads the
/// same from `TwinMotion.current` (one curve for the toggle).
@MainActor @discardableResult
func withFocusModeToggle<Result>(_ body: () throws -> Result) rethrows -> Result {
  try TwinMotion.with(AnimationPolicy.app(.slowSmooth), body)
}
