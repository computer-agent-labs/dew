#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// What the setup suites share: what a setup run changes put back afterwards, a recording Dock, a setup on a throwaway
// state folder and the wait for its card. Used by the setup flow (SetupFlowTests) and Set up with Dew (DewSetupDewAgentTests),
// in a file of its own so the latter builds in the app, where the setup flow suite waits.
extension DewAccountSuites {
  /// Everything a setup run changes, put back afterwards.
  @MainActor
  struct SetupRestore {
    let app: AppState
    let colorScheme: ColorSchemeSetting
    let search: SearchEngine
    let mode: ShortcutMappingMode
    let singleKeys: Bool
    /// The whole keyboard settings, `untouched` included: setup's start on Classic clears it.
    let commands: CommandSettings?
    let aiEnabled: Bool?
    let autoSync: AutoSyncOptions?
    let workspace: Workspace?
    let favorites: Set<UUID>
    let workspaces: [Workspace]
    let historyURLs: Set<String>

    init(app: AppState) {
      self.app = app
      let settings = app.commandSystem?.env.settings.settings
      colorScheme = app.preferences.colorScheme
      search = settings?.preferredSearchEngine ?? .google
      mode = settings?.shortcutMappingMode ?? .modern
      singleKeys = settings?.enableSingleKeyShortcuts ?? true
      commands = settings
      aiEnabled = app.backend?.ai.enabled
      autoSync = app.backend?.sync?.autoSync
      workspace = app.currentWorkspace
      favorites = Set(app.library.allFavorites.map(\.id))
      workspaces = app.library.workspaces
      historyURLs = Set(app.historyIndex.entries.map(\.url.absoluteString))
    }

    func restore() async {
      app.colorScheme = colorScheme
      if let env = app.commandSystem?.env {
        env.settings.settings.preferredSearchEngine = search
        env.setMappingMode(mode)
        env.settings.settings.enableSingleKeyShortcuts = singleKeys
        if let commands { env.settings.restore(commands) }
      }
      if let aiEnabled { app.backend?.ai.enabled = aiEnabled }
      // The Sync step's choice, applied on its Continue.
      if let autoSync, let sync = app.backend?.sync, sync.autoSync != autoSync { sync.setAutoSync(autoSync, showNotification: false) }
      for tab in app.library.allFavorites where !favorites.contains(tab.id) { app.library.removeFavorite(tab) }
      // An import into a library of one empty Home takes the Home away: it comes back where it was.
      for (index, kept) in workspaces.enumerated() where !app.library.workspaces.contains(where: { $0 === kept }) {
        app.library.insertIntoWorkspaces(kept, at: min(index, app.library.workspaces.count))
      }
      if let workspace, app.library.workspaces.contains(where: { $0 === workspace }) {
        app.actions.goToWorkspace(workspace, userInitiated: false)
      }
      // What the imports brought: their workspaces and their history.
      for added in app.library.workspaces where !workspaces.contains(where: { $0 === added }) {
        app.actions.deleteWorkspace(added, undoable: false, userInitiated: false)
      }
      let history = app.historyIndex.entries.map(\.url).filter { !historyURLs.contains($0.absoluteString) }
      if !history.isEmpty {
        _ = try? await app.history.remove(urls: history)
        await app.historyIndex.reload(from: app.history)
      }
    }
  }

  /// A Dock that records what setup asks of it.
  @MainActor
  final class RecordingDock: SetupDock {
    var added: [URL] = []
    /// False: Dew runs from somewhere the Dock doesn't keep (its disk image, Downloads).
    var canAddApps = true
    func canAdd(_ appURL: URL) -> Bool { canAddApps }
    func contains(_ appURL: URL, bundleID: String?) -> Bool { added.contains(appURL) }
    func add(_ appURL: URL, bundleID: String?) -> Bool {
      added.append(appURL)
      return true
    }
  }

  /// A setup on a throwaway state folder, in `app`'s window, its import reading `SetupFixtureHome` with `keychain`
  /// answering the Keychain; the importer is put back on cleanup.
  @MainActor
  static func makeSetup(_ app: AppState, dock: RecordingDock, keychain: E2EScriptedKeychain, _ ctx: E2EContext,
                        directory existing: URL? = nil, extraPages: Int = 0, extraVisits: Int = 0,
                        uBlockOriginLite enabled: Bool? = nil) throws -> OnboardingSystem {
    guard let commands = app.commandSystem, let importer = (NSApp.delegate as? AppDelegate)?.importer else {
      throw E2ESkip(description: "no command system or importer")
    }
    let home = try SetupFixtureHome.make(extraPages: extraPages, extraVisits: extraVisits)
    if let enabled { try SetupFixtureHome.addUBlockOriginLite(to: home, enabled: enabled) }
    let locator = importer.locator, keys = importer.keyProvider
    importer.locator = BrowserImportLocator(homeDirectory: home)
    importer.keyProvider = keychain
    // Its extension installs for pretend (no store, nothing installed).
    importer.webStore = E2EScriptedWebStore()
    let directory = existing ?? FileManager.default.temporaryDirectory.appendingPathComponent("dew-setup-e2e-\(UUID().uuidString)")
    // The fixture's login, once imported, would stay saved, and a later import keeps what's saved: it would count none.
    let passwordStore = app.passwords?.controller.store
    let loginsBefore = Set(((try? passwordStore?.credentials()) ?? []).map(\.id))
    ctx.onCleanup {
      for login in (try? passwordStore?.credentials()) ?? [] where !loginsBefore.contains(login.id) {
        try? passwordStore?.delete(host: login.host, username: login.username)
      }
      importer.locator = locator
      importer.keyProvider = keys
      importer.webStore = nil
      for ext in importer.inlineFlow?.extensions ?? [] { commands.extensions?.model.cancelExpectedInstall(ext.id) }
      // Nothing lands from the pretend store: Dew's own ad blocker doesn't wait on it in later tests.
      commands.extensions?.model.importedAdBlockerDidNotLand()
      importer.inlineFlow = nil
      try? FileManager.default.removeItem(at: home)
      try? FileManager.default.removeItem(at: directory)
    }
    let setup = OnboardingSystem(commands: commands, importer: importer, userDataDirectory: directory)
    setup.attach(to: app)
    setup.allowsDefaultBrowserChange = false
    setup.startsWalkthroughOnCompletion = false
    setup.dock = dock
    return setup
  }

  /// The window became the 940 × 560 card and the setup is laid out at its size.
  @MainActor
  static func waitForSetupCard(_ w: NSWindow, _ app: AppState, _ ctx: E2EContext) async throws {
    let controller = try ctx.unwrap(app.services.windows.controller(of: app), "window controller")
    try await ctx.waitUntil("the window is the 940 × 560 card, laid out", timeout: 5) {
      controller.showsSignInCard && w.contentView?.bounds.size == Metrics.signInWindowSize
        && E2EViewFrames.frame("setup.card", in: w)?.size == Metrics.signInWindowSize
    }
  }
}
