import AppKit
import os
import ServiceManagement
import DewCore
import Sparkle

/// Automatic updates (Sparkle 2). Checks at every launch and every hour, downloads quietly, installs when the app quits, and
/// reports a downloaded update once (`onUpdateReady`) so the app can offer "Restart" right away. A check that fails (the
/// Mac fell asleep mid-download, the network dropped) is tried again soon and after the Mac wakes (`UpdateRetry`), not an
/// hour later.
///
/// Check for updates answers in the Update ready card (`ReadyUpdateFlow`) instead of Sparkle's window: this class is
/// Sparkle's user driver. Sparkle shows its user driver only checks someone started, and updates it can't install
/// quietly; those download without asking too. Every ready update shows as the Update ready card under the pages, and
/// a download that finishes shows only the card.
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

  /// Test copies only (`--update-check`): Check for updates at launch instead of the quiet check, to see its modals
  /// without clicking.
  static let checkAtLaunch = !LaunchOptions.isProductionIdentity && ProcessInfo.processInfo.arguments.contains("--update-check")

  private var updater: SPUUpdater?
  /// Check for updates' answer is in the Update ready card: bring it into sight (`UpdateCardReveal`).
  var revealCard: () -> Void = {}
  /// The card's answers to Restart and Check for updates (`ReadyUpdateFlow`).
  private var flow = ReadyUpdateFlow()
  private var installNow: (() -> Void)?
  /// Sparkle's way to send the quit again after Restart's was cancelled (`showInstallingUpdate`).
  private var retryQuit: (() -> Void)?
  /// Watches the installer of an update prepared before this launch (`watchPreparedInstaller`).
  private var installerWatch: Task<Void, Never>?
  /// The prepared update's installer stopped and its session was dismissed: check again once the session ends.
  private var checkAfterCycle = false
  /// Builds of prepared updates dismissed although their installer's job was never seen (`watchPreparedInstaller`).
  private var dismissedUnseenBuilds: Set<String> = []
  /// The downloaded update waiting for a restart ("0.0.4"), if any.
  private(set) var readyVersion: String?
  /// Called once per downloaded update with its version (the Update ready card under the pages, `UpdateReadyCard`).
  var onUpdateReady: ((String) -> Void)?
  /// The ready update can't be installed any more (its installer stopped): take back its Restart offer.
  var onUpdateLost: (() -> Void)?
  var onCardState: ((UpdateCardState) -> Void)?
  /// What the Update ready card shows (`ReadyUpdateFlow`).
  var cardState: UpdateCardState { flow.card }
  /// The version the card is shown for: the ready update's.
  var cardVersion: String? { readyVersion }
  /// Someone chose Check for updates and waits for the answer: it comes in the card.
  private var userWaiting = false
  /// The update Sparkle found and is downloading or preparing (it can't start another check meanwhile).
  private var pendingItem: SUAppcastItem?
  private var retry = UpdateRetry()
  private var retryTask: Task<Void, Never>?
  private var wakeObserver: (any NSObjectProtocol)?

  func start() {
    let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
    do {
      try updater.start()
      self.updater = updater
      Self.log.notice("updates on: \(updater.feedURL?.absoluteString ?? "?", privacy: .public)")
      if Self.checkAtLaunch {
        checkForUpdates()
      } else if updater.automaticallyChecksForUpdates {
        // Every launch checks, not only when the hourly interval has passed (Sparkle: right after start, and only with
        // automatic checks on).
        updater.checkForUpdatesInBackground()
      }
    } catch {
      Self.log.error("updater didn't start: \(String(describing: error), privacy: .public)")
    }
  }

  /// Check for Updates…: answered in the card, brought into sight: "Checking…", then the downloaded update's Restart
  /// offer, the download under way, "You're up to date" or "Couldn't check".
  func checkForUpdates() {
    revealCard()
    if readyVersion != nil { revealReady(); return }
    flow.checkAsked()
    publishCard()
    userWaiting = true
    if let pendingItem { showDownloading(pendingItem); return }
    guard let updater else { userWaiting = false; checkFailed(); return }
    // While a quiet check is still reading the feed Sparkle ignores this; that check's end answers instead.
    updater.checkForUpdates()
  }

  /// Installs the downloaded update and relaunches.
  func restartToUpdate() { installNow?() }

  /// Try again on the card's "Couldn't check" (or "Couldn't download"): checks again.
  func tryAgain() {
    switch flow.tryAgain() {
    case .none: return
    case .download, .check: checkForUpdates()
    }
  }

  /// "You're up to date" or "Couldn't check" had its time: the card goes back to what it showed.
  func answerSeen() {
    flow.answerSeen()
    publishCard()
  }

  // MARK: Ready

  /// `prepared`: Sparkle had it downloaded before this check (`showUpdateFound` at the installing stage).
  private func ready(_ item: SUAppcastItem?, prepared: Bool = false, install: @escaping () -> Void) {
    // Restart can be chosen again (the card) if the app didn't quit: Sparkle then sends the quit again, with
    // its retry or with the same install (`SPUInstallerDriver.installWithToolAndRelaunch`: "The user can request trying
    // to relaunch/quit the app multiple times"). Taps within 3 seconds are one attempt.
    var lastAttempt: ContinuousClock.Instant?
    installNow = { [weak self] in
      let now = ContinuousClock.now
      if let lastAttempt, now - lastAttempt < .seconds(3) { return }
      lastAttempt = now
      self?.stopWatchingInstaller()
      if let retryQuit = self?.retryQuit {
        Self.log.notice("restart to update: sending the quit again")
        retryQuit()
      } else {
        install()
      }
    }
    retryQuit = nil
    let version = item?.displayVersionString ?? ""
    let isNew = readyVersion != version
    readyVersion = version
    pendingItem = nil
    retry.succeeded()
    cancelRetry()
    Self.log.notice("update \(version, privacy: .public) (\(item?.versionString ?? "?", privacy: .public)) ready")
    if isNew { onUpdateReady?(version) }
    let asked = userWaiting
    userWaiting = false
    _ = flow.ready()
    publishCard()
    // A download someone waited for: the card, Update ready, in sight.
    if asked { revealCard() }
    if Self.gateMode { DispatchQueue.main.async { NSApp.terminate(nil) } }
  }

  /// A ready update's session lasts until it installs (quit or Restart). When it ends anyway, its installer stopped and
  /// Restart would do nothing: forget it, so the next check starts over.
  private func forgetReady() {
    Self.log.notice("update \(self.readyVersion ?? "", privacy: .public) no longer ready")
    readyVersion = nil
    installNow = nil
    retryQuit = nil
    stopWatchingInstaller()
    flow.forgotten()
    publishCard()
    onUpdateLost?()
  }

  /// An update Sparkle prepared before this launch has no connection to its installer until Restart, so nothing says
  /// when the installer stops: the card would offer a Restart that does nothing, and quitting wouldn't install it. Its
  /// launchd job is checked every minute. Once it had a process and has none, the update is forgotten (the card and
  /// Restart go at once), its session dismissed, and a new check starts (`checkAfterCycle`). A job missing from the start
  /// (two checks 5 s apart) is treated the same once per build and launch: had the installer been alive after all, with a
  /// job this app can't read, Sparkle offers that build again the same way and it's kept.
  private func watchPreparedInstaller(build: String, dismiss: @escaping () -> Void) {
    stopWatchingInstaller()
    let bundleID = Bundle.main.bundleIdentifier ?? ""
    installerWatch = Task { [weak self] in
      var seenRunning = false
      var missing = 0
      while !Task.isCancelled {
        if Self.installerRunning(bundleID: bundleID) {
          if !seenRunning { Self.log.notice("watching the prepared update's installer") }
          seenRunning = true
          missing = 0
        } else {
          missing += 1
        }
        guard let self else { return }
        let unseen = !seenRunning && missing >= 2 && !self.dismissedUnseenBuilds.contains(build)
        if (seenRunning && missing > 0) || unseen {
          Self.log.notice("the prepared update's installer stopped\(unseen ? " (never seen)" : "", privacy: .public)")
          if unseen { self.dismissedUnseenBuilds.insert(build) }
          self.checkAfterCycle = true
          self.forgetReady()
          dismiss()
          return
        }
        try? await Task.sleep(for: seenRunning || missing >= 2 ? .seconds(60) : .seconds(5))
      }
    }
  }

  private func stopWatchingInstaller() {
    installerWatch?.cancel()
    installerWatch = nil
  }

  /// Sparkle runs its installer as the launchd job "<bundle id>-sparkle-updater" (`SUInstallerLauncher`), in the user's
  /// domain or, for an update that needs an administrator, the system's; the job has a PID while it runs.
  nonisolated static func installerRunning(bundleID: String) -> Bool {
    let label = "\(bundleID)-sparkle-updater" as CFString
    return [kSMDomainUserLaunchd, kSMDomainSystemLaunchd].contains { domain in
      let job = SMJobCopyDictionary(domain, label)?.takeRetainedValue() as? [String: Any]
      return job?["PID"] != nil
    }
  }

  // MARK: The card

  private func publishCard() { onCardState?(flow.card) }

  private static var currentVersion: String {
    AppVersion.value("CFBundleShortVersionString", in: Bundle.main.infoDictionary) ?? ""
  }

  /// Check for updates while the update waits for the restart: the card, Update ready, brought into sight.
  private func revealReady() {
    userWaiting = false
    guard readyVersion != nil else { return }
    revealCard()
  }

  /// The download someone waits for, in the card: Downloading….
  private func showDownloading(_ item: SUAppcastItem) {
    flow.found(item.displayVersionString)
    publishCard()
  }

  /// No updater to ask: the card says "Couldn't check".
  private func checkFailed() {
    _ = flow.cycleEnded(.failed, currentVersion: Self.currentVersion)
    publishCard()
  }

  /// The end of the check someone waits for, without an update to install: the card answers (You're up to date,
  /// Couldn't check), or goes back to what it showed.
  private func answer(_ error: Error?) {
    userWaiting = false
    let code = (error as NSError?)?.code
    let end: ReadyUpdateFlow.CycleEnd
    if code == Int(SUError.installationCanceledError.rawValue) || code == Int(SUError.installationAuthorizeLaterError.rawValue) {
      end = .cancelled
    } else if error == nil || code == Int(SUError.noUpdateError.rawValue) {
      end = .nothingNew
    } else {
      end = .failed
    }
    _ = flow.cycleEnded(end, currentVersion: Self.currentVersion)
    publishCard()
    if case .failed = flow.card { revealCard() }
  }

  // MARK: Retry

  /// After a failed check: again after `UpdateRetry`'s wait (a continuous clock, so time asleep counts), and 30
  /// seconds after the Mac wakes.
  private func retryLater(after delay: Duration) {
    retryTask?.cancel()
    retryTask = Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      self?.retryNow()
    }
    if wakeObserver == nil {
      wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                                       queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.retryLater(after: .seconds(30)) }
      }
    }
  }

  private func retryNow() {
    // Sparkle ignores a check while a session is in progress, and some of its busy spells end without a cycle callback
    // (probing the installer before its scheduled check takes up to 7 s): wait them out. A session that ends in a ready
    // update or a finished cycle cancels this (`ready`, `didFinishUpdateCycle`).
    if updater?.sessionInProgress == true {
      retryLater(after: .seconds(5))
      return
    }
    cancelRetry()
    Self.log.notice("retrying the update check")
    updater?.checkForUpdatesInBackground()
  }

  private func cancelRetry() {
    retryTask?.cancel()
    retryTask = nil
    if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    wakeObserver = nil
  }
}

