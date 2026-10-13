import AppKit
import os
import DewCore
import Sparkle

/// Automatic updates (Sparkle 2). Checks at every launch and every hour, downloads quietly, installs when the app quits, and
/// reports a downloaded update once (`onUpdateReady`) so the app can offer "Restart" right away.
///
/// Published builds only: the update publisher sets the feed URL and the public EdDSA key (Info.plist `SUFeedURL`,
/// `SUPublicEDKey`, from `DEW_UPDATE_FEED_URL` / `DEW_UPDATE_PUBLIC_KEY`). Local builds leave both empty and never
/// check. The feed and every archive must be signed with that key (`SURequireSignedFeed`,
/// `SUVerifyUpdateBeforeExtraction`), so SigmaOS's feed and key can't reach this app, and this app's can't reach SigmaOS.
@MainActor
final class AppUpdater: NSObject {
  static let log = Logger(subsystem: "com.dewbrowser.macos", category: "updates")

  /// Why this launch doesn't update, or nil when it does.
  static func disabledReason(info: [String: Any]? = Bundle.main.infoDictionary,
                             arguments: [String] = ProcessInfo.processInfo.arguments) -> String? {
    if AppVersion.value("SUFeedURL", in: info) == nil || AppVersion.value("SUPublicEDKey", in: info) == nil { return "local build" }
    // The release gate smoke-tests the exact candidate with updating off.
    if arguments.contains("--disable-updates") { return "--disable-updates" }
    if runsTestSuite(arguments: arguments) { return "test run" }
    return nil
  }

  /// An E2E suite or UI scenario. Background mode alone (`--e2e-background`, `--e2e-space=`) is not one: the release
  /// gate runs its test copies that way, with updates and What's new on.
  static func runsTestSuite(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
    arguments.contains { arg in
      (arg.hasPrefix("--e2e") && arg != "--e2e-background" && !arg.hasPrefix("--e2e-space=")) || arg.hasPrefix("--ui-")
    }
  }

  /// The release gate's test copies (`--update-gate`; never honoured by the real app's bundle id): quit as soon as an
  /// update is ready (it installs on quit) or a check ends without one, so the gate drives them without Apple Events.
  static let gateMode = !LaunchOptions.isProductionIdentity && ProcessInfo.processInfo.arguments.contains("--update-gate")

  private var controller: SPUStandardUpdaterController?
  private var installNow: (() -> Void)?
  /// The downloaded update waiting for a restart ("0.0.4"), if any.
  private(set) var readyVersion: String?
  /// Called once per downloaded update with its version.
  var onUpdateReady: ((String) -> Void)?
  /// What the Update ready card shows (`ReadyUpdateFlow`). Check for updates is Sparkle's own window here, so the card
  /// only offers the ready update's Restart.
  private var flow = ReadyUpdateFlow()
  /// Check for updates' answer in the card: bring it into sight (`UpdateCardReveal`).
  var revealCard: () -> Void = {}
  var onCardState: ((UpdateCardState) -> Void)?
  var cardState: UpdateCardState { flow.card }
  /// The version the card is shown for: the ready update's.
  var cardVersion: String? { readyVersion }

  func start() {
    let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
    self.controller = controller
    do {
      try controller.updater.start()
      Self.log.notice("updates on: \(controller.updater.feedURL?.absoluteString ?? "?", privacy: .public)")
      // Every launch checks, not only when the hourly interval has passed (Sparkle: right after start, and only with
      // automatic checks on).
      if controller.updater.automaticallyChecksForUpdates { controller.updater.checkForUpdatesInBackground() }
    } catch {
      Self.log.error("updater didn't start: \(String(describing: error), privacy: .public)")
    }
  }

  /// Check for Updates… (Sparkle's own window: "up to date", or the update with Install).
  func checkForUpdates() { controller?.checkForUpdates(nil) }

  var canCheckForUpdates: Bool { controller?.updater.canCheckForUpdates ?? false }

  /// Installs the downloaded update and relaunches.
  func restartToUpdate() { installNow?() }

  /// Try again on the card: checks again.
  func tryAgain() { checkForUpdates() }

  /// An answer had its time on the card: it goes back to what it showed.
  func answerSeen() {
    flow.answerSeen()
    onCardState?(flow.card)
  }
}

extension AppUpdater: SPUUpdaterDelegate {
  /// A downloaded update installs on quit. Taking it over (`true`) lets the app offer Restart now; quitting still
  /// installs it.
  func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
               immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
    installNow = immediateInstallHandler
    let isNew = readyVersion != item.displayVersionString
    readyVersion = item.displayVersionString
    Self.log.notice("update \(item.displayVersionString, privacy: .public) (\(item.versionString, privacy: .public)) ready")
    if isNew { onUpdateReady?(item.displayVersionString) }
    if Self.gateMode { DispatchQueue.main.async { NSApp.terminate(nil) } }
    return true
  }

  func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
    let code = (error as NSError).code
    guard code != Int(SUError.noUpdateError.rawValue) else { return }
    Self.log.error("update check stopped: \(String(describing: error), privacy: .public)")
  }

  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
    Self.log.notice("update check finished: \(error.map { String(describing: $0) } ?? "no error", privacy: .public)")
    if Self.gateMode, readyVersion == nil { DispatchQueue.main.async { NSApp.terminate(nil) } }
  }
}
