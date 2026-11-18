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
/// A ready update keeps Sparkle's session open until it installs, so Sparkle checks nothing meanwhile. While one waits,
/// the app reads the feed itself every hour, and again when Restart or Check for updates is chosen: a newer build stops
/// the ready one's installer and downloads instead (`replaceReady`), so one restart brings the newest build.
///
/// Published builds only: the update publisher sets the feed URL and the public EdDSA key (Info.plist `SUFeedURL`,
/// `SUPublicEDKey`, from `DEW_UPDATE_FEED_URL` / `DEW_UPDATE_PUBLIC_KEY`). Local builds leave both empty and never
/// check. Builds that also carry a beta feed (`DewBetaFeedURL`) read it instead while Settings › General "Nightly
/// updates" is on (`NightlyUpdates`, `feedURLString(for:)`). The feed and every archive must be signed with that key (`SURequireSignedFeed`,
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

  /// How often the feed is read while an update waits for the restart (`watchForNewer`): hourly, like Sparkle's checks.
  /// Test copies take `--update-newer-every=<seconds>`, to see a newer build replace the ready one without waiting.
  static let newerInterval: Duration = {
    let prefix = "--update-newer-every="
    guard !LaunchOptions.isProductionIdentity,
          let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }),
          let seconds = Int(arg.dropFirst(prefix.count)), seconds > 0 else { return .seconds(60 * 60) }
    return .seconds(seconds)
  }()

  private var updater: SPUUpdater?
  /// Check for updates' answer is in the card: bring it into sight (`UpdateCardReveal`).
  var revealCard: () -> Void = {}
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
  /// Its build (`CFBundleVersion`), compared with the feed's newest (`replacedByNewer`).
  private var readyBuild: Int?
  /// Ends the session of an update prepared before this launch (`showUpdateFound` at the installing stage).
  private var dismissPrepared: (() -> Void)?
  /// Reads the feed every hour while an update waits (`watchForNewer`).
  private var newerWatch: Task<Void, Never>?
  /// The feed is being read (`replacedByNewer`).
  private var lookingForNewer = false
  /// Restart or Check for updates chosen while an update waits: answered once the feed has been read, including a read
  /// that was already under way (the hourly one), so no tap is lost.
  private typealias Asked = ReadyUpdateFlow.Asked
  private var asked: Asked?
  /// The card's answers to Restart and Check for updates: its state, and whether to restart once a newer build is ready.
  private var flow = ReadyUpdateFlow()
  /// The version the card was shown for while a newer build replacing it downloads (`ReadyUpdateFlow.keepsCard`).
  private var keptCardVersion: String?
  /// Takes the card back to Restart when the quit it sent didn't come (`ReadyUpdateFlow.quitDidNotCome`).
  private var quitWatch: Task<Void, Never>?
  /// How long after the quit was sent the card offers Restart again, with Dew still here.
  private static let quitGrace: Duration = .seconds(15)
  /// Called once per downloaded update with its version (the Update ready card under the pages, `UpdateReadyCard`).
  var onUpdateReady: ((String) -> Void)?
  /// The ready update can't be installed any more (its installer stopped): take back its Restart offer.
  var onUpdateLost: (() -> Void)?
  var onCardState: ((UpdateCardState) -> Void)?
  var cardState: UpdateCardState { flow.card }
  var cardVersion: String? { readyVersion ?? keptCardVersion }
  /// Someone chose Check for updates and waits for the answer: it comes in the card.
  private var userWaiting = false
  /// The update Sparkle found and is downloading or preparing (it can't start another check meanwhile).
  private var pendingItem: SUAppcastItem?
  private var retry = UpdateRetry()
  private var retryTask: Task<Void, Never>?
  private var wakeObserver: (any NSObjectProtocol)?
  /// The next retry is a check someone started (`retryNow`): Restart or Check for updates replaced the ready update
  /// with a build the feed read found while ignoring phasing, as Sparkle's own checks someone starts do.
  private var nextCheckUserInitiated = false
  /// Nightly updates changed while Sparkle was busy: read the other feed once its session ends (`nightlyChanged`).
  private var feedChanged = false
  /// Nightly updates was switched while the feed was being read: read the newly chosen feed once that read ends.
  private var rereadFeed = false
  private var nightlyObserver: (any NSObjectProtocol)?

  func start() {
    // Decided before Sparkle's first check of the launch, which writes the `SULastCheckTime` it goes by.
    if NightlyUpdates.isAvailable() { NightlyUpdates.isOn() }
    let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
    do {
      try updater.start()
      self.updater = updater
      Self.log.notice("updates on: \(updater.feedURL?.absoluteString ?? "?", privacy: .public)")
      nightlyObserver = NotificationCenter.default.addObserver(forName: NightlyUpdates.didChange, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.nightlyChanged() }
      }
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
    flow.checkAsked()
    publishCard()
    revealCard()
    if readyVersion != nil {
      if asked == nil { asked = .check }
      if !lookingForNewer { Task { await replacedByNewer(timeout: .seconds(10)) } }
      return
    }
    userWaiting = true
    if let pendingItem { flow.found(pendingItem.displayVersionString); publishCard(); return }
    guard let updater else {
      userWaiting = false
      _ = flow.cycleEnded(.failed, currentVersion: Self.currentVersion)
      publishCard()
      return
    }
    // While a quiet check is still reading the feed Sparkle ignores this; that check's end answers instead.
    updater.checkForUpdates()
  }

  /// Installs the downloaded update and relaunches. A newer build in the feed replaces it first; the app restarts once
  /// that one is downloaded (`ReadyUpdateFlow.restartWhenReady`), with the card showing it downloading. A feed that can't be read within
  /// 5 seconds doesn't hold Restart up.
  func restartToUpdate() {
    guard installNow != nil else { return }
    // The quit was sent and the app didn't quit: send it again.
    if retryQuit != nil { installNow?(); return }
    asked = .restart
    flow.restartAsked()
    publishCard()
    if !lookingForNewer { Task { await replacedByNewer(timeout: .seconds(5)) } }
  }

  /// Try again on the card: "Couldn't download" downloads again (a check someone started; the restart once it's ready
  /// if it was for one), "Couldn't check" checks again.
  func tryAgain() {
    switch flow.tryAgain() {
    case .none:
      return
    case .download:
      publishCard()
      Self.log.notice("try again: downloading the newer build")
      userWaiting = true
      nextCheckUserInitiated = true
      retryNow()
    case .check:
      checkForUpdates()
    }
  }

  /// "You're up to date" or "Couldn't check" had its time: the card goes back to what it showed.
  func answerSeen() {
    let was = flow.card
    flow.answerSeen()
    guard flow.card != was else { return }
    // Nothing ready behind it (Check for updates' download replaced the ready one and failed): the card goes, rather than
    // offering a Restart with no installer.
    if readyVersion == nil && !flow.keepsCard { dropCard() } else { publishCard() }
  }

  private func publishCard() { onCardState?(flow.card) }

  private static var currentVersion: String {
    AppVersion.value("CFBundleShortVersionString", in: Bundle.main.infoDictionary) ?? ""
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
      self?.quitSent()
      self?.stopWatchingInstaller()
      // From here the installer must stay: a newer build found now would stop it while the quit is held.
      self?.newerWatch?.cancel()
      self?.newerWatch = nil
      if let retryQuit = self?.retryQuit {
        Self.log.notice("restart to update: sending the quit again")
        retryQuit()
      } else {
        install()
      }
    }
    retryQuit = nil
    let version = item?.displayVersionString ?? ""
    let isNew = cardVersion != version
    readyVersion = version
    keptCardVersion = nil
    readyBuild = item.flatMap { Int($0.versionString) }
    if !prepared { dismissPrepared = nil }
    pendingItem = nil
    retry.succeeded()
    cancelRetry()
    Self.log.notice("update \(version, privacy: .public) (\(item?.versionString ?? "?", privacy: .public)) ready")
    if isNew { onUpdateReady?(version) }
    let restart = flow.ready()
    publishCard()
    let asked = userWaiting
    userWaiting = false
    if Self.gateMode { DispatchQueue.main.async { NSApp.terminate(nil) }; return }
    if restart {
      Self.log.notice("restart to update: the newer build is ready")
      installNow?()
      return
    }
    // A download someone waited for: the card, Update ready, in sight.
    if asked { revealCard() }
    // Sparkle read the feed just now for an update it downloaded; one prepared before this launch may be old already,
    // and so may one from the feed Nightly updates just switched away from.
    watchForNewer(checkNow: prepared || feedChanged)
    feedChanged = false
  }

  /// A ready update's session lasts until it installs (quit or Restart). When it ends anyway, its installer stopped and
  /// Restart would do nothing: forget it, so the next check starts over.
  /// `keepCard`: a newer build replaces it for Restart, and the card stays to show that one downloading.
  private func forgetReady(keepCard: Bool = false) {
    Self.log.notice("update \(self.readyVersion ?? "", privacy: .public) no longer ready\(keepCard ? " (the card stays)" : "", privacy: .public)")
    let version = readyVersion
    readyVersion = nil
    readyBuild = nil
    installNow = nil
    retryQuit = nil
    dismissPrepared = nil
    newerWatch?.cancel()
    newerWatch = nil
    quitWatch?.cancel()
    quitWatch = nil
    stopWatchingInstaller()
    if keepCard {
      keptCardVersion = version
      return
    }
    dropCard()
  }

  /// The card goes: no update is ready, and none it shows is downloading.
  private func dropCard() {
    keptCardVersion = nil
    flow.forgotten()
    publishCard()
    onUpdateLost?()
  }

  /// The quit was sent: the card says it's restarting, and offers Restart again if Dew is still here a while later.
  private func quitSent() {
    flow.quitSent()
    publishCard()
    quitWatch?.cancel()
    quitWatch = Task { [weak self] in
      try? await Task.sleep(for: Self.quitGrace)
      guard !Task.isCancelled, let self else { return }
      Self.log.notice("restart to update: still here \(Self.quitGrace.components.seconds) s after the quit")
      self.flow.quitDidNotCome()
      self.publishCard()
    }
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

  // MARK: Newer while ready

  /// Every hour while the update waits (`newerInterval`), and at once when `checkNow`.
  private func watchForNewer(checkNow: Bool) {
    newerWatch?.cancel()
    newerWatch = Task { [weak self] in
      var wait = checkNow ? Duration.zero : Self.newerInterval
      while !Task.isCancelled {
        try? await Task.sleep(for: wait)
        wait = Self.newerInterval
        guard !Task.isCancelled, let self else { return }
        if !self.lookingForNewer, await self.replacedByNewer(timeout: .seconds(30)) != nil { return }
      }
    }
  }

  /// The feed's newest release when it's newer than the ready update, after replacing the ready one with it; nil when
  /// it isn't newer, the feed can't be read in time, or the ready update's installer can't be stopped. Then answers
  /// whoever chose Restart or Check for updates meanwhile (`asked`).
  @discardableResult
  private func replacedByNewer(timeout: Duration) async -> AppcastFeed.Release? {
    lookingForNewer = true
    let newer = await readFeedAndReplace(timeout: timeout)
    lookingForNewer = false
    // Nightly updates switched during the read and nothing was replaced: the newly chosen feed is read next, and that
    // read answers whoever chose Restart or Check for updates meanwhile.
    let reread = rereadFeed && newer == nil && readyVersion != nil
    rereadFeed = false
    if reread {
      Task { await replacedByNewer(timeout: .seconds(30)) }
    } else {
      answerAsked(newer)
    }
    return newer
  }

  private func answerAsked(_ newer: AppcastFeed.Release?) {
    guard let asked else { return }
    self.asked = nil
    let effect = flow.readEnded(asked: asked, newer: newer?.version, stillReady: readyVersion != nil)
    // A newer build downloads for someone waiting: its end answers in the card (Update ready, or Couldn't download).
    if newer != nil { userWaiting = true }
    publishCard()
    switch effect {
    case .install: installNow?()
    case .check: checkForUpdates()
    case nil: break
    }
  }

  /// The feed is read as Sparkle would read it (`AppcastFeed.newestRelease`): signed with the app's key, no channels,
  /// and this Mac's phased rollout group unless Restart or Check for updates asked. Then the check that downloads the
  /// newer build is one someone started too, so Sparkle ignores phasing the same way.
  private func readFeedAndReplace(timeout: Duration) async -> AppcastFeed.Release? {
    guard let readyBuild, let feedURL = updater?.feedURL else { return nil }
    let request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                             timeoutInterval: TimeInterval(timeout.components.seconds))
    let info = Bundle.main.infoDictionary
    guard let (data, response) = try? await Self.feedSession.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200,
          // Nightly updates switched during the read: this feed isn't the one Sparkle reads any more.
          updater?.feedURL == feedURL else { return nil }
    // Restart or Check for updates chosen during the read counts too.
    let userInitiated = asked != nil
    guard let newest = AppcastFeed.newestRelease(in: data, publicKey: AppVersion.value("SUPublicEDKey", in: info),
                                                 updateGroup: AppcastFeed.updateGroup(), userInitiated: userInitiated,
                                                 hostBuild: AppVersion.build(info: info)),
          newest.build > readyBuild, self.readyBuild == readyBuild else { return nil }
    // Restart's and Check for updates' replacement keeps the card to show the newer build downloading; the quiet hourly
    // read's takes it away until that one is ready.
    guard await replaceReady(with: newest, keepCard: asked != nil) else { return nil }
    if userInitiated { nextCheckUserInitiated = true }
    return newest
  }

  /// Nightly updates was switched: Sparkle reads the other feed (`feedURLString(for:)`) from its next check. A ready
  /// update is compared with that feed now; otherwise Sparkle checks it in a second (`resetUpdateCycleAfterShortDelay`
  /// checks at once when the feed changed since its last check), or once its session ends.
  private func nightlyChanged() {
    Self.log.notice("nightly updates \(NightlyUpdates.isOn() ? "on" : "off", privacy: .public): \(self.updater?.feedURL?.absoluteString ?? "?", privacy: .public)")
    guard let updater else { return }
    if readyVersion != nil {
      if lookingForNewer { rereadFeed = true } else { Task { await replacedByNewer(timeout: .seconds(30)) } }
    } else if updater.sessionInProgress {
      feedChanged = true
    } else {
      updater.resetUpdateCycleAfterShortDelay()
    }
  }

  private static let feedSession = URLSession(configuration: .ephemeral)

  /// Stops the ready update's installer (quitting then installs nothing) and forgets it; a new check starts once its
  /// session ends (`checkAfterCycle`) and downloads the newer build. The installer's launchd job is removed the way
  /// Sparkle removes a leftover one before it starts an installer (`SUInstallerLauncher`), and its files with it
  /// (`removeInstallerFiles`). An update that needs an administrator (its job in the system domain) is kept.
  private func replaceReady(with newer: AppcastFeed.Release, keepCard: Bool) async -> Bool {
    Self.log.notice("build \(newer.build) (\(newer.version, privacy: .public)) replaces the ready update \(self.readyVersion ?? "", privacy: .public)")
    let bundleID = Bundle.main.bundleIdentifier ?? ""
    // Set first: removing the job ends a session this launch started, with an error, maybe before the removal returns.
    // Reset only if it was this call's: the prepared installer's watch may have set it meanwhile.
    let setHere = !checkAfterCycle
    checkAfterCycle = true
    let failure = await Task.detached { () -> String? in
      if let failure = Self.removeInstallerJob(bundleID: bundleID) { return failure }
      Self.removeInstallerFiles(bundleID: bundleID)
      return nil
    }.value
    if let failure {
      Self.log.notice("the ready update's installer couldn't be stopped (\(failure, privacy: .public)); keeping it")
      if setHere { checkAfterCycle = false }
      return false
    }
    let dismiss = dismissPrepared
    // (`asked` is read again: Restart may have come while the installer was being stopped.)
    if readyVersion != nil { forgetReady(keepCard: keepCard || asked != nil) }
    // An update prepared before this launch has no connection to its installer: its session ends only when dismissed.
    dismiss?()
    return true
  }

  /// A check's cycle ended with no update ready: the card answers (Couldn't download, You're up to date, Couldn't
  /// check), or goes (a download it showed found nothing).
  private func cycleEndedForCard(_ end: ReadyUpdateFlow.CycleEnd) {
    let was = flow.card
    let shows = flow.cycleEnded(end, currentVersion: Self.currentVersion)
    guard flow.card != was else { return }
    Self.log.notice("the card: \(String(describing: self.flow.card), privacy: .public)")
    if shows || readyVersion != nil {
      publishCard()
      // A download someone waited for failed: Couldn't download, in sight like its Update ready would be.
      if userWaiting, case .failed = flow.card { revealCard() }
    } else {
      dropCard()
    }
  }

  /// The stopped installer's folders (`~/Library/Caches/<bundle id>/org.sparkle-project.Sparkle/Installation/<uuid>`: the
  /// archive and the unpacked app). An installer that's told to stop exits without clearing them, and Sparkle deletes
  /// them only once they're 10 days old (`SPULocalCacheDirectory`), so each replaced build would stay on disk that long.
  /// No installer runs now; the next one makes a folder of its own.
  nonisolated static func removeInstallerFiles(bundleID: String) {
    let files = FileManager.default
    guard let caches = files.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
    let installation = caches.appending(path: "\(bundleID)/org.sparkle-project.Sparkle/Installation", directoryHint: .isDirectory)
    for folder in (try? files.contentsOfDirectory(at: installation, includingPropertiesForKeys: nil)) ?? [] {
      try? files.removeItem(at: folder)
    }
  }

  /// Nil once the job is gone, or why it isn't.
  nonisolated static func removeInstallerJob(bundleID: String) -> String? {
    var auth: AuthorizationRef?
    guard AuthorizationCreate(nil, nil, [], &auth) == errAuthorizationSuccess, let auth else { return "no authorization" }
    defer { AuthorizationFree(auth, []) }
    var error: Unmanaged<CFError>?
    if SMJobRemove(kSMDomainUserLaunchd, "\(bundleID)-sparkle-updater" as CFString, auth, true, &error) { return nil }
    return error.map { String(describing: $0.takeRetainedValue()) } ?? "not removed"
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
    let asked = nextCheckUserInitiated  // (cancelRetry clears it)
    cancelRetry()
    if asked {
      Self.log.notice("checking for the newer build, as asked")
      updater?.checkForUpdates()
      return
    }
    Self.log.notice("retrying the update check")
    updater?.checkForUpdatesInBackground()
  }

  private func cancelRetry() {
    retryTask?.cancel()
    retryTask = nil
    nextCheckUserInitiated = false
    if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    wakeObserver = nil
  }
}

