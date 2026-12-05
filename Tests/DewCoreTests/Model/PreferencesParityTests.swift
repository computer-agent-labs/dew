import XCTest
@testable import DewCore

/// Preferences › every wired setting at the model level: default, stored value kept, and its effect.
@MainActor
final class PreferencesParityTests: XCTestCase {
  private var suite: String!
  private var defaults: UserDefaults!

  override func setUp() async throws {
    suite = "prefs-parity-\(UUID())"
    defaults = UserDefaults(suiteName: suite)!
  }

  override func tearDown() async throws {
    defaults.removePersistentDomain(forName: suite)
  }

  // MARK: Tips: the one switch

  /// Earlier builds bound Settings' "Tips and shortcut hints" to `reduceHints`. Someone who had turned it off there and
  /// never set Tips gets Tips off, once; a Tips value of their own always stands.
  func testReduceHintsTurnsTipsOffOnceWhenTipsWereNeverSet() {
    XCTAssertTrue(Preferences(defaults: defaults).enableNudges, "on by default")
    XCTAssertNil(defaults.object(forKey: Preferences.Keys.enableNudges), "nothing written for a default")

    defaults.set(true, forKey: Preferences.Keys.reduceHints)
    let migrated = Preferences(defaults: defaults)
    XCTAssertFalse(migrated.enableNudges)
    XCTAssertEqual(defaults.object(forKey: Preferences.Keys.enableNudges) as? Bool, false, "written, so it happens once")

    // Tips turned back on: `reduceHints` staying on (fewer hints) doesn't turn them off.
    migrated.enableNudges = true
    XCTAssertTrue(Preferences(defaults: defaults).enableNudges)
    XCTAssertTrue(Preferences(defaults: defaults).reduceHints)
  }

