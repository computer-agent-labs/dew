import AppKit
import DewCore
import DewEngine
import Sparkle

/// Keeps an older Dew from opening data a newer Dew's engine has upgraded (`EngineDataMarker`): an old build reopened
/// from an old disk image or a copy in Downloads after an engine update, or a re-shipped older engine.
///
/// Right after the profile lock is taken (`main`), before the run record, the accounts' folders or the engine touch the
/// data root, the marker there is compared with this build's Chromium; a newer one
/// shows "Your data needs a newer version of Dew" with Update Dew (Sparkle's own update window, published builds only)
/// or Quit, and Dew quits without starting the engine. Just before the engine starts (`markBeforeStart`, the statement
/// before `DewEngineBootstrap.start`) the marker is raised to this build's Chromium and kept, whatever the start does:
/// a crash or a hang inside CefInitialize still leaves it. A raising write that fails stops the start.
///
/// Only someone's own Dew (`EngineDataMarker.guardApplies`): unattended runs and copies with another bundle id (dev
/// copies, the update gate's) neither check nor write. Their data folders are their own, an alert must never hold an
/// unattended run, and an agent may open one folder with builds on different engines. `--engine-data-guard` turns it on
/// in a dev copy, to try it by hand.
@MainActor
enum NewerEngineGuard {
  /// The launch flag that turns the guard on in a dev copy or test run.
  static let forceSwitch = "engine-data-guard"

