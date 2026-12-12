#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Whether an agent's marker shows on a page (its glow keeps the shell drawing, so timing runs wait for none). The agents'
/// tests' provider says (made with every suite list); a build without agents shows none.
@MainActor
enum E2EAgentMarks {
  static var shown: @MainActor () -> Bool = { false }
}
