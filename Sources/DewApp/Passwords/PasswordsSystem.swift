import AppKit
import LocalAuthentication
import Observation
import DewCore
import UniformTypeIdentifiers

/// The built-in password manager ("Dew Keychain") on top of `PasswordsController`: Touch ID / password before fills and
/// in the manager, the suggestions popover next to login fields, "Save password?" prompts, the credentials modal,
/// Preferences › Passwords, and CSV import / export. Active only while Dew is the default password manager (extension
/// password managers bring their own UI).
///
/// Wiring, after `CommandSystem` / `ExtensionsSystem`:
/// ```
/// let passwords = PasswordsSystem(commands: commandSystem, userDataDirectory: userDataDir)
/// passwords.browserForTab = { id in app.findTab(id).flatMap { app.runtime.browser(for: $0) } }
/// passwords.onUserScriptsChanged = { engine.setUserScripts(PageScripts.all + passwords.userScripts) }
/// engine.setUserScripts(PageScripts.all + passwords.userScripts)
/// // TabRuntime delegate: didReceiveScriptMessage → passwords.handleScriptMessage(name:body:origin:isMainFrame:tabID:)
/// // main-frame navigation committed → passwords.tabDidNavigate(id); tab closed → passwords.tabDidClose(id)
/// // over each page view (same frame): passwords.suggestionsOverlay(tabID:)
/// // title bar: key button when passwords.showsKeyButton(tabID:), action passwords.keyButtonAction(tabID:),
/// //   popover passwords.savePopover(tabID:) while passwords.pendingSave(tabID:) != nil (set showsSavePromptInTitleBar)
/// ```
@MainActor
@Observable
final class PasswordsSystem {
  @ObservationIgnored let commands: CommandSystem
  let controller: PasswordsController
  /// Tabs whose key button waits for Apple Passwords' logins for the page.
  @ObservationIgnored private var keyButtonLoads: Set<UUID> = []
  /// Apple Passwords, part of Dew Keychain's list once the person connects it (`usesApplePasswords`, `merged`).
  let applePasswords: ApplePasswordsStore
  /// The controller's store: Dew Keychain, with Apple Passwords in it while connected.
  @ObservationIgnored let merged: MergedPasswordStore
  /// This Mac is paired with Apple's helper (`applePasswords.state` isn't `.notConnected`), for Settings to follow.
  private(set) var applePasswordsPaired = false
  /// `usesApplePasswords`, for `MergedPasswordStore` to read off the main actor.
  private let choice: LockedFlag
  /// Addresses (`AutofillSystem`): the same gating, engine hooks and account scope. Set by the app after init.
  var autofill: AutofillSystem?
  @ObservationIgnored var authenticator: any PasswordsAuthenticating
  /// Dew Keychain's one unlock (sleep or a locked screen ends it). Settings › Passwords & AutoFill's passwords and cards
  /// lists share it, for 5 idle minutes in them. Where it's shared with fills and copies (`sharesUnlock`), it lasts the
  /// chosen `PasswordsUnlockLimit`, idle time on the whole Mac counting (`applyUnlockChoice`). Export and Dew Agent's
  /// sign-ins never use it.
  @ObservationIgnored let managerUnlock = ManagerUnlock()
  /// Settings › Passwords & AutoFill "Ask for your Mac password", read at each use (the app sets it: its preference).
  @ObservationIgnored var unlockChoice: () -> PasswordsUnlockLimit = { .default }
  /// `managerUnlock.isUnlocked`, observable: an open list shows its lock again when it expires.
  private(set) var managerUnlocked = false
  @ObservationIgnored private let settingsURL: URL
  /// `passwords.json`: imported or not, and what Dew Agent may do with each login.
  private(set) var settings: PasswordsSettings
  /// `dew-agent-sign-ins.json`: Dew Agent's latest sign-ins with each login ("Used by Dew Agent").
  private(set) var dewAgentLog: DewAgentSignInLog
  @ObservationIgnored private let dewAgentLogURL: URL
  /// Dew's own passkeys (`PasswordsSystem+Passkeys.swift`), in the same Keychain, group and sync as the logins.
  @ObservationIgnored let passkeyStore: any PasskeyStore
  @ObservationIgnored private(set) var passkeyService: PasskeyService!
  /// Bumped when passkeys are saved or deleted, the account changes or Settings › Passwords unlocks (it reloads).
  var passkeysRevision = 0
  /// `allPasskeys()`'s last Keychain read, for `passkeysRevision` (views read it on every update).
  @ObservationIgnored var passkeysRead: (revision: Int, passkeys: [Passkey])?
  /// The passkey whose card Settings › Passwords shows (the list and its card read it), by credential id.
  var selectedPasskeyID: Data?
  /// The engine answers sites' WebAuthn with Dew's store (Chromium patch 0051): Dew Agent may sign in with passkeys.
  @ObservationIgnored var passkeyStoreActive = false
  /// Dew's passkey cards that stayed up after Save / Continue to ask for Touch ID themselves (`PasskeyCardHandOffs`).
  @ObservationIgnored let passkeyCards = PasskeyCardHandOffs()

  // MARK: App hooks

  /// The engine browser of a tab (fills and list state are evaluated in its main frame).
  @ObservationIgnored var browserForTab: (UUID) -> (any BrowserHandle)? = { _ in nil }
  /// Shows a fill's Touch ID ask as Dew's card over the tab's page (`FillAsk`); false when no page Dew shows has the tab
  /// (a pop-up's own page): macOS's prompt asks instead.
  @ObservationIgnored var presentFillAsk: (FillAsk, UUID) -> Bool = { _, _ in false }
  /// The focused page of the main window (the side pane's when it has the keys): where a copy's card asks.
  @ObservationIgnored var focusedPage: () -> UUID? = { nil }
  /// Dew fills the tab's page (a login, a one-time code, an address or a card), told just before the write: the page then
  /// holds what the person would lose, as if typed (`TabRuntime.notePageFilled`). Its script's own input events aren't
  /// trusted, so they don't say so.
  @ObservationIgnored var onPageFilled: (UUID) -> Void = { _ in }
  /// Main-frame URL of a tab (default: the command context's tab URL).
  @ObservationIgnored var urlForTab: ((UUID) -> URL?)?
  /// The page scripts changed (default password manager switched): re-register `userScripts`.
  @ObservationIgnored var onUserScriptsChanged: () -> Void = {}
  /// The shell shows `savePopover(tabID:)` from the title-bar key button; otherwise prompts use the `.savePassword`
  /// modal.
  @ObservationIgnored var showsSavePromptInTitleBar = false
  /// When the person last typed, and when a save prompt last came up by itself (system uptime).
  @ObservationIgnored private var lastTypedAt: TimeInterval = 0
  @ObservationIgnored private var promptCameUpAt: TimeInterval = 0
  /// Per page, its prompt waiting for a pause in typing.
  @ObservationIgnored private var promptsAfterTyping: [UUID: Task<Void, Never>] = [:]
  /// The key button is asking: its prompt doesn't come up by itself.
  @ObservationIgnored private var keyButtonAsks = false
  /// The pop-ups a page opened (a site's "Sign in" window), each a page of its own here, by its page id
  /// (`PasswordsSystem+Popups.swift`).
  @ObservationIgnored var popupPages: [UUID: PopupPage] = [:]
  /// The page (tab) whose browser `browser` is, if any: a pop-up's once it became a page.
  @ObservationIgnored var pageOfBrowser: (any BrowserHandle) -> UUID? = { _ in nil }
  /// The pop-up page "More Passwords…" was picked in: the credentials modal's `.fillPopup` fills it.
  @ObservationIgnored var credentialsFillPage: UUID?

