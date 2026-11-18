import AppKit
import DewCore
import SwiftUI

/// The Workspaces sheet's opening fan: the sheet's first frame shows this window's card, the other cards in view right
/// under it; once that frame is on screen they slide out to their places (`WorkspaceOverview.fan`,
/// `WorkspaceOverviewState.startFan`): both ways from a card in the middle, one way from the strip's first or last.
///
/// The cards that slide are the real ones (their names and page counts), not stand-ins: they're built in the first
/// frame anyway, they fade at the strip's edges as any card does, and nothing is swapped at the end. Before 17 Nov flat
/// shapes slid on the render server and the real cards showed in their place when they stopped; the slide was timed
/// from the first frame's layout, and reached the screen mostly over, so the cards seemed to appear (2026-11-17).
///
/// **The pages' glide**, like Tidy's glide: when a card first draws its pages (after the fan, or as the strip brings it
/// near), they come in from the top down, each row a little after the one above it (`WorkspaceOverviewCardView`). This
/// window's card has its pages in the first frame, as before. Both play at the app's length (`Motion`).
///
/// SwiftUI animations for now: moving each card into its own AppKit view for Core Animation made every card update on
/// every frame of a sideways scroll (wso-speed: 93 % of the frames late against main's 0 %); that attempt is on
/// `ui/wso-fan-appkit-attempt` for the AppKit app's work.
///
/// Off with Reduce Motion, with animations off, and with `defaults write <bundle id> WorkspaceOverviewFan -bool NO`.
enum WorkspaceOverviewFan {
  /// The defaults key that turns it off (on when absent).
  static let defaultsKey = "WorkspaceOverviewFan"

  /// The last opening's slides as scheduled, at the app's length: each card's length and delay (s; the motion-length
  /// test checks them).
  @MainActor static var lastScheduled: [(duration: CFTimeInterval, delay: CFTimeInterval)] = []

  /// The pages' glide, as designed (`Motion` scales them): each row over 0.22 s, the next 30 ms after it, from 6 pt up.
  static let glideRowDuration: Double = 0.22
  static let glideRowDelay: Double = 0.03
  static let glideRise: CGFloat = 6

  /// Whether the sheet opens with the fan now.
  @MainActor static var isOn: Bool {
    (UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true)
      && AnimationPolicy.app.enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }
}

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