extension AppUpdater: SPUUpdaterDelegate {
  /// A downloaded update installs on quit. Taking it over (`true`) lets the app offer Restart now; quitting still
  /// installs it.
  func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
               immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
    ready(item, install: immediateInstallHandler)
    return true
  }

  func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
    pendingItem = item
    if userWaiting { showDownloading(item) }
  }

  func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
    let code = (error as NSError).code
    guard code != Int(SUError.noUpdateError.rawValue) else { return }
    Self.log.error("update check stopped: \(String(describing: error), privacy: .public)")
  }

  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
    Self.log.notice("update check finished: \(error.map { String(describing: $0) } ?? "no error", privacy: .public)")
    pendingItem = nil
    if readyVersion != nil { forgetReady() }
    let code = (error as NSError?)?.code
    let failed = error != nil && ![SUError.noUpdateError, .installationCanceledError, .installationAuthorizeLaterError]
      .contains { code == Int($0.rawValue) }
    // Any failed cycle, Check for updates' too: a retry that fired while Sparkle was busy did nothing, so the busy
    // cycle's failure must schedule the next one.
    let recovering = checkAfterCycle
    if recovering {
      // The prepared update's installer stopped (`watchPreparedInstaller`): download it again, once Sparkle has closed
      // this session. A Check for updates that came meanwhile gets that check's answer, not this dismissal's.
      checkAfterCycle = false
      retry.succeeded()
      retryLater(after: .seconds(5))
    } else if failed {
      let delay = retry.failed()
      Self.log.notice("update check failed \(self.retry.failures) time(s); next try in \(delay.components.seconds) s")
      retryLater(after: delay)
    } else {
      retry.succeeded()
      cancelRetry()
    }
    if userWaiting && !recovering { answer(error) }
    if Self.gateMode { DispatchQueue.main.async { NSApp.terminate(nil) } }
  }
}

