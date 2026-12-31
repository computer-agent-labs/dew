import XCTest
@testable import DewCore

/// Preferences › every wired setting at the model level: default, stored value kept, and its effect.
@MainActor
final class PreferencesParityTests: XCTestCase {
  private var suite: String!
  private var defaults: UserDefaults!

  override func setUp() async throws {
    suite = TestDefaults.name("prefs-parity-")
    defaults = UserDefaults(suiteName: suite)!
  }

  override func tearDown() async throws {
    TestDefaults.clear(suite)
  }

  // MARK: Tips: the one switch

  /// Tips and "Fewer hints" (`reduceHints`) are read apart at launch: fewer hints turned on with Tips never set leaves
  /// Tips on, and a Tips value of the person's own stands.
  func testFewerHintsLeavesTipsAsTheyAreAtLaunch() {
    XCTAssertTrue(Preferences(defaults: defaults).enableNudges, "on by default")
    XCTAssertNil(defaults.object(forKey: Preferences.Keys.enableNudges), "nothing written for a default")
    defaults.set(true, forKey: Preferences.Keys.reduceHints)
    let prefs = Preferences(defaults: defaults)
    XCTAssertTrue(prefs.enableNudges)
    XCTAssertTrue(prefs.reduceHints)
    XCTAssertNil(defaults.object(forKey: Preferences.Keys.enableNudges), "still nothing written")
    defaults.set(false, forKey: Preferences.Keys.enableNudges)
    XCTAssertFalse(Preferences(defaults: defaults).enableNudges)
  }

  /// The switch and the Enable / Disable tips command write Tips and nothing else, as `dew settings tips` does: "fewer
  /// hints" (`reduceHints`: slower tooltips too) stays whatever it was through a round trip.
  func testTheTipsSwitchWritesTipsOnly() {
    let context = PreviewCommandContext.sample()
    context.boolPreferences[.reduceHints] = true
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    env.run(.toggleNudges)
    XCTAssertEqual(context.boolPreferences[.enableNudges], false)
    XCTAssertEqual(context.boolPreferences[.reduceHints], true, "fewer hints is untouched")
    env.run(.toggleNudges)
    XCTAssertEqual(context.boolPreferences[.enableNudges], true)
    XCTAssertEqual(context.boolPreferences[.reduceHints], true, "and still on after Tips went off and on")
    XCTAssertEqual(DewSettings.all.first { $0.key == "tips" }?.title, "Tips", "the same setting `dew settings tips` writes")
  }

  // MARK: Storage: keys and defaults

  func testDefaultValues() {
    let prefs = Preferences(defaults: defaults)
    XCTAssertEqual(prefs.colorScheme, .magic)
    XCTAssertTrue(prefs.enableAnimations)
    XCTAssertFalse(prefs.stoplightIsland)
    XCTAssertFalse(prefs.reduceHints)
    XCTAssertTrue(prefs.pagePreviews, "page previews are on by default")
    XCTAssertFalse(prefs.missionControlOverlay, "\"Dew is here\" in Mission Control is off until turned on")
    XCTAssertFalse(prefs.orderedPinnedTabList)
    XCTAssertTrue(prefs.enableAutomaticPageSuspension)
    XCTAssertEqual(prefs.pageUnloadDelay, PageUnloadDelay.standardOnThisMac, "Unload after: this Mac's default (testUnloadAfterDefaults…)")
    XCTAssertFalse(prefs.showURLInTitleBar)
    XCTAssertFalse(prefs.enableAutoHideTopBar, "Always show top bar: on")
    XCTAssertFalse(prefs.showLinksOnHover, "Preview URL: off")
    XCTAssertTrue(prefs.automaticPageWidthFit)
    XCTAssertTrue(prefs.automaticPictureInPicture, "Automatic Picture in Picture: on")
    XCTAssertTrue(prefs.rememberSidePagePerWorkspace, "Remember Side Page per workspace: on")
    XCTAssertFalse(prefs.closeSidePageOnNavigation, "Close Side Page when navigating: off")
    XCTAssertFalse(prefs.multipleEmptyPages, "Allow multiple empty pages: off")
    XCTAssertEqual(prefs.newPagePosition, .top, "Open new pages at: Top by default")
    XCTAssertEqual(prefs.favoriteRows, 2, "Favorite rows: two by default, six favorites")
    XCTAssertEqual(prefs.workspaceSwitchLanding, .lastVisited, "When switching workspaces: Last visited page by default")
    XCTAssertEqual(prefs.pageAfterClosing, .nextInList, "When closing a page: Next in the list by default")
    XCTAssertFalse(prefs.classicSidebarShown, "Classic sidebar's switch is only the flagged accounts'")
    XCTAssertFalse(prefs.classicSidebar, "Classic sidebar is off, as a new account has it")
    XCTAssertTrue(prefs.enableWorkspaceRow, "the workspace row comes with Classic sidebar off")
    XCTAssertTrue(prefs.pinnedSectionEnabled, "and the Locked section")
    XCTAssertFalse(prefs.allowThirdPartyCookies, "`allowThirdPartyCookies = false` by default")
    XCTAssertTrue(prefs.allowSignInPrompts, "sites' sign-in prompts (FedCM) are on by default")
    XCTAssertEqual(prefs.highRefreshRate, .pluggedIn, "High refresh rate: When plugged in (HighRefreshRateTests)")
    XCTAssertEqual(prefs.notificationSetting, .all)
    XCTAssertEqual(prefs.sidebarPlacement, .left, "the sidebar where it always was")
    XCTAssertEqual(prefs.sidebarSpacing, .default, "compact, evenly gridded sidebar spacing by default")
    XCTAssertEqual(prefs.textSize, .default, "text at today's sizes")
    XCTAssertEqual(prefs.strongPasswordChoice, .standard)
    XCTAssertTrue(prefs.preferHardwareVideoOnYouTube, "on by default")
    XCTAssertTrue(prefs.preloadTopSites, "preload top sites while typing is on by default")
    XCTAssertTrue(prefs.askBeforeKeepingLoaded, "Keep loaded warns first by default")
    XCTAssertTrue(prefs.playProtectedVideoWithWebKit, "WebKit routing is on by default")
    XCTAssertTrue(prefs.peekFavoriteLinks, "Peek is on by default")
    XCTAssertTrue(prefs.peekPinnedPageLinks)
    XCTAssertTrue(prefs.keepPeekOpen, "a Peek stays with its page by default")
    XCTAssertTrue(prefs.localProjects, "local pages' projects are on until turned off")
    XCTAssertFalse(prefs.localProjectsKeepServers, "dev servers Dew started stop when it quits")
    XCTAssertFalse(prefs.allowCommandLineControl, "the dew command line tool is off until turned on")
    XCTAssertFalse(prefs.autoCollapseAskDew, "Auto-collapse Ask Dew is off by default")
    XCTAssertTrue(prefs.suggestions, "suggestions are on until turned off")
    XCTAssertTrue(prefs.fillCardsAndAddresses, "Dew fills cards and addresses until turned off")
    XCTAssertTrue(prefs.passwordsStayConnected, "Apple Passwords stays connected after Dew quits until turned off")
    XCTAssertTrue(prefs.shareUsageStats, "usage stats are on until turned off")
    XCTAssertEqual(prefs.downloadsFolder, Preferences.defaultDownloadsFolder, "default: the Downloads folder")
    XCTAssertEqual(prefs.preferredLanguage, "English (US)", "whatever the Mac's language: only a new account starts as it")
  }

