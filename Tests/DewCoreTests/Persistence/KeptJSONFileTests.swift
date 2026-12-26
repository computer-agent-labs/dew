import XCTest
@testable import DewCore

/// An older Dew saving its JSON files after a newer one wrote them (`KeptJSONFile`): what it can't read (a newer Dew's
/// keys, values and list entries) is kept, and a file it can't read at all is set aside, never written over.
@MainActor
final class KeptJSONFileTests: XCTestCase {
  private let fm = FileManager.default
  private var dir: URL!

  override func setUp() async throws {
    dir = fm.temporaryDirectory.appendingPathComponent("kept-json-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    try? fm.removeItem(at: dir)
  }

  private func file(_ name: String, _ json: String) throws -> URL {
    let url = dir.appendingPathComponent(name)
    try Data(json.utf8).write(to: url)
    return url
  }

  private func stored(_ url: URL) throws -> JSONValue { try XCTUnwrap(JSONValue.decode(Data(contentsOf: url)), url.lastPathComponent) }

  private func setAside(_ name: String) throws -> [String] {
    try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(name + ".unreadable-") }
  }

  /// Each store, saving after a newer Dew wrote its file: a key and a value it can't read survive the save.
  func testSettingsKeepANewerDewsKeysAndValues() throws {
    // Shortcuts (`commands.json`): a newer style this build reads as its default.
    let commands = try file("commands.json", #"{"shortcutMappingMode": "chorded", "expertMode": true, "newerSetting": {"a": 1}}"#)
    let persistence = JSONFileSettingsPersistence(url: commands)
    var settings = try XCTUnwrap(persistence.load(), "one value it can't read doesn't lose the file")
    XCTAssertEqual(settings.shortcutMappingMode, CommandSettings().shortcutMappingMode)
    XCTAssertTrue(settings.expertMode)
    settings.expertMode = false
    persistence.save(settings)
    XCTAssertEqual(try stored(commands)["shortcutMappingMode"], "chorded", "a value it couldn't read, unchanged here, stays")
    XCTAssertEqual(try stored(commands)["newerSetting"], ["a": 1], "a key it doesn't know stays")
    XCTAssertEqual(try stored(commands)["expertMode"], false, "what it changed is saved")
    settings.shortcutMappingMode = .classic
    persistence.save(settings)
    XCTAssertEqual(try stored(commands)["shortcutMappingMode"], "traditional", "once changed here, this build's value")

    // Extensions (`extensions.json`): a newer shape of the account's list this build reads as empty.
    let extensions = try file("extensions.json", #"{"globalActiveIDs": ["a"], "account": {"x": 5}, "newerSetting": 1}"#)
    let ext = JSONFileExtensionSettingsPersistence(url: extensions)
    var extSettings = try XCTUnwrap(ext.load())
    XCTAssertEqual(extSettings.account, [:])
    extSettings.globalActiveIDs = ["a", "b"]
    ext.save(extSettings)
    XCTAssertEqual(try stored(extensions)["account"], ["x": 5])
    XCTAssertEqual(try stored(extensions)["newerSetting"], 1)
    XCTAssertEqual(try stored(extensions)["globalActiveIDs"], ["a", "b"])

    // Passwords (`passwords.json`).
    let passwords = try file("passwords.json", #"{"importedPasswords": true, "newerSetting": "kept"}"#)
    var pw = PasswordsSettings.load(passwords)
    XCTAssertTrue(pw.importedPasswords)
    pw.importedPasswords = false
    pw.save(to: passwords)
    XCTAssertEqual(try stored(passwords)["newerSetting"], "kept")
    XCTAssertEqual(try stored(passwords)["importedPasswords"], false)
  }

  func testAFileThatIsntThisBuildsShapeIsSetAsideNotWrittenOver() throws {
    let commands = try file("commands.json", "not json")
    JSONFileSettingsPersistence(url: commands).save(CommandSettings())
    XCTAssertEqual(try setAside("commands.json").count, 1)
    XCTAssertNotNil(JSONFileSettingsPersistence(url: commands).load(), "and this build's settings are written")

    // One that can't even be opened isn't written over either, and reads as the account's to give again.
    let closed = try file("closed.json", #"{"expertMode": true}"#)
    try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: closed.path)
    let unopened = JSONFileSettingsPersistence(url: closed)
    XCTAssertEqual(unopened.load()?.takesAccountAgain, true)
    unopened.save(CommandSettings())
    XCTAssertEqual(try setAside("closed.json").count, 1)
    XCTAssertNil(JSONFileSettingsPersistence(url: dir.appendingPathComponent("none.json")).load(), "no file: a new profile")

    let grants = try file(AgentGrantStore.fileName, #"{"aNewerShape": true}"#)
    let store = AgentGrantStore(file: grants, isAlive: { _ in true })
    store.record(grant("claude-code"), session: AgentSession(pid: 1, started: 1))
    XCTAssertEqual(try setAside(AgentGrantStore.fileName).count, 1, "not a list: set aside")
    XCTAssertEqual(try stored(grants).array?.count, 1)
  }

  private func grant(_ key: String) -> AgentGrant {
    AgentGrant(agentKey: key, agentName: key, site: "github.com", scope: .always, allowed: true)
  }

  /// The agents' answers (`agent-grants.json`): an answer of a kind this build doesn't know stays after its own.
  func testListsKeepEntriesThisBuildCantRead() throws {
    let newer: JSONValue = ["agentKey": "codex", "agentName": "Codex", "site": "x.com", "scope": "always", "allowed": true,
                            "kind": "files", "created": 0, "keyVersion": 2]
    let mine = try XCTUnwrap(JSONValue.decode(JSONEncoder().encode(grant("claude-code"))))
    let url = dir.appendingPathComponent(AgentGrantStore.fileName)
    try JSONEncoder().encode(JSONValue.array([mine, newer])).write(to: url)
    let store = AgentGrantStore(file: url, isAlive: { _ in true })
    XCTAssertEqual(store.grants.map(\.agentKey), ["claude-code"], "the one it can read, not none")
    store.record(grant("cursor"), session: AgentSession(pid: 1, started: 1))
    let saved = try XCTUnwrap(try stored(url).array)
    XCTAssertEqual(saved.count, 3)
    XCTAssertEqual(saved.last, newer, "kept as it was")
    store.removeAll(agentKey: "claude-code")
    XCTAssertEqual(try stored(url).array?.contains(newer), true, "and through a removal of others")

    // What the person takes back here goes, whatever its shape: never back in force in the newer Dew.
    var elsewhere = try XCTUnwrap(newer.object)
    elsewhere["site"] = "y.com"
    try JSONEncoder().encode(JSONValue.array([newer, .object(elsewhere)])).write(to: url)
    let again = AgentGrantStore(file: url, isAlive: { _ in true })
    again.record(AgentGrant(agentKey: "codex", agentName: "Codex", site: "x.com", scope: .always, allowed: false),
                 session: AgentSession(pid: 1, started: 1))
    XCTAssertEqual(try stored(url).array?.contains(newer), false, "a new answer for the agent and site replaces it")
    XCTAssertEqual(try stored(url).array?.contains(.object(elsewhere)), true, "the agent's answer for another site stays")
    again.removeAll(agentKey: "codex")
    XCTAssertEqual(try stored(url).array?.contains(.object(elsewhere)), false, "revoking the agent takes all of its answers")
  }

  /// Hindsight's waiting forgets (`hindsight-pending.json`): a clear this build can't read waits for a build that can.
  func testAWaitingForgetThisBuildCantReadIsNeverLost() async throws {
    let url = dir.appendingPathComponent("hindsight-pending.json")
    let newer: JSONValue = ["bySite": ["sites": ["x.com"]]]
    try JSONEncoder().encode(JSONValue.array([newer])).write(to: url)
    HindsightLink.append(.urlHashes(["abc"]), to: url)
    let afterAppend = try XCTUnwrap(try stored(url).array)
    XCTAssertEqual(afterAppend.count, 2)
    XCTAssertEqual(afterAppend.last, newer, "kept after this build's")

    let store = try HindsightStore(database: try HindsightDatabase.inMemory())
    await HindsightLink.applyPending(in: url, to: store)
    XCTAssertEqual(try stored(url).array, [newer], "this build's applied; the one it can't read still waits")

    HindsightLink.append(.range(from: nil, until: nil), to: url)
    XCTAssertEqual(try stored(url).array?.count, 1, "a clear of everything takes all of it, a newer Dew's too")
    await HindsightLink.applyPending(in: url, to: store)
    XCTAssertFalse(fm.fileExists(atPath: url.path), "nothing left: the file goes")
  }

  /// Dew Agent's sign-in log: a use this build can't read (a newer way of signing in) stays under its login.
  func testTheSignInLogKeepsUsesThisBuildCantRead() throws {
    let login = SavedCredential(host: "github.com", username: "octo")
    let other = SavedCredential(host: "gitlab.com", username: "octo")
    let date = "2026-12-01T10:00:00Z"
    let newerUse: JSONValue = ["date": .string(date), "site": "github.com", "path": "/login", "how": "passkey"]
    let readable: JSONValue = ["date": .string(date), "site": "github.com", "path": "/login", "how": "card"]
    let url = dir.appendingPathComponent("sign-ins.json")
    let file: JSONValue = ["uses": .object([login.id: [readable, newerUse], other.id: [newerUse]]), "newerKey": 1]
    try JSONEncoder().encode(file).write(to: url)

    var log = DewAgentSignInLog.load(url)
    XCTAssertEqual(log.uses[login.id]?.count, 1, "the use it can read, not an empty log")
    XCTAssertNil(log.uses[other.id])
    log.record(.init(date: Date(), site: "github.com", path: "/", how: .auto), for: login)
    log.save(to: url)
    let saved = try stored(url)
    XCTAssertEqual(saved["uses"]?[login.id]?.array?.count, 3)
    XCTAssertEqual(saved["uses"]?[login.id]?.array?.last, newerUse)
    XCTAssertEqual(saved["uses"]?[other.id], [newerUse], "a login it read nothing of keeps its list")
    XCTAssertEqual(saved["newerKey"], 1)
  }
}
