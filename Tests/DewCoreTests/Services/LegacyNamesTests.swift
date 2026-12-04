import Security
import XCTest
@testable import DewCore

/// What an earlier build kept under its older names (`LegacyNames`): renamed at launch, or read as the
/// names now.
@MainActor
final class LegacyNamesTests: XCTestCase {
  private var root: URL!
  private var defaults: UserDefaults!
  private var suite: String!
  private let fm = FileManager.default

  override func setUp() async throws {
    root = fm.temporaryDirectory.appendingPathComponent("legacy-names-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    suite = "legacy-names-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)
  }

  override func tearDown() async throws {
    try? fm.removeItem(at: root)
    defaults.removePersistentDomain(forName: suite)
  }

  private func write(_ path: String, _ text: String = "x") throws {
    let url = root.appendingPathComponent(path)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  private func read(_ path: String) -> String? {
    (try? Data(contentsOf: root.appendingPathComponent(path))).flatMap { String(data: $0, encoding: .utf8) }
  }

  func migrate(keychain: FakeKeychain = FakeKeychain()) {
    LegacyNames.migrate(dataRoot: root, machineDefaults: defaults, keychain: keychain)
  }

  func testTheSessionTokensFileTakesItsNameNow() throws {
    try write(LegacyNames.tokenFile, "dew_ann")
    migrate()
    XCTAssertEqual(read(AccountDataFolders.tokenFileName), "dew_ann", "the session survives the update")
    XCTAssertNil(read(LegacyNames.tokenFile))
    XCTAssertEqual(FileDewTokenStore(url: root.appendingPathComponent(AccountDataFolders.tokenFileName)).load(), "dew_ann")
    // A token saved under the name now stays; the old file is left as it is.
    try write(LegacyNames.tokenFile, "dew_old")
    migrate()
    XCTAssertEqual(read(AccountDataFolders.tokenFileName), "dew_ann")
    XCTAssertEqual(read(LegacyNames.tokenFile), "dew_old")
  }

  func testTheEnginesOldLogsAreDeleted() throws {
    for folder in ["Chromium/", "Accounts/Chromium/"] {
      for log in LegacyNames.engineLogs { try write(folder + log, "log") }
      try write(folder + "dew-engine.log", "new")
    }
    migrate()
    for folder in ["Chromium/", "Accounts/Chromium/"] {
      for log in LegacyNames.engineLogs { XCTAssertNil(read(folder + log), folder + log) }
      XCTAssertEqual(read(folder + "dew-engine.log"), "new", "this build's log stays")
    }
  }

  func testEachProfilesMediaSitesTakeTheirNameNow() throws {
    try write("Chromium/" + LegacyNames.mediaOriginsFile, "root")
    try write("Accounts/Chromium/Account-1/" + LegacyNames.mediaOriginsFile, "ann")
    try write("Accounts/Chromium/Account-2/" + LegacyNames.mediaOriginsFile, "old")
    try write("Accounts/Chromium/Account-2/" + AccountDataFolders.mediaOriginsFileName, "bob")
    migrate()
    XCTAssertEqual(read("Chromium/" + AccountDataFolders.mediaOriginsFileName), "root", "without account data")
    XCTAssertEqual(read("Accounts/Chromium/Account-1/" + AccountDataFolders.mediaOriginsFileName), "ann", "an account's profile")
    XCTAssertNil(read("Accounts/Chromium/Account-1/" + LegacyNames.mediaOriginsFile))
    XCTAssertEqual(read("Accounts/Chromium/Account-2/" + AccountDataFolders.mediaOriginsFileName), "bob", "never replaced")
  }

  func testTheMacsSignInSettingsTakeTheirKeysNow() throws {
    let profile = Data("profile".utf8)
    defaults.set(profile, forKey: LegacyNames.accountDefaultsPrefix + "profile")
    defaults.set(["ann@x.com"], forKey: LegacyNames.accountDefaultsPrefix + "newAccounts")
    defaults.set(["stale@x.com"], forKey: DewAccount.newAccountsDefaultsKey)
    migrate()
    XCTAssertEqual(defaults.data(forKey: DewAccount.profileDefaultsKey), profile, "still signed in")
    XCTAssertEqual(defaults.stringArray(forKey: DewAccount.newAccountsDefaultsKey), ["ann@x.com"],
                   "an old key beside a new one was written after the move (an older build since): the newer value")
    for key in ["profile", "newAccounts"] {
      XCTAssertNil(defaults.object(forKey: LegacyNames.accountDefaultsPrefix + key), key)
    }
    XCTAssertTrue(MachineSettings.isMachineKey(DewAccount.profileDefaultsKey), "the Mac's, never moved into an account's folder")
  }

  func testACommandsIdFromBeforeTheRenameReadsAsItsIdNow() throws {
    let (old, new) = ("viewOlderPasswords", try XCTUnwrap(LegacyNames.commandIDs["viewOlderPasswords"]))
    XCTAssertEqual(CommandID.viewDewPasswords.rawValue, new)
    XCTAssertEqual(CommandID(old), .viewDewPasswords, "a button, a step or a script naming it")
    // A remap saved under the old id is the command's now; one saved under the id now wins.
    var saved = CommandSettings()
    saved.remappedCommands = [old: [Shortcut("p", .command)]]
    let decoded = try JSONDecoder().decode(CommandSettings.self, from: JSONEncoder().encode(saved))
    XCTAssertEqual(decoded.remappedCommands, [new: [Shortcut("p", .command)]])
    saved.remappedCommands[new] = [Shortcut("o", .command)]
    XCTAssertEqual(try JSONDecoder().decode(CommandSettings.self, from: JSONEncoder().encode(saved)).remappedCommands,
                   [new: [Shortcut("o", .command)]])
  }

  /// Pinned pages' and favorites' command ids from before sync format 1 name a command that exists, and read as its id
  /// now: in a remap, a button, a step, `dew run` or a synced record.
  func testPinnedPagesAndFavoritesCommandIdsFromBeforeReadAsTheirIdsNow() throws {
    for (old, new) in LegacyNames.pinAndFavoriteCommandIDs where !old.hasPrefix("goToApplet") || CommandRegistry.standard[CommandID(new)] != nil {
      XCTAssertNotNil(CommandRegistry.standard[CommandID(new)], "\(old) → \(new) is a command")
      XCTAssertEqual(CommandID(old).rawValue, new, old)
    }
    XCTAssertEqual(CommandID("lockMainPage"), .pinMainPage)
    XCTAssertEqual(CommandID("pinPageAsApplet"), .addPageToFavorites)
    XCTAssertEqual(CommandID("goToApplet2"), .goToFavorite(2))
    let buttons = try JSONDecoder().decode([CommandID].self, from: Data(#"["lockMainPage", "unpinApplet"]"#.utf8))
    XCTAssertEqual(buttons, [.pinMainPage, .unfavorite])
    XCTAssertEqual(DewSettings.setting("locked-pages-first")?.key, "pinned-pages-first", "a script's setting name from before")
    XCTAssertEqual(DewSettings.setting("peek_applet_links")?.key, "peek-favorite-links")
  }

  func testTheIncognitoHatFromBeforeTheRenameIsStillTheHat() {
    XCTAssertEqual(Workspace.incognitoIcon, DewSymbol.incognito.rawValue, "new incognito workspaces store the name now")
    for icon in [Workspace.incognitoIcon, LegacyNames.incognitoIcon] {
      XCTAssertTrue(Workspace.isIncognitoIcon(icon), icon)
      XCTAssertEqual(IconTextKind.classify(icon), .custom(.incognito), icon)
      XCTAssertEqual(SidebarGlyph.resolve(icon), .custom(.incognito), icon)
      let summary = WorkspaceSummary(title: "Incognito", icon: icon, isPrivate: true)
      XCTAssertEqual(summary.iconSpec, .custom(DewSymbol.incognito.rawValue), icon)
      XCTAssertEqual(IconText.titleWithIcon(summary), "Incognito", "the symbol's name is never shown as text")
    }
    XCTAssertFalse(Workspace.isIncognitoIcon("🏠"))
    XCTAssertFalse(Workspace.isIncognitoIcon(nil))
  }

  func testTheMocksMountFromBeforeTheRenameIsStillTheMock() throws {
    for path in [DewBackendConfig.mockAPIPath, LegacyNames.mockAPIPath] {
      let api = try XCTUnwrap(URL(string: "http://127.0.0.1:5000" + path))
      XCTAssertTrue(DewBackendConfig.isMock(api), path)
      XCTAssertEqual(DewBackendConfig.mock(api: api).appleRedirectURL, api.appendingPathComponent("apple-sign-in"), path)
    }
    XCTAssertFalse(DewBackendConfig.isMock(try XCTUnwrap(URL(string: "https://dev.example.test/api"))))
  }

  func testDewAgentsFilesAndSettingsTakeTheirNamesNow() throws {
    for (old, _) in LegacyNames.agentFiles where !old.contains(".") { try write(old + "/auto.log", "root") }
    for (old, _) in LegacyNames.agentFiles where old.contains(".") { try write(old, "root") }
    try write("Accounts/Account-1/" + (LegacyNames.agentFiles.first { !$0.key.contains(".") }!.key) + "/undo/a", "ann")
    let accountSettings = root.appendingPathComponent("Accounts/Account-1/" + AccountDataFolders.settingsFileName).standardizedFileURL.path
    let account = try XCTUnwrap(UserDefaults(suiteName: accountSettings))
    defer { account.removePersistentDomain(forName: accountSettings) }
    for (old, _) in LegacyNames.agentDefaults {
      defaults.set("mac \(old)", forKey: old)
      account.set("account \(old)", forKey: old)
    }
    migrate()
    for (old, new) in LegacyNames.agentFiles {
      XCTAssertNil(read(old.contains(".") ? old : old + "/auto.log"), old)
      XCTAssertEqual(read(new.contains(".") ? new : new + "/auto.log"), "root", new)
    }
    XCTAssertEqual(read("Accounts/Account-1/DewAgent/undo/a"), "ann", "an account's folder too")
    for (old, new) in LegacyNames.agentDefaults {
      XCTAssertEqual(defaults.string(forKey: new), "mac \(old)", new)
      XCTAssertEqual(account.string(forKey: new), "account \(old)", new)
      XCTAssertNil(defaults.object(forKey: old), old)
      XCTAssertNil(account.object(forKey: old), old)
    }
    // The table names the keys the code reads now.
    let keys: Set = [DewAgentSettings.Keys.model,
                     DewAgentSettings.Keys.efforts,
                     DewAgentSettings.Keys.setupUsed, DewAgentSettings.Keys.autoMode,
                     DewAgentSettings.Keys.autoModeSeal, AIFeature.summaries.earlierKey!, DewAgentSignInSettings.autoAllowKey,
                     DewAgentSignInSettings.autoAllowSealKey, DewAgentSignInSettings.autoOfferAnsweredKey,
                     DewAgentSiteSettings.autoDecideKey, DewAgentSiteSettings.autoDecideSealKey]
    XCTAssertTrue(keys.isSubset(of: Set(LegacyNames.agentDefaults.values)), "\(keys.subtracting(LegacyNames.agentDefaults.values))")
  }

  /// `value` as an earlier build's file has it: encoded now, then each name now written as its old one.
  private func before<T: Encodable>(_ value: T, _ names: [String: String], encoder: JSONEncoder = JSONEncoder()) throws -> Data {
    var text = String(decoding: try encoder.encode(value), as: UTF8.self)
    for (old, new) in names { text = text.replacingOccurrences(of: "\"\(new)\"", with: "\"\(old)\"") }
    return Data(text.utf8)
  }

  func testDewAgentsJSONFromBeforeTheRenameReadsWithItsNamesNow() throws {
    let passwords = PasswordsSettings(importedPasswords: true, dewAgentNever: ["a"], dewAgentAlways: ["b"], dewAgentKept: ["c"])
    let passwordsFile = root.appendingPathComponent("passwords.json")
    let old = try before(passwords, LegacyNames.agentPasswordsKeys)
    XCTAssertNotEqual(old, try JSONEncoder().encode(passwords), "written with the old keys")
    try old.write(to: passwordsFile)
    XCTAssertEqual(PasswordsSettings.load(passwordsFile), passwords, "the logins kept from Dew Agent stay kept")

    let onboarding = OnboardingStateStore(userDataDirectory: root)
    let state = OnboardingStateStore.State(completed: true, importEligibleForDewAgent: true, setUpWithDew: false)
    try before(state, LegacyNames.agentOnboardingKeys).write(to: onboarding.url)
    XCTAssertEqual(onboarding.load(), state)

    var ledger = HintLedger()
    ledger.records[HintID.askDew.rawValue] = HintRecord()
    ledger.tour.step = .dewAgentSetup
    ledger.tour.practiced = [.askDew]
    let hintEncoder = JSONEncoder()
    hintEncoder.dateEncodingStrategy = .secondsSince1970
    let hints = HintStore(userDataDirectory: root)
    try before(ledger, LegacyNames.agentHintNames, encoder: hintEncoder).write(to: hints.url)
    XCTAssertEqual(hints.find(), .ledger(ledger), "Ask Dew's hint and the tour's place are where they were")

    let event = JournalEvent(time: Date(timeIntervalSince1970: 100), kind: .dewAgentError, note: "x")
    XCTAssertEqual(try JSONDecoder().decode(JournalEvent.self, from: before(event, LegacyNames.agentJournalKinds)), event)

    let grant = AgentGrant(agentKey: AgentIdentity.dewAgent.key, agentName: "Dew Agent", site: "example.test", scope: .always, allowed: true)
    let grantsFile = root.appendingPathComponent(AgentGrantStore.fileName)
    try before([grant], [LegacyNames.agentID: AgentIdentity.dewAgent.key]).write(to: grantsFile)
    XCTAssertTrue(AgentGrantStore(file: grantsFile, isAlive: { _ in true }).hasDewAgentAnswers, "its answers are still its own")

    let unrelated = Data(#"{"note":"airy","n":1}"#.utf8)
    XCTAssertEqual(LegacyNames.renamed(json: unrelated, LegacyNames.agentHintNames), unrelated, "nothing to rename: as it is")
  }

  /// What other Macs, the server and analytics read keeps its old value, spelled once in `LegacyNames`: the enums' raw
  /// values are literals, so they're checked here.
  func testDewAgentsValuesOnTheWireKeepTheirOldNames() throws {
    let ids = [AgentThread.Kind.dewAgent.rawValue, AgentThread.TitleSource.dewAgent.rawValue, ButtonLayout.BuiltIn.dewAgent.rawValue,
               DewSymbol.dewAgent.rawValue, AnalyticsActor.dewAgent.rawValue, DrawnSymbol.agentMaker, LiveSyncRecords.dewAgentID]
    for id in ids { XCTAssertEqual(id, LegacyNames.agentID) }
    XCTAssertEqual(DewSymbol.dewAgentFilled.rawValue, LegacyNames.agentFilledSymbol)
    XCTAssertEqual(CommandID.setUpWithDew.rawValue, LegacyNames.setUpCommandID)
  }
}