  /// Unless picked, Unload after is the 12 hours from before there was a choice, or 1 hour on a Mac with 8 GB or less.
  func testUnloadAfterDefaultsToAnHourOnAMacWith8GBOrLess() {
    XCTAssertEqual(PageUnloadDelay.standard(forMemory: 8 << 30), .oneHour, "a base M3")
    XCTAssertEqual(PageUnloadDelay.standard(forMemory: 4 << 30), .oneHour)
    XCTAssertEqual(PageUnloadDelay.standard(forMemory: 16 << 30), .twelveHours)
    XCTAssertEqual(PageUnloadDelay.standard(forMemory: 24 << 30), .twelveHours)
  }

  /// Unload after is kept as its seconds and read back; a number that's no longer a choice reads as the nearest one.
  func testUnloadAfterIsStoredAsSecondsAndReadBack() {
    let prefs = Preferences(defaults: defaults)
    prefs.pageUnloadDelay = .fiveMinutes
    XCTAssertEqual(defaults.object(forKey: Preferences.Keys.pageUnloadDelay) as? Int, 300)
    XCTAssertEqual(Preferences(defaults: defaults).pageUnloadDelay, .fiveMinutes)
    defaults.set(1000, forKey: Preferences.Keys.pageUnloadDelay)
    XCTAssertEqual(Preferences(defaults: defaults).pageUnloadDelay, .fifteenMinutes, "1000 s: the nearest choice")
    defaults.set(Int.min, forKey: Preferences.Keys.pageUnloadDelay)
    XCTAssertEqual(Preferences(defaults: defaults).pageUnloadDelay, .threeMinutes, "out of range: the nearest end, no overflow")
    defaults.set(Int.max, forKey: Preferences.Keys.pageUnloadDelay)
    XCTAssertEqual(Preferences(defaults: defaults).pageUnloadDelay, .twelveHours)
  }

  func testEveryBoolPreferenceIsStoredUnderItsKeyAndReadBack() {
    // Developer mode's and Classic sidebar's switches shown (a relaunch below reads them again).
    Preferences.developerModeShownDefault = true
    Preferences.classicSidebarShownDefault = true
    defer { Preferences.developerModeShownDefault = false; Preferences.classicSidebarShownDefault = false }
    let prefs = Preferences(defaults: defaults)
    typealias K = Preferences.Keys
    let keys: [AppPreference: String] = [
      .allowThirdPartyCookies: K.allowThirdPartyCookies, .allowSignInPrompts: K.allowSignInPrompts,
      .showLinksOnHover: K.showLinksOnHover,
      .classicSidebar: K.classicSidebar,
      .enableAutomaticPageSuspension: K.enableAutomaticPageSuspension,
      .automaticPageWidthFit: K.automaticPageWidthFit, .automaticPictureInPicture: K.automaticPictureInPicture,
      .rememberSidePagePerWorkspace: K.rememberSidePagePerWorkspace,
      .closeSidePageOnNavigation: K.closeSidePageOnNavigation,
      .multipleEmptyPages: K.multipleEmptyPages,
      .enableAutoHideTopbar: K.enableAutoHideTopBar, .enableAnimations: K.enableAnimations, .reduceHints: K.reduceHints,
      .pagePreviews: K.pagePreviews, .missionControlOverlay: K.missionControlOverlay,
      .orderedPinnedTabList: K.orderedPinnedTabList, .showUrlInTitleBar: K.showURLInTitleBar,
      .enableNudges: K.enableNudges,
      .preferHardwareVideoOnYouTube: K.preferHardwareVideoOnYouTube,
      .preloadTopSites: K.preloadTopSites, .askBeforeKeepingLoaded: K.askBeforeKeepingLoaded,
      .playProtectedVideoWithWebKit: K.playProtectedVideoWithWebKit,
      .perPageProfiles: K.perPageProfiles,
      .stoplightIsland: K.stoplightIsland,
      .peekFavoriteLinks: K.peekFavoriteLinks, .peekPinnedPageLinks: K.peekPinnedPageLinks, .keepPeekOpen: K.keepPeekOpen, .localProjects: K.localProjects,
      .localProjectsKeepServers: K.localProjectsKeepServers,
      .allowCommandLineControl: K.allowCommandLineControl, .suggestions: K.suggestions, .shareUsageStats: K.shareUsageStats,
      .developerMode: K.developerMode, .continueAgentsAfterRestarts: K.continueAgentsAfterRestarts,
      .autoCollapseAskDew: K.autoCollapseAskDew, .addressBarInSidebar: K.addressBarInSidebar,
      .fillCardsAndAddresses: K.fillCardsAndAddresses, .passwordsStayConnected: K.passwordsStayConnected,
      .agentsFullAccess: K.agentsFullAccess,
    ]
    XCTAssertEqual(Set(keys.keys), Set(AppPreference.allCases), "every AppPreference has a key")
    // camelCase, one key each, none of the system's, and none the name a moved value comes from.
    XCTAssertEqual(Set(keys.values).count, keys.count)
    let moved = Set(Preferences.legacyKeys.map(\.legacy))
    for key in keys.values {
      XCTAssertTrue(key.first?.isLowercase == true && key.allSatisfy { $0.isLetter || $0.isNumber }, key)
      XCTAssertFalse(["NS", "Apple", "SU", "com."].contains(where: key.hasPrefix), key)
      XCTAssertFalse(moved.contains(key), key)
    }
    for key in AppPreference.allCases {
      let flipped = !prefs.bool(key)
      prefs.setBool(key, flipped)
      XCTAssertEqual(prefs.bool(key), flipped, "\(key)")
      XCTAssertEqual(defaults.object(forKey: keys[key]!) as? Bool, flipped, "\(key) stored as a native Bool under \(keys[key]!)")
      XCTAssertEqual(Preferences(defaults: defaults).bool(key), flipped, "\(key) survives a relaunch")
    }
  }

