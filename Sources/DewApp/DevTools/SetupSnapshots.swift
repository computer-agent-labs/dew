import AppKit
import DewCore

/// `--ui-scenario=setup` and `setupapps` (each on a fresh profile): every page of the setup in the card, in light and
/// dark, named like the design mocks (`S2-import-light.png` …): the Arc path from the browsers to the welcome card (Look
/// with Personal's picker too), and
/// Pick your apps after a Chrome import. The import is the app's own (`ImportSystem`), reading `SetupFixtureHome`
/// instead of the Mac's browsers. The theme stays Magic; the Mac's appearance changes for each pair.
@MainActor
enum SetupSnapshots {
  /// The fixture home and what the importer had before (put back by `undo`).
  private static var restore: (() -> Void)?

  /// A setup on a throwaway state folder, the app's importer reading `SetupFixtureHome` (Arc and Chrome, with a scripted
  /// Keychain), nothing of the Mac touched.
  static func makeSystem(app: AppState) -> OnboardingSystem? {
    guard let commands = app.commandSystem, let importer = (NSApp.delegate as? AppDelegate)?.importer else { return nil }
    if restore == nil, let home = try? SetupFixtureHome.make() {
      let locator = importer.locator, keys = importer.keyProvider
      importer.locator = BrowserImportLocator(homeDirectory: home)
      importer.keyProvider = E2EScriptedKeychain(answers: Array(repeating: FixtureChromeHome.safeStoragePassword, count: 8))
      importer.webStore = E2EScriptedWebStore() // its extension "installs" with nothing fetched
      restore = {
        importer.locator = locator
        importer.keyProvider = keys
        importer.webStore = nil
        try? FileManager.default.removeItem(at: home)
      }
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dew-setup-snapshot-\(UUID().uuidString)")
    let system = OnboardingSystem(commands: commands, importer: importer, userDataDirectory: directory)
    system.attach(to: app)
    system.allowsDefaultBrowserChange = false
    system.allowsDockChange = false
    system.dock = NoDock()
    system.accountForSnapshots = ("Ada", DateComponents(calendar: .current, year: 2026, month: 10, day: 1).date)
    system.defaultBrowserForSnapshots = SetupImport.appURL(.arc, in: importer)
    system.refreshDefaultBrowser()
    return system
  }

  /// `browser` picked and counted.
  private static func pick(_ browser: ImportBrowser, in system: OnboardingSystem) async {
    await until { !system.sources.isEmpty }
    system.chooseSource(browser)
    await until { system.importFlow?.scanning == false && system.importFlow?.scan != nil }
  }

  /// The Arc path, from the browsers to the welcome card.
  static func run(app: AppState, window: NSWindow) async {
    await withMagic(app) {
      guard let system = makeSystem(app: app) else { return }
      app.onboarding = system
      await pick(.arc, in: system)
      await shot("S2-import", window)
      await system.showWhatComesOver()
      await shot("S2b-import-what", window)
      system.bringItOver()
      await until(seconds: 30) { system.model.importStage == .done && system.importFlow?.stage != .importing }
      await shot("S2b-import-done", window)
      system.leaveImport()
      await shot("S4-look", window)
      // Personal: the picker in the column (its first colour, then a gradient), then the tiles with Personal picked.
      let oldTheme = system.customTheme
      system.customTheme = .default
      system.editCustomTheme()
      await shot("S4b-look-custom", window)
      system.customTheme = CustomTheme.default.taking(CustomTheme.gradientPresets[4])
      await shot("S4c-look-custom-gradient", window)
      system.closeCustomTheme()
      await shot("S4d-look-custom-picked", window)
      system.customTheme = oldTheme
      system.colorScheme = .magic
      await system.model.next()
      await shot("S4e-app-icon", window)
      await system.model.next()
      await shot("S5-personalize", window)
      await system.model.next()
      await shot("S6-default", window)
      system.model.advance()
      await shot("S7-welcome", window)
    }
  }

  /// Pick your apps after a Chrome import (no favorites to bring), four picked. Its own launch: the import is a
  /// fresh profile's first.
  static func runApps(app: AppState, window: NSWindow) async {
    await withMagic(app) {
      guard let system = makeSystem(app: app) else { return }
      app.onboarding = system
      await pick(.chrome, in: system)
      await system.showWhatComesOver()
      system.bringItOver()
      await until(seconds: 30) { system.model.importStage == .done && system.importFlow?.stage != .importing }
      system.leaveImport()
      for id in ["gmail", "google calendar", "slack", "spotify"] { system.togglePick(id) }
      await shot("S3-apps", window)
    }
  }

  private static func withMagic(_ app: AppState, _ body: () async -> Void) async {
    let oldScheme = app.preferences.colorScheme
    app.colorScheme = .magic
    await body()
    app.colorScheme = oldScheme
  }

  /// The window in light, then in dark (the Mac's appearance; the theme stays Magic).
  private static func shot(_ name: String, _ window: NSWindow) async {
    for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      NSApp.appearance = NSAppearance(named: appearance)
      try? await Task.sleep(for: .milliseconds(1100))
      WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent("\(name)-\(suffix).png"))
    }
    NSApp.appearance = nil
  }

  private static func until(seconds: Int = 6, _ condition: () -> Bool) async {
    for _ in 0..<(seconds * 10) where !condition() { try? await Task.sleep(for: .milliseconds(100)) }
  }

  /// Puts the importer back (a snapshot run's profile is thrown away with what came in).
  static func undo() {
    restore?()
    restore = nil
  }

  /// A Dock without Dew, that's never changed.
  struct NoDock: SetupDock {
    func contains(_ appURL: URL, bundleID: String?) -> Bool { false }
    func add(_ appURL: URL, bundleID: String?) -> Bool { false }
  }
}
