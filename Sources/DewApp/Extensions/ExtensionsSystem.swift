import AppKit
import Observation
import os
import DewCore

/// The extensions UX on top of the engine's `ExtensionsController`: activation/pin model, the title
/// pill's pinned icons, manager side view, launcher, popup presentation and the Web Store install prompt.
///
/// Wiring: create once after `CommandSystem`, set the closures below, put
/// `pillCluster(workspaceID:)` in the main page's title pill, show `managerView()` for the
/// `.extensions` side view and `sidePopupView()` while `sidePopupExtensionID != nil`, and call `workspaceDidChange()` /
/// `activeTabDidChange()`.
@MainActor
@Observable
final class ExtensionsSystem {
  /// `anchored`: hangs from the extension's icon in the workspace title row (the default); `side`: docked in the right
  /// panel; `center`: the centered card (mini-windows).
  enum Placement: Equatable { case anchored, side, center }

  struct PopupSession {
    var extensionID: String
    var placement: Placement
    /// The workspace whose title row shows the icon the popup hangs from.
    var workspaceID: UUID?
    var handle: (any BrowserHandle)?
    /// Content size reported by the popup page (min 50×50, max 800×600).
    var contentSize = CGSize(width: ExtensionsSystem.popupMinWidth, height: 200)
  }

  /// The anchored popup is at least this wide (the Workspace Settings popover's width); wider pages get their width.
  nonisolated static let popupMinWidth: CGFloat = 310

  @ObservationIgnored let commands: CommandSystem
  @ObservationIgnored let controller: any ExtensionsController
  let model: ExtensionsModel
  /// Extensions' side panels in the right panel (`chrome.sidePanel`).
  let sidePanels = ExtensionSidePanels()
  private(set) var popup: PopupSession?
  /// A click on a remembered extension the engine hasn't listed yet, run once it has (`togglePopup`, `runHeldClick`) if the
  /// page in front is still the one it was clicked on (`activeTabDidChange`).
  @ObservationIgnored private(set) var heldClick: (id: String, placement: Placement?)?
  /// The docked popup that just left the right panel (back to its icon, or to the center) while the panel slides shut:
  /// the side view keeps showing it, its page as a mirror (`PageMirror`), until the slide is over
  /// (`endLeavingSide`). Nil when nothing slides (animations off).
  private(set) var leavingSide: LeavingSidePopup?
  struct LeavingSidePopup {
    let extensionID: String
    let contentSize: CGSize
    let mirror: PageMirror?
    /// The window whose right panel it left (`holdSide(in:)`): only that panel's slide ends it.
    fileprivate(set) weak var window: AnyObject?
    fileprivate let id = UUID()
  }
  /// The current workspace's title-row extension icons in window coordinates (top-left origin), for the anchored popup.
  private(set) var iconFrames: [String: CGRect] = [:]
  /// Pending Web Store install shown in the Dew prompt.
  @ObservationIgnored private(set) var pendingInstall: (any ExtensionInstallRequest)?
  /// A Web Store install held while Dew's iCloud Passwords card shows (its helper refuses Dew, or may:
  /// `presentNotWorkingYet`): Add anyway goes on to the install prompt with it, anything else answers it no.
  @ObservationIgnored private(set) var pendingNotWorkingYet: (any ExtensionInstallRequest)?
  /// The held install's card offers Dew Keychain's own connect (`presentApplePasswordsInstead`).
  @ObservationIgnored private var pendingOffersConnect = false
  /// An extension's own request (more permissions, removing itself) shown in Dew's prompt; others wait their turn.
  private(set) var pendingPrompt: (any ExtensionPromptRequest)?
  @ObservationIgnored private var queuedPrompts: [any ExtensionPromptRequest] = []
  /// The time of the last Esc the popover let through to its page with no input method composing
  /// (`ExtensionAnchoredPopupLayer`): only that Esc closes it once the page passes on it (`ExtensionPopupDelegate`), never
  /// one that ended a composition.
  @ObservationIgnored var escapeToPopupPage: TimeInterval?
  /// Numbers the prompts shown, so two from one extension are two modals.
  @ObservationIgnored private var promptSerial = 0
  @ObservationIgnored private var promptShownAt = Date.distantPast
  /// The centered popup (mini-windows) a prompt replaced: kept open, and shown again once the prompt is answered (its
  /// page asked; closing it would end the request).
  @ObservationIgnored private var popupUnderPrompt: String?
  @ObservationIgnored private let iconDirectory: URL
  @ObservationIgnored private let iconIOQueue = DispatchQueue(label: "DewApp.ExtensionsSystem.iconIO", qos: .utility)
  @ObservationIgnored private let iconFileGenerations = OSAllocatedUnfairLock<[String: UInt64]>(initialState: [:])
  @ObservationIgnored private var icons: [String: NSImage] = [:]
  @ObservationIgnored private var iconDataByID: [String: Data] = [:]
  @ObservationIgnored private var popupDelegate: ExtensionPopupDelegate?
  /// The latest popup being created (an older one finishing later is dropped).
  @ObservationIgnored private var pendingOpen: UUID?
  /// The page in front's action keys between key presses (`actionShortcuts`).
  @ObservationIgnored private let actionShortcutCache = ExtensionActionShortcutCache()
  /// The extensions' In Chromium keys that are also Dew's (`ExtensionKeyClashes.swift`).
  /// Set by `checkKeyClashes` only.
  var keyClashes: [ExtensionShortcutClash] = []
  /// A look at the clashes is coming (`keyClashesMayChange`); `true`: it tells the person about new ones.
  @ObservationIgnored var keyClashCheck: Bool?
  /// Dew's side of the clashes: its keys, "When shortcuts clash", Focus mode (`watchDewKeysForClashes`).
  @ObservationIgnored var dewKeysObservation: StateObservation?
  /// Shows a toast in the window in front (set by the app).
  @ObservationIgnored var postToast: ((Toast) -> Void)?
  /// The same, for a toast there is one of whichever window it's in, and takes one back from the window it's in.
  @ObservationIgnored var postOneToast: ((Toast) -> Void)?
  @ObservationIgnored var dismissToast: ((_ id: String) -> Void)?
  /// An extension's sign-in that only works in Chrome (`ExtensionChromeOnlySignIn.swift`).
  @ObservationIgnored lazy var chromeOnlySignIns = makeChromeOnlySignInWatch()
  /// Whether each extension with the `identity` permission can ask for that sign-in, by its version's manifest.
  @ObservationIgnored var chromeSignInUsers: [String: (version: String, uses: Bool)] = [:]
  /// The monitor of clicks and keys in such an extension's popup or side panel, while one shows.
  @ObservationIgnored var extensionPageInput: Any?
  /// The address of the page in front (set by the app): no toast for a clash its dew://extensions/shortcuts shows.
  @ObservationIgnored var frontPageURL: (() -> URL?)?
  /// Where pages showing Chromium's extensions page are found (`installKeyClashPageLines`).
  @ObservationIgnored weak var pageRuntime: TabRuntime?
  @ObservationIgnored var pageTabs: (@MainActor () -> [BrowserTab])?
  /// Largest size the anchored popup's page may take in the window (it scrolls past it).
  @ObservationIgnored private var popupMaxSize = CGSize(width: 800, height: 600)
  /// Defaults chosen before their extension was installed (adopted when the install completes).
  @ObservationIgnored var pendingDefaultIDs: Set<String> = []
  /// The background installs of picked defaults' extensions this launch (uBlock Origin Lite, a password manager), by
  /// extension id (`DefaultExtensionInstalls`).
  var defaultInstallers: [String: DefaultExtensionInstaller] = [:]
  /// Picks whose withdrawn copy Dew is still uninstalling: installed again once it's gone (`installDefaultExtension`);
  /// Settings says "Installing <name>…" meanwhile.
  var defaultsAwaitingRemoval: Set<String> = []
  /// Dew installs picked defaults' extensions by itself (off under automation: an E2E run turns it on for its spec).
  @ObservationIgnored var installsDefaultExtensions = true
  /// The extension the needs-you card asks about making the default password manager (`PasswordDefaultAsk`), until
  /// it's answered or no longer applies.
  var passwordDefaultAsking: String?
  /// When each install's question asked about a password manager this launch (`PasswordDefaultAsk.installWindow`).
  @ObservationIgnored var passwordInstallAskedAt: [String: Date] = [:]
  /// The needs-you card for the default password manager's Mac app (`PasswordAppCard`: Enpass, 1Password), until it's ended
  /// or no longer applies.
  var passwordAppCard: PasswordAppCardShown?
  /// The needs-you card asking to remove the iCloud Passwords extension while Apple Passwords fills (`ICloudPasswordsAsks`).
  var iCloudPasswordsRemoveAsking = false
  /// The needs-you card offering Dew Keychain's own Apple Passwords connect in the extension's place, and which
  /// (`ICloudPasswordsAsks`).
  var iCloudPasswordsConnectAsking: ICloudPasswords.ConnectAsk?
  /// The connect card's Connect is connecting, then removing the extension: neither card shows meanwhile.
  @ObservationIgnored var iCloudPasswordsReplacing = false
  /// Where a Mac app with this bundle id is (LaunchServices), nil when it isn't on this Mac. Tests: a fake.
  @ObservationIgnored var appLocator: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
  /// Whether the Mac app at this path keeps passkeys for macOS's passkey sheet (`PasskeyProviderApp`). Tests: a fake.
  @ObservationIgnored var passkeyProviderCheck: (URL) -> Bool = { PasskeyProviderApp.providesPasskeys(at: $0) }
  /// Opens a Mac app (the connect card's Open). Tests: a fake.
  @ObservationIgnored var openApp: (URL) -> Void = { NSWorkspace.shared.openApplication(at: $0, configuration: NSWorkspace.OpenConfiguration()) }
  @ObservationIgnored var appActivationObserver: NSObjectProtocol?
  /// Dew's own ad blocker was asked for while an import's uBlock Origin Lite was on its way in: it installs if that copy
  /// doesn't come (`importedAdBlockerDidNotLand`).
  @ObservationIgnored var dewAdBlockerWaitsForImport = false
  /// An import's extensions still to install from before a quit (`ImportSystem.extensionsToResume`).
  @ObservationIgnored var importExtensionsToResume: () -> [ImportedExtension] = { [] }
  /// The launch's look waits for the engine's first list of extensions (`installDefaultsAtLaunch`).
  @ObservationIgnored var defaultsLaunchCheckWaits = false
  /// The engine's description ("Chromium 158…"): the store hands out the package for its version.
  @ObservationIgnored var engineDescription: () -> String? = { nil }
  /// Setup is on screen (a default's "asks for more" prompt waits for it to go).
  @ObservationIgnored var isSetupShowing: () -> Bool = { false }
  /// Tests: the store defaults install from (else the engine and the Chrome Web Store).
  @ObservationIgnored var defaultsStore: (any WebStoreInstalling)?
  /// The account's extensions installing from live sync (`SyncedExtensionInstalls`).
  @ObservationIgnored var syncedInstaller: SyncedExtensionInstaller!
  /// The next try of the account's extensions that didn't come in for now (an hour on).
  @ObservationIgnored var syncedRetry: Task<Void, Never>?
  /// Live sync carries this Mac's extensions to its other Macs (it's on).
  @ObservationIgnored var syncsWithOtherMacs: () -> Bool = { false }
  /// Live sync is on and hasn't brought the account's extensions and defaults yet (`LiveSyncService.awaitsAccountExtensions`).
  @ObservationIgnored var awaitsAccountExtensions: () -> Bool = { false }
  /// The new-permissions prompt was opened from a Disabled tile (allowing turns it on in the workspace too).
  @ObservationIgnored private var permissionsPromptActivates = false
  /// "id@version" of extensions whose new permissions were announced this launch.
  @ObservationIgnored private var announcedNewPermissions: Set<String> = []

