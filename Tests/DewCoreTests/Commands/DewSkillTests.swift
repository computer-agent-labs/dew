import XCTest
@testable import DewCore

/// `dew skill` and `dew connect`'s skill: its text, from the catalog of this Dew's commands, and where it goes.
final class DewSkillTests: XCTestCase {
  static let usages = [
    "click": "click <@n | css | text=… | x,y> [--tab <page>] [--right] [--double] [--wait] [--timeout s]",
    "settings": "settings [<search>] | get <key> | set <key> <value> | open [<section>]",
  ]

  static func info(_ name: String, personOnly: [String] = []) -> DewCommandInfo {
    let usage = usages[name] ?? name
    return DewCommandInfo(name: name, usage: usage, summary: "\(name) summary", options: DewCatalog.options(inUsage: usage),
                          takesArguments: DewCatalog.takesArguments(usage: usage), personOnly: personOnly)
  }

  /// The app's own part comes after the loop, and into what an MCP client is told; without one nothing is added.
  func testTheAppsNoteIsAPartOfItsOwn() {
    let plain = DewCatalog(version: "1", commands: [], instructions: "")
    var noted = plain
    noted.note = "## Another part\n\nWords."
    XCTAssertEqual(DewAgentGuide.skill(noted).replacingOccurrences(of: "\n## Another part\n\nWords.\n", with: ""), DewAgentGuide.skill(plain))
    XCTAssertTrue(DewAgentGuide.skill(noted).contains("or a screenshot.\n\n## Another part\n\nWords.\n"))
    XCTAssertEqual(DewAgentGuide.mcpInstructions([], note: "Words."), DewAgentGuide.mcpInstructions([]) + "\nWords.")
  }

  func testTheSkillNamesThisDewsCommands() {
    let commands = [Self.info("click"), Self.info("settings", personOnly: ["set"]),
                    DewCommandInfo(name: "quit", usage: "quit", summary: "Quits Dew.", options: [], takesArguments: false, isTool: false)]
    let skill = DewAgentGuide.skill(DewCatalog(version: "1.2 (3)", commands: commands, instructions: "",
                                                 exitStatuses: ["6": "a wait timed out", "1": "failed", "10": "something new"]))
    XCTAssertTrue(skill.hasPrefix("---\nname: dew\ndescription: "), skill)
    XCTAssertTrue(skill.contains("  \(DewAgentGuide.marker)\n"))
    XCTAssertTrue(skill.contains("dew-version: \"1.2 (3)\""))
    XCTAssertEqual(DewSkillCopies.version(of: skill), "1.2 (3)", "what a launch compares a copy by")
    XCTAssertTrue(skill.contains("- `dew \(Self.usages["click"]!)`: click summary"))
    XCTAssertFalse(skill.contains("- `dew quit`"), "only what an agent should run is listed")
    XCTAssertTrue(skill.contains("Leave `settings set`, `quit` to them unless they ask."))
    XCTAssertFalse(skill.contains("snapshot"))
    XCTAssertFalse(skill.contains("--settled"))
    XCTAssertTrue(skill.contains("ask them in your chat"))
    XCTAssertTrue(skill.contains("0 done · 1 failed · 6 a wait timed out · 10 something new"), "the app's statuses, in order")
    XCTAssertFalse(skill.contains("exit 7"), "a Dew that doesn't ask about sites says nothing of it")
    let description = skill.components(separatedBy: "\n")[2]
    XCTAssertLessThanOrEqual(description.count - "description: ".count, 1024, "the Agent Skills limit")
  }

  func testTheSkillSaysDewAsksThePersonAboutSites() {
    let catalog = DewCatalog(version: "1", commands: [Self.info("click")], instructions: "",
                                 exitStatuses: ["7": "the person didn't allow this agent on this site", "8": "the person hasn't answered"])
    let skill = DewAgentGuide.skill(catalog)
    XCTAssertTrue(skill.contains("Dew asks the person whether you may: exit 7 means they said no (don't retry"), skill)
    XCTAssertTrue(skill.contains("exit 8 that they haven't answered yet"))
    XCTAssertTrue(DewAgentGuide.mcpInstructions(catalog.commands).contains("Dew may ask the person first"))
  }

