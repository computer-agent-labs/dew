import XCTest
@testable import DewCore

/// What an outside agent's `dew settings set` would change while Full access is off, as the person's card shows it
/// (`DewSettings.agentChange`): checked as setting it checks, shown whole, and nothing set by checking.
@MainActor
final class AgentSettingChangeTests: XCTestCase {
  private func environment() -> (CommandEnvironment, PreviewCommandContext) {
    let context = PreviewCommandContext()
    return (CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence()), context)
  }

  func testTheCardSaysWhereItIsAndBothValues() throws {
    let (env, context) = environment()
    env.sitePreferences = SitePreferencesHost(store: LibrarySitePreferenceStore(library: BrowserLibrary()), engine: MockBrowserEngine(loadDuration: .zero))
    let theme = try DewSettings.agentChange("theme", item: nil, to: "DARK", env: env)
    XCTAssertEqual([theme.place, theme.oldWord, theme.newWord], ["Appearance › Theme", "Magic", "Dark"])
    XCTAssertEqual(theme.change.to, "dark", "what's set is the checked value")
    XCTAssertFalse(theme.isAlreadySo)

    // Where a search goes is shown as the address itself: its site's name alone could hide the rest.
    let search = try DewSettings.agentChange("site-search", item: " HN ", to: "hn.algolia.com/?q=%s", env: env)
    XCTAssertEqual([search.place, search.oldWord, search.newWord], ["Site Search › hn", "nothing", "https://hn.algolia.com/?q=%s"])
    let engine = try DewSettings.agentChange("search-engine", item: nil, to: "https://search.example/?q=", env: env)
    XCTAssertEqual(engine.newWord, "https://search.example/?q=%s")

    let zoom = try DewSettings.agentChange("site-zoom", item: "https://www.nytimes.com/section", to: "120", env: env)
    XCTAssertTrue(zoom.place.hasPrefix("nytimes.com › "), zoom.place)
    XCTAssertEqual([zoom.oldWord, zoom.newWord], ["100% (default)", "120%"])

    // Checking sets nothing.
    XCTAssertEqual(context.colorScheme, .magic)
    XCTAssertEqual(env.settings.settings.siteSearchShortcuts, [:])
    XCTAssertEqual(try DewSettings.item("site-zoom", "nytimes.com", env: env), "")
  }

  func testAValueItHasAlreadyIsNothingToAsk() throws {
    let (env, _) = environment()
    XCTAssertTrue(try DewSettings.agentChange("theme", item: nil, to: "magic", env: env).isAlreadySo)
    try DewSettings.setItem("site-search", "hn", to: "hn.algolia.com/?q=%s", env: env)
    XCTAssertTrue(try DewSettings.agentChange("site-search", item: "HN", to: "https://hn.algolia.com/?q=%s", env: env).isAlreadySo)
  }

  /// The person's yes is for the change they saw: worked out again after it, one that isn't the same is another change.
  func testAChangeMadeMeanwhileMakesItAnother() throws {
    let (env, context) = environment()
    let asked = try DewSettings.agentChange("theme", item: nil, to: "dark", env: env)
    XCTAssertEqual(try DewSettings.agentChange("theme", item: nil, to: "dark", env: env), asked)
    context.colorScheme = .light
    XCTAssertNotEqual(try DewSettings.agentChange("theme", item: nil, to: "dark", env: env), asked)
  }

  /// What the person has now is shown without what can't be seen in it, and compared as it is.
  func testAnOddOldValueIsShownCleanedAndStillAsksAbout() throws {
    let (env, context) = environment()
    let odd = "/Users/preview/txt\u{202E}exe\u{3164}\nSaved 👩‍💻"
    context.downloadsFolder = URL(fileURLWithPath: odd, isDirectory: true)
    let asked = try DewSettings.agentChange("downloads-folder", item: nil, to: "ask", env: env)
    XCTAssertTrue(asked.oldWord.hasSuffix("/txtexe Saved 👩‍💻"), asked.oldWord.debugDescription)
    XCTAssertEqual(asked.change.from, odd)
    context.downloadsFolder = URL(fileURLWithPath: "/Users/preview/txtexe Saved 👩‍💻", isDirectory: true)
    XCTAssertNotEqual(try DewSettings.agentChange("downloads-folder", item: nil, to: "ask", env: env), asked)
  }

  func testWhatNoCardAsksAbout() throws {
    let (env, context) = environment()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-change-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    func made(_ name: String) throws -> String {
      let made = folder.appendingPathComponent(name)
      try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
      return made.path
    }
    context.favoriteRows = 2
    let rows: [(String, key: String, item: String?, value: String)] = [
      ("no such setting", "nope", nil, "on"),
      ("the switch that lets agents in", "command-line", nil, "on"),
      ("Full access itself", "full-access", nil, "on"),
      ("the same, in capitals", "FULL-ACCESS", nil, "on"),
      ("a value it doesn't take", "theme", nil, "purple"),
      ("a list's item it doesn't take", "site-search", "hn", "https://hn.algolia.com/"),
      ("a favorite row skipped", "favorite-rows", nil, "4"),
      ("a warning only the person turns off", "ask-before-keep-loaded", nil, "off"),
      ("a folder that isn't there", "downloads-folder", nil, folder.appendingPathComponent("gone").path),
      ("a folder macOS runs files from", "downloads-folder", nil, try made("LaunchAgents")),
      ("a name with its direction turned round", "downloads-folder", nil, try made("txt\u{202E}exe")),
      ("a name with an invisible letter", "downloads-folder", nil, try made("Downloads\u{3164}")),
      ("a name on two lines", "downloads-folder", nil, try made("Downloads\nChange")),
      ("an address in another alphabet's letters", "search-engine", nil, "https://g\u{043E}\u{043E}gle.com/search?q=%s"),
      ("an address too long to read", "search-engine", nil, "https://search.example/?q=%s&x=" + String(repeating: "a", count: 300)),
    ]
    for (name, key, item, value) in rows {
      XCTAssertThrowsError(try DewSettings.agentChange(key, item: item, to: value, env: env), name) { error in
        XCTAssertTrue(error is DewSettingError, "\(name): \(error)")
      }
    }
    // The folder's own spelling is what the card shows and what's set.
    let downloads = try DewSettings.agentChange("downloads-folder", item: nil, to: try made("Saved 📁"), env: env)
    XCTAssertTrue(downloads.newWord.hasSuffix("/Saved 📁"), downloads.newWord)
    XCTAssertEqual(downloads.change.to, downloads.newWord)
    XCTAssertNoThrow(try DewSettings.agentChange("favorite-rows", item: nil, to: "3", env: env))
  }

  /// Every setting only the person sees is refused, whatever the value: what it deletes for good, a password's or an
  /// agent's own rules.
  func testSettingsOnlyThePersonSeesNeverGetACard() {
    let (env, _) = environment()
    let theirs = DewSettings.all.filter { $0.cardOnly != nil }
    XCTAssertTrue(theirs.contains { $0.key == "full-access" } && theirs.contains { $0.key == "hindsight" })
    for setting in theirs {
      for value in ["on", "off"] {
        XCTAssertThrowsError(try DewSettings.agentChange(setting.key, item: setting.list == nil ? nil : "example.com", to: value, env: env), setting.key)
      }
    }
  }
}
