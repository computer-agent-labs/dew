import AppKit
import DewCore

/// Today's `EnvironmentValues.overFrostedPicture` (Rows/Embossed.swift) in AppKit: a view whose content lies on the new
/// page's frosted picture (`TwinNewPage.frosted`: a Dew Agent chat's tab, the Agents hub's pages), set where the page card
/// lays a frosted page (PaneCards.swift's `.environment(\.overFrostedPicture, true)`). The nearest mark above a view
/// says: a mark that answers false is a surface of its own over the picture (the composer's menus, whose rows keep
/// their look).
@MainActor
protocol TwinOverFrostedPictureMark: NSView {
  var marksOverFrostedPicture: Bool { get }
}

@MainActor
enum TwinOverFrostedPicture {
  /// What the nearest mark above `view` says; false with none (SwiftUI's default).
  static func isOver(_ view: NSView) -> Bool {
    var next = view.superview
    while let ancestor = next {
      if let mark = ancestor as? TwinOverFrostedPictureMark { return mark.marksOverFrostedPicture }
      next = ancestor.superview
    }
    return false
  }

  /// A mark's answer changed: the cards under it look again (SwiftUI re-reads the environment by itself).
  static func markChanged(under root: NSView) {
    var stack = [root]
    while let view = stack.popLast() {
      (view as? TwinEmbossedCard)?.frostedMarkChanged()
      stack.append(contentsOf: view.subviews)
    }
  }
}

/// Today's `EmbossedCardBackground`'s steps over the frosted picture (`frostedWhite`), for the AppKit cards
/// (`TwinEmbossedCard`) and the E2E captures that set other steps (`frostedStepsForTests`, `agents-glass-screens`).
@MainActor
enum EmbossedCardBackground {
  /// Over a frosted picture: how much white fills the card, a step lighter than the page under it in light, a step out of
  /// it in dark; buttons (chips) a step under the cards. Hill climb (2026-11-25): the
  /// brighter step read best; dark at 0.10 keeps the card inside the review's 25-luma ceiling on the darkest part of
  /// the page.
  static func frostedWhite(dark: Bool, stepsUp: Bool) -> Double {
    #if DEW_E2E
    if let steps = frostedStepsForTests { return dark ? (stepsUp ? steps.darkCard : steps.darkChip) : (stepsUp ? steps.lightCard : steps.lightChip) }
    #endif
    return dark ? (stepsUp ? 0.10 : 0.06) : (stepsUp ? 0.50 : 0.28)
  }

  #if DEW_E2E
  /// E2E only: other card steps for the hill climb's captures (`hub-glass-steps`); nil: `frostedWhite`'s own. Set, the
  /// cards on screen look again.
  static var frostedStepsForTests: (lightCard: Double, lightChip: Double, darkCard: Double, darkChip: Double)? {
    didSet {
      for window in NSApp.windows { if let root = window.contentView { TwinOverFrostedPicture.markChanged(under: root) } }
    }
  }
  #endif
}

