import AppKit
import DewCore

// The AppKit twin's side of WorkspaceOverviewState (WorkspaceOverviewState.swift; today's side is
// WorkspaceOverviewState+SwiftUI.swift): the opening fan's slide and stop as the twin's transactions (`TwinMotion`),
// which TwinWorkspaceOverview's cards play on Core Animation (`CardView.applyFan`), on today's curve, length and delay.

extension WorkspaceOverviewState {
  /// One card of the opening's fan slides to its place (`startFan`): `duration` and `delay` are at the app's length
  /// already. Today's `Animation.timingCurve(0.2, 0.8, 0.2, 1)` after `delay`; the last card to land ends the fan, when
  /// its curve has run (`withAnimationCompletion`, as today's `.removed` completion).
  func slideOut(_ flag: DrawFlag, duration: Double, delay: Double, endsFan: Bool) {
    let slideOut = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: duration).delay(delay)
    if endsFan {
      withAnimationCompletion(slideOut) { flag.fanOffset = 0 } completion: { [weak self] in
        MainActor.assumeIsolated { self?.endFan(finished: true) }
      }
    } else {
      TwinMotion.with(slideOut) { flag.fanOffset = 0 }
    }
  }

  /// The fan's end sets the cards with no animation (`endFan`): one under way stops where the card lands.
  func withoutFanAnimation(_ body: () -> Void) {
    TwinMotion.withoutAnimations(body)
  }
}
