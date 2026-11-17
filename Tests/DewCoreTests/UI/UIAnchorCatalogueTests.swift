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
    // No anchor names a setting that doesn't exist.
    for tag in Self.tags where tag.fixed.hasPrefix("settings.") && !tag.varies {
      XCTAssertTrue(keys.contains(String(tag.fixed.dropFirst("settings.".count))), "\(tag.shown) names no setting")
    }
  }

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
    // Each label is the tagged control's own: written in the same file, at most 40 lines above `.uiAnchor("settings.<key>")`
    // (the row's title comes first, its anchor after the row's content).
    for (key, place) in UIAnchors.settingPlaces.sorted(by: { $0.key < $1.key }) {
      let anchor = #".uiAnchor("settings.\#(key)""#
      let file = Self.sourceFiles.first { $0.text.contains(anchor) }
      guard let file else { XCTFail("nothing is tagged settings.\(key)"); continue }
      let lines = file.text.components(separatedBy: "\n")
      guard let at = lines.firstIndex(where: { $0.contains(anchor) }) else { continue }
      let above = lines[max(0, at - 40)...at]
      XCTAssertTrue(above.contains { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") && $0.contains("\"\(place.label)") },
                    "\(key)'s label \"\(place.label)\" isn't the tagged control's: not in the 40 lines above its anchor in \(file.url.lastPathComponent)")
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
}
