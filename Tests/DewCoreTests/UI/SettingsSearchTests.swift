import XCTest
@testable import DewCore

/// Settings' search (`SettingsSearch`): what typing finds first, and that every entry can be jumped to.
@MainActor
final class SettingsSearchTests: XCTestCase {
  /// Typed text → the first result's label (nil: nothing). Short words count from the first letter: "the" is on the way
  /// to Theme, which a stop-word list would drop.
  func testTypedTextFindsTheRowFirst() {
    let entries = SettingsSearch.entries()
    let table: [(typed: String, first: String?)] = [
      ("the", "Theme"),
      ("an", "Animations"),
      ("dark", "Theme"),
      // "page" starts AI's Page features and the Pages & Links tab alike: the earlier tab first; "page pre" the row.
      ("page", "Page features"),
      ("page pre", "Page previews"),
      ("animatoins", "Animations"),
      ("Ad", "Address bar"),
      ("Ad b", "Ad blocker"),
      ("traffic lights", "Stoplight island"),
      ("cookies", "Third-party cookies"),
      ("ÄNIMATIONS", "Animations"),
      ("profiles", "Profiles"),
      // The site setting's name, and another name people search for it by.
      ("user agent", "Site settings"),
      ("connect cursor", AgentSwitchText.title),
      ("setup mcp", AgentSwitchText.title),
      ("load page as", "Site settings"),
      ("open new pages", "Open new pages at"),
      ("when switching workspaces", "When switching workspaces"),
      ("closing a page", "When closing a page"),
      ("xyz", nil),
      ("   ", nil),
    ]
    for row in table {
      XCTAssertEqual(SettingsSearch.search(row.typed, in: entries).first?.label, row.first, "typing “\(row.typed)”")
    }
  }

  /// Every typed word must match: "page dark" finds nothing that has only one of them.
  func testEveryWordMustMatch() {
    let found = SettingsSearch.search("unload memory", in: SettingsSearch.entries())
    XCTAssertEqual(found.map(\.label), ["Unload unused pages", "Unload after"])
    XCTAssertTrue(SettingsSearch.search("unload dark", in: SettingsSearch.entries()).isEmpty)
  }

  /// A typo is forgiven only when nothing matches as typed, and only in a word of 5 letters or more.
  func testTyposOnlyWhenNothingElseMatches() {
    let entries = SettingsSearch.entries()
    XCTAssertEqual(SettingsSearch.search("tehme", in: entries).first?.label, "Theme")
    XCTAssertEqual(SettingsSearch.search("cokies", in: entries).first?.label, "Third-party cookies")
    XCTAssertTrue(SettingsSearch.search("tabz", in: entries).isEmpty, "a 4-letter word isn't corrected")
    XCTAssertTrue(SettingsSearch.search("zx", in: entries).isEmpty)
  }

  /// Each anchor once, so a jump can't land on two rows; a tab missing in this build (Tweaks with no tweak) has no entries.
  func testAnchorsAreUniqueAndAbsentTabsAreLeftOut() {
    let entries = SettingsSearch.entries()
    XCTAssertEqual(Set(entries.map(\.anchor)).count, entries.count)
    let withoutPasswords = SettingsSearch.entries { $0 != .passwordManager }
    XCTAssertFalse(withoutPasswords.contains { $0.tab == .passwordManager })
    XCTAssertTrue(entries.contains { $0.label == "Password manager" })
  }

  /// A row that shows only while another is on names that one, and it's an entry too: the jump lands there instead.
  func testHiddenRowsNameTheSwitchThatShowsThem() {
    let entries = SettingsSearch.entries()
    let anchors = Set(entries.map(\.anchor))
    for entry in entries {
      guard let shownBy = entry.revealedBy else { continue }
      XCTAssertTrue(anchors.contains(shownBy), "\(entry.label) is shown by \(shownBy), which isn't searchable")
    }
    XCTAssertEqual(entries.first { $0.label == "Translate into" }?.revealedBy, "settings.\(AIFeature.rewrite.settingKey)")
  }