extension AppUpdater: SPUUpdaterDelegate {
  /// The beta feed while Nightly updates is on; nil reads Info.plist's `SUFeedURL`. `SPUUpdater.feedURL` asks this too
  /// (`retrieveFeedURL:`), so the app's own feed read follows it.
  func feedURLString(for updater: SPUUpdater) -> String? { NightlyUpdates.feedURL() }

  /// A downloaded update installs on quit. Taking it over (`true`) lets the app offer Restart now; quitting still
  /// installs it.
  func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
               immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
    FlightJournal.shared.note(.updateDownloaded, note: item.displayVersionString)
    ready(item, install: immediateInstallHandler)
    return true
  }

  func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
    pendingItem = item
    if userWaiting { flow.found(item.displayVersionString); publishCard() }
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
      cycleEndedForCard(.failed)
      FlightJournal.shared.note(.updateFailed, note: code.map { "Sparkle \($0)" })
      let delay = retry.failed()
      Self.log.notice("update check failed \(self.retry.failures) time(s); next try in \(delay.components.seconds) s")
      retryLater(after: delay)
    } else {
      let cancelled = [SUError.installationCanceledError, .installationAuthorizeLaterError].contains { code == Int($0.rawValue) }
      cycleEndedForCard(cancelled ? .cancelled : .nothingNew)
      retry.succeeded()
      cancelRetry()
    }
    if feedChanged {
      // Nightly updates changed during this session: check the other feed once Sparkle has closed it.
      feedChanged = false
      if retryTask == nil { retryLater(after: .seconds(5)) }
    }
    if !recovering { userWaiting = false }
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
      dismissPrepared = { reply(.dismiss) }
      ready(appcastItem, prepared: true, install: { reply(.install) })
      watchPreparedInstaller(build: appcastItem.versionString, dismiss: { reply(.dismiss) })
      return
    }
    pendingItem = appcastItem
    if userWaiting { flow.found(appcastItem.displayVersionString); publishCard() }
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
      revealCard()
    } else if let pendingItem {
      userWaiting = true
      flow.found(pendingItem.displayVersionString)
      publishCard()
      revealCard()
    }
  }

  func dismissUpdateInstallation() {}
}