  // MARK: App hooks (set by the shell)

  /// The page the extension acts on (active tab's browser).
  @ObservationIgnored var activeBrowser: () -> (any BrowserHandle)? = { nil }
  /// The page an extension's click acts on (`AppState.pageExtensionsActOn`): with a New Page's own search open in Side,
  /// that New Page, not the active page. Its profile is the one the bar shows and a click checks. Until the app sets it:
  /// the active page.
  @ObservationIgnored var pageActedOn: (() -> UUID?)?
  /// The New Page in front gets a tab for the extension used on it (`TabRuntime.openTab(behindNewPage:)`), and is the
  /// page it acts on from then. Nil when it's no New Page.
  @ObservationIgnored var openTabBehindNewPage: () -> (any BrowserHandle)? = { nil }
  /// A camera or microphone question from one of the extension's pages Dew shows itself (its popup, its side panel),
  /// which no page's list would hear: Dew's card, on `page`, the page it acts on (`AppEffects.present(mediaCapture:)`),
  /// until it's answered or the extension's page closes (`extensionPageClosed`). Until the app sets it: refused.
  @ObservationIgnored var askMediaCapture: (_ request: any MediaCaptureRequest, _ asker: any BrowserHandle,
                                            _ page: (any BrowserHandle)?) -> Void = { request, _, _ in
    request.respond(allowed: [], remember: false)
  }
  /// One of those pages closes: the questions it asked go with it.
  @ObservationIgnored var extensionPageClosed: (any BrowserHandle) -> Void = { _ in }

  /// Who asks, when an extension's own page asks (its popup, side panel or a page of its own): the extension by name,
  /// "An extension" for one not listed. Nil for a website.
  static func name(asking origin: URL?, in system: ExtensionsSystem?) -> String? {
    guard let id = origin.flatMap({ ExtensionFrames.extensionID(of: $0.absoluteString) }) else { return nil }
    return system?.model.info(id)?.name ?? "An extension"
  }
  /// Gives a page the keyboard: the app's waits while an engine switch still covers it (`TabRuntime.focusPage`).
  @ObservationIgnored var focusPage: (any BrowserHandle) -> Void = { $0.focusContent() }
  /// Right panel currently shows a split-screen web page (popups then open centered).
  @ObservationIgnored var isRightPanelShowingSplitPage: () -> Bool = { false }
  /// Key window is a mini-window (popups then open centered).
  @ObservationIgnored var isKeyWindowMiniWindow: () -> Bool = { false }
  /// The active window asks the person something (a page's question, a prompt): an extension's own popup waits.
  @ObservationIgnored var isQuestionShowing: () -> Bool = { false }
  /// Show/hide the right panel on the docked popup. `nil` → the shell can't dock popups: they open centered. Hiding it
  /// while `leavingSide` is set leaves the side view as it is (the popup's) for the slide; `endLeavingSide` puts it back.
  @ObservationIgnored var setSidePopupVisible: ((Bool) -> Void)?
  /// The docked popup's ‹ Back: whether the active window's right panel is open (or opening) on the docked popup; with
  /// `swap`, its side view then goes from the popup's to the manager's in place, the panel staying open.
  @ObservationIgnored var sidePopupToManager: (_ swap: Bool) -> Bool = { _ in false }
  /// The right panel's side view goes back from the popup's once the slide out is over (`endLeavingSide`), in the
  /// window it left (nil: the shell's own choice).
  @ObservationIgnored var sideLeft: (_ window: AnyObject?) -> Void = { _ in }
  /// Keep the top bar on screen (shown if hidden) while a popup hangs from its icon there.
  @ObservationIgnored var holdTopBarShown: (Bool) -> Void = { _ in }
  /// Keep the top bar on screen (shown if hidden) for the "New extension!" popover, until it's answered.
  @ObservationIgnored var holdTopBarForPrompt: (Bool) -> Void = { _ in }
  /// Relaunch into the "Workspace Settings" popover of a workspace (overflow menu item).
  @ObservationIgnored var openWorkspaceSettings: (UUID) -> Void = { _ in }
  /// The page a workspace's title row is about: the page that workspace shows in the main window (its focused pane's).
  /// Its extension buttons show that page's action state (icon, badge). Until the app sets it: the active page, in the
  /// current workspace's row.
  @ObservationIgnored var rowBrowser: ((UUID) -> (any BrowserHandle)?)?

  var env: CommandEnvironment { commands.env }
  var context: any CommandContext { commands.env.context }
  var currentWorkspaceID: UUID? { context.currentWorkspaceID }
  /// Extension shown docked in the right panel.
  var sidePopupExtensionID: String? { popup?.placement == .side ? popup?.extensionID : nil }

  /// The docked popup going after its ‹ Back (`SidePopupBackCloser`): its page still open in the popup's slot (at
  /// opacity 0 under the Extensions list) until the display has shown a frame with the list.
  private(set) var backClosing: PopupSession?
  @ObservationIgnored private var backCloser: SidePopupBackCloser?

  /// The extension whose popup is open, for the title pill of `workspaceID` (it shows the icon even when not pinned).
  func openExtensionID(in workspaceID: UUID) -> String? {
    guard let popup, popup.workspaceID == workspaceID, workspaceID == currentWorkspaceID else { return nil }
    return popup.extensionID
  }

  /// The icon the anchored popup hangs from, in window coordinates: its inline pinned icon if visible, else the
  /// trailing puzzle piece (covering folded pins and unpinned extensions with zero bar jump).
  var popupAnchor: CGRect? {
    guard let popup else { return nil }
    return iconFrames[popup.extensionID] ?? puzzleFrame
  }

  /// The title pill's puzzle (`ExtensionPillOverflowButton`) in the active window, in window coordinates.
  private(set) var puzzleFrame: CGRect?
  @ObservationIgnored private var puzzleOwner: UUID?

  /// `owner`: the puzzle reporting; one going clears the frame only if it's still its own (another window's may have
  /// reported since).
  func reportPuzzleFrame(_ frame: CGRect?, owner: UUID) {
    if frame == nil, puzzleOwner != owner { return }
    puzzleOwner = frame == nil ? nil : owner
    guard puzzleFrame != frame else { return }
    puzzleFrame = frame
  }

  /// Which view last reported each icon's frame (`owner`): one going clears the frame only if it's still its own, not one
  /// the same extension's icon reported in its place.
  @ObservationIgnored private var iconOwners: [String: UUID] = [:]

  func reportIconFrame(_ id: String, frame: CGRect?, owner: UUID? = nil) {
    if frame == nil, let owner, iconOwners[id] != owner { return }
    iconOwners[id] = frame == nil ? nil : owner
    guard iconFrames[id] != frame else { return }
    iconFrames[id] = frame
  }

  /// An import's extension installs this launch, by id: whether its own data came over, and when its install ended
  /// (`ExtensionPagesAfterTour` closes, holds or shows the pages it opens by itself).
  @ObservationIgnored var importedInstalls: [String: ChromeMadePageRules.ImportedInstall] = [:]
  /// The person activated an extension (`togglePopup`: its button, a key or command for it). True: its pages waiting
  /// for the tour after Set Up came instead (`ExtensionPagesAfterTour.personOpened`), and its action doesn't run.
  @ObservationIgnored var personOpenedExtension: ((String) -> Bool)?
  /// Takes the windows an extension's popup or side panel opens (`TabRuntime.keepsWindow`, `extensionPageOpened`).
  @ObservationIgnored weak var runtime: TabRuntime?

  /// Other browsers' extensions from folders that imports found, for `dew://unpacked-extensions` (`UnpackedExtensionsPage`).
  @ObservationIgnored let unpackedStore: UnpackedExtensionsStore
  var unpackedRecord: UnpackedExtensionsRecord
  /// The page's rows, made when a page first shows them (`unpackedOfferForPage`).
  var unpackedOffer: ImportFolderExtensions?

  /// The profiles and each extension's state in them (`BrowserLibrary.extensionStates`).
  @ObservationIgnored private(set) weak var library: BrowserLibrary?

  init(commands: CommandSystem, controller: any ExtensionsController, userDataDirectory: URL, library: BrowserLibrary?) {
    self.commands = commands
    self.controller = controller
    self.library = library
    self.iconDirectory = userDataDirectory.appendingPathComponent("ExtensionIcons", isDirectory: true)
    self.unpackedStore = UnpackedExtensionsStore(directory: userDataDirectory.appendingPathComponent("UnpackedExtensions", isDirectory: true))
    self.unpackedRecord = LaunchPrefetch.takeUnpackedRecord(for: userDataDirectory) ?? unpackedStore.load()
    let extURL = userDataDirectory.appendingPathComponent("extensions.json")
    let prefetchedExt = LaunchPrefetch.takeExtensionSettings(for: userDataDirectory)
    let persistence: any ExtensionSettingsPersistence = prefetchedExt.loaded
      ? PrefetchedExtensionSettingsPersistence(preloaded: prefetchedExt.settings, backing: JSONFileExtensionSettingsPersistence(url: extURL))
      : JSONFileExtensionSettingsPersistence(url: extURL)
    let barMemory = FileExtensionsBarMemoryStore(dataDirectory: userDataDirectory,
                                                 preloaded: LaunchPrefetch.takeExtensionsBarMemory(for: userDataDirectory))
    self.model = ExtensionsModel(controller: controller, persistence: persistence, barMemory: barMemory,
                                host: library)
    commands.extensions = self
    // Fewer extensions open to agents (however it went): what a DevTools client may hold of them goes.
    self.model.onAgentDebugNarrowed = { AppExtras.commandLineStart?.agentDebugTurnedOff() }
    // Agents' cards, steps and Settings name an extension's own pages by the extension (`AgentSite.shown`).
    let model = self.model
    AgentSite.installedExtension = { [weak model] id in
      guard let model, let info = model.info(id) else { return nil }
      return (info.name, AgentDebugExtensions.isPasswordManager(info, chosen: model.settings.defaultPasswordManager),
              AgentSite.reachesOtherSites(apiPermissions: info.apiPermissions, hostPermissions: info.hostPermissions, known: info.permissionsKnown))
    }
    commands.env.extensions = self
    controller.onChange = { [weak self] in self?.installedDidChange() }
    controller.onInstallRequest = { [weak self] request in self?.presentInstallPrompt(request) }
    controller.onActionChange = { [weak self] id, browser in self?.actionDidChange(id, browser: browser) }
    controller.onExtensionPrompt = { [weak self] request in self?.presentExtensionPrompt(request) }
    controller.onPopupRequest = { [weak self] id, tab, open in self?.popupRequested(id, tab: tab, open: open) ?? false }
    sidePanels.system = self
    controller.onSidePanelRequest = { [weak self] request in self?.sidePanels.handle(request) }
    controller.onSidePanelOptionsChange = { [weak self] id, tab in self?.sidePanels.optionsDidChange(id, tab: tab) }
    controller.onPasswordSavingControllersChange = { [weak self] in self?.passwordDefaultMayAsk() }
    controller.onKeyBindingsChange = { [weak self] in self?.keyClashesMayChange(announce: true) }
    // Every profile but Personal is its own Chromium profile (keyed by the profile's id): the engine installs the
    // extensions on in that profile into it and keeps it in sync. Personal is the shared profile, where Chrome's own
    // enable state follows Personal's.
    controller.isolatedProfileExtensions = { [weak self] profileID in
      guard let self, let profile = UUID(uuidString: profileID) else { return [] }
      return self.model.isolatedProfileExtensionIDs(forProfile: profile)
    }
    model.onSettingsChange = { [weak self] in self?.statesDidChange() }
    model.shownProfile = { [weak self] workspace in self?.shownProfile(of: workspace) }
    observeActivationForPasswordAppCard()
    watchDewKeysForClashes()
    installLiveSyncHooks()
    writeIcons()
    observeStates()
    // Before the engine's first listing this does nothing; `installedDidChange` runs it again with the list.
    Task { await model.syncChromeEnabledState() }
  }