  /// The results that change a setting right there: the switches whose page row is a plain switch on
  /// the same value, and the two menus whose names the page takes from their own type. Any other entry is a chevron.
  func testOnlyPlainSwitchesAndTwoMenusAreLive() {
    let switches: Set<String> = ["Animations", "Always show the top bar", "Website name in the top bar",
                                 "Tips and shortcut hints",
                                 "Show a link's address on hover", "Peek links from favorites", "Peek links from pinned pages",
                                 "Keep Peek open when switching pages",
                                 "Unload unused pages", "Fade icons of unloaded pages", "Nightly updates",
                                 "Fit pages that are slightly too wide", "Automatic Picture in Picture", "Remember Side Page per workspace", "Close Side Page when navigating", "Allow multiple empty pages", "Page previews", "Suggestions", "Ask before quitting",
                                 "Blur behind Lazy Search", "One shortcut enters and leaves Focus mode", "Fewer hints",
                                 "Label windows in Mission Control", "Stoplight island"]
    let menus: Set<String> = ["Shortcut style", "When shortcuts clash"]
    var liveSwitches = Set<String>(), liveMenus = Set<String>()
    for entry in SettingsSearch.entries() {
      switch SettingsSearch.liveControl(entry) {
      case .toggle: liveSwitches.insert(entry.label)
      case .menu(_, let choices):
        liveMenus.insert(entry.label)
        XCTAssertFalse(choices.isEmpty, entry.label)
      case nil: break
      }
    }
    XCTAssertEqual(liveSwitches, switches)
    XCTAssertEqual(liveMenus, menus)
  }

  /// The gray line under a result.
  func testPath() {
    let entries = SettingsSearch.entries()
    XCTAssertEqual(entries.first { $0.label == "Theme" }?.path, "Appearance › Look")
    XCTAssertEqual(entries.first { $0.label == "Shortcut style" }?.path, "Shortcuts")
    XCTAssertEqual(entries.first { $0.anchor == "preferences.category.Shortcuts" }?.path, "Tab", "not its own name again")
  }

  /// A jump to a row a switch that's off hides lands on that switch, on its own tab, through each hidden one: Keep locked
  /// pages on top (Pages & Links) on Classic sidebar (Advanced); Translate into, with AI off, on AI.
  func testAJumpToAHiddenRowLandsOnTheSwitchThatShowsIt() throws {
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    let entries = SettingsSearch.entries()
    func landing(_ anchor: String) throws -> [String] {
      try SettingsSearch.landing(XCTUnwrap(entries.first { $0.anchor == anchor }), in: entries, env: env).map(\.anchor)
    }
    func set(_ key: String, _ value: String) throws {
      _ = try DewSettings.set(key, to: value, env: env)
      XCTAssertEqual(DewSettings.setting(key)?.get(env), value, key)
    }
    try set("classic-sidebar", "false")
    XCTAssertEqual(try landing("settings.pinned-pages-first"), ["settings.classic-sidebar"])
    try set("classic-sidebar", "true")
    // Both on Advanced now (the row sits under Classic sidebar): the row, then the switch that shows it, on the same page.
    XCTAssertEqual(try landing("settings.pinned-pages-first"), ["settings.pinned-pages-first", "settings.classic-sidebar"],
                   "shown: the row itself, then its switch on the same page")
    try set("ai", "false")
    XCTAssertEqual(try landing("settings.translation-language").last, "settings.ai")
    XCTAssertEqual(try landing("preferences.find.coordinate-agents").last, "settings.ai")
    // All three controls are on the page even before agents have access.
    XCTAssertEqual(SettingsSearch.search("full access", in: entries).first?.anchor, "preferences.find.full-access")
    for value in ["false", "true"] {
      try set("command-line", value)
      for key in ["full-access", "dew-command", "mcp-server"] {
        let anchor = "preferences.find.\(key)"
        XCTAssertEqual(try landing(anchor), key == "full-access" ? [anchor] : [anchor, "settings.command-line"])
      }
    }
  }

