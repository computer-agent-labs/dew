import AppKit
import DewCore
import DewEngine
import Sparkle

/// Keeps an older Dew from opening data a newer Dew's engine has upgraded (`EngineDataMarker`): an old build reopened
/// from an old disk image or a copy in Downloads after an engine update, or a re-shipped older engine.
///
/// Before the engine starts, the marker in the Mac's data root is compared with this build's Chromium; a newer one
/// shows "Your data was last opened by a newer version of Dew" with Update Dew (Sparkle's own update window, published
/// builds only) or Quit, and Dew quits without starting the engine. After a clean engine start the marker is written with
/// this build's Chromium.
///
/// Only someone's own Dew (`EngineDataMarker.guardApplies`): dev copies and test runs (another bundle id, an E2E suite,
/// the engine harness, an `--e2e-output` or speed run) neither check nor write. Their data folders are their own, an
/// alert must never hold an unattended run, and an agent may open one folder with builds on different engines.
/// `--engine-data-guard` turns it on in a dev copy, to try it by hand.
@MainActor
enum NewerEngineGuard {
  /// The launch flag that turns the guard on in a dev copy or test run.
  static let forceSwitch = "engine-data-guard"

  /// Whether this launch checks and writes the marker.
  static func applies(_ options: LaunchOptions) -> Bool {
    EngineDataMarker.guardApplies(devOrTest: options.isDevOrTestLaunch,
                                  automated: options.e2eSuite != nil || options.engineHarness || options.e2eOutput != nil,
                                  forced: options.passthroughSwitches[forceSwitch] != nil)
  }

  /// Before the engine starts: returns when it may start, otherwise tells the person and quits (never returns).
  static func checkBeforeStart(_ options: LaunchOptions) {
    guard applies(options) else { return }
    let root = options.resolvedUserDataDirectory
    let engineMajor = DewEngineBootstrap.chromiumMajorVersion
    guard case let .refuse(dataMajor, _) = EngineDataMarker.decide(markerData: EngineDataMarker.read(in: root),
                                                                    engineMajor: engineMajor) else { return }
    NSLog("Dew: data in %@ was last opened by Chromium %ld, newer than this build's %ld: not starting the engine",
          root.path, dataMajor, engineMajor)
    refuse()
  }

  /// After CefInitialize succeeded (`DewEngineBootstrap.engineInitialized`): records this build's Chromium.
  static func recordStart(_ options: LaunchOptions) {
    guard applies(options), DewEngineBootstrap.engineInitialized else { return }
    let major = DewEngineBootstrap.chromiumMajorVersion
    guard major > 0 else { return }
    let version = DewEngineBootstrap.chromiumVersion
    let marker = EngineDataMarker(chromiumMajor: major,
                                  chromiumVersion: version.isEmpty ? nil : version,
                                  appBuild: AppVersion.isPublished() ? AppVersion.build() : nil)
    do {
      try marker.write(in: options.resolvedUserDataDirectory)
    } catch {
      NSLog("Dew: couldn't write %@: %@", EngineDataMarker.fileName, String(describing: error))
    }
  }

  private static func refuse() -> Never {
    NSApp.setActivationPolicy(.regular)
    AppActivation.activate(ignoringOtherApps: true)
    let canUpdate = AppUpdater.disabledReason() == nil
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = "Your data was last opened by a newer version of Dew"
    alert.informativeText = canUpdate
      ? "This version can't open it safely. Update to the latest Dew to carry on."
      : "This version can't open it safely. Install the latest Dew to carry on."
    if canUpdate { alert.addButton(withTitle: "Update Dew") }
    alert.addButton(withTitle: "Quit")
    let answer = alert.runModal()
    if canUpdate, answer == .alertFirstButtonReturn { LatestDewUpdate.run() }
    exit(0)
  }
}

/// Update Dew from the newer-engine alert: Sparkle's standard update window, with no engine and no Dew window. Sparkle
/// only moves to a higher build, which is the newer Dew the data needs. Installing relaunches into it; any other end
/// of the check (up to date, Remind me later, an error) quits.
@MainActor
private final class LatestDewUpdate: NSObject, SPUUpdaterDelegate {
  private static var current: LatestDewUpdate?
  private var controller: SPUStandardUpdaterController?

  static func run() -> Never {
    let update = LatestDewUpdate()
    current = update
    let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: update, userDriverDelegate: nil)
    update.controller = controller
    do {
      try controller.updater.start()
    } catch {
      NSLog("Dew: updater didn't start: %@", String(describing: error))
      exit(0)
    }
    controller.updater.checkForUpdates()
    NSApp.run()
    exit(0)
  }

  /// Through `terminate`, not `exit`: an update Sparkle was told to install on quit installs then.
  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
    Task { @MainActor in NSApp.terminate(nil) }
  }
}