  /// Settings › AI's "Allow agents" and "Full access" are sealed the same way: an "on" written outside Dew reads as off,
  /// the person's own holds at the next launch, and one switch's seal never stands for the other's.
  func testTheAgentSwitchesHoldOnlyWithDewsSeal() throws {
    typealias Switch = (name: String, path: ReferenceWritableKeyPath<Preferences, Bool>, key: String)
    let commandLine: Switch = ("Allow agents", \Preferences.allowCommandLineControl, Preferences.Keys.allowCommandLineControl)
    let fullAccess: Switch = ("Full access", \Preferences.agentsFullAccess, Preferences.Keys.agentsFullAccess)
    for (this, other) in [(commandLine, fullAccess), (fullAccess, commandLine)] {
      let (name, path, key) = this
      let suite = TestDefaults.name("dew.tests.agent-switch-seal.")
      let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
      defer { TestDefaults.clear(suite) }
      let seals = Preferences.AgentSwitchSeals(commandLine: DewAgentAutoModeSeal(store: MemoryDewTokenStore(), purpose: "agentsCommandLine"),
                                               fullAccess: DewAgentAutoModeSeal(store: MemoryDewTokenStore(), purpose: "agentsFullAccess"))
      func launch() -> Preferences {
        let preferences = Preferences(defaults: defaults)
        preferences.installAgentSwitchSeals(seals)
        return preferences
      }

      defaults.set(true, forKey: key)
      XCTAssertFalse(launch()[keyPath: path], "\(name): an on Dew didn't write reads as off")

      let turnedOn = launch()
      turnedOn[keyPath: path] = true
      XCTAssertTrue(launch()[keyPath: path], "\(name): the person's on holds")

      defaults.set(true, forKey: other.key)
      defaults.set(defaults.string(forKey: key + "Seal"), forKey: other.key + "Seal")
      let preferences = launch()
      XCTAssertFalse(preferences[keyPath: other.path], "\(name)'s seal doesn't stand for the other switch")
    }
  }

  /// A launch that lets agents in unasked (dev copies, test runs) reads "Let agents control Dew" on without a seal, unless
  /// it was turned off; nothing written to the defaults stands in for the seal, and Full access still needs its own.
  func testOnlyTheLaunchConditionStandsInForTheCommandLineSeal() throws {
    let suite = TestDefaults.name("dew.tests.agent-switch-launch.")
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { TestDefaults.clear(suite) }
    let seals = Preferences.AgentSwitchSeals(commandLine: DewAgentAutoModeSeal(store: MemoryDewTokenStore(), purpose: "agentsCommandLine"),
                                             fullAccess: DewAgentAutoModeSeal(store: MemoryDewTokenStore(), purpose: "agentsFullAccess"))
    func launch(lettingAgentsIn: Bool) -> Preferences {
      let preferences = Preferences(defaults: defaults)
      preferences.installAgentSwitchSeals(seals, commandLineWithoutSeal: lettingAgentsIn)
      return preferences
    }
    XCTAssertTrue(launch(lettingAgentsIn: true).allowCommandLineControl, "nothing stored, a launch letting agents in: on")
    defaults.set(true, forKey: Preferences.Keys.allowCommandLineControl)
    defaults.set(true, forKey: Preferences.Keys.agentsFullAccess)
    XCTAssertTrue(launch(lettingAgentsIn: true).allowCommandLineControl, "unsealed, with the launch condition: on")
    XCTAssertFalse(launch(lettingAgentsIn: true).agentsFullAccess, "Full access still needs its seal")
    XCTAssertFalse(launch(lettingAgentsIn: false).allowCommandLineControl, "unsealed alone: off")
    let turningOff = launch(lettingAgentsIn: true)
    turningOff.allowCommandLineControl = false
    XCTAssertFalse(launch(lettingAgentsIn: true).allowCommandLineControl, "turned off stays off")
  }

