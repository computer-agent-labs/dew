import AppKit

/// The "command bar: key caps drawn in one pass" suite (`CommandBarKeysSuites.swift`, SwiftUI only) compares today's
/// drawn key caps with its own `DEW_COMMAND_ROWS_OLD=1` views. That's a choice inside today's renderer. The twin draws its
/// key caps in AppKit (`TwinLazySearch`), and the shared command-bar suites check them, so the twin registers no test here.
extension CommandTrackSuites {
  static func commandBarKeysTests(_ s: E2ESuite) {}
}
