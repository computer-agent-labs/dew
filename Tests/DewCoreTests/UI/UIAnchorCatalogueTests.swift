import XCTest
@testable import DewCore

/// `UIAnchors.catalogue`: its descriptions, what agents may point at, every setting's place (or where it's changed
/// instead), renames and closest names. That the AppKit app's controls carry these anchors on screen is the E2E's
/// (`ui/anchors`).
@MainActor
final class UIAnchorCatalogueTests: XCTestCase {
  static var repositoryRoot: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  /// Sources, and Private/Sources when the checkout has it (docs/public-repo.md): one app's code, in two trees.
  static let sourceFiles: [(url: URL, text: String)] = {
    let files = ["Sources", "Private/Sources"].flatMap { tree in
      FileManager.default.enumerator(at: repositoryRoot.appendingPathComponent(tree), includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL } ?? []
    }
    return files.filter { $0.pathExtension == "swift" }.compactMap { url in (try? String(contentsOf: url, encoding: .utf8)).map { (url, $0) } }
  }()

  /// Every setting `dew settings` and Dew Agent change can be pointed at where the person changes it.
  func testEverySettingHasItsAnchorOrSaysWhereItsChanged() {
    let keys = Set(DewSettings.all.map(\.key))
    for (key, elsewhere) in UIAnchors.settingsWithoutAnchor {
      XCTAssertFalse(elsewhere.isEmpty, key)
      XCTAssertTrue(keys.contains(key), "settingsWithoutAnchor names \(key), which isn't a setting")
    }
    // Where it is, as Dew Agent tells the person (`whereToChange`): their words, never an anchor id, a key or a tool.
    for setting in DewSettings.all {
      let place = UIAnchors.whereToChange(setting)
      for leak in ["`", "settings.", "dew settings"] {
        XCTAssertFalse(place.contains(leak), "\(setting.key)'s place \"\(place)\" has \"\(leak)\" in it")
      }
    }
  }

  /// A setting's anchor says where the person finds it, by the label they see: every anchored setting has a place. That
  /// each row is in its section is the E2E's (`ui/anchors`).
  func testEverySettingsPlaceIsOnScreen() {
    let keys = Set(DewSettings.all.map(\.key))
    for setting in DewSettings.all where UIAnchors.settingsWithoutAnchor[setting.key] == nil {
      XCTAssertNotNil(UIAnchors.place(for: setting), "\(setting.key) has no place in UIAnchors.settingPlaces")
    }
    for key in UIAnchors.settingPlaces.keys {
      XCTAssertTrue(keys.contains(key), "settingPlaces names \(key), which isn't a setting")
    }
  }

  /// A string literal in the app's code (Sources/DewApp, Sources/DewApp), comments left out: its fixed part and whether
  /// an interpolation follows it (`"tabRow.lock.\(id)"`).
  struct Literal: Hashable {
    let fixed: String
    let varies: Bool
  }