  /// Earlier builds stored them under their original names: most keep them, as they were stored; the renamed ones move,
  /// and their old keys go.
  func testValuesUnderEarlierNamesStayOrMove() {
    defaults.set(false, forKey: "enableAnimations")
    defaults.set(["fr"], forKey: "languagesWithTranslationDisabled")
    // Pinned pages' and favorites' switches from before sync format 1.
    defaults.set(true, forKey: "orderedLockedTabList")
    defaults.set(false, forKey: "peekAppletLinks")
    defaults.set(false, forKey: "peekLockedPageLinks")
    let prefs = Preferences(defaults: defaults)
    XCTAssertTrue(prefs.orderedPinnedTabList)
    XCTAssertFalse(prefs.peekFavoriteLinks)
    XCTAssertFalse(prefs.peekPinnedPageLinks)
    XCTAssertFalse(prefs.enableAnimations)
    XCTAssertEqual(prefs.languagesWithTranslationDisabled, ["fr"])
    for kept in ["enableAnimations", "languagesWithTranslationDisabled"] { XCTAssertNotNil(defaults.object(forKey: kept), kept) }
    for old in ["orderedLockedTabList", "peekAppletLinks", "peekLockedPageLinks"] { XCTAssertNil(defaults.object(forKey: old), old) }
    defaults.set(false, forKey: "orderedLockedTabList")
    XCTAssertTrue(Preferences(defaults: defaults).orderedPinnedTabList, "a value already under the new name wins")
  }

  /// Classic sidebar's switch is only the flagged accounts': without it Classic sidebar reads off,
  /// setting it does nothing, and the stored choice waits; gaining or losing the switch flips the sidebar when the
  /// choice was on. Before a `Preferences` is made, the Pinned section is on without the switch.
  func testClassicSidebarOnlyWithTheSwitch() {
    defer { Preferences.classicSidebarShownDefault = false }
    defaults.set(true, forKey: Preferences.Keys.classicSidebar)
    XCTAssertTrue(Preferences.pinnedSectionEnabled(in: defaults))
    let prefs = Preferences(defaults: defaults)
    var flips = 0
    prefs.onClassicSidebarChange = { flips += 1 }
    XCTAssertFalse(prefs.classicSidebar)
    XCTAssertTrue(prefs.pinnedSectionEnabled)
    let dropped = Preferences.droppedClassicSidebarOns
    prefs.setBool(.classicSidebar, false)
    prefs.enableWorkspaceRow = false
    XCTAssertEqual(defaults.object(forKey: Preferences.Keys.classicSidebar) as? Bool, true, "hidden: the stored choice stays")
    XCTAssertEqual(Preferences.droppedClassicSidebarOns, dropped + 1, "the on that did nothing is counted, the off isn't")
    XCTAssertEqual(flips, 0)
    // Settings sync carries the stored choice, not the hidden off.
    XCTAssertTrue(prefs.syncedBool(.classicSidebar))
    prefs.setSyncedBool(.classicSidebar, false)
    prefs.setSyncedBool(.classicSidebar, true)
    XCTAssertEqual(flips, 0)

    prefs.classicSidebarShown = true
    XCTAssertTrue(prefs.classicSidebar, "the switch back: the choice it had")
    XCTAssertEqual(flips, 1)
    prefs.classicSidebar = false
    XCTAssertEqual(flips, 2)
    prefs.classicSidebarShown = false
    XCTAssertEqual(flips, 2, "choice off: losing the switch changes nothing")
    Preferences.classicSidebarShownDefault = true
    defaults.set(true, forKey: Preferences.Keys.classicSidebar)
    XCTAssertFalse(Preferences.pinnedSectionEnabled(in: defaults), "with the switch: the stored choice")
  }

  /// A launch of the app (`Preferences.prepareLaunch`): with nothing stored under Classic sidebar's key, a flagged
  /// account, or one past setup, starts with it on and the switch shown; a new account starts with it off. A stored
  /// choice wins. Without the flag the switch is hidden and the sidebar off.
  func testClassicSidebarAtLaunch() {
    defer { Preferences.classicSidebarShownDefault = false; Preferences.classicSidebarDefault = false }
    let flag = DewFlag.classicSidebar.rawValue
    let rows: [(label: String, stored: Bool?, flags: Set<String>?, setup: Bool, shown: Bool, on: Bool)] = [
      ("flagged, nothing stored, past setup", nil, [flag], true, true, true),
      ("flagged, nothing stored, in setup", nil, [flag, "developer"], false, true, true),
      ("flagged, stored off", false, [flag], true, true, false),
      ("unflagged, past setup", nil, [], true, false, false),
      ("unflagged, stored on", true, ["developer"], true, false, false),
      // Flags an older build cached, from before the flag had this name: known, so not flagged. The rollout must
      // reach that cache with the new name before this build launches, or the switch hides at launch.
      ("flags cached by an older build, without the new name", nil, ["an_older_flag_name"], true, false, false),
      ("a new account, flags not known yet", nil, nil, false, true, false),
      ("past setup, flags not known yet", nil, nil, true, true, true),
    ]
    for r in rows {
      TestDefaults.clear(suite)
      if let stored = r.stored { defaults.set(stored, forKey: Preferences.Keys.classicSidebar) }
      Preferences.prepareLaunch(in: defaults, flags: r.flags) { r.setup }
      XCTAssertEqual(Preferences.pinnedSectionEnabled(in: defaults), !r.on, r.label)
      let prefs = Preferences(defaults: defaults)
      XCTAssertEqual(prefs.classicSidebarShown, r.shown, r.label)
      XCTAssertEqual(prefs.classicSidebar, r.on, r.label)
      XCTAssertNotNil(defaults.object(forKey: Preferences.Keys.classicSidebar), "stored at once: \(r.label)")
    }
    // Its title: the build's own when it has one (official builds), else "Classic sidebar".
    XCTAssertEqual(Preferences.classicSidebarTitle(info: ["DewClassicSidebarTitle": "Old sidebar"]), "Old sidebar")
    for unset in [nil, "", "$(DEW_CLASSIC_SIDEBAR_TITLE)"] as [String?] {
      XCTAssertEqual(Preferences.classicSidebarTitle(info: unset.map { ["DewClassicSidebarTitle": $0] } ?? [:]), "Classic sidebar")
    }
  }