  /// States, pins or defaults changed (here, or synced from another Mac): Chrome's enable state and the other profiles'
  /// copies follow.
  private func statesDidChange() {
    controller.isolatedProfileExtensionsDidChange()
    Task { await model.syncChromeEnabledState() }
    // Turned off in another profile: its copy goes off there, and Chrome's own list doesn't change.
    sidePanels.extensionsDidChange()
    passwordAppCardMayShow()
  }

  /// States changed in the library (a profile made or deleted, a test's restore) reach Chrome and the account's records
  /// too.
  private func observeStates() {
    guard let library else { return }
    withObservationTracking { _ = library.extensionStates } onChange: { [weak self] in
      Task { @MainActor in
        self?.model.statesDidChange()
        self?.statesDidChange()
        self?.observeStates()
      }
    }
  }

  /// A SigmaOS import's extension places (`ExtensionsModel.takeSigmaOSPlaces`; `awaiting`: the extensions it's
  /// installing, placed as each comes in, `installedDidChange`); Chrome's enable state follows.
  func takeSigmaOSPlaces(_ places: SigmaOSExtensionPlaces, awaiting: Set<String> = []) {
    guard !places.isEmpty, model.takeSigmaOSPlaces(places, awaiting: awaiting) else { return }
    Task { await model.syncChromeEnabledState() }
  }

  // MARK: Profiles

  /// The profile of the page in front (`profile(forPage:)`): its own with per-page profiles, else the current
  /// workspace's.
  var currentProfileID: UUID { model.profile(of: currentWorkspaceID) }

  /// The profile a page runs in: its own with per-page profiles (`BrowserLibrary.profileID(of:)`), else its workspace's.
  /// Its extensions, pins and popups are that profile's, as its Chromium profile runs that profile's copies. Nil for a
  /// page this Mac doesn't have, or a profile it doesn't.
  func profile(forPage id: UUID?) -> UUID? {
    guard let id, let library, let tab = library.tab(withID: id) else { return nil }
    let profile = library.profileID(of: tab)
    return library.profiles.contains { $0.id == profile } ? profile : nil
  }

  /// The profile whose extensions a workspace's bar shows: in the current workspace the page a click acts on
  /// (`pageActedOn`), so the bar, the off check and the tab a New Page gets agree; its main page's in another
  /// (`ExtensionsModel.shownProfile`).
  private func shownProfile(of workspace: UUID?) -> UUID? {
    guard let workspace, let library, let ws = library.workspace(withID: workspace) else { return nil }
    return profile(forPage: workspace == currentWorkspaceID ? (pageActedOn?() ?? context.activeTabID) : ws.primaryTab?.id)
  }

  /// The profile the manager shows when the person picked another in its menu (nil: the current workspace's). Back to
  /// the current workspace's when the manager closes.
  var managerProfileID: UUID?

  /// The profile the manager shows.
  var shownProfileID: UUID {
    guard let picked = managerProfileID, profiles.contains(where: { $0.id == picked }) else { return currentProfileID }
    return picked
  }

  /// Every profile, Personal's first.
  var profiles: [BrowserProfile] { library?.profiles ?? [.personal()] }

  /// Two or more profiles. Only then do the extension screens name one: with Personal alone there is nothing to tell
  /// apart, so they say "On", "Turn on" and the like, without its name.
  var namesProfiles: Bool { profiles.count > 1 }

  func profileName(_ id: UUID) -> String {
    profiles.first { $0.id == id }?.name ?? BrowserProfile.personalName
  }

  /// The profiles menu, one for every place that picks where an extension is on (a tile's Profiles submenu, Settings ›
  /// Profiles' Extensions list, the folders page's rows): "All profiles", ticked when every profile is, a divider, then each
  /// profile, ticked where `ticked` has it. `keepsOne`: the last ticked profile can't be unticked.
  static func profilesMenu(_ profiles: [BrowserProfile], ticked: Set<UUID>, keepsOne: Bool = false, all: @escaping @MainActor () -> Void,
                           pick: @escaping @MainActor (_ profile: UUID, _ wasTicked: Bool) -> Void) -> [DewMenuItem] {
    let allTicked = profiles.allSatisfy { ticked.contains($0.id) }
    let lone = keepsOne && profiles.filter { ticked.contains($0.id) }.count == 1
    return [.button("All profiles", checked: allTicked, action: all), .divider] + profiles.map { profile in
      let on = ticked.contains(profile.id)
      return .button(profile.name, checked: on, enabled: !(on && lone)) { pick(profile.id, on) }
    }
  }

  /// `profilesMenu` for an installed extension: a pick turns it on or off in that profile, "All profiles" on in every
  /// one (already on everywhere, nothing changes). The default password manager / ad blocker asks to change it instead
  /// of turning off (`disable`).
  func profilesMenu(for id: String) -> [DewMenuItem] {
    let profiles = profiles
    return Self.profilesMenu(profiles, ticked: Set(profiles.map(\.id).filter { model.isOn(id, inProfile: $0) }),
                             all: { [weak self] in self?.model.setOn(id, true, inProfiles: profiles.map(\.id)) },
                             pick: { [weak self] profile, on in
                               if on { self?.disable(id, inProfile: profile) } else { self?.model.setOn(id, true, inProfiles: [profile]) }
                             })
  }

  /// Where an extension is on, in words (Settings › Profiles' Extensions list): "All profiles", the profiles' names, or
  /// "Off"; with its one profile when it's in one only.
  func profilesSummary(for id: String) -> (text: String, profile: BrowserProfile?) {
    profilesSummary(of: profiles.filter { model.isOn(id, inProfile: $0.id) })
  }

  /// `on` (some of `profiles`), in words: "All profiles", their names, "Off" for none; with its one profile when it's one.
  func profilesSummary(of on: [BrowserProfile]) -> (text: String, profile: BrowserProfile?) {
    if on.isEmpty { return ("Off", nil) }
    if on.count == profiles.count { return ("All profiles", nil) }
    if on.count == 1 { return (on[0].name, on[0]) }
    return (on.map(\.name).formatted(.list(type: .and)), nil)
  }

  // MARK: Action state (chrome.action setIcon / setBadgeText / setBadgeBackgroundColor / setBadgeTextColor / setTitle)

  /// What an extension's button shows on a page: its live action state, with the icon decoded.
  struct ActionAppearance: Equatable {
    var title: String
    /// The icon the extension set for the page (setIcon); nil: its own icon (`icon(_:)`).
    var icon: NSImage?
    var badgeText: String
    var badgeBackground: RGBA?
    var badgeTextColor: RGBA?
  }

  /// Per-extension observation cell so an action update (e.g. a badge tick or navigation reset) invalidates only views
  /// displaying that specific extension, and unpinned/overflow extensions trigger zero `@Observable` notifications.
  @MainActor
  @Observable
  fileprivate final class ActionRevisionBucket {
    var revision = 0
  }

  /// Bumped each time the engine reports a change to an extension's action state: for one page (`browser`), or for its
  /// default (`browser` nil), which every page without values of its own shows. Stored `@ObservationIgnored`; views
  /// subscribe per-extension via `actionBuckets` so updating one extension never re-renders unrelated buttons or closed
  /// overflow menus (Chrome reports every installed extension on every main-frame navigation).
  @ObservationIgnored private(set) var actionRevisions: [ActionRevisionKey: Int] = [:]
  @ObservationIgnored private var actionBuckets: [String: ActionRevisionBucket] = [:]
  /// Incremented on full action-state resets (e.g. an in-place extension reload where `ExtensionInfo` did not change);
  /// selective resets bump per-extension `actionRevisions` and `actionBuckets` so unchanged buttons keep their cache.
  @ObservationIgnored private(set) var actionEpoch = 0
  @ObservationIgnored private var actionCache: [ActionCacheKey: ActionAppearance?] = [:]
  struct ActionRevisionKey: Hashable {
    var id: String
    var browser: BrowserID?
  }
  private struct ActionCacheKey: Hashable {
    var id: String
    var browser: BrowserID
    var pageRevision: Int
    var defaultRevision: Int
  }

  private func actionBucket(for id: String) -> ActionRevisionBucket {
    if let existing = actionBuckets[id] { return existing }
    let created = ActionRevisionBucket()
    actionBuckets[id] = created
    return created
  }

  private func actionDidChange(_ id: String, browser: BrowserID?) {
    actionRevisions[ActionRevisionKey(id: id, browser: browser), default: 0] += 1
    // Only notify if a visible control is actually observing this extension; unpinned/overflow extensions do zero work.
    if let bucket = actionBuckets[id] {
      bucket.revision &+= 1
    }
  }

  /// Drops cached per-browser action revisions and dynamic icon bitmaps when a browser closes (prevents Back-to-1 retention).
  func browserDidClose(_ browserID: BrowserID) {
    if actionRevisions.keys.contains(where: { $0.browser == browserID }) {
      actionRevisions = actionRevisions.filter { $0.key.browser != browserID }
    }
    if actionCache.keys.contains(where: { $0.browser == browserID }) {
      actionCache = actionCache.filter { $0.key.browser != browserID }
    }
  }

  /// Full action-state reset when the engine reports a change with no `ExtensionInfo` diff (such as a packed extension
  /// reloaded in place by `allowExtensionInIncognito:` or `chrome.runtime.reload()`).
  private func actionStateMayHaveReset() {
    actionEpoch += 1
    let ids = Set(model.installed.map(\.id)).union(actionBuckets.keys)
    for id in ids {
      actionRevisions[ActionRevisionKey(id: id, browser: nil), default: 0] += 1
      actionBuckets[id]?.revision &+= 1
    }
    actionCache.removeAll()
  }

  /// Invalidates cached action state only for extensions whose installed state changed (or unpacked extensions, which
  /// Chrome can reload in place without changing manifest fields).
  private func resetActionState(for ids: Set<String>) {
    guard !ids.isEmpty else { return }
    for id in ids {
      actionRevisions[ActionRevisionKey(id: id, browser: nil), default: 0] += 1
      actionBuckets[id]?.revision &+= 1
    }
    if !actionCache.isEmpty {
      actionCache = actionCache.filter { !ids.contains($0.key.id) }
    }
  }

