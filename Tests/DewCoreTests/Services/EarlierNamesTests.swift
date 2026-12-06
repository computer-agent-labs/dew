import Security
import XCTest
@testable import DewCore

extension XCTestCase {
  /// A made-up name standing in for the earlier one with `digest` (`EarlierNames.standIns`) until the test ends: the
  /// earlier names from before Dew Agent's rename are spelled nowhere, tests included.
  @discardableResult
  func standIn(_ name: String, for digest: String) -> String {
    EarlierNames.standIns[name] = digest
    addTeardownBlock { EarlierNames.standIns[name] = nil }
    return name
  }

  /// A stand-in for each name in `table` (digest to name now), by the name now: `earlier.<name now>`.
  func standIns(_ table: [String: String]) -> [String: String] {
    Dictionary(table.map { digest, now in (now, standIn("earlier.\(now)", for: digest)) }) { first, _ in first }
  }
}

/// What an earlier build kept under its earlier names (`EarlierNames`): renamed at launch, or read as the names now.
@MainActor
final class EarlierNamesTests: XCTestCase {
  private var root: URL!
  private var defaults: UserDefaults!
  private var suite: String!
  private let fm = FileManager.default

  override func setUp() async throws {
    root = fm.temporaryDirectory.appendingPathComponent("earlier-names-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    suite = "earlier-names-\(UUID().uuidString)"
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

  func migrate() {
    EarlierNames.migrate(dataRoot: root, machineDefaults: defaults)
  }

  /// Every table's earlier names are SHA-256 digests in lowercase hex, never the names themselves.
  func testEarlierNamesAreKnownOnlyByTheirDigests() {
    let tables = [EarlierNames.commandIDsByDigest, EarlierNames.agentSwitches, EarlierNames.migrationIDs, SigmaOSImportService.earlierMarks]
    let digests = tables.flatMap(\.keys) + Array(EarlierNames.seals.keys)
      + [EarlierNames.incognitoIcon, EarlierNames.builtInExtensionChoice, EarlierNames.nativeHostImportedFromKey, EarlierNames.agentID, EarlierNames.agentName, EarlierNames.agentReportColumn, EarlierNames.agentRunJournalTable]
    let hex = CharacterSet(charactersIn: "0123456789abcdef")
    for digest in digests {
      XCTAssertEqual(digest.count, 64, digest)
      XCTAssertTrue(digest.unicodeScalars.allSatisfy(hex.contains), digest)
    }
    XCTAssertEqual(EarlierNames.digest("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256, hex")
    XCTAssertEqual(EarlierNames.digest("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "the same, kept")
    XCTAssertTrue(EarlierNames.matches("x", EarlierNames.digest("x")))
    XCTAssertNil(EarlierNames.now("dewAgentChat", in: EarlierNames.agentSwitches), "a name now is no earlier one")
  }

  func testACommandsIdFromBeforeTheRenameReadsAsItsIdNow() throws {
    let new = CommandID.viewDewPasswords.rawValue
    let old = try XCTUnwrap(standIns(EarlierNames.commandIDsByDigest)[new], "Dew's passwords' earlier id, by digest")
    XCTAssertEqual(CommandID(old), .viewDewPasswords, "a button, a step or a script naming it")
    // A remap saved under the earlier id is the command's now; one saved under the id now wins.
    var saved = CommandSettings()
    saved.remappedCommands = [old: [Shortcut("p", .command)]]
    let decoded = try JSONDecoder().decode(CommandSettings.self, from: JSONEncoder().encode(saved))
    XCTAssertEqual(decoded.remappedCommands, [new: [Shortcut("p", .command)]])
    saved.remappedCommands[new] = [Shortcut("o", .command)]
    XCTAssertEqual(try JSONDecoder().decode(CommandSettings.self, from: JSONEncoder().encode(saved)).remappedCommands,
                   [new: [Shortcut("o", .command)]])
    // Set Up with Dew's earlier id is known by its digest too.
    let setUp = try XCTUnwrap(standIns(EarlierNames.commandIDsByDigest)[CommandID.setUpWithDew.rawValue])
    XCTAssertEqual(CommandID(setUp), .setUpWithDew)
    XCTAssertEqual(try JSONDecoder().decode([CommandID].self, from: Data("[\"\(setUp)\"]".utf8)), [.setUpWithDew], "a saved button")
  }

  /// Pinned pages' and favorites' command ids from before sync format 1 name a command that exists, and read as its id
  /// now: in a remap, a button, a step, `dew run` or a synced record.
  func testPinnedPagesAndFavoritesCommandIdsFromBeforeReadAsTheirIdsNow() throws {
    for (old, new) in EarlierNames.pinAndFavoriteCommandIDs where !old.hasPrefix("goToApplet") || CommandRegistry.standard[CommandID(new)] != nil {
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
    for icon in [Workspace.incognitoIcon, standIn("earlier.incognito", for: EarlierNames.incognitoIcon)] {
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

  func testTheAISwitchesTakeTheirKeysNow() throws {
    let keys = standIns(EarlierNames.agentSwitches)
    let accountSettings = root.appendingPathComponent("Accounts/Account-1/" + AccountDataFolders.settingsFileName).standardizedFileURL.path
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Accounts/Account-1"), withIntermediateDirectories: true)
    let account = try XCTUnwrap(UserDefaults(suiteName: accountSettings))
    defer { account.removePersistentDomain(forName: accountSettings) }
    for (_, old) in keys {
      defaults.set("mac \(old)", forKey: old)
      account.set("account \(old)", forKey: old)
    }
    defaults.set("unrelated", forKey: "dewAgentOther")
    migrate()
    for (new, old) in keys {
      XCTAssertEqual(defaults.string(forKey: new), "mac \(old)", new)
      XCTAssertEqual(account.string(forKey: new), "account \(old)", new)
      XCTAssertNil(defaults.object(forKey: old), old)
      XCTAssertNil(account.object(forKey: old), old)
    }
    XCTAssertEqual(defaults.string(forKey: "dewAgentOther"), "unrelated", "any other key stays")
    // The table names the keys the code reads now.
    XCTAssertEqual(Set([AIFeature.chat, .voice, .files, .agents, .summaries, .rewrite].map(\.key)), Set(EarlierNames.agentSwitches.values))
  }

  /// `value` as an earlier build's file has it: encoded now, then each name now written as its earlier one (`names`: a
  /// stand-in by its name now).
  private func before<T: Encodable>(_ value: T, _ names: [String: String], encoder: JSONEncoder = JSONEncoder()) throws -> Data {
    var text = String(decoding: try encoder.encode(value), as: UTF8.self)
    for (new, old) in names { text = text.replacingOccurrences(of: "\"\(new)\"", with: "\"\(old)\"") }
    return Data(text.utf8)
  }

  func testDewAgentsAnswersFromBeforeTheRenameAreStillItsOwn() throws {
    let grant = AgentGrant(agentKey: AgentIdentity.dewAgent.key, agentName: "Dew Agent", site: "example.test", scope: .always, allowed: true)
    let grantsFile = root.appendingPathComponent(AgentGrantStore.fileName)
    let agentID = standIn("earlier.agent", for: EarlierNames.agentID)
    try before([grant], [AgentIdentity.dewAgent.key: agentID]).write(to: grantsFile)
    XCTAssertTrue(AgentGrantStore(file: grantsFile, isAlive: { _ in true }).hasDewAgentAnswers, "its answers are still its own")

    let unrelated = Data(#"{"note":"airy","n":1}"#.utf8)
    XCTAssertEqual(EarlierNames.renamed(json: unrelated, AgentGrantStore.renamedNames), unrelated, "nothing to rename: as it is")
  }

  /// Dew Agent's values that were its earlier id before sync format 2 read as its value now, wherever they come in.
  func testDewAgentsEarlierIdReadsAsItsValuesNow() {
    let earlier = standIn("earlier.agent", for: EarlierNames.agentID)
    XCTAssertEqual(AgentThread.Kind(rawValue: earlier), .dewAgent)
    XCTAssertEqual(AgentThread.TitleSource(rawValue: earlier), .dewAgent)
    XCTAssertEqual(DrawnSymbol.maker(earlier), DrawnSymbol.agentMaker)
    XCTAssertEqual(AgentThread.Kind(rawValue: "someone"), nil, "an unknown kind stays unknown (read as outside where it's loaded)")
    XCTAssertEqual(DrawnSymbol.maker("someone"), "agent")
    for value in [AgentThread.Kind.dewAgent.rawValue, AgentThread.TitleSource.dewAgent.rawValue, DrawnSymbol.agentMaker,
                  LiveSyncRecords.dewAgentID, ButtonLayout.BuiltIn.dewAgent.rawValue] {
      XCTAssertEqual(value, "dewAgent", "one value now")
    }
  }
}