  /// A new account's first launch stores the Mac's first language as "Translate into" and all of them as "Never offer to
  /// translate", so finishing setup changes neither. Someone already using Dew keeps English (US) and no languages if they
  /// never picked any, and what's stored always stays, an empty list too.
  func testTranslationStartsFromTheMacsLanguagesOnlyOnANewAccount() {
    defer { Preferences.classicSidebarShownDefault = false; Preferences.classicSidebarDefault = false }
    let rows: [(label: String, stored: String?, storedNever: [String]?, launchedBefore: Bool, setup: Bool, language: String, never: [String])] = [
      ("a new account", nil, nil, false, false, "German", ["de", "en"]),
      ("a new account whose language is stored already", "French", nil, false, false, "French", ["de", "en"]),
      ("a new account whose list is stored already", nil, ["fr"], false, false, "German", ["fr"]),
      ("a new account whose list is stored empty", nil, [], false, false, "German", []),
      ("past setup, never picked", nil, nil, false, true, "English (US)", []),
      ("launched before, still in setup", nil, nil, true, false, "English (US)", []),
      ("past setup, picked", "French", ["it"], true, true, "French", ["it"]),
    ]
    for r in rows {
      TestDefaults.clear(suite)
      if r.launchedBefore { defaults.set(false, forKey: Preferences.Keys.classicSidebar) }
      if let stored = r.stored { defaults.set(stored, forKey: Preferences.Keys.preferredLanguage) }
      if let stored = r.storedNever { defaults.set(stored, forKey: Preferences.Keys.languagesWithTranslationDisabled) }
      Preferences.prepareLaunch(in: defaults, flags: [], languages: ["de-DE", "en-US"]) { r.setup }
      let prefs = Preferences(defaults: defaults)
      XCTAssertEqual(prefs.preferredLanguage, r.language, r.label)
      XCTAssertEqual(prefs.languagesWithTranslationDisabled, r.never, r.label)
      // One removed, then the next launch, setup finished and the Mac's languages changed since.
      prefs.languagesWithTranslationDisabled.removeAll { $0 == "en" }
      Preferences.prepareLaunch(in: defaults, flags: [], languages: ["fr-FR"]) { true }
      XCTAssertEqual(Preferences(defaults: defaults).preferredLanguage, r.language, "next launch: \(r.label)")
      XCTAssertEqual(Preferences(defaults: defaults).languagesWithTranslationDisabled, r.never.filter { $0 != "en" }, "next launch: \(r.label)")
    }
  }

  /// Developer mode reads off without its switch (no flag, not a dev build) whatever is stored, and setting it does
  /// nothing; with the switch it starts from the default (on in a dev build) and keeps what's set. It's this Mac's:
  /// settings sync never carries it.
  func testDeveloperModeOnlyWithTheSwitchAndNeverSynced() {
    defer { Preferences.developerModeShownDefault = false; Preferences.developerModeDefault = false }
    defaults.set(true, forKey: Preferences.Keys.developerMode)
    let hidden = Preferences(defaults: defaults)
    XCTAssertFalse(hidden.developerMode)
    hidden.setBool(.developerMode, false)
    XCTAssertEqual(defaults.object(forKey: Preferences.Keys.developerMode) as? Bool, true, "hidden: the stored choice stays")
    hidden.developerModeShown = true
    XCTAssertTrue(hidden.developerMode, "the switch shown: the choice it had")

    defaults.removeObject(forKey: Preferences.Keys.developerMode)
    Preferences.developerModeShownDefault = true
    Preferences.developerModeDefault = true
    let dev = Preferences(defaults: defaults)
    XCTAssertTrue(dev.developerMode, "a dev build: on until turned off")
    dev.developerMode = false
    XCTAssertFalse(Preferences(defaults: defaults).developerMode, "turned off stays off")
    XCTAssertFalse(LiveSyncRecords.syncedSwitches.contains(.developerMode))

    // Its Speed: this Mac's, kept while it's on; turned off, Normal, and Normal again when it's back on.
    let on = Preferences(defaults: defaults)
    on.developerMode = true
    on.developerSpeed = .fourTimesSlower
    XCTAssertEqual(Preferences(defaults: defaults).developerSpeed, .fourTimesSlower, "kept on this Mac")
    XCTAssertEqual(defaults.object(forKey: Preferences.Keys.developerSpeed) as? Double, 4, "stored as the number")
    XCTAssertNil(LiveSyncRecords.preferencesRecord(on)[Preferences.Keys.developerSpeed], "never synced")
    // A factor: the Developer menu's slider sets one between two choices, kept as it is.
    on.developerSpeedFactor = 37
    XCTAssertNil(on.developerSpeed, "between two choices")
    XCTAssertEqual(Preferences(defaults: defaults).developerSpeedFactor, 37, "kept on this Mac")
    defaults.set(900.0, forKey: Preferences.Keys.developerSpeed)
    XCTAssertEqual(Preferences(defaults: defaults).developerSpeedFactor, 1, "a stored factor out of range: Normal")
    on.developerSpeedFactor = 500
    XCTAssertEqual(on.developerSpeedFactor, 100, "100× slower at most")
    on.developerSpeedFactor = 0.1
    XCTAssertEqual(on.developerSpeedFactor, 0.5, "2× faster at most")
    // "Slow the whole clock": on by default; off, the factor is Dew's moves' and the clock runs as ever.
    on.developerSpeed = .fourTimesSlower
    XCTAssertTrue(on.developerSlowsWholeClock)
    XCTAssertEqual(on.developerClockRate, 0.25)
    XCTAssertEqual(on.developerMovesFactor, 1)
    on.developerSlowsWholeClock = false
    XCTAssertFalse(Preferences(defaults: defaults).developerSlowsWholeClock, "kept on this Mac")
    XCTAssertNil(LiveSyncRecords.preferencesRecord(on)[Preferences.Keys.developerSlowsWholeClock], "never synced")
    XCTAssertEqual(on.developerClockRate, 1)
    XCTAssertEqual(on.developerMovesFactor, 4)
    on.developerSlowsWholeClock = true
    on.developerMode = false
    XCTAssertEqual(on.developerSpeed, .normal)
    XCTAssertEqual(on.developerClockRate, 1)
    on.developerSpeed = .tenTimesSlower
    on.developerSlowsWholeClock = false
    on.developerMode = true
    XCTAssertEqual(on.developerSpeed, .normal, "off: a speed other than Normal isn't taken")
    XCTAssertTrue(on.developerSlowsWholeClock, "off: the checkbox isn't taken")
    // The account losing the `developer` flag does the same: given back, it starts at Normal.
    on.developerSpeed = .twiceSlower
    on.developerModeShown = false
    on.developerModeShown = true
    XCTAssertEqual(on.developerSpeed, .normal, "the flag lost and given back: Normal")
    XCTAssertEqual(Preferences(defaults: defaults).developerSpeed, .normal, "stored Normal")
  }