  /// The action state `id`'s button shows in `workspaceID`'s title row (that workspace's shown page); nil without a page,
  /// or with an engine that doesn't read it (then the button shows the extension's icon, with no badge, as before).
  /// Pass `observe: false` from on-demand menus and tooltips so reading an unpinned extension's action state never
  /// subscribes the caller or allocates a per-extension observation bucket.
  func actionAppearance(_ id: String, in workspaceID: UUID?, observe: Bool = true) -> ActionAppearance? {
    // Read before anything can return: a button that found no page yet (its browser not made yet after a tab switch)
    // must still draw again at the next change (the new page's first navigation reports every extension).
    if observe {
      _ = actionBucket(for: id).revision
    }
    guard controller.reportsActionChanges, let workspaceID,
          let browser = rowBrowser.map({ $0(workspaceID) }) ?? (workspaceID == currentWorkspaceID ? activeBrowser() : nil)
    else { return nil }
    // A WebKit page the bridge serves: its stand-in's state (Chromium reports its changes under the stand-in's id).
    let source = chromiumTab(for: browser, id) ?? browser
    let key = ActionCacheKey(id: id, browser: source.id,
                             pageRevision: actionRevisions[ActionRevisionKey(id: id, browser: source.id)] ?? 0,
                             defaultRevision: actionRevisions[ActionRevisionKey(id: id, browser: nil)] ?? 0)
    if let cached = actionCache[key] { return cached }
    let appearance = controller.actionState(id, for: source).map { state in
      ActionAppearance(title: state.title, icon: state.iconIsDynamic ? state.iconPNG.flatMap(NSImage.init(data:)) : nil,
                       badgeText: state.badgeText, badgeBackground: state.badgeBackground, badgeTextColor: state.badgeTextColor)
    }
    if actionCache.count > 256 { actionCache.removeAll() }  // pages that closed, states replaced
    actionCache[key] = appearance
    return appearance
  }

  // MARK: Icons

  /// The engine's icon; until it has one (a Web Store install the engine hasn't read yet), the one saved last time or the
  /// install prompt's, so a new extension doesn't show as a puzzle piece.
  func icon(_ id: String) -> NSImage? {
    if let icon = icons[id] { return icon }
    // Until the engine lists them, a remembered extension's icon as it was saved (`ExtensionsModel.shown`).
    if let data = (model.info(id) ?? model.shownInfo(id))?.iconPNG, let image = NSImage(data: data) {
      icons[id] = image
      return image
    }
    for name in ["\(id).png", "pending-\(id).png"] {
      if let image = NSImage(contentsOf: iconDirectory.appendingPathComponent(name)) { return image }
    }
    return nil
  }

  func iconFileURL(_ id: String) -> URL? {
    let url = iconDirectory.appendingPathComponent("\(id).png")
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  /// An uninstalled extension's saved icons (its own and its install prompt's) go with it.
  func removeIconFiles(_ id: String) {
    iconFileGenerations.withLock { $0[id, default: 0] &+= 1 }
    let dir = iconDirectory
    iconIOQueue.sync {
      for name in ["\(id).png", "pending-\(id).png"] {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
      }
    }
    icons[id] = nil
    iconDataByID[id] = nil
  }

  private func writeIcons() {
    let installedIDs = Set(model.installed.map(\.id))
    for id in icons.keys where !installedIDs.contains(id) { icons[id] = nil }
    for id in iconDataByID.keys where !installedIDs.contains(id) { iconDataByID[id] = nil }
    var dirty: [(String, Data)] = []
    for info in model.installed {
      guard let data = info.iconPNG else {
        icons[info.id] = nil
        iconDataByID[info.id] = nil
        continue
      }
      if iconDataByID[info.id] == data { continue }
      icons[info.id] = nil
      iconDataByID[info.id] = data
      dirty.append((info.id, data))
    }
    guard !dirty.isEmpty else { return }
    let snapshot = dirty
    let changed: [(id: String, data: Data, generation: UInt64)] = iconFileGenerations.withLock { generations in
      snapshot.map { id, data in
        let gen = generations[id, default: 0] &+ 1
        generations[id] = gen
        return (id, data, gen)
      }
    }
    let dir = iconDirectory
    let genBox = iconFileGenerations
    iconIOQueue.async {
      let fm = FileManager.default
      try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
      for item in changed {
        guard genBox.withLock({ $0[item.id, default: 0] }) == item.generation else { continue }
        let url = dir.appendingPathComponent("\(item.id).png")
        if let existing = try? Data(contentsOf: url), existing == item.data { continue }
        try? item.data.write(to: url, options: .atomic)
      }
    }
  }

  func installedDidChange() {
    let previousNew = model.newlyInstalledID
    let arrivals = model.sigmaOSArrivals
    let resetScope = ExtensionsModel.actionStateReset(previous: model.installed, incoming: controller.installed,
                                                      isListed: controller.isInstalledListCurrent)
    switch resetScope {
    case .none: break
    case .specific(let ids): resetActionState(for: ids)
    case .all: actionStateMayHaveReset()
    }
    // The engine's first list replaces the remembered one the bar drew from (`ExtensionsModel.shown`): unchanged, nothing
    // moves; else the bar takes it as it takes any change to its extensions (an extension removed while Dew was closed
    // goes at once, as one unpinned does).
    model.reloadInstalled()
    // A SigmaOS import's extension came in and took SigmaOS's places: Chrome's enable state follows them.
    if model.sigmaOSArrivals != arrivals { Task { await model.syncChromeEnabledState() } }
    // Judged on Chrome's list only (before its first listing, and after a failed one, it's empty, not "none installed").
    if model.isInstalledListCurrent { ExtensionDebuggers.shared.keep(installed: Set(model.installed.map(\.id))) }
    if !actionBuckets.isEmpty {
      actionBuckets = actionBuckets.filter { model.info($0.key) != nil }
    }
    runDefaultsLaunchCheckIfReady()
    // Dew's own ad blocker landed after its install reported a failure: it's the blocker now.
    if defaultInstallers[UBlockOriginLite.id] != nil, model.info(UBlockOriginLite.id) != nil { installDewAdBlocker(announce: false) }
    unpackedInstalledDidChange()
    controller.isolatedProfileExtensionsDidChange()
    // WebKit pages run the same extensions (`WebKitExtensionHost`): they follow (also posted by an account's engine).
    NotificationCenter.default.post(name: .chromiumExtensionsChanged, object: nil)
    // Chrome's own profile matches Personal: at launch the first sync runs before the engine lists anything, and an
    // earlier build left Chrome as its last workspace had it (workspace switches no longer sync). Only when what Dew
    // wants changed (the first listing, an install): Chrome turning one off by itself isn't fought over.
    if model.chromeSyncNeededAfterListChange { Task { await model.syncChromeEnabledState() } }
    writeIcons()
    if let popup, model.info(popup.extensionID) == nil { closePopup() }
    runHeldClick()
    announceNewPermissions()
    keyClashesMayChange(announce: true)
    if model.isInstalledListCurrent { findChromeSignInUsers() }
    sidePanels.extensionsDidChange()
    defer { passwordDefaultMayAsk() }
    guard let id = model.newlyInstalledID, id != previousNew else { return }
    handleNewlyInstalledDefaultCandidate(id)
    // Its grayed icon in the title pill greets it: the top bar shows for that (the icon lets go once it's answered or gone).
    if !model.isDefault(id), let workspace = currentWorkspaceID, pillLayout(in: workspace).ghost == id { holdTopBarForPrompt(true) }
  }

  // MARK: Workspace / tab changes

  /// Workspace switch: docked popups go back to the manager. Chrome's enable state stays: it's Personal's, whichever
  /// workspace is in front.
  func workspaceDidChange() {
    pendingOpen = nil
    closePopup(returnToManager: true)
    sidePanels.activePageDidChange()
    // The new install's greeting is the workspace it came in: the top bar stops waiting for it.
    holdTopBarForPrompt(false)
  }

  /// Main tab changed: the docked popup goes back to the manager; an anchored one closes, and one still being created is
  /// dropped, as is a click held for the engine's list (they act on the old page).
  func activeTabDidChange() {
    pendingOpen = nil
    heldClick = nil
    switch popup?.placement {
    case .side: closePopup(returnToManager: true)
    case .anchored: closePopup()
    default: break
    }
    sidePanels.activePageDidChange()
  }

  /// An extension's popup window opened as a card: the popup hanging from its icon closes, as Chrome's toolbar popup does
  /// when another window takes the focus. A docked one stays (a panel, like Chrome's side panel), and so does one centered
  /// in a mini-window: it's a modal of that window's list, under the new card.
  func extensionWindowDidOpen() {
    if popup?.placement == .anchored { closePopup() }
  }

  /// The main window is closing (a mini-window can keep the app running): the popup hanging from its sidebar goes too.
  func mainWindowWillClose() {
    pendingOpen = nil
    if popup?.placement == .anchored { closePopup() }
  }

  // MARK: Popups

  /// Close if open; else open the popup (hanging from the extension's icon in the sidebar by default;
  /// centered from a mini-window), or run the action for popup-less extensions.
  func togglePopup(_ id: String, placement override: Placement? = nil) {
    // Its pages waiting for the tour after Set Up come instead, the first in front: this activation was for them; the
    // next one opens its pop-up (or runs its action).
    if personOpenedExtension?(id) == true { return }
    if popup?.extensionID == id {
      closePopup(returnToManager: popup?.placement == .side, refocusPage: true)
      return
    }
    guard let info = model.info(id) else {
      // A pin or a tile drawn from the remembered list (`ExtensionsModel.shown`) before the engine has listed it: the
      // click is kept, and runs once the list has it (`installedDidChange`). A second click takes it back, as a second
      // click closes a popup.
      if model.shownInfo(id) != nil {
        heldClick = heldClick?.id == id ? nil : (id, override)
      }
      return
    }
    // Chrome turned it off until its new permissions are accepted: Dew's prompt, wherever it was clicked.
    if info.needsPermissionApproval {
      reviewNewPermissions(id)
      return
    }
    // The popup acts on the current page, in its workspace's profile: an extension off there (the manager shows another
    // profile's) has no copy to open there. The toast's Turn on turns it on in that profile, as the manager does.
    guard model.isActive(id, in: currentWorkspaceID) else {
      let profileID = currentProfileID
      // With Personal alone (reached only when a click held for a remembered pin runs after another Mac turned it
      // off), no profile's name.
      let profile = library?.profile(withID: profileID)?.name ?? "this profile"
      let title = namesProfiles ? "\(info.name) is off in \(profile)" : "\(info.name) is off"
      let turnOn = Toast.Action(title: "Turn on", plain: true) { [weak model] in model?.setOn(id, true, inProfiles: [profileID]) }
      (context as? AppState)?.toasts.post(Toast(id: "extension.offInProfile", title: title,
                                                icon: "puzzlepiece.extension.fill", showsDismissButton: true, action: turnOn))
      return
    }
    // On New Page (no page yet) the click gives it a tab behind it, only once the extension is on in its profile.
    guard let tab = activeBrowser() ?? openTabBehindNewPage() else {
      context.showToast(ToastRequest(title: "Open a page first", subtitle: "\(info.name) acts on the current page.", icon: "puzzlepiece.extension.fill"))
      return
    }
    personUses(id)
    // `openPanelOnActionClick`: the click toggles the extension's side panel (Chrome's toolbar does this first, and the
    // panel is Chromium's on every page).
    if sidePanels.toggleOnAction(id, tab: tab) { return }
    // A WebKit page: the extension's Chromium copy acts on the page's stand-in (Chrome's click, its popup with the
    // stand-in as its current tab), shown over the WebKit page; a page with none yet gets one for the click (a private
    // page, which the click allows the extension on).
    present(id, tab: tab, placement: override) { [weak self, controller] in
      var target: (any BrowserHandle)?
      if #available(macOS 15.4, *), tab is WebKitBrowserHandle {
        target = await WebKitExtensionBridge.shared.clickTarget(for: tab, extension: id)
        // A stand-in made for the click is the first page there is to read the refusals from.
        self?.personUses(id)
        await Task.yield()
      }
      return (try? await controller.openAction(id, for: target ?? tab, presentation: .hosted)) ?? nil
    }
  }

