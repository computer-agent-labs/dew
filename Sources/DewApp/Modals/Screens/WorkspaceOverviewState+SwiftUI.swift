import SwiftUI

// SwiftUI's side of WorkspaceOverviewState (WorkspaceOverviewState.swift): kept apart so the AppKit twin
// compiles the sheet's state without SwiftUI. The twin's own side is
// Sources/DewTwin/Modals/WorkspaceOverviewState+Twin.swift (the same names, on Core Animation).

extension WorkspaceOverviewState {
  /// The search field's highlighted option (`fieldSetHighlight`).
  var fieldHighlight: Binding<Int> {
    Binding(get: { self.highlightIndex }, set: { self.fieldSetHighlight($0) })
  }

  /// One card of the opening's fan slides to its place (`startFan`): `duration` and `delay` are at the app's length
  /// already. The last card to land ends the fan (`endsFan`).
  func slideOut(_ flag: DrawFlag, duration: Double, delay: Double, endsFan: Bool) {
    let slideOut = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: duration).delay(delay)
    if endsFan {
      withAnimation(slideOut, completionCriteria: .removed) { flag.fanOffset = 0 } completion: { [weak self] in self?.endFan(finished: true) } // motion: slideOut is at Motion.duration (startFan)
    } else {
      withAnimation(slideOut) { flag.fanOffset = 0 } // motion: slideOut is at Motion.duration (startFan)
    }
  }

  /// The fan's end sets the cards with no animation (`endFan`): one under way stops where the card lands.
  func withoutFanAnimation(_ body: () -> Void) {
    var still = Transaction()
    still.disablesAnimations = true
    withTransaction(still, body)
  }
}
