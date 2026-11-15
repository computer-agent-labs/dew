import AppKit
import DewCore

// The speed suites (UISidebarEmbossTests, UISidebarHoverTests, UIToastLayerTests)
// read switches and counters that live in SwiftUI files the twin leaves out (Rows/TabRowView.swift,
// Content/Feedback/ToastLayerHost.swift). These are the same names, so the suites compile in the twin. The switches
// read the same environment, and the twin's rows honour them (`TwinTabRow`); `TabRowCounters` is fed by `TwinTabRow`.
// The toast layer is the twin's own: `ToastHostingView` in Shell/TwinToasts.swift. The stand-ins never fake
// a pass.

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