  static let appLiterals: Set<Literal> = {
    let regex = try! NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)""#)
    var out = Set<Literal>()
    for file in sourceFiles where file.url.path.contains("/Sources/DewApp/") {
      for line in file.text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
        let line = String(line)
        for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
          guard let range = Range(match.range(at: 1), in: line) else { continue }
          let literal = String(line[range])
          let fixed = literal.range(of: "\\(").map { String(literal[..<$0.lowerBound]) } ?? literal
          if !fixed.isEmpty { out.insert(Literal(fixed: fixed, varies: fixed != literal)) }
        }
      }
    }
    return out
  }()

  /// A guide can only point at what's there: every shell entry of the catalogue is still written in the app's code, as
  /// the id a view is tagged with (`ViewAnchors.tag` / `anchor`), a pattern's fixed part before its interpolation,
  /// or a resolver's prefix (`UIAnchors.resolvers`); a pattern built from a name has the name written too. An entry whose control was renamed or removed fails here. Settings'
  /// anchors come from their rows' titles (`ViewAnchors.settingAnchor(forRowTitle:)`, `settingPlaces`, above).
  func testEveryShellEntryIsStillInTheAppsCode() {
    XCTAssertGreaterThan(Self.appLiterals.count, 1000, "the app's sources were read")
    let resolvers = UIAnchors.resolvedPrefixes.filter { prefix in
      Self.sourceFiles.contains { $0.text.contains("UIAnchors.resolvers[\"\(prefix)\"] =") }
    }
    for entry in UIAnchors.shellAnchors {
      let written = entry.isPattern
        ? resolvers.contains(entry.prefix) || Self.appLiterals.contains { literal in
            // `"tabRow.lock.\(id)"`, or built from a name (`"tabRow.\(name).\(id)"` with `"lock"` among the names).
            literal.varies && (literal.fixed == entry.prefix || entry.prefix.hasPrefix(literal.fixed)
              && Self.appLiterals.contains(Literal(fixed: String(entry.prefix.dropFirst(literal.fixed.count).dropLast()), varies: false)))
          }
        : Self.appLiterals.contains(Literal(fixed: entry.id, varies: false))
      XCTAssertTrue(written, "\(entry.id) is in UIAnchors.shellAnchors but no view in the app's code is tagged with it")
    }
  }

  /// Every id the app's code tags a view with in every build (`ViewAnchors.anchor(_:"…")`) is described for
  /// guides: an undescribed one is cost with no use (a control only tests click takes `tag`).
  func testEveryAnchorTheAppPlacesIsDescribed() {
    let regex = try! NSRegularExpression(pattern: #"ViewAnchors\.anchor\([^,]+,\s*"((?:[^"\\]|\\.)*)""#)
    var found = 0
    for file in Self.sourceFiles where file.url.path.contains("/Sources/DewApp/") {
      for line in file.text.split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
        let line = String(line)
        for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
          guard let range = Range(match.range(at: 1), in: line) else { continue }
          let literal = String(line[range])
          let fixed = literal.range(of: "\\(").map { String(literal[..<$0.lowerBound]) } ?? literal
          found += 1
          // A pattern built from a name (`"tabRow.\(name).\(id)"`) is described when an entry's fixed part starts with its.
          let described = UIAnchors.catalogue.contains { entry in
            entry.isPattern ? fixed != literal && entry.prefix.hasPrefix(fixed) : fixed == literal && literal == entry.id
          }
          XCTAssertTrue(described, "\(literal) (\(file.url.lastPathComponent)) is anchored in every build with no description in the catalogue (or make it a tag)")
        }
      }
    }
    XCTAssertGreaterThan(found, 8, "the scan finds the app's anchors")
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
    XCTAssertEqual(ButtonLayout.anchorIDs([.builtIn(.downloads), .builtIn(.dewAgent), .command(.pinMainPage), .space(0), .builtIn(.splitScreen)]),
                   ["topbar.dewAgent", "topbar.splitScreen"], "a \"…\" carries its folded built-ins' anchors")
  }

  func testDescribe() {
    XCTAssertNotNil(UIAnchors.describe("topbar.splitScreen"))
    XCTAssertNotNil(UIAnchors.describe("tabRow.lock.6F9619FF-8B86-D011-B42D-00C04FC964FF"))
    XCTAssertNil(UIAnchors.describe("tabRow.lock."), "a pattern needs its varying part")
    XCTAssertNil(UIAnchors.describe("setup.card"), "test-only anchors aren't for guides")
    XCTAssertEqual(UIAnchors.describe("settings.animations"), "Animations, in Settings › Appearance.")
    XCTAssertEqual(UIAnchors.describe("settings.quit-protection"), "Ask before quitting, in Settings › General.")
    XCTAssertEqual(UIAnchors.describe("settings.preview-links"), "Show a link's address on hover, in Settings › Pages & Links.")
    XCTAssertEqual(UIAnchors.describe("settings.notifications"), "Notifications from workspaces, in Settings › Websites.")
    XCTAssertEqual(UIAnchors.describe("settings.pinned-pages-first"),
                   "Keep pinned pages on top, in Settings › Advanced (with Classic sidebar on).")
    XCTAssertEqual(UIAnchors.describe("settings.expert-mode"), "Expert Mode, in the Shortcuts cheat sheet.")
    XCTAssertEqual(UIAnchors.describe("settings.reduce-hints"), "Fewer hints, in Settings › General.")
    XCTAssertNotNil(UIAnchors.describe("settings.ai"))
    for feature in AIFeature.synced { XCTAssertNotNil(UIAnchors.describe("settings.\(feature.settingKey)"), feature.settingKey) }
  }

  /// What agents may point at (`dew point --ui`): never a control only the person answers, nor the switch that lets
  /// agents in.
  func testAgentsNeverPointAtWhatOnlyThePersonAnswers() {
    for entry in UIAnchors.catalogue {
      for prefix in UIAnchors.personOnlyPrefixes {
        XCTAssertFalse(entry.prefix.hasPrefix(prefix), "\(entry.id) is an anchor, but only the person answers \(prefix)…")
      }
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
               "preferences.find.ai-files"] {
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
    XCTAssertEqual(UIAnchors.whereIs("settings.pinned-pages-first").place, "in Settings › Advanced, with Classic sidebar on")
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
      // Settings' search falls back along `revealedBy` to the first row laid out: from the control (or the switch it's
      // nested under, in the same sheet: Translate into under Reword and translate) it reaches the row.
      var chain: [String] = []
      var at = rows.first { $0.anchor == control }?.revealedBy
      while let next = at, !chain.contains(next), chain.count < 4 {
        chain.append(next)
        at = rows.first { $0.anchor == next }?.revealedBy
      }
      XCTAssertTrue(chain.contains(row), "Settings' search marks \(row) for \(control) (\(chain))")
    }
  }
}
