#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The twin's side of UIPreferencesTests.swift (today's is UIPreferencesTests+SwiftUI.swift).
extension UISuites {
  /// The Dew logo in the twin's windows (`TwinSetupLogo`, as `DewLogoImage`), 32 pt across.
  @MainActor
  static func renderedDewLogo() -> NSImage? {
    TwinSetupLogo.image().map { NSImage(cgImage: $0, size: NSSize(width: 32, height: 32)) }
  }
}
