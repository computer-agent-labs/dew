import AppKit
import DewCore

extension AppExtras {
  static var onboarding: (any OnboardingExtras)? { object as? any OnboardingExtras }
}

/// Setup's private parts: Connect agents' page (the agents on this Mac, connected through the dew command) and Set Up
/// with Dew, which Dew Agent runs once setup ends. Without them (nil) setup has no Connect agents page and never offers
/// Set Up with Dew.
@MainActor
protocol OnboardingExtras: AnyObject {
  /// Connect agents' page for `system`'s setup.
  func agentsStep(_ system: OnboardingSystem) -> any SetupAgentsStep
  /// Starts Set Up with Dew in `app` (in the background while the tour shows), or nil when Dew Agent isn't there.
  func setUpWithDew(_ app: AppState) -> ((_ app: AppState, _ inBackground: Bool) -> Void)?
  /// Setup's end with no tour and Set Up with Dew to come: Dew Agent's panel in `app`, open from the growth's first frame,
  /// at the width it has once grown (`RightPanelState.openAtOnce`).
  func openSetUpPanel(_ app: AppState)
}

/// Setup's Connect agents page (`OnboardingExtras.agentsStep`).
@MainActor
protocol SetupAgentsStep: AnyObject {
  /// Looks for the agents on this Mac, as the page shows.
  func load() async
  /// Connects the ones ticked as setup leaves the page: false keeps it there (what failed shows on it).
  func apply() async -> Bool
  /// The chevron left the page: a connect still under way stops.
  func wentBack()
  /// The page's column.
  func column(app: AppState, system: OnboardingSystem) -> NSView
}