  func testATipsValueOfThePersonsOwnIsKept() {
    defaults.set(true, forKey: Preferences.Keys.reduceHints)
    defaults.set(true, forKey: Preferences.Keys.enableNudges)
    XCTAssertTrue(Preferences(defaults: defaults).enableNudges)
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
    XCTAssertFalse(prefs.reduceHints)
    XCTAssertTrue(prefs.pagePreviews, "page previews are on by default")
    XCTAssertFalse(prefs.missionControlOverlay, "\"Dew is here\" in Mission Control is off until turned on")
    XCTAssertFalse(prefs.orderedPinnedTabList)
    XCTAssertTrue(prefs.onlyColorLoadedTabIcons)
    XCTAssertTrue(prefs.enableAutomaticPageSuspension)
    XCTAssertEqual(prefs.pageUnloadDelay, PageUnloadDelay.standardOnThisMac, "Unload after: this Mac's default (testUnloadAfterDefaults…)")
    XCTAssertFalse(prefs.showURLInTitleBar)
    XCTAssertFalse(prefs.enableAutoHideTopBar, "Always show top bar: on")
    XCTAssertFalse(prefs.showLinksOnHover, "Preview URL: off")
    XCTAssertTrue(prefs.automaticPageWidthFit)
    XCTAssertFalse(prefs.classicSidebarShown, "Classic sidebar's switch is only the flagged accounts'")
    XCTAssertFalse(prefs.classicSidebar, "Classic sidebar is off, as a new account has it")
    XCTAssertTrue(prefs.enableWorkspaceRow, "the workspace row comes with Classic sidebar off")
    XCTAssertTrue(prefs.pinnedSectionEnabled, "and the Locked section")
    XCTAssertFalse(prefs.allowThirdPartyCookies, "`allowThirdPartyCookies = false` by default")
    XCTAssertTrue(prefs.allowSignInPrompts, "sites' sign-in prompts (FedCM) are on by default, as in Chrome")
    XCTAssertTrue(prefs.prefer60FPS, "the switch (Always) off; the choice is When plugged in (HighRefreshRateTests)")
    XCTAssertEqual(prefs.notificationSetting, .all)
    XCTAssertEqual(prefs.sidebarPlacement, .left, "the sidebar where it always was")
    XCTAssertEqual(prefs.textSize, .default, "text at today's sizes")
    XCTAssertTrue(prefs.preferHardwareVideoOnYouTube, "on by default")
    XCTAssertTrue(prefs.preloadTopSites, "preload top sites while typing is on by default")
    XCTAssertTrue(prefs.playProtectedVideoWithWebKit, "WebKit routing is on by default")
    XCTAssertTrue(prefs.peekFavoriteLinks, "Peek is on by default")
    XCTAssertTrue(prefs.peekPinnedPageLinks)
    XCTAssertTrue(prefs.localProjects, "local pages' projects are on until turned off")
    XCTAssertFalse(prefs.localProjectsKeepServers, "dev servers Dew started stop when it quits")
    XCTAssertFalse(prefs.allowCommandLineControl, "the dew command line tool is off until turned on")
    XCTAssertTrue(prefs.suggestions, "suggestions are on until turned off")
    XCTAssertTrue(prefs.shareUsageStats, "usage stats are on until turned off")
    XCTAssertEqual(prefs.downloadsFolder, Preferences.defaultDownloadsFolder, "default: the Downloads folder")
    XCTAssertEqual(prefs.preferredLanguage, TranslationLanguage.defaultPreferred())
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
      .automaticPageWidthFit: K.automaticPageWidthFit,
      .enableAutoHideTopbar: K.enableAutoHideTopBar, .enableAnimations: K.enableAnimations, .reduceHints: K.reduceHints,
      .pagePreviews: K.pagePreviews, .missionControlOverlay: K.missionControlOverlay,
      .orderedPinnedTabList: K.orderedPinnedTabList, .showUrlInTitleBar: K.showURLInTitleBar, .prefer60FPS: K.highRefreshRate,
      .enableNudges: K.enableNudges, .onlyColorLoadedTabIcons: K.onlyColorLoadedTabIcons,
      .preferHardwareVideoOnYouTube: K.preferHardwareVideoOnYouTube,
      .preloadTopSites: K.preloadTopSites,
      .playProtectedVideoWithWebKit: K.playProtectedVideoWithWebKit,
      .perPageProfiles: K.perPageProfiles,
      .peekFavoriteLinks: K.peekFavoriteLinks, .peekPinnedPageLinks: K.peekPinnedPageLinks, .localProjects: K.localProjects,
      .localProjectsKeepServers: K.localProjectsKeepServers,
      .allowCommandLineControl: K.allowCommandLineControl, .suggestions: K.suggestions, .shareUsageStats: K.shareUsageStats,
      .developerMode: K.developerMode, .continueAgentsAfterRestarts: K.continueAgentsAfterRestarts,
    ]
    XCTAssertEqual(Set(keys.keys), Set(AppPreference.allCases), "every AppPreference has a key")
    // camelCase, one key each, none of the system's, and none the name a moved value comes from.
    XCTAssertEqual(Set(keys.values).count, keys.count)
    let moved = Set(Preferences.legacyKeys.map(\.legacy) + ["prefer60FPS", K.legacyWorkspaceRow])
    for key in keys.values {
      XCTAssertTrue(key.first?.isLowercase == true && key.allSatisfy { $0.isLetter || $0.isNumber }, key)
      XCTAssertFalse(["NS", "Apple", "SU", "com."].contains(where: key.hasPrefix), key)
      XCTAssertFalse(moved.contains(key), key)
    }
    for key in AppPreference.allCases {
      let flipped = !prefs.bool(key)
      prefs.setBool(key, flipped)
      XCTAssertEqual(prefs.bool(key), flipped, "\(key)")
      // 120 FPS is stored as itself (earlier builds stored "prefer 60 FPS").
      let stored = key == .prefer60FPS ? !flipped : flipped
      XCTAssertEqual(defaults.object(forKey: keys[key]!) as? Bool, stored, "\(key) stored as a native Bool under \(keys[key]!)")
      XCTAssertEqual(Preferences(defaults: defaults).bool(key), flipped, "\(key) survives a relaunch")
    }
  }

  /// Earlier builds stored them under their original names: most keep them, as they were stored; the renamed ones move
  /// ("prefer60FPS" inverted), and their old keys go.
  func testValuesUnderEarlierNamesStayOrMove() {
    defaults.set(false, forKey: "enableAnimations")
    defaults.set(false, forKey: "prefer60FPS")
    defaults.set("dark", forKey: "preferredColorScheme")
    defaults.set(["fr"], forKey: "languagesWithTranslationDisabled")
    defaults.set("", forKey: "downloadsFolderURL")
    // Pinned pages' and favorites' switches from before sync format 1.
    defaults.set(true, forKey: "orderedLockedTabList")
    defaults.set(false, forKey: "peekAppletLinks")
    defaults.set(false, forKey: "peekLockedPageLinks")
    let prefs = Preferences(defaults: defaults)
    XCTAssertTrue(prefs.orderedPinnedTabList)
    XCTAssertFalse(prefs.peekFavoriteLinks)
    XCTAssertFalse(prefs.peekPinnedPageLinks)
    XCTAssertFalse(prefs.enableAnimations)
    XCTAssertFalse(prefs.prefer60FPS, "120 FPS was on")
    XCTAssertEqual(defaults.object(forKey: Preferences.Keys.highRefreshRate) as? Bool, true)
    XCTAssertEqual(prefs.colorScheme.rawValue, "dark")
    XCTAssertEqual(prefs.languagesWithTranslationDisabled, ["fr"])
    XCTAssertNil(prefs.downloadsFolder, "Ask me first")
    for kept in ["enableAnimations", "languagesWithTranslationDisabled"] { XCTAssertNotNil(defaults.object(forKey: kept), kept) }
    for old in ["prefer60FPS", "preferredColorScheme", "downloadsFolderURL", "orderedLockedTabList", "peekAppletLinks", "peekLockedPageLinks"] { XCTAssertNil(defaults.object(forKey: old), old) }
    defaults.set("light", forKey: "preferredColorScheme")
    XCTAssertEqual(Preferences(defaults: defaults).colorScheme, .dark, "a value already under the new name wins")
  }

  /// Dew Agent's model kept its original name too: it moves with the preferences, before the backend reads it.
  func testDewAgentSettingsUnderEarlierNamesMove() {
    defaults.set("smart", forKey: "chatBotModel")
    _ = Preferences(defaults: defaults)
    let dewAgent = DewAgentSettings(defaults: defaults)
    XCTAssertEqual(dewAgent.modelID, "smart", "an older tier name moves as it is, never rewritten to the default")
    XCTAssertNil(defaults.object(forKey: "chatBotModel"))
  }

  /// The "Workspace row" switch became Classic sidebar: a Mac that had the row on comes in with the
  /// Classic sidebar off (the row still shows), one that had it off with Classic sidebar on; the old key goes.
  func testWorkspaceRowSwitchBecomesClassicSidebar() {
    Preferences.classicSidebarShownDefault = true
    defer { Preferences.classicSidebarShownDefault = false }
    defaults.set(true, forKey: "enableWorkspaceRow")
    let rowOn = Preferences(defaults: defaults)
    XCTAssertFalse(rowOn.classicSidebar)
    XCTAssertTrue(rowOn.enableWorkspaceRow)
    XCTAssertNil(defaults.object(forKey: "enableWorkspaceRow"))

    defaults.removeObject(forKey: Preferences.Keys.classicSidebar)
    defaults.set(false, forKey: "enableWorkspaceRow")
    XCTAssertTrue(Preferences(defaults: defaults).classicSidebar)

    // A value already under the new key wins over a leftover old one.
    defaults.set(false, forKey: Preferences.Keys.classicSidebar)
    defaults.set(false, forKey: "enableWorkspaceRow")
    XCTAssertFalse(Preferences(defaults: defaults).classicSidebar)
    XCTAssertNil(defaults.object(forKey: "enableWorkspaceRow"))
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
  /// choice, or the workspace row's from before, wins. Without the flag the switch is hidden and the sidebar off.
  func testClassicSidebarAtLaunch() {
    defer { Preferences.classicSidebarShownDefault = false; Preferences.classicSidebarDefault = false }
    let flag = DewFlag.classicSidebar.rawValue
    let rows: [(label: String, stored: Bool?, row: Bool?, flags: Set<String>?, setup: Bool, shown: Bool, on: Bool)] = [
      ("flagged, nothing stored, past setup", nil, nil, [flag], true, true, true),
      ("flagged, nothing stored, in setup", nil, nil, [flag, "developer"], false, true, true),
      ("flagged, stored off", false, nil, [flag], true, true, false),
      ("flagged, the workspace row on from before", nil, true, [flag], true, true, false),
      ("unflagged, past setup", nil, nil, [], true, false, false),
      ("unflagged, stored on", true, nil, ["developer"], true, false, false),
      // Flags an older build cached, from before the flag had this name: known, so not flagged. The rollout must
      // reach that cache with the new name before this build launches, or the switch hides at launch.
      ("flags cached by an older build, without the new name", nil, nil, ["an_older_flag_name"], true, false, false),
      ("a new account, flags not known yet", nil, nil, nil, false, true, false),
      ("past setup, flags not known yet", nil, nil, nil, true, true, true),
    ]
    for r in rows {
      defaults.removePersistentDomain(forName: suite)
      if let stored = r.stored { defaults.set(stored, forKey: Preferences.Keys.classicSidebar) }
      if let row = r.row { defaults.set(row, forKey: Preferences.Keys.legacyWorkspaceRow) }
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

    // Its speeds: this Mac's, kept while it's on; turned off, Normal, and Normal again when it's back on.
    let on = Preferences(defaults: defaults)
    on.developerMode = true
    on.setDeveloperSpeed(.slowMotion, .fourTimesSlower)
    on.developerAnimationSpeed = .twiceSlower
    XCTAssertEqual(Preferences(defaults: defaults).developerSlowMotion, .fourTimesSlower, "kept on this Mac")
    XCTAssertNil(LiveSyncRecords.preferencesRecord(on)[Preferences.Keys.developerSlowMotion], "never synced")
    on.developerMode = false
    XCTAssertEqual(on.developerSlowMotion, .normal)
    on.developerSlowMotion = .tenTimesSlower
    on.developerMode = true
    XCTAssertEqual(on.developerSlowMotion, .normal, "off: a speed other than Normal isn't taken")
    XCTAssertEqual(on.developerAnimationSpeed, .normal, "back on: Normal")
    // The account losing the `developer` flag does the same: given back, it starts at Normal.
    on.developerSlowMotion = .twiceSlower
    on.developerModeShown = false
    on.developerModeShown = true
    XCTAssertEqual(on.developerSlowMotion, .normal, "the flag lost and given back: Normal")
    XCTAssertEqual(Preferences(defaults: defaults).developerSlowMotion, .normal, "stored Normal")
  }

  func testDevBundleIDs() {
    for id in ["com.dewbrowser.macos.dev", "com.dewbrowser.macos.appkit.dev", "com.dewbrowser.macos.dev.hiddendisplay"] {
      XCTAssertTrue(DeveloperMode.isDevBundleID(id), id)
    }
    for id in ["com.dewbrowser.macos", "com.dewbrowser.macos.developer", nil] as [String?] {
      XCTAssertFalse(DeveloperMode.isDevBundleID(id), id ?? "nil")
    }
  }

  /// Settings that are gone: the Liquid Glass switch and slider, Glass Window Background.
  func testRetiredSettingsAreRemoved() {
    let retired: [String: Any] = ["liquidGlass": false, "liquidGlassTint": 0.8, "glassBackground": true]
    for (key, value) in retired { defaults.set(value, forKey: key) }
    _ = Preferences(defaults: defaults)
    for key in retired.keys { XCTAssertNil(defaults.object(forKey: key), key) }
  }

  func testNotificationSettingAndLanguageAreStoredAsStrings() {
    let prefs = Preferences(defaults: defaults)
    prefs.notificationSetting = .currentWorkspace
    prefs.preferredLanguage = "French"
    prefs.sidebarPlacement = .right
    prefs.textSize = .larger
    XCTAssertEqual(defaults.string(forKey: Preferences.Keys.notificationSetting), "currentWorkspace")
    XCTAssertEqual(defaults.string(forKey: Preferences.Keys.preferredLanguage), "French")
    XCTAssertEqual(defaults.string(forKey: Preferences.Keys.sidebarPlacement), "right")
    let reloaded = Preferences(defaults: defaults)
    XCTAssertEqual(reloaded.notificationSetting, .currentWorkspace)
    XCTAssertEqual(reloaded.preferredLanguage, "French")
    XCTAssertEqual(reloaded.sidebarPlacement, .right)
    XCTAssertEqual(reloaded.textSize, .larger)
  }

  func testDownloadsFolderAskMeFirstAndOther() {
    let prefs = Preferences(defaults: defaults)
    prefs.downloadsFolder = nil
    XCTAssertNil(Preferences(defaults: defaults).downloadsFolder, "Ask me first survives a relaunch")
    let other = URL(fileURLWithPath: "/tmp/dew-downloads", isDirectory: true)
    prefs.downloadsFolder = other
    XCTAssertEqual(Preferences(defaults: defaults).downloadsFolder?.path, other.path)
  }

  func testPreferredLanguageDefaultFollowsTheSystemLanguage() {
    XCTAssertEqual(TranslationLanguage.defaultPreferred(languageCode: "en"), "English (US)")
    XCTAssertEqual(TranslationLanguage.defaultPreferred(languageCode: "fr"), "French")
    XCTAssertEqual(TranslationLanguage.defaultPreferred(languageCode: nil), "English (US)")
    XCTAssertEqual(TranslationLanguage.all.count, 83)
    XCTAssertTrue(TranslationLanguage.all.contains { $0.name == "English (US)" && $0.icon == "🇺🇸" })
  }

  /// Settings › AI › Translate into shows the language in use: one typed in the translator, or the Mac's own under a name
  /// the list spells otherwise (Norwegian Bokmål), is one of its choices (it showed nothing).
  func testTranslateIntoChoicesIncludeTheLanguageInUse() {
    let names = TranslationLanguage.all.map(\.name)
    XCTAssertEqual(TranslationLanguage.settingsChoices(current: "French").map(\.name), names)
    for current in ["Klingon", TranslationLanguage.defaultPreferred(languageCode: "nb")] {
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
    prefs.setBool(.prefer60FPS, true)    // the switch off: Off
    XCTAssertEqual(EnginePreferences.launchFeatures(Preferences(defaults: defaults), onBattery: false), ["ThrottleMainFrameTo60Hz"],
                   "Off (prefer 60 FPS), read at the next launch")
    prefs.setBool(.prefer60FPS, false)   // "High refresh rate (120 FPS)" on
    XCTAssertEqual(EnginePreferences.launchFeatures(Preferences(defaults: defaults), onBattery: true), [], "read at the next launch")
  }

  func testPagesToolsForAgentsComeWithTheCommandLineAtLaunch() {
    let prefs = Preferences(defaults: defaults)
    prefs.setBool(.prefer60FPS, false)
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