  /// The engine's list came: a click held for an extension it hadn't listed yet (`togglePopup`) runs now if the list has
  /// it, and goes if it doesn't (uninstalled since the last launch).
  private func runHeldClick() {
    guard model.isInstalledListCurrent, let (id, placement) = heldClick else { return }
    heldClick = nil
    if model.info(id) != nil { togglePopup(id, placement: placement) }
  }

  /// The Chromium tab extension `id` acts on for `tab` when `tab` is a WebKit page the bridge serves (its stand-in), else
  /// nil (`tab` itself).
  private func chromiumTab(for tab: any BrowserHandle, _ id: String) -> (any BrowserHandle)? {
    guard #available(macOS 15.4, *), tab is WebKitBrowserHandle else { return nil }
    return WebKitExtensionBridge.shared.chromiumTab(for: tab, extension: id)
  }

  /// The page `tab` is shown as: a stand-in's WebKit page, else `tab`.
  private func shownPage(for tab: any BrowserHandle) -> any BrowserHandle {
    guard #available(macOS 15.4, *), let page = WebKitExtensionBridge.shared.page(standingIn: tab) else { return tab }
    return page
  }

  /// `chrome.action.openPopup()`: shown as a click's popup is, but only where nothing of the person's is in the way
  /// (`ExtensionsModel.allowsRequestedPopup`): it never replaces a popup, one being opened, a modal or a page's question.
  private func popupRequested(_ id: String, tab: any BrowserHandle, open: @escaping @MainActor () async -> (any BrowserHandle)?) -> Bool {
    // A stand-in's popup shows over its WebKit page.
    let tab = shownPage(for: tab)
    // (New Page's own search is the page, not something over it.)
    let modalUp = env.modals.modal != nil && !env.isEmbeddedNewPageSearch(env.modals.modal)
    let allowed = model.allowsRequestedPopup(id, in: currentWorkspaceID, appActive: NSApp.isActive,
                                             pageInFront: activeBrowser() === tab, popupShowing: popup != nil,
                                             popupOpening: pendingOpen != nil, somethingAsked: modalUp || isQuestionShowing())
    guard allowed else { return false }
    present(id, tab: tab, placement: nil, open: open)
    return true
  }

  /// Opens the popup `open` makes for `tab` (nil: the action ran without one) and embeds it.
  private func present(_ id: String, tab: any BrowserHandle, placement override: Placement?,
                       open: @escaping @MainActor () async -> (any BrowserHandle)?) {
    let placement = override ?? (isKeyWindowMiniWindow() ? .center : .anchored)
    let request = UUID()
    pendingOpen = request
    let workspace = currentWorkspaceID
    Task { [weak self] in
      guard let self else { return }
      let handle = await open()
      guard let handle else {  // popup-less: the engine dispatched action.onClicked
        if self.pendingOpen == request { self.pendingOpen = nil }
        return
      }
      // Opened again, closed, or the workspace or page changed while the popup was being created.
      guard self.pendingOpen == request, self.currentWorkspaceID == workspace, self.activeBrowser() === tab else {
        if self.pendingOpen == request { self.pendingOpen = nil }
        handle.close(force: true)
        return
      }
      self.pendingOpen = nil
      if self.popup != nil { self.closePopup() }
      // A docked popup still going after its ‹ Back: its page closes now, the panel on Extensions.
      self.finishBackClose(showManager: true)
      let delegate = ExtensionPopupDelegate(system: self, extensionID: id, page: tab)
      handle.delegate = delegate
      self.popupDelegate = delegate
      self.applyPopupSizeLimits(to: handle, placement: placement)
      self.popup = PopupSession(extensionID: id, placement: placement, workspaceID: workspace, handle: handle)
      self.watchExtensionPageInput()
      if let size = handle.state.preferredContentSize { self.popupContentSizeDidChange(size) }
      self.enter(placement, extensionID: id)
    }
  }

  private func enter(_ placement: Placement, extensionID: String) {
    switch placement {
    case .anchored: holdTopBarShown(true)
    case .side:
      leavingSide = nil
      setSidePopupVisible?(true)
    case .center: env.modals.present(.extensionPopup(extensionID: extensionID))
    }
  }

  /// The anchored popup's room in the window (the page scrolls past it).
  func updatePopupMaxSize(_ size: CGSize) {
    let size = CGSize(width: min(800, size.width.rounded(.down)), height: min(600, (size.height / 10).rounded(.down) * 10))
    guard size != popupMaxSize else { return }
    popupMaxSize = size
    if let popup, popup.placement == .anchored, let handle = popup.handle { applyPopupSizeLimits(to: handle, placement: .anchored) }
  }

  /// The sizes Chromium lays the popup's page out between: hanging from its icon, at least the Workspace Settings
  /// popover's width and within its room in the window; docked or centered, the engine's defaults (their hosts clamp it).
  private func applyPopupSizeLimits(to handle: any BrowserHandle, placement: Placement) {
    guard placement == .anchored else {
      handle.setAutoResize(minimum: CGSize(width: 25, height: 25), maximum: CGSize(width: 800, height: 600))
      return
    }
    let max = popupMaxSize
    handle.setAutoResize(minimum: CGSize(width: min(Self.popupMinWidth, max.width), height: min(25, max.height)), maximum: max)
  }

  /// The popup's (or the side panel's) browser when `responder` is (inside) its web view (keyboard focus: typing in a
  /// popup's field is typing, not shortcuts).
  func popupBrowser(containing responder: NSResponder) -> (any BrowserHandle)? {
    if let panel = sidePanels.browser(containing: responder) { return panel }
    guard let handle = popup?.handle, var view = responder as? NSView else { return nil }
    let root = handle.view
    while true {
      if view === root { return handle }
      guard let parent = view.superview else { return nil }
      view = parent
    }
  }

  /// Whether "Send to side" can dock the popup (the right panel isn't showing a split page).
  var canDockPopup: Bool { setSidePopupVisible != nil && !isRightPanelShowingSplitPage() }