  var env: CommandEnvironment { commands.env }
  var context: any CommandContext { commands.env.context }

  /// E2E runs (`--e2e…`), `--passwords-test-store` and copies with another bundle id: an in-memory store (the real
  /// Keychain is never touched). With the released app's id, `--passwords-test-store` counts only in a test run
  /// (`LaunchOptions.honorsTestRunSwitches`). Only automated runs (`--e2e…`, `--ui-…`) skip Touch ID (`AllowingAuthenticator`): a copy
  /// with another bundle id (a try copy) asks as a release build does, as its passkeys do.
  static var usesTestStore: Bool {
    !LaunchOptions.isProductionIdentity
      || TestLaunch.isE2E() || LaunchOptions.atLaunch.passwordsTestStore
  }

  /// `account`: whose saved passwords these are (each account's own; nil where the Mac's data isn't divided by account).
  init(commands: CommandSystem, store: any PasswordStore? = nil, passkeyStore: (any PasskeyStore)? = nil,
       authenticator: any PasswordsAuthenticating = TestLaunch.isAutomated() ? AllowingAuthenticator() : LocalAuthenticator(),
       userDataDirectory: URL, account: PasswordAccountScope? = nil) {
    self.commands = commands
    self.authenticator = authenticator
    self.settingsURL = userDataDirectory.appendingPathComponent("passwords.json")
    let settings = PasswordsSettings.load(settingsURL)
    self.settings = settings
    self.dewAgentLogURL = userDataDirectory.appendingPathComponent("dew-agent-sign-ins.json")
    self.dewAgentLog = DewAgentSignInLog.load(dewAgentLogURL)
    // Always iCloud-synchronizable; only the data-protection Keychain syncs (the login keychain keeps them on this Mac).
    // Dew's own passkeys use the same configuration.
    let keychain = KeychainPasswordStore.Configuration(accessGroup: SystemKeychain().accessGroup(DewKeychainGroup.shared),
                                                       synchronizable: { true }, account: account)
    let store = store ?? (Self.usesTestStore ? InMemoryPasswordStore() : KeychainPasswordStore(configuration: keychain))
    // The keeper goes with Apple's helper, which every build uses (a dev identity's and a test-store copy's too): only
    // E2E runs keep none.
    let applePasswords = ApplePasswordsStore(keeping: Self.keepsNoPairings ? nil : Self.keeperProcess)
    self.applePasswords = applePasswords
    self.passkeyStore = passkeyStore ?? (Self.usesTestStore ? InMemoryPasskeyStore() : KeychainPasskeyStore(configuration: keychain))
    let choice = LockedFlag()
    choice.value = settings.applePasswords
    self.choice = choice
    let links = ApplePasswordsLinks(.init(copied: settings.applePasswordsCopies, deleted: settings.deletedInPasswords,
                                          keptInDewOnly: settings.keptInDewOnly))
    let merged = MergedPasswordStore(keychain: store, apple: applePasswords, links: links, usesApple: { choice.value })
    self.merged = merged
    // Suggested passwords are kept in Dew Keychain itself, on this Mac, Apple Passwords connected or not.
    self.controller = PasswordsController(store: merged, kept: store as? any KeptPasswordStore, importedPasswords: settings.importedPasswords)
    commands.passwords = self
    links.onChange = { [weak self] kept in
      Task { @MainActor in self?.linksChanged(kept) }
    }
    applePasswordsPaired = applePasswords.state != .notConnected
    applePasswords.onStateChange = { [weak self] state in
      Task { @MainActor in
        self?.applePasswordsPaired = state != .notConnected
        // Apple Passwords' logins go with the pairing, so the list is read again (fills would find nothing otherwise).
        self?.controller.storeDidChange()
      }
    }
    controller.isActive = dewFills
    // A pairing a keeper kept from Dew's last run: no code this launch.
    if usesApplePasswords { Task { await applePasswords.attachToKeeper() } }
    controller.onConnectNeeded = { [weak self] _ in await self?.askToConnectAtField() ?? false }
    controller.sourceAsksToFill = { [weak merged] in merged?.sourceAsksToFill($0) ?? false }
    controller.runScript = { [weak self] tabID, script in
      guard let browser = self?.browserForTab(tabID) else { return }
      Task { @MainActor in _ = try? await browser.evaluateJavaScript(script) }
    }
    controller.evaluate = { [weak self] tabID, script in
      guard let browser = self?.browserForTab(tabID) else { return nil }
      return try? await browser.evaluateJavaScript(script)
    }
    controller.deliverToFrame = { [weak self] tabID, payload in
      guard let browser = self?.browserForTab(tabID) else { return }
      browser.dispatchPasswordPayloadFireAndForgetJSON(PasswordsPageScript.dispatchJSON(payload), token: payload.token,
                                                       frameOrigin: payload.targetOrigin, pageOrigin: payload.pageOrigin ?? "")
    }
    controller.evaluateInFrame = { [weak self] tabID, payload in
      guard let browser = self?.browserForTab(tabID) else { return PasswordsPageScript.notDispatchedJSON }
      return await browser.dispatchPasswordPayloadJSON(PasswordsPageScript.dispatchJSON(payload), token: payload.token,
                                                       frameOrigin: payload.targetOrigin, pageOrigin: payload.pageOrigin ?? "")
    }
    controller.probeAgentStream = { [weak self] tabID in
      guard let browser = self?.browserForTab(tabID) else { return nil }
      return await browser.probePasswordStream()
    }
    controller.mainFrameURL = { [weak self] tabID in
      guard let self else { return nil }
      // A pop-up's own document, never its opener's: its logins are checked against the site it shows.
      if let popup = self.popupPages[tabID] { return popup.popup.flatMap { $0.state.documentURL ?? $0.state.url } }
      return self.urlForTab?(tabID) ?? self.context.tab(tabID)?.url
    }
    controller.onRowAction = { [weak self] tabID, action in self?.perform(action, tabID: tabID) }
    // A touch on the list's highlighted row: its proof is the yes, so the fill asks nothing more.
    controller.onTouchedRowAction = { [weak self] tabID, action, proof in self?.perform(action, tabID: tabID, proof: proof) }
    controller.offersUnsureLogins = true
    controller.onPendingSave = { [weak self] tabID, pending in self?.pendingSaveDidChange(tabID, pending) }
    controller.onWithdrawSave = { [weak self] _, pending in
      guard let modals = self?.env.modals, case let .savePassword(host, username, _, _)? = modals.modal,
            host == pending.host, username == pending.username else { return }
      modals.dismiss()
    }
    controller.onSavedThroughPanel = { Analytics.capture(.passwordSaved) }
    controller.onSavedStrongPassword = { [weak self] _ in
      Analytics.capture(.passwordSaved)
      self?.context.showToast(ToastRequest(title: "Password saved", icon: "key.fill", sentiment: .positive))
    }
    passkeyService = makePasskeyService()
    observeDefaultPasswordManager()
    managerUnlock.onChange = { [weak self] unlocked in self?.managerUnlocked = unlocked }
    managerUnlock.observeSystemLocks(workspace: NSWorkspace.shared.notificationCenter,
                                     distributed: DistributedNotificationCenter.default())
  }

