#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// The twin's harness entry points (Harness/TwinHarnessHooks.swift), on the harness's entry class.
extension HarnessEntry: TwinHarnessHooks {
  func installInAppGlassCapture() { TwinInAppGlassCapture.install() }
}