  /// Whether this launch checks and writes the marker.
  static func applies(_ options: LaunchOptions) -> Bool {
    EngineDataMarker.guardApplies(
      productionIdentity: LaunchOptions.isProductionIdentity,
      automated: options.e2eSuite != nil || options.engineHarness || options.e2eOutput != nil || AppDelegate.isAutomatedRun,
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
    refuse(dataMajor: dataMajor, engineMajor: engineMajor, e2eOutput: options.e2eOutput)
  }

  /// Which key this launch's cookies use (`CookieKeyChoice`), from the marker as the last Dew left it and the cookie
  /// databases in `engineRoot`: before `markBeforeStart` raises the marker, and before Chromium opens any of them.
  /// Every launch of the real app's identity chooses, unattended ones too (an agent's `--skip-onboarding` launch on the
  /// person's data would otherwise delete v10 cookies and write v11 with no marker); only launches the guard covers
  /// record the choice (`markBeforeStart`). Dev copies (another bundle id, their own data and the mock keychain) keep
  /// Chromium's default: nil. An engine before 158 has no such feature: nil.
  /// The framework is loaded first (its version), as `checkBeforeStart` does, so the scan's SQLite work never runs
  /// across its load (`LaunchPrefetch`).
  static func cookieKey(_ options: LaunchOptions, engineRoot: URL) -> CookieKeyChoice.Decision? {
    guard applies(options) || LaunchOptions.isProductionIdentity else { return nil }
    guard DewEngineBootstrap.chromiumMajorVersion >= CookieKeyChoice.firstProtectedMajor else { return nil }
    let dataRoot = options.resolvedUserDataDirectory.standardizedFileURL.path
    let rootPath = engineRoot.standardizedFileURL.path
    // The engine root as the marker names it: relative to the data root (`Accounts/Chromium`), else its whole path.
    let rootName = rootPath.hasPrefix(dataRoot + "/") ? String(rootPath.dropFirst(dataRoot.count + 1)) : rootPath
    return CookieKeyChoice.decide(markerData: EngineDataMarker.read(in: options.resolvedUserDataDirectory),
                                  engineRoot: rootName) {
      CookieKeyChoice.scan(engineRoot: engineRoot)
    }
  }

  /// Just before `DewEngineBootstrap.start` (`EngineWiring`), so the marker means "CefInitialize was called on this
  /// data": raises it to this build's Chromium (never lowers it; major 0, a framework that didn't load, writes nothing),
  /// with this launch's cookie key and the engine root it was chosen for (`cookieKey`'s `record` and `root`; nil keeps
  /// the file's).
  /// When that write fails, or the file is there but can't be read, the engine doesn't start, or it could upgrade the
  /// data with no marker saying so: Dew says so and quits (never returns then).
  static func markBeforeStart(_ options: LaunchOptions, cookieKey: String?, cookieKeyRoot: String?) {
    guard applies(options) else { return }
    let root = options.resolvedUserDataDirectory
    let major = DewEngineBootstrap.chromiumMajorVersion
    let version = DewEngineBootstrap.chromiumVersion
    let marker = EngineDataMarker(chromiumMajor: major,
                                  chromiumVersion: version.isEmpty ? nil : version,
                                  appBuild: AppVersion.isPublished() ? AppVersion.build() : nil,
                                  cookieKey: cookieKey,
                                  cookieKeyRoot: cookieKey == nil ? nil : cookieKeyRoot)
    guard case let .failed(reason) = marker.markBeforeStart(in: root) else { return }
    NSLog("Dew: couldn't raise %@ in %@ to Chromium %ld (%@): not starting the engine. The way out: free space, or "
            + "make the folder and the file readable and writable, then open Dew again",
          EngineDataMarker.fileName, root.path, major, reason)
    let automated = options.e2eSuite != nil || options.engineHarness || options.e2eOutput != nil
    if !automated {
      NSApp.setActivationPolicy(.regular)
      if !TestLaunch.isBackground { NSApp.activate(ignoringOtherApps: true) }
      let alert = NSAlert()
      alert.alertStyle = .critical
      alert.messageText = "Dew couldn't open your data safely"
      alert.informativeText = "It couldn't read or save a small file in its data folder before starting (\(reason)). "
        + "Make sure your Mac has free space and Dew's data folder and the files in it can be read and written, then "
        + "open Dew again."
      alert.addButton(withTitle: "Quit")
      alert.runModal()
    } else {
      FileHandle.standardError.write(Data("Dew: couldn't raise \(EngineDataMarker.fileName): \(reason); not starting the engine\n".utf8))
    }
    exit(70)  // EX_SOFTWARE, as a failed engine start
  }

  /// How the alert offers the newer Dew.
  private enum Offer {
    /// Sparkle's update window replaces this copy.
    case update
    /// Sparkle can't replace this copy where it is (`EngineDataMarker.canUpdateInPlace`): the disk image, in a browser.
    case download(URL)
    /// A local build: no feed.
    case none
  }

  private static func offer() -> Offer {
    guard AppUpdater.disabledReason() == nil else { return .none }
    let app = Bundle.main.bundleURL
    let readOnly = (try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
    if EngineDataMarker.canUpdateInPlace(appPath: app.path, onReadOnlyVolume: readOnly) { return .update }
    guard let feed = AppVersion.value("SUFeedURL", in: Bundle.main.infoDictionary).flatMap(URL.init(string:)),
          let dmg = EngineDataMarker.downloadURL(feedURL: feed) else { return .none }
    return .download(dmg)
  }

  /// What an E2E run with `--engine-data-guard` checks from outside (`engine-guard-refuse`,
  /// `Tests/E2E/tools/engine-guard-refusal.py`): the app never reaches its E2E runner, so it says here what it decided
  /// and what the alert shows, just before the alert.
  static let e2eRefusalFile = "engine-guard-refused.json"

  private static func refuse(dataMajor: Int, engineMajor: Int, e2eOutput: URL?) -> Never {
    NSApp.setActivationPolicy(.regular)
    // The alert is the whole launch, so it comes forward even with --no-activate (AppActivation would keep it behind
    // the front app with nothing saying why Dew didn't open). Only a background test run stays behind.
    if !TestLaunch.isBackground { NSApp.activate(ignoringOtherApps: true) }
    let offer = offer()
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = "Your data needs a newer version of Dew"
    switch offer {
    case .update:
      alert.informativeText = "This version can't open it safely. Update to the latest Dew to carry on."
      alert.addButton(withTitle: "Update Dew")
    case .download:
      alert.informativeText = "This version can't open it safely. Download the latest Dew to carry on."
      alert.addButton(withTitle: "Download Dew")
    case .none:
      alert.informativeText = "This version can't open it safely. Install the latest Dew to carry on."
    }
    alert.addButton(withTitle: "Quit")
    if let e2eOutput {
      let shown: [String: Any] = ["dataMajor": dataMajor, "engineMajor": engineMajor, "messageText": alert.messageText,
                                  "informativeText": alert.informativeText, "buttons": alert.buttons.map(\.title)]
      if let data = try? JSONSerialization.data(withJSONObject: shown, options: [.prettyPrinted, .sortedKeys]) {
        try? data.write(to: e2eOutput.appendingPathComponent(e2eRefusalFile), options: .atomic)
      }
    }
    let answer = alert.runModal()
    if answer == .alertFirstButtonReturn {
      switch offer {
      case .update: LatestDewUpdate.run()
      case .download(let url): openOutsideDew(url)
      case .none: break
      }
    }
    exit(0)
  }

  /// Opens `url` in the person's browser, or Safari when that's Dew (this Dew quits without starting its engine, so it
  /// couldn't), then quits.
  private static func openOutsideDew(_ url: URL) -> Never {
    let workspace = NSWorkspace.shared
    var chosen = workspace.urlForApplication(toOpen: url)
    if let found = chosen, let id = Bundle(url: found)?.bundleIdentifier,
       id == Bundle.main.bundleIdentifier || id == LaunchOptions.productionBundleIdentifier {
      chosen = nil
    }
    guard let browser = chosen ?? workspace.urlForApplication(withBundleIdentifier: "com.apple.Safari") else { exit(0) }
    workspace.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration()) { _, error in
      if let error { NSLog("Dew: couldn't open the download: %@", String(describing: error)) }
      DispatchQueue.main.async { exit(0) }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { exit(0) }
    NSApp.run()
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

  /// The feed Dew's own updater reads (`AppUpdater`): the nightly one when Nightly updates is on, since nightly builds
  /// get a newer Chromium first and are the likeliest to have written the data this build refuses.
  func feedURLString(for updater: SPUUpdater) -> String? { NightlyUpdates.feedURL() }

  /// Through `terminate`, not `exit`: an update Sparkle was told to install on quit installs then.
  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
    Task { @MainActor in NSApp.terminate(nil) }
  }
}