  // MARK: Default password manager

  var isBuiltInDefault: Bool {
    guard let extensions = commands.extensions else { return true }
    return extensions.currentPasswordManager == ExtensionDefaults.builtIn
  }

  /// Dew Keychain's list is Settings' to show: not while another password manager's extension fills logins
  /// (`ExtensionDefaultsProviding.passwordManagerIsExtension`). With no password manager it still shows.
  var showsDewKeychainList: Bool { !(commands.extensions?.passwordManagerIsExtension ?? false) }

  /// An E2E run: no keeper outlives it. `--passwords-test-store` doesn't count: it keeps Dew's own logins in memory, while
  /// Apple Passwords stays the real Passwords app.
  private static var keepsNoPairings: Bool { TestLaunch.isE2E() }

  /// Where Apple Passwords' pairing is kept past Dew's quit ("Stay connected"): a keeper, `Dew Passwords` in Dew's
  /// bundle, listening in the person's temporary folder. None in a build without it: Dew keeps the helper itself.
  private static var keeperProcess: ApplePasswordsKeeperProcess? {
    let executable = ApplePasswordsKeeperProcess.executable(inApp: Bundle.main.bundleURL)
    guard FileManager.default.isExecutableFile(atPath: executable.path), let id = Bundle.main.bundleIdentifier else { return nil }
    return ApplePasswordsKeeperProcess(executable: executable, socketPath: ApplePasswordsKeeperProcess.socketPath(bundleID: id))
  }

  /// The person connected Apple Passwords and hasn't disconnected it: its logins are part of Dew Keychain's list
  /// (`merged`).
  var usesApplePasswords: Bool { settings.applePasswords }

  /// Connected and paired now: its logins come.
  var applePasswordsConnected: Bool { usesApplePasswords && applePasswordsPaired }

  /// Settings › Passwords and setup show Apple Passwords' row: where this Mac's Passwords helper starts for Dew, or once
  /// connected.
  var offersApplePasswords: Bool { usesApplePasswords || Self.applePasswordsOffered() }

  /// Whether this Mac's Passwords helper starts for Dew, read once a run (E2E sets another).
  static var applePasswordsOffered: () -> Bool = { applePasswordsRoute == .accepts }
  private static let applePasswordsRoute = ApplePasswordsHelperRoute.current(bundleID: Bundle.main.bundleIdentifier ?? "")

  /// Apple's helper asks for Touch ID itself before it hands `credential`'s password over, where Touch ID can answer and
  /// its Touch ID autofill is on (it says so with the site's logins): Dew asks nothing of its own for a fill or a copy
  /// (no touch in the list, no card, no sheet), so the person answers once. Where it won't ask, Dew asks as for its own
  /// logins.
  func applePasswordsAsksToFill(_ credential: SavedCredential) -> Bool { merged.sourceAsksToFill(credential) }

  /// One only the Passwords app has (Settings' list is Dew Keychain's).
  func isOnlyInPasswords(_ credential: SavedCredential) -> Bool { !merged.agentMayUse(credential) && !merged.isDeletedInPasswords(credential) }

  /// Dew Keychain's copy of a login the Passwords app no longer has ("Deleted in Apple Passwords").
  func isDeletedInPasswords(_ credential: SavedCredential) -> Bool { merged.isDeletedInPasswords(credential) }

  private func setUsesApplePasswords(_ on: Bool) {
    guard settings.applePasswords != on else { return }
    settings.applePasswords = on
    settings.save(to: settingsURL)
    choice.value = on
    controller.storeDidChange()
    commands.extensions?.iCloudPasswordsMayAsk()
  }

  private func linksChanged(_ kept: ApplePasswordsLinks.Kept) {
    guard settings.applePasswordsCopies != kept.copied || settings.deletedInPasswords != kept.deleted
            || settings.keptInDewOnly != kept.keptInDewOnly else { return }
    settings.applePasswordsCopies = kept.copied
    settings.deletedInPasswords = kept.deleted
    settings.keptInDewOnly = kept.keptInDewOnly
    settings.save(to: settingsURL)
  }

  /// Connecting Apple Passwords while its dialog shows (`connectApplePasswords`).
  @ObservationIgnored private(set) var connecting: ApplePasswordsConnect?
  @ObservationIgnored private var connected: (() -> Void)?
  @ObservationIgnored private var connectCanceled: (() -> Void)?
  /// A login field asked to connect Apple Passwords this launch (`askToConnectAtField`): once only.
  @ObservationIgnored var askedToConnectAtField = false
  @ObservationIgnored private var connectSheet: UUID?

  /// Connecting Apple Passwords, or using it with no pairing yet this launch: Dew asks for the code macOS shows, and once
  /// the code checks out its logins join Dew Keychain's list (`usesApplePasswords`), then `then` runs. Cancel changes
  /// nothing (`canceled`). Paired already, at once.
  func connectApplePasswords(then: @escaping () -> Void, canceled: @escaping () -> Void = {}) {
    let then = { [weak self] in
      self?.setUsesApplePasswords(true)
      then()
    }
    guard applePasswords.state == .notConnected else { return then() }
    // A keeper may hold a pairing still (Dew's last run kept it, and the launch's own look hasn't come back yet).
    if applePasswords.keepsPairings {
      Task { @MainActor [weak self] in
        guard let self else { return }
        if await self.applePasswords.attachToKeeper() || self.applePasswords.state != .notConnected { return then() }
        self.askForCode(then: then, canceled: canceled)
      }
      return
    }
    askForCode(then: then, canceled: canceled)
  }

