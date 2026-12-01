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
    let (old, new) = try XCTUnwrap(LegacyNames.commandIDs.first)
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
}
