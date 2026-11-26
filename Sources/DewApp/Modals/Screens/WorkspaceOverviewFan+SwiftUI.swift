import SwiftUI

// SwiftUI's side of WorkspaceOverviewFan (WorkspaceOverviewFan.swift): kept apart so the AppKit twin
// compiles the fan's timing without SwiftUI.

/// A card's place in the fan: off its place along the strip. Only this modifier reads it, so the fan moving or ending
/// re-evaluates it, not the card. The card's probe goes outside it, on the card's place, so `cardFrames` is always where the card
/// lands.
struct WorkspaceOverviewFanPlace: ViewModifier {
  let flag: WorkspaceOverviewState.DrawFlag

  func body(content: Content) -> some View {
    content.offset(x: flag.fanOffset)
  }
}

/// A card's depth in the fan, outermost on its slot (the strip's row orders its cards by it): this window's card over
/// the others, a nearer card over a farther one.
struct WorkspaceOverviewFanDepth: ViewModifier {
  let flag: WorkspaceOverviewState.DrawFlag

  func body(content: Content) -> some View {
    content.zIndex(flag.fanDepth)
  }
}