  private func askForCode(then: @escaping () -> Void, canceled: @escaping () -> Void) {
    // One connect at a time: one still open ends as canceled, so whoever waits on it goes on.
    let replaced = connectCanceled
    connected = nil
    connectCanceled = nil
    replaced?()
    let connect = ApplePasswordsConnect(store: applePasswords)
    connecting = connect
    connected = then
    connectCanceled = canceled
    followConnect(connect)
    connect.start()
    // Over Settings, its own sheet (Settings stays on its tab); elsewhere (setup, the chooser) a dialog.
    if let sheets = PreferencesView.sheets(for: env), let app = env.context as? AppState {
      let sheet = SettingsSheet(id: "connectApplePasswords", kind: .card(ApplePasswordsConnectCard.card(app: app, system: self),
                                                                       holdsOpen: { false }),
                                onClose: { [weak connect] in connect?.cancel() })
      connectSheet = sheet.token
      sheets.present(sheet: sheet)
    } else {
      env.modals.present(.connectApplePasswords, keyboardShortcut: false)
    }
  }

  /// Closes the connect dialog, wherever it shows.
  private func closeConnect() {
    if let token = connectSheet, let sheets = PreferencesView.sheets(for: env), sheets.shownSheet?.token == token {
      sheets.closeSheet()
    }
    connectSheet = nil
    if env.modals.modal == .connectApplePasswords { env.modals.dismiss() }
  }

  private func followConnect(_ connect: ApplePasswordsConnect) {
    withObservationTracking { _ = connect.step } onChange: { [weak self, weak connect] in
      Task { @MainActor [weak self] in
        guard let self, let connect, connect === self.connecting else { return }
        switch connect.step {
        case .connected:
          let then = self.connected
          self.connecting = nil
          self.connected = nil
          self.connectCanceled = nil
          self.closeConnect()
          then?()
        case .cancelled:
          let canceled = self.connectCanceled
          self.connecting = nil
          self.connected = nil
          self.connectCanceled = nil
          self.closeConnect()
          canceled?()
        default:
          self.followConnect(connect)
        }
      }
    }
  }

  /// A person's click on a login field with Apple Passwords connected but not paired this launch (the helper keeps a pairing
  /// only while it runs, and no keeper held it): the connect dialog, the first time this launch. True once paired; after
  /// Cancel the key button and Settings still connect, and fields don't ask again until Dew opens next.
  func askToConnectAtField() async -> Bool {
    guard usesApplePasswords, !askedToConnectAtField, connecting == nil else { return false }
    askedToConnectAtField = true
    return await withCheckedContinuation { done in
      connectApplePasswords(then: { done.resume(returning: true) }, canceled: { done.resume(returning: false) })
    }
  }

  /// The dialog's Cancel (Esc and a click outside end it as its view goes: `ApplePasswordsConnectCard.CodeEntry`).
  func cancelConnectingApplePasswords() { connecting?.cancel() }

  /// Settings' Disconnect: the pairing goes, and Dew Keychain's list is its own logins again (copies stay).
  func disconnectApplePasswords() {
    // Before the re-check that disconnecting runs: no connect card for someone who just chose to stop.
    if usesApplePasswords { ICloudPasswords.disconnectAnswers.forEach { commands.extensions?.model.notePasswordAppCardDismissed($0) } }
    setUsesApplePasswords(false)
    // The helper quits, and the pairing (a keeper's included) goes with it, as before Apple Passwords joined Dew Keychain.
    applePasswords.quitHelper()
    Task { await applePasswords.disconnect() }
  }

  /// Dew fills logins itself: Dew Keychain is the password manager (Apple Passwords' logins with it, when connected).
  var dewFills: Bool { isBuiltInDefault }

  /// The login-form script while Dew is the default password manager, and the address and card one whatever it is: an
  /// extension password manager takes the logins, cards and addresses stay Dew's. The address script leaves any form
  /// with a login field alone (`AutofillPageScript`), so it never competes with the extension for a sign-in.
  var userScripts: [UserScript] {
    (dewFills ? [Self.loginScript] : []) + (autofill != nil ? [AutofillPageScript.userScript] : [])
  }

  /// The login-form script where Dew fills: new-password boxes get "Use a strong password" too.
  static let loginScript = PasswordsPageScript.userScript(suggestsPasswords: true)

