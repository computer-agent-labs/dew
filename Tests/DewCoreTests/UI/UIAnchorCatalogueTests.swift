import XCTest
@testable import DewCore

/// `UIAnchors.catalogue` against the sources: what guides may point at is still tagged with `.uiAnchor`, every
/// `.uiAnchor` is described (anything else is `.e2eFrame`, for tests only), and every setting has its `settings.<key>`
/// anchor (or says where it's changed instead).
@MainActor
final class UIAnchorCatalogueTests: XCTestCase {
  /// One `.uiAnchor("…")` / `.e2eFrame("…")` in `Sources/`: its fixed part, whether more follows it
  /// (`"tabRow.lock.\(id)"`), and whether it's a guide's `.uiAnchor` (on in every build) or a test's `.e2eFrame`.
  struct Tag: Hashable {
    let fixed: String
    let varies: Bool
    var guide = true
    var shown: String { varies ? fixed + "…" : fixed }
  }

  static var repositoryRoot: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  /// Every string-literal anchor in the app's sources, comments left out.
  static let tags: Set<Tag> = {
    let regex = try! NSRegularExpression(pattern: #"\.(uiAnchor|e2eFrame)\("((?:[^"\\]|\\.)*)""#)
    var tags = Set<Tag>()
    let sources = repositoryRoot.appendingPathComponent("Sources")
    let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
    for file in files where file.pathExtension == "swift" {
      guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
      for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
        let line = String(line)
        guard !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") else { continue }
        for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
          guard let kind = Range(match.range(at: 1), in: line), let range = Range(match.range(at: 2), in: line) else { continue }
          let literal = String(line[range])
          let fixed = literal.range(of: "\\(").map { String(literal[..<$0.lowerBound]) } ?? literal
          guard !fixed.isEmpty else { continue }
          tags.insert(Tag(fixed: fixed, varies: fixed != literal, guide: line[kind] == "uiAnchor"))
        }
      }
    }
    return tags
  }()

  /// Sources, and Private/Sources when the checkout has it (docs/public-repo.md): one app's code, in two trees.
  static let sourceFiles: [(url: URL, text: String)] = {
    let files = ["Sources", "Private/Sources"].flatMap { tree in
      FileManager.default.enumerator(at: repositoryRoot.appendingPathComponent(tree), includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL } ?? []
    }
    return files.filter { $0.pathExtension == "swift" }.compactMap { url in (try? String(contentsOf: url, encoding: .utf8)).map { (url, $0) } }
  }()
  static var sourceText: String { sourceFiles.map(\.text).joined(separator: "\n") }

  /// An app source sets `UIAnchors.resolvers["<prefix>"]`.
  static func resolverRegistered(_ prefix: String) -> Bool {
    let needle = "UIAnchors.resolvers[\"\(prefix)\"] ="
    let sources = repositoryRoot.appendingPathComponent("Sources")
    let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
    return files.contains { $0.pathExtension == "swift" && ((try? String(contentsOf: $0, encoding: .utf8))?.contains(needle) ?? false) }
  }

  func testTheSourcesAreRead() {
    XCTAssertGreaterThan(Self.tags.count, 200, "the scan finds the app's anchors")
    XCTAssertTrue(Self.tags.contains(Tag(fixed: "topbar.lazySearch", varies: false)))
    XCTAssertTrue(Self.tags.contains(Tag(fixed: "tabRow.lock.", varies: true)))
    XCTAssertTrue(Self.tags.contains(Tag(fixed: "setup.card", varies: false, guide: false)), "test-only tags are read too")
  }

  /// A guide can only point at what's there, in every build: an entry whose control was renamed or removed, or is
  /// tagged for tests only (`.e2eFrame`), fails here.
  func testEveryEntryIsStillTagged() {
    let featureAnchors = Set(AIFeature.synced.map { "settings.\($0.settingKey)" })
    for entry in UIAnchors.catalogue {
      let tagged = Self.tags.contains { tag in
        tag.guide && (entry.isPattern ? tag.varies && tag.fixed == entry.prefix : !tag.varies && tag.fixed == entry.id)
      } || (featureAnchors.contains(entry.id) && Self.tags.contains(Tag(fixed: "settings.", varies: true)))
        || (entry.isPattern && UIAnchors.resolvedPrefixes.contains(entry.prefix) && Self.resolverRegistered(entry.prefix))
      XCTAssertTrue(tagged, "\(entry.id) is in the catalogue but nothing in Sources/ is tagged .uiAnchor with it")
    }
  }

  /// Every anchor that's on in every build is described for guides: an undescribed one is cost with no use. A control
  /// only tests click takes `.e2eFrame`.
  func testEveryUIAnchorIsDescribed() {
    let catalogued = UIAnchors.catalogue
    for tag in Self.tags.sorted(by: { $0.fixed < $1.fixed }) where tag.guide && tag.fixed.hasPrefix("settings.") {
      if tag.varies {
        // The AI features' switches: only the synced ones are settings (Use your files isn't).
        XCTAssertEqual(tag.fixed, "settings.", "\(tag.shown): only the AI features' row builds a settings. id")
        XCTAssertTrue(Self.sourceText.contains(#".uiAnchor("settings.\(feature.settingKey)", when: feature.syncs)"#),
                      "the AI features' row tags only the synced features")
      } else {
        XCTAssertNotNil(UIAnchors.describe(tag.fixed), "\(tag.shown) is a .uiAnchor with no description in the catalogue")
      }
    }
    for tag in Self.tags.sorted(by: { $0.fixed < $1.fixed }) where tag.guide && !tag.fixed.hasPrefix("settings.") {
      let described = catalogued.contains { entry in
        entry.isPattern ? tag.varies && tag.fixed == entry.prefix : !tag.varies && tag.fixed == entry.id
      }
      XCTAssertTrue(described, "\(tag.shown) is a .uiAnchor with no description in UIAnchors.shellAnchors (or make it .e2eFrame)")
    }
  }

  /// Every setting `dew settings` and Dew Agent change can be pointed at where the person changes it.
  func testEverySettingHasItsAnchorOrSaysWhereItsChanged() {
    let keys = Set(DewSettings.all.map(\.key))
    // The AI features' switches are one row each, tagged `settings.\(feature.settingKey)` in DewAgentPreferencesView.
    let featureKeys = Set(AIFeature.synced.map(\.settingKey))
    let featuresTagged = Self.tags.contains(Tag(fixed: "settings.", varies: true))
    for key in keys.sorted() {
      let tagged = Self.tags.contains(Tag(fixed: "settings.\(key)", varies: false)) || (featureKeys.contains(key) && featuresTagged)
      XCTAssertFalse(Self.tags.contains(Tag(fixed: "settings.\(key)", varies: false, guide: false)), "settings.\(key) is a guide's anchor: .uiAnchor")
      if let elsewhere = UIAnchors.settingsWithoutAnchor[key] {
        XCTAssertFalse(tagged, "\(key) has settings.\(key) now: take it out of settingsWithoutAnchor")
        XCTAssertFalse(elsewhere.isEmpty)
      } else {
        XCTAssertTrue(tagged, "no control is tagged settings.\(key)")
      }
    }
    for key in UIAnchors.settingsWithoutAnchor.keys {
      XCTAssertTrue(keys.contains(key), "settingsWithoutAnchor names \(key), which isn't a setting")
    }
    // Where it is, as Dew Agent tells the person (`whereToChange`): their words, never an anchor id, a key or a tool.
    for setting in DewSettings.all {
      let place = UIAnchors.whereToChange(setting)
      for leak in ["`", "settings.", "dew settings"] {
        XCTAssertFalse(place.contains(leak), "\(setting.key)'s place \"\(place)\" has \"\(leak)\" in it")
      }
    }
    // No anchor names a setting that doesn't exist.
    for tag in Self.tags where tag.fixed.hasPrefix("settings.") && !tag.varies {
      XCTAssertTrue(keys.contains(String(tag.fixed.dropFirst("settings.".count))), "\(tag.shown) names no setting")
    }
  }

  /// The Settings window's switches and pickers that aren't settings `dew settings` and Dew Agent know, and why. A row
  /// Help doesn't know is one Dew Agent guesses at: the mini-window preview had no entry, so Dew Agent named Set waypoints…
  /// and said it couldn't change it (2026-11-25). A row that's a setting is one by its label (`UIAnchors.settingPlaces`).
  static let rowsWithoutSetting: [String: String] = [
    // Rows named in code, not by a literal, by their file: the same name in another file is checked like any row.
    "DewAgentPreferencesView.swift: feature.title": "the AI features' switches: ai-<feature> settings, by UIAnchors.place(for:)",
    "ShortcutsRemappingView.swift: searchFromAnyAppTitle": "Search from anywhere (search-from-any-app), its title naming the keys",
    "LinkRulesSection.swift: LinkPreviewMode.settingTitle": "Preview in the mini-window first (link-preview), on Pages & Links and in Waypoints' footer",
    "SettingsDefaultPicker.swift: title": "SettingsDefaultPicker's own picker: its callers' rows are checked",
    "AdvancedPreferencesView.swift: row.title": "Advanced's agent connections (an app per row): agents' access, the person's",
    // Not settings, on purpose.
    "Nightly updates": "published builds with a nightly feed only: which updates the person gets is theirs",
    "Ad blocker": "an extension picked or installed (SettingsDefaultPicker), the person's",
    "Password manager": "passwords: out of Dew Agent's reach",
    "Auto mode": "what Dew Agent does without asking: the person's",
    "Let auto mode allow sign-ins": "which sign-ins Dew Agent may allow without asking: the person's (sealed, DewAgentSignInSettings)",
    "DewAgentPreferencesView.swift: AISettingsSheets.AutoMode.sitesTitle": "which sites auto mode decides: the person's",
    "Let Dew Agent coordinate my agents": "agents' access: the person's",
    "MCP server for all agents": "agents' access: the person's",
    "Hindsight": "what Hindsight keeps of the pages read: the person's; off deletes what it kept",
    "Keep pages for": "Hindsight: a shorter time deletes kept text at once",
    "Also keep …": "Hindsight's kinds of pages: the person's",
    "Other links open in": "one of the person's workspaces, kept in the site preferences' default row, which CommandEnvironment can't reach; the Links from other apps page says where it is",
    // Not settings yet.
    "Fit pages that are slightly too wide": "added on main after this test; becoming a setting is a follow-up",
  ]

  /// Every switch and picker in Settings (`SettingsToggle`, `SettingsPicker`, `SettingsDefaultPicker` in
  /// `UI/Preferences`) is a setting, by its label, or on `rowsWithoutSetting`.
  func testEverySettingsRowIsASettingOrSaysWhyNot() {
    let regex = try! NSRegularExpression(pattern: #"\bSettings(?:Toggle|Picker|DefaultPicker)\(\s*("(?:[^"\\]|\\.)*"|[A-Za-z_][A-Za-z0-9_.]*)"#)
    let labels = Set(UIAnchors.settingPlaces.values.map(\.label))
    var seen = Set<String>()
    for file in Self.sourceFiles where file.url.path.contains("/UI/Preferences/") {
      for line in file.text.components(separatedBy: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
        for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
          guard let range = Range(match.range(at: 1), in: line) else { continue }
          var title = String(line[range])
          if title.hasPrefix("\"") {
            title = String(title.dropFirst().dropLast())
            if let cut = title.range(of: "\\(") { title = title[..<cut.lowerBound].trimmingCharacters(in: .whitespaces) + " …" }
          } else {
            title = "\(file.url.lastPathComponent): \(title)"
          }
          seen.insert(title)
          XCTAssertTrue(labels.contains(title) || Self.rowsWithoutSetting[title] != nil,
                        "Settings' \"\(title)\" (\(file.url.lastPathComponent)) isn't a setting: add it to DewSettings and UIAnchors.settingPlaces, or to rowsWithoutSetting with why not")
        }
      }
    }
    XCTAssertGreaterThan(seen.count, 30, "the scan finds Settings' rows")
    for title in Self.rowsWithoutSetting.keys {
      XCTAssertTrue(seen.contains(title), "rowsWithoutSetting names \"\(title)\", which no Settings row has now")
      XCTAssertFalse(labels.contains(title), "\(title) is a setting now: take it out of rowsWithoutSetting")
    }
  }

  /// Settings whose row and `settingPlaces` both take the label from one constant (`LinkPreviewMode.settingTitle`, a
  /// row in two places), so it can't drift and isn't written in the anchor's file.
  static let labelsByConstant: Set<String> = ["link-preview"]

  /// A setting's anchor says where the person finds it, by the label they see: every anchored setting has a place, and
  /// each label is written in the sources (a renamed row fails here). That each row is in its section is the E2E's
  /// (`ui/anchors`).
  func testEverySettingsPlaceIsOnScreen() {
    let keys = Set(DewSettings.all.map(\.key))
    for setting in DewSettings.all where UIAnchors.settingsWithoutAnchor[setting.key] == nil {
      XCTAssertNotNil(UIAnchors.place(for: setting), "\(setting.key) has no place in UIAnchors.settingPlaces")
    }
    for key in UIAnchors.settingPlaces.keys {
      XCTAssertTrue(keys.contains(key), "settingPlaces names \(key), which isn't a setting")
    }
    // Each label is the tagged control's own: written, outside a comment, in the file that tags `.uiAnchor("settings.<key>")`.
    for (key, place) in UIAnchors.settingPlaces.sorted(by: { $0.key < $1.key }) where !Self.labelsByConstant.contains(key) {
      let anchor = #".uiAnchor("settings.\#(key)""#
      let file = Self.sourceFiles.first { $0.text.contains(anchor) }
      guard let file else { XCTFail("nothing is tagged settings.\(key)"); continue }
      let lines = file.text.components(separatedBy: "\n")
      XCTAssertTrue(lines.contains { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") && $0.contains("\"\(place.label)") },
                    "\(key)'s label \"\(place.label)\" isn't the tagged control's: not in \(file.url.lastPathComponent), the file with its anchor")
    }
  }

  func testDescriptionsAreOneShortLineEach() {
    var seen = Set<String>()
    for entry in UIAnchors.catalogue {
      XCTAssertTrue(seen.insert(entry.id).inserted, "\(entry.id) is in the catalogue twice")
      XCTAssertFalse(entry.description.isEmpty, entry.id)
      XCTAssertFalse(entry.description.contains("\n"), entry.id)
      XCTAssertLessThanOrEqual(entry.description.count, 140, "\(entry.id)'s description is long for Dew Agent to read")
    }
  }

  /// "Your buttons": a built-in moved out of its own place, or folded into a "…", keeps its guide anchor there (the
  /// button, or the "…" holding it), so a guide that points at Ask Dew finds it in the title pill too.
  func testABuiltInsGuideAnchorFollowsItsButton() {
    XCTAssertEqual(ButtonLayout.BuiltIn.dewAgent.anchorID, "topbar.dewAgent")
    XCTAssertEqual(ButtonLayout.BuiltIn.splitScreen.anchorID, "topbar.splitScreen")
    XCTAssertEqual(ButtonLayout.BuiltIn.lazySearch.anchorID, "topbar.lazySearch")
    XCTAssertNil(ButtonLayout.BuiltIn.downloads.anchorID, "guides don't point at it")
    for b in ButtonLayout.BuiltIn.allCases {
      if let id = b.anchorID { XCTAssertNotNil(UIAnchors.describe(id), "\(b.rawValue): \(id) is described") }
    }
    XCTAssertEqual(ButtonLayout.anchorIDs([.builtIn(.downloads), .builtIn(.dewAgent), .command(.lockMainPage), .space(0), .builtIn(.splitScreen)]),
                   ["topbar.dewAgent", "topbar.splitScreen"], "a \"…\" carries its folded built-ins' anchors")
  }

  func testDescribe() {
    XCTAssertNotNil(UIAnchors.describe("topbar.splitScreen"))
    XCTAssertNotNil(UIAnchors.describe("tabRow.lock.6F9619FF-8B86-D011-B42D-00C04FC964FF"))
    XCTAssertNil(UIAnchors.describe("tabRow.lock."), "a pattern needs its varying part")
    XCTAssertNil(UIAnchors.describe("setup.card"), "test-only anchors aren't for guides")
    XCTAssertEqual(UIAnchors.describe("settings.animations"), "Animations, in Settings › General.")
    XCTAssertEqual(UIAnchors.describe("settings.quit-protection"), "Ask before quitting, in Settings › General.")
    XCTAssertEqual(UIAnchors.describe("settings.preview-links"), "Show a link's address on hover, in Settings › Pages & Links.")
    XCTAssertEqual(UIAnchors.describe("settings.notifications"), "Notifications from workspaces, in Settings › Websites.")
    XCTAssertEqual(UIAnchors.describe("settings.locked-pages-first"),
                   "Keep locked pages on top, in Settings › Pages & Links (with Classic sidebar on).")
    XCTAssertEqual(UIAnchors.describe("settings.expert-mode"), "Expert Mode, in the Shortcuts cheat sheet.")
    XCTAssertNil(UIAnchors.describe("settings.glass-background"), "a setting without a control has no anchor")
    XCTAssertNotNil(UIAnchors.describe("settings.ai"))
    for feature in AIFeature.synced { XCTAssertNotNil(UIAnchors.describe("settings.\(feature.settingKey)"), feature.settingKey) }
  }

  /// What agents may point at (`dew point --ui`): never a control only the person answers, nor the switch that lets
  /// agents in. Each person-only tag is in the sources, so a renamed one breaks here, not quietly.
  func testAgentsNeverPointAtWhatOnlyThePersonAnswers() {
    for entry in UIAnchors.catalogue {
      for prefix in UIAnchors.personOnlyPrefixes {
        XCTAssertFalse(entry.prefix.hasPrefix(prefix), "\(entry.id) is an anchor, but only the person answers \(prefix)…")
      }
    }
    for prefix in UIAnchors.personOnlyPrefixes {
      XCTAssertTrue(Self.tags.contains { $0.fixed.hasPrefix(prefix) || prefix.hasPrefix($0.fixed) && !$0.fixed.isEmpty },
                    "nothing in Sources/ is tagged \(prefix)…: was it renamed?")
    }
    XCTAssertFalse(UIAnchors.isPointable("settings.command-line"), "Allow agents: guides may box it, agents may not")
    XCTAssertNotNil(UIAnchors.describe("settings.command-line"))
    XCTAssertFalse(UIAnchors.isPointable("promptModal.button.Allow"))
    XCTAssertFalse(UIAnchors.isPointable("setup.card"), "test-only anchors aren't for agents either")
    XCTAssertTrue(UIAnchors.isPointable("topbar.splitScreen"))
    XCTAssertTrue(UIAnchors.isPointable("preferences.waypoints"))
    XCTAssertTrue(UIAnchors.isPointable("tabRow.lock.6F9619FF-8B86-D011-B42D-00C04FC964FF"))
    XCTAssertFalse(UIAnchors.closest("settings.command-lin").contains("settings.command-line"), "nor suggested")
  }

  /// Agents never point at what's the person's alone: a setting Help can't put on a card, what Dew Agent's guides keep off
  /// (`Guide.personsOwn`), Clear and Done, and Settings' Account and Passwords rows. A new setting is the person's until
  /// it's added to `helpCardKeys`, so it's unpointable by default.
  @MainActor
  func testPersonOnlyControlsAreNeverPointable() {
    for entry in UIAnchors.settingAnchors {
      let key = String(entry.id.dropFirst("settings.".count))
      XCTAssertEqual(UIAnchors.isPointable(entry.id), DewSettings.helpAccess(key) == .card, "\(entry.id): pointable only if Help may change it")
    }
    for entry in UIAnchors.catalogue where Guide.personsOwn(entry.isPattern ? entry.prefix + "x" : entry.id) != nil {
      XCTAssertFalse(UIAnchors.isPointable(entry.isPattern ? entry.prefix + "x" : entry.id), "\(entry.id): kept off guides, so off agents' points")
    }
    let page = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
    for id in ["settings.ai", "settings.notifications", "settings.third-party-cookies", "settings.command-line", "sidebar.cleanUp",
               "tabRow.done.\(page)", "preferences.category.Account", "preferences.category.Passwords & AutoFill",
               // Settings › AI's rows, the ones whose button opens a sheet and the switch in Auto mode's sheet.
               "preferences.find.auto-mode", "preferences.find.auto-sites", "preferences.find.auto-sign-ins",
               "preferences.find.dew-agent-folders"] {
      XCTAssertNotNil(UIAnchors.describe(id), "\(id) is an anchor")
      XCTAssertFalse(UIAnchors.isPointable(id), id)
    }
    XCTAssertTrue(UIAnchors.isPointable("preferences.category.Shortcuts"))
    XCTAssertTrue(UIAnchors.isPointable("settings.theme"))
    XCTAssertTrue(UIAnchors.isPointable("settings.tidy-instructions"), "How Tidy sorts: Help may change it, so agents may point at its row")
    let listed = Set(UIAnchors.pointableCatalogue.map(\.id))
    XCTAssertFalse(listed.contains("sidebar.cleanUp") || listed.contains("tabRow.done.<page>") || listed.contains("settings.ai"), "not listed either")
    XCTAssertFalse(UIAnchors.closest("settings.a").contains("settings.ai"), "nor offered for a typo")
  }

  func testRenamedAnchorsAndTheClosestNames() {
    for (old, new) in UIAnchors.renamed {
      XCTAssertNil(UIAnchors.describe(old), "\(old) is still an anchor: it can't be renamed too")
      XCTAssertNotNil(UIAnchors.describe(new.hasSuffix(".") ? new + "x" : new), "\(old) was renamed to \(new), which isn't an anchor")
    }
    let table = ["topbar.sideView": "topbar.splitScreen", "tabRow.pin.": "tabRow.lock."]
    XCTAssertEqual(UIAnchors.current("topbar.sideView", renamed: table).id, "topbar.splitScreen")
    XCTAssertEqual(UIAnchors.current("topbar.sideView", renamed: table).was, "topbar.sideView")
    XCTAssertEqual(UIAnchors.current("tabRow.pin.ABC", renamed: table).id, "tabRow.lock.ABC", "a pattern keeps its varying part")
    XCTAssertNil(UIAnchors.current("topbar.dewAgent", renamed: table).was)
    XCTAssertEqual(UIAnchors.closest("topbar.splitscren").first, "topbar.splitScreen")
    XCTAssertEqual(UIAnchors.closest("x").count, 3)
  }

  func testWhereAControlIsWhenItIsntOnScreen() {
    XCTAssertEqual(UIAnchors.whereIs("settings.high-refresh-rate").place, "in Settings › Advanced")
    XCTAssertEqual(UIAnchors.whereIs("settings.high-refresh-rate").shows, "dew settings open advanced")
    XCTAssertEqual(UIAnchors.whereIs("preferences.waypoints").shows, "dew settings open pages")
    XCTAssertEqual(UIAnchors.whereIs("settings.locked-pages-first").place, "in Settings › Pages & Links, with Classic sidebar on")
    XCTAssertEqual(UIAnchors.whereIs("preferences.shortcuts.search").shows, "dew settings open shortcuts")
    XCTAssertNil(UIAnchors.whereIs("settings.expert-mode").shows)
    XCTAssertNil(UIAnchors.whereIs("commandBar.field").shows)
    // Each `dew settings open` it names opens that section.
    for entry in UIAnchors.catalogue {
      guard let shows = UIAnchors.whereIs(entry.id.replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: "")).shows,
            let word = shows.split(separator: " ").dropFirst(3).first else { continue }
      XCTAssertTrue(PreferencesCategory.allCases.contains { $0.name.lowercased().hasPrefix(String(word)) }, "\(entry.id): \(shows)")
    }
  }

  /// A control in a sheet over Settings stands on the page row that opens the sheet (`openedFrom`): the row Settings'
  /// search marks for it, which guides can point at too.
  func testAControlInASettingsSheetStandsOnTheRowThatOpensIt() {
    XCTAssertEqual(UIAnchors.openedFrom["preferences.find.auto-sign-ins"], "preferences.find.auto-mode", "the sign-ins switch, Auto mode's row")
    XCTAssertEqual(UIAnchors.openedFrom["preferences.find.auto-sites"], "preferences.find.auto-mode", "the sites switch, Auto mode's row")
    let rows = SettingsSearch.entries()
    for (control, row) in UIAnchors.openedFrom {
      XCTAssertNotNil(UIAnchors.describe(control), "\(control) is an anchor")
      XCTAssertNotNil(UIAnchors.describe(row), "\(row) is an anchor")
      XCTAssertNil(UIAnchors.openedFrom[row], "\(row) is on the page, not in a sheet")
      XCTAssertEqual(rows.first { $0.anchor == control }?.revealedBy, row, "Settings' search marks \(row) for \(control)")
    }
  }
}
