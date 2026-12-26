import XCTest
@testable import DewCore

/// `dew mcp`: usage lines read as options, commands as MCP tools, and the JSON-RPC both protocol revisions speak. The
/// skill's text and where it goes are `DewSkillTests`.
final class DewMCPTests: XCTestCase {
  // Usage lines as the app has them (`DewCommands.commands`).
  static let usages = [
    "click": "click <@n | css | text=… | x,y> [--tab <page>] [--right] [--double] [--wait] [--timeout s]",
    "tabs": "tabs [--workspace <ws> | --all]",
    "screenshot": "screenshot [<file.png>] [--tab <page> | --page] [--window n] [--full]",
    "workspaces": "workspaces [new <title> [--private] | go <ws> | rename <ws> <title> | archive <ws> | delete <ws> | next | previous]",
    "ui": "ui [click <x,y> | scroll <dy> [--at x,y] | type <text> | key <keys>]",
    "type": "type <text> [--into <@n | css>] [--tab <page>] [--submit] [--wait] [--timeout s]",
    "status": "status",
    "close": "close [<page>…]",
    "reload": "reload [--tab <page>] [--hard] [--wait]",
    "settings": "settings [<search>] | get <key> | set <key> <value> | open [<section>]",
  ]

  static func info(_ name: String, readOnly: Bool = false, image: Bool = false, personOnly: [String] = [], isTool: Bool = true) -> DewCommandInfo {
    let usage = usages[name] ?? name
    return DewCommandInfo(name: name, usage: usage, summary: "\(name) summary", options: DewCatalog.options(inUsage: usage),
                          takesArguments: DewCatalog.takesArguments(usage: usage), isTool: isTool, personOnly: personOnly,
                          readOnly: readOnly, image: image)
  }

  // MARK: Usage lines

  func testOptionsComeFromTheUsageLine() {
    XCTAssertEqual(DewCatalog.options(inUsage: Self.usages["click"]!), [
      DewOptionInfo(name: "tab", value: "<page>"), DewOptionInfo(name: "right"), DewOptionInfo(name: "double"),
      DewOptionInfo(name: "wait"), DewOptionInfo(name: "timeout", value: "s"),
    ])
    XCTAssertEqual(DewCatalog.options(inUsage: Self.usages["tabs"]!), [DewOptionInfo(name: "workspace", value: "<ws>"), DewOptionInfo(name: "all")])
    XCTAssertEqual(DewCatalog.options(inUsage: Self.usages["screenshot"]!).map(\.name), ["tab", "page", "window", "full"])
    XCTAssertEqual(DewCatalog.options(inUsage: Self.usages["type"]!).first, DewOptionInfo(name: "into", value: "<@n | css>"))
    XCTAssertEqual(DewCatalog.options(inUsage: Self.usages["ui"]!), [DewOptionInfo(name: "at", value: "x,y")])
    XCTAssertEqual(DewCatalog.options(inUsage: "status"), [])
    // A command another change adds reads the same way.
    XCTAssertEqual(DewCatalog.options(inUsage: "wait [--tab <page>] [--settled] [--timeout s]").map(\.name), ["tab", "settled", "timeout"])
  }

  func testTheArgumentParsersListsSettleWhatTheLineCant() {
    let options = DewCatalog.options(inUsage: "go [--tab] [--quiet thing]", valueOptions: ["tab"], switchOptions: ["quiet"])
    XCTAssertEqual(options, [DewOptionInfo(name: "tab", value: "<tab>"), DewOptionInfo(name: "quiet")])
    XCTAssertEqual(DewCatalog.options(inUsage: "js <script | -> [--tab <page>] [--help]").map(\.name), ["tab"], "help isn't an argument")
  }

  func testWhetherACommandTakesWords() {
    XCTAssertTrue(DewCatalog.takesArguments(usage: Self.usages["click"]!))
    XCTAssertTrue(DewCatalog.takesArguments(usage: Self.usages["workspaces"]!))
    XCTAssertTrue(DewCatalog.takesArguments(usage: "close [<page>…]"))
    XCTAssertTrue(DewCatalog.takesArguments(usage: "modal [close]"))
    XCTAssertFalse(DewCatalog.takesArguments(usage: Self.usages["tabs"]!))
    XCTAssertFalse(DewCatalog.takesArguments(usage: Self.usages["reload"]!))
    XCTAssertFalse(DewCatalog.takesArguments(usage: "status"))
  }

  func testAnOlderCatalogStillReads() throws {
    let json = #"{"version": "1", "instructions": "", "commands": [{"name": "status"}]}"#
    let catalog = try JSONDecoder().decode(DewCatalog.self, from: Data(json.utf8))
    XCTAssertEqual(catalog.commands.first?.isTool, true)
    XCTAssertEqual(catalog.commands.first?.usage, "status")
  }

  // MARK: Tools

