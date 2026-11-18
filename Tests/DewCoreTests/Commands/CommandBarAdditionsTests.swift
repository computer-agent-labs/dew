import XCTest
@testable import DewCore

/// Commands in the bar: Settings pages opened directly (Site Search, Shortcuts), What's New, the walkthrough found as
/// "getting started", and two more things to create (FigJam, Replit).
@MainActor
final class CommandBarAdditionsTests: XCTestCase {
  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
  }

  /// The commands the Command Line (⌘K) lists for what's typed.
  private func commandLine(_ typed: String) -> [CommandID] {
    found(typed, LazySearchRequest(filter: .command))
  }

  /// The commands the bar itself offers for what's typed, among pages and searches.
  private func bar(_ typed: String) -> [CommandID] {
    found(typed, LazySearchRequest())
  }

  private func found(_ typed: String, _ request: LazySearchRequest) -> [CommandID] {
    env.modals.present(.lazySearch(request))
    let model = LazySearchModel(env: env, request: request, suggestionsClient: NoSuggestionsClient())
    model.searchText = typed
    defer { env.modals.dismiss() }
    return model.flatOptions.compactMap { if case .command(let id) = $0.action { return id } else { return nil } }
  }

  private func run(_ id: CommandID) {
    env.modals.dismiss()
    env.run(id)
  }

  // MARK: Settings pages

  func testSiteSearchSettingsOpensItsPage() {
    XCTAssertNotNil(CommandRegistry.standard[.showSiteSearchSettings])
    XCTAssertEqual(env.row(.showSiteSearchSettings)?.title, "Site Search settings", "shown in `dew commands`; `dew run` finds it by this title")
    XCTAssertEqual(env.row(.showSiteSearchSettings)?.category, .settingsPrivacy)
    for typed in ["site search", "site search settings", "keyword", "keywords", "shortcuts"] {
      XCTAssertTrue(commandLine(typed).contains(.showSiteSearchSettings), "⌘K: \(typed)")
      XCTAssertTrue(bar(typed).contains(.showSiteSearchSettings), "the bar: \(typed)")
    }
    XCTAssertEqual(bar("site search").first, .showSiteSearchSettings, "named so, it leads the commands")
    run(.showSiteSearchSettings)
    XCTAssertEqual(env.modals.modal, .accountPreferences(.siteSearch))
  }

  func testShortcutsSettingsOpensTheShortcutsTab() throws {
    XCTAssertNotNil(CommandRegistry.standard[.showShortcutsSettings])
    XCTAssertEqual(env.row(.showShortcutsSettings)?.title, "Shortcuts settings")
    for typed in ["shortcuts", "shortcuts settings", "keyboard", "remap", "hotkeys"] {
      XCTAssertTrue(commandLine(typed).contains(.showShortcutsSettings), "⌘K: \(typed)")
      XCTAssertTrue(bar(typed).contains(.showShortcutsSettings), "the bar: \(typed)")
    }
    run(.showShortcutsSettings)
    XCTAssertEqual(env.modals.modal, .accountPreferences(.shortcuts))
    // The commands it's named like stay ahead of it: the cheat sheet for "shortcuts", Dew Settings for "settings".
    XCTAssertGreaterThan(try score(.toggleCheatSheet, "shortcuts"), try score(.showShortcutsSettings, "shortcuts"))
    XCTAssertGreaterThan(try score(.accountPreferences, "settings"), try score(.showShortcutsSettings, "settings"))
    XCTAssertGreaterThan(try score(.showShortcutsSettings, "settings"), 0)
  }

  /// How the bar ranks a command for what's typed.
  private func score(_ id: CommandID, _ typed: String) throws -> Int {
    let row = try XCTUnwrap(env.row(id), id.rawValue)
    return LazySearchScoring.commandScore(title: row.title, titleTokens: SearchTokens(row.title.lowercased()),
                                          keywordTokens: SearchTokens(row.searchText), query: typed, disabled: row.disabled,
                                          priority: row.priority?.rawValue ?? 0)
  }

  /// Opening a Settings page changes nothing, so an agent may run these, as it may Dew Settings.
  func testTheNewCommandsAreNotThePersonsOnly() {
    for id: CommandID in [.showSiteSearchSettings, .showShortcutsSettings, .showWhatsNew] {
      XCTAssertEqual(DewAgentPolicy.isPersonOnly(id), DewAgentPolicy.isPersonOnly(.accountPreferences), id.rawValue)
    }
  }

  // MARK: Help

  func testWhatsNewShowsOnlyInABuildWithNotes() {
    XCTAssertNotNil(CommandRegistry.standard[.showWhatsNew])
    XCTAssertNil(env.row(.showWhatsNew), "a build without notes has no What's New, as its app menu has none")
    XCTAssertFalse(commandLine("whats new").contains(.showWhatsNew))

    context.hasWhatsNew = true
    XCTAssertEqual(env.row(.showWhatsNew)?.title, "What's New")
    XCTAssertEqual(env.row(.showWhatsNew)?.category, .help)
    for typed in ["whats new", "what", "release notes", "changelog", "updates"] {
      XCTAssertTrue(commandLine(typed).contains(.showWhatsNew), "⌘K: \(typed)")
    }
    for typed in ["what's new", "whats new", "release notes"] {
      XCTAssertTrue(bar(typed).contains(.showWhatsNew), "the bar: \(typed)")
    }
    run(.showWhatsNew)
    XCTAssertEqual(context.log.last, "showWhatsNew")
  }

  func testTheWalkthroughIsFoundAsGettingStarted() {
    for typed in ["getting started", "getting", "tutorial", "tour", "walkthrough"] {
      XCTAssertTrue(commandLine(typed).contains(.restartWalkthrough), "⌘K: \(typed)")
      XCTAssertTrue(bar(typed).contains(.restartWalkthrough), "the bar: \(typed)")
    }
    XCTAssertEqual(env.row(.restartWalkthrough)?.title, "Restart walkthrough")
    run(.restartWalkthrough)
    XCTAssertEqual(context.log.last, "startWalkthrough")
  }

  // MARK: Create

  func testFigJamAndReplitAreQuickActions() {
    XCTAssertEqual(QuickCreateCommand.figJam.commandTitle, "New FigJam board")
    XCTAssertEqual(QuickCreateCommand.figJam.url.absoluteString, "https://figjam.new")
    XCTAssertEqual(QuickCreateCommand.figJam.category, .designTools, "with Figma and Canva")
    XCTAssertEqual(QuickCreateCommand.replit.commandTitle, "New Repl")
    XCTAssertEqual(QuickCreateCommand.replit.url.absoluteString, "https://replit.com/new")
    XCTAssertEqual(QuickCreateCommand.replit.category, .developerTools, "with Git repo and CodePen")
    XCTAssertEqual(Set(QuickCreateCommand.allCases.map(\.commandTitle)).count, QuickCreateCommand.allCases.count, "no two share a title")

    for command in [QuickCreateCommand.figJam, .replit] {
      for inSide in [false, true] {
        let id = CommandID.quickCreate(command, inSide: inSide)
        XCTAssertNotNil(CommandRegistry.standard[id], id.rawValue)
        let row = env.row(id)
        XCTAssertEqual(row?.title, command.commandTitle)
        XCTAssertEqual(row?.category, .webAppActions)
        XCTAssertEqual(row?.icon, command.icon)
        XCTAssertEqual(row?.shiftOption, inSide)
        XCTAssertEqual(row?.subtitle, inSide ? "in a Side Page" : nil)
      }
    }
  }

  func testFigJamAndReplitAreFoundAndOpen() {
    let figJam = CommandID.quickCreate(.figJam, inSide: false), replit = CommandID.quickCreate(.replit, inSide: false)
    for typed in ["figjam", "new figjam", "whiteboard", "figma"] {
      XCTAssertTrue(commandLine(typed).contains(figJam), "⌘K: \(typed)")
      XCTAssertTrue(bar(typed).contains(figJam), "the bar: \(typed)")
      XCTAssertTrue(found(typed, LazySearchRequest(filter: .newDocs)).contains(figJam), "New: \(typed)")
    }
    for typed in ["repl", "replit", "new repl"] {
      XCTAssertTrue(commandLine(typed).contains(replit), "⌘K: \(typed)")
      XCTAssertTrue(bar(typed).contains(replit), "the bar: \(typed)")
      XCTAssertTrue(found(typed, LazySearchRequest(filter: .newDocs)).contains(replit), "New: \(typed)")
    }
    // An entry without words of its own keeps the keywords it had.
    XCTAssertEqual(env.row(.quickCreate(.figma, inSide: false))?.keywords, "new create document designTools")
    XCTAssertEqual(env.row(.quickCreate(.replit, inSide: false))?.keywords, "new create document developerTools replit code")

    run(figJam)
    XCTAssertEqual(context.log.last { $0.hasPrefix("createTab") }, "createTab(https://figjam.new,side:false,last:false)")
    run(.quickCreate(.replit, inSide: true))
    XCTAssertEqual(context.log.last { $0.hasPrefix("createTab") }, "createTab(https://replit.com/new,side:true,last:false)")
  }
}
