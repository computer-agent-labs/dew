#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of UIPreferencesTests.swift: kept apart so the AppKit twin builds the suite (its own logo picture is in
// Sources/DewTwin/Testing/UIPreferencesTests+Twin.swift).
extension UISuites {
  /// The Dew logo in Dew's windows (`DewLogoImage`), drawn 32 pt across.
  @MainActor
  static func renderedDewLogo() -> NSImage? {
    ImageRenderer(content: DewLogoImage().frame(width: 32, height: 32)).nsImage
  }
}