  /// Sign-in prompts (FedCM) exists only on an engine with Chromium patch 0055: without it, Settings' search, Lazy
  /// Search and `dew settings` don't offer it, and setting it says why.
  func testSignInPromptsOnlyWithAnEngineThatHasFedCM() throws {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let entry = try XCTUnwrap(SettingsSearch.entries().first { $0.settingKey == "sign-in-prompts" })
    XCTAssertFalse(SettingsSearch.shownNow(entry, env: env), "no FedCM: not in Settings' search")
    XCTAssertThrowsError(try DewSettings.set("sign-in-prompts", to: "false", env: env))
    XCTAssertEqual(DewSettings.unavailableReason("sign-in-prompts", env: env), "this version of Dew doesn't have it yet.")
    context.signInPromptsAvailable = true
    XCTAssertTrue(SettingsSearch.shownNow(entry, env: env))
    XCTAssertEqual(try DewSettings.set("sign-in-prompts", to: "false", env: env), "false")
    XCTAssertNil(DewSettings.unavailableReason("sign-in-prompts", env: env))
  }

  /// Reset buttons and Reset icons show under Buttons only while what each resets differs from Dew's own, and Settings'
  /// search finds each only then.
  func testTheButtonResetsAreFoundOnlyWhileTheyShow() throws {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let entries = SettingsSearch.entries()
    let buttons = try XCTUnwrap(entries.first { $0.anchor == "preferences.find.reset-buttons" })
    let icons = try XCTUnwrap(entries.first { $0.anchor == "preferences.find.reset-icons" })
    XCTAssertEqual([SettingsSearch.shownNow(buttons, env: env), SettingsSearch.shownNow(icons, env: env)], [false, false], "Dew's own")
    context.buttonLayout.set(.renameHint, hidden: true)
    XCTAssertEqual([SettingsSearch.shownNow(buttons, env: env), SettingsSearch.shownNow(icons, env: env)], [true, false],
                   "a page row's part hidden: the buttons differ, the icons don't")
    context.buttonLayout = .standard
    context.buttonLayout.setIcon(.emoji("🚀"), for: .newPage)
    XCTAssertEqual([SettingsSearch.shownNow(buttons, env: env), SettingsSearch.shownNow(icons, env: env)], [false, true],
                   "an icon: only Reset icons")
    XCTAssertEqual(SettingsSearch.search("reset icons", in: entries).first?.anchor, "preferences.find.reset-icons")
  }

  /// Agents can point at Settings' search's rows except the person's own: Account, Passwords, AI, agents' and Hindsight's
  /// rows, on whichever tab the build has them.
  func testOnlyThePersonsOwnSearchRowsArePointable() {
    XCTAssertTrue(UIAnchors.isPointable("preferences.find.default-browser"))
    for own in ["preferences.find.auto-mode", "preferences.find.auto-sign-ins", "preferences.find.coordinate-agents",
                "preferences.find.agent-access", "preferences.find.full-access", "preferences.find.dew-command", "preferences.find.mcp-server",
                "preferences.find.hindsight", "preferences.find.hindsight-keep", "preferences.find.hindsight-export",
                "preferences.find.hindsight-skips",
                "preferences.find.reset-account", "preferences.find.delete-account", "preferences.find.ai-\(AIFeature.allCases.first { !$0.syncs }?.rawValue ?? "")"] {
      XCTAssertFalse(UIAnchors.isPointable(own), own)
    }
  }

  func testOneEdit() {
    XCTAssertTrue(SettingsSearch.withinOneEdit("animations", "animatoins"))
    XCTAssertTrue(SettingsSearch.withinOneEdit("cookies", "cokies"))
    XCTAssertTrue(SettingsSearch.withinOneEdit("cookies", "cookiess"))
    XCTAssertTrue(SettingsSearch.withinOneEdit("cookies", "coakies"))
    XCTAssertFalse(SettingsSearch.withinOneEdit("cookies", "cokeis"))
  }
}

/// Settings' search against the sources: a row added to Settings is searchable or says why not, and
/// every searched label and subtitle is still written there (a renamed row fails here).
@MainActor
final class SettingsSearchSourceTests: XCTestCase {
  static var root: URL { UIAnchorCatalogTests.repositoryRoot }

