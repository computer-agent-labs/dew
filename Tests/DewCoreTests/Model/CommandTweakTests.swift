import XCTest
@testable import DewCore

/// User and AI commands: the step vocabulary, its checks, the commands under "Your commands", their shortcuts, and
/// running them.
@MainActor
final class CommandTweakTests: XCTestCase {
  private func step(_ verb: String, _ args: LiveValue) -> LiveValue { .object([verb: args]) }

  private func morning(workspace: String = "Work") -> TweakRecipe {
    TweakRecipe(name: "Morning", emoji: "☀️", kind: .command, steps: [
      step("workspace", .string(workspace)),
      step("open", .string("https://mail.example")),
      step("open", .object(["url": .string("https://calendar.example"), "side": .bool(true)])),
      step("run", .string(CommandID.focusMode.rawValue)),
    ])
  }

  func testTheVocabulary() {
    XCTAssertEqual(CommandTweakStep(step("open", .string("https://a.example/x"))), .open(URL(string: "https://a.example/x")!, workspace: nil, side: false))
    XCTAssertEqual(CommandTweakStep(step("open", .object(["url": .string("https://a.example"), "workspace": .string(" Work "), "side": .bool(true)]))),
                   .open(URL(string: "https://a.example")!, workspace: "Work", side: true))
    XCTAssertEqual(CommandTweakStep(step("workspace", .string("Work"))), .workspace("Work"))
    XCTAssertEqual(CommandTweakStep(step("run", .string("zoomIn"))), .run(.zoomIn))
    XCTAssertEqual(CommandTweakStep(step("ask", .string("Summarize {page}"))), .ask("Summarize {page}"))
    XCTAssertEqual(CommandTweakStep.open(URL(string: "https://a.example")!, workspace: "W", side: true).value,
                   step("open", .object(["url": .string("https://a.example"), "workspace": .string("W"), "side": .bool(true)])))
  }

  func testWhatACommandStepCantBe() {
    func refused(_ v: LiveValue, _ why: String, file: StaticString = #filePath, line: UInt = #line) {
      if case .ok = CommandTweakCheck.parse(v) { XCTFail("kept: \(why)", file: file, line: line) }
    }
    refused(step("open", .string("javascript:alert(1)")), "not a website")
    refused(step("open", .string("file:///etc/passwd")), "a file")
    refused(step("open", .string("dew://settings")), "Dew's own page")
    refused(step("open", .string("https://a.example/" + String(repeating: "x", count: 2100))), "too long")
    refused(step("run", .string("deleteWorkspace")), "deletes")
    refused(step("run", .string("clearHistory")), "clears")
    refused(step("run", .string("logOut")), "a person-only command")
    refused(step("run", .string("turnOffAllTweaks")), "tweaks are the person's")
    refused(step("run", .string("hideOnPage")), "not on the list")
    refused(step("workspace", .string("")), "no name")
    refused(step("ask", .string("")), "no prompt")
    refused(step("ask", .string("Hide \u{202E}this")), "a bidi override")
    refused(step("shell", .string("rm -rf ~")), "not a command step")
  }

  func testACommandIsCheckedStepByStep() {
    XCTAssertEqual(TweakCheck.check(morning()).problems, [])
    var bad = morning()
    bad.steps.append(step("run", .string("deleteWorkspace")))
    XCTAssertEqual(TweakCheck.check(bad).problems, [.commandStep(4, "can't run “deleteWorkspace”")])
    // An AI command is its one step.
    var mixed = morning()
    mixed.steps.append(step("ask", .string("Summarize {page}")))
    XCTAssertEqual(TweakCheck.check(mixed).problems, [.commandStep(0, "asks Dew Agent, so it's the command's only step")])
    let ai = TweakRecipe(name: "Bullets", kind: .command, steps: [step("ask", .string("Summarize {page} as 3 bullets for Slack"))])
    XCTAssertEqual(TweakCheck.check(ai).problems, [])
    XCTAssertTrue(ai.isAICommand)
    XCTAssertFalse(morning().isAICommand)
  }

