import AppKit
import DewCore
import SwiftUI

/// Entry point the shell uses to host the command system: keyboard pipeline + monitors, modals (incl. Lazy Search),
/// menus. Create one per app with the active window's `CommandContext` (`retarget(to:)` when another browser window
/// becomes active), call `install()`, put `modalLayer` above the active window's content, and forward the engine's
/// unconsumed keys to `handleEngineKeyEvent`.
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
  /// The command modal layer's own hosting view, laid out at once when a key opens the bar: the active window's
  /// (`CommandLayer`, in its frame view), or with `DEW_COMMAND_LAYER_IN_ROOT=1` the one in its root
  /// (`CommandModalLayerHost`).
  var modalHostingView: NSView? {
    AppState.commandLayerInRoot ? modalHostingViewInRoot : (env.context as? AppState)?.commandLayerView
  }
  /// `CommandModalLayerHost`'s hosting view (`DEW_COMMAND_LAYER_IN_ROOT=1`).
  weak var modalHostingViewInRoot: NSView?
  /// The modal backdrop showing now (`ModalBackdropLayer`), which goes at once with the Workspaces sheet as it closes.
  weak var modalBackdrop: ModalBackdropNSView?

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
    (context as? AppState)?.actions.shortcuts = env.shortcuts
    env.allowsBrowserCommands = { [weak env] in
      guard let app = env?.context as? AppState else { return true }
      return !app.requiresSignIn && app.onboarding == nil
    }
    // Labels read the layout through it, and every rebuild asks it for macOS's keys for the shortcuts in use.
    env.shortcuts.translator = translator
    self.pipeline = KeyEventPipeline(env: env, translator: translator)
    self.resolver = KeyboardFocusResolver(context: context)
    self.monitor = KeyboardMonitor(pipeline: pipeline, resolver: resolver, translator: translator)
    self.imageCache = CommandImageCache { [weak env] url in await env?.context.image(for: url) }
    // Lazy Search in private browsing and archived incognito pages show only icons already on this Mac (`LazySearchView`,
    // `ArchivedWorkspacesModalView`).
    imageCache.offlineLoader = { [weak env] url in
      if let app = env?.context as? AppState { return await app.offlineImage(for: url) }
      return await FaviconLoader.shared.cachedImage(for: url)
    }
    // Whatever view shows it (Rename, a modal's list): a private page's icon never goes to the network, not even through
    // the cache's own fallback.
    imageCache.isOfflineOnly = { [weak env] url in (env?.context as? AppState)?.isPrivateIcon(url) ?? false }
    self.suggestionsClient = networkSuggestions ? GoogleSuggestionsClient() : NoSuggestionsClient()
    env.focusSnapshotProvider = { [weak resolver] in
      resolver?.snapshot(for: NSApp.keyWindow) ?? KeyboardFocusSnapshot()
    }
    // Build the Lazy Search model (snapshot of tabs, history, commands) when the bar is presented, not inside the
    // modal layer's body: there, every model property read would become an observation dependency of the view.
    env.modalPresented = { [weak self] modal, modalID in
      // Hidden as the Workspaces sheet closed (`hideModalLayerUntilCommitted`): a modal presented since shows.
      if let view = self?.modalHostingView, view.alphaValue < 1 { view.alphaValue = 1 }
      guard let self, case .lazySearch(let request) = modal else { return }
      self.lazySearchViewsWarm = true
      let model = self.lazySearchModel(modalID: modalID, request: request)
      self.monitor.commandBarPresented()
      if !model.snapshot.tabIndexesMade { self.makeSnapshotIndexesAfterCommit(model, session: modalID) }
    }
    // A key opened the bar: its card is laid out now, so its field takes the keyboard before the next key is read.
    monitor.layOutCommandBar = { [weak self] in self?.modalHostingView?.layoutSubtreeIfNeeded() }
    env.modalDismissing = { [weak self] modal in
      if modal == .workspaceOverview { self?.hideModalLayerUntilCommitted() }
    }
  }

  /// The Workspaces sheet leaves the screen in the frame of the key or click that closes it: the modal layer's view is
  /// hidden and that sent to the screen at once, before the sheet's views are taken down (on a big profile that took
  /// about 100 ms, during which the sheet stayed on screen). The empty layer shows again once the frame without the
  /// sheet is committed (`modalLayerShowsAfterCommit`, as the sheet goes), or with the next modal. The backdrop goes
  /// at once with it: still fading out when the layer shows again, it would bring the dim back for a moment, a flicker
  /// on close. It runs before the modal is cleared
  /// (`modalCenterWillChange`): the commit runs AppKit's layout, and after the clear that layout took the sheet down
  /// inside it, so the hide waited for it (~80 ms, wso-speed profile).
  private func hideModalLayerUntilCommitted() {
    guard let view = modalHostingView else { return }
    hiddenModalLayer = view
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    view.alphaValue = 0
    modalBackdrop?.hideNow()
    CATransaction.commit()
    CATransaction.flush()
  }

  /// The layer `hideModalLayerUntilCommitted` hid: each window has its own (`CommandLayer`), and the sheet can close as
  /// another window becomes active, before its `onDisappear` asks for it back.
  private weak var hiddenModalLayer: NSView?

  /// The hidden modal layer (`hideModalLayerUntilCommitted`) shows again after this pass's Core Animation commit.
  func modalLayerShowsAfterCommit() {
    let hidden = hiddenModalLayer
    hiddenModalLayer = nil
    guard let view = hidden ?? modalHostingView, view.alphaValue < 1 else { return }
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    guard let observer = CFRunLoopObserverCreateWithHandler(nil, activities, false, 2_000_001, { [weak view] _, _ in
      MainActor.assumeIsolated { view?.alphaValue = 1 }
    }) else {
      view.alphaValue = 1
      return
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }

  /// Install the NSEvent monitors. Browser windows (`MainWindow`) get every command; other windows only ⌘W/PiP.
  func install() {
    resolver.isBrowserWindow = { $0 is MainWindow }
    monitor.install()
    prewarmLazySearch(after: 1)
    // ★'s index follows Shelves: rebuilt off the main actor after each change, not by the next ⌘K.
    env.context.shelfLibrary?.onShelvesChange = { [weak self] in
      self?.shelvesRewarm.schedule(after: 0.3) { [weak self] in self?.prewarmShelves() }
    }
    registerE2EDriverIfNeeded()
  }

  /// Another account's data opens in this process: the monitors and the command bar's hooks go (the next data has a
  /// command system of its own).
  func uninstall() {
    monitor.uninstall()
    CommandBarFieldRegistry.fieldTookKeyboard = nil
    CommandBarFieldRegistry.fieldDidEdit = nil
    CommandBarFieldRegistry.isCurrentSession = { _ in true }
    viewWarmUp.cancel()
    historyRewarm.cancel()
    shelvesRewarm.cancel()
    env.context.shelfLibrary?.onShelvesChange = nil
  }

  /// Tokenise / index history off the main actor so the first Lazy Search opens fast (call again after large history
  /// imports).
  func prewarmLazySearch(after delay: TimeInterval = 0) {
    Task { @MainActor [weak self, env] in
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      await LazySearchSnapshot.prewarm(env)
      await LazySearchSnapshot.prewarmShelves(env)
      // Views once, a little later (launch / restore work first).
      self?.viewWarmUp.schedule(after: 3) { [weak self] in self?.warmUpLazySearchViews() }
    }
  }

  /// The opening's snapshot leaves its pages' search indexes for later (`LazySearchSnapshot.buildsTabIndexesLater`): they
  /// are worked out right after the main run loop's first Core Animation commit (2,000,000) with the opening's field in
  /// its window, the one that carries the card, so its first frame doesn't wait for them and a key typed after it
  /// doesn't either. A key typed before (in the same pass) reads them, which works them out then. Another bar, or none,
  /// by then: nothing (they're worked out at a read, if any).
  private func makeSnapshotIndexesAfterCommit(_ model: LazySearchModel, session: UUID) {
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_050) { [weak self, weak model] observer, _ in
      MainActor.assumeIsolated {
        guard let self, let model, self.env.modals.modalID == session, self.env.modals.modal?.isLazySearch == true else {
          CFRunLoopObserverInvalidate(observer)
          return
        }
        guard let field = CommandBarFieldRegistry.field, field.commandBarSession == session, field.window != nil else { return }
        CFRunLoopObserverInvalidate(observer)
        model.makeSnapshotIndexes()
      }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  private let viewWarmUp = DelayedAction()
  /// Set by the first Lazy Search presentation or warm-up.
  private var lazySearchViewsWarm = false

  /// Lays the command bar out once, detached from any window, so the first real presentation doesn't pay AppKit's
  /// first-use costs (view metadata, fonts, symbol images, text field) on top of its own (~15 ms at launch scale).
  /// Skipped once a Lazy Search was presented.
  func warmUpLazySearchViews() {
    guard !lazySearchViewsWarm, env.modals.modal == nil else { return }
    lazySearchViewsWarm = true
    let model = LazySearchModel(env: env, request: LazySearchRequest())
    let host = NSHostingView(rootView: LazySearchView(model: model, isWarmUp: true)
      .environment(\.commandImageCache, imageCache)
      .frame(width: ModalLayout.dimensions(for: .lazySearch(LazySearchRequest())).width ?? 822))
    host.frame = CGRect(x: 0, y: 0, width: 822, height: 600)
    host.layoutSubtreeIfNeeded()
    // Its page indexes too: the first opening starts from their tokens (`LazySearchIndexCache.tabTokenSource`).
    model.makeSnapshotIndexes()
  }

  private let historyRewarm = DelayedAction()
  private let shelvesRewarm = DelayedAction()

  private func prewarmShelves() {
    Task { @MainActor [env] in await LazySearchSnapshot.prewarmShelves(env) }
  }

  /// History changed (visit recorded, reload): re-index it for Lazy Search once browsing settles, off the main actor, so
  /// the next presentation doesn't rebuild the history-derived lists itself.
  func historyDidChange() {
    historyRewarm.schedule(after: 2) { [weak self] in self?.prewarmLazySearch() }
  }

  /// Forward `BrowserHandleDelegate.browser(_:handleKeyEvent:isPreDispatch:)` here.
  func handleEngineKeyEvent(_ event: NSEvent, isPreDispatch: Bool) -> Bool {
    monitor.handleEngineKeyEvent(event, isPreDispatch: isPreDispatch)
  }

  func run(_ id: CommandID) { env.run(id) }

  /// Another browser window became the active one: commands, the keyboard and Lazy Search act on it.
  func retarget(to context: any CommandContext) {
    env.retarget(to: context)
    resolver.context = context
  }

  // MARK: Modals

  /// Put above the window content (below toasts): backdrop + current modal (Lazy Search, alerts, …), in its own hosting
  /// view (`CommandModalLayerHost`). Only with `DEW_COMMAND_LAYER_IN_ROOT=1`: the main window's controller makes the
  /// layer beside the root otherwise (`CommandLayer`).
  func modalLayer(windowSize: CGSize, topBarHeight: CGFloat) -> some View {
    CommandModalLayerHost(system: self, windowSize: windowSize, topBarHeight: topBarHeight)
  }

  /// Right-panel "Shortcuts cheat sheet" (`SideViewKind.cheatSheet`); needs `Palette` in the environment.
  /// - Parameter kept: a kept cheat sheet's choices (`KeptCheatSheet`); nil: a new sheet's own.
  func cheatSheetView(kept: CheatSheetModel? = nil) -> some View {
    CommandCheatSheetView(env: env, kept: kept).environment(\.commandImageCache, imageCache)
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