  /// Speed replaced Animation speed and Slow motion: what they stored carries over once (Slow motion's wins when both
  /// are set, and slows the whole clock; Animation speed's alone slows Dew's moves), and they go.
  func testDeveloperSpeedCarriesTheOldSettingsOver() {
    let rows: [(animation: String?, slowMotion: String?, factor: Double, wholeClock: Bool)] = [
      (nil, nil, 1, true),
      ("4x-slower", nil, 4, false),
      (nil, "10x-slower", 10, true),
      ("2x-faster", "4x-slower", 4, true),
      ("10x-slower", "normal", 10, false),
      ("normal", "normal", 1, true),
    ]
    for row in rows {
      let suite = TestDefaults.name("PreferencesParityTests.developerSpeed.")
      let defaults = UserDefaults(suiteName: suite)!
      defer { TestDefaults.clear(suite) }
      defaults.set(true, forKey: Preferences.Keys.developerMode)
      if let a = row.animation { defaults.set(a, forKey: Preferences.Keys.oldDeveloperAnimationSpeed) }
      if let m = row.slowMotion { defaults.set(m, forKey: Preferences.Keys.oldDeveloperSlowMotion) }
      Preferences.developerModeShownDefault = true
      defer { Preferences.developerModeShownDefault = false }
      let prefs = Preferences(defaults: defaults)
      let label = "\(row.animation ?? "none") + \(row.slowMotion ?? "none")"
      XCTAssertEqual(prefs.developerSpeedFactor, row.factor, label)
      XCTAssertEqual(prefs.developerSlowsWholeClock, row.wholeClock, label)
      XCTAssertNil(defaults.object(forKey: Preferences.Keys.oldDeveloperAnimationSpeed), "\(label): the old settings go")
      XCTAssertNil(defaults.object(forKey: Preferences.Keys.oldDeveloperSlowMotion), label)
      XCTAssertEqual(Preferences(defaults: defaults).developerSpeedFactor, row.factor, "\(label): read back from the new one")
    }
  }

  func testDevBundleIDs() {
    for id in ["com.dewbrowser.macos.dev", "com.dewbrowser.macos.appkit.dev", "com.dewbrowser.macos.dev.hiddendisplay"] {
      XCTAssertTrue(DeveloperMode.isDevBundleID(id), id)
    }
    for id in ["com.dewbrowser.macos", "com.dewbrowser.macos.developer", nil] as [String?] {
      XCTAssertFalse(DeveloperMode.isDevBundleID(id), id ?? "nil")
    }
  }

  /// Settings that are gone: the Liquid Glass switch and slider, Glass Window Background, the fade of unloaded
  /// pages' icons.
  func testRetiredSettingsAreRemoved() {
    let retired: [String: Any] = ["liquidGlass": false, "liquidGlassTint": 0.8, "glassBackground": true,
                                  "onlyColorLoadedTabIcons": true]
    for (key, value) in retired { defaults.set(value, forKey: key) }
    _ = Preferences(defaults: defaults)
    for key in retired.keys { XCTAssertNil(defaults.object(forKey: key), key) }
  }