  /// The placeholders name what goes beside the prompt as marked data; the page's words never go inside it.
  func testPlaceholders() {
    XCTAssertEqual(CommandTweakStep.fill("Summarize {page} at {url}: {selection}", hasPage: true, hasSelection: true),
                   "Summarize this page at this page's address: the selected text")
    XCTAssertEqual(CommandTweakStep.fill("Explain {selection}", hasPage: true, hasSelection: false), "Explain (nothing selected)")
    XCTAssertEqual(CommandTweakStep.fill("Where am I? {url} {page}", hasPage: false, hasSelection: false), "Where am I? (no page) (no page)")
  }

  // MARK: Yours

  private func environment(_ library: BrowserLibrary, workspaces: [WorkspaceSummary]) -> (CommandEnvironment, PreviewCommandContext) {
    let context = PreviewCommandContext(workspaces: workspaces, currentWorkspaceID: workspaces.first?.id)
    context.tweakLibrary = library
    return (CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence()), context)
  }

  func testAnActiveCommandTweakIsACommandUnderYours() throws {
    let library = BrowserLibrary()
    let home = WorkspaceSummary(title: "Home"), work = WorkspaceSummary(title: "Work")
    let (env, context) = environment(library, workspaces: [home, work])
    let t = try library.addTweak(morning()).get()
    _ = try library.addTweak(TweakRecipe(name: "No Shorts", kind: .page, scope: TweakWhere(site: "youtube.com"),
                                         steps: [step("dark", .null)])).get()
    let id = UserCommands.id(t.id)
    let yours = env.paletteCommands().filter { $0.row.category == .yours }
    XCTAssertEqual(yours.map(\.id), [id], "only the command tweak")
    XCTAssertEqual(yours.first?.row.title, "Morning")
    XCTAssertEqual(yours.first?.row.subtitle, "4 steps")

    env.run(id)
    XCTAssertEqual(context.currentWorkspaceID, work.id, "went to Work by name")
    XCTAssertEqual(context.lastWorkspaceSwitchOpensNewPage, false, "command tweak does not open a New Page on switch")
    XCTAssertTrue(context.log.contains("createTab(https://mail.example,side:false,last:true)"))
    XCTAssertTrue(context.log.contains("createTab(https://calendar.example,side:true,last:true)"))
    XCTAssertEqual(env.lastExecutedCommandID, .focusMode, "its run step ran Dew's command")

    // Off: no row, and its id runs nothing.
    library.setTweak(t.id, on: false)
    XCTAssertTrue(env.paletteCommands().filter { $0.row.category == .yours }.isEmpty)
    XCTAssertNil(env.definition(id))
  }

  /// ⌘K's full list, unfiltered: "Your commands" is the first category (after the pinned rows and New Features), and
  /// not there with no commands of yours; typing "your commands" finds them.
  func testYoursLeadsTheCommandLine() throws {
    let library = BrowserLibrary()
    let (env, _) = environment(library, workspaces: [WorkspaceSummary(title: "Work")])
    func model(_ text: String = "") -> LazySearchModel {
      let request = LazySearchRequest(filter: .command)
      env.modals.present(.lazySearch(request))
      let model = LazySearchModel(env: env, request: request, suggestionsClient: NoSuggestionsClient())
      model.searchText = text
      return model
    }
    func titles() -> [String] { model().sections.map(\.title) }
    XCTAssertEqual(CommandCategory.yours.sectionTitle, "Your commands")
    XCTAssertFalse(titles().contains("Your commands"))
    let t = try library.addTweak(morning()).get()
    let shown = titles()
    let firstCategory = shown.first { t in CommandCategory.allCases.contains { $0.sectionTitle == t } }
    XCTAssertEqual(firstCategory, "Your commands", "\(shown)")
    let found = model("your commands").sections.first { $0.title == "Your commands" }?.options.map(\.title)
    XCTAssertEqual(found, ["Morning"], "searched by its section's name")
    library.setTweak(t.id, on: false)
    XCTAssertFalse(titles().contains("Your commands"), "off: no Your commands section")
  }

  func testAnAICommandAsksDew() throws {
    let library = BrowserLibrary()
    let (env, context) = environment(library, workspaces: [WorkspaceSummary(title: "Home")])
    let t = try library.addTweak(TweakRecipe(name: "Bullets", emoji: "📝", kind: .command,
                                             steps: [step("ask", .string("Summarize {page} as 3 bullets"))])).get()
    XCTAssertEqual(env.row(UserCommands.id(t.id))?.subtitle, "Ask Dew")
    env.run(UserCommands.id(t.id))
    XCTAssertEqual(context.log.last, "runAICommand(Summarize {page} as 3 bullets)", "filled when run, by the app")
  }

  func testAnAICommandIsHiddenWithAskDewOff() throws {
    let library = BrowserLibrary()
    let ask = try library.addTweak(TweakRecipe(name: "Bullets", kind: .command, steps: [step("ask", .string("Summarize {page}"))])).get()
    let plain = try library.addTweak(morning()).get()
    XCTAssertEqual(UserCommands.definitions(library, workspaceID: nil).map(\.id), [UserCommands.id(ask.id), UserCommands.id(plain.id)])
    XCTAssertEqual(UserCommands.definitions(library, workspaceID: nil, askDewOn: false).map(\.id), [UserCommands.id(plain.id)],
                   "no row in the command bar or Settings › Shortcuts, as Dew's own AI commands")
    XCTAssertNil(UserCommands.definition(for: UserCommands.id(ask.id), in: library, workspaceID: nil, askDewOn: false))
  }

  func testACommandForAWorkspaceIsOnlyThere() throws {
    let library = BrowserLibrary()
    let work = Fixture.workspace("Work", in: library), home = Fixture.workspace("Home", in: library)
    let (env, context) = environment(library, workspaces: [WorkspaceSummary(id: home.id, title: "Home"), WorkspaceSummary(id: work.id, title: "Work")])
    let t = try library.addTweak(TweakRecipe(name: "Standup", kind: .command, scope: TweakWhere(site: "example.com", workspaceID: work.id),
                                             steps: [step("open", .string("https://standup.example"))])).get()
    let id = UserCommands.id(t.id)
    XCTAssertEqual(context.currentWorkspaceID, home.id)
    XCTAssertFalse(env.paletteCommands().contains { $0.id == id }, "not in Home")
    env.run(id)
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createTab") }, "nor run there")
    context.goToWorkspace(work.id)
    XCTAssertTrue(env.paletteCommands().contains { $0.id == id }, "in Work, whatever page is in front (a site doesn't limit it)")
    env.run(id)
    XCTAssertTrue(context.log.contains { $0.hasPrefix("createTab(https://standup.example") })
  }

  func testWorkspacesComingAndGoingTellTheFollowers() {
    let library = BrowserLibrary()
    var calls = 0
    library.tweaksDidChange.append { calls += 1 }
    let ws = Fixture.workspace("Work", in: library)
    XCTAssertEqual(calls, 1, "added")
    library.removeFromWorkspaces(ws)
    XCTAssertEqual(calls, 2, "removed")
  }

  func testTheShortcutStoreFollowsTheTweaks() async throws {
    let library = BrowserLibrary()
    let (env, _) = environment(library, workspaces: [WorkspaceSummary(title: "Home")])
    UserCommands.follow(library, env: env)
    let t = try library.addTweak(morning()).get()
    for _ in 0..<50 where env.shortcuts.extraRemappableOrder.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(env.shortcuts.extraRemappableOrder, [UserCommands.id(t.id)], "a new command tweak's id becomes remappable")
    library.removeTweak(id: t.id)
    for _ in 0..<50 where !env.shortcuts.extraRemappableOrder.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(env.shortcuts.extraRemappableOrder, [])
  }

  func testAnOutOfScopeCommandHoldsNoKey() throws {
    let library = BrowserLibrary()
    let work = Fixture.workspace("Work", in: library), home = Fixture.workspace("Home", in: library)
    let (env, context) = environment(library, workspaces: [WorkspaceSummary(id: home.id, title: "Home"), WorkspaceSummary(id: work.id, title: "Work")])
    let t = try library.addTweak(TweakRecipe(name: "Standup", kind: .command, scope: TweakWhere(workspaceID: work.id),
                                             steps: [step("open", .string("https://standup.example"))])).get()
    let id = UserCommands.id(t.id), key = Shortcut("s", [.option])
    UserCommands.follow(library, env: env)
    env.shortcuts.setShortcuts([key], for: id)
    XCTAssertFalse(env.shortcuts.extraRemappableOrder.contains(id), "in Home it's not a command")
    XCTAssertEqual(env.shortcuts.shortcuts(for: id), [], "so its key goes to the page")
    context.goToWorkspace(work.id)
    env.followUserCommands()
    XCTAssertEqual(env.shortcuts.shortcuts(for: id), [key], "in Work it has it")
  }

  /// The ids kept between keys (`CommandEnvironment.userCommandIDs`) are those a fresh build gives, through every change
  /// they come from: tweaks added, changed, switched off or paused, "Turn off all tweaks", the ⌥ start, a workspace gone,
  /// the workspace in front, Ask Dew, another library and none.
  func testTheKeptUserCommandIDsAreAFreshBuild() throws {
    let library = BrowserLibrary()
    let work = Fixture.workspace("Work", in: library), home = Fixture.workspace("Home", in: library)
    let (env, context) = environment(library, workspaces: [WorkspaceSummary(id: home.id, title: "Home"), WorkspaceSummary(id: work.id, title: "Work")])
    env.cachesUserCommandIDs = true  // whatever DEW_KEY_PATH_FULL says
    func same(_ why: String, file: StaticString = #filePath, line: UInt = #line) {
      let fresh = env.userCommands().map(\.id)
      XCTAssertEqual(env.userCommandIDs(), fresh, why, file: file, line: line)
      XCTAssertEqual(env.userCommandIDs(), fresh, "\(why), asked again", file: file, line: line)
      env.followUserCommands()
      XCTAssertEqual(env.shortcuts.extraRemappableOrder, fresh + WorkspaceCommands.ids(context.tweakLibrary),
                     "\(why): the shortcut store", file: file, line: line)
    }
    same("none yet")
    let plain = try library.addTweak(morning()).get()
    same("one added")
    let ask = try library.addTweak(TweakRecipe(name: "Bullets", kind: .command, steps: [step("ask", .string("Summarize {page}"))])).get()
    same("an AI one added")
    let standup = try library.addTweak(TweakRecipe(name: "Standup", kind: .command, scope: TweakWhere(workspaceID: work.id),
                                                   steps: [step("open", .string("https://standup.example"))])).get()
    same("one for Work, from Home")
    XCTAssertFalse(env.userCommandIDs().contains(UserCommands.id(standup.id)))
    context.goToWorkspace(work.id)
    same("in Work")
    XCTAssertTrue(env.userCommandIDs().contains(UserCommands.id(standup.id)))
    library.setTweak(plain.id, on: false)
    same("one switched off")
    library.setTweak(plain.id, on: true)
    same("and back on")
    _ = library.changeTweak(ask.id, to: morning(workspace: "Home"))
    same("the AI one changed to steps")
    _ = library.changeTweak(ask.id, to: TweakRecipe(name: "Bullets", kind: .command, steps: [step("ask", .string("Bullets {page}"))]))
    same("and back to asking")
    library.tweaksPausedHere = [plain.id]
    same("one paused here")
    library.tweaksPausedHere = []
    library.setAllTweaksOff(true)
    same("all off")
    library.setAllTweaksOff(false)
    library.tweaksHeldThisLaunch = true
    same("the ⌥ start")
    library.tweaksHeldThisLaunch = false
    same("turned back on")

    let suite = "command-tweak-kept-ids"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    env.backend = DewBackend(config: DewBackendConfig.mock(api: URL(string: "https://api.test")!), tokenStore: MemoryDewTokenStore(),
                             defaults: defaults)
    same("a backend, Ask Dew on")
    env.backend?.ai.set(.chat, on: false)
    same("Ask Dew off")
    XCTAssertFalse(env.userCommandIDs().contains(UserCommands.id(ask.id)))
    env.backend?.ai.set(.chat, on: true)
    same("Ask Dew back on")

    library.removeFromWorkspaces(work)
    same("Work gone")
    library.removeTweak(id: standup.id)
    same("one removed")

    let other = BrowserLibrary()
    context.tweakLibrary = other
    same("another library, empty, at its first revision")
    _ = try other.addTweak(morning()).get()
    same("one added there")
    context.tweakLibrary = nil
    same("no library")
    context.tweakLibrary = library
    same("the first again")
  }

  func testAShortcutForAUserCommand() async throws {
    let library = BrowserLibrary()
    let (env, _) = environment(library, workspaces: [WorkspaceSummary(title: "Home")])
    let t = try library.addTweak(morning()).get()
    let id = UserCommands.id(t.id)
    let key = Shortcut("m", [.option])
    // Set before the store followed the tweaks: saved, matched once it does.
    env.shortcuts.setShortcuts([key], for: id)
    XCTAssertEqual(env.shortcuts.settings.settings.remappedCommands[id.rawValue], [key], "kept with Dew's remaps")
    XCTAssertEqual(env.shortcuts.shortcuts(for: id), [])
    env.shortcuts.setShortcuts([key], for: CommandID("notACommand"))
    XCTAssertNil(env.shortcuts.settings.settings.remappedCommands["notACommand"], "an id that's neither Dew's nor a tweak's stays out")
    UserCommands.follow(library, env: env)
    XCTAssertEqual(env.shortcuts.shortcuts(for: id), [key])
    XCTAssertTrue(env.shortcuts.remappableIDs.contains(id))
    // Off: its key isn't its any more (it goes where it would otherwise); on again, it is.
    library.setTweak(t.id, on: false)
    for _ in 0..<50 where !env.shortcuts.extraRemappableOrder.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(env.shortcuts.shortcuts(for: id), [])
    library.setTweak(t.id, on: true)
    for _ in 0..<50 where env.shortcuts.extraRemappableOrder.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(env.shortcuts.shortcuts(for: id), [key])
  }

  func testAgentsCantRunThePersonsCommands() {
    XCTAssertTrue(DewAgentPolicy.isPersonOnly(UserCommands.id(UUID())), "tweak.<uuid> is the person's")
    XCTAssertFalse(DewAgentPolicy.isPersonOnly(.zoomIn))
  }

  func testAWorkspaceByNameIsAnOpenOne() throws {
    let library = BrowserLibrary()
    let work = WorkspaceSummary(title: "Work"), secret = WorkspaceSummary(title: "Secret", isPrivate: true)
    let second = WorkspaceSummary(title: "work")
    let (env, context) = environment(library, workspaces: [WorkspaceSummary(title: "Home"), work, secret, second])
    XCTAssertEqual(UserCommands.workspaceID("WORK", in: context), work.id, "two with the name: the first in the sidebar")
    XCTAssertNil(UserCommands.workspaceID("Secret", in: context), "not a private one")
    XCTAssertNil(UserCommands.workspaceID(secret.id.uuidString, in: context))
    let t = try library.addTweak(TweakRecipe(name: "Go", kind: .command, steps: [
      step("workspace", .string("Gone")), step("open", .string("https://mail.example")),
    ])).get()
    env.run(UserCommands.id(t.id))
    XCTAssertTrue(context.log.contains("toast:No workspace named Gone"), context.log.joined(separator: ", "))
    XCTAssertFalse(context.log.contains { $0.hasPrefix("createTab") }, "and stops there")
  }

  func testAPromptPastedFromElsewhere() {
    XCTAssertEqual(CommandTweakStep(step("ask", .string("Summarize {page}\r\nas\tbullets\r"))), .ask("Summarize {page}\nas bullets"))
    let t = Tweak(recipe: TweakRecipe(name: "X", kind: .command, steps: [step("frobnicate", .null)]))
    XCTAssertEqual(TweaksSettingsText.subtitle(t, workspaceTitle: nil, problems: TweakCheck.check(t.recipe).problems),
                   "Command · Needs a newer Dew", "a command step this Dew doesn't know")
  }
}