  func testTheSkillSaysThePersonCanStopAnAgent() {
    let catalog = DewCatalog(version: "1", commands: [Self.info("click")], instructions: "",
                                 exitStatuses: ["10": "the person stopped this agent", "11": "Can't", "12": "a question is open"])
    let skill = DewAgentGuide.skill(catalog)
    XCTAssertTrue(skill.contains("exit 10 means they did (don't retry"), skill)
    XCTAssertFalse(DewAgentGuide.skill(DewCatalog(version: "1", commands: [Self.info("click")], instructions: "")).contains("exit 10"),
                   "not from a Dew that can't stop an agent")
  }

  func testTheSkillSaysHowToPointThingsOut() {
    let ask = DewCommandInfo(name: "ask-human", usage: "ask-human <message> [--point <target>]", summary: "",
                             options: [DewOptionInfo(name: "point", value: "<target>")], takesArguments: true)
    let point = DewCommandInfo(name: "point", usage: "point <target> [\"label\"]", summary: "", options: [], takesArguments: true)
    let skill = DewAgentGuide.skill(DewCatalog(version: "1", commands: [ask, point], instructions: ""))
    XCTAssertTrue(skill.contains("Add `--point <target>` to show them where"), skill)
    XCTAssertTrue(skill.contains("`dew point <target> \"label\"` points something out to them"))
    let older = DewAgentGuide.skill(DewCatalog(version: "1", commands: [DewCommandInfo(name: "ask-human", usage: "ask-human <message>",
                                                                                         summary: "", options: [], takesArguments: true)], instructions: ""))
    XCTAssertFalse(older.contains("--point"), "not from a Dew without it")
    XCTAssertFalse(older.contains("dew point"))
  }

  func testTheSkillTakesInCommandsAddedLater() {
    let wait = DewCommandInfo(name: "wait", usage: "wait [--settled]", summary: "", options: [DewOptionInfo(name: "settled")], takesArguments: false)
    let added = ["snapshot", "ask-human", "session", "say"].map { DewCommandInfo(name: $0, usage: $0, summary: "", options: [], takesArguments: true) }
    let catalog = DewCatalog(version: "1", commands: [wait] + added, instructions: "")
    let skill = DewAgentGuide.skill(catalog)
    XCTAssertTrue(skill.contains("`dew snapshot` shows the page"))
    XCTAssertTrue(skill.contains("`dew wait --settled`"))
    XCTAssertTrue(skill.contains("`dew ask-human` asks them in Dew"))
    XCTAssertTrue(skill.contains("`dew session start \"<task>\"` gives your work a chat"))
    // Every agent is asked for a line on its task first and one on what it found, which the person reads in Dew.
    XCTAssertTrue(skill.contains("`dew say \"<your task, and why>\"` before or with your first page"), skill)
    XCTAssertTrue(DewAgentGuide.mcpInstructions(catalog.commands).contains("say (args: [\"<your task, and why>\"]) before or with your first page"))
    XCTAssertFalse(DewAgentGuide.skill(DewCatalog(version: "1", commands: [wait], instructions: "")).contains("dew say"), "not from a Dew without it")
    XCTAssertTrue(DewAgentGuide.agentsSnippet(catalog).contains("`dew snapshot`"))
    XCTAssertTrue(DewAgentGuide.mcpInstructions(catalog.commands).contains("→ snapshot"))
    // A Dew with sessions opens an agent's pages in its chat in Agents, never switching the person's window.
    XCTAssertTrue(skill.contains("opens a page in your chat in Dew's Agents, never switching the person's window"), skill)
    XCTAssertFalse(skill.contains("switches to it"))
    // `dew go` on its own page takes the person there, only when they asked; ask-human stays the way
    // to have them act on a page.
    XCTAssertTrue(skill.contains("`dew go <page>` on one of yours takes the person to it, in your chat: only when they asked to see it"), skill)
    XCTAssertTrue(DewAgentGuide.mcpInstructions(catalog.commands).contains("go on one of your pages takes the person to it: only when they asked"))
    XCTAssertFalse(skill.contains("--in-place"), "not from a Dew that doesn't copy the person's pages")
    // One that copies them says how to act on the person's page itself, and when.
    let click = DewCommandInfo(name: "click", usage: "click <target> [--in-place]", summary: "",
                               options: [DewOptionInfo(name: "in-place")], takesArguments: true)
    let copying = DewCatalog(version: "1", commands: [click] + added, instructions: "")
    XCTAssertTrue(DewAgentGuide.skill(copying).contains("Pass `--in-place` to act on the person's page itself only when they asked"))
    XCTAssertTrue(DewAgentGuide.mcpInstructions(copying.commands).contains("in_place: true acts on the person's page itself"))
    XCTAssertTrue(DewAgentGuide.agentsSnippet(copying).contains("`--in-place`"))
  }