  private func observeDefaultPasswordManager() {
    withObservationTracking {
      _ = commands.extensions?.currentPasswordManager
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        let active = self.dewFills
        if active != self.controller.isActive {
          self.controller.isActive = active
          if !active {
            for tabID in self.controller.suggestions.keys { self.controller.hide(tabID: tabID) }
            self.applyUnlockChoice()  // a shared unlock ends: Dew Keychain back later asks again
          }
          self.onUserScriptsChanged()
        }
        self.observeDefaultPasswordManager()
      }
    }
  }

  // MARK: Engine events

  /// Forward `BrowserHandleDelegate.didReceiveScriptMessage`. Returns false for other scripts' messages.
  @discardableResult
  func handleScriptMessage(name: String, body: String, origin: URL?, isMainFrame: Bool, tabID: UUID) -> Bool {
    if let autofill, autofill.handleScriptMessage(name: name, body: body, origin: origin, isMainFrame: isMainFrame, tabID: tabID) { return true }
    guard name == PasswordsPageScript.messageName else { return false }
    controller.isActive = dewFills
    let handled = controller.handle(name: name, body: body, origin: origin, isMainFrame: isMainFrame, tabID: tabID)
    // An email field can be both a login's and an address form's: the logins' list goes first.
    if controller.suggestions[tabID]?.visible == true { autofill?.controller.hide(tabID: tabID) }
    return handled
  }

  /// `url`: the new document's (nil: the page's as `mainFrameURL` reads it). `byPerson`: `TabRuntime.takePersonMove`.
  func tabDidNavigate(_ tabID: UUID, url: URL? = nil, byPerson: Bool = false) {
    let document = url ?? browserForTab(tabID)?.state.documentURL
    controller.tabDidNavigate(tabID, byPerson: byPerson, failed: document?.scheme?.lowercased() == "chrome-error")
    // A server's sign-in answered on this page: the server let it through ("Save password?").
    controller.httpAuthPageLoaded(tabID: tabID, url: url)
    // Still watched for Dew Agent (the same site's next page, a two-step sign-in's): the login script goes on it again.
    if !dewFills, controller.agentTabs.contains(tabID), let browser = browserForTab(tabID) {
      Task { @MainActor in await browser.installPasswordScript(PasswordsPageScript.userScript) }
    }
    autofill?.controller.tabDidNavigate(tabID)
  }

  /// The page's browser went away (marked done, its workspace deleted or archived, freed): its pending saves go,
  /// and so does a save prompt showing for it, which would otherwise stay over the next page.
  /// `switchesEngine`: another engine loads the page again, and its logins to save stay.
  func tabDidClose(_ tabID: UUID, switchesEngine: Bool = false) {
    let promptGoes: Bool
    switch env.modals.modal {
    case .savePassword where switchesEngine: promptGoes = false
    case let .savePassword(host, username, _, _): promptGoes = controller.isPromptOrphaned(byClosing: tabID, host: host, username: username)
    case .saveCardDetails(let id), .saveAddress(let id): promptGoes = id == tabID
    default: promptGoes = false
    }
    if switchesEngine { controller.tabDidSwitchEngine(tabID) } else { controller.tabDidClose(tabID) }
    autofill?.tabDidClose(tabID)
    if promptGoes { env.modals.dismiss() }
  }

  // MARK: Title bar

  /// The key button shows when login fields are found, or there's a login to save.
  func showsKeyButton(tabID: UUID) -> Bool {
    controller.isActive && (controller.tabsWithLoginFields.contains(tabID) || offersSave(tabID: tabID))
  }

  /// The key button offers to save a login: a prompt left unanswered, or one that may not have been sent.
  func offersSave(tabID: UUID) -> Bool { controller.pendingSaves[tabID] != nil || controller.hasUnsureLogin(tabID: tabID) }

  func pendingSave(tabID: UUID) -> PasswordsController.PendingSave? { controller.pendingSaves[tabID] }

  /// Key button: the save prompt when there's a login to save, else the logins for the page (credentials modal), else
  /// Preferences › Passwords.
  func keyButtonAction(tabID: UUID) {
    if let pending = controller.pendingSaves[tabID], !showsSavePromptInTitleBar {
      presentSaveModal(pending, for: tabID)
      return
    }
    keyButtonAsks = true
    let offered = controller.offerUnsureLogin(tabID: tabID)
    keyButtonAsks = false
    if offered {
      // Nothing pending: the password app's own panel asks.
      if let pending = controller.pendingSaves[tabID], !showsSavePromptInTitleBar, env.modals.modal == nil { presentSaveModal(pending, for: tabID) }
      return
    }
    // Apple Passwords answers by site: its logins for this one are asked for first, then the same choice is made.
    if controller.store.answersBySite, let host = SiteMatching.host(of: controller.mainFrameURL(tabID)),
       controller.credentials(forPageHost: host).isEmpty, !keyButtonLoads.contains(tabID) {
      keyButtonLoads.insert(tabID)
      Task { @MainActor [weak self] in
        guard let self else { return }
        if await self.controller.store.loadLogins(forHost: host) { self.controller.storeDidChange() }
        self.keyButtonAction(tabID: tabID)
        self.keyButtonLoads.remove(tabID)
      }
      return
    }
    if let host = SiteMatching.host(of: controller.mainFrameURL(tabID)), !controller.credentials(forPageHost: host).isEmpty {
      env.modals.present(.viewCredentials(host: host, username: nil, action: fillAction(for: tabID)), keyboardShortcut: false)
    } else {
      // Passwords, whichever section (Addresses, Cards) was open last.
      env.autofillSection = .passwords
      env.modals.present(.accountPreferences(.passwordManager), keyboardShortcut: false)
    }
  }

  private func fillAction(for tabID: UUID) -> CredentialsAction {
    if popupPages[tabID] != nil { return .fillPopup }  // the pop-up's own page, never the one under it
    return context.secondaryTabID == tabID ? .fillSecondary : .fillPrimary
  }

  // MARK: Rows / fills

  private func perform(_ action: PasswordsController.RowAction, tabID: UUID, proof: TouchProof? = nil) {
    switch action {
    // A pick in the list: a touch on its row already said yes (`proof`); ⏎ or a click asks in Dew's card.
    case .fill(let credential):
      fill(credential, tabID: tabID, proof: proof, inCard: proof == nil)
    case .fillCode(let credential):
      fill(credential, tabID: tabID, code: true, proof: proof, inCard: proof == nil)
    case let .moreCredentials(_, typed):
      credentialsFillPage = popupPages[tabID] != nil ? tabID : nil
      env.modals.present(.viewCredentials(host: "", username: typed.isEmpty ? nil : typed, action: fillAction(for: tabID)), keyboardShortcut: false)
    case .importPasswords:
      Task { @MainActor [weak self] in
        guard let self else { return }
        await SigmaOSPasswordImportFlow.presentImportSheet(env: self.env)
      }
    case .usePasskey(let passkey):
      usePasskey(passkey, tabID: tabID, proof: proof)
    case .passkeyFromAnotherDevice:
      _ = browserForTab(tabID)?.usePasskeyFromAnotherDevice()
    case .useStrongPassword(let password):
      fillStrongPassword(password, tabID: tabID)
    case .fillKept(let kept):
      fill(kept.credential, tabID: tabID, kept: kept, proof: proof, inCard: proof == nil)
    }
  }

  /// Authenticates, then fills: the login, or (`code`, a pick on a one-time-code field's list) its
  /// current code. Captures the exact page origin, frame origin, and stream token before authentication so a replacement
  /// frame promoted during Touch ID cannot receive the fill. `proof`: a touch on this row in the list already verified
  /// the person (once: a used proof asks as usual). `inCard`: a pick in the list under a field or in Search credentials,
  /// which asks for Touch ID in Dew's card over the page where Touch ID can answer in Dew's view, else with macOS's prompt.
  /// `kept`: that kept password (`KeptPassword`) in place of the saved login's.
  func fill(_ credential: SavedCredential, tabID: UUID, code: Bool = false, kept: KeptPassword? = nil, proof: TouchProof? = nil, inCard: Bool = false) {
    guard let target = controller.passwordFillTarget(tabID: tabID, code: code) else {
      context.showToast(ToastRequest(title: "No login form found", subtitle: "Click in the page's username or password field, then try again.",
                                     icon: "key.fill", sentiment: .negative))
      return
    }
    Task { @MainActor in
      // Named by where the login comes from: macOS shows it as "Dew is trying to …".
      let source = kept == nil && merged.fillsFromApple(credential) ? "Apple Passwords" : "keychain"
      let reason = code ? "fill your one-time code on \(credential.prettyHost)" : "fill your credentials from \(source) on \(credential.prettyHost)"
      // A touch on this row in the list was the yes, or Apple's helper asks for itself; else ask, in Dew's card where it
      // can.
      var allowed = proof?.take() == true || (kept == nil && applePasswordsAsksToFill(credential))
      if !allowed, inCard, let asked = await askInCard(code ? .code(credential, reason: reason) : .login(credential, reason: reason),
                                                       tabID: tabID) {
        guard asked else { return }
        allowed = true
      }
      if !allowed { allowed = await authenticateFillOrCopy(reason: reason) }
      guard allowed else { return }
      // Before the write: a fill that stops partway has still written to the page.
      onPageFilled(tabID)
      do {
        if code {
          try await controller.fillCodeAndConfirm(tabID: tabID, credential: credential, target: target)
        } else if let kept {
          try await controller.fillKeptAndConfirm(tabID: tabID, kept: kept, target: target)
        } else {
          try await controller.fillAndConfirm(tabID: tabID, credential: credential, target: target)
        }
        // That a password was filled, never where (docs/analytics.md); a code isn't counted as one.
        if !code { Analytics.capture(.passwordFilled) }
      } catch PasswordsController.FillError.noLoginField {
        context.showToast(ToastRequest(title: "No login form found", subtitle: "Click in the page's username or password field, then try again.",
                                       icon: "key.fill", sentiment: .negative))
      } catch PasswordsController.FillError.missingCode {
        context.showToast(ToastRequest(title: "No one-time code saved", subtitle: credential.prettyHostWithLabel, icon: "key.fill", sentiment: .negative))
      } catch PasswordsController.FillError.notSameSite {
        context.showToast(ToastRequest(title: "This login is for another website", subtitle: credential.prettyHost, icon: "key.fill", sentiment: .negative))
      } catch {
        context.showToast(ToastRequest(title: "Password not found", icon: "key.fill", sentiment: .negative))
      }
    }
  }

  /// "Use a strong password": kept, then filled, with nothing to ask (`PasswordsController.fillStrongPassword`).
  private func fillStrongPassword(_ password: String, tabID: UUID) {
    onPageFilled(tabID)
    Task { @MainActor in
      do {
        try await controller.fillStrongPassword(tabID: tabID, password: password)
      } catch PasswordsController.FillError.notKept {
        context.showToast(ToastRequest(title: "Couldn't save the password", subtitle: "It wasn't filled in. Click in the box, then try again.",
                                       icon: "key.fill", sentiment: .negative))
      } catch {
        context.showToast(ToastRequest(title: "Couldn't fill the password", subtitle: "Click in the box, then try again.",
                                       icon: "key.fill", sentiment: .negative))
      }
    }
  }

  /// Opens the saved passwords or cards list: at once while the shared unlock is live, else after Touch ID / the
  /// Mac's password in the system's sheet (`reason` names the list that asked). No toast on a cancel: the list shows
  /// its lock and Unlock.
  func unlockManager(reason: String) async -> Bool {
    applyUnlockChoice()
    return await managerUnlock.unlock { [weak self] in await self?.authenticator.authenticate(reason: reason) ?? false }
  }

  /// A list opens unlocked: the unlock as it applies now (Touch ID back or a new choice locks a shared one) is live.
  func managerOpensUnlocked() -> Bool {
    applyUnlockChoice()
    return managerUnlock.isLive
  }

  /// Activity in an open list (a click, key or scroll): the idle limit counts from now. Under a shared unlock, the unlock
  /// as it applies now first, at most once a second (Touch ID's check costs a few ms and scrolls come 60 or more a
  /// second), so a list open under it locks once Touch ID can answer. The lists' own 5 minutes need no check.
  func managerActivity() {
    if managerUnlock.countsMacIdle, Date().timeIntervalSince(lastUnlockCheck) >= 1 {
      lastUnlockCheck = Date()
      applyUnlockChoice()
    }
    managerUnlock.touch()
  }
  @ObservationIgnored private var lastUnlockCheck = Date.distantPast

  /// The lists' lock recognized a finger in its own Touch ID glyph (`EmbeddedTouchID`): opens them as a sheet's yes does.
  func managerUnlockedByTouchID() async {
    applyUnlockChoice()
    _ = await managerUnlock.unlock { true }
  }

  /// A failure's toast has no "Retry" (the prompt can simply be triggered again).
  func authenticate(reason: String) async -> Bool {
    if await authenticator.authenticate(reason: reason) { return true }
    showAuthenticationCanceled()
    return false
  }

  /// Settings offers "Ask for your Mac password": Dew Keychain is the password manager and Touch ID can't answer on this
  /// Mac now (no sensor, a closed lid, no finger enrolled).
  var offersUnlockChoice: Bool { isBuiltInDefault && !authenticator.canUseEmbeddedTouchID }

  /// Fills and copies share the lists' unlock: it's offered, and the choice isn't Every time.
  var sharesUnlock: Bool { offersUnlockChoice && unlockChoice() != .everyTime }

  /// The unlock's length for what holds now: the choice, idle on the whole Mac counting, where it's shared; else the
  /// lists' 5 idle minutes. A change (a new choice, Touch ID back, another password manager) locks it.
  func applyUnlockChoice() {
    if sharesUnlock {
      managerUnlock.set(limit: unlockChoice().limit, countsMacIdle: true)
    } else {
      managerUnlock.set(limit: ManagerUnlock.idleLimit, countsMacIdle: false)
    }
  }

  /// Before a fill on a page (a login, a one-time code, a card) or a copy of a password or card number (which leaves the
  /// clipboard 90 seconds later, `SecretClipboardClear`): `authenticate(reason:)`, or where the unlock is shared, the
  /// unlock: at once while it's live (the lists' or a fill's yes), else the system's sheet, whose yes opens the lists
  /// too. Touch ID back (the lid opened) ends it: a touch is asked for each time.
  func authenticateFillOrCopy(reason: String) async -> Bool {
    applyUnlockChoice()
    guard sharesUnlock else { return await authenticate(reason: reason) }
    if await managerUnlock.unlock(authenticate: { [weak self] in await self?.authenticator.authenticate(reason: reason) ?? false }) {
      return true
    }
    showAuthenticationCanceled()
    return false
  }

  /// A fill picked in a list asks for Touch ID in Dew's card over its page (`FillAsk`): the touch, or macOS's prompt
  /// from its Use Password, answers. nil where it can't ask there (Touch ID can't answer in Dew's view, or no page Dew
  /// shows has the tab): the caller asks with macOS's prompt, as before.
  func askInCard(_ ask: FillAsk, tabID: UUID) async -> Bool? {
    guard authenticator.canUseEmbeddedTouchID, presentFillAsk(ask, tabID) else { return nil }
    return await ask.answer()
  }

  /// A copy of a password or card number from its list: Dew's card over the key window's page (the list has closed): a
  /// mini-window's, else the focused pane's, the one that takes the keys. Else `authenticateFillOrCopy`. No toast for a
  /// no in the card: the person said it.
  func authenticateCopy(_ ask: FillAsk) async -> Bool {
    if let tabID = context.miniWindowTabID ?? focusedPage() ?? context.primaryTabID, let asked = await askInCard(ask, tabID: tabID) {
      return asked
    }
    return await authenticateFillOrCopy(reason: ask.reason)
  }

  private func showAuthenticationCanceled() {
    context.showToast(ToastRequest(title: "Authentication canceled", icon: "touchid", importance: .critical, sentiment: .negative))
  }

  /// Copies the password to the clipboard, read only after the yes: Dew's, or Apple's helper's as it hands the password
  /// over (`applePasswordsAsksToFill`). Apple Passwords answers only for a password it has readied (`loadPassword`).
  func copyPassword(_ credential: SavedCredential) {
    Task { @MainActor in
      let reason = "copy your credentials for \(credential.prettyHost) to your clipboard"
      if !applePasswordsAsksToFill(credential) {
        guard await authenticateCopy(.copyPassword(credential, reason: reason)) else { return }
      }
      await controller.store.loadPassword(host: credential.host, username: credential.username)
      guard let password = try? controller.store.password(host: credential.host, username: credential.username) else { return }
      context.copySecretToPasteboard(password)
      context.showToast(ToastRequest(title: "Password copied to clipboard", icon: "clipboard.fill", importance: .critical))
    }
  }

  // MARK: Save prompts

  /// Prompts right away for the page(s) of the key window: the key mini-window's (it asks there), else the main
  /// window's visible pages. Other tabs keep theirs for the key button. A login that worked can bring it up while the
  /// person types on the page they landed on, so it waits for a pause.
  func pendingSaveDidChange(_ tabID: UUID, _ pending: PasswordsController.PendingSave) {
    let keyWindowTabs = context.miniWindowTabID.map { [$0] } ?? [context.primaryTabID, context.secondaryTabID].compactMap { $0 }
    promptsAfterTyping.removeValue(forKey: tabID)?.cancel()
    guard !keyButtonAsks, !showsSavePromptInTitleBar, env.modals.modal == nil, keyWindowTabs.contains(tabID) else { return }
    let typingLeft = Self.typingPause - (ProcessInfo.processInfo.systemUptime - lastTypedAt)
    guard typingLeft <= 0 else {
      promptsAfterTyping[tabID] = Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(typingLeft))
        guard !Task.isCancelled, let self else { return }
        promptsAfterTyping[tabID] = nil
        guard controller.pendingSaves[tabID] == pending else { return }
        pendingSaveDidChange(tabID, pending)
      }
      return
    }
    presentSaveModal(pending, for: tabID)
    promptCameUpAt = ProcessInfo.processInfo.systemUptime
    env.modals.escapeOverride = { [weak self] in self?.promptJustCameUp == true }
  }

  private static let typingPause: TimeInterval = 1.5

  /// A save prompt that came up by itself takes no key or click at first: they were meant for the page (design rule M11).
  var promptJustCameUp: Bool { ProcessInfo.processInfo.systemUptime - promptCameUpAt < 0.5 }

  func noteTyping(_ event: NSEvent) {
    if event.modifierFlags.isDisjoint(with: [.command, .control]) { lastTypedAt = ProcessInfo.processInfo.systemUptime }
  }

  func presentSaveModal(_ pending: PasswordsController.PendingSave, for tabID: UUID) {
    promptCameUpAt = 0
    env.modals.present(.savePassword(host: pending.host, username: pending.username, password: pending.password, editing: pending.isUpdate),
                       keyboardShortcut: false)
    controller.promptDidShow(for: tabID)
  }

  /// "Save password" in the modal / popover for the pending login of `host` + `username`.
  /// Dew's prompt saves to Dew Keychain only. With Apple Passwords connected it shows only when Apple's helper couldn't
  /// take the login, so it says so: the login isn't sent there as well, where Apple's own panel would ask a second time.
  func confirmSave(host: String, originalUsername: String, username: String, password: String) {
    let tabID = controller.pendingSaves.first { $0.value.host == host && $0.value.username == originalUsername }?.key
    do {
      if let tabID {
        try controller.confirmSave(tabID: tabID, username: username, password: password)
      } else {
        try controller.savePrompted(host: host, username: username, password: password)
        controller.storeDidChange()
      }
      Analytics.capture(.passwordSaved)
      if controller.store.answersBySite {
        context.showToast(ToastRequest(title: "Saved in Dew Keychain only", icon: "key.fill"))
      }
    } catch {
      context.showToast(ToastRequest(title: "Couldn't save the password", subtitle: String(describing: error), icon: "key.fill", sentiment: .negative))
    }
  }

  func dismissSave(host: String, username: String) {
    for (tabID, pending) in controller.pendingSaves where pending.host == host && pending.username == username {
      controller.dismissSave(tabID: tabID)
    }
  }

  // MARK: Import / export

  var importedPasswords: Bool {
    get { controller.importedPasswords }
    set {
      controller.importedPasswords = newValue
      settings.importedPasswords = newValue
      settings.save(to: settingsURL)
    }
  }

  /// Another browser's logins (the import's): a login already saved here stays as it is; returns how many were added.
  func importRows(_ rows: [PasswordCSV.Row]) async -> Int { await importLogins(rows, keepingSaved: true).saved }

  /// Imports parsed rows off the main actor (`PasswordStore.importLogins`). Passwords count as imported (no more "From
  /// Safari, Chrome…" row) once one was saved.
  func importLogins(_ rows: [PasswordCSV.Row], keepingSaved: Bool = false) async -> PasswordImportResult {
    let store = controller.store
    let result = await Task.detached(priority: .userInitiated) { store.importLogins(rows, keepingSaved: keepingSaved) }.value
    if result.saved > 0 { importedPasswords = true }
    controller.storeDidChange()
    return result
  }

  /// "Export passwords…": authenticate, choose a file, write Chrome-format CSV.
  func exportPasswords() {
    Task { @MainActor in
      guard await authenticate(reason: "export your saved passwords") else { return }
      let panel = NSSavePanel()
      panel.title = "Export passwords"
      panel.message = "Passwords are saved unencrypted: anyone with the file can read them."
      panel.nameFieldStringValue = "Dew Passwords.csv"
      panel.allowedContentTypes = [.commaSeparatedText]
      guard await panel.beginAsync() == .OK, let url = panel.url else { return }
      // Dew Keychain's own logins: Apple Passwords exports from the Passwords app.
      let store = merged.keychain
      let result = await Task.detached(priority: .userInitiated) { () -> Result<Int, Error> in
        Result {
          let entries = try store.credentials().compactMap { credential -> (credential: SavedCredential, password: String)? in
            guard let password = try store.password(host: credential.host, username: credential.username) else { return nil }
            return (credential, password)
          }
          try Self.writePrivately(Data(PasswordCSV.export(entries).utf8), to: url)
          return entries.count
        }
      }.value
      switch result {
      case .success(let count):
        context.showToast(ToastRequest(title: "Exported \(count) password\(count == 1 ? "" : "s")", subtitle: url.lastPathComponent,
                                       icon: "square.and.arrow.up.fill", importance: .critical, sentiment: .positive))
      case .failure(let error):
        context.showToast(ToastRequest(title: "Export failed", subtitle: String(describing: error), icon: "exclamationmark.triangle.fill", sentiment: .negative))
      }
    }
  }

  /// Writes `data` to `url` readable by its owner only from the first byte: a file created 0600 next to it, then
  /// renamed over it. (Writing first and setting the permissions after left the passwords readable by anyone on the
  /// Mac for a moment.)
  nonisolated static func writePrivately(_ data: Data, to url: URL) throws {
    let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
    func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let descriptor = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard descriptor >= 0 else { throw posixError() }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    do {
      try handle.write(contentsOf: data)
      try handle.close()
    } catch {
      unlink(temp.path)
      throw error
    }
    guard rename(temp.path, url.path) == 0 else {
      let error = posixError()
      unlink(temp.path)
      throw error
    }
  }

  // MARK: Dew Agent

  /// Settings › Passwords, "Dew Agent sign-in" on a login: Never keeps the login from Dew Agent entirely (`DewAgentSignIn.swift`).
  /// Only Dew Keychain's own: never a login only the Passwords app has, or one it no longer has ("Deleted in Apple Passwords").
  func dewAgentMayUse(_ credential: SavedCredential) -> Bool { settings.dewAgentMayUse(credential) && controller.store.agentMayUse(credential) }

  /// Settings › Passwords on a login: Ask, Always or Never (and the card's "Always allow on <site>").
  func setDewAgentAccess(_ credential: SavedCredential, _ access: DewAgentLoginAccess) {
    settings.setDewAgentAccess(credential, access)
    settings.save(to: settingsURL)
  }

  /// A login the person kept in Dew Keychain for Dew Agent while another password manager is the default.
  func setDewAgentKept(_ credential: SavedCredential) {
    guard settings.dewAgentKept.insert(credential.id).inserted else { return }
    settings.save(to: settingsURL)
  }

  /// A sign-in Dew Agent made with a login, for "Used by Dew Agent".
  func recordDewAgentUse(_ credential: SavedCredential, _ use: DewAgentSignInLog.Use) {
    dewAgentLog.record(use, for: credential)
    dewAgentLog.save(to: dewAgentLogURL)
  }

  /// A login edited to another website or username, or deleted (`new` nil): its answer and its "Used by Dew Agent" move
  /// with it or go.
  func loginChanged(from original: SavedCredential, to new: SavedCredential?) {
    let before = settings
    settings.loginChanged(from: original, to: new)
    if settings != before { settings.save(to: settingsURL) }
    let logBefore = dewAgentLog
    dewAgentLog.loginChanged(from: original, to: new)
    if dewAgentLog != logBefore { dewAgentLog.save(to: dewAgentLogURL) }
  }

  /// Another password manager is the default, and Dew Agent signs in or hands a sign-in over on this tab: Dew's login script
  /// goes on its page (main frame) for that alone, and its messages count there (`PasswordsController.watchForAgent`).
  /// It never suggests, prompts or fills on its own there.
  func watchForAgent(_ tabID: UUID) async {
    controller.watchForAgent(tabID)
    guard let browser = browserForTab(tabID) else { return }
    await browser.installPasswordScript(PasswordsPageScript.userScript)
  }
}

