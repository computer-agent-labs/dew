import AppKit

/// The "command bar: key caps drawn in one pass" suite (`CommandBarKeysSuites.swift`, SwiftUI only) compares today's
/// drawn key caps with its own `DEW_COMMAND_ROWS_OLD=1` views. That's a choice inside today's renderer. The twin draws its
/// key caps in AppKit (`TwinLazySearch`), and the shared command-bar suites check them. The twin registers the same case
/// id and reports it skipped with the reason, so the paired run's case-id diff finds it in both apps .
extension CommandTrackSuites {
  static func commandBarKeysTests(_ s: E2ESuite) {
    s.test("command bar: key caps drawn in one pass look, read and work as the views did, and lay the card out sooner (DEW_COMMAND_ROWS_OLD=1 arm too)") { ctx in
      try ctx.skip("today's renderer only: it compares today's drawn key caps with its old views; the twin's AppKit key caps are checked by the shared command-bar suites")
    }
  }
}
