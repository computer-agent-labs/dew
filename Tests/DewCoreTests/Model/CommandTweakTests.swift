import AppKit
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

  private func next(site: String? = "crunchyroll.com") -> TweakRecipe {
    TweakRecipe(name: "Next episode", kind: .command, scope: TweakWhere(site: site),
                steps: [step("press", .object(["role": .string("link"), "name": .string("Next Episode")]))])
  }

  /// A command that presses something on a page is one only while a page of its site is in front: elsewhere it has no row
  /// and its key is the page's.
  func testACommandThatPressesIsOnlyOnItsSite() throws {
    let library = BrowserLibrary()
    let home = WorkspaceSummary(title: "Home")
    let (env, context) = environment(library, workspaces: [home])
    env.cachesUserCommandIDs = true
    let show = TabSummary(workspaceID: home.id, title: "Show", url: URL(string: "https://www.crunchyroll.com/watch/1"))
    let other = TabSummary(workspaceID: home.id, title: "Other", url: URL(string: "https://crunchyroll.com.evil.test/"))
    context.tabs = [show, other]
    context.primaryTabID = other.id
    let t = try library.addTweak(next()).get(), id = UserCommands.id(t.id), key = Shortcut("n", [.option])
    UserCommands.follow(library, env: env)
    env.shortcuts.setShortcuts([key], for: id)
    XCTAssertNil(env.definition(id))
    XCTAssertEqual(env.shortcuts.shortcuts(for: id), [])
    context.primaryTabID = show.id
    env.followUserCommands()
    XCTAssertEqual(env.shortcuts.shortcuts(for: id), [key], "the kept ids follow the page in front")
    XCTAssertEqual(env.row(id)?.subtitle, "On crunchyroll.com")
    env.run(id)
    XCTAssertEqual(context.log.last, "press(Next Episode)")
    context.primaryTabID = other.id
    env.followUserCommands()
    XCTAssertEqual(env.shortcuts.shortcuts(for: id), [])
    XCTAssertEqual(UserCommands.whyHidden(id, in: library, workspaceID: home.id, askDewOn: true, host: "example.com"), "on crunchyroll.com")
    XCTAssertEqual(library.siteTweaks(forHost: "www.crunchyroll.com").map(\.id), [t.id], "and the site menu lists it")
  }

  /// A page's shortcut is the first of the site's own: wherever Dew's command on the key runs before the website, it runs
  /// as ever; anywhere else the page's does, whatever the settings, and the page never sees the key. In a field keys are
  /// typed, and a ⌘ one is the field's and the page's first.
  func testAPagesShortcutIsTheFirstOfTheSitesOwn() throws {
    let library = BrowserLibrary()
    let home = WorkspaceSummary(title: "Home")
    let (env, context) = environment(library, workspaces: [home])
    let show = TabSummary(workspaceID: home.id, title: "Show", url: URL(string: "https://www.crunchyroll.com/watch/1"))
    let other = TabSummary(workspaceID: home.id, title: "Other", url: URL(string: "https://example.com/"))
    context.tabs = [show, other]
    context.primaryTabID = show.id
    context.focusedArea = .primary
    // Nothing peeking: in Focus mode that gives Dew its keys back.
    context.chrome.leftPanelShowing = false
    context.chrome.topBarShowing = false
    let t = try library.addTweak(next()).get(), id = UserCommands.id(t.id)
    UserCommands.follow(library, env: env)
    env.setMappingMode(.modern)
    let pipeline = KeyEventPipeline(env: env, translator: FakeKeyTranslator())
    let page = KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary))
    let typing = KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary), editableFocused: true)
    let player = KeyboardFocusSnapshot(window: .main, responder: .webContent(.primary), mediaFocused: true)
    let fullscreen = KeyboardFocusSnapshot(window: .other(htmlFullscreenTabID: show.id), responder: .webContent(.primary))
    var time: TimeInterval = 1000
    /// What a press runs: "page", "dew", or nil when the website gets the key and Dew does nothing after it. `held`: a repeat.
    func press(_ key: Shortcut, _ snapshot: KeyboardFocusSnapshot, held: Bool = false) -> String? {
      let before = context.log.filter { $0 == "press(Next Episode)" }.count
      env.lastExecutedCommandID = nil
      time += 0.05
      let character = key.key.character
      var flags: NSEvent.ModifierFlags = []
      for (held, flag) in [(ShortcutModifiers.shift, NSEvent.ModifierFlags.shift), (.control, .control), (.option, .option), (.command, .command)]
      where key.modifiers.contains(held) { flags.insert(flag) }
      let event = KeyEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: 0, context: nil,
                                            characters: String(character), charactersIgnoringModifiers: String(character), isARepeat: held,
                                            keyCode: USKeyLayout.keyCode(for: character)!)!)
      // A page that passes on a key offers it again: nothing of the page's may run then, but a ⌘ one from a field.
      let first = pipeline.handleKeyDown(event, snapshot: snapshot) == .consume
      if !first {
        XCTAssertNil(env.lastExecutedCommandID, "\(key): the page has it first")
        let after = pipeline.handleUnconsumedKeyDown(event, snapshot: snapshot)
        if held { XCTAssertTrue(after, "\(key): a repeat Dew took the press of") }
      }
      let pressed = context.log.filter { $0 == "press(Next Episode)" }.count - before
      XCTAssertEqual(pressed, first != snapshot.editableFocused && env.lastExecutedCommandID == id ? 1 : 0, "\(key): pressed once, before the page, or after a field")
      return env.lastExecutedCommandID.map { $0 == id ? "page" : "dew" }
    }

    // (key, whether Dew's command has it while single keys are on, and while they're off)
    let keys: [(Shortcut, on: Bool, off: Bool)] = [
      (Shortcut("n"), false, false), (Shortcut("u", .shift), false, false), (Shortcut("n", [.control, .option]), false, false),
      (Shortcut("l"), true, false), (Shortcut("l", .shift), true, false), (Shortcut("y", .option), true, true),
      (Shortcut("u", [.command, .shift]), false, false), (Shortcut("y", [.command, .option]), true, true),
      (Shortcut("p", .command), false, false),  // Print's, which waits for the page
    ]
    // Copying changes nothing here: ⌥L would leave the address field open.
    env.shortcuts.setShortcuts([Shortcut("l"), Shortcut("y", .option), Shortcut("y", [.command, .option])], for: .copyLinkMainPage)
    for (key, on, off) in keys {
      env.shortcuts.setShortcuts([key], for: id)
      for singleKeys in [false, true] {
        for clash in ShortcutModePreference.allCases {
          env.settings.settings.enableSingleKeyShortcuts = singleKeys
          env.settings.settings.shortcutPreference = clash
          let held = (singleKeys ? on : off) && clash != .preferWebsite
          for focus in [false, true] {
            context.chrome.focusMode = focus
            let when = "\(key), single keys \(singleKeys), \(clash), Focus \(focus)"
            let dews = held && !(focus && clash == .preferWebsiteInFocusMode)
            XCTAssertEqual(press(key, page), dews ? "dew" : "page", when)
            XCTAssertEqual(press(key, player), dews && !key.isSingleKey ? "dew" : "page", "a player the person clicked, \(when)")
            XCTAssertEqual(press(key, fullscreen), "page", "the page's full screen, \(when)")
            if key.modifiers.contains(.command) {
              XCTAssertEqual(press(key, typing), dews ? "dew" : "page", "a field and its page passed on it, \(when)")
            } else {
              XCTAssertNotEqual(press(key, typing), "page", "typed in a field, \(when)")
            }
          }
          context.chrome.focusMode = false
          XCTAssertEqual(env.shortcuts.displayShortcut(for: id), held ? nil : key, "hints, \(key), \(singleKeys), \(clash)")
          let reason = env.shortcuts.offReason(key, for: id)
          XCTAssertEqual(reason != nil, held, "Settings, \(key), \(singleKeys), \(clash)")
          XCTAssertEqual(reason?.hasPrefix("Off outside Focus while"), held ? clash == .preferWebsiteInFocusMode : nil)
        }
      }
    }

    // Held, it presses once, and the page sees none of it.
    env.settings.settings.shortcutPreference = .preferWebsite
    env.shortcuts.setShortcuts([Shortcut("n"), Shortcut("u", [.command, .shift])], for: id)
    for (key, snapshot) in [(Shortcut("n"), page), (Shortcut("u", [.command, .shift]), page), (Shortcut("u", [.command, .shift]), typing)] {
      XCTAssertEqual(press(key, snapshot), "page")
      XCTAssertNil(press(key, snapshot, held: true), "\(key) held")
    }

    // A page that keeps a ⌘ one from its field, twice quickly: it's named, with no "Hold fn", which wouldn't run it.
    for _ in 0..<2 {
      time += 0.05
      let key = KeyEvent(keyCode: USKeyLayout.keyCode(for: "u")!, modifiers: [.command, .shift], characters: "u", timestamp: time)
      XCTAssertEqual(pipeline.handleKeyDown(key, snapshot: typing), .passThrough)
      _ = pipeline.handleKeyUp(key, snapshot: typing)
    }
    XCTAssertEqual(context.toasts.last?.title.hasSuffix("is using ⇧⌘U"), true)
    XCTAssertNil(context.toasts.last?.shortcutText)

    // A Dew command given the key turns it off, by name, and it's back once that changes. Neither takes it from the other.
    env.settings.settings.enableSingleKeyShortcuts = true
    env.settings.settings.shortcutPreference = .preferDew
    let n = Shortcut("n")
    env.shortcuts.setShortcuts([n], for: id)
    env.shortcuts.setShortcuts([n], for: .copyLinkMainPage)
    XCTAssertEqual(press(n, page), "dew")
    XCTAssertEqual(env.shortcuts.offReason(n, for: id), "Off while \(env.commandTitle(for: .copyLinkMainPage)!) has the same keys")
    XCTAssertNil(env.shortcuts.offReason(n, for: .copyLinkMainPage))
    XCTAssertEqual(env.shortcuts.conflictingCommandIDs, [], "off, not a clash")
    env.shortcuts.resetToDefault(.copyLinkMainPage)
    XCTAssertEqual(press(n, page), "page")
    XCTAssertNil(env.shortcuts.offReason(n, for: id))
    // No default of Dew's gives way to it, on its site or another.
    env.shortcuts.setShortcuts([Shortcut("b"), n], for: id)
    XCTAssertEqual(env.shortcuts.shortcuts(for: .savePage).contains(Shortcut("b")), true)
    XCTAssertEqual(press(Shortcut("b"), page), "dew")

    // Control as the override key, held: ⌃N is the page's ⌃N, not N, and moves the caret in a field.
    env.settings.settings.overrideModifier = .control
    pipeline.handleFlagsChanged(.control, timestamp: time)
    XCTAssertNil(press(Shortcut("n", .control), typing))
    XCTAssertNil(press(Shortcut("n", .control), page))
    pipeline.handleFlagsChanged([], timestamp: time)
    env.settings.settings.overrideModifier = .function

    // Keys pages need follow Dew's own settings.
    env.settings.settings.enableSingleKeyShortcuts = false
    env.shortcuts.setShortcuts([Shortcut(.downArrow), n], for: id)
    for key in [ShortcutKey.space, .return, .downArrow] {
      XCTAssertNotNil(env.shortcuts.offReason(Shortcut(key), for: id))
      XCTAssertNotNil(env.shortcuts.offReason(Shortcut(key, .shift), for: id))
    }

    context.primaryTabID = other.id
    XCTAssertNil(press(n, page), "another site")
    context.primaryTabID = show.id
    XCTAssertEqual(press(n, page), "page")
    library.setTweak(t.id, on: false)
    XCTAssertNil(press(n, page), "the tweak off")
    library.setTweak(t.id, on: true)
    library.setAllTweaksOff(true)
    XCTAssertNil(press(n, page), "all tweaks off")
  }

  func testACommandThatPressesNamesItsSiteAndItsTarget() {
    XCTAssertEqual(TweakCheck.check(next()).problems, [])
    XCTAssertEqual(TweakCheck.check(next(site: nil)).problems, [.needsSite])
    let bare = TweakRecipe(name: "Any button", kind: .command, scope: TweakWhere(site: "example.com"), steps: [step("press", .object(["role": .string("button")]))])
    XCTAssertFalse(TweakCheck.check(bare).problems.isEmpty, "a role alone could press anything")
  }

  func testWhatATweakDoesInDewsWords() {
    let recipe = TweakRecipe(name: "x", kind: .page, scope: TweakWhere(site: "example.com"), steps: [
      step("hide", .object(["role": .string("region"), "name": .string("Shorts")])), step("zoom", .number(1.25)), step("dark", .object([:])),
    ])
    XCTAssertEqual(TweakWords.lines(recipe) { _ in nil }, ["Hides “Shorts”", "Shows pages at 125%", "Shows pages in dark colors"])
    XCTAssertEqual(TweakWords.lines(next()) { _ in nil }, ["Presses “Next Episode”"])
    let more = TweakRecipe(name: "x", kind: .page, scope: TweakWhere(site: "example.com"), steps: [
      step("hide", .object(["name": .string("Ads"), "selector": .string("#buy")])),
      step("style", .object(["role": .string("region"), "name": .string("News"), "set": .object(["font-size": .string("18px"), "color": .string("red")])])),
    ])
    XCTAssertEqual(TweakWords.lines(more) { _ in nil }, ["Hides one part of the page", "Changes the color (red), font size (18px) of “News”"], "a name that isn't looked for isn't said")
    let opens = ["https://example.com/", "https://example.com/orders/1?tab=2", "http://example.com:8080/#/a"].map { step("open", .object(["url": .string($0)])) }
    XCTAssertEqual(TweakWords.lines(TweakRecipe(name: "x", kind: .command, steps: opens)) { _ in nil }, ["Opens example.com", "Opens example.com/orders/1?tab=2", "Opens http://example.com:8080/#/a"])
    XCTAssertNil(CommandTweakCheck.webURL("https://apple.com@evil.example/"), "it reads as another site")
    let both = PageTweakTarget(role: "button", name: "Next", selector: "#delete"), only = PageTweakTarget(role: "button", name: "Next")
    let drafted = TweakRecipe(name: "x", kind: .command, scope: TweakWhere(site: "example.com"), steps: [CommandTweakStep.press(both).value])
    XCTAssertEqual(drafted.byNameAlone.steps, [CommandTweakStep.press(only).value], "what the card names, and nothing else")
    let waits = RuleTrigger(had: PageCondition(part: both, text: ["a"]), has: PageCondition(part: both, text: ["b"]))
    XCTAssertEqual(TweakRecipe(name: "x", kind: .rule, scope: TweakWhere(site: "example.com"), steps: [RuleTweakStep.when(waits).value, RuleTweakStep.needsYou.value]).byNameAlone.trigger,
                   RuleTrigger(had: PageCondition(part: only, text: ["a"]), has: PageCondition(part: only, text: ["b"])))
    XCTAssertEqual(TweakWords.place(recipe.scope, workspaceTitle: nil), "On example.com, in every workspace")
    XCTAssertEqual(TweakWords.place(TweakWhere(site: "example.com", workspaceID: UUID()), workspaceTitle: "Work"), "On example.com, only in Work")
    let rule = TweakRecipe.githubPullRequestClose(scope: TweakInferredScope(target: .site, whereToApply: TweakWhere(site: "github.com")))!
    XCTAssertEqual(TweakWords.lines(rule) { _ in nil }, ["When a pull request's own label changes from “Open” or “Draft” to “Merged”",
                                                             "Marks the page as done, 5 seconds after you leave it"])
    let work = UUID()
    func says(_ step: RuleTweakStep) -> String? {
      let rule = TweakRecipe(name: "x", kind: .rule, scope: TweakWhere(site: "example.com"), steps: [step.value])
      return TweakWords.lines(rule, workspaceTitle: { $0 == work ? "Work" : nil }) { _ in nil }.first
    }
    XCTAssertEqual(says(.moveAfterLeaving(seconds: 5, to: RulePlace(workspaceID: work, folder: "Done"))), "Moves the page to the “Done” folder in Work, 5 seconds after you leave it")
    XCTAssertEqual(says(.moveAfterLeaving(seconds: 1, to: RulePlace(folder: "Done"))), "Moves the page to the “Done” folder, 1 second after you leave it")
    XCTAssertEqual(says(.moveAfterLeaving(seconds: 5, to: RulePlace(workspaceID: UUID()))), "Moves the page to a workspace that's gone, 5 seconds after you leave it")
    XCTAssertEqual(says(.needsYou), "Shows a card in Dew, or a Mac notification while you're in another app")
    let status = PageTweakTarget(role: "region", name: "Order status"), track = PageTweakTarget(role: "button", name: "Track order")
    let spot = PageTweakTarget(selector: "#state"), page = URL(string: "https://example.com/orders/1")!
    func words(_ part: PageTweakTarget?, _ text: String...) -> PageCondition { PageCondition(part: part, text: text) }
    let rules: [(RuleTrigger, String)] = [
      (RuleTrigger(had: words(status, "Shipped"), has: words(status, "Delivered"), pages: "/orders/*"), "When “Order status” changes from “Shipped” to “Delivered” on pages like /orders/"),
      (RuleTrigger(had: words(status, "Shipped"), has: words(status, "Delivered")), "When “Order status” changes from “Shipped” to “Delivered” on a page"),
      (RuleTrigger(has: words(status, "Closed"), pages: "/*/*/issues/#"), "When “Order status” says “Closed” on pages like /…/…/issues/123"),
      (RuleTrigger(has: words(status, "Sold out")), "When “Order status” says “Sold out” on a page"),
      (RuleTrigger(has: words(spot, "Sold out", "Closed"), only: page), "When one spot says “Sold out” or “Closed” on this page"),
      (RuleTrigger(has: PageCondition(part: track)), "When “Track order” is on a page"),
      (RuleTrigger(had: PageCondition(part: track), has: words(status, "Delivered")), "When a page that has “Track order” now says “Delivered” in “Order status”"),
      (GitHubPullRequests.merged(only: URL(string: "https://github.com/acme/app/pull/42")!), "When this pull request's own label changes from “Open” or “Draft” to “Merged”"),
    ]
    for (trigger, words) in rules { XCTAssertEqual(says(.when(trigger)), words) }
    let changes = RuleTrigger(has: words(status, "Changes requested")), either = RuleTrigger(has: words(status, "Approved", "Closed"))
    XCTAssertEqual(TweakWords.news(changes, site: "github.com"), "“Changes requested” on github.com")
    XCTAssertEqual(TweakWords.news(either, site: "github.com"), "“Approved” or “Closed” on github.com")
    XCTAssertEqual(TweakWords.news(RuleTrigger(has: PageCondition(part: spot)), site: "github.com"), "What you wait for on github.com")
    XCTAssertEqual(TweakWords.reason(changes, page: "Fix the login bug"), "“Fix the login bug” says “Changes requested”")
    XCTAssertEqual(TweakWords.reason(either, page: "Fix the login bug"), "“Fix the login bug” says what you wait for")
    XCTAssertTrue(TweakWords.reason(changes, page: String(repeating: "a", count: 300)).hasSuffix("…” says “Changes requested”"), "a long title never hides why")
  }

  func testTheKeysAPageSeemsToUse() {
    func key(_ character: Character, _ held: ShortcutModifiers = []) -> Shortcut { Shortcut(ShortcutKey(character), held) }
    let said: [(String, Shortcut, Bool)] = [
      ("n", key("n"), true), ("Shift+N Control+K", key("k", .control), true), ("Shift+N", key("n"), false), ("Shift+N", key("n", .shift), true),
      ("Alt+N", key("n", .option), true), ("s,/", key("/"), true), ("g c", key("c"), true), ("Mod+k", key("k", .command), true),
      ("A or 5", key("5"), true), ("next", key("n"), false), ("Hyper+N", key("n"), false), ("", key("n"), false),
    ]
    for (written, key, uses) in said { XCTAssertEqual(PageKeys(said: [written]).sign(of: key), uses ? .said : nil, "\(written) \(key)") }
    let access = PageKeys(access: ["n"])
    XCTAssertEqual(access.sign(of: key("n", [.control, .option])), .said, "an accesskey is ⌃⌥ and the key on a Mac")
    XCTAssertNil(access.sign(of: key("n")))
    let code: [(String, Bool)] = [
      ("e => { if (e.key === 'n') next() }", true), ("e=>{e.code==\"KeyN\"&&next()}", true), ("function(e){if(e.keyCode===78)go()}", true),
      ("e => { if (e.keyCode === 781) go() }", false), ("e => listen(e)", false), ("const name = 'next'", false), ("keys['MonKeyN']", false),
    ]
    for (source, names) in code { XCTAssertEqual(PageKeys(code: [source]).sign(of: key("n")), names ? .named : nil, source) }
    XCTAssertEqual(PageKeys(code: ["switch(e.key){case 'j':case \"K\":case `1`:}", "e.which == 76"]).letters, ["j", "k", "1", "l"])
  }

  /// What a page's own letter shortcuts go with, from what it says and never from its code.
  func testTheKindOfKeysAPageSeemsToUse() {
    let said: [([String], ShortcutModifiers?)] = [
      (["K", "j"], []), (["g i", "g p"], []), (["V or 1", "R or 2"], []), (["Shift+N", "Shift+P", "m"], .shift), (["Alt+N", "Alt+P"], .option),
      (["Shift+N", "Shift+P", "j", "k"], []), (["Shift+N", "Shift+P", "Alt+N", "Alt+P"], nil), (["Control+J", "Control+K"], .control),
      (["Control+J Meta+J", "Control+K Meta+K"], nil), (["Mod+B", "Mod+I", "Meta+K"], nil), (["n"], nil), (["n", "Shift+P", "/", "1", "2"], nil), ([], nil),
    ]
    for (written, kind) in said { XCTAssertEqual(PageKeys(said: written).pattern, kind, "\(written)") }
    XCTAssertNil(PageKeys(access: ["n", "p"]).pattern, "accesskeys")
    XCTAssertNil(PageKeys(said: ["k"], code: ["e => { if (e.key === 'j') next(); if (e.key === 'n') skip() }"]).pattern, "code")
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

    let suite = TestDefaults.name("command-tweak-kept-ids-")
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock { TestDefaults.clear(suite) }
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
