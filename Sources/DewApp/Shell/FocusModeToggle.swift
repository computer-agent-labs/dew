import DewCore

/// Runs a focus-mode toggle under its animation (RootView.swift's `withFocusModeToggle`): slowSmooth, nil with animations
/// off, marked so the shell keeps that curve over its implicit ones (`AnimationTransaction.Flags.focusModeToggle`).
@MainActor @discardableResult
func withFocusModeToggle<Result>(_ body: () throws -> Result) rethrows -> Result {
  try AnimationTransaction.with(AnimationPolicy.app(.slowSmooth), flags: .focusModeToggle, body)
}
