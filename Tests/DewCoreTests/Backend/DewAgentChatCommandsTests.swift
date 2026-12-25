import XCTest
@testable import DewCore

/// "Ask Dew" (`A`) and "Ask Dew (using voice)" (`⌥A`), and the page context-menu hook the
/// chat adds its items through.
@MainActor
final class DewAgentChatCommandsTests: XCTestCase {
  func testAskDewCommandsRunTheirAIActions() {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let rows = env.paletteCommands()

    // Titles and subtitles show in `dew commands`; `dew run <title>` finds commands by title.
    let ask = rows.first { $0.id == .toggleAssistant }
    XCTAssertEqual(ask?.row.title, "Ask Dew")
    XCTAssertEqual(ask?.row.subtitle, "Q&A about the current page")
    let voice = rows.first { $0.id == .toggleRecordingForAssistant }
    XCTAssertEqual(voice?.row.title, "Ask Dew (using voice)")
    XCTAssertEqual(voice?.row.subtitle, "Q&A about the current page")
    XCTAssertEqual(voice?.row.icon, .custom(DewMark.symbol))
    XCTAssertEqual(env.shortcuts.shortcuts(for: .toggleAssistant), [Shortcut("a")])
    XCTAssertEqual(env.shortcuts.shortcuts(for: .toggleRecordingForAssistant), [Shortcut("a", .option)])
    // Dew Explains is a command of its own on ⌥⌘X in both styles, so it can be bound apart from Ask Dew's keys (which
    // only open and close the panel); "explain" finds it in Settings › Shortcuts.
    XCTAssertEqual(rows.first { $0.id == .explainSelection }?.row.title, "Ask Dew to explain selection")
    XCTAssertEqual(env.shortcuts.shortcuts(for: .explainSelection), [Shortcut("x", [.command, .option])])
    XCTAssertEqual(DefaultShortcuts.defaults(for: .classic)[.explainSelection], [Shortcut("x", [.command, .option])])
    XCTAssertTrue(rows.filter { ShortcutSearch.matches("explain", $0) }.map(\.id).contains(.explainSelection))

    env.run(.toggleAssistant)
    env.run(.toggleRecordingForAssistant)
    env.run(.explainSelection)
    XCTAssertEqual(context.log.filter { $0.hasPrefix("ai(") }, ["ai(toggleAssistant)", "ai(toggleVoiceRecording)", "ai(explainSelection)"])
  }

  func testContextMenuProvidersAreMergedInKeyOrderAndRouted() throws {
    let library = BrowserLibrary()
    let workspace = Workspace(title: "W")
    library.addToWorkspaces(workspace)
    let preferences = Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("dew-agent-menu-"))!)
    let actions = BrowserActions(library: library, preferences: preferences)
    let runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions, preferences: preferences, history: nil)
    let tab = try XCTUnwrap(actions.createTab(in: workspace, url: URL(string: "https://example.com")!, switchToTab: true))
    var performed: [String] = []
    runtime.contextMenuProviders["b"] = PageContextMenuProvider(
      items: { _, context in context.selectionText == nil ? [] : [ContextMenuAction(id: "b.1", title: "B")] },
      perform: { id, _, _ in performed.append(id) })
    runtime.contextMenuProviders["a"] = PageContextMenuProvider(
      items: { _, _ in [ContextMenuAction(id: "a.1", title: "A")] },
      perform: { id, _, _ in performed.append(id) })

    let selection = ContextMenuContext(selectionText: "dew")
    let keys: Set<String> = ["a", "b"]   // not the runtime's own (a selection's search)
    XCTAssertEqual(runtime.contextMenuActions(for: tab, context: selection, keys: keys).map(\.id), ["a.1", "", "b.1"], "a separator between providers")
    XCTAssertTrue(runtime.contextMenuActions(for: tab, context: selection, keys: keys)[1].isSeparator)
    XCTAssertEqual(runtime.contextMenuActions(for: tab, context: ContextMenuContext(), keys: keys).map(\.id), ["a.1"])
    runtime.performContextMenuAction("b.1", tab: tab, context: selection)
    runtime.performContextMenuAction("a.1", tab: tab, context: selection)
    runtime.performContextMenuAction("missing", tab: tab, context: selection)
    XCTAssertEqual(performed, ["b.1", "a.1"])
  }
}
