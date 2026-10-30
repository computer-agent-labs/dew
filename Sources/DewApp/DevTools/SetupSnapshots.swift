import AppKit
import DewCore

/// `--ui-scenario=setup` and `setupapps` (each on a fresh profile): every page of the setup in the card, in light and
/// dark, named like the design mocks (`S2-import-light.png` …): the Arc path from the browsers to the welcome card, and
/// Pick your apps after a Chrome import, with `SetupImportFixture` standing in for the browsers. The theme stays Magic;
/// the Mac's appearance changes for each pair.
@MainActor
enum SetupSnapshots {
  private static var fixtures: [SetupImportFixture] = []

  /// A setup on a throwaway state folder, the fixture as its importer, nothing of the Mac touched.
  static func makeSystem(app: AppState) -> OnboardingSystem? {
    guard let commands = app.commandSystem else { return nil }
    let fixture = SetupImportFixture(app: app)
    fixtures.append(fixture)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dew-setup-snapshot-\(UUID().uuidString)")
    let system = OnboardingSystem(commands: commands, importer: fixture, userDataDirectory: directory)
    system.attach(to: app)
    system.allowsDefaultBrowserChange = false
    system.allowsDockChange = false
    system.dock = NoDock()
    system.accountForSnapshots = ("Ada", DateComponents(calendar: .current, year: 2026, month: 10, day: 1).date)
    return system
  }

  /// The Arc path, from the browsers to the welcome card.
  static func run(app: AppState, window: NSWindow) async {
    await withMagic(app) {
      guard let system = makeSystem(app: app) else { return }
      app.onboarding = system
      await until { !system.sources.isEmpty }
      await shot("S2-import", window)
      await system.showWhatComesOver()
      await shot("S2b-import-what", window)
      system.bringItOver()
      await until { system.model.importStage == .done }
      await shot("S2b-import-done", window)
      system.model.advance()
      await shot("S4-look", window)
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
      await until { !system.sources.isEmpty }
      system.chooseSource("chrome")
      await system.showWhatComesOver()
      system.bringItOver()
      await until { system.model.importStage == .done }
      system.model.advance()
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

  private static func until(_ condition: () -> Bool) async {
    for _ in 0..<60 where !condition() { try? await Task.sleep(for: .milliseconds(100)) }
  }

  /// Takes back what the fixtures brought.
  static func undo() {
    for fixture in fixtures { fixture.undo() }
    fixtures = []
  }

  /// A Dock without Dew, that's never changed.
  struct NoDock: SetupDock {
    func contains(_ appURL: URL, bundleID: String?) -> Bool { false }
    func add(_ appURL: URL, bundleID: String?) -> Bool { false }
  }
}