  /// The row titles written as literals: `Settings.Row(title: "…"` under Sources/DewApp, each with its file.
  static func titles() -> [(title: String, file: String)] {
    let rows = try! NSRegularExpression(pattern: #"Settings\.Row\(title: "((?:[^"\\]|\\.)*)""#)
    let needle = "Settings.Row(title: \""
    var out: [(String, String)] = []
    for (folder, regex) in [("Sources/DewApp", rows), ("Private/Sources/DewApp", rows)] {
      let dir = root.appendingPathComponent(folder)
      let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
      for file in files where file.pathExtension == "swift" {
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              text.range(of: needle, options: .literal) != nil else { continue }
        for line in text.split(separator: "\n") where line.range(of: needle, options: .literal) != nil {
          let trimmed = line.trimmingCharacters(in: .whitespaces)
          guard !trimmed.hasPrefix("//") else { continue }
          let line = String(line)
          for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            for group in 1..<match.numberOfRanges {
              if let range = Range(match.range(at: group), in: line) { out.append((String(line[range]), file.lastPathComponent)) }
            }
          }
        }
      }
    }
    return out
  }

  func testEveryRowIsSearchableOrSaysWhyNot() {
    let labels = Set(SettingsSearch.entries().map(\.label))
    let found = Self.titles()
    XCTAssertGreaterThan(found.count, 50, "the Settings rows' titles were read")
    for (title, file) in found {
      let fixed = title.range(of: "\\(").map { String(title[..<$0.lowerBound]) } ?? title
      let known = labels.contains(title) || SettingsSearch.unsearched.contains(fixed)
        || (fixed != title && labels.contains { $0.hasPrefix(fixed) })
      XCTAssertTrue(known, "“\(title)” (\(file)) isn't in SettingsSearch: add it, or to `unsearched` with why")
    }
  }

  /// Each searched label and subtitle is written in the Settings sources (so the list shows what the screen does).
  func testEverySearchedWordIsOnScreen() {
    let relevantFiles = ["Sources", "Private/Sources"].flatMap { tree in
      FileManager.default.enumerator(at: Self.root.appendingPathComponent(tree), includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL } ?? []
    }.filter { url in
      guard url.pathExtension == "swift" else { return false }
      let path = url.path
      return path.contains("/UI/Preferences/") || path.contains("/DewApp/") || path.contains("/DewAgent/AIControls.swift")
        // Preview in the mini-window first: one title for its two rows (`LinkPreviewMode.settingTitle`).
        || path.hasSuffix("/Model/LinkRule.swift")
        // Classic sidebar: its title falls back to the one written there (`Preferences.classicSidebarTitle`).
        || path.hasSuffix("/Model/Preferences.swift")
        // Let auto mode allow sign-ins: one subtitle for the Settings row and the sign-in card's offer
        // (`DewAgentSignInSettings.switchSubtitle`).
        || path.hasSuffix("/DewAgent/Agent/DewAgentSignInSettings.swift")
    }
    var bytes = Data()
    for url in relevantFiles {
      guard let data = try? Data(contentsOf: url) else { continue }
      bytes.append(data)
      bytes.append(0x0A)
    }
    var fallbackText: String?
    func contains(_ needle: String) -> Bool {
      if bytes.range(of: Data(needle.utf8)) != nil { return true }
      let text = fallbackText ?? {
        let decoded = String(decoding: bytes, as: UTF8.self)
        fallbackText = decoded
        return decoded
      }()
      return text.contains(needle)
    }
    // A build without AI has no AI page, so none of its rows (`PreferencesView`'s `isAvailable`).
    for entry in SettingsSearch.entries(available: { DewExtras.hasPrivateFeatures || $0 != .dewAgent }) where !entry.isTab {
      XCTAssertTrue(contains("\"\(entry.label)"), "\(entry.label) isn't written in the Settings sources")
      if !entry.subtitle.isEmpty {
        XCTAssertTrue(contains(entry.subtitle),
                      "\(entry.label)'s subtitle isn't the row's: “\(entry.subtitle)”")
      }
    }
  }
}