  /// Move the popup between its icon, the right panel and the centered card (the same page: what was typed stays).
  func movePopup(to placement: Placement) {
    guard var session = popup, session.placement != placement else { return }
    if placement == .side && setSidePopupVisible == nil { return }
    let previous = session.placement
    session.placement = placement
    if previous == .side, AnimationPolicy.app.enabled, let handle = session.handle {
      // The right panel slides shut: the side view shows the page as it was there while the page moves on at once.
      let mirror = PageMirror(of: handle.view)
      let leaving = LeavingSidePopup(extensionID: session.extensionID, contentSize: session.contentSize, mirror: mirror)
      leavingSide = leaving
      // Shown where the page is now, under it: there the moment the page leaves, before the side card draws again.
      mirror?.showUnderPage(handle.view)
      // Should no slide start or end (nothing to follow), the side view goes back all the same.
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(Motion.duration(Self.leavingSideTimeout)))
        if self?.leavingSide?.id == leaving.id { self?.endLeavingSide() }
      }
    }
    popup = session
    switch previous {
    case .anchored: holdTopBarShown(false)
    case .side: setSidePopupVisible?(false)
    case .center: if env.modals.modal == .extensionPopup(extensionID: session.extensionID) { env.modals.dismiss() }
    }
    if let handle = session.handle { applyPopupSizeLimits(to: handle, placement: placement) }
    enter(placement, extensionID: session.extensionID)
  }

  /// The shell kept the popup's side view for the slide in `window`'s right panel (`setSidePopupVisible(false)`).
  func holdSide(in window: AnyObject) { leavingSide?.window = window }

  /// The right panel's slide out after the popup left it is over (gone past the edge, opened again, or never started):
  /// the side view goes back from the popup's, the mirror goes with it. `window`: the window whose panel's slide ended
  /// (another window's ends nothing here); nil: whatever happened.
  func endLeavingSide(from window: AnyObject? = nil) {
    guard let leaving = leavingSide, window == nil || leaving.window == nil || leaving.window === window else { return }
    leavingSide = nil
    sideLeft(leaving.window)
  }

  /// Longest the side view keeps the popup that left it, in designed seconds (the slide's own wait is 0.6 s).
  static let leavingSideTimeout: Double = 1

  private func startBackClose(_ session: PopupSession) {
    finishBackClose(showManager: false)
    backClosing = session
    // Keys typed now go to the window, not to the page going out of sight.
    if let page = session.handle?.view, let window = page.window, let responder = window.firstResponder as? NSView,
       responder === page || responder.isDescendant(of: page) {
      window.makeFirstResponder(nil)
    }
    backCloser = SidePopupBackCloser(system: self, window: session.handle?.view.window)
  }

  /// The Extensions list has joined the docked popup's slot (`ExtensionsSideSlot`): the window's next commit holds it.
  func backListJoined() { backCloser?.noteListJoined() }

  /// The ‹ Back in progress ends: its page closes (once), and with `showManager` the panel's kind becomes Extensions.
  func finishBackClose(showManager: Bool) {
    guard let session = backClosing else { return }
    backCloser?.stop()
    backCloser = nil
    backClosing = nil
    closeExtensionPage(session.handle)
    if showManager { _ = sidePopupToManager(true) }
  }

  /// - Parameter refocusPage: give the page back the keyboard (closed with its button or Esc, not by a click elsewhere).
  func closePopup(returnToManager: Bool = false, refocusPage: Bool = false) {
    pendingOpen = nil
    guard let session = popup else { return }
    popup = nil
    popupDelegate = nil
    watchExtensionPageInput()
    // ‹ Back to the manager in the open panel (no close and open: that slid the card out and back): the popup's slot
    // shows the Extensions list over the popup, its page closes once a frame of a commit holding the list was shown,
    // then the kind becomes Extensions (`SidePopupBackCloser`). Taken out first, its page left a committed frame with the
    // popup's header over an empty card.
    if session.placement == .side, returnToManager, sidePopupToManager(false) {
      startBackClose(session)
      return
    }
    closeExtensionPage(session.handle)
    switch session.placement {
    case .anchored:
      holdTopBarShown(false)
      if refocusPage, env.isEmbeddedNewPageSearch(env.modals.modal), let field = CommandBarFieldRegistry.field {
        field.retakeKeyboard()  // over a New Page: back to its search, the caret where it was
      } else if refocusPage, let page = activeBrowser() {
        focusPage(page)
      }
    case .center:
      if env.modals.modal == .extensionPopup(extensionID: session.extensionID) { env.modals.dismiss() }
    case .side:
      setSidePopupVisible?(false)
      if returnToManager, context.chrome.sideView != .extensions { context.toggleSideView(.extensions) }
    }
  }

  func popupContentSizeDidChange(_ size: CGSize) {
    guard var session = popup else { return }
    let size = CGSize(width: min(max(size.width, 50), 800), height: min(max(size.height, 50), 600))
    guard size != session.contentSize else { return }
    session.contentSize = size
    popup = session
  }

  // MARK: Install prompt (Web Store "Add to Dew")

  private func presentInstallPrompt(_ request: any ExtensionInstallRequest) {
    if request.isDeclinedTheme {
      // The engine already declined it (the store's button is back as it was): just say so. A prompt it replaces is
      // answered no as it goes (`modalDidChange`).
      presentThemeNotSupported()
      return
    }
    pendingInstall?.respond(install: false)
    pendingInstall = nil
    if let held = pendingNotWorkingYet {
      pendingNotWorkingYet = nil
      declineInstall(held)
    }
    if request.extensionID == Self.iCloudPasswordsID {
      let route = Self.iCloudPasswordsRoute()
      let card = ICloudPasswords.installCard(route: route, dewKeychainFills: shownDefault(.passwordManager) == ExtensionDefaults.builtIn,
                                             connected: commands.passwords?.usesApplePasswords == true)
      switch card {
      case .prompt: break
      case .notWorkingYet:
        presentNotWorkingYet(request, route: route)
        return
      case .connect, .connected:
        presentApplePasswordsInstead(request, connected: card == .connected)
        return
      }
    }
    showInstallPrompt(request)
  }

  /// Dew's "Add to Dew" prompt for `request` (no prompt waiting: the caller answered it).
  private func showInstallPrompt(_ request: any ExtensionInstallRequest) {
    let icon: IconSpec
    if let data = request.iconPNG {
      let url = iconDirectory.appendingPathComponent("pending-\(request.extensionID).png")
      try? FileManager.default.createDirectory(at: iconDirectory, withIntermediateDirectories: true)
      try? data.write(to: url, options: .atomic)
      icon = .image(url, fallback: "puzzlepiece.extension.fill")
    } else {
      icon = .symbol("puzzlepiece.extension.fill")
    }
    // The prompt this replaces was answered no above. Shown first, then pending, so `modalDidChange` (which sees an
    // install prompt go when this one replaces it) doesn't answer this request.
    env.modals.present(.installExtensionPrompt(extensionName: request.name, icon: icon, isTest: false))
    pendingInstall = request
  }

  // MARK: Extensions that may not work on this Mac

  /// Apple's iCloud Passwords (Chrome Web Store, by Apple Inc.). Its Mac helper starts only for a browser its launch
  /// constraint accepts: one on Apple's list, or, in newer helpers (macOS 26 and later), one with Apple's browser passkey
  /// entitlement, which the release has (`ApplePasswordsHelperRoute`). Where this Mac's helper refuses Dew, or Dew can't
  /// read it, adding the extension shows Dew's card first (`presentNotWorkingYet`); where it accepts Dew and Dew Keychain
  /// fills, Dew Keychain's own Apple Passwords connect is offered instead (`presentApplePasswordsInstead`); with another
  /// password manager the default, the usual prompt (`ICloudPasswords.installCard`). Already installed copies (synced,
  /// from before) and Load unpacked aren't asked about: the connect card asks about those (`ICloudPasswordsAsks`).
  static let iCloudPasswordsID = ICloudPasswords.extensionID
  /// This Mac's helper, read as the extension is added (E2E sets another).
  static var iCloudPasswordsRoute: () -> ApplePasswordsHelperRoute = {
    .current(bundleID: Bundle.main.bundleIdentifier ?? "")
  }
  /// The card's title: the helper refuses Dew, or Dew couldn't tell.
  static func iCloudPasswordsTitle(_ route: ApplePasswordsHelperRoute) -> String {
    route == .refuses ? "iCloud Passwords needs a newer macOS" : "iCloud Passwords may not work on this Mac"
  }
  /// The cards in place of its install prompt where Dew Keychain's own connect works: not connected yet, or connected.
  enum ApplePasswordsInsteadText {
    static func title(connected: Bool) -> String { connected ? "Apple Passwords is already connected" : "Connect Apple Passwords instead?" }
    static func text(connected: Bool) -> String {
      connected ? "Dew Keychain fills from it, so the extension isn't needed." : "Dew Keychain fills your passwords directly, so the extension isn't needed."
    }
  }
  /// Every card held in place of its install prompt: answered no when it goes without a button (`modalDidChange`).
  static let iCloudPasswordsTitles: Set<String> = [iCloudPasswordsTitle(.refuses), iCloudPasswordsTitle(.unknown),
                                                   ApplePasswordsInsteadText.title(connected: false), ApplePasswordsInsteadText.title(connected: true)]

  /// In place of the install prompt for iCloud Passwords where its helper refuses Dew (or may): what to do, and what
  /// works meanwhile. Import passwords opens the import sheet (it opens on Safari & Passwords app) and answers the store
  /// no; Add anyway goes on to the usual prompt;
  /// Cancel, Esc, a click outside or another modal answer no, as the prompt's Cancel does, so the store's button resets
  /// (`modalDidChange`).
  private func presentNotWorkingYet(_ request: any ExtensionInstallRequest, route: ApplePasswordsHelperRoute) {
    let update = route == .refuses ? "Update your Mac in Software Update to use it in Dew." : "If it can't connect, update your Mac in Software Update."
    env.modals.present(.modalAlert(ModalContent(
      title: Self.iCloudPasswordsTitle(route), icon: .symbol("key.fill"),
      text: update + " Meanwhile, Dew Keychain saves your passwords in iCloud Keychain, and you can import the ones in the Passwords app.",
      buttons: [ModalButton(title: "Import passwords", style: .mainAction) { [weak self] in self?.answerNotWorkingYet(.importPasswords) },
                // Neutral, as Cancel (one filled main, design rules C2 and K3), without Esc's key: Esc stays Cancel's.
                ModalButton(title: "Add anyway", style: .cancelAction, shortcutEnabled: false) { [weak self] in
                  self?.answerNotWorkingYet(.addAnyway)
                },
                ModalButton(title: "Cancel", style: .cancelAction) { [weak self] in self?.answerNotWorkingYet(.cancel) }]), large: false))
    pendingNotWorkingYet = request
    pendingOffersConnect = false
  }

  /// In place of the install prompt where Dew Keychain's own Apple Passwords connect works (this Mac's helper accepts
  /// Dew, and Dew Keychain is the default): Connect answers the store no and asks for the code, Add anyway goes on to the
  /// usual prompt (and the cards that would ask about it next stay quiet: the person chose it), and Cancel (Don't add when
  /// connected), Esc, a click outside or another modal answer no, as on the card above.
  private func presentApplePasswordsInstead(_ request: any ExtensionInstallRequest, connected: Bool) {
    typealias Text = ApplePasswordsInsteadText
    // Neutral, as Cancel (one filled main, design rules C2 and K3), without Esc's key: Esc stays Cancel's.
    let addAnyway = ModalButton(title: "Add anyway", style: .cancelAction, shortcutEnabled: false) { [weak self] in
      self?.answerNotWorkingYet(.addAnyway)
    }
    let buttons = connected
      ? [ModalButton(title: "Don't add", style: .mainAction) { [weak self] in self?.answerNotWorkingYet(.cancel) }, addAnyway]
      : [ModalButton(title: "Connect", style: .mainAction) { [weak self] in self?.answerNotWorkingYet(.connect) }, addAnyway,
         ModalButton(title: "Cancel", style: .cancelAction) { [weak self] in self?.answerNotWorkingYet(.cancel) }]
    env.modals.present(.modalAlert(ModalContent(title: Text.title(connected: connected), icon: .symbol("key.fill"),
                                                text: Text.text(connected: connected), buttons: buttons), large: false))
    pendingNotWorkingYet = request
    pendingOffersConnect = true
  }

  enum NotWorkingYetAnswer { case importPasswords, addAnyway, connect, cancel }

  /// The card's buttons (`presentNotWorkingYet`).
  func answerNotWorkingYet(_ answer: NotWorkingYetAnswer) {
    guard let request = pendingNotWorkingYet else { return }
    pendingNotWorkingYet = nil
    switch answer {
    case .addAnyway:
      // Chosen over Dew Keychain's own connect: neither connect card nor Remove asks about it next.
      if pendingOffersConnect {
        for key in [ICloudPasswords.key(.replaceExtension), Self.iCloudPasswordsRemoveKey] { model.notePasswordAppCardDismissed(key) }
      }
      showInstallPrompt(request)
    case .connect:
      env.modals.dismiss()
      declineInstall(request)
      commands.passwords?.connectApplePasswords(then: { [weak self] in
        self?.context.showToast(ToastRequest(title: ICloudPasswordsConnectText.connected, icon: "key.fill", sentiment: .positive))
      })
    case .importPasswords:
      declineInstall(request)
      env.modals.present(.importView(.passwords))
    case .cancel:
      env.modals.dismiss()
      declineInstall(request)
    }
  }

  /// Dew installs no Chrome themes: said for a Web Store theme the engine declined and for a theme's
  /// folder Load unpacked refused. "Change Theme" opens Settings › Appearance scrolled to Dew's Theme row.
  func presentThemeNotSupported() {
    env.modals.present(.modalAlert(ModalContent(
      title: "Not supported", icon: .symbol("paintpalette.fill"), text: "Try Dew's own themes instead.",
      buttons: [ModalButton(title: "Change Theme", style: .mainAction) { [env] in
        env.settingsScrollTarget = "settings.theme"
        env.modals.present(.accountPreferences(.appearance))
      },
                ModalButton(title: "OK", style: .cancelAction) { [env] in env.modals.dismiss() }]), large: false))
  }

  /// "All profiles" / "Only <profile>" (or "Add", with one profile) / "Cancel".
  func answerInstall(_ target: ExtensionInstallTarget?) {
    guard let request = pendingInstall else { return }
    // An outside agent's click or Return accepts nothing: the prompt stays up for the person (`OutsideAgentAccess`).
    if target != nil, let refusal = OutsideAgentAccess.extensionTrustRefusal(.install, outsideAgent: AgentInput.outsideAgentActive) {
      AgentInput.refused = refusal
      return
    }
    pendingInstall = nil
    env.modals.dismiss()
    if let target {
      // Installing the chosen default password manager / ad blocker: on in every profile, whichever button.
      model.expectInstall(request.extensionID, target: pendingDefaultIDs.contains(request.extensionID) ? .everywhere : target)
      request.respond(install: true)
      // That one was installed, never which (docs/analytics.md).
      Analytics.capture(.extensionInstalled)
    } else {
      declineInstall(request)
    }
  }

  /// No to an install: one picked as the default stops waiting for it (the default stays as it was).
  private func declineInstall(_ request: any ExtensionInstallRequest) {
    pendingDefaultIDs.remove(request.extensionID)
    model.cancelExpectedInstall(request.extensionID)
    request.respond(install: false)
  }

  // MARK: New permissions (an update Chrome turned off)

  /// Shows Dew's prompt for an extension Chrome turned off until its new permissions are accepted (Chrome's own bubble
  /// and dialog never show). `activate`: asked from its Off tile, so "Allow" also turns it on in that profile.
  func reviewNewPermissions(_ id: String, activate: Bool = false) {
    guard model.info(id)?.needsPermissionApproval == true else { return }
    if popup?.extensionID == id { closePopup() }
    permissionsPromptActivates = activate
    env.modals.present(.extensionPermissionsPrompt(extensionID: id))
  }

  /// An extension the user has on that an update turned off (its new permissions need their OK) is said once per launch
  /// and version, wherever they are: its icon is grayed with a "!" only where it shows (pinned, the manager).
  private func announceNewPermissions() {
    for info in model.needingPermissionApproval {
      let key = "\(info.id)@\(info.version)"
      guard !announcedNewPermissions.contains(key), model.isActive(info.id, in: currentWorkspaceID) else { continue }
      announcedNewPermissions.insert(key)
      let shortcut = env.shortcuts.displayShortcut(for: .toggleExtensionsManager)
      context.showToast(ToastRequest(id: "extension.newPermissions.\(info.id)", title: "\(info.name) is off",
                                     subtitle: "Its update needs your OK.", icon: "exclamationmark.circle.fill",
                                     shortcut: shortcut, shortcutText: shortcut == nil ? nil : "Review in Extensions"))
    }
  }

  /// "Allow and turn on" (`allow`) / "Remove" (`remove`) / "Not now" (neither). `version`: the version whose permissions
  /// the prompt showed; an update since then is refused, never granted unseen.
  func answerNewPermissions(_ id: String, allow: Bool, remove: Bool = false, version: String? = nil) {
    // An outside agent's Allow accepts nothing, as an install's: the prompt stays up for the person (`OutsideAgentAccess`).
    if allow, let refusal = OutsideAgentAccess.extensionTrustRefusal(.newPermissions, outsideAgent: AgentInput.outsideAgentActive) {
      AgentInput.refused = refusal
      return
    }
    if env.modals.modal == .extensionPermissionsPrompt(extensionID: id) { env.modals.dismiss() }
    guard let info = model.info(id) else { return }
    if remove {
      uninstall(id)
      return
    }
    guard allow else { return }
    let profile = managerProfileID ?? currentProfileID
    let activate = permissionsPromptActivates
    Task {
      do {
        try await model.acceptNewPermissions(id, version: version, inProfile: profile, activate: activate)
        context.showToast(ToastRequest(title: "\(info.name) is on", icon: "checkmark.circle.fill", sentiment: .positive))
      } catch {
        context.showToast(ToastRequest(title: "Couldn't turn on \(info.name)", subtitle: "Try again.",
                                       icon: "exclamationmark.triangle.fill", importance: .critical, sentiment: .negative))
      }
    }
  }

  // MARK: An extension's own requests (Chrome's confirmations)

  /// Shows Dew's prompt for an extension's request (queued behind one on screen); an import's own requests come here too.
  func presentExtensionPrompt(_ request: any ExtensionPromptRequest) {
    request.onEnd = { [weak self, weak request] in
      guard let self, let request else { return }
      self.queuedPrompts.removeAll { $0 === request }
      if self.pendingPrompt === request { self.finishExtensionPrompt() }
    }
    if pendingPrompt != nil {
      queuedPrompts.append(request)
      return
    }
    pendingPrompt = request
    promptSerial += 1
    promptShownAt = Date()
    env.modals.present(.extensionRequestPrompt(extensionName: request.extensionName, request: promptSerial))
  }

  /// Allow / Remove / Reload (`allow`) or Deny / Keep / Not now; Esc and a click outside answer no (`modalDidChange`). The prompt comes on
  /// its own, so a yes within a double-click interval of it appearing is ignored (a click or ⏎ meant for the page, as
  /// Chrome's own input protection does).
  /// What an agent's click on an extension's request hears (`AgentInput.refused`): its Allow, or Remove on its asking
  /// to remove itself.
  static let promptPersonOnly = "Only you can allow what an extension asks for."
  static let removalPersonOnly = "Only you can remove an extension."

  func answerExtensionPrompt(allow: Bool) {
    guard let request = pendingPrompt else { return }
    // The person's alone: an agent's `dew ui click` on Allow (after its press on the extension's own page asked) is
    // refused; turning it down is anyone's. Reload only reloads the page, as anyone can: an agent's is kept.
    if allow, request.kind != .reload,
       AgentInput.refuse(request.kind == .removal ? Self.removalPersonOnly : Self.promptPersonOnly) { return }
    if allow, Date().timeIntervalSince(promptShownAt) < max(0.5, NSEvent.doubleClickInterval) { return }
    // Removing: Dew's own uninstall when Dew lists it, so it leaves every profile's workspaces too (Chrome's would remove
    // only this profile's copy, which the profile sync installs again). Chrome hears no.
    if allow, request.kind == .removal, let id = request.extensionID, let info = model.info(id) {
      request.respond(allow: false)
      finishExtensionPrompt()
      performUninstall(info)
      return
    }
    request.respond(allow: allow)
    finishExtensionPrompt()
    // A permission granted at run time: Dew's list (what the extension reaches, `AgentSite.reachesOtherSites`) catches up.
    if allow, request.kind == .permissions { Task { [weak self] in await self?.controller.refresh() } }
  }

  private func finishExtensionPrompt() {
    let shown = pendingPrompt.map { Modal.extensionRequestPrompt(extensionName: $0.extensionName, request: promptSerial) }
    pendingPrompt = nil
    if let shown, env.modals.modal == shown { env.modals.dismiss() }
    if !queuedPrompts.isEmpty {
      presentExtensionPrompt(queuedPrompts.removeFirst())
    } else if let id = popupUnderPrompt {
      // The centered popup it came from (a mini-window's) comes back, with its page as it was.
      popupUnderPrompt = nil
      if popup?.extensionID == id, popup?.placement == .center {
        if env.modals.modal == nil {
          env.modals.present(.extensionPopup(extensionID: id))
        } else {
          closePopup()  // another modal took over: the popup it can't come back over goes, rather than stay open unseen
        }
      }
    }
  }

  // MARK: Unpacked

  func loadUnpacked() {
    let panel = NSOpenPanel()
    panel.title = "Load an unpacked extension"
    panel.message = "Choose the folder with the extension's manifest.json."
    panel.prompt = "Load"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task { await loadUnpacked(at: url) }
  }

  /// Loads the unpacked extension in `url`, or says why Chrome couldn't (each failure its own reason, never a generic
  /// "Something went wrong").
  func loadUnpacked(at url: URL) async {
    do {
      let id = try await controller.loadUnpacked(at: url)
      model.reloadInstalled()
      model.newlyInstalledID = id
      installedDidChange()
    } catch is ThemeNotSupportedError {
      presentThemeNotSupported()
    } catch {
      env.modals.present(.modalAlert(ModalContent(title: "Couldn't load the extension", icon: .symbol("exclamationmark.triangle.fill"),
                                                  text: Self.unpackedLoadFailure(error)), large: false))
    }
  }

  /// Chrome's reason (the manifest's problem, in its words); the engine's own errors aren't worth showing.
  nonisolated static func unpackedLoadFailure(_ error: any Error) -> String {
    let reason = "\(error)".trimmingCharacters(in: .whitespacesAndNewlines)
    let engineErrors = ["", "load failed", "engine gone", "extension management unavailable"]
    guard !engineErrors.contains(reason) else { return "Choose the folder with its manifest.json, then try again." }
    return reason.hasSuffix(".") ? reason : reason + "."
  }

  // MARK: Actions used by the views

  func openOptions(_ id: String) {
    guard let url = model.info(id)?.optionsURL else { return }
    context.createTab(url: url, options: TabOpenOptions())
  }

  /// Whether an extension's menus offer Details: where Chromium has a page for it. Not in a private workspace, where it
  /// won't open one, and on a profile other than Personal (the page in front's, `currentProfileID`) only while the
  /// extension is on there: the profile gets its copy then (`isolatedProfileExtensions`), and without one Chromium shows
  /// its whole list.
  func offersDetails(_ id: String) -> Bool {
    guard let workspace = workspace(currentWorkspaceID), !workspace.isPrivate else { return false }
    let profile = currentProfileID
    guard profile != BrowserProfile.personalID else { return true }
    return model.isolatedProfileExtensionIDs(forProfile: profile).contains(id)
  }

  /// Chromium's own page for the extension, with the switches Dew's list doesn't have (site access, Allow User Scripts,
  /// file addresses): the copy in the current workspace's profile.
  func openDetails(_ id: String) {
    guard offersDetails(id), let url = URL(string: "dew://extensions/?id=\(id)") else { return }
    context.createTab(url: url, options: TabOpenOptions())
  }

  func openWebStore() {
    context.createTab(url: URL(string: "https://chromewebstore.google.com/category/extensions")!, options: TabOpenOptions())
  }

  func toggleManager() { env.run(.toggleExtensionsManager) }

  func workspace(_ id: UUID?) -> WorkspaceSummary? { id.flatMap { id in context.workspaces.first { $0.id == id } } }

}