  func testNotificationSettingAndLanguageAreStoredAsStrings() {
    let prefs = Preferences(defaults: defaults)
    prefs.notificationSetting = .currentWorkspace
    prefs.preferredLanguage = "French"
    prefs.sidebarPlacement = .right
    prefs.sidebarSpacing = .spacious
    prefs.textSize = .larger
    prefs.strongPasswordChoice = StrongPasswordChoice(length: 14, symbols: false)
    prefs.newPagePosition = .bottom
    prefs.favoriteRows = 4
    prefs.workspaceSwitchLanding = .newPage
    prefs.pageAfterClosing = .lastVisited
    XCTAssertEqual(defaults.string(forKey: Preferences.Keys.notificationSetting), "currentWorkspace")
    XCTAssertEqual(defaults.string(forKey: Preferences.Keys.preferredLanguage), "French")
    XCTAssertEqual(defaults.string(forKey: Preferences.Keys.sidebarPlacement), "right")
    XCTAssertEqual(defaults.string(forKey: Preferences.Keys.sidebarSpacing), "spacious")
    XCTAssertEqual(defaults.string(forKey: Preferences.Keys.newPagePosition), "bottom")
    XCTAssertEqual(defaults.string(forKey: Preferences.Keys.workspaceSwitchLanding), "new-page")
    let reloaded = Preferences(defaults: defaults)
    XCTAssertEqual(reloaded.notificationSetting, .currentWorkspace)
    XCTAssertEqual(reloaded.preferredLanguage, "French")
    XCTAssertEqual(reloaded.sidebarPlacement, .right)
    XCTAssertEqual(reloaded.sidebarSpacing, .spacious)
    XCTAssertEqual(reloaded.textSize, .larger)
    XCTAssertEqual(reloaded.strongPasswordChoice, StrongPasswordChoice(length: 14, symbols: false))
    XCTAssertEqual(reloaded.newPagePosition, .bottom)
    XCTAssertEqual(reloaded.favoriteRows, 4)
    XCTAssertEqual(reloaded.workspaceSwitchLanding, .newPage)
    XCTAssertEqual(reloaded.pageAfterClosing, .lastVisited)
  }

  func testDownloadsFolderAskMeFirstAndOther() {
    let prefs = Preferences(defaults: defaults)
    prefs.downloadsFolder = nil
    XCTAssertNil(Preferences(defaults: defaults).downloadsFolder, "Ask me first survives a relaunch")
    let other = URL(fileURLWithPath: "/tmp/dew-downloads", isDirectory: true)
    prefs.downloadsFolder = other
    XCTAssertEqual(Preferences(defaults: defaults).downloadsFolder?.path, other.path)
  }

  /// On a new account, "Translate into" is the first of the Mac's own languages, as the list names it, and "Never offer to
  /// translate" all of them, as the codes pages have.
  func testTranslationDefaultsFollowTheMacsLanguages() {
    let rows: [(languages: [String], name: String, never: [String])] = [
      // American English, whatever the Mac's region (UK and all: the language stays "en-US"), and those macOS files with it.
      (["en-US"], "English (US)", ["en"]), (["en-US", "en-GB"], "English (US)", ["en"]), (["en"], "English (US)", ["en"]),
      (["en-CA"], "English (US)", ["en"]), (["en-PH"], "English (US)", ["en"]), (["en-JP"], "English (US)", ["en"]),
      // British-style English.
      (["en-GB", "de-DE"], "English (UK)", ["en", "de"]), (["en-GB", "en-US"], "English (UK)", ["en"]),
      (["en-AU"], "English (UK)", ["en"]), (["en-NZ"], "English (UK)", ["en"]), (["en-IN"], "English (UK)", ["en"]),
      (["en-IE"], "English (UK)", ["en"]), (["en-ZA"], "English (UK)", ["en"]), (["en-SG"], "English (UK)", ["en"]),
      (["en-DE"], "English (UK)", ["en"]), (["en-FR"], "English (UK)", ["en"]),
      ([], "English (US)", []), (["fr"], "French", ["fr"]), (["de-DE"], "German", ["de"]), (["de-AT", "en-US"], "German", ["de", "en"]),
      (["de-AT", "en-US", "de-DE", "en-GB"], "German", ["de", "en"]), (["pt-BR", "pt-PT"], "Portuguese", ["pt"]),
      (["sr-Latn-RS"], "Serbian", ["sr"]), (["zh-Hans-CN"], "Chinese", ["zh"]), (["zh-Hant-TW", "zh-Hans-CN"], "Chinese (Traditional)", ["zh"]),
      (["zh-HK"], "Chinese (Traditional)", ["zh"]), (["nb-NO", "nn-NO"], "Norwegian", ["nb"]), (["no"], "Norwegian", ["nb"]),
      (["nn-NO"], "Norwegian", ["nb"]), (["fil-PH"], "Tagalog", ["tl"]), (["yue-Hant-HK", "zh-Hant-HK"], "Chinese (Traditional)", ["zh"]),
      (["yue-Hans-CN"], "Chinese", ["zh"]),
      // Not on the list: its English name, and its own code.
      (["br-FR", "fr-FR"], "Breton", ["br", "fr"]),
    ]
    for r in rows {
      XCTAssertEqual(TranslationLanguage.defaultPreferred(languages: r.languages), r.name, "\(r.languages)")
      XCTAssertEqual(TranslationLanguage.defaultNeverOffered(languages: r.languages), r.never, "\(r.languages)")
    }
    XCTAssertEqual(TranslationLanguage.all.count, 83)
    XCTAssertTrue(TranslationLanguage.all.contains { $0.name == "English (US)" && $0.icon == "🇺🇸" })
  }

  /// Settings › AI › Translate into shows the language in use: one typed in the translator, or the Mac's own when
  /// the list doesn't have it (Breton), is one of its choices (it showed nothing).
  func testTranslateIntoChoicesIncludeTheLanguageInUse() {
    let names = TranslationLanguage.all.map(\.name)
    XCTAssertEqual(TranslationLanguage.settingsChoices(current: "French").map(\.name), names)
    for current in ["Klingon", TranslationLanguage.defaultPreferred(languages: ["br-FR"])] {
      XCTAssertFalse(names.contains(current), current)
      XCTAssertEqual(TranslationLanguage.settingsChoices(current: current).map(\.name), names + [current])
    }
  }

  // MARK: Allow Animations

  func testAllowAnimationsOffMakesAnimationsInstant() {
    XCTAssertNil(AnimationPolicy(enabled: false)(.fastSnap))
    XCTAssertNotNil(AnimationPolicy(enabled: true)(.fastSnap))
    let saved = AnimationPolicy.app
    defer { AnimationPolicy.app = saved }
    AnimationPolicy.app = AnimationPolicy(enabled: false)
    var ran = false
    withAppAnimation(.fastSnap) { ran = true }
    XCTAssertTrue(ran, "the change still happens, without animation")
    XCTAssertNil(AnimationPolicy.app(.slowSmooth))
  }

