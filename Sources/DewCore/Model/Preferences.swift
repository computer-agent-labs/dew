import Foundation
import Observation

/// User preferences, stored as native plist values in an injected `UserDefaults` under camelCase keys (`Keys`: most
/// keep their original names; the few renamed move from them at launch, `moveLegacyKeys`).
///
/// Every `AppPreference` maps to a property here (`bool(_:)` / `setBool(_:_:)` are exhaustive): a preference can't be
/// stored without the app being able to read it.
///
/// Each account has its own (`defaults` is the account's settings, in its folder).
@MainActor
@Observable
public final class Preferences {
  @ObservationIgnored private let defaults: UserDefaults
  /// The settings store these preferences are kept in (the open account's): features keep their own small records beside
  /// them (`WebKitRouting`'s saved failures and once-only notes).
  public var store: UserDefaults { defaults }

  public var colorScheme: ColorSchemeSetting { didSet { defaults.set(colorScheme.rawValue, forKey: Keys.colorScheme) } }
  /// The Custom theme's colours (the theme picker), kept when another theme is picked so going back finds them.
  public var customTheme: CustomTheme {
    didSet { if let data = try? JSONEncoder().encode(customTheme) { defaults.set(data, forKey: Keys.customTheme) } }
  }
  /// "Allow Animations" (default on).
  public var enableAnimations: Bool { didSet { defaults.set(enableAnimations, forKey: Keys.enableAnimations) } }
  /// Pinned tabs are kept ahead of unpinned ones within each sibling group (default off). Only while Classic sidebar is on:
  /// otherwise the Pinned section does it (`PinnedSection`).
  public var orderedPinnedTabList: Bool { didSet { defaults.set(orderedPinnedTabList, forKey: Keys.orderedPinnedTabList) } }
  /// "Only Color Loaded Page Icons" (Advanced): unloaded tabs render faded, desaturated favicons (default on).
  public var onlyColorLoadedTabIcons: Bool { didSet { defaults.set(onlyColorLoadedTabIcons, forKey: Keys.onlyColorLoadedTabIcons) } }
  public var enableAutomaticPageSuspension: Bool { didSet { defaults.set(enableAutomaticPageSuspension, forKey: Keys.enableAutomaticPageSuspension) } }
  /// Settings › Advanced "Unload after": how long a page you left stays loaded before automatic suspension frees it
  /// (`PageUnloadDelay`; unless picked, 12 hours, or 1 hour on a Mac with 8 GB or less). This Mac's own, as the switch is.
  public var pageUnloadDelay: PageUnloadDelay { didSet { defaults.set(pageUnloadDelay.rawValue, forKey: Keys.pageUnloadDelay) } }
  /// Settings › Advanced › Performance: preload top Lazy Search website matches in Dew's hidden spare browser while
  /// typing (default on; always off in private browsing).
  public var preloadTopSites: Bool { didSet { defaults.set(preloadTopSites, forKey: Keys.preloadTopSites) } }
  /// Title bar shows the URL instead of the page title.
  public var showURLInTitleBar: Bool { didSet { defaults.set(showURLInTitleBar, forKey: Keys.showURLInTitleBar) } }
  /// "Always show top bar" unchecked.
  public var enableAutoHideTopBar: Bool { didSet { defaults.set(enableAutoHideTopBar, forKey: Keys.enableAutoHideTopBar) } }
  /// "Reduce informational hints" (default off): fewer toasts and shortcut hints.
  public var reduceHints: Bool { didSet { defaults.set(reduceHints, forKey: Keys.reduceHints) } }
  /// "Page previews" (default on): resting the pointer on a page's row in the sidebar shows its card (`PageHoverCard`);
  /// off, the row shows a cut-off title's tooltip instead, as before.
  public var pagePreviews: Bool { didSet { defaults.set(pagePreviews, forKey: Keys.pagePreviews) } }
  /// "Dew is here" in Mission Control (default off): with "Group windows by application" off, Dew's windows show its icon
  /// and "Dew is here" while Mission Control is open (`MissionControlOverlays`). This Mac's only, as Mission Control is.
  public var missionControlOverlay: Bool { didSet { defaults.set(missionControlOverlay, forKey: Keys.missionControlOverlay) } }
  /// "Preview URL": hovering a link shows its address (default off).
  public var showLinksOnHover: Bool { didSet { defaults.set(showLinksOnHover, forKey: Keys.showLinksOnHover) } }
  public var automaticPageWidthFit: Bool {
    didSet {
      defaults.set(automaticPageWidthFit, forKey: Keys.automaticPageWidthFit)
      if oldValue != automaticPageWidthFit { onAutomaticPageWidthFitChange?() }
    }
  }
  @ObservationIgnored public var onAutomaticPageWidthFitChange: (() -> Void)?
  /// "File download location": the folder downloads are saved to, or `nil` for "Ask me first". The default is the
  /// user's Downloads folder; "Ask me first" is stored as an empty path.
  public var downloadsFolder: URL? { didSet { defaults.set(downloadsFolder?.path ?? "", forKey: Keys.downloadsFolder) } }
  /// Settings › Advanced › Experimental › "Classic sidebar": on, the sidebar stays as it was before
  /// the changes still being tried out (`enableWorkspaceRow`); off brings them in. Its default is
  /// `classicSidebarDefault` (off for a new account in the app). It replaces an earlier
  /// "Workspace row" switch: a Mac that had that on comes in with this off (`moveLegacyKeys`).
  /// Only an account with the switch (`classicSidebarShown`) has it on; for everyone else it reads off and setting it
  /// does nothing.
  public var classicSidebar: Bool {
    get { classicSidebarShown && classicSidebarChoice }
    set {
      guard classicSidebarShown else {
        if newValue { Self.droppedClassicSidebarOns += 1 }
        return
      }
      classicSidebarChoice = newValue
    }
  }
  /// How many times Classic sidebar was turned on while its switch was hidden, which does nothing. E2E fails the test
  /// that did it (`E2ERunner`): a test of the old sidebar shows the switch first, or it tests the new one. Not stored.
  public private(set) static var droppedClassicSidebarOns = 0
  /// A switch as settings sync carries it: Classic sidebar's stored choice, kept while hidden (a Mac without the switch
  /// neither sends its off nor drops another Mac's choice); every other switch as it reads.
  public func syncedBool(_ key: AppPreference) -> Bool { key == .classicSidebar ? classicSidebarChoice : bool(key) }
  public func setSyncedBool(_ key: AppPreference, _ value: Bool) {
    if key == .classicSidebar { classicSidebarChoice = value } else { setBool(key, value) }
  }
  /// The switch as stored: the choice of an account that has it.
  private var classicSidebarChoice: Bool {
    didSet {
      defaults.set(classicSidebarChoice, forKey: Keys.classicSidebar)
      if classicSidebarChoice != oldValue, classicSidebarShown { onClassicSidebarChange?() }
    }
  }
  /// The account has Classic sidebar's switch (through the server's test cohorts, `DewFlag.classicSidebar`). Without
  /// it the switch is hidden and Classic sidebar off, whatever is stored, so
  /// adding someone to the cohort later gives them their own choice back. The app sets it from the signed-in account
  /// (`classicSidebarShownDefault` at launch, then every check-in); not stored.
  public var classicSidebarShown: Bool {
    didSet { if classicSidebarShown != oldValue, classicSidebarChoice { onClassicSidebarChange?() } }
  }
  /// `classicSidebarShown` when a `Preferences` is made. The app sets it from the cached account at launch; hidden
  /// otherwise, as for an account without the flag: automated runs and tests that try the switch show it themselves.
  public static var classicSidebarShownDefault = false
  /// Told of every flip, however it's made (Settings, `dew settings`, a test setting `enableWorkspaceRow`, the account
  /// gaining or losing the switch): the app switches the Pinned section with it (`AppServices.pinnedSectionSwitched`).
  @ObservationIgnored public var onClassicSidebarChange: (() -> Void)?
  /// Classic sidebar when nothing is stored: off, as a new account has it (`AppServices` also keeps someone who already
  /// used Dew before the switch on the sidebar they have). Automated runs and tests about the old sidebar turn it on.
  public static var classicSidebarDefault = false
  /// The workspace row, with Classic sidebar off: the sidebar's workspace column gives way to a row of
  /// workspaces that drops under the workspace's title on hover or while ⌘ is held (`WorkspaceRowController`).
  public var enableWorkspaceRow: Bool {
    get { !classicSidebar }
    set { classicSidebar = !newValue }
  }
  /// The sidebar's Pinned section, with Classic sidebar off. Observable like the switch; a flip also reaches
  /// `AppState.preferenceDidChange(.classicSidebar)`.
  public var pinnedSectionEnabled: Bool { pinnedSectionForTests ?? !classicSidebar }
  /// E2E only: the Pinned section on or off whatever the switch says (nil: the switch decides), so the sidebar suites
  /// try it with the workspace column, as they did before the switch brought the workspace row in with it. Not stored.
  public var pinnedSectionForTests: Bool? = nil {
    didSet { if pinnedSectionForTests != oldValue { onClassicSidebarChange?() } }
  }
  /// The same from `defaults` before a `Preferences` is made (the library loads first, and its tidy-up must know):
  /// off without the switch (`classicSidebarShownDefault`); else the switch, else the workspace row's switch it took
  /// over, else the default.
  public static func pinnedSectionEnabled(in defaults: UserDefaults) -> Bool {
    guard classicSidebarShownDefault else { return true }
    if let classic = defaults.object(forKey: Keys.classicSidebar) as? Bool { return !classic }
    if let row = defaults.object(forKey: Keys.legacyWorkspaceRow) as? Bool { return row }
    return !classicSidebarDefault
  }
  /// Classic sidebar's title in Settings, Settings search and Help's directions: "Classic sidebar", or the build's own
  /// (Info.plist `DewClassicSidebarTitle`, from `DEW_CLASSIC_SIDEBAR_TITLE`), which official builds set so the flagged
  /// accounts see the switch under the name they know it by.
  public static func classicSidebarTitle(info: [String: Any]? = Bundle.main.infoDictionary) -> String {
    AppVersion.value("DewClassicSidebarTitle", in: info) ?? "Classic sidebar"
  }
  /// The app's own launches (`AppServices`), before a `Preferences` is made: Classic sidebar is off for a new account
  /// (the Pinned section and the workspace row come with it), and its switch is only the accounts' with the flag
  /// (`DewFlag.classicSidebar`), from the account as the Mac last stored it (`flags`) until the check-in says
  /// (`BackendWiring`). Flags not known yet: shown, so a sidebar kept as it was isn't rearranged before the check-in.
  /// With nothing stored, someone who already finished setup, or has the flag, keeps the sidebar they have: on. A new
  /// account's off is stored at once, or its next launch (setup finished, nothing stored) would read it as such a
  /// someone.
  public static func prepareLaunch(in defaults: UserDefaults, flags: Set<String>?, setupFinished: () -> Bool) {
    let flagged = flags?.contains(DewFlag.classicSidebar.rawValue)
    classicSidebarDefault = false
    classicSidebarShownDefault = flagged ?? true
    if defaults.object(forKey: Keys.classicSidebar) == nil, defaults.object(forKey: Keys.legacyWorkspaceRow) == nil {
      defaults.set(flagged == true || setupFinished(), forKey: Keys.classicSidebar)
    }
  }
  /// Settings › Advanced › "Developer mode" (QA tools: the Developer menu and the command bar's Developer section,
  /// `DeveloperMode`). This Mac's alone, never synced (`LiveSyncRecords.perMacSwitches`). Only with its switch
  /// (`developerModeShown`): without it, it reads off and setting it does nothing, whatever is stored.
  public var developerMode: Bool {
    get { developerModeShown && developerModeChoice }
    set {
      guard developerModeShown else { return }
      developerModeChoice = newValue
      // Turned off: its speeds go back to Normal (`DeveloperSpeed`), so turning it on again starts there.
      if !newValue {
        if developerAnimationSpeedChoice != .normal { developerAnimationSpeedChoice = .normal }
        if developerSlowMotionChoice != .normal { developerSlowMotionChoice = .normal }
      }
    }
  }
  /// The switch as stored.
  private var developerModeChoice: Bool { didSet { defaults.set(developerModeChoice, forKey: Keys.developerMode) } }
  /// The switch shows: a Debug build or a dev bundle id, or an account with the server's `developer` flag
  /// (`DewFlag.developer`). The app sets it from the cached account at launch, then every check-in; not stored. Lost, its
  /// speeds go back to Normal (as turning developer mode off does), so a flag given back doesn't bring old ones.
  public var developerModeShown: Bool {
    didSet {
      guard !developerModeShown else { return }
      if developerAnimationSpeedChoice != .normal { developerAnimationSpeedChoice = .normal }
      if developerSlowMotionChoice != .normal { developerSlowMotionChoice = .normal }
    }
  }
  /// `developerModeShown` when a `Preferences` is made (the app's own launches set it: `AppServices`). Off otherwise:
  /// automated runs and tests turn developer mode on themselves.
  public static var developerModeShownDefault = false
  /// Developer mode when nothing is stored: on in Debug builds and dev ids (`DeveloperMode.isDevBuild`, set by the
  /// app's own launches), off otherwise.
  public static var developerModeDefault = false
  /// Developer mode's Animation speed and Slow motion (`DeveloperSpeed`): this Mac's alone, never synced (not in
  /// `LiveSyncRecords.preferencesRecord`). Normal while developer mode is off (turning it off stores Normal); only Normal
  /// can be set then.
  public var developerAnimationSpeed: DeveloperSpeed {
    get { developerMode ? developerAnimationSpeedChoice : .normal }
    set { if developerMode || newValue == .normal { developerAnimationSpeedChoice = newValue } }
  }
  public var developerSlowMotion: DeveloperSpeed {
    get { developerMode ? developerSlowMotionChoice : .normal }
    set { if developerMode || newValue == .normal { developerSlowMotionChoice = newValue } }
  }
  private var developerAnimationSpeedChoice: DeveloperSpeed {
    didSet { defaults.set(developerAnimationSpeedChoice.rawValue, forKey: Keys.developerAnimationSpeed) }
  }
  private var developerSlowMotionChoice: DeveloperSpeed {
    didSet { defaults.set(developerSlowMotionChoice.rawValue, forKey: Keys.developerSlowMotion) }
  }
  public func developerSpeed(_ control: DeveloperSpeed.Control) -> DeveloperSpeed {
    control == .animationSpeed ? developerAnimationSpeed : developerSlowMotion
  }
  public func setDeveloperSpeed(_ control: DeveloperSpeed.Control, _ speed: DeveloperSpeed) {
    if control == .animationSpeed { developerAnimationSpeed = speed } else { developerSlowMotion = speed }
  }
  /// "Third-party cookies" (Advanced). Off by default.
  public var allowThirdPartyCookies: Bool { didSet { defaults.set(allowThirdPartyCookies, forKey: Keys.allowThirdPartyCookies) } }
  /// "Sign-in prompts" (Websites): sites may offer to sign you in with Google and the like on their own (FedCM's
  /// passive prompt, One Tap). On by default, as in Chrome. A sign-in button you click works either way.
  public var allowSignInPrompts: Bool { didSet { defaults.set(allowSignInPrompts, forKey: Keys.allowSignInPrompts) } }
  /// Stored inverted: "High refresh rate (120 FPS)" shows `!prefer60FPS`. False only for "Always" (`highRefreshRate`);
  /// setting it moves `highRefreshRate` to Always (false) or Off (true, from Always), and otherwise keeps the choice (so
  /// the default "When plugged in" is written too, never read back as Off from the switch's key alone).
  public var prefer60FPS: Bool {
    didSet {
      defaults.set(!prefer60FPS, forKey: Keys.highRefreshRate)
      let mode: HighRefreshRate = !prefer60FPS ? .on : highRefreshRate == .on ? .off : highRefreshRate
      if mode != highRefreshRate { highRefreshRate = mode } else { defaults.set(mode.rawValue, forKey: Keys.highRefreshRateMode) }
    }
  }
  /// Settings › Advanced "High refresh rate": Off, Always or When plugged in (the default for anyone who never chose,
  /// `storedHighRefreshRate`). Kept beside the switch's own key (`Keys.highRefreshRate`, true only for Always), so a
  /// build that knows only the switch reads "When plugged in" as off (60 FPS), and a switch changed by such a build wins
  /// over a stale choice here.
  public var highRefreshRate: HighRefreshRate {
    didSet {
      defaults.set(highRefreshRate.rawValue, forKey: Keys.highRefreshRateMode)
      defaults.set(highRefreshRate == .on, forKey: Keys.highRefreshRate)  // written even when unset: what older builds read
      if prefer60FPS != (highRefreshRate != .on) { prefer60FPS = highRefreshRate != .on }
    }
  }
  /// Tips ("Enable / Disable tips" command).
  public var enableNudges: Bool { didSet { defaults.set(enableNudges, forKey: Keys.enableNudges) } }
  /// Where the sidebar sits (`SidebarPlacement`): app-wide, this Mac's only (live sync doesn't carry it).
  public var sidebarPlacement: SidebarPlacement { didSet { defaults.set(sidebarPlacement.rawValue, forKey: Keys.sidebarPlacement) } }
  /// How big Dew's own text is (`TextSize`): app-wide, this Mac's only (live sync doesn't carry it).
  public var textSize: TextSize { didSet { defaults.set(textSize.rawValue, forKey: Keys.textSize) } }
  /// "Notifications — From webpages" (default: show all).
  public var notificationSetting: WebNotificationSetting { didSet { defaults.set(notificationSetting.rawValue, forKey: Keys.notificationSetting) } }
  /// Settings › Advanced › Experimental "Play protected video with WebKit": pages on Dew's
  /// DRM list open in a WebKit page (FairPlay) with a Safari-shaped user agent, with the fallback to Chromium and to
  /// Safari or Chrome (`WebKitRouting`). On by default; off, nothing of it runs and WebKit never loads.
  /// This Mac's only.
  public var playProtectedVideoWithWebKit: Bool {
    didSet { defaults.set(playProtectedVideoWithWebKit, forKey: Keys.playProtectedVideoWithWebKit) }
  }
  /// Settings › Advanced › Experimental "Per-page profiles": a page can have a profile of its own (`BrowserTab.profileID`),
  /// set from its menu; the others use their workspace's. Off by default. Synced with the account, so every Mac loads a
  /// page in the same profile. Every flip, however it's made (Settings, `dew settings`, another Mac), reaches
  /// `onPerPageProfilesChange`.
  public var perPageProfiles: Bool {
    didSet {
      defaults.set(perPageProfiles, forKey: Keys.perPageProfiles)
      if oldValue != perPageProfiles { onPerPageProfilesChange?() }
    }
  }
  /// Told of every flip of `perPageProfiles`: the app tells the library (`BrowserLibrary.perPageProfiles`).
  @ObservationIgnored public var onPerPageProfilesChange: (() -> Void)?
  /// Experimental "Hardware video on YouTube" (`YouTubeVideoCodec`; default on for now).
  public var preferHardwareVideoOnYouTube: Bool {
    didSet { defaults.set(preferHardwareVideoOnYouTube, forKey: Keys.preferHardwareVideoOnYouTube) }
  }
  /// Preferences › External links "Peek links from favorites" / "… from pinned pages" (default on): a link
  /// a favorite or a pinned page opens as a new page shows in Peek over it instead (`TabRuntime.opensInPeek`).
  public var peekFavoriteLinks: Bool { didSet { defaults.set(peekFavoriteLinks, forKey: Keys.peekFavoriteLinks) } }
  public var peekPinnedPageLinks: Bool { didSet { defaults.set(peekPinnedPageLinks, forKey: Keys.peekPinnedPageLinks) } }
  /// Settings › Pages and Links "Show the project behind local pages": on a page served from
  /// this Mac, Dew reads which process and folder serve it. On by default; off, nothing is read and what was kept goes.
  public var localProjects: Bool { didSet { defaults.set(localProjects, forKey: Keys.localProjects) } }
  /// Settings › Pages and Links "Keep dev servers running when Dew quits": off by
  /// default, so servers Dew started stop when it quits.
  public var localProjectsKeepServers: Bool { didSet { defaults.set(localProjectsKeepServers, forKey: Keys.localProjectsKeepServers) } }
  /// Settings › AI "Allow agents": the `dew` tool (and agents run with it) can use the pages,
  /// settings and shortcuts (`DewControlServer`). Off by default; dev and test launches register it on.
  public var allowCommandLineControl: Bool {
    didSet { defaults.set(allowCommandLineControl, forKey: Keys.allowCommandLineControl) }
  }
  /// "Continue agents after restarts" (default on; this Mac's and this account's, never synced): an agent cut off by an
  /// update, a quit or a crash carries on by itself when Dew opens again: Settings ›
  /// AI, read by the launch pass (`DewAgentChatController.carryOnAfterRestart`).
  public var continueAgentsAfterRestarts: Bool {
    didSet { defaults.set(continueAgentsAfterRestarts, forKey: Keys.continueAgentsAfterRestarts) }
  }
  /// Settings › General "Suggestions" (default on): Dew offers a change when the person repeats something (`Suggestions`).
  public var suggestions: Bool { didSet { defaults.set(suggestions, forKey: Keys.suggestions) } }
  /// Settings › General "Share usage stats" (default on): Dew tells PostHog which features are used
  /// (`AnalyticsClient`, docs/analytics.md). Off: nothing is queued or sent.
  public var shareUsageStats: Bool { didSet { defaults.set(shareUsageStats, forKey: Keys.shareUsageStats) } }
  /// Whether "Share usage stats" was ever set in this data (by the person, or by sync); never set, it reads on
  /// (`LiveSyncRecords.takeUsageStatsAnOlderBuildKept`).
  public var shareUsageStatsIsSet: Bool { defaults.object(forKey: Keys.shareUsageStats) != nil }
  /// "Preferred Language — Default language for translation" (default: the system language, English → English (US)).
  public var preferredLanguage: String { didSet { defaults.set(preferredLanguage, forKey: Keys.preferredLanguage) } }
  /// The translator popover's "Don't show for <Language>" switches: page languages (ISO 639 codes) it no longer opens
  /// for by itself (default none).
  public var languagesWithTranslationDisabled: [String] {
    didSet { defaults.set(languagesWithTranslationDisabled, forKey: Keys.languagesWithTranslationDisabled) }
  }
  /// "Always allow opening <App>" (the "Open <App>?" question): the apps pages open without asking, by bundle id.
  public var appsOpenedWithoutAsking: [String] {
    didSet { defaults.set(appsOpenedWithoutAsking, forKey: Keys.appsOpenedWithoutAsking) }
  }
  /// "Your buttons": the top bar's and the title bar's (`ButtonLayout`; "Edit buttons…"). Nothing stored is the
  /// default buttons, and so is a layout set back to them ("Reset to default" stores nothing).
  public var buttonLayout: ButtonLayout {
    didSet {
      guard buttonLayout != oldValue else { return }
      if buttonLayout.isStandard { defaults.removeObject(forKey: Keys.buttonLayout) } else { defaults.set(buttonLayout.storage, forKey: Keys.buttonLayout) }
      // The person's icons (`CommandIcons`): surfaces that don't observe the layout redraw on this.
      if buttonLayout.icons != oldValue.icons { NotificationCenter.default.post(name: CommandIcons.changed, object: self) }
    }
  }