extension ExtensionsSystem: ExtensionCommandHandling {
  var activeExtensionSummaries: [ExtensionSummary] {
    model.activeExtensions(in: currentWorkspaceID).map { info in
      ExtensionSummary(id: info.id, name: info.name, iconURL: iconFileURL(info.id), hasPopup: info.hasPopup)
    }
  }

  func toggleExtensionPopup(_ extensionID: String) { togglePopup(extensionID) }

  /// The page in front's profile has the keys (a separate-cookies workspace has its own); an extension off in this
  /// workspace is off in Chrome too, so its key does nothing, as there. Kept between key presses until something they're
  /// made from changes (`ExtensionActionShortcutCache`).
  var actionShortcuts: [ExtensionActionShortcut] {
    guard let tab = activeBrowser() else { return [] }
    let workspace = currentWorkspaceID
    let inputs = ExtensionActionShortcutCache.Inputs(workspace: workspace, modelRevision: model.revision,
                                                     keyBindingsRevision: controller.keyBindingsRevision)
    return actionShortcutCache.shortcuts(page: tab, inputs: inputs) { [model, controller] in
      let shortcuts = controller.actionShortcuts(for: tab)
      guard !shortcuts.isEmpty else { return [] }
      return shortcuts.filter { model.isActive($0.extensionID, in: workspace) }
    }
  }

  func importUnpackedExtension() { loadUnpacked() }

  var unpackedExtensionsFound: Int { unpackedRecord.entries.count }
  var unpackedExtensionsToAdd: Int { unpackedToAdd }

  var defaultPasswordManagerExtensionID: String? {
    let id = currentPasswordManager
    guard id != ExtensionDefaults.builtIn, id != ExtensionDefaults.off, model.isActive(id, in: currentWorkspaceID) else { return nil }
    return id
  }

  func modalDidChange(from oldValue: Modal?, to newValue: Modal?) {
    // The Web Store install prompt left unanswered (Esc, a click outside, another modal): no. Kept waiting, the store's
    // request never ended and its "Add to Dew" button hung until the next install.
    if case .installExtensionPrompt = oldValue, newValue != oldValue, let request = pendingInstall {
      pendingInstall = nil
      declineInstall(request)
    }
    // The iCloud Passwords card left without a button (another modal over it): no, as its Cancel.
    if case .modalAlert(let content, _) = oldValue, Self.iCloudPasswordsTitles.contains(content.title), newValue != oldValue,
       let request = pendingNotWorkingYet {
      pendingNotWorkingYet = nil
      declineInstall(request)
    }
    // The extension's request left unanswered (Esc, a click outside, another modal): no. One of Dew's own installs'
    // prompts takes it as no answer instead (asked again later).
    if case .extensionRequestPrompt = oldValue, newValue != oldValue, let request = pendingPrompt {
      if let unanswered = request as? any UnansweredPromptHandling {
        unanswered.closedUnanswered()
        finishExtensionPrompt()
      } else {
        answerExtensionPrompt(allow: false)
      }
    }
    guard case .extensionPopup(let id) = oldValue, newValue != oldValue, let session = popup, session.extensionID == id,
          session.placement == .center else { return }
    if case .extensionRequestPrompt = newValue {
      popupUnderPrompt = id
      return
    }
    popup = nil
    popupDelegate = nil
    closeExtensionPage(session.handle)
  }