  func testTheSkillSaysHowToFillDragAndRunStepsTogether() {
    func command(_ usage: String) -> DewCommandInfo {
      DewCommandInfo(name: String(usage.prefix { $0 != " " }), usage: usage, summary: "", options: DewCatalog.options(inUsage: usage), takesArguments: true)
    }
    let commands = ["click <target> [--in-place]", "snapshot [--diff]", DewFill.usage, DewDrag.usage, "batch [<file>] [--tab <page>]", "session start"].map(command)
    let skill = DewAgentGuide.skill(DewCatalog(version: "1", commands: commands, instructions: ""))
    for words in ["`dew fill @2 \"Ann\" @4 \"Oslo\"` fills several fields", "it never submits", "`dew drag @3 @7`", "`dew batch --tab <page>` runs several steps",
                  "Its answer ends with what changed on the page", "(click, type, fill, key, press, select, drag, scroll, js, navigate, reload)"] {
      XCTAssertTrue(skill.contains(words), "\(words) in \(skill)")
    }
    XCTAssertTrue(DewAgentGuide.mcpInstructions(commands).contains("fill (args: [\"@2\", \"Ann\", \"@4\", \"Oslo\"])"))
    let older = DewCatalog(version: "1", commands: [Self.info("click"), command("snapshot"), command("batch [<file>]")], instructions: "")
    for words in ["dew fill", "dew drag", "dew batch --tab", "Its answer ends"] { XCTAssertFalse(DewAgentGuide.skill(older).contains(words), "\(words): not from a Dew without it") }
    XCTAssertFalse(DewAgentGuide.mcpInstructions(older.commands).contains("fill ("))
  }

  func testInstallingLeavesAnotherSkillAlone() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("dew-skill-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    let folder = DewAgentGuide.skillFolder(for: .claude, home: home)
    XCTAssertEqual(folder.path, home.appendingPathComponent(".claude/skills/dew").path)
    XCTAssertEqual(DewAgentGuide.skillFolder(for: .codex, home: home).path, home.appendingPathComponent(".agents/skills/dew").path)
    let file = folder.appendingPathComponent("SKILL.md")
    let ours = "---\nname: dew\nmetadata:\n  \(DewAgentGuide.marker)\n---\nv1"
    XCTAssertEqual(try DewAgentGuide.install(ours, in: folder, force: false), .wrote(file))
    XCTAssertEqual(try DewAgentGuide.install(ours, in: folder, force: false), .unchanged(file))
    XCTAssertEqual(try DewAgentGuide.install(ours + "2", in: folder, force: false), .updated(file))
    try "someone else's dew skill".write(to: file, atomically: true, encoding: .utf8)
    XCTAssertEqual(try DewAgentGuide.install(ours, in: folder, force: false), .notOurs(file))
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "someone else's dew skill")
    XCTAssertEqual(try DewAgentGuide.install(ours, in: folder, force: true), .updated(file))
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), ours)
  }

  func testWhichAgentsAndWhichProject() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("dew-skill-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: home) }
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    XCTAssertEqual(DewAgentGuide.agentsPresent(home: home), [.claude], "Claude Code when there's neither")
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
    XCTAssertEqual(DewAgentGuide.agentsPresent(home: home), [.codex])
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
    XCTAssertEqual(DewAgentGuide.agentsPresent(home: home), [.claude, .codex])

    let repo = home.appendingPathComponent("repo")
    let deep = repo.appendingPathComponent("Sources/App")
    try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
    XCTAssertEqual(DewAgentGuide.projectRoot(from: deep).path, deep.standardizedFileURL.path, "no repository: the folder itself")
    try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
    XCTAssertEqual(DewAgentGuide.projectRoot(from: deep).path, repo.standardizedFileURL.path)
    XCTAssertEqual(DewAgentGuide.skillFolder(for: .codex, home: home, project: repo).path, repo.appendingPathComponent(".agents/skills/dew").path)
  }
}