  /// Live sync has run in a build that knows `buttonLayout` (`LiveSyncRecords.takeButtonsAnOlderBuildKept`). Not synced.
  public var liveSyncKnowsButtons: Bool {
    get { defaults.bool(forKey: Keys.liveSyncKnowsButtons) }
    set { defaults.set(newValue, forKey: Keys.liveSyncKnowsButtons) }
  }

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    Self.moveLegacyKeys(in: defaults)
    colorScheme = defaults.string(forKey: Keys.colorScheme).flatMap(ColorSchemeSetting.init(rawValue:)) ?? .magic
    customTheme = defaults.data(forKey: Keys.customTheme).flatMap { try? JSONDecoder().decode(CustomTheme.self, from: $0) } ?? .default
    enableAnimations = defaults.object(forKey: Keys.enableAnimations) as? Bool ?? true
    orderedPinnedTabList = defaults.object(forKey: Keys.orderedPinnedTabList) as? Bool ?? false
    onlyColorLoadedTabIcons = defaults.object(forKey: Keys.onlyColorLoadedTabIcons) as? Bool ?? true
    enableAutomaticPageSuspension = defaults.object(forKey: Keys.enableAutomaticPageSuspension) as? Bool ?? true
    pageUnloadDelay = (defaults.object(forKey: Keys.pageUnloadDelay) as? Int).map(PageUnloadDelay.init(nearest:)) ?? .standardOnThisMac
    preloadTopSites = defaults.object(forKey: Keys.preloadTopSites) as? Bool ?? true
    showURLInTitleBar = defaults.object(forKey: Keys.showURLInTitleBar) as? Bool ?? false
    enableAutoHideTopBar = defaults.object(forKey: Keys.enableAutoHideTopBar) as? Bool ?? false
    reduceHints = defaults.object(forKey: Keys.reduceHints) as? Bool ?? false
    pagePreviews = defaults.object(forKey: Keys.pagePreviews) as? Bool ?? true
    missionControlOverlay = defaults.object(forKey: Keys.missionControlOverlay) as? Bool ?? false
    showLinksOnHover = defaults.object(forKey: Keys.showLinksOnHover) as? Bool ?? false
    automaticPageWidthFit = defaults.object(forKey: Keys.automaticPageWidthFit) as? Bool ?? true
    downloadsFolder = Self.storedDownloadsFolder(defaults)
    classicSidebarChoice = defaults.object(forKey: Keys.classicSidebar) as? Bool ?? Self.classicSidebarDefault
    classicSidebarShown = Self.classicSidebarShownDefault
    developerModeChoice = defaults.object(forKey: Keys.developerMode) as? Bool ?? Self.developerModeDefault
    developerModeShown = Self.developerModeShownDefault
    developerAnimationSpeedChoice = (defaults.string(forKey: Keys.developerAnimationSpeed)).flatMap(DeveloperSpeed.init(rawValue:)) ?? .normal
    developerSlowMotionChoice = (defaults.string(forKey: Keys.developerSlowMotion)).flatMap(DeveloperSpeed.init(rawValue:)) ?? .normal
    allowThirdPartyCookies = defaults.object(forKey: Keys.allowThirdPartyCookies) as? Bool ?? false
    allowSignInPrompts = defaults.object(forKey: Keys.allowSignInPrompts) as? Bool ?? true
    prefer60FPS = !(defaults.object(forKey: Keys.highRefreshRate) as? Bool ?? false)
    highRefreshRate = Self.storedHighRefreshRate(defaults)
    // Tips (`enableNudges`) and Reduce informational hints (`reduceHints`) are two switches in Settings. Earlier builds
    // bound Tips' row to `reduceHints`: someone who had turned that row off (`reduceHints` on) and never set Tips gets
    // Tips off, once.
    if let tips = defaults.object(forKey: Keys.enableNudges) as? Bool {
      enableNudges = tips
    } else if defaults.object(forKey: Keys.reduceHints) as? Bool ?? false {
      enableNudges = false
      defaults.set(false, forKey: Keys.enableNudges)
    } else {
      enableNudges = true
    }
    notificationSetting = defaults.string(forKey: Keys.notificationSetting).flatMap(WebNotificationSetting.init(rawValue:)) ?? .all
    sidebarPlacement = defaults.string(forKey: Keys.sidebarPlacement).flatMap(SidebarPlacement.init(rawValue:)) ?? .left
    textSize = defaults.string(forKey: Keys.textSize).flatMap(TextSize.init(rawValue:)) ?? .default
    preferHardwareVideoOnYouTube = defaults.object(forKey: Keys.preferHardwareVideoOnYouTube) as? Bool ?? true
    playProtectedVideoWithWebKit = defaults.object(forKey: Keys.playProtectedVideoWithWebKit) as? Bool ?? true
    perPageProfiles = defaults.object(forKey: Keys.perPageProfiles) as? Bool ?? false
    peekFavoriteLinks = defaults.object(forKey: Keys.peekFavoriteLinks) as? Bool ?? true
    peekPinnedPageLinks = defaults.object(forKey: Keys.peekPinnedPageLinks) as? Bool ?? true
    localProjects = defaults.object(forKey: Keys.localProjects) as? Bool ?? true
    localProjectsKeepServers = defaults.object(forKey: Keys.localProjectsKeepServers) as? Bool ?? false
    allowCommandLineControl = defaults.object(forKey: Keys.allowCommandLineControl) as? Bool ?? false
    continueAgentsAfterRestarts = defaults.object(forKey: Keys.continueAgentsAfterRestarts) as? Bool ?? true
    suggestions = defaults.object(forKey: Keys.suggestions) as? Bool ?? true
    shareUsageStats = defaults.object(forKey: Keys.shareUsageStats) as? Bool ?? true
    preferredLanguage = defaults.string(forKey: Keys.preferredLanguage) ?? TranslationLanguage.defaultPreferred()
    languagesWithTranslationDisabled = defaults.stringArray(forKey: Keys.languagesWithTranslationDisabled) ?? []
    appsOpenedWithoutAsking = defaults.stringArray(forKey: Keys.appsOpenedWithoutAsking) ?? []
    buttonLayout = ButtonLayout(storage: defaults.dictionary(forKey: Keys.buttonLayout)) ?? .standard
    // Retired keys earlier builds wrote: the "Liquid Glass" setting (the glass is on wherever macOS has it), the
    // test builds' Liquid Glass slider and the Glass Window Background switch.
    for key in ["liquidGlass", "liquidGlassTint", "glassBackground"] where defaults.object(forKey: key) != nil { defaults.removeObject(forKey: key) }
  }

  /// The user's Downloads folder (the default download location).
  public nonisolated static var defaultDownloadsFolder: URL {
    FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].resolvingSymlinksInPath()
  }

  private static func storedDownloadsFolder(_ defaults: UserDefaults) -> URL? {
    guard let path = defaults.string(forKey: Keys.downloadsFolder) else { return defaultDownloadsFolder }
    return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
  }

  // MARK: Bool preferences by key (commands, Preferences rows)

  public func bool(_ key: AppPreference) -> Bool {
    switch key {
    case .allowThirdPartyCookies: return allowThirdPartyCookies
    case .allowSignInPrompts: return allowSignInPrompts
    case .showLinksOnHover: return showLinksOnHover
    case .automaticPageWidthFit: return automaticPageWidthFit
    case .classicSidebar: return classicSidebar
    case .enableAutomaticPageSuspension: return enableAutomaticPageSuspension
    case .enableAutoHideTopbar: return enableAutoHideTopBar
    case .enableAnimations: return enableAnimations
    case .reduceHints: return reduceHints
    case .pagePreviews: return pagePreviews
    case .missionControlOverlay: return missionControlOverlay
    case .orderedPinnedTabList: return orderedPinnedTabList
    case .showUrlInTitleBar: return showURLInTitleBar
    case .prefer60FPS: return prefer60FPS
    case .enableNudges: return enableNudges
    case .onlyColorLoadedTabIcons: return onlyColorLoadedTabIcons
    case .preferHardwareVideoOnYouTube: return preferHardwareVideoOnYouTube
    case .preloadTopSites: return preloadTopSites
    case .playProtectedVideoWithWebKit: return playProtectedVideoWithWebKit
    case .perPageProfiles: return perPageProfiles
    case .peekFavoriteLinks: return peekFavoriteLinks
    case .peekPinnedPageLinks: return peekPinnedPageLinks
    case .localProjects: return localProjects
    case .localProjectsKeepServers: return localProjectsKeepServers
    case .allowCommandLineControl: return allowCommandLineControl
    case .continueAgentsAfterRestarts: return continueAgentsAfterRestarts
    case .suggestions: return suggestions
    case .shareUsageStats: return shareUsageStats
    case .developerMode: return developerMode
    }
  }

  public func setBool(_ key: AppPreference, _ value: Bool) {
    switch key {
    case .allowThirdPartyCookies: allowThirdPartyCookies = value
    case .allowSignInPrompts: allowSignInPrompts = value
    case .showLinksOnHover: showLinksOnHover = value
    case .automaticPageWidthFit: automaticPageWidthFit = value
    case .classicSidebar: classicSidebar = value
    case .enableAutomaticPageSuspension: enableAutomaticPageSuspension = value
    case .enableAutoHideTopbar: enableAutoHideTopBar = value
    case .enableAnimations: enableAnimations = value
    case .reduceHints: reduceHints = value
    case .pagePreviews: pagePreviews = value
    case .missionControlOverlay: missionControlOverlay = value
    case .orderedPinnedTabList: orderedPinnedTabList = value
    case .showUrlInTitleBar: showURLInTitleBar = value
    // The old switch's key: Always (false) or Off (true), whatever the choice was. `dew settings high-refresh-rate` and
    // Dew Agent set the choice itself (`CommandContext.setHighRefreshRate`).
    case .prefer60FPS: highRefreshRate = value ? .off : .on
    case .enableNudges: enableNudges = value
    case .onlyColorLoadedTabIcons: onlyColorLoadedTabIcons = value
    case .preferHardwareVideoOnYouTube: preferHardwareVideoOnYouTube = value
    case .preloadTopSites: preloadTopSites = value
    case .playProtectedVideoWithWebKit: playProtectedVideoWithWebKit = value
    case .perPageProfiles: perPageProfiles = value
    case .peekFavoriteLinks: peekFavoriteLinks = value
    case .peekPinnedPageLinks: peekPinnedPageLinks = value
    case .localProjects: localProjects = value
    case .localProjectsKeepServers: localProjectsKeepServers = value
    case .allowCommandLineControl: allowCommandLineControl = value
    case .continueAgentsAfterRestarts: continueAgentsAfterRestarts = value
    case .suggestions: suggestions = value
    case .shareUsageStats: shareUsageStats = value
    case .developerMode: developerMode = value
    }
  }

  /// Where earlier builds kept the preferences whose names changed. The others kept their original names, stored as
  /// before.
  static let legacyKeys: [(key: String, legacy: String)] = [
      (Keys.colorScheme, "preferredColorScheme"),
      (Keys.downloadsFolder, "downloadsFolderURL"),
      // Dew Agent's (`DewAgentSettings`, the same defaults; moved here, before the backend reads them).
      (DewAgentSettings.Keys.model, "chatBotModel"),
  ] + LegacyNames.settingFields.map { (key: $0.value, legacy: $0.key) }  // pinned pages and favorites, before sync format 1

  /// "High refresh rate" as stored: the choice, if the switch's key still agrees with it (true only for Always), else
  /// the switch's (on: Always; off: Off, kept for anyone who turned it off). Neither stored, so never chosen (a new
  /// Mac, or the switch never touched in an earlier build): When plugged in.
  public static func storedHighRefreshRate(_ defaults: UserDefaults) -> HighRefreshRate {
    let switchOn = defaults.object(forKey: Keys.highRefreshRate) as? Bool
    if let mode = defaults.string(forKey: Keys.highRefreshRateMode).flatMap(HighRefreshRate.init(rawValue:)),
       (mode == .on) == (switchOn ?? false) {
      return mode
    }
    guard let switchOn else { return .pluggedIn }
    return switchOn ? .on : .off
  }

  /// Earlier builds' values move to Dew's keys (once: the old keys go). "prefer60FPS" was stored inverted, and so is
  /// "enableWorkspaceRow" (its switch became Classic sidebar: the row on is Classic sidebar off).
  static func moveLegacyKeys(in defaults: UserDefaults) {
    for (key, legacy) in legacyKeys {
      guard let value = defaults.object(forKey: legacy) else { continue }
      if defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
      defaults.removeObject(forKey: legacy)
    }
    if let prefer60 = defaults.object(forKey: "prefer60FPS") as? Bool {
      if defaults.object(forKey: Keys.highRefreshRate) == nil { defaults.set(!prefer60, forKey: Keys.highRefreshRate) }
      defaults.removeObject(forKey: "prefer60FPS")
    }
    if let workspaceRow = defaults.object(forKey: Keys.legacyWorkspaceRow) as? Bool {
      if defaults.object(forKey: Keys.classicSidebar) == nil { defaults.set(!workspaceRow, forKey: Keys.classicSidebar) }
      defaults.removeObject(forKey: Keys.legacyWorkspaceRow)
    }
  }

  public enum Keys {
    public static let colorScheme = "colorScheme"
    public static let customTheme = "customTheme"
    public static let enableAnimations = "enableAnimations"
    public static let orderedPinnedTabList = "orderedPinnedTabList"
    public static let onlyColorLoadedTabIcons = "onlyColorLoadedTabIcons"
    public static let enableAutomaticPageSuspension = "enableAutomaticPageSuspension"
    /// "Unload after"'s seconds (`PageUnloadDelay`).
    public static let pageUnloadDelay = "pageUnloadDelay"
    public static let showURLInTitleBar = "showUrlInTitleBar"
    public static let enableAutoHideTopBar = "enableAutoHideTopbar"
    public static let reduceHints = "reduceHints"
    public static let pagePreviews = "pagePreviews"
    public static let missionControlOverlay = "missionControlOverlay"
    public static let showLinksOnHover = "showLinksOnHover"
    public static let automaticPageWidthFit = "automaticPageWidthFit"
    public static let downloadsFolder = "downloadsFolder"
    public static let classicSidebar = "classicSidebar"
    public static let developerMode = "developerMode"
    public static let developerAnimationSpeed = "developerAnimationSpeed"
    public static let developerSlowMotion = "developerSlowMotion"
    /// The "Workspace row" switch's, before it became Classic sidebar (stored the other way round).
    public static let legacyWorkspaceRow = "enableWorkspaceRow"
    public static let allowThirdPartyCookies = "allowThirdPartyCookies"
    public static let allowSignInPrompts = "allowSignInPrompts"
    /// Not inverted, unlike `prefer60FPS`: true is 120 FPS.
    public static let highRefreshRate = "highRefreshRate"
    /// "High refresh rate"'s choice (`HighRefreshRate`'s raw value), beside the switch's key.
    public static let highRefreshRateMode = "highRefreshRateMode"
    public static let enableNudges = "enableNudges"
    public static let notificationSetting = "notificationSetting"
    public static let sidebarPlacement = "sidebarPlacement"
    public static let textSize = "textSize"
    public static let preferHardwareVideoOnYouTube = "preferHardwareVideoOnYouTube"
    public static let preloadTopSites = "preloadTopSites"
    public static let playProtectedVideoWithWebKit = "playProtectedVideoWithWebKit"
    public static let perPageProfiles = "perPageProfiles"
    public static let peekFavoriteLinks = "peekFavoriteLinks"
    public static let peekPinnedPageLinks = "peekPinnedPageLinks"
    public static let localProjects = "localProjects"
    public static let localProjectsKeepServers = "localProjectsKeepServers"
    public static let allowCommandLineControl = DewWire.commandLineControlKey
    public static let continueAgentsAfterRestarts = "continueAgentsAfterRestarts"
    public static let suggestions = "suggestions"
    public static let shareUsageStats = "shareUsageStats"
    public static let preferredLanguage = "preferredLanguage"
    public static let languagesWithTranslationDisabled = "languagesWithTranslationDisabled"
    public static let appsOpenedWithoutAsking = "appsOpenedWithoutAsking"
    public static let buttonLayout = "buttonLayout"
    public static let liveSyncKnowsButtons = "liveSyncKnowsButtons"
  }
}
