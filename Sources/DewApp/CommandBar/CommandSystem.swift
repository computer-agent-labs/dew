import AppKit
import DewCore
import SwiftUI

/// Entry point the shell uses to host the command system: keyboard pipeline + monitors, modals (incl. Lazy Search),
/// menus. Create one per app with the app's `CommandContext`, call `install(mainWindow:)`, put `modalLayer` above the
/// window content, and forward the engine's unconsumed keys to `handleEngineKeyEvent`.
@MainActor
final class CommandSystem {
  let env: CommandEnvironment
  let pipeline: KeyEventPipeline
  let resolver: KeyboardFocusResolver
  let monitor: KeyboardMonitor
  let imageCache: CommandImageCache
  var suggestionsClient: any SearchSuggestionsFetching
  /// Set by `ExtensionsSystem` (extension popups / install prompt in the modal layer).
  weak var extensions: ExtensionsSystem?
  /// Set by `ImportSystem` (the "Migrate browser" / "Import …" modal).
  weak var importer: ImportSystem?
  /// Set by `PasswordsSystem` (credentials / save-password / import-passwords modals, Preferences › Passwords).
  weak var passwords: PasswordsSystem?
  /// Site preferences (Preferences › Websites › Settings, website settings list, page settings popover). Set by the app:
  /// `SitePreferencesHost(store: LibrarySitePreferenceStore(library:onChange:), engine: engine)`.
  var sitePreferences: SitePreferencesHost?

  /// - Parameters:
  ///   - userDataDirectory: settings persist to `<dir>/commands.json` (isolated per `--user-data-dir`).
  ///   - networkSuggestions: fetch Google suggestions (disabled for tests/snapshots).
  init(context: any CommandContext, userDataDirectory: URL, networkSuggestions: Bool = true) {
    let translator = SystemKeyTranslator()
    let env = CommandEnvironment(context: context,
                                 settingsPersistence: JSONFileSettingsPersistence(url: userDataDirectory.appendingPathComponent("commands.json")),
                                 keyboardLayoutID: translator.currentLayoutID)
    if let custom = try? Data(contentsOf: userDataDirectory.appendingPathComponent("KeyboardMappings/custom.json")) {
      env.shortcuts.customLayoutTables = KeyboardLayouts.parseCustom(custom)
      env.shortcuts.rebuild()
    }
    self.env = env
    self.pipeline = KeyEventPipeline(env: env, translator: translator)
    self.resolver = KeyboardFocusResolver(context: context)
    self.monitor = KeyboardMonitor(pipeline: pipeline, resolver: resolver, translator: translator)
    self.imageCache = CommandImageCache { [weak context] url in await context?.image(for: url) }
    self.suggestionsClient = networkSuggestions ? GoogleSuggestionsClient() : NoSuggestionsClient()
    env.focusSnapshotProvider = { [weak resolver] in
      resolver?.snapshot(for: NSApp.keyWindow) ?? KeyboardFocusSnapshot()
    }
  }

  /// Install the NSEvent monitors. `mainWindow` identifies the Dew window (other windows get only ⌘W/PiP).
  func install(mainWindow: NSWindow?) {
    resolver.mainWindow = mainWindow
    monitor.install()
    prewarmLazySearch(after: 1)
    registerE2EDriverIfNeeded()
    if CmdPerfTrace.enabled {
      nonisolated(unsafe) var start = 0.0
      let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, activity in
        if activity == .afterWaiting { start = CmdPerfTrace.now } else if start > 0 {
          let d = CmdPerfTrace.now - start
          if d > 3 { CmdPerfTrace.log(String(format: "runloop busy %.1fms", d)) }
        }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
  }

  /// Tokenise history off the main actor so the first Lazy Search opens fast (call again after large history imports).
  func prewarmLazySearch(after delay: TimeInterval = 0) {
    Task { @MainActor [env] in
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      await env.lazySearchCache.prewarm(env.context.historyEntries())
    }
  }

  /// Forward `BrowserHandleDelegate.browser(_:handleKeyEvent:isPreDispatch:)` here.
  func handleEngineKeyEvent(_ event: NSEvent, isPreDispatch: Bool) -> Bool {
    monitor.handleEngineKeyEvent(event, isPreDispatch: isPreDispatch)
  }

  func run(_ id: CommandID) { env.run(id) }

  // MARK: Modals

  /// Put above the window content (below toasts): backdrop + current modal (Lazy Search, alerts, …).
  func modalLayer(windowSize: CGSize, topBarHeight: CGFloat) -> some View {
    CommandModalLayer(system: self, windowSize: windowSize, topBarHeight: topBarHeight)
  }

  /// Right-panel "Shortcuts cheat sheet" (`SideViewKind.cheatSheet`); needs `Palette` in the environment.
  func cheatSheetView() -> some View {
    CommandCheatSheetView(env: env).environment(\.commandImageCache, imageCache)
  }

  private var lazySearchSession: (modalID: UUID, model: LazySearchModel)?

  /// The Lazy Search model of the presented command bar, if any.
  var currentLazySearchModel: LazySearchModel? {
    guard let session = lazySearchSession, session.modalID == env.modals.modalID, env.modals.modal?.isLazySearch == true else { return nil }
    return session.model
  }

  /// The Lazy Search model of the current presentation (one per `modalID`, so each presentation starts fresh).
  func lazySearchModel(modalID: UUID, request: LazySearchRequest) -> LazySearchModel {
    if let session = lazySearchSession, session.modalID == modalID { return session.model }
    let model = LazySearchModel(env: env, request: request, suggestionsClient: suggestionsClient)
    lazySearchSession = (modalID, model)
    return model
  }
}
