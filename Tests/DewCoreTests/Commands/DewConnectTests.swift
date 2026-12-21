import XCTest
@testable import DewCore

/// `dew connect`: each settings format edited in place (other settings, comments and layout kept), entries that aren't
/// Dew's left alone, backups, removal, and the whole plan on a made-up home folder.
final class DewConnectTests: XCTestCase {
  var root: URL!
  var home: URL { root.appendingPathComponent("home", isDirectory: true) }

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("dew-connect-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  // MARK: JSON and JSONC

  let entry: DewJSONC.Ordered = .object([("command", .string("/usr/local/bin/dew")), ("args", .strings(["mcp"]))])

  func plain(_ data: Data) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: DewJSONC.strict(data)) as? [String: Any])
  }

  func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

  func testJSONMakesTheFileAndTheSection() throws {
    let added = try DewJSONC(Data()).setting("mcpServers", "dew", to: entry)
    XCTAssertEqual(text(added), "{\n  \"mcpServers\": {\n    \"dew\": {\n      \"command\": \"/usr/local/bin/dew\",\n      \"args\": [\"mcp\"]\n    }\n  }\n}\n")
    let section = try plain(added)["mcpServers"] as? [String: Any]
    XCTAssertEqual((section?["dew"] as? [String: Any])?["command"] as? String, "/usr/local/bin/dew")
  }

  func testJSONCKeepsCommentsOtherServersAndIndentation() throws {
    let source = """
      {
          // The person's own note.
          "theme": "dark",
          "mcpServers": {
              /* a server they added */
              "other": { "command": "other", "args": [] },
          },
          "editor.fontSize": 13, // trailing
      }

      """
    let added = try DewJSONC(Data(source.utf8)).setting("mcpServers", "dew", to: entry)
    let result = text(added)
    for line in ["    // The person's own note.", "        /* a server they added */", "        \"other\": { \"command\": \"other\", \"args\": [] },",
                 "    \"editor.fontSize\": 13, // trailing"] {
      XCTAssertTrue(result.contains(line + "\n"), "kept: \(line)")
    }
    XCTAssertTrue(result.contains("        \"dew\": {\n            \"command\": \"/usr/local/bin/dew\",\n            \"args\": [\"mcp\"]\n        }"), result)
    let parsed = try plain(added)
    XCTAssertEqual(parsed["theme"] as? String, "dark")
    XCTAssertEqual((parsed["mcpServers"] as? [String: Any])?.keys.sorted(), ["dew", "other"])
    // Taking it out again gives back the file it was.
    XCTAssertEqual(text(try DewJSONC(added).removing("mcpServers", "dew")), source)
  }

  func testJSONReplacesOnlyTheEntrysValue() throws {
    let source = "{\n  \"mcpServers\": {\n    \"dew\": {\"command\": \"old\"},\n    \"b\": {}\n  },\n  \"x\": 1\n}\n"
    let replaced = text(try DewJSONC(Data(source.utf8)).setting("mcpServers", "dew", to: entry))
    XCTAssertTrue(replaced.hasPrefix("{\n  \"mcpServers\": {\n    \"dew\": {\n      \"command\": \"/usr/local/bin/dew\""), replaced)
    XCTAssertTrue(replaced.hasSuffix("},\n    \"b\": {}\n  },\n  \"x\": 1\n}\n"), replaced)
  }

  func testJSONAddsToAnEmptySectionAndRemovesAnyMember() throws {
    let empty = text(try DewJSONC(Data("{\"servers\": {}}".utf8)).setting("servers", "dew", to: entry))
    XCTAssertNotNil((try plain(Data(empty.utf8))["servers"] as? [String: Any])?["dew"])
    for source in ["{\"s\": {\"dew\": 1, \"a\": 2}}", "{\"s\": {\"a\": 2, \"dew\": 1}}", "{\"s\": {\"a\": 2, \"dew\": 1,}}", "{\"s\": {\"dew\": 1}}"] {
      let removed = try DewJSONC(Data(source.utf8)).removing("s", "dew")
      // Strict JSON stays strict (Claude Code's and Claude Desktop's files aren't JSONC).
      let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: source.hasSuffix(",}}") ? DewJSONC.strict(removed) : removed) as? [String: Any], source)
      XCTAssertNil((parsed["s"] as? [String: Any])?["dew"], source)
      XCTAssertEqual((parsed["s"] as? [String: Any])?["a"] as? Int, source.contains("\"a\"") ? 2 : nil, source)
    }
  }

  func testJSONRefusesWhatItCantEditSafely() {
    XCTAssertThrowsError(try DewJSONC(Data("{\"mcpServers\": {\"dew\": 1, \"dew\": 2}}".utf8)).setting("mcpServers", "dew", to: entry))
    XCTAssertThrowsError(try DewJSONC(Data("{\"mcpServers\": []}".utf8)).setting("mcpServers", "dew", to: entry))
    XCTAssertThrowsError(try DewJSONC(Data("[1, 2]".utf8)))
    XCTAssertThrowsError(try DewJSONC(Data("{\"a\": ".utf8)))
    XCTAssertThrowsError(try DewJSONC(Data("{\"a\": 1} {}".utf8)))
  }

  // MARK: TOML

  let tomlEntry: [(String, DewTOML.Value)] = [("command", .string("/usr/local/bin/dew")), ("args", .strings(["mcp"])), ("tool_timeout_sec", .int(600))]

  func testTOMLAddsATableAndKeepsEverythingElse() throws {
    let source = """
      # Codex settings
      model = "o4"
      notes = \"\"\"
      [mcp_servers.dew]
      not a table: it's in a string
      \"\"\"

      [mcp_servers.other]
      command = "other" # theirs
      args = [
        "--flag",
      ]

      """
    let added = text(try DewTOML(Data(source.utf8)).setting(server: "dew", to: tomlEntry))
    XCTAssertEqual(added, source + "\n[mcp_servers.dew]\ncommand = \"/usr/local/bin/dew\"\nargs = [\"mcp\"]\ntool_timeout_sec = 600\n")
    let table = try XCTUnwrap(try DewTOML(Data(added.utf8)).server("dew"))
    XCTAssertEqual(table.command, "/usr/local/bin/dew")
    XCTAssertEqual(table.args, ["mcp"])
    XCTAssertEqual(try DewTOML(Data(added.utf8)).server("other")?.args, ["--flag"])
    // Removing it gives back the file.
    XCTAssertEqual(text(try DewTOML(Data(added.utf8)).removing(server: "dew")), source)
    XCTAssertEqual(text(try DewTOML(Data()).setting(server: "dew", to: tomlEntry)), "[mcp_servers.dew]\ncommand = \"/usr/local/bin/dew\"\nargs = [\"mcp\"]\ntool_timeout_sec = 600\n")
  }

  func testTOMLReplacesTheTableWhereItIs() throws {
    let source = "[mcp_servers.dew]\ncommand = 'dew'\nargs = [\"mcp\"]\n\n[mcp_servers.dew.env]\nA = \"1\"\n\n# next\n[profile]\nx = 1\n"
    let table = try XCTUnwrap(try DewTOML(Data(source.utf8)).server("dew"))
    XCTAssertEqual(table.command, "dew")
    XCTAssertEqual(table.lines, 0..<6)
    let replaced = text(try DewTOML(Data(source.utf8)).setting(server: "dew", to: tomlEntry))
    XCTAssertEqual(replaced, "[mcp_servers.dew]\ncommand = \"/usr/local/bin/dew\"\nargs = [\"mcp\"]\ntool_timeout_sec = 600\n\n# next\n[profile]\nx = 1\n")
  }

  func testTOMLRefusesInlineAndDottedServers() {
    for source in ["mcp_servers = { dew = { command = \"dew\" } }\n", "mcp_servers.dew.command = \"dew\"\n",
                   "[mcp_servers]\ndew = { command = \"dew\" }\n", "[mcp_servers]\ndew.command = \"dew\"\n",
                   "[mcp_servers.dew]\ncommand = \"a\"\n[x]\n[mcp_servers.dew.env]\n", "[mcp_servers.dew]\n[mcp_servers.dew]\n"] {
      XCTAssertThrowsError(try DewTOML(Data(source.utf8)).setting(server: "dew", to: tomlEntry), source)
    }
    XCTAssertThrowsError(try DewTOML(Data("[unclosed\n".utf8)))
  }

  // MARK: The plan, on a made-up home

  /// A skill as Dew writes it, from Dew `version`.
  func skillText(_ version: String) -> String {
    "---\nname: dew\nmetadata:\n  \(DewAgentGuide.marker)\n  dew-version: \"\(version)\"\n---\n# Dew \(version)\n"
  }

  func makeDew(production: Bool = true, profile: URL? = nil, version: String? = nil) throws -> DewConnect.Dew {
    let app = root.appendingPathComponent("Dew.app", isDirectory: true)
    let tool = DewInstaller.tool(inApp: app)
    try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: tool.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
    let skill = DewAgentGuide.skillCopy(in: root.appendingPathComponent("profile"))
    return DewConnect.Dew(tool: tool, app: app, profile: profile, isProduction: production, skill: skill,
                          skillText: version.map(skillText) ?? "---\nname: dew\nmetadata:\n  \(DewAgentGuide.marker)\n---\n# Dew\n", toolCount: 30)
  }

  func machine(_ environment: [String: String] = [:]) -> DewConnect.Machine {
    DewConnect.Machine(home: home, environment: environment, commandFolders: [home.appendingPathComponent(".local/bin")])
  }

  func make(_ paths: String...) throws {
    for path in paths { try FileManager.default.createDirectory(at: home.appendingPathComponent(path), withIntermediateDirectories: true) }
  }

  func write(_ text: String, to path: String) throws {
    let url = home.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  func read(_ path: String) throws -> String { try String(contentsOf: home.appendingPathComponent(path), encoding: .utf8) }

  func link(_ path: String) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: home.appendingPathComponent(path).path) }

  func actions(_ plan: DewConnect.Plan) -> [String] {
    plan.steps.map { "\($0.kind == .command ? "command" : $0.agents.map(\.rawValue).joined(separator: "+")) \($0.kind.rawValue) \($0.action.rawValue)" }
  }

  func testFindsAgentsByTheirFolders() throws {
    try make(".claude", ".codex", "Library/Application Support/Claude", ".cursor", ".config/opencode")
    XCTAssertEqual(DewConnect.detected(on: machine()), [.claudeCode, .codex, .cursor, .opencode, .claudeDesktop])
    // Where the person moved them.
    let moved = machine(["CODEX_HOME": root.appendingPathComponent("codex").path, "XDG_CONFIG_HOME": root.appendingPathComponent("xdg").path])
    XCTAssertEqual(DewConnect.detected(on: moved), [.claudeCode, .cursor, .claudeDesktop])
    try FileManager.default.createDirectory(at: root.appendingPathComponent("codex"), withIntermediateDirectories: true)
    XCTAssertEqual(DewConnect.detected(on: moved), [.claudeCode, .codex, .cursor, .claudeDesktop])
  }

  func testNoAgentsHereSaysSoRatherThanNamingNone() throws {
    let dew = try makeDew()
    let plan = DewConnect.plan(.init(), dew: dew, on: machine())
    XCTAssertEqual(actions(plan), ["command command add"])
    let shown = DewConnect.text(plan, done: false, machine: machine(), dew: dew)
    XCTAssertTrue(shown.hasPrefix("No AI agents found here, so only the dew command."), shown)
    XCTAssertFalse(shown.contains(" to :"), shown)
  }

  func testConnectsSkillsForShellsAndMCPForClaudeDesktop() throws {
    try make(".claude", ".codex", "Library/Application Support/Claude")
    try write("{\n  \"globalShortcut\": \"\",\n  \"mcpServers\": {\n    \"other\": {\"command\": \"x\"}\n  }\n}\n",
              to: "Library/Application Support/Claude/claude_desktop_config.json")
    let dew = try makeDew()
    let plan = DewConnect.plan(.init(), dew: dew, on: machine())
    XCTAssertEqual(actions(plan), ["command command add", "claude-code skill add", "codex skill add", "claude-desktop mcp add"])
    XCTAssertTrue(DewConnect.text(plan, done: false, machine: machine(), dew: dew).contains("an MCP server's 30 tools"))

    let done = DewConnect.apply(plan, dew: dew, on: machine(), now: Date(timeIntervalSince1970: 0))
    XCTAssertFalse(done.steps.contains { $0.action == .failed }, "\(done.steps)")
    XCTAssertEqual(link(".local/bin/dew"), dew.tool.path)
    XCTAssertEqual(link(".claude/skills/dew"), dew.skill.path)
    XCTAssertEqual(link(".agents/skills/dew"), dew.skill.path)
    XCTAssertTrue(try read(".claude/skills/dew/SKILL.md").contains("# Dew"))
    let config = try plain(Data(try read("Library/Application Support/Claude/claude_desktop_config.json").utf8))
    let servers = try XCTUnwrap(config["mcpServers"] as? [String: Any])
    XCTAssertEqual(servers["dew"] as? NSDictionary, ["command": home.appendingPathComponent(".local/bin/dew").path, "args": ["mcp"]])
    XCTAssertNotNil(servers["other"])
    XCTAssertEqual(config["globalShortcut"] as? String, "")
    // The file it was, in Dew's own folder, the person's alone.
    let backup = try XCTUnwrap(done.steps.last?.backup)
    XCTAssertTrue(backup.hasPrefix(dew.backups.path + "/claude_desktop_config.json-") && backup.hasSuffix("/\(Self.stamp(0))"), backup)
    XCTAssertTrue(try String(contentsOfFile: backup, encoding: .utf8).contains("\"other\""))
    XCTAssertEqual(try permissions(backup), 0o600)
    XCTAssertEqual(try permissions(URL(fileURLWithPath: backup).deletingLastPathComponent().path), 0o700)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent("Library/Application Support/Claude").path), ["claude_desktop_config.json"])
    // Again: nothing to do.
    let again = DewConnect.plan(.init(), dew: dew, on: machine())
    XCTAssertFalse(again.changes, "\(actions(again))")
  }

  func permissions(_ path: String) throws -> Int {
    try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber).intValue
  }

  static func stamp(_ seconds: TimeInterval) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter.string(from: Date(timeIntervalSince1970: seconds))
  }

  func testMCPEverywhereAndNowhere() throws {
    try make(".codex", ".gemini", "Library/Application Support/Code/User", ".config/opencode", "Library/Application Support/Claude")
    try write("model = \"o4\"\n", to: ".codex/config.toml")
    let dew = try makeDew()
    let everywhere = DewConnect.apply(DewConnect.plan(.init(mcp: true), dew: dew, on: machine()), dew: dew, on: machine())
    XCTAssertEqual(actions(everywhere).filter { $0.contains("mcp") },
                   ["codex mcp add", "gemini mcp add", "opencode mcp add", "vscode mcp add", "claude-desktop mcp add"])
    let command = home.appendingPathComponent(".local/bin/dew").path
    XCTAssertEqual(try read(".codex/config.toml"), "model = \"o4\"\n\n[mcp_servers.dew]\ncommand = \"\(command)\"\nargs = [\"mcp\"]\ntool_timeout_sec = 600\n")
    let vscode = try plain(Data(try read("Library/Application Support/Code/User/mcp.json").utf8))
    XCTAssertEqual((vscode["servers"] as? [String: Any])?["dew"] as? NSDictionary, ["type": "stdio", "command": command, "args": ["mcp"]])
    let opencode = try plain(Data(try read(".config/opencode/opencode.json").utf8))
    XCTAssertEqual((opencode["mcp"] as? [String: Any])?["dew"] as? NSDictionary, ["type": "local", "command": [command, "mcp"], "enabled": true])
    // One link for every agent but Claude Code: they all read ~/.agents/skills.
    XCTAssertEqual(actions(everywhere).filter { $0.contains("skill") }, ["codex+gemini+opencode+vscode skill add"])
    XCTAssertEqual(link(".agents/skills/dew"), dew.skill.path)
    // A new settings file is the person's alone.
    let permissions = try FileManager.default.attributesOfItem(atPath: home.appendingPathComponent(".gemini/settings.json").path)[.posixPermissions] as? NSNumber
    XCTAssertEqual(permissions?.intValue, 0o600)

    let nowhere = DewConnect.plan(.init(agents: [.claudeDesktop, .codex], mcp: false), dew: dew, on: machine())
    // The skill's folder is named for every agent here that reads it.
    XCTAssertEqual(actions(nowhere), ["command command unchanged", "codex+gemini+opencode+vscode skill unchanged"])
  }

  func testLeavesWhatIsntDewsAlone() throws {
    try make(".claude/skills/dew", ".cursor")
    try write("my own skill", to: ".claude/skills/dew/SKILL.md")
    try write("{\"mcpServers\": {\"dew\": {\"command\": \"/opt/dew-the-other-tool\"}}}", to: ".cursor/mcp.json")
    let dew = try makeDew()
    let plan = DewConnect.plan(.init(mcp: true), dew: dew, on: machine())
    XCTAssertEqual(actions(plan), ["command command add", "claude-code skill left-alone", "cursor skill add", "claude-code mcp add", "cursor mcp left-alone"])
    XCTAssertTrue(DewConnect.text(plan, done: false, machine: machine(), dew: dew).contains("~/.cursor/mcp.json left alone: a different \"dew\" server; --replace replaces it"))
    // Setup has no Replace and no Terminal: its lines say what's in the way and how to clear it, without the flags.
    let setup = plan.steps.filter { $0.action == .leftAlone }.map { DewConnect.setupLine($0, machine: machine()) }
    XCTAssertEqual(setup, ["Claude Code: ~/.claude/skills/dew is another skill, so Dew left it. Move it, then try again.",
                           "Cursor: ~/.cursor/mcp.json has another \"dew\" server, so Dew left it. Take it out, then try again."])
    _ = DewConnect.apply(plan, dew: dew, on: machine())
    XCTAssertEqual(try read(".claude/skills/dew/SKILL.md"), "my own skill")
    XCTAssertTrue(try read(".cursor/mcp.json").contains("dew-the-other-tool"))
    // --replace replaces them.
    let replaced = DewConnect.apply(DewConnect.plan(.init(mcp: true, replace: true), dew: dew, on: machine()), dew: dew, on: machine())
    XCTAssertEqual(actions(replaced).filter { $0.contains("update") }, ["claude-code skill update", "cursor mcp update"])
    XCTAssertEqual(link(".claude/skills/dew"), dew.skill.path)
    // The skill it replaced is kept, and the result says where.
    let kept = try XCTUnwrap(replaced.steps.first { $0.kind == .skill && $0.action == .update }?.backup)
    XCTAssertTrue(kept.hasPrefix(dew.backups.path + "/skills/"), kept)
    XCTAssertEqual(try String(contentsOfFile: kept + "/SKILL.md", encoding: .utf8), "my own skill")
    XCTAssertTrue(DewConnect.text(replaced, done: true, machine: machine(), dew: dew).contains("What was replaced is kept in"))
    // Removing never takes what isn't Dew's: the replaced ones are Dew's now.
    XCTAssertFalse(try read(".cursor/mcp.json").contains("dew-the-other-tool"))
  }

  /// A skill link Dew can't make says where and why in words, never the temporary link's name; Settings' row, which
  /// already names the folder, gets it without the path. Setup's lines for a `dew` command in the way have no flags.
  func testWhatStopsALinkOrTheCommandIsSaidInWords() throws {
    try make("Library/Application Support/Code/User")
    let dew = try makeDew()
    let files = FileManager.default
    let skills = home.appendingPathComponent(".agents/skills")
    func failure() -> DewConnect.Step? {
      let done = DewConnect.apply(DewConnect.plan(.init(agents: [.vscode], parts: [.skill]), dew: dew, on: machine()), dew: dew, on: machine())
      return done.steps.first { $0.action == .failed }
    }
    // A skills folder Dew can't write in.
    try files.createDirectory(at: skills, withIntermediateDirectories: true)
    try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: skills.path)
    defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: skills.path) }
    let readOnly = try XCTUnwrap(failure())
    XCTAssertEqual(readOnly.reason, "Dew can't write in ~/.agents/skills")
    XCTAssertEqual(readOnly.brief, "Dew can't write there")
    XCTAssertEqual(DewConnect.setupLine(readOnly, machine: machine()), "VS Code: Dew can't write in ~/.agents/skills")
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: skills.path)
    // A file where a folder on the way should be.
    try files.removeItem(at: home.appendingPathComponent(".agents"))
    try write("not a folder", to: ".agents")
    let notFolder = try XCTUnwrap(failure())
    XCTAssertEqual(notFolder.reason, "~/.agents isn't a folder")
    XCTAssertEqual(notFolder.brief, ".agents isn't a folder")
    // The JSON keeps to the reason.
    XCTAssertFalse(String(decoding: try JSONEncoder().encode(notFolder), as: UTF8.self).contains("brief"))

    // Another program's dew where Dew would put its own, and nowhere Dew can write.
    try files.removeItem(at: home.appendingPathComponent(".agents"))
    try write("#!/bin/sh\n", to: ".local/bin/dew")
    let other = try XCTUnwrap(DewConnect.plan(.init(agents: [.vscode]), dew: dew, on: machine()).steps.first { $0.kind == .command })
    XCTAssertEqual(DewConnect.setupLine(other, machine: machine()), "Dew CLI: ~/.local/bin/dew is another program, so Dew left it. Move it, then try again.")
    try files.removeItem(at: home.appendingPathComponent(".local/bin"))
    try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home.appendingPathComponent(".local").path)
    defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.appendingPathComponent(".local").path) }
    let nowhere = try XCTUnwrap(DewConnect.plan(.init(agents: [.vscode]), dew: dew, on: machine()).steps.first { $0.kind == .command })
    XCTAssertEqual(nowhere.action, .blocked)
    XCTAssertEqual(DewConnect.setupLine(nowhere, machine: machine()), "Dew CLI: Dew can't write in ~/.local/bin")
    // A plain-words fix after the semicolon stays whole in setup.
    try files.createDirectory(at: home.appendingPathComponent(".cursor"), withIntermediateDirectories: true)
    try #"{"mcpServers": {"dew": {"command": "a"}, "dew": {"command": "b"}}}"#.write(to: home.appendingPathComponent(".cursor/mcp.json"), atomically: true, encoding: .utf8)
    let twice = try XCTUnwrap(DewConnect.plan(.init(agents: [.cursor], mcp: true), dew: dew, on: machine()).steps.first { $0.kind == .mcp })
    XCTAssertEqual(DewConnect.setupLine(twice, machine: machine()), "Cursor: \"dew\" is in the settings twice; remove one first")
  }

  func testUpdatesDewsOwnEntriesAndKeepsWhatThePersonAdded() throws {
    try make(".claude", ".claude/skills/dew")
    // A copy from `dew skill install`, and an entry from `claude mcp add` with an old path.
    try write("---\nmetadata:\n  \(DewAgentGuide.marker)\n---\nold", to: ".claude/skills/dew/SKILL.md")
    try write("{\"mcpServers\": {\"dew\": {\"type\": \"stdio\", \"command\": \"/old/dew\", \"args\": [\"mcp\"], \"env\": {\"A\": \"1\"}}}}", to: ".claude.json")
    let dew = try makeDew()
    let plan = DewConnect.plan(.init(mcp: true), dew: dew, on: machine())
    XCTAssertEqual(actions(plan), ["command command add", "claude-code skill update", "claude-code mcp update"])
    _ = DewConnect.apply(plan, dew: dew, on: machine())
    XCTAssertEqual(link(".claude/skills/dew"), dew.skill.path)
    let entry = try XCTUnwrap((try plain(Data(try read(".claude.json").utf8))["mcpServers"] as? [String: Any])?["dew"] as? [String: Any])
    XCTAssertEqual(entry["command"] as? String, home.appendingPathComponent(".local/bin/dew").path)
    XCTAssertEqual(entry["env"] as? NSDictionary, ["A": "1"])
  }

  func testDisconnectTakesOutOnlyDews() throws {
    try make(".claude", ".codex", "Library/Application Support/Claude")
    try write("[mcp_servers.other]\ncommand = \"o\"\n", to: ".codex/config.toml")
    let dew = try makeDew()
    _ = DewConnect.apply(DewConnect.plan(.init(mcp: true), dew: dew, on: machine()), dew: dew, on: machine())
    try make(".agents/skills/other")
    try write("theirs", to: ".agents/skills/other/SKILL.md")
    let plan = DewConnect.plan(.init(remove: true), dew: dew, on: machine())
    XCTAssertEqual(actions(plan), ["claude-code skill remove", "codex+cursor+gemini+opencode+windsurf+vscode skill remove",
                                   "claude-code mcp remove", "codex mcp remove", "claude-desktop mcp remove"])
    let done = DewConnect.apply(plan, dew: dew, on: machine())
    XCTAssertFalse(done.steps.contains { $0.action == .failed }, "\(done.steps)")
    // A second backup in the same second gets a name of its own.
    XCTAssertEqual(Set(done.steps.compactMap(\.backup)).count, done.steps.compactMap(\.backup).count)
    XCTAssertNil(link(".claude/skills/dew"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/dew").path))
    XCTAssertEqual(try read(".codex/config.toml"), "[mcp_servers.other]\ncommand = \"o\"\n")
    XCTAssertEqual(try read(".agents/skills/other/SKILL.md"), "theirs")
    XCTAssertNil((try plain(Data(try read(".claude.json").utf8))["mcpServers"] as? [String: Any])?["dew"])
    // The dew command and the skill's copy stay (dew install's, and the app's).
    XCTAssertNotNil(link(".local/bin/dew"))
    XCTAssertFalse(DewConnect.plan(.init(remove: true), dew: dew, on: machine()).changes)
  }

  func testTheRestOfAFileMayChangeAfterThePlanButNotDewsEntry() throws {
    try make(".claude")
    let path = ".claude.json"
    try write("{\"numStartups\": 1}", to: path)
    let dew = try makeDew()
    let plan = DewConnect.plan(.init(agents: [.claudeCode], mcp: true), dew: dew, on: machine())
    // Claude Code saves its file all the time: the plan, its fingerprint and the write go by Dew's entry alone.
    try write("{\"numStartups\": 2}", to: path)
    XCTAssertEqual(DewConnect.plan(.init(agents: [.claudeCode], mcp: true), dew: dew, on: machine()).fingerprint, plan.fingerprint)
    let done = DewConnect.apply(plan, dew: dew, on: machine())
    XCTAssertFalse(done.steps.contains { $0.action == .failed }, "\(done.steps)")
    let written = try plain(Data(try read(path).utf8))
    XCTAssertEqual(written["numStartups"] as? Int, 2, "the newer file was the one changed")
    XCTAssertNotNil((written["mcpServers"] as? [String: Any])?["dew"])

    // A dew entry that appeared meanwhile isn't overwritten.
    try write("{}", to: path)
    let again = DewConnect.plan(.init(agents: [.claudeCode], mcp: true), dew: dew, on: machine())
    try write("{\"mcpServers\": {\"dew\": {\"command\": \"/elsewhere/dew\", \"args\": [\"mcp\"]}}}", to: path)
    XCTAssertNotEqual(DewConnect.plan(.init(agents: [.claudeCode], mcp: true), dew: dew, on: machine()).fingerprint, again.fingerprint)
    XCTAssertEqual(DewConnect.apply(again, dew: dew, on: machine()).steps.last?.action, .failed)
    XCTAssertTrue(try read(path).contains("/elsewhere/dew"))
  }

  func testBackupsArePrivateAndOnlyTheLastFewStay() throws {
    try make("Library/Application Support/Claude")
    let path = "Library/Application Support/Claude/claude_desktop_config.json"
    let dew = try makeDew()
    var backups: [String] = []
    for run in 0..<7 {
      try write("{\"run\": \(run)}", to: path)
      let done = DewConnect.apply(DewConnect.plan(.init(), dew: dew, on: machine()), dew: dew, on: machine(), now: Date(timeIntervalSince1970: 0))
      backups.append(try XCTUnwrap(done.steps.last?.backup))
    }
    let folder = URL(fileURLWithPath: backups[0]).deletingLastPathComponent()
    let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    XCTAssertEqual(kept.count, DewConnect.keptBackups)
    XCTAssertEqual(try String(contentsOfFile: try XCTUnwrap(backups.last), encoding: .utf8), "{\"run\": 6}")
    XCTAssertFalse(FileManager.default.fileExists(atPath: backups[0]))
  }

  func testUpdatingDewsCodexEntryKeepsThePersonsEnv() throws {
    try make(".codex")
    // As `dew mcp --config` printed it, with an env the person added in both of Codex's ways.
    try write("""
      [mcp_servers.dew]
      command = "/old/dew"
      args = ["mcp"]
      tool_timeout_sec = 600
      env.DEW_SESSION = "work"

      [mcp_servers.dew.env]
      HTTPS_PROXY = "http://proxy"

      [profile]
      x = 1

      """, to: ".codex/config.toml")
    let dew = try makeDew()
    let done = DewConnect.apply(DewConnect.plan(.init(agents: [.codex], mcp: true), dew: dew, on: machine()), dew: dew, on: machine())
    XCTAssertEqual(actions(done).last, "codex mcp update")
    XCTAssertEqual(try read(".codex/config.toml"), """
      [mcp_servers.dew]
      command = "\(home.path)/.local/bin/dew"
      args = ["mcp"]
      tool_timeout_sec = 600
      env.DEW_SESSION = "work"

      [mcp_servers.dew.env]
      HTTPS_PROXY = "http://proxy"

      [profile]
      x = 1

      """)
  }

  func testTOMLUpdatingAddsMissingKeysUnderTheHeader() throws {
    let source = "# top\n[mcp_servers.dew]\n# theirs\ncommand = 'dew' # the # one\nargs = [\n  \"mcp\",\n]\n[mcp_servers.dew.env]\nA = \"1\"\n"
    let updated = text(try DewTOML(Data(source.utf8)).updating(server: "dew", with: tomlEntry))
    XCTAssertEqual(updated, "# top\n[mcp_servers.dew]\ntool_timeout_sec = 600\n# theirs\ncommand = \"/usr/local/bin/dew\" # the # one\nargs = [\"mcp\"]\n[mcp_servers.dew.env]\nA = \"1\"\n")
    XCTAssertNil(DewTOML.trailingComment("command = \"a # b\""))
    XCTAssertEqual(DewTOML.trailingComment("x = 'a#b' # c"), "# c")
  }

  func testJSONKeepsAByteOrderMark() throws {
    let source = Data([0xEF, 0xBB, 0xBF]) + Data("{\"a\": 1}\n".utf8)
    let added = try DewJSONC(source).setting("mcpServers", "dew", to: entry)
    XCTAssertTrue(added.starts(with: [0xEF, 0xBB, 0xBF]))
    XCTAssertEqual(try DewJSONC(added).removing("mcpServers", "dew").prefix(3), Data([0xEF, 0xBB, 0xBF]))
  }

  func testUnreadableSettingsBlockThePlan() throws {
    try make(".cursor")
    try write("{ not json", to: ".cursor/mcp.json")
    let dew = try makeDew()
    let plan = DewConnect.plan(.init(mcp: true), dew: dew, on: machine())
    XCTAssertTrue(plan.blocked)
    _ = DewConnect.apply(plan, dew: dew, on: machine())
    XCTAssertNil(link(".local/bin/dew"), "nothing changes while something is blocked")
  }

  func testLinkedSettingsStayLinks() throws {
    try make(".cursor", "dotfiles")
    try write("{}\n", to: "dotfiles/cursor-mcp.json")
    try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent(".cursor/mcp.json").path,
                                               withDestinationPath: home.appendingPathComponent("dotfiles/cursor-mcp.json").path)
    let dew = try makeDew()
    _ = DewConnect.apply(DewConnect.plan(.init(agents: [.cursor], mcp: true), dew: dew, on: machine()), dew: dew, on: machine())
    XCTAssertNotNil(link(".cursor/mcp.json"))
    XCTAssertTrue(try read("dotfiles/cursor-mcp.json").contains("\"dew\""))
  }

  func testClaudeConfigDirMovesClaudeCodesFiles() throws {
    let custom = root.appendingPathComponent("claude-config")
    try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
    let dew = try makeDew()
    let moved = machine(["CLAUDE_CONFIG_DIR": custom.path])
    _ = DewConnect.apply(DewConnect.plan(.init(agents: [.claudeCode], mcp: true), dew: dew, on: moved), dew: dew, on: moved)
    XCTAssertEqual(try? FileManager.default.destinationOfSymbolicLink(atPath: custom.appendingPathComponent("skills/dew").path), dew.skill.path)
    XCTAssertTrue(FileManager.default.fileExists(atPath: custom.appendingPathComponent(".claude.json").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude.json").path))
  }

  func testAProjectGetsCopiesAndABareDew() throws {
    let project = root.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    // A dev build, whose MCP entries elsewhere name it: nothing of this Mac's goes into the repository.
    try make(".local/bin")
    try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent(".local/bin/dew").path, withDestinationPath: "/Applications/Dew.app/Contents/Helpers/dew")
    let dew = try makeDew(production: false, profile: root.appendingPathComponent("dev-profile"))
    _ = DewConnect.apply(DewConnect.plan(.init(agents: [.claudeCode, .vscode], mcp: true, project: project), dew: dew, on: machine()), dew: dew, on: machine())
    XCTAssertEqual(try String(contentsOf: project.appendingPathComponent(".claude/skills/dew/SKILL.md"), encoding: .utf8), dew.skillText)
    XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: project.appendingPathComponent(".claude/skills/dew").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent(".agents/skills/dew/SKILL.md").path))
    let mcp = try plain(Data(contentsOf: project.appendingPathComponent(".mcp.json")))
    XCTAssertEqual((mcp["mcpServers"] as? [String: Any])?["dew"] as? NSDictionary, ["type": "stdio", "command": "dew", "args": ["mcp"]])
  }

  func testADevBuildNamesItselfAndLeavesThePersonsLinkAlone() throws {
    try make("Library/Application Support/Claude", ".local/bin")
    let installed = root.appendingPathComponent("Installed.app/Contents/Helpers/dew")
    try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent(".local/bin/dew").path, withDestinationPath: installed.path)
    let profile = root.appendingPathComponent("dev-profile")
    let dew = try makeDew(production: false, profile: profile)
    let plan = DewConnect.plan(.init(), dew: dew, on: machine())
    XCTAssertEqual(actions(plan), ["command command unchanged", "claude-desktop mcp add"])
    _ = DewConnect.apply(plan, dew: dew, on: machine())
    XCTAssertEqual(link(".local/bin/dew"), installed.path)
    let entry = (try plain(Data(try read("Library/Application Support/Claude/claude_desktop_config.json").utf8))["mcpServers"] as? [String: Any])?["dew"] as? [String: Any]
    // Its own dew: the installed Dew's may be older and have no `dew mcp`.
    XCTAssertEqual(entry?["command"] as? String, dew.tool.path)
    XCTAssertEqual(entry?["args"] as? [String], ["--profile", profile.path, "mcp"])
  }

  func testALinkAMoveLeftDanglingIsRepointedByTheAppsOwnDew() throws {
    try make(".claude/skills", ".agents/skills")
    let gone = root.appendingPathComponent("old-data/agent-skills/dew").path
    for folder in [".claude/skills/dew", ".agents/skills/dew"] {
      try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent(folder).path, withDestinationPath: gone)
    }
    DewConnect.repointMovedSkills(dew: try makeDew(production: false, profile: root.appendingPathComponent("dev")), on: machine())
    XCTAssertEqual(link(".claude/skills/dew"), gone, "a dev instance leaves them")
    let dew = try makeDew()
    DewConnect.repointMovedSkills(dew: dew, on: machine())
    XCTAssertEqual(link(".claude/skills/dew"), dew.skill.path)
    XCTAssertEqual(link(".agents/skills/dew"), dew.skill.path)
  }

  func testTheSamePlanHasTheSameFingerprint() throws {
    try make(".claude", ".codex", ".cursor", "Library/Application Support/Claude")
    try write("model = \"o4\"\n", to: ".codex/config.toml")
    let dew = try makeDew()
    for request in [DewConnect.Request(), DewConnect.Request(agents: [.codex], mcp: true), DewConnect.Request(remove: true)] {
      let prints = Set((0..<20).map { _ in DewConnect.plan(request, dew: dew, on: machine()).fingerprint })
      XCTAssertEqual(prints.count, 1, "\(request)")
    }
  }

  func testASharedSkillFolderBelongsToItsGroup() throws {
    try make(".codex", ".cursor", ".gemini")
    let dew = try makeDew()
    // Connecting Codex gives the others here the skill too, and says so.
    let connected = DewConnect.apply(DewConnect.plan(.init(agents: [.codex]), dew: dew, on: machine()), dew: dew, on: machine())
    XCTAssertEqual(actions(connected), ["command command add", "codex+cursor+gemini skill add"])
    XCTAssertTrue(DewConnect.text(connected, done: true, machine: machine(), dew: dew).contains("Codex, Cursor, Gemini CLI: skill at ~/.agents/skills/dew (they share it)"))
    // Disconnecting Cursor takes it from the group, and the plan says so.
    let cursor = DewConnect.plan(.init(agents: [.cursor], remove: true), dew: dew, on: machine())
    XCTAssertEqual(actions(cursor), ["codex+cursor+gemini skill remove"])
    XCTAssertTrue(DewConnect.text(cursor, done: false, machine: machine(), dew: dew).contains("Codex, Cursor, Gemini CLI: skill: remove ~/.agents/skills/dew (they share it)"))
    _ = DewConnect.apply(cursor, dew: dew, on: machine())
    XCTAssertNil(link(".agents/skills/dew"))
  }

  func testARequestCanBeOnePart() throws {
    try make(".codex", "Library/Application Support/Claude")
    let dew = try makeDew()
    XCTAssertEqual(actions(DewConnect.plan(.init(agents: [.codex], mcp: true, parts: [.mcp]), dew: dew, on: machine())), ["command command add", "codex mcp add"])
    XCTAssertEqual(actions(DewConnect.plan(.init(agents: [.codex], mcp: true, parts: [.command, .skill]), dew: dew, on: machine())), ["command command add", "codex skill add"])
    _ = DewConnect.apply(DewConnect.plan(.init(agents: [.codex], mcp: true), dew: dew, on: machine()), dew: dew, on: machine())
    XCTAssertEqual(actions(DewConnect.plan(.init(agents: [.codex], remove: true, parts: [.mcp]), dew: dew, on: machine())), ["codex mcp remove"])
  }

  @MainActor
  func testSettingsConnectsTheAgentsShownInOnePass() async throws {
    let dew = try makeDew()
    DewConnectModel.thisDew = { dew }
    DewConnectModel.homeOverride = home
    defer { DewConnectModel.thisDew = nil; DewConnectModel.homeOverride = nil }
    let model = DewConnectModel()
    try make(".claude", ".codex", ".cursor")
    await model.load()
    let shown = model.detectedAgents
    XCTAssertEqual(shown, [.claudeCode, .codex, .cursor])
    XCTAssertNil(link(".local/bin/dew"))

    // A different list after resolving the login shell must be shown before applying it.
    let desktop = "Library/Application Support/Claude/claude_desktop_config.json"
    try write("{}", to: desktop)
    await model.load()
    XCTAssertFalse(model.connectAll(shown))
    XCTAssertNil(link(".local/bin/dew"))
    let all = model.detectedAgents
    XCTAssertEqual(all.last, .claudeDesktop)
    for conflict in ["{ oops", #"{"mcpServers":{"dew":{"command":"other"}}}"#] {
      try write(conflict, to: desktop)
      XCTAssertFalse(model.connectAll(all))
      XCTAssertEqual(try read(desktop), conflict)
      XCTAssertNil(link(".local/bin/dew"))
      XCTAssertNil(link(".agents/skills/dew"))
    }
    try write("{}", to: desktop)
    XCTAssertTrue(model.connectAll(all))
    XCTAssertEqual(link(".local/bin/dew"), dew.tool.path)
    XCTAssertEqual(link(".claude/skills/dew"), dew.skill.path)
    XCTAssertEqual(link(".agents/skills/dew"), dew.skill.path)
    XCTAssertTrue(try read(desktop).contains("mcpServers"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/config.toml").path))
    XCTAssertEqual(model.connectedAgents.count, 4, "shared skills still connect each agent")
  }

  @MainActor
  func testSettingsRespectsTheMCPChoiceWhenTheShellCannotFindDew() async throws {
    let dew = try makeDew()
    DewConnectModel.thisDew = { dew }
    DewConnectModel.homeOverride = home
    DewConnectModel.environmentOverride = ["PATH": "/usr/bin"]
    defer {
      DewConnectModel.thisDew = nil
      DewConnectModel.homeOverride = nil
      DewConnectModel.environmentOverride = [:]
    }
    try make(".codex", ".cursor")
    let model = DewConnectModel()
    await model.load()
    try write("{ oops", to: ".cursor/mcp.json")
    XCTAssertTrue(model.connectAll([.codex, .cursor]))
    XCTAssertEqual(link(".agents/skills/dew"), dew.skill.path)
    XCTAssertEqual(try read(".cursor/mcp.json"), "{ oops")
    XCTAssertFalse(model.mcpEverywhere)
    XCTAssertNotNil(model.pathLine, "Terminal setup is still available")
    XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".zshrc").path))
  }

  @MainActor
  func testSettingsCanInstallJustTheCommandWithoutConnectingNewAgents() async throws {
    let dew = try makeDew()
    DewConnectModel.thisDew = { dew }
    DewConnectModel.homeOverride = home
    defer { DewConnectModel.thisDew = nil; DewConnectModel.homeOverride = nil }
    let model = DewConnectModel()
    await model.load()
    XCTAssertTrue(model.detectedAgents.isEmpty)
    try make(".codex")
    model.installCommand()
    XCTAssertEqual(link(".local/bin/dew"), dew.tool.path)
    XCTAssertNil(link(".agents/skills/dew"), "an empty selection is CLI only")
  }

  @MainActor
  func testSettingsRowsArePlacesAndTheirSwitchesApply() async throws {
    try make(".claude", ".codex", ".cursor", "Library/Application Support/Claude")
    try write("{\"theme\": \"dark\"}", to: "Library/Application Support/Claude/claude_desktop_config.json")
    let dew = try makeDew()
    DewConnectModel.thisDew = { dew }
    DewConnectModel.homeOverride = home
    defer { DewConnectModel.thisDew = nil; DewConnectModel.homeOverride = nil }
    let model = DewConnectModel()
    await model.load()
    XCTAssertEqual(model.rows.map(\.id), ["skill.claude", "skill.agents", "mcp.claude-desktop"])
    XCTAssertEqual(model.rows.map(\.title), ["Claude Code", "Codex, Cursor", "Claude Desktop"])
    XCTAssertEqual(model.rows.map(\.connected), [false, false, false])
    XCTAssertTrue(model.canInstallCommand)
    XCTAssertTrue(model.commandStatus.hasPrefix("Not installed"), model.commandStatus)
    // Off, a skill's place says what turning it on does; Claude Desktop's adds an MCP server, not the skill.
    XCTAssertEqual(model.subtitle(for: model.rows[1]), "Turn on to add Dew's skill")
    XCTAssertEqual(model.subtitle(for: model.rows[0]), "Turn on to add Dew's skill")
    XCTAssertEqual(model.subtitle(for: model.rows[2]), "MCP server")
    XCTAssertEqual(model.commandStatus, "Not installed")
    XCTAssertEqual(model.mcpNote, "Adds 30 tools to every chat. The skill is lighter.")

    model.setMCPEverywhere(true)
    await model.load()
    XCTAssertTrue(model.mcpEverywhere, "checking again keeps the pending choice")
    XCTAssertTrue(model.set(model.rows[2], connected: true))
    XCTAssertTrue(model.mcpEverywhere, "Desktop leaves the choice for the next shell agent alone")
    XCTAssertTrue(model.set(model.rows[1], connected: true))
    XCTAssertTrue(try read(".codex/config.toml").contains("[mcp_servers.dew]"))
    model.setMCPEverywhere(false)
    model.set(model.rows[1], connected: false)
    model.set(model.rows[2], connected: false)

    // A switch applies at once, and only its place.
    model.set(model.rows[1], connected: true)
    XCTAssertEqual(link(".agents/skills/dew"), dew.skill.path)
    XCTAssertNil(link(".claude/skills/dew"))
    XCTAssertEqual(model.rows.map(\.connected), [false, true, false])
    XCTAssertEqual(model.subtitle(for: model.rows[1]), "Skill, in one shared folder")
    XCTAssertEqual(model.commandStatus, "In ~/.local/bin")
    model.set(model.rows[2], connected: true)
    XCTAssertEqual(model.subtitle(for: model.rows[2]), "Restart Claude Desktop to apply")
    XCTAssertEqual(model.switchSubtitle, "They can open, read and control pages. Each asks first.")

    // The MCP server for the connected agents with a shell; off takes it out again.
    model.setMCPEverywhere(true)
    XCTAssertTrue(try read(".codex/config.toml").contains("[mcp_servers.dew]"))
    XCTAssertEqual(model.subtitle(for: model.rows[1]), "Restart Codex and Cursor to apply")
    XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude.json").path), "Claude Code isn't connected")
    model.setMCPEverywhere(false)
    XCTAssertFalse(try read(".codex/config.toml").contains("[mcp_servers.dew]"))

    // A settings file Dew can't read: only its row can't change.
    try write("{ oops", to: "Library/Application Support/Claude/claude_desktop_config.json")
    model.set(model.rows[0], connected: true)
    // Claude Desktop's can't be read, so it can't be said to be connected: its row says why, and can't change.
    XCTAssertEqual(model.rows.map(\.connected), [true, true, false])
    XCTAssertNotNil(model.rows[2].problem)
    XCTAssertNil(model.rows[0].problem)
    XCTAssertEqual(model.subtitle(for: model.rows[2]), "Can't read its settings file")
    model.set(model.rows[1], connected: false)
    XCTAssertNil(link(".agents/skills/dew"))
    XCTAssertEqual(link(".claude/skills/dew"), dew.skill.path)
  }

  @MainActor
  func testASharedRowTurnsOffPastWhatIsntDews() async throws {
    try make(".codex", ".cursor", ".gemini")
    // The person's own `dew` server in Cursor, and a Gemini CLI settings file Dew can't read.
    try write(#"{"mcpServers": {"dew": {"command": "/opt/other/dew-thing", "args": ["serve"]}}}"#, to: ".cursor/mcp.json")
    try write("{ oops", to: ".gemini/settings.json")
    let dew = try makeDew()
    DewConnectModel.thisDew = { dew }
    DewConnectModel.homeOverride = home
    defer { DewConnectModel.thisDew = nil; DewConnectModel.homeOverride = nil }
    let model = DewConnectModel()
    await model.load()
    let shared = try XCTUnwrap(model.rows.first { $0.id == "skill.agents" })
    XCTAssertNil(shared.problem, "skill only: the MCP files don't matter")
    model.set(shared, connected: true)
    let on = try XCTUnwrap(model.rows.first { $0.id == "skill.agents" })
    XCTAssertTrue(on.connected)
    XCTAssertNil(on.problem, "taking it out skips what isn't Dew's or can't be read")
    model.setMCPEverywhere(true)
    XCTAssertFalse(model.mcpEverywhere, "a blocked MCP install must not appear connected")
    XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex/config.toml").path))
    model.set(on, connected: false)
    XCTAssertNil(link(".agents/skills/dew"))
    XCTAssertTrue(try read(".cursor/mcp.json").contains("dew-thing"), "the person's own server stays")
    XCTAssertEqual(try read(".gemini/settings.json"), "{ oops")

    // The terminal alike: nothing blocks, nothing tells them to replace their own server.
    _ = DewConnect.apply(DewConnect.plan(.init(agents: [.codex]), dew: dew, on: machine()), dew: dew, on: machine())
    let plan = DewConnect.plan(.init(agents: [.cursor], remove: true), dew: dew, on: machine())
    XCTAssertFalse(plan.blocked)
    XCTAssertEqual(actions(plan), ["codex+cursor+gemini skill remove", "cursor mcp left-alone"])
    XCTAssertFalse(DewConnect.text(plan, done: false, machine: machine(), dew: dew).contains("--replace"))
    let gemini = DewConnect.plan(.init(agents: [.gemini], remove: true), dew: dew, on: machine())
    XCTAssertFalse(gemini.blocked)
    XCTAssertEqual(gemini.steps.last?.action, .leftAlone)
    XCTAssertTrue(gemini.steps.last?.reason?.hasPrefix(DewConnect.unreadable) == true, "\(gemini.steps)")
  }

  @MainActor
  func testMCPForAllAgentsIsOnOnlyWhenAllHaveIt() async throws {
    try make(".codex", ".cursor")
    let dew = try makeDew()
    _ = DewConnect.apply(DewConnect.plan(.init(agents: [.codex]), dew: dew, on: machine()), dew: dew, on: machine())
    _ = DewConnect.apply(DewConnect.plan(.init(agents: [.codex], mcp: true, parts: [.mcp]), dew: dew, on: machine()), dew: dew, on: machine())
    DewConnectModel.thisDew = { dew }
    DewConnectModel.homeOverride = home
    defer { DewConnectModel.thisDew = nil; DewConnectModel.homeOverride = nil }
    let model = DewConnectModel()
    await model.load()
    XCTAssertFalse(model.mcpEverywhere, "Codex has it, Cursor doesn't")
    _ = DewConnect.apply(DewConnect.plan(.init(agents: [.cursor], mcp: true, parts: [.mcp]), dew: dew, on: machine()), dew: dew, on: machine())
    await model.load()
    XCTAssertTrue(model.mcpEverywhere)
    XCTAssertEqual(model.subtitle(for: model.rows[0]), "Skill and MCP server")

    // Switched off, Settings only glances: Dew's skill links (and Claude Desktop's entry), no shell, no rows.
    let off = DewConnectModel()
    off.glance()
    XCTAssertTrue(off.rows.isEmpty)
    XCTAssertEqual(off.switchSubtitle, "They can open, read and control pages. Each asks first.")
    _ = DewConnect.apply(DewConnect.plan(.init(remove: true), dew: dew, on: machine()), dew: dew, on: machine())
    off.glance()
    XCTAssertEqual(off.switchSubtitle, "Connect Claude Code or others with the dew command.", "none connected: how to")
  }

  func testPathNotes() throws {
    let other = root.appendingPathComponent("other-bin")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: other.appendingPathComponent("dew").path, contents: Data(), attributes: [.posixPermissions: 0o755])
    let dew = try makeDew()
    let local = home.appendingPathComponent(".local/bin").path
    let shadowed = DewConnect.plan(.init(agents: [.codex]), dew: dew, on: machine(["PATH": "\(other.path):\(local):/usr/bin"]))
    XCTAssertEqual(shadowed.notes.count, 1)
    XCTAssertTrue(shadowed.notes[0].hasPrefix("Another dew at \(other.path)/dew comes first on your PATH"), shadowed.notes[0])
    let missing = DewConnect.plan(.init(agents: [.codex]), dew: dew, on: machine(["PATH": "/usr/bin"]))
    XCTAssertEqual(missing.notes, ["~/.local/bin isn't on your PATH, so agents can't run dew yet. Add this to your shell profile: export PATH=\"$HOME/.local/bin:$PATH\""])
    let parts = DewConnect.noteParts(missing.notes[0])
    XCTAssertEqual(parts.words, "~/.local/bin isn't on your PATH, so agents can't run dew yet. Add this to your shell profile:")
    XCTAssertEqual(parts.command, "export PATH=\"$HOME/.local/bin:$PATH\"")
    XCTAssertNil(DewConnect.noteParts(shadowed.notes[0]).command)
    XCTAssertTrue(DewConnect.plan(.init(agents: [.codex]), dew: dew, on: machine(["PATH": "\(local):/usr/bin"])).notes.isEmpty)
  }

  // MARK: Plain copies kept current (DewSkillCopies)

  var everywhere: DewSkillCopies.Scope { DewSkillCopies.Scope(machine: machine(), projects: .all) }

  func states(_ copies: [DewSkillCopies.Copy]) -> [String] {
    copies.map { "\(machine().shown($0.folder)) \($0.state.rawValue)" }
  }

  func recorded(_ dew: DewConnect.Dew) -> [String] {
    DewSkillCopies.load(DewSkillCopies.listURL(for: dew)).copies.map { machine().shown(URL(fileURLWithPath: $0.path)) }
  }

  func testAnOlderCopyInAKnownPlaceIsUpdatedAndKept() throws {
    // From `dew skill install` before the list: no hash, Dew's marker, an older version.
    try write(skillText("1.0"), to: ".claude/skills/dew/SKILL.md")
    try write(skillText("1.0"), to: ".agents/skills/dew/SKILL.md")
    let dew = try makeDew(version: "2.0")
    XCTAssertEqual(states(DewSkillCopies.refresh(dew: dew, scope: everywhere)),
                   ["~/.claude/skills/dew updated", "~/.agents/skills/dew updated"])
    XCTAssertEqual(try read(".claude/skills/dew/SKILL.md"), dew.skillText)
    XCTAssertEqual(try read(".agents/skills/dew/SKILL.md"), dew.skillText)
    XCTAssertEqual(recorded(dew), ["~/.agents/skills/dew", "~/.claude/skills/dew"], "recorded with a hash from now on")
    // What a hashless copy had is kept first: Dew can't tell it from an edit.
    let kept = try FileManager.default.contentsOfDirectory(at: dew.backups, includingPropertiesForKeys: nil)
    XCTAssertEqual(kept.filter { $0.lastPathComponent.hasPrefix("SKILL.md-") }.count, 2)
    // The next update, with the hash.
    let next = try makeDew(version: "3.0")
    XCTAssertEqual(states(DewSkillCopies.refresh(dew: next, scope: everywhere)),
                   ["~/.claude/skills/dew updated", "~/.agents/skills/dew updated"])
    XCTAssertEqual(states(DewSkillCopies.refresh(dew: next, scope: everywhere)),
                   ["~/.claude/skills/dew current", "~/.agents/skills/dew current"])
    // CLAUDE_CONFIG_DIR is Claude Code's known place when it's set.
    let custom = root.appendingPathComponent("claude-config")
    try FileManager.default.createDirectory(at: custom.appendingPathComponent("skills/dew"), withIntermediateDirectories: true)
    try Data(skillText("1.0").utf8).write(to: custom.appendingPathComponent("skills/dew/SKILL.md"))
    let moved = DewSkillCopies.Scope(machine: machine(["CLAUDE_CONFIG_DIR": custom.path]), projects: .all)
    XCTAssertEqual(DewSkillCopies.refresh(dew: next, scope: moved).first?.state, .updated)
    XCTAssertEqual(try String(contentsOf: custom.appendingPathComponent("skills/dew/SKILL.md"), encoding: .utf8), next.skillText)
    // `~/.claude/skills/dew` is still recorded, so a launch whose known place moved (or an app from the Dock, without the
    // variable, for the other) still updates it.
    let later = try makeDew(version: "4.0")
    XCTAssertEqual(Set(states(DewSkillCopies.refresh(dew: later, scope: moved))),
                   [machine().shown(custom.appendingPathComponent("skills/dew")) + " updated", "~/.agents/skills/dew updated", "~/.claude/skills/dew updated"])
  }

  func testAnEditedCopyIsLeftAloneUntilReplaced() throws {
    let old = try makeDew(version: "1.0")
    let claude = home.appendingPathComponent(".claude/skills/dew")
    _ = try DewAgentGuide.install(old.skillText, in: claude, force: false)
    DewSkillCopies.record(claude, text: old.skillText, project: false, dew: old)
    let edited = old.skillText + "\nAlways use --background.\n"
    try write(edited, to: ".claude/skills/dew/SKILL.md")
    // Same version, no hash, different text: not Dew's to rewrite either.
    try write(skillText("2.0") + "mine\n", to: ".agents/skills/dew/SKILL.md")
    let dew = try makeDew(version: "2.0")
    XCTAssertEqual(states(DewSkillCopies.refresh(dew: dew, scope: everywhere)),
                   ["~/.claude/skills/dew edited", "~/.agents/skills/dew edited"])
    XCTAssertEqual(try read(".claude/skills/dew/SKILL.md"), edited)
    XCTAssertEqual(try read(".agents/skills/dew/SKILL.md"), skillText("2.0") + "mine\n")
    // Replace (Settings): this Dew's text, what was there in the backups, and updated from then on.
    let copy = try XCTUnwrap(DewSkillCopies.refresh(dew: dew, scope: everywhere, write: false).first)
    try DewSkillCopies.replace(copy, dew: dew)
    XCTAssertEqual(try read(".claude/skills/dew/SKILL.md"), dew.skillText)
    let kept = try FileManager.default.contentsOfDirectory(at: dew.backups, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("SKILL.md-") }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(at: try XCTUnwrap(kept), includingPropertiesForKeys: nil)
      .map { try String(contentsOf: $0, encoding: .utf8) }, [edited])
    let next = try makeDew(version: "3.0")
    XCTAssertEqual(states(DewSkillCopies.refresh(dew: next, scope: everywhere)),
                   ["~/.claude/skills/dew updated", "~/.agents/skills/dew edited"])
  }

  func testReplacingOrTakingOutAnEditedCopyKeepsIt() throws {
    try make(".claude", ".codex")
    let dew = try makeDew(version: "2.0")
    let edited = skillText("1.0") + "Always use --background.\n"
    func kept(_ step: DewConnect.Step?) throws -> String {
      let folder = URL(fileURLWithPath: try XCTUnwrap(step?.backup, "a backup"), isDirectory: true)
      return try String(contentsOf: folder.appendingPathComponent("SKILL.md"), encoding: .utf8)
    }
    // dew connect links over it.
    try write(edited, to: ".claude/skills/dew/SKILL.md")
    let linked = DewConnect.apply(DewConnect.plan(.init(agents: [.claudeCode], mcp: false), dew: dew, on: machine()), dew: dew, on: machine())
    XCTAssertEqual(link(".claude/skills/dew"), dew.skill.path)
    XCTAssertEqual(try kept(linked.steps.first { $0.kind == .skill }), edited)
    // dew disconnect (a Settings switch) takes it out.
    try write(edited, to: ".agents/skills/dew/SKILL.md")
    let removed = DewConnect.apply(DewConnect.plan(.init(agents: [.codex], remove: true, parts: [.skill]), dew: dew, on: machine()), dew: dew, on: machine())
    XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".agents/skills/dew").path))
    XCTAssertEqual(try kept(removed.steps.first { $0.kind == .skill }), edited)
    // dew connect --project rewrites it.
    let repo = root.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo.appendingPathComponent(".claude/skills/dew"), withIntermediateDirectories: true)
    try Data(edited.utf8).write(to: repo.appendingPathComponent(".claude/skills/dew/SKILL.md"))
    let copied = DewConnect.apply(DewConnect.plan(.init(agents: [.claudeCode], mcp: false, project: repo), dew: dew, on: machine()), dew: dew, on: machine())
    XCTAssertEqual(try String(contentsOf: repo.appendingPathComponent(".claude/skills/dew/SKILL.md"), encoding: .utf8), dew.skillText)
    XCTAssertEqual(try kept(copied.steps.first { $0.kind == .skill }), edited)
    // A copy that's this Dew's text goes as it is: nothing to keep.
    try FileManager.default.removeItem(at: home.appendingPathComponent(".claude/skills/dew"))
    try write(dew.skillText, to: ".claude/skills/dew/SKILL.md")
    let plain = DewConnect.apply(DewConnect.plan(.init(agents: [.claudeCode], mcp: false), dew: dew, on: machine()), dew: dew, on: machine())
    XCTAssertEqual(link(".claude/skills/dew"), dew.skill.path)
    XCTAssertNil(plain.steps.first { $0.kind == .skill }?.backup)
  }

  func testRecordedProjectCopiesAreUpdatedAndGoneOnesDropped() throws {
    let old = try makeDew(version: "1.0")
    // "volume" sits in a folder that goes away as a whole (an external disk that isn't mounted).
    let repos = ["kept", "branch", "taken", "moved", "disk/volume"].map { root.appendingPathComponent("code/\($0)") }
    for repo in repos {
      try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
      _ = DewConnect.apply(DewConnect.plan(.init(agents: [.claudeCode], mcp: false, project: repo), dew: old, on: machine()), dew: old, on: machine())
    }
    XCTAssertEqual(recorded(old).count, 5, "dew connect --project records each copy")
    try FileManager.default.removeItem(at: repos[1].appendingPathComponent(".claude"))
    try Data("my own skill\n".utf8).write(to: repos[2].appendingPathComponent(".claude/skills/dew/SKILL.md"))
    try FileManager.default.removeItem(at: repos[3])
    try FileManager.default.removeItem(at: root.appendingPathComponent("code/disk"))
    let dew = try makeDew(version: "2.0")
    XCTAssertEqual(Set(DewSkillCopies.refresh(dew: dew, scope: everywhere).map { "\($0.folder.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().lastPathComponent) \($0.state.rawValue)" }),
                   ["kept updated", "taken dropped", "moved dropped"], "a copy only missing for now isn't dropped")
    XCTAssertEqual(try String(contentsOf: repos[0].appendingPathComponent(".claude/skills/dew/SKILL.md"), encoding: .utf8), dew.skillText)
    XCTAssertEqual(try String(contentsOf: repos[2].appendingPathComponent(".claude/skills/dew/SKILL.md"), encoding: .utf8), "my own skill\n")
    XCTAssertEqual(recorded(dew).count, 3, "kept, the branch without it, the disk that isn't mounted")
    // git puts the update back (a discarded diff, a stash): the older Dew's text is still Dew's, so it's updated again.
    try Data(old.skillText.utf8).write(to: repos[0].appendingPathComponent(".claude/skills/dew/SKILL.md"))
    XCTAssertEqual(DewSkillCopies.refresh(dew: dew, scope: everywhere).map(\.state), [.updated], "not edited")
    XCTAssertEqual(try String(contentsOf: repos[0].appendingPathComponent(".claude/skills/dew/SKILL.md"), encoding: .utf8), dew.skillText)
    // Back on a branch that has it: updated.
    _ = try DewAgentGuide.install(old.skillText, in: repos[1].appendingPathComponent(".claude/skills/dew"), force: false)
    XCTAssertEqual(DewSkillCopies.refresh(dew: dew, scope: everywhere).map(\.state), [.updated, .current], "the branch, then kept")
    // A copy an older Dew wrote, already current, is recorded by a connect that has nothing to change.
    let older = root.appendingPathComponent("code/older")
    _ = try DewAgentGuide.install(dew.skillText, in: older.appendingPathComponent(".agents/skills/dew"), force: false)
    let plan = DewConnect.plan(.init(agents: [.codex], mcp: false, project: older), dew: dew, on: machine())
    XCTAssertFalse(plan.changes)
    DewConnect.recordCopies(plan, dew: dew)
    XCTAssertEqual(recorded(dew).count, 4)
  }

  func testALinkedInstallIsLeftToFollowTheApp() throws {
    try make(".claude", ".codex")
    let old = try makeDew(version: "1.0")
    _ = DewConnect.apply(DewConnect.plan(.init(agents: [.claudeCode, .codex]), dew: old, on: machine()), dew: old, on: machine())
    let dew = try makeDew(version: "2.0")
    XCTAssertEqual(DewSkillCopies.refresh(dew: dew, scope: everywhere), [])
    XCTAssertEqual(link(".claude/skills/dew"), dew.skill.path)
    XCTAssertEqual(link(".agents/skills/dew"), dew.skill.path)
    XCTAssertEqual(try String(contentsOf: dew.skill.appendingPathComponent("SKILL.md"), encoding: .utf8), old.skillText,
                   "the profile's copy is the launch's own to rewrite, not this look's")
    XCTAssertEqual(recorded(dew), [])
  }

  func testDevAndTestLaunchesTouchOnlyTheirSandbox() throws {
    try write(skillText("1.0"), to: ".claude/skills/dew/SKILL.md")
    let repo = root.appendingPathComponent("code/repo")
    let sandbox = root.appendingPathComponent("sandbox")
    let sandboxRepo = sandbox.appendingPathComponent("repo")
    let old = try makeDew(version: "1.0")
    for project in [repo, sandboxRepo] {
      try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
      _ = DewConnect.apply(DewConnect.plan(.init(agents: [.claudeCode], mcp: false, project: project), dew: old, on: machine()), dew: old, on: machine())
    }
    DewSkillCopies.record(home.appendingPathComponent(".claude/skills/dew"), text: skillText("1.0"), project: false, dew: old)
    try FileManager.default.createDirectory(at: sandbox.appendingPathComponent(".agents/skills/dew"), withIntermediateDirectories: true)
    try Data(skillText("1.0").utf8).write(to: sandbox.appendingPathComponent(".agents/skills/dew/SKILL.md"))
    func untouched() throws {
      XCTAssertEqual(try read(".claude/skills/dew/SKILL.md"), skillText("1.0"), "the real home's copy")
      XCTAssertEqual(try String(contentsOf: repo.appendingPathComponent(".claude/skills/dew/SKILL.md"), encoding: .utf8), skillText("1.0"), "a real project's")
    }
    // A dev build, a test run of the real app, the real app on another profile: no sandbox, nothing at all.
    for (dew, devOrTest) in [(try makeDew(production: false, profile: root.appendingPathComponent("dev"), version: "2.0"), true),
                             (try makeDew(version: "2.0"), true), (try makeDew(profile: root.appendingPathComponent("clone"), version: "2.0"), false)] {
      let scope = DewSkillCopies.scope(dew: dew, devOrTest: devOrTest, machine: machine(), sandbox: nil)
      XCTAssertNil(scope.machine)
      XCTAssertEqual(DewSkillCopies.refresh(dew: dew, scope: scope), [])
      try untouched()
    }
    // With DEW_OUTSIDE_AGENTS_ROOT: that folder as the home, and the projects inside it.
    let dew = try makeDew(production: false, profile: root.appendingPathComponent("dev"), version: "2.0")
    let sandboxed = DewSkillCopies.scope(dew: dew, devOrTest: true, machine: machine(), sandbox: sandbox)
    XCTAssertEqual(Set(DewSkillCopies.refresh(dew: dew, scope: sandboxed).map { $0.folder.path }),
                   [sandbox.appendingPathComponent(".agents/skills/dew").path, sandboxRepo.appendingPathComponent(".claude/skills/dew").path])
    try untouched()
    // The person's own app, on its own profile: everything.
    let own = try makeDew(version: "2.0")
    XCTAssertEqual(DewSkillCopies.scope(dew: own, devOrTest: false, machine: machine(), sandbox: sandbox).projects, .all)
  }

  func testAgentNames() {
    XCTAssertEqual(DewConnect.Agent(named: "claude"), .claudeCode)
    XCTAssertEqual(DewConnect.Agent(named: "Gemini-CLI"), .gemini)
    XCTAssertEqual(DewConnect.Agent(named: "desktop"), .claudeDesktop)
    XCTAssertEqual(DewConnect.Agent(named: "Devin"), .windsurf)
    XCTAssertEqual(DewConnect.Agent(named: "windsurf"), .windsurf)
    XCTAssertEqual(DewConnect.Agent.windsurf.displayName, "Devin")
    XCTAssertEqual(DewConnect.Agent.names, "claude-code, codex, cursor, gemini, opencode, devin (or windsurf), vscode, claude-desktop")
    XCTAssertNil(DewConnect.Agent(named: "emacs"))
  }
}
