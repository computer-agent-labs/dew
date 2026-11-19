import AppKit
import DewCore

// Today's setup statics that shared code names (OnboardingSystem, SetupFlowTests), with today's values. Today's
// declare them on SwiftUI views (SetupAdDemoPage.swift, SetupBasicsPages.swift); the twin's basics steps draw with these.

/// Browse in peace's made-up page (`PreviewAdPage`): its title, rests and the burst's parts, as designed.
enum PreviewAdPage {
  static let pageTitle = "Pastéis de nata at home"
  /// How long the page shows the ad before an ad blocker that's on pops it, and how long the note stays.
  static let restBeforePop: Duration = .milliseconds(1000)
  static let noteStays: Duration = .milliseconds(1600)
  /// The text's settling after the pop, before the note shows.
  static let settle = 0.3
  /// The burst's parts, as designed (each played through `Motion.duration`).
  static let inflate = 0.8, pop = 0.06, spray = 0.42
  /// This setup's first pop has played: a later visit shows the clean page (reset by each new setup).
  @MainActor static var popped = false
}

/// One choice among a few on the basics steps (`SetupChip`): three to a row, a name never shrunk or cut.
enum SetupChip {
  static let spacing: CGFloat = 8
  static let width: CGFloat = (TwinSetupMetrics.columnWidth - 2 * spacing) / 3
  static let height: CGFloat = 42
  static let fontSize: CGFloat = 12.5
  /// The room for a name: the chip less 6 pt each side.
  static let nameWidth = width - 12

  /// `title` fits a chip at its full size.
  static func fits(_ title: String) -> Bool {
    (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]).width <= nameWidth
  }
}

/// A setting row's detail line (`SetupRowDetail`): its size and its room.
enum SetupRowDetail {
  static let size: CGFloat = 11.5

  /// The column less the row's 12 pt insets, its 24 pt icon, three 11 pt gaps, the spacer's 6 pt and the switch (30 pt)
  /// or the chevron (22 pt).
  static func width(chevron: Bool) -> CGFloat {
    TwinSetupMetrics.columnWidth - 2 * 12 - 24 - 3 * 11 - 6 - (chevron ? 22 : 30)
  }

  /// `text` fits the line at its size.
  static func fits(_ text: String, chevron: Bool = false) -> Bool {
    (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width <= width(chevron: chevron)
  }
}
