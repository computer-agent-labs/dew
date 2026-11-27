import AppKit
import DewCore

// Names the SwiftUI app's product code declared (its files are gone), which the AppKit app's product code and the suites
// both use. Kept out of Sources/DewTwin/Testing, which Release leaves out (project.yml's DEW_HARNESS_EXCLUDES_Release), as
// Sources/DewApp/Testing is (main e99161de3). Moved here as they were; the rename retires them.

// From SpeedSuiteNames+Twin.swift (the speed suites read these switches and counters; `TwinTabRow` feeds and
// honours them, `TwinRootView` counts its root bodies).

/// `TabRowView`'s kill switches (Rows/TabRowView.swift), read from the same environment.
enum TabRowView {
  /// `DEW_LOADING_SPRING_EVERY_TICK=1` (or `true`, `yes`): every load step springs the fill and redraws the row, as before.
  static let loadingSpringEveryTick: Bool = {
    let env = ProcessInfo.processInfo.environment["DEW_LOADING_SPRING_EVERY_TICK"]?.lowercased()
    return env == "1" || env == "true" || env == "yes"
  }()

  /// `DEW_CLEANUP_HOVER_ALL_ROWS=1` (or `true`, `yes`): every row reads Clean up's hover first, as before.
  static let cleanUpHoverAllRows: Bool = {
    let env = ProcessInfo.processInfo.environment["DEW_CLEANUP_HOVER_ALL_ROWS"]?.lowercased()
    return env == "1" || env == "true" || env == "yes"
  }()

  /// `TabRowView.pillPressTracking`: the pill is today's `ButtonStyle` button, as before (`DEW_ROW_LAYOUT_OLD=1`
  /// or an earlier switch of the lane; tests set it to draw both in one run). The twin's row has one AppKit click either
  /// way (`TwinTabRow`'s mouse handling: on the mouse up of a press that never went 10 pt, the activating click too, its
  /// controls' presses their own), so only the count below follows it; rows given a cell after that take it.
  @MainActor static var pillPressTracking = SidebarDragFixes.rowLayoutOld

  /// `DEW_PAIR_HOLD_SLOT=lit`: the slot stays lit while the page is held on a row to pair (`TabListTable`), as before.
  static let pairHoldKeepsSlotLit = ProcessInfo.processInfo.environment["DEW_PAIR_HOLD_SLOT"]?.lowercased() == "lit"
  /// A lit pair row keeps its section's tint under both tiles (pick "for now", 2026-11-25).
  /// `DEW_PAIR_ROW_LOOK=plain`: its glass is neutral instead, only the half in front tinted, for side-by-side captures.
  static let pairRowTinted: Bool = ProcessInfo.processInfo.environment["DEW_PAIR_ROW_LOOK"]?.lowercased() != "plain"
  /// `TabRowView.pillStylesDrawn`: how many rows drew each pill (true: the `ButtonStyle` one: `pillPressTracking`, or
  /// keyboard navigation on). The twin counts a row's layout (today's row body, `TwinTabRow.noteLaidOut`). nil (one
  /// check) unless a test sets it.
  @MainActor static var pillStylesDrawn: [Bool: Int]?
  @MainActor static func notePillStyle(_ old: Bool) {
    if pillStylesDrawn != nil { pillStylesDrawn![old, default: 0] += 1 }
  }
}

/// `TabRowCounters` (Rows/TabRowView.swift): row bodies, pill closures and fills redrawn per page while a test counts
/// (nil: not counting). The twin's row counts a layout of itself (or of its title alone) as a row body, a full layout as
/// a pill closure too (it draws the pill), and each fill frame it sets (a layout, or a loading step on its own) as a fill.
@MainActor enum TabRowCounters {
  static var rows: [UUID: Int]?
  static var backgrounds: [UUID: Int]?
  static var fills: [UUID: Int]?
  static func noteRow(_ id: UUID) { if rows != nil { rows![id, default: 0] += 1 } }
  static func noteBackground(_ id: UUID) { if backgrounds != nil { backgrounds![id, default: 0] += 1 } }
  static func noteFill(_ id: UUID) { if fills != nil { fills![id, default: 0] += 1 } }
}

/// `RootView.bodies` (Shell/RootView.swift; UIRootAnimationScopeTests): how often the root re-read its state. The
/// twin's root has no body; it counts each time it reads AppState for its shell again on a key-window change, which it
/// does only with the old whole-root animations (`AppState.rootAnimationsWhole`, `TwinRootView.observeState`). Scoped
/// (the default), a key change fades the dim, the stoplights and the toast layer in Core Animation and the count stays 0.
@MainActor enum RootView {
  static var bodies = 0
  static func noteBody() { bodies &+= 1 }
}

// From UIYourButtonsTests+Twin.swift (`TwinTitlePill` answers it under E2E, as today's pill does).

/// Today's title pill's test hook (TopBarView.swift's `TitleBarPill.showSiteSettings`): the site's settings shown from a
/// test. The twin's main row pill (TwinTitlePill) answers it under E2E.
enum TitleBarPill {
  static let showSiteSettings = Notification.Name("dew.titleBar.showSiteSettings")
}