/// Sparkle shows this driver only Check for updates and updates it can't install quietly (they need an administrator,
/// or a profile turned automatic downloads off). Every update downloads without asking; the cycle's end answers a
/// waiting check (`answer`).
extension AppUpdater: SPUUserDriver {
  func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
    // Info.plist turns automatic checks on (`SUEnableAutomaticChecks`), so Sparkle doesn't ask.
    reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
  }

  func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}

  func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
    // The publisher never writes information-only items; there is nothing to install.
    if appcastItem.isInformationOnlyUpdate { reply(.dismiss); return }
    if state.stage == .installing {
      // Prepared earlier: installs on quit, or now (Restart).
      ready(appcastItem, prepared: true, install: { reply(.install) })
      watchPreparedInstaller(build: appcastItem.versionString, dismiss: { reply(.dismiss) })
      return
    }
    pendingItem = appcastItem
    if userWaiting { showDownloading(appcastItem) }
    reply(.install)
  }

  func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}

  func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

  func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) { acknowledgement() }

  func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) { acknowledgement() }

  func showDownloadInitiated(cancellation: @escaping () -> Void) {}

  func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}

  func showDownloadDidReceiveData(ofLength length: UInt64) {}

  func showDownloadDidStartExtractingUpdate() {}

  func showExtractionReceivedProgress(_ progress: Double) {}

  /// Answered only by Restart (the Update ready card); otherwise the update installs on quit.
  func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
    ready(pendingItem, install: { reply(.install) })
  }

  /// Restart's quit was sent. Should the app not quit, choosing Restart again sends it again (`installNow`).
  func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
    retryQuit = applicationTerminated ? nil : retryTerminatingApplication
  }

  func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }

  /// Check for updates while Sparkle shows an update (never asks Sparkle again: it would call this again).
  func showUpdateInFocus() {
    if readyVersion != nil {
      revealReady()
    } else if let pendingItem {
      userWaiting = true
      showDownloading(pendingItem)
    }
  }

  func dismissUpdateInstallation() {}
}