  /// An extension's page Dew shows (its popup, its side panel) closes, and the questions it asked with it.
  func closeExtensionPage(_ handle: (any BrowserHandle)?) {
    guard let handle else { return }
    extensionPageClosed(handle)
    handle.close(force: true)
  }
}

/// Popup page lifecycle: `window.close()` closes the card, links open as Dew tabs, content size drives the card.
@MainActor
final class ExtensionPopupDelegate: BrowserHandleDelegate {
  weak var system: ExtensionsSystem?
  let extensionID: String
  /// The page the popup acts on (the page in front when it opened).
  weak var page: (any BrowserHandle)?
  /// Chromium's auto-resize reported a size: it follows the page live, the script measurement isn't needed.
  private var autoSized = false
  /// Itself, from the first window its page opens until its browser closed: Dew lets go of it as it closes the popup, and
  /// a window Chromium was still making then arrives after that.
  private var keptForWindows: ExtensionPopupDelegate?

  init(system: ExtensionsSystem, extensionID: String, page: any BrowserHandle) {
    self.system = system
    self.extensionID = extensionID
    self.page = page
  }

  /// The camera or microphone (a recorder asking from its popup): Dew's card on the page, as Chrome asks over the popup.
  func browser(_ browser: any BrowserHandle, requestsMediaCapture request: any MediaCaptureRequest) {
    guard let system, isShown(browser) else { request.respond(allowed: [], remember: false); return }
    system.askMediaCapture(request, browser, page)
  }

  func browserDidUpdateState(_ browser: any BrowserHandle, changed: BrowserState.Fields) {
    if changed.contains(.preferredSize), let size = browser.state.preferredContentSize {
      autoSized = true
      if isShown(browser) { system?.popupContentSizeDidChange(size) }
    }
    guard changed.contains(.loading), !browser.state.isLoading, !autoSized else { return }
    measure(browser)
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 300_000_000)
      self?.measure(browser)
    }
  }

  private func measure(_ browser: any BrowserHandle) {
    Task { @MainActor [weak self] in
      guard self?.autoSized == false else { return }
      let script = "[Math.ceil(document.documentElement.scrollWidth), Math.ceil(document.documentElement.scrollHeight)]"
      guard let json = try? await browser.evaluateJavaScript(script),
            let array = try? JSONDecoder().decode([Double].self, from: Data(json.utf8)), array.count == 2 else { return }
      // Chromium's size may have come in meanwhile, or the popup closed.
      guard let self, !self.autoSized, let system = self.system, system.popup?.handle === browser else { return }
      system.popupContentSizeDidChange(CGSize(width: array[0], height: array[1]))
    }
  }

  func browserDidRequestClose(_ browser: any BrowserHandle) {
    if isShown(browser) { system?.closePopup(returnToManager: true, refocusPage: true) }
  }

  /// Its extension reloaded, or was turned off or removed: the popup closes, as in Chrome.
  func browser(_ browser: any BrowserHandle, pageLostItsExtension id: String) -> Bool {
    guard isShown(browser) else { return false }
    browserDidRequestClose(browser)
    return true
  }

  func browserDidClose(_ browser: any BrowserHandle) { keptForWindows = nil }

  /// Its popup is still the one open (closed, another may be by now).
  private func isShown(_ browser: any BrowserHandle) -> Bool { system?.popup?.handle === browser }

  /// The popup's keys go to Dew as a page's do: a ⌘ key its field didn't take reaches the Edit menu (⌘A, ⌘C, ⌘X, ⌘V, ⌘Z,
  /// ⇧⌘Z), which nothing else hands it to (`KeyboardMonitor.handleEngineKeyEvent`), or runs Dew's shortcut; one that
  /// takes the keyboard elsewhere (⌘L's address, ⌘F's find bar) leaves the popover open. The popover closes on an Esc its
  /// page passed on, as Chrome's popup does. The centered popup is its window's modal: only the Edit menu's own items take
  /// its keys, nothing behind it.
  func browser(_ browser: any BrowserHandle, handleKeyEvent event: NSEvent, isPreDispatch: Bool) -> Bool {
    guard let system, system.popup?.handle === browser else { return false }
    let commands = system.commands
    switch system.popup?.placement {
    case .center?:
      return commands.monitor.handleEditMenuKeyEvent(event, isPreDispatch: isPreDispatch)
    case .anchored? where !isPreDispatch && event.type == .keyDown && event.keyCode == 53:
      guard system.escapeToPopupPage == event.timestamp else { return false }
      system.escapeToPopupPage = nil
      system.closePopup(refocusPage: true)
      return true
    default:
      return commands.handleEngineKeyEvent(event, isPreDispatch: isPreDispatch)
    }
  }

  func browser(_ browser: any BrowserHandle, willOpen url: URL?, disposition: OpenDisposition, features: PopupFeatures, userGesture: Bool) -> OpenDecision {
    guard let system, isShown(browser) else { return .block }  // closed by Dew: only windows it opened before that still come
    if system.runtime?.keepsWindow(openedBy: browser, over: system.activeBrowser() ?? page, url: url, disposition: disposition) == true {
      keptForWindows = self
      system.chromeOnlySignIns.pageOpened(by: extensionID)
      return .allow
    }
    guard let url else { return .block }
    system.chromeOnlySignIns.pageOpened(by: extensionID)
    if let runtime = system.runtime, TabRuntime.opensExtensionLink(url, disposition: disposition) {
      let over = system.activeBrowser() ?? page
      // Pointer action: link-command-click
      // A page behind leaves the popup open, for more links, as Chrome's does. A ⇧-clicked one may go where the popup is
      // (the right panel) or under it (a centered one is its window's modal): gone first.
      if disposition != .newBackgroundTab { system.closePopup() }
      runtime.openExtensionLink(url, disposition: disposition, over: over)
      return .handled
    }
    // Other links from a popup open as a Dew tab in the current workspace and the popup closes.
    system.context.createTab(url: url, options: TabOpenOptions())
    system.closePopup()
    return .handled
  }

  /// Its page may close itself in the turn it opens a window, before Dew has it: the window stays.
  func browserKeepsOpenedWindowsWhenClosed(_ browser: any BrowserHandle) -> Bool { true }

  /// The popup closes once its window is there, never while Chromium is still making it.
  func browser(_ browser: any BrowserHandle, didOpenChild child: any BrowserHandle, disposition: OpenDisposition, features: PopupFeatures) {
    guard let system, let runtime = system.runtime else { child.close(force: true); return }
    guard isShown(browser) else {
      // Dew closed the popup before its window came. A private page's or another profile's goes when that page has: it
      // would open a private workspace, or land in another one.
      if browser.profile != .shared, page.flatMap(runtime.askingTab(for:)) == nil {
        child.close(force: true)
      } else {
        runtime.extensionPageOpened(child, disposition: disposition, features: features)
      }
      return
    }
    // A centered popup is its window's modal: gone first, or the new card would cover it and it would stay, empty.
    if system.popup?.placement == .center { system.closePopup() }
    runtime.extensionPageOpened(child, disposition: disposition, features: features)
    if isShown(browser) { system.closePopup() }
  }
}

/// Returns a launch-prefetched `ExtensionSettings` once on initial `load()`, then delegates all subsequent reads and
/// writes directly to `JSONFileExtensionSettingsPersistence`.
private final class PrefetchedExtensionSettingsPersistence: ExtensionSettingsPersistence, @unchecked Sendable {
  private let lock = NSLock()
  private var preloaded: ExtensionSettings??
  private let backing: JSONFileExtensionSettingsPersistence

  init(preloaded: ExtensionSettings?, backing: JSONFileExtensionSettingsPersistence) {
    self.preloaded = .some(preloaded)
    self.backing = backing
  }

  func load() -> ExtensionSettings? {
    lock.lock()
    if let cached = preloaded {
      preloaded = nil
      lock.unlock()
      return cached
    }
    lock.unlock()
    return backing.load()
  }

  func save(_ settings: ExtensionSettings) {
    lock.lock()
    preloaded = nil
    lock.unlock()
    backing.save(settings)
  }
}

/// A docked extension popup going after its ‹ Back (`ExtensionsSystem.closePopup(returnToManager:)`): the popup's own
/// slot shows the Extensions list over the popup, which stays in the window at opacity 0 with its page. The first Core
/// Animation commit that holds the list (an observer right after CA's, which is at 2,000,000; this doesn't wake the run
/// loop) starts the window's display link; its first frame composed after that commit closes the page and makes the
/// panel's kind Extensions (`ExtensionsSystem.finishBackClose`). A link's `timestamp` is when the frame last shown went
/// up, composed during the refresh before it (`duration`): one that started after the commit went to the render server
/// shows the list. Capped at 1 s (counted in `capped` and logged): the page is never left open.
///
/// Why: when a page's view leaves its window, Chromium commits the window's Core Animation on the spot, with whatever
/// the window holds: taken out mid-update, the page left a committed frame with the popup's header over an empty card.
/// And a closed page goes white at once, on its own layers, while the window's commit with the list can reach the
/// screen a refresh later: the header over a white box.
@MainActor
final class SidePopupBackCloser: NSObject {
  /// Backs the cap ended with the window still up (no frame with the list within 1 s): for tests, and logged.
  private(set) static var capped = 0
  static let cap: TimeInterval = 1
  private static let log = Logger(subsystem: "com.dewbrowser.macos", category: "extensions")
  private weak var system: ExtensionsSystem?
  private weak var window: NSWindow?
  /// The list has joined the popup's slot: the window's next commit holds it.
  private var listJoined = false
  /// When the commit that held the list went to the render server (media time).
  private var committedAt: CFTimeInterval?
  private var observer: CFRunLoopObserver?
  private var link: CADisplayLink?
  private var timer: Timer?

  init(system: ExtensionsSystem, window: NSWindow?) {
    self.system = system
    self.window = window
    super.init()
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.committed() }
    }
    self.observer = observer
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    let timer = Timer(timeInterval: Self.cap, repeats: false) { [weak self] _ in
      MainActor.assumeIsolated { self?.capReached() }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  /// The list is in the popup's slot (in this update, before the window's commit).
  func noteListJoined() { listJoined = true }

  private func committed() {
    guard listJoined, committedAt == nil else { return }
    committedAt = CACurrentMediaTime()
    if let observer { CFRunLoopObserverInvalidate(observer) }
    observer = nil
    // Off screen (no display to show it): nothing to wait for.
    guard let window, window.screen != nil else { return close() }
    // On the display's frames, in every run loop mode (a menu or a drag may be tracking).
    let link = window.displayLink(target: self, selector: #selector(frame(_:)))
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  @objc private func frame(_ link: CADisplayLink) {
    guard let committedAt, link.timestamp - link.duration >= committedAt else { return }
    close()
  }

  private func capReached() {
    if window?.isVisible == true {
      Self.capped += 1
      Self.log.notice("docked popup's ‹ Back: page closed by the 1 s cap, no frame with the list shown")
    } else {
      Self.log.notice("docked popup's ‹ Back: its window went away; page closed at the 1 s cap")
    }
    close()
  }

  /// Closes the page and shows the manager; `finishBackClose` stops this, and does it once.
  private func close() { system?.finishBackClose(showManager: true) }

  func stop() {
    if let observer { CFRunLoopObserverInvalidate(observer) }
    observer = nil
    link?.invalidate()
    link = nil
    timer?.invalidate()
    timer = nil
  }
}
