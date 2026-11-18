import XCTest
@testable import DewCore

/// The command bar reuses the rows that never change (`CommandDefinition.rowIsFixed`); everything else is read on each
/// opening. With the cache on and off the rows are the same, whatever changed in between.
@MainActor
final class PaletteRowCacheTests: XCTestCase {
  private final class FakeExtensions: ExtensionCommandHandling {
    var summaries: [ExtensionSummary] = []
    var found = 0, toAdd = 0
    var activeExtensionSummaries: [ExtensionSummary] { summaries }
    func toggleExtensionPopup(_ extensionID: String) {}
    func importUnpackedExtension() {}
    func modalDidChange(from oldValue: Modal?, to newValue: Modal?) {}
    var defaultPasswordManagerExtensionID: String? { nil }
    var unpackedExtensionsFound: Int { found }
    var unpackedExtensionsToAdd: Int { toAdd }
    func openUnpackedExtensionsPage() {}
  }

  private struct Row: Equatable {
    var id: CommandID
    var row: CommandRow
    var shortcutStrings: [String]
  }

  private func rows(_ env: CommandEnvironment, cached: Bool) -> [Row] {
    env.paletteCachesFixedRows = cached
    defer { env.paletteCachesFixedRows = true }
    return env.paletteCommands().map { Row(id: $0.id, row: $0.row, shortcutStrings: $0.shortcutStrings) }
  }

  private func assertSameRows(_ env: CommandEnvironment, _ step: String, file: StaticString = #filePath, line: UInt = #line) {
    let on = rows(env, cached: true), off = rows(env, cached: false)
    XCTAssertEqual(on.map(\.id), off.map(\.id), "\(step): same rows", file: file, line: line)
    for (a, b) in zip(on, off) where a != b {
      XCTFail("\(step): \(a.id) differs with the cache on (\(a)) and off (\(b))", file: file, line: line)
    }
  }

  func testSameRowsWithTheCacheOnAndOffAcrossChanges() throws {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    assertSameRows(env, "first opening")
    let builds = env.registry.fixedRowBuilds
    let before = rows(env, cached: true)

    context.primaryTabID = context.tabs[1].id
    context.secondaryTabID = context.tabs[0].id
    assertSameRows(env, "page change")

    context.selectedTabIDs = [context.tabs[0].id, context.tabs[1].id]
    assertSameRows(env, "selection")
    XCTAssertNotEqual(rows(env, cached: true).first { $0.id == .doneMainPage }?.row.subtitle,
                      before.first { $0.id == .doneMainPage }?.row.subtitle, "a page row follows the selection")
    context.selectedTabIDs = []

    context.currentWorkspaceID = context.workspaces[1].id
    assertSameRows(env, "workspace")

    context.setBoolPreference(.showLinksOnHover, !context.boolPreference(.showLinksOnHover))
    env.settings.settings.enableSingleKeyShortcuts.toggle()
    assertSameRows(env, "a setting")

    let extensions = FakeExtensions()
    extensions.summaries = [ExtensionSummary(id: "ext", name: "Extension", omniboxKeyword: "ex")]
    extensions.found = 2
    extensions.toAdd = 1
    env.extensions = extensions
    context.activeExtensions = extensions.summaries
    assertSameRows(env, "an extension added")
    XCTAssertTrue(rows(env, cached: true).contains { $0.id == .openUnpackedExtensions }, "the extension row shows up")

    let library = BrowserLibrary()
    context.tweakLibrary = library
    let tweak = try library.addTweak(TweakRecipe(name: "Bullets", emoji: "📝", kind: .command,
                                                 steps: [.object(["open": .string("https://mail.example")])])).get()
    env.followUserCommands()
    assertSameRows(env, "a user command added")
    XCTAssertTrue(rows(env, cached: true).contains { $0.id == UserCommands.id(tweak.id) }, "the user command shows up")

    env.setMappingMode(env.shortcuts.mappingMode == .modern ? .traditional : .modern)
    assertSameRows(env, "shortcut mode change")

    XCTAssertEqual(env.registry.fixedRowBuilds, builds, "no change rebuilt a fixed row")
  }

  /// A registry builds each fixed row once, on its first opening; rows that read the environment and the person's own
  /// commands aren't kept.
  func testFixedRowsAreBuiltOncePerRegistry() {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let registry = CommandRegistry(rows: Commands.newDocs + Commands.pages, shortcutOnly: [])
    let fixed = registry.definitions.filter(\.rowIsFixed)
    XCTAssertGreaterThan(fixed.count, 50, "the quick-create rows are fixed")
    XCTAssertTrue(registry.definitions.contains { $0.row != nil && !$0.rowIsFixed }, "page rows aren't")

    for definition in registry.definitions { _ = registry.row(of: definition, in: env) }
    XCTAssertEqual(registry.fixedRowBuilds, fixed.count)
    context.primaryTabID = context.tabs[1].id
    context.currentWorkspaceID = context.workspaces[1].id
    env.setMappingMode(.traditional)
    for definition in registry.definitions { _ = registry.row(of: definition, in: env) }
    XCTAssertEqual(registry.fixedRowBuilds, fixed.count, "built once")

    for definition in registry.definitions { _ = registry.row(of: definition, in: env, cached: false) }
    XCTAssertEqual(registry.fixedRowBuilds, fixed.count, "the switch off builds nothing into the cache")

    let library = BrowserLibrary()
    context.tweakLibrary = library
    _ = try? library.addTweak(TweakRecipe(name: "Bullets", kind: .command, steps: [.object(["open": .string("https://mail.example")])]))
    for definition in env.userCommands() { _ = registry.row(of: definition, in: env) }
    XCTAssertEqual(registry.fixedRowBuilds, fixed.count, "own commands aren't kept")

    let fresh = CommandRegistry(rows: Commands.newDocs + Commands.pages, shortcutOnly: [])
    for definition in fresh.definitions { _ = fresh.row(of: definition, in: env) }
    XCTAssertEqual(fresh.fixedRowBuilds, fixed.count, "a new registry builds its own")
  }
}
