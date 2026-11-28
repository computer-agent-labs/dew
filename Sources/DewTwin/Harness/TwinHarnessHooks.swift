#if DEW_E2E
import AppKit

/// What the AppKit twin alone calls in the test harness (Sources/DewTwin/Testing), beside today's `HarnessHooks`: the
/// harness's entry class adopts it in the twin's harness (Testing/HarnessEntry+Twin.swift).
@MainActor
protocol TwinHarnessHooks: HarnessHooks {
  /// The in-app glass capture for snapshots (`TwinInAppGlassCapture`).
  func installInAppGlassCapture()
}
#endif
