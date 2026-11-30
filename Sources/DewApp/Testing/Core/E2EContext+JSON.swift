#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import Foundation

// A JSON attachment, shared with suites the app compiles (docs/app-ui.md: DewAgentReadComparisonSuite,
// HindsightSuite), apart from RealWorldSuite.swift and HeavySitesPerfSuite.swift, which wait in the app.

extension E2EContext {
  func attachJSON(_ object: Any, name: String, allowedWhenPrivate: Bool = false) {
    if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
      attach(data, name: name, allowedWhenPrivate: allowedWhenPrivate)
    }
  }
}
