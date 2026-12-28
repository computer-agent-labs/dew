
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// The harness's side of `HarnessHooks` (Sources/DewApp/Harness/HarnessHooks.swift): the bundle's principal class in
/// Debug, compiled into the app in ReleaseE2E. `Harness.load()` finds it by its Objective-C name, either way.
@objc(DewHarnessEntry)
@MainActor
final class HarnessEntry: NSObject, HarnessHooks {
  func installBackground() { E2EBackground.install() }

  func install(options: LaunchOptions, appDelegate: AppDelegate) { E2EHooks.install(options: options, appDelegate: appDelegate) }

  func profileReady(options: LaunchOptions) { E2EProfileSeed.seed(options: options) }

  func runEngineHarness(engine: any BrowserEngine, options: LaunchOptions) { EngineHarness.run(engine: engine, options: options) }

  func runUIScenarios(app: AppState, window: NSWindow, options: LaunchOptions) {
    UIScenarios.run(app: app, window: window, options: options)
  }

  func runScriptedImport(spec: String, importer: ImportSystem, app: AppState, reportDirectory: URL) {
    ImportScriptedRun.run(spec: spec, importer: importer, app: app, reportDirectory: reportDirectory,
                          noPrompt: TestLaunch.has("ui-import-browser-no-prompt"),
                          openOnly: TestLaunch.has("ui-import-browser-open-only"),
                          profileFolder: TestLaunch.value("ui-import-browser-profile"),
                          home: TestLaunch.value("ui-import-browser-home"),
                          allowMore: TestLaunch.has("ui-import-browser-allow-more"),
                          quitWhenDone: TestLaunch.has("ui-import-browser-quit"))
  }

  func trackPointer(_ event: NSEvent) { E2EVirtualPointer.track(event) }

  func postedInBackground(_ event: NSEvent) -> Bool {
    E2EBackground.enabled && WindowInput.dispatchLog.suffix(128).contains { $0.keyboard && abs($0.timestamp - event.timestamp) < 0.000_001 }
  }

  func leakReferenceTrace(_ addresses: [String]) -> String { E2ELeakTrace.referenceTrace(addresses) }

  func registerCommandDriver(_ system: CommandSystem) { system.registerE2EDriverIfNeeded() }

  func engineStarted(_ engine: any BrowserEngine) {
    EngineWiring.introspection.engine = engine
    E2EDrivers.engineIntrospection = EngineWiring.introspection
  }

  func scheduleEngineTests(options: LaunchOptions) {
    if let spec = TestLaunch.value("engine-quit-test") { EngineWiring.scheduleQuitTest(spec, output: options.e2eOutput) }
    if TestLaunch.has("engine-webstore-test") { EngineWiring.scheduleWebStoreTest(output: options.e2eOutput) }
  }

  var selfTestAccountFolder: String { SelfTestAccounts.folderA }

  func windowImage(_ window: NSWindow) -> CGImage? { WindowSnapshot.image(of: window) }

  var snapshotDirectory: URL { UIScenarios.snapshotDir }
}

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// The in-app glass capture (Harness/HarnessHooks.swift), on the harness's entry class.
extension HarnessEntry {
  func installInAppGlassCapture() { InAppGlassCapture.install() }
}
