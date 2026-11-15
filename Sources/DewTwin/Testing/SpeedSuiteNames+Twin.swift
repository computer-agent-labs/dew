import AppKit
import DewCore

// The speed suites (UISidebarEmbossTests, UISidebarHoverTests, UIToastLayerTests)
// read switches and counters that live in SwiftUI files the twin leaves out (Rows/TabRowView.swift,
// Content/Feedback/ToastLayerHost.swift). These are the same names, so the suites compile in the twin. The switches
// read the same environment. Nothing in the twin feeds the row counters yet, so the checks that need them fail in the
// twin (the selected fill) until its rows are ported. The stand-ins never fake a pass. The
// toast layer is the twin's own now: `ToastHostingView` in Shell/TwinToasts.swift.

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
/// (nil: not counting). The twin's rows don't count yet.
@MainActor enum TabRowCounters {
  static var rows: [UUID: Int]?
  static var backgrounds: [UUID: Int]?
  static var fills: [UUID: Int]?
  static func noteRow(_ id: UUID) { if rows != nil { rows![id, default: 0] += 1 } }
  static func noteBackground(_ id: UUID) { if backgrounds != nil { backgrounds![id, default: 0] += 1 } }
  static func noteFill(_ id: UUID) { if fills != nil { fills![id, default: 0] += 1 } }
}