// MARK: - Authentication

/// Touch ID / device password before passwords are revealed or filled (`LAContext`).
@MainActor
protocol PasswordsAuthenticating {
  /// The system's sheet: fills, copies, export, and the lists' lock where Touch ID can't answer in it.
  func authenticate(reason: String) async -> Bool
  /// Touch ID can answer in the Settings lists' lock itself, no sheet (a sensor, not a closed lid, a finger enrolled, not
  /// locked out). Default false: the lock asks with the sheet.
  var canUseEmbeddedTouchID: Bool { get }
  /// A new Touch ID wait (`EmbeddedTouchID`) with its glyph at `controlSize` (`.regular` 64 pt on the lock, `.small`
  /// 32 pt in a card), or nil where Touch ID can't answer.
  func embeddedTouchID(controlSize: NSControl.ControlSize) -> (any EmbeddedTouchID)?
  /// macOS answers Touch ID only for the app in front: the lock starts a wait only while Dew is active and its window
  /// shows. E2E's stand-in answers in background runs.
  var embeddedTouchIDNeedsFront: Bool { get }
}

extension PasswordsAuthenticating {
  var canUseEmbeddedTouchID: Bool { false }
  func embeddedTouchID(controlSize: NSControl.ControlSize) -> (any EmbeddedTouchID)? { nil }
  var embeddedTouchIDNeedsFront: Bool { true }
}

