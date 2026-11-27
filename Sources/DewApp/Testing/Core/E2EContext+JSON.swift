#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import Foundation

// A JSON attachment, shared with suites the AppKit twin compiles (docs/app-ui.md: DewAgentReadComparisonSuite,
// HindsightSuite), apart from RealWorldSuite.swift and HeavySitesPerfSuite.swift, which wait in the twin.

extension E2EContext {
  func attachJSON(_ object: Any, name: String, allowedWhenPrivate: Bool = false) {
    if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
      attach(data, name: name, allowedWhenPrivate: allowedWhenPrivate)
    }
  }
}