  func testACommandAsATool() throws {
    let tool = DewMCPServer.tool(Self.info("click"))
    XCTAssertEqual(tool["name"] as? String, "click")
    XCTAssertTrue((tool["description"] as? String)?.contains("Usage: dew click <@n") == true)
    let schema = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
    XCTAssertEqual(schema["type"] as? String, "object")
    XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
    let properties = try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
    XCTAssertEqual(Set(properties.keys), ["args", "tab", "right", "double", "wait", "timeout", "json", "max_chars", "offset"])
    XCTAssertEqual(properties["args"]?["type"] as? String, "array")
    // Its words alone: the options are inputs of their own, named, never words in args (where `--tab` would be text).
    let args = try XCTUnwrap(properties["args"]?["description"] as? String)
    XCTAssertTrue(args.hasPrefix("A list of the command's words, one string each, in order: those of dew click <@n"), args)
    XCTAssertTrue(args.contains("without its options. The options are inputs of their own (tab, right, double, wait, timeout): not in this list"), args)
    XCTAssertEqual(properties["tab"]?["type"] as? String, "string")
    XCTAssertEqual(properties["wait"]?["type"] as? String, "boolean")
    XCTAssertEqual(properties["timeout"]?["type"] as? String, "number")
    XCTAssertNil(tool["annotations"])

    let status = DewMCPServer.tool(Self.info("status", readOnly: true))
    let statusProperties = try XCTUnwrap((status["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
    XCTAssertNil(statusProperties["args"], "nothing to say but its options")
    XCTAssertEqual((status["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool, true)

    // No options to name, and still a list: "The words after the command" had Sonnet send "id1 id2", one word.
    let close = DewMCPServer.tool(Self.info("close"))
    let closeArgs = try XCTUnwrap(((close["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]])?["args"]?["description"] as? String)
    XCTAssertEqual(closeArgs, "A list of the command's words, one string each, in order: those of dew close [<page>…]")

    let settings = DewMCPServer.tool(Self.info("settings", personOnly: ["set"]))
    XCTAssertTrue((settings["description"] as? String)?.contains("Only a person can use `settings set`") == true)
  }

  func testACallAsTheCommandLine() throws {
    XCTAssertEqual(try DewMCPServer.argv(for: Self.info("click"), arguments: ["args": ["@3"], "wait": true, "right": false, "tab": "2", "timeout": 15]),
                   ["click", "--max-chars", "20000", "--tab", "2", "--wait", "--timeout", "15", "--", "@3"])
    // Text that starts with a dash stays text; a lone string is one word.
    XCTAssertEqual(try DewMCPServer.argv(for: Self.info("type"), arguments: ["args": "--submit", "submit": true]),
                   ["type", "--max-chars", "20000", "--submit", "--", "--submit"])
    XCTAssertEqual(try DewMCPServer.argv(for: Self.info("ui"), arguments: ["args": ["scroll", -200.5]]), ["ui", "--max-chars", "20000", "--", "scroll", "-200.5"])
  }

  func testTheAppCutsLongAnswers() throws {
    // The app's own --max-chars and --offset (DewOutputWindow): 20 000 unless the call says, 0 for no limit.
    XCTAssertEqual(try DewMCPServer.argv(for: Self.info("status"), arguments: ["json": true, "max_chars": 10, "offset": 30]),
                   ["status", "--max-chars", "10", "--offset", "30"])
    XCTAssertEqual(try DewMCPServer.argv(for: Self.info("status"), arguments: ["max_chars": 0]), ["status"])
    XCTAssertThrowsError(try DewMCPServer.argv(for: Self.info("status"), arguments: ["max_chars": -1]))
    XCTAssertThrowsError(try DewMCPServer.argv(for: Self.info("status"), arguments: ["offset": 1.5]))
    // A picture's JSON is short; a budget of its own has its own default, and no offset.
    XCTAssertEqual(try DewMCPServer.argv(for: Self.info("screenshot", image: true), arguments: [:]), ["screenshot"])
    let usage = "snapshot [--tab <page>] [--all] [--full] [--part <ref>] [--diff] [--max-chars n]"
    let snapshot = DewCommandInfo(name: "snapshot", usage: usage, summary: "", options: DewCatalog.options(inUsage: usage), takesArguments: false,
                                  ownBudget: true)
    XCTAssertEqual(try DewMCPServer.argv(for: snapshot, arguments: [:]), ["snapshot"])
    XCTAssertEqual(try DewMCPServer.argv(for: snapshot, arguments: ["max_chars": 4000]), ["snapshot", "--max-chars", "4000"])
    XCTAssertEqual(try DewMCPServer.argv(for: snapshot, arguments: ["part": "@3"]), ["snapshot", "--part", "@3"])
    XCTAssertThrowsError(try DewMCPServer.argv(for: snapshot, arguments: ["offset": 10]))
    let properties = try XCTUnwrap((DewMCPServer.tool(snapshot)["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])
    XCTAssertEqual(Set(properties.keys), ["tab", "all", "full", "part", "diff", "max_chars", "json"])
  }

  func testABatchTakesItsStepsAsData() throws {
    let usage = "batch [<file> | -] [--keep-going] [--timeout s] [--max-chars n]"
    let batch = DewCommandInfo(name: "batch", usage: usage, summary: "", options: DewCatalog.options(inUsage: usage),
                               takesArguments: DewCatalog.takesArguments(usage: usage))
    let schema = try XCTUnwrap(DewMCPServer.tool(batch)["inputSchema"] as? [String: Any])
    let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
    XCTAssertEqual(Set(properties.keys), ["steps", "keep_going", "timeout", "max_chars", "json"], "no args, and options in snake case")
    XCTAssertEqual(schema["required"] as? [String], ["steps"])
    XCTAssertEqual(try DewMCPServer.argv(for: batch, arguments: ["steps": [["open", "https://example.com", "--wait"], ["text"]], "keep_going": true, "max_chars": 500]),
                   ["batch", "--max-chars", "500", "--keep-going", "--", #"[["open","https://example.com","--wait"],["text"]]"#])
    XCTAssertFalse(DewMCPServer.takesOffset(batch), "its --max-chars is each step's: no --offset")
    XCTAssertThrowsError(try DewMCPServer.argv(for: batch, arguments: ["steps": ["text"]]))
    XCTAssertThrowsError(try DewMCPServer.argv(for: batch, arguments: ["args": ["x"]]))
    XCTAssertTrue(DewMCPServer.takesOffset(Self.info("click")))
  }

  func testCallsThatCantBeAreRefused() {
    func refusal(_ info: DewCommandInfo, _ arguments: [String: Any]) -> DewMCPServer.Failure? {
      do { _ = try DewMCPServer.argv(for: info, arguments: arguments); return nil } catch { return error as? DewMCPServer.Failure }
    }
    XCTAssertEqual(refusal(Self.info("click"), ["selector": "#x"])?.code, 2, "no such option")
    XCTAssertEqual(refusal(Self.info("click"), ["wait": "yes"])?.code, 2, "a switch is true or false")
    XCTAssertEqual(refusal(Self.info("click"), ["tab": ["2"]])?.code, 2, "a value is a word")
    XCTAssertEqual(refusal(Self.info("status"), ["args": ["x"]])?.code, 2, "status takes no words")
    let personOnly = refusal(Self.info("settings", personOnly: ["set"]), ["args": ["SET", "command-line", "off"]])
    XCTAssertEqual(personOnly?.code, 1)
    XCTAssertTrue(personOnly?.message.contains("only a person") == true)
    XCTAssertNil(refusal(Self.info("settings", personOnly: ["set"]), ["args": ["get", "command-line"]]), "reading is fine")
  }

  // MARK: JSON-RPC

  final class Recorder: @unchecked Sendable {
    var requests: [DewRequest] = []
    var timeouts: [TimeInterval] = []
    var answer: (DewRequest) -> DewResponse = { _ in DewResponse(stdout: "ok") }
    /// Said before the answer.
    var lines: [DewLine] = []
    /// Notifications the server wrote.
    var notified: [[String: Any]] = []
    /// How the catalog was asked for.
    var ways: [DewMCPServer.CatalogWay] = []
    /// Runs while the catalog is being got (a cancel arriving then).
    var whileGettingCatalog: () -> Void = {}
  }

  func server(_ recorder: Recorder = Recorder(), catalog: DewCatalog? = nil) -> DewMCPServer {
    let catalog = catalog ?? DewCatalog(version: "test", commands: [
      Self.info("click"), Self.info("status", readOnly: true), Self.info("settings", personOnly: ["set"]),
      Self.info("screenshot", readOnly: true, image: true), DewCommandInfo(name: "quit", usage: "quit", summary: "Quits Dew.", options: [],
                                                                           takesArguments: false, isTool: false),
    ], instructions: "Use Dew.", exitStatuses: ["1": "failed", "6": "a wait timed out"])
    let backend = DewMCPServer.Backend(
      catalog: { way in
        recorder.ways.append(way)
        recorder.whileGettingCatalog()
        return catalog
      },
      run: { request, timeout, _, heard in
        recorder.requests.append(request)
        recorder.timeouts.append(timeout)
        recorder.lines.forEach(heard)
        return recorder.answer(request)
      },
      cwd: "/tmp")
    return DewMCPServer(backend: backend, serverVersion: "1.0") { data in
      if let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { recorder.notified.append(message) }
    }
  }

  static var modern: [String: Any] { [
    "io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [String: Any](),
  ] }

  func request(_ id: Int, _ method: String, _ params: [String: Any] = [:], modern: Bool = false) -> [String: Any] {
    var params = params
    if modern { params["_meta"] = Self.modern }
    return ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
  }

  func result(_ answer: Any?) -> [String: Any]? { (answer as? [String: Any])?["result"] as? [String: Any] }
  func errorCode(_ answer: Any?) -> Int? { ((answer as? [String: Any])?["error"] as? [String: Any])?["code"] as? Int }

  func testTheHandshakeAgreesOnAnOlderVersion() throws {
    let server = server()
    let answer = server.handle(request(1, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]]))
    let result = try XCTUnwrap(self.result(answer))
    XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
    XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
    XCTAssertEqual((result["serverInfo"] as? [String: Any])?["name"] as? String, "dew")
    XCTAssertEqual(result["instructions"] as? String, "Use Dew.")
    XCTAssertNil(server.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]), "a notification has no answer")
    let tools = try XCTUnwrap(self.result(server.handle(request(2, "tools/list")))?["tools"] as? [[String: Any]])
    XCTAssertEqual(tools.map { $0["name"] as? String }, ["click", "status", "settings", "screenshot"], "quit isn't offered")
    XCTAssertNil(self.result(server.handle(request(2, "tools/list")))?["ttlMs"], "only the stateless revision has those")

    let unknown = server.handle(request(3, "initialize", ["protocolVersion": "2099-01-01"]))
    XCTAssertEqual(self.result(unknown)?["protocolVersion"] as? String, DewMCPServer.handshakeVersions[0], "the newest it knows")
  }

  func testStatelessRequestsCarryTheirVersion() throws {
    let server = server()
    XCTAssertEqual(errorCode(server.handle(request(1, "tools/list"))), -32602, "no version and no handshake")
    let discover = try XCTUnwrap(result(server.handle(request(2, "server/discover", modern: true))))
    XCTAssertEqual(discover["resultType"] as? String, "complete")
    XCTAssertTrue((discover["supportedVersions"] as? [String])?.contains("2026-07-28") == true)
    XCTAssertNotNil(discover["ttlMs"])
    XCTAssertEqual(((discover["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"] as? [String: Any])?["name"] as? String, "dew")

    let list = try XCTUnwrap(result(server.handle(request(3, "tools/list", modern: true))))
    XCTAssertEqual(list["resultType"] as? String, "complete")
    XCTAssertEqual(list["cacheScope"] as? String, "private")
    XCTAssertEqual((list["tools"] as? [Any])?.count, 4)

    let old = server.handle(["jsonrpc": "2.0", "id": 4, "method": "tools/list",
                             "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "1900-01-01", "io.modelcontextprotocol/clientCapabilities": [:]]]])
    XCTAssertEqual(errorCode(old), -32022)
    let data = ((old as? [String: Any])?["error"] as? [String: Any])?["data"] as? [String: Any]
    XCTAssertEqual(data?["requested"] as? String, "1900-01-01")
    XCTAssertEqual(data?["supported"] as? [String], DewMCPServer.supportedVersions)

    let noCapabilities = server.handle(["jsonrpc": "2.0", "id": 5, "method": "tools/list",
                                        "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]]])
    XCTAssertEqual(errorCode(noCapabilities), -32602)
    XCTAssertEqual(errorCode(server.handle(request(6, "resources/list", modern: true))), -32601)
    XCTAssertEqual(errorCode(server.handle(["jsonrpc": "2.0", "id": 7])), -32600)
  }

  func testACallGoesOverTheSocketAsACommand() throws {
    let recorder = Recorder()
    let server = server(recorder)
    let answer = try XCTUnwrap(result(server.handle(request(1, "tools/call", ["name": "click", "arguments": ["args": ["@2"], "timeout": 200]], modern: true))))
    XCTAssertEqual(answer["isError"] as? Bool, false)
    XCTAssertEqual(answer["resultType"] as? String, "complete")
    XCTAssertEqual((answer["content"] as? [[String: Any]])?.first?["text"] as? String, "ok")
    XCTAssertEqual(recorder.requests.first, DewRequest(argv: ["click", "--max-chars", "20000", "--timeout", "200", "--", "@2"], cwd: "/tmp", json: false,
                                                            timeout: 210, client: "mcp"),
                   "marked as an agent tool's, which the app holds to what an agent may do")
    XCTAssertEqual(recorder.timeouts.first, 210, "the answer waits longer than the command")
    XCTAssertEqual(server.finished(requestID: 1), false, "not canceled")
  }

  func testAFailedCommandIsAToolErrorWithTheAppsMessage() throws {
    let recorder = Recorder()
    recorder.answer = { _ in DewResponse(exitCode: 6, stderr: "dew wait: the page was still loading after 5 s\n") }
    let server = server(recorder)
    _ = server.handle(request(1, "initialize", ["protocolVersion": "2025-11-25"]))
    let answer = try XCTUnwrap(result(server.handle(request(2, "tools/call", ["name": "click", "arguments": ["args": ["@2"]]]))))
    XCTAssertEqual(answer["isError"] as? Bool, true)
    let text = try XCTUnwrap((answer["content"] as? [[String: Any]])?.first?["text"] as? String)
    XCTAssertTrue(text.hasPrefix("dew wait: the page was still loading after 5 s\n(exit 6: a wait timed out)"), text)

    let refused = try XCTUnwrap(result(server.handle(request(3, "tools/call", ["name": "settings", "arguments": ["args": ["set", "x", "y"]]]))))
    XCTAssertEqual(refused["isError"] as? Bool, true)
    XCTAssertEqual(recorder.requests.count, 1, "a person's change never reaches Dew")
    XCTAssertEqual(errorCode(server.handle(request(4, "tools/call", ["name": "quit"]))), -32602, "not a tool")
    XCTAssertEqual(errorCode(server.handle(request(5, "tools/call", ["name": "nope"]))), -32602)
  }

  func testAnAgentNotAllowedOnASiteGetsTheAppsWordsBack() throws {
    let recorder = Recorder()
    recorder.lines = [.notice("waiting for the person to let Claude Code control github.com: Dew is asking them (up to 60 s)")]
    recorder.answer = { _ in
      DewResponse(exitCode: 7, stderr: "dew click: the person didn't allow Claude Code to control github.com. Don't retry: ask them to allow it\n")
    }
    let catalog = DewCatalog(version: "test", commands: [Self.info("click")], instructions: "",
                                 exitStatuses: ["7": "the person didn't allow this agent on this site: don't retry, ask them in your chat"])
    let server = server(recorder, catalog: catalog)
    _ = server.handle(request(1, "initialize", ["protocolVersion": "2025-11-25"]))
    let answer = try XCTUnwrap(result(server.handle(request(2, "tools/call", ["name": "click", "arguments": ["args": ["@2"]]]))))
    XCTAssertEqual(answer["isError"] as? Bool, true)
    let text = try XCTUnwrap((answer["content"] as? [[String: Any]])?.first?["text"] as? String)
    XCTAssertTrue(text.contains("Don't retry: ask them to allow it\n(exit 7: the person didn't allow this agent on this site"), text)
  }

  func testTheCatalogIsAskedForOnlyWhenNeeded() throws {
    let recorder = Recorder()
    let server = server(recorder)
    _ = server.handle(request(1, "initialize", ["protocolVersion": "2025-11-25"]))
    XCTAssertEqual(recorder.ways, [.saved], "the handshake reads what the app saved, and never waits on Dew")
    _ = server.handle(request(2, "tools/list"))
    XCTAssertEqual(recorder.ways, [.saved, .current], "listing asks for the current one")
    _ = server.handle(request(3, "tools/call", ["name": "status"]))
    _ = server.handle(request(4, "tools/call", ["name": "click", "arguments": ["args": ["@1"]]]))
    XCTAssertEqual(recorder.ways, [.saved, .current], "calls go by the one known")
    _ = server.handle(request(5, "tools/call", ["name": "nope"]))
    XCTAssertEqual(recorder.ways.last, .current, "a command it doesn't know: asked again (Dew may have been updated)")
  }

  func testACancelWhileTheCatalogIsComingStopsTheCall() throws {
    let recorder = Recorder()
    let server = server(recorder)
    recorder.whileGettingCatalog = { server.cancel(requestID: 1) }
    _ = server.handle(request(1, "tools/call", ["name": "click", "arguments": ["args": ["@1"]]], modern: true))
    XCTAssertTrue(recorder.requests.isEmpty, "the click never went")
    XCTAssertTrue(server.finished(requestID: 1), "and its answer isn't sent")
  }

  func testTheLogLevelIsKept() throws {
    let recorder = Recorder()
    recorder.lines = [.notice("waiting")]
    let server = server(recorder)
    _ = server.handle(request(1, "initialize", ["protocolVersion": "2025-11-25"]))
    XCTAssertNotNil(result(server.handle(request(2, "logging/setLevel", ["level": "warning"]))))
    _ = server.handle(request(3, "tools/call", ["name": "status"]))
    XCTAssertTrue(recorder.notified.isEmpty, "a notice is below warning")
    _ = server.handle(request(4, "logging/setLevel", ["level": "debug"]))
    _ = server.handle(request(5, "tools/call", ["name": "status"]))
    XCTAssertEqual(recorder.notified.count, 1)
    XCTAssertEqual(errorCode(server.handle(request(6, "logging/setLevel", ["level": "loud"]))), -32602)
  }

  func testTheConfigIsQuotedForEachApp() {
    let text = DewMCPConfig.text(tool: "/Users/me/My Apps/Dew.app/Contents/Helpers/dew", arguments: ["--profile", "/tmp/it's \"here\"", "mcp"])
    XCTAssertTrue(text.contains(#"claude mcp add --scope user dew -- '/Users/me/My Apps/Dew.app/Contents/Helpers/dew' --profile '/tmp/it'\''s "here"' mcp"#), text)
    XCTAssertTrue(text.contains(#"args = ["--profile", "/tmp/it's \"here\"", "mcp"]"#), text)
    XCTAssertTrue(text.contains("tool_timeout_sec = 600"))
    XCTAssertTrue(text.contains(#""command" : "/Users/me/My Apps/Dew.app/Contents/Helpers/dew""#), text)
    XCTAssertEqual(DewMCPConfig.shellQuoted("/usr/local/bin/dew"), "/usr/local/bin/dew")
    XCTAssertEqual(DewMCPConfig.tomlString("a\\b\n"), #""a\\b\n""#)
  }

  @MainActor
  func testEveryCommandThatDeletesClearsImportsOrChangesASettingIsThePersons() {
    let ids = CommandRegistry.standard.ids
    XCTAssertGreaterThan(ids.count, 100)
    for id in ids {
      let raw = id.rawValue.lowercased()
      if ["settings.", "delete", "clear", "import"].contains(where: { raw.hasPrefix($0) }) {
        XCTAssertTrue(DewAgentPolicy.isPersonOnly(id), "\(id) is the person's")
      }
    }
    for id: CommandID in [.toggleRecordingForAssistant, .pasteAndMatchStyle, .pasteLinkAsNewPage, .viewDewPasswords, .viewCardCredentials,
                          .logOut, .resetAccount, .migrateBrowser, .changeSearchEngine, .importUnpackedExtension] {
      XCTAssertTrue(DewAgentPolicy.isPersonOnly(id), "\(id) is the person's")
    }
    for id: CommandID in [.newPage, .reloadPage, .goBack, .archiveWorkspace, .toggleLeftPanel, .createWorkspace] {
      XCTAssertFalse(DewAgentPolicy.isPersonOnly(id), "\(id) is fine for an agent")
    }
    // Every import, and Extensions from folders, is refused to an outside agent too, through dew mcp and from its own shell.
    for id in ids where id.rawValue.lowercased().hasPrefix("import") || id == .openUnpackedExtensions {
      XCTAssertTrue(DewAgentPolicy.isRefusedToOutsideAgents(id), "\(id) is refused to outside agents")
    }
  }

  /// Through dew mcp, an extension's own pages open in Dew and go by the person's answer for that extension, as any
  /// site does; extension management (`dew://extensions`, `chrome://extensions`, Extensions from folders) is refused.
  func testAnExtensionsOwnPagesAreASiteAndManagementIsRefused() throws {
    for url in ["chrome-extension://aaaabbbbccccddddeeeeffffgggghhhh/options.html", "chrome-extension://aaaabbbbccccddddeeeeffffgggghhhh/popup.html"] {
      let page = try XCTUnwrap(URL(string: url))
      XCTAssertNil(OutsideAgentAccess.otherAppRefusal(page), url)
      XCTAssertFalse(OutsideAgentAccess.isExtensionsPage(page), url)
      XCTAssertEqual(AgentSite.site(of: page), "chrome-extension://aaaabbbbccccddddeeeeffffgggghhhh", url)
      XCTAssertNil(OutsideAgentAccess.pageRefusal(AgentSite.site(of: page)), url)
    }
    for url in ["dew://extensions", "dew://extensions/?id=aaaabbbbccccddddeeeeffffgggghhhh", "chrome://extensions/shortcuts",
                "dew://unpacked-extensions"] {
      let page = try XCTUnwrap(URL(string: url))
      XCTAssertNil(OutsideAgentAccess.otherAppRefusal(page), "\(url) opens in Dew")
      XCTAssertTrue(OutsideAgentAccess.isExtensionsPage(page), url)
      XCTAssertNotNil(OutsideAgentAccess.pageRefusal(AgentSite.site(of: page)), url)
    }
  }

  func testPastingIsTheOneKeyAnAgentCantPress() throws {
    for keys in ["cmd+v", "shift+cmd+v", "opt+shift+cmd+V"] {
      XCTAssertTrue(DewAgentPolicy.isPaste(try XCTUnwrap(DewKeys.parse(keys))), keys)
    }
    for keys in ["v", "cmd+c", "cmd+a", "enter", "ctrl+v"] {
      XCTAssertFalse(DewAgentPolicy.isPaste(try XCTUnwrap(DewKeys.parse(keys))), keys)
    }
  }

  func testAnOlderRequestStillReads() throws {
    let old = try JSONDecoder().decode(DewRequest.self, from: Data(#"{"argv": ["status"], "cwd": "/", "json": false}"#.utf8))
    XCTAssertNil(old.client)
    let round = try JSONDecoder().decode(DewRequest.self, from: JSONEncoder().encode(DewRequest.fromTool(["x"], cwd: "/", json: true, client: "mcp")))
    XCTAssertEqual(round.client, "mcp")
  }

  func testTheSessionIsTheToolsUnlessTheCallerNamesOne() {
    XCTAssertEqual(DewRequest.fromTool(["tabs"], cwd: "/", json: false, environment: ["DEW_SESSION": "fix"]).session, "fix")
    XCTAssertEqual(DewRequest.fromTool(["tabs"], cwd: "/", json: false, session: "other", environment: ["DEW_SESSION": "fix"]).session, "other")
    XCTAssertNil(DewRequest.fromTool(["tabs"], cwd: "/", json: false, environment: ["DEW_SESSION": ""]).session)
    XCTAssertNil(DewRequest.fromTool(["tabs"], cwd: "/", json: false, environment: [:]).session)
  }

  func testLinesBeforeTheAnswer() {
    XCTAssertEqual(DewLine(Data(#"{"notice": "waiting for you in Dew"}"#.utf8)), .notice("waiting for you in Dew"))
    XCTAssertEqual(DewLine(Data(#"{"stream": "GET /a 200"}"#.utf8)), .stream("GET /a 200"))
    XCTAssertEqual(DewLine(Data(#"{"stream": {"level": "log", "text": "hi"}}"#.utf8)), .stream(#"{"level":"log","text":"hi"}"#))
    XCTAssertNil(DewLine(Data(#"{"exitCode": 0, "stdout": "notice", "stderr": ""}"#.utf8)), "the answer itself")
    XCTAssertNil(DewLine(Data("not json".utf8)))
  }

  func testWhatDewSaysWhileWaitingReachesTheClient() throws {
    let recorder = Recorder()
    recorder.lines = [.notice("waiting for you to allow Claude Code on example.com in Dew"), .stream("first"), .stream("second")]
    let server = server(recorder)
    // Asked for progress: the notice comes as progress, and heads the answer; what was streamed is part of it.
    var meta = Self.modern
    meta["progressToken"] = "t1"
    let answer = try XCTUnwrap(result(server.handle(request(1, "tools/call", ["name": "status", "_meta": meta]))))
    XCTAssertEqual((answer["content"] as? [[String: Any]])?.first?["text"] as? String,
                   "dew: waiting for you to allow Claude Code on example.com in Dew\nfirst\nsecond\nok")
    XCTAssertEqual(recorder.notified.count, 1)
    XCTAssertEqual(recorder.notified.first?["method"] as? String, "notifications/progress")
    let progress = try XCTUnwrap(recorder.notified.first?["params"] as? [String: Any])
    XCTAssertEqual(progress["progressToken"] as? String, "t1")
    XCTAssertEqual(progress["progress"] as? Int, 1)
    XCTAssertEqual(progress["message"] as? String, "waiting for you to allow Claude Code on example.com in Dew")

    // Stateless, no progress and no log level asked for: nothing extra is sent.
    _ = server.handle(request(2, "tools/call", ["name": "status"], modern: true))
    XCTAssertEqual(recorder.notified.count, 1)

    // After the handshake (which offers logging), a log message.
    _ = server.handle(request(3, "initialize", ["protocolVersion": "2025-06-18"]))
    recorder.answer = { _ in DewResponse(exitCode: 8, stderr: "dew click: the person hasn't answered") }
    let failed = try XCTUnwrap(result(server.handle(request(4, "tools/call", ["name": "click", "arguments": ["args": ["@1"]]]))))
    XCTAssertEqual(recorder.notified.last?["method"] as? String, "notifications/message")
    XCTAssertEqual((recorder.notified.last?["params"] as? [String: Any])?["level"] as? String, "notice")
    let text = try XCTUnwrap((failed["content"] as? [[String: Any]])?.first?["text"] as? String)
    XCTAssertTrue(text.hasPrefix("dew: waiting for you to allow"), text)
    XCTAssertTrue(text.hasSuffix("(exit 8)"), "a status the catalog doesn't explain is still named: \(text)")
  }

  func testAWaitThatKeepsSayingSoIsSaidOnceButKeepsTheCallAlive() throws {
    let recorder = Recorder()
    recorder.lines = [.notice("waiting for the person: Sign in?"), .notice("waiting for the person: Sign in?"), .notice("waiting for the person: Sign in?")]
    let server = server(recorder)
    var meta = Self.modern
    meta["progressToken"] = "t1"
    let answer = try XCTUnwrap(result(server.handle(request(1, "tools/call", ["name": "status", "_meta": meta]))))
    XCTAssertEqual((answer["content"] as? [[String: Any]])?.first?["text"] as? String, "dew: waiting for the person: Sign in?\nok")
    XCTAssertEqual(recorder.notified.compactMap { ($0["params"] as? [String: Any])?["progress"] as? Int }, [1, 2, 3], "each one is progress")

    // As log messages, once.
    _ = server.handle(request(2, "initialize", ["protocolVersion": "2025-06-18"]))
    _ = server.handle(request(3, "tools/call", ["name": "status"]))
    XCTAssertEqual(recorder.notified.filter { $0["method"] as? String == "notifications/message" }.count, 1)
  }

  func testALongAnswerComesAsTheAppCutIt() throws {
    let recorder = Recorder()
    let cut = "part\n[truncated: 900 more chars, use --offset 100]"
    recorder.answer = { _ in DewResponse(stdout: cut) }
    let server = server(recorder)
    let answer = try XCTUnwrap(result(server.handle(request(1, "tools/call", ["name": "status", "arguments": ["max_chars": 100]], modern: true))))
    XCTAssertEqual((answer["content"] as? [[String: Any]])?.first?["text"] as? String, cut, "not cut again here")
    XCTAssertEqual(recorder.requests.last?.argv, ["status", "--max-chars", "100"])
    XCTAssertEqual(recorder.requests.last?.timeout, 120, "the request says how long the tool waits")

    // A text answer's note on what's left comes on stderr, and is part of the answer.
    recorder.answer = { _ in DewResponse(stdout: "part", stderr: "dew status: truncated: 900 more chars, use --offset 100") }
    let noted = try XCTUnwrap(result(server.handle(request(2, "tools/call", ["name": "status", "arguments": [:] as [String: Any]], modern: true))))
    XCTAssertEqual((noted["content"] as? [[String: Any]])?.first?["text"] as? String, "part\ndew status: truncated: 900 more chars, use --offset 100")

    // JSON that fit comes as itself; JSON that didn't, as the app's window, which says where to read on.
    recorder.answer = { _ in DewResponse(stdout: #"{"content": "{\"id\":\"ab\"}", "format": "json", "more": false, "offset": 0, "total": 11, "nextOffset": null}"#) }
    let fit = try XCTUnwrap(result(server.handle(request(3, "tools/call", ["name": "status", "arguments": ["json": true]], modern: true))))
    XCTAssertEqual((fit["content"] as? [[String: Any]])?.first?["text"] as? String, #"{"id":"ab"}"#)
    let window = #"{"content": "{\"id", "format": "json", "more": true, "offset": 0, "total": 11, "nextOffset": 4}"#
    recorder.answer = { _ in DewResponse(stdout: window) }
    let more = try XCTUnwrap(result(server.handle(request(4, "tools/call", ["name": "status", "arguments": ["json": true, "max_chars": 4]], modern: true))))
    XCTAssertEqual((more["content"] as? [[String: Any]])?.first?["text"] as? String, window)
  }

  func testAScreenshotComesBackAsAPicture() throws {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dew-mcp-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let file = scratch.appendingPathComponent("shot.png")
    try Self.png(width: 3200, height: 2000).write(to: file)
    let recorder = Recorder()
    recorder.answer = { request in
      XCTAssertTrue(request.json, "asked for its path as data")
      return DewResponse(stdout: #"{"path": "\#(file.path)", "width": 3200, "height": 2000, "what": "window 3200×2000", "scale": 2}"#)
    }
    let answer = try XCTUnwrap(result(server(recorder).handle(request(1, "tools/call", ["name": "screenshot", "arguments": [:]], modern: true))))
    let content = try XCTUnwrap(answer["content"] as? [[String: Any]])
    XCTAssertEqual(content.first?["type"] as? String, "image")
    XCTAssertEqual(content.first?["mimeType"] as? String, "image/png")
    let data = try XCTUnwrap(Data(base64Encoded: content.first?["data"] as? String ?? ""))
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    XCTAssertEqual(image.width, DewMCPServer.imageMaxSide, "made small enough for the model")
    let caption = try XCTUnwrap(content.last?["text"] as? String)
    XCTAssertTrue(caption.hasPrefix("\(file.path) (3200×2000), shown at 1568×980"), caption)
    XCTAssertTrue(caption.contains("÷ 0.98"), caption)
  }

  static func png(width: Int, height: Int) throws -> Data {
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try XCTUnwrap(context.makeImage())
    let data = NSMutableData()
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
  }

  func testACancelledCallClosesItsConnection() {
    let server = server()
    let token = server.cancellation(for: 7)
    var pair: [Int32] = [0, 0]
    XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
    defer { close(pair[0]); close(pair[1]) }
    XCTAssertTrue(token.attach(pair[0]))
    // lint: spelling-ok MCP's own notification name
    XCTAssertNil(server.handle(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 7, "reason": "user"]]))
    XCTAssertTrue(token.isCancelled)
    var byte: UInt8 = 0
    XCTAssertEqual(read(pair[1], &byte, 1), 0, "the other end sees the connection close")
    XCTAssertFalse(token.attach(pair[0]), "nothing more goes out")
    XCTAssertTrue(server.finished(requestID: 7), "and its answer isn't sent")
    XCTAssertFalse(server.cancel(requestID: 7), "it's gone")
  }
}