/// `LAContext` `.deviceOwnerAuthentication` (Touch ID, Apple Watch or the account password). Macs that can't evaluate
/// the policy proceed. The lists' lock waits for Touch ID in its own glyph (`SystemEmbeddedTouchID`).
struct LocalAuthenticator: PasswordsAuthenticating {
  func authenticate(reason: String) async -> Bool {
    let context = LAContext()
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return true }
    return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
  }

  var canUseEmbeddedTouchID: Bool { SystemEmbeddedTouchID.isAvailable }
  func embeddedTouchID(controlSize: NSControl.ControlSize) -> (any EmbeddedTouchID)? {
    SystemEmbeddedTouchID.make(controlSize: controlSize)
  }
}

/// Counts clicks, keys and scrolls in its window as activity in an open passwords or cards list
/// (`ManagerUnlock.touch()`), while it is in a window and not hidden: each list (`PasswordManager`, `CardManager`)
/// holds one. It takes no clicks itself.
final class ManagerActivityWatch: NSView {
  var activity: () -> Void = {}
  /// Removed when the view leaves its window, or goes with its window without leaving it.
  private let monitor = Monitor()

  /// The event monitor's token, removed in `deinit` too.
  private final class Monitor {
    var token: Any? { didSet { if let oldValue { NSEvent.removeMonitor(oldValue) } } }
    deinit { if let token { NSEvent.removeMonitor(token) } }
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    monitor.token = nil
    guard window != nil else { return }
    // Pointer action: none — it only notes activity, and passes every event on.
    monitor.token = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) { [weak self] event in
      if let self, event.window === self.window, !self.isHiddenOrHasHiddenAncestor { self.activity() }
      return event
    }
  }
}

/// Snapshots / tests.
struct AllowingAuthenticator: PasswordsAuthenticating {
  func authenticate(reason: String) async -> Bool { true }
}

extension NSSavePanel {
  @MainActor func beginAsync() async -> NSApplication.ModalResponse {
    await withCheckedContinuation { continuation in begin { continuation.resume(returning: $0) } }
  }
}

/// A flag read from any thread.
final class LockedFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var flag = false
  var value: Bool {
    get { lock.withLock { flag } }
    set { lock.withLock { flag = newValue } }
  }
}
