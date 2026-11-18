import AppKit
import DewCore
import QuartzCore

/// The Workspaces sheet's opening fan: the sheet's first frame has this window's card
/// alone; the other cards in view come out from under it as flat card shapes (a card's fill and edge, no name, no
/// gradient) sliding to their places on the render server, while the main thread builds the real cards hidden; when the
/// slide ends the shapes go and the real cards show, in one commit.
///
/// About 150 ms ease-out, the next ring out 20 ms later (190 ms at most with three rings in view), as designed; they play
/// at the app's length (`Motion`), as does `latestEnd`. Any key, click or
/// scroll ends it at once and is then handled as usual. Off with Reduce Motion, with animations off, and with
/// `defaults write <bundle id> WorkspaceOverviewFan -bool NO`.
///
/// Its SwiftUI views (the shapes behind the strip) are in WorkspaceOverviewFan+SwiftUI.swift: kept apart so the AppKit
/// twin shares its timing, its switch and its slides.
enum WorkspaceOverviewFan {
  /// The defaults key that turns it off (on when absent).
  static let defaultsKey = "WorkspaceOverviewFan"
  /// The slide, the ring's delay and the latest end at the app's length (`Motion`): 0.15 / 0.02 / 0.35 s designed.
  static var duration: CFTimeInterval { Motion.duration(0.15) }
  static var ringDelay: CFTimeInterval { Motion.duration(0.02) }
  /// When the fan ends whatever its slide did: past its longest slide (three rings: 150 + 2 × 20 ms) and a frame.
  static var latestEnd: CFTimeInterval { Motion.duration(0.35) }

  /// The last opening's slides as scheduled: each shape's length and delay (s; tests check them load-independently).
  @MainActor static var lastScheduled: [(duration: CFTimeInterval, delay: CFTimeInterval)] = []

  /// Whether the sheet opens with the fan now.
  @MainActor static var isOn: Bool {
    (UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true)
      && AnimationPolicy.app.enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  /// One card's slide: from under this window's card to its place, after `delay`.
  struct Slide: Equatable {
    var from: CGRect
    var to: CGRect
    var delay: CFTimeInterval
  }

  /// The slides for the cards in view at the opening (strip coordinates of its visible part, top-left origin), from
  /// under the card at `current`, a ring of `ringDelay` per card of distance.
  static func slides(opening: WorkspaceOverview.StripOpening, current: Int, inset: CGFloat, cardWidth: CGFloat,
                     spacing: CGFloat, top: CGFloat, height: CGFloat) -> [Int: Slide] {
    let pitch = cardWidth + spacing
    func rect(_ index: Int) -> CGRect { CGRect(x: inset + CGFloat(index) * pitch - opening.offset, y: top, width: cardWidth, height: height) }
    var slides: [Int: Slide] = [:]
    for index in opening.inView where index != current {
      slides[index] = Slide(from: rect(current), to: rect(index), delay: Double(abs(index - current) - 1) * ringDelay)
    }
    return slides
  }
}