  // MARK: Engine: third-party cookies, default site permissions, "Never" notifications

  func testPageAppearanceFollowsTheAppSettingAndMagicFollowsSystem() {
    let engine = MockBrowserEngine()
    let prefs = Preferences(defaults: defaults)
    let sync = EnginePreferences(engine: engine, preferences: prefs) { PagePreference.makeBaseDefault() }
    sync.applyAll()
    XCTAssertEqual(engine.colorScheme, .system, "Magic's native tint must not force the page's appearance")
    for (setting, expected) in [(ColorSchemeSetting.light, BrowserColorScheme.light), (.dark, .dark),
                                (.system, .system), (.light, .light), (.magic, .system)] {
      prefs.colorScheme = setting
      sync.applyColorScheme()
      XCTAssertEqual(engine.colorScheme, expected, "\(setting)")
    }
    // The Custom theme's Light / Dark reach pages as the Light and Dark themes do; its Auto follows the Mac
    // (pages that always followed the Mac under Custom would stay light with 🌙 on a light Mac).
    prefs.colorScheme = .custom
    for (appearance, expected) in [(CustomTheme.Appearance.dark, BrowserColorScheme.dark), (.light, .light), (.auto, .system)] {
      prefs.customTheme.appearance = appearance
      sync.applyColorScheme()
      XCTAssertEqual(engine.colorScheme, expected, "Custom, \(appearance)")
      // The palette says the same, in an incognito window too (the engine has one scheme for every profile).
      for incognito in [false, true] {
        let palette = Palette(setting: .custom, incognito: incognito)
        palette.customTheme = prefs.customTheme
        XCTAssertEqual(palette.webContentColorScheme, appearance.webViewColorScheme, "\(appearance), incognito \(incognito)")
      }
    }
  }

  func testThirdPartyCookiesAndSignInPromptsFollowThePreferences() {
    let engine = MockBrowserEngine()
    let prefs = Preferences(defaults: defaults)
    let sync = EnginePreferences(engine: engine, preferences: prefs) { PagePreference.makeBaseDefault() }
    sync.applyAll()
    XCTAssertEqual(engine.thirdPartyCookiesAllowed, false, "default: blocked")
    XCTAssertEqual(engine.defaultContentSettings[.signInPrompts], .allow, "sign-in prompts: allowed by default for every site")
    prefs.allowThirdPartyCookies = true
    sync.applyThirdPartyCookies()
    XCTAssertEqual(engine.thirdPartyCookiesAllowed, true)
    prefs.allowSignInPrompts = false
    sync.applySignInPrompts()
    XCTAssertEqual(engine.defaultContentSettings[.signInPrompts], .block, "Websites › Sign-in prompts off: blocked for every site")
  }

  func testHighRefreshRateOffThrottlesPagesTo60HzAtLaunch() {
    let prefs = Preferences(defaults: defaults)
    XCTAssertEqual(EnginePreferences.launchFeatures(prefs, onBattery: true), ["ThrottleMainFrameTo60Hz"],
                   "the default (When plugged in) on battery: 60 FPS")
    prefs.highRefreshRate = .off
    XCTAssertEqual(EnginePreferences.launchFeatures(Preferences(defaults: defaults), onBattery: false), ["ThrottleMainFrameTo60Hz"],
                   "Off, read at the next launch")
    prefs.highRefreshRate = .on
    XCTAssertEqual(EnginePreferences.launchFeatures(Preferences(defaults: defaults), onBattery: true), [], "read at the next launch")
  }

  func testPagesToolsForAgentsComeWithTheCommandLineAtLaunch() {
    let prefs = Preferences(defaults: defaults)
    prefs.highRefreshRate = .on
    XCTAssertEqual(EnginePreferences.launchFeatures(prefs, onBattery: nil), [], "off with the command line off")
    prefs.setBool(.allowCommandLineControl, true)
    XCTAssertEqual(EnginePreferences.launchFeatures(Preferences(defaults: defaults), onBattery: nil), ["WebMCP"],
                   "on with it, at the next launch")
  }

  func testDefaultRowBecomesEveryProfilesDefaultAndNeverBlocksNotifications() {
    let engine = MockBrowserEngine()
    let prefs = Preferences(defaults: defaults)
    let row = PagePreference.makeBaseDefault()
    let sync = EnginePreferences(engine: engine, preferences: prefs) { row }
    sync.applyAll()
    XCTAssertEqual(engine.defaultContentSettings[.notifications], .ask)
    XCTAssertEqual(engine.defaultContentSettings[.camera], .ask)
    XCTAssertEqual(engine.defaultContentSettings[.microphone], .ask)
    XCTAssertEqual(engine.defaultContentSettings[.geolocation], .ask)
    XCTAssertEqual(engine.defaultContentSettings[.autoplay], .allow)
    XCTAssertEqual(engine.defaultContentSettings[.ads], .block, "Dew Ad Blocker on")

    row.camera = .deny
    row.notifications = .always
    sync.applyDefaultContentSettings()
    XCTAssertEqual(engine.defaultContentSettings[.camera], .block)
    XCTAssertEqual(engine.defaultContentSettings[.notifications], .allow)

    prefs.notificationSetting = .none
    sync.applyDefaultContentSettings()
    XCTAssertEqual(engine.defaultContentSettings[.notifications], .block, "Never wins over the default row")
    prefs.notificationSetting = .currentWorkspace
    sync.applyDefaultContentSettings()
    XCTAssertEqual(engine.defaultContentSettings[.notifications], .allow, "only Never blocks at the engine")
  }
}
