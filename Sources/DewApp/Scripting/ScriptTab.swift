import AppKit
import DewCore

/// AppleScript's `tab` (Chrome's `CrTb`): a page, by its id, the one `dew` prints. Its specifier is `tab id "…"` of the
/// application, which stays good while the page moves between workspaces and windows.
@MainActor
@objc(DewScriptTab)
final class ScriptTab: NSObject {
  /// The page's id; nil for one a `make new tab` hasn't opened yet.
  nonisolated(unsafe) private(set) var id: UUID?
  /// `URL` given to `make new tab`, before it opens.
  private(set) var pendingURL: String?

  /// For `make new tab` (NSCreateCommand).
  override init() { super.init() }

  init(id: UUID) { self.id = id }

  /// `make new tab` opened it.
  func opened(as id: UUID) {
    self.id = id
    pendingURL = nil
  }

  nonisolated override var objectSpecifier: NSScriptObjectSpecifier? {
    guard let id else { return nil }
    return DewScripting.specifier(key: "scriptTabs", id: id.uuidString)
  }

  private var page: TabSummary? {
    guard let id, let page = DewScripting.app?.tab(id), !page.isPendingDeletion else { return nil }
    return page
  }

  /// The page, or the command fails with AppleScript's "can't get".
  private func requirePage() throws -> TabSummary {
    guard let page else { throw DewCommands.Failure("that page is closed") }
    return page
  }

  private var browserTab: BrowserTab? { id.flatMap { DewScripting.app?.library.tab(withID: $0) } }

  // MARK: Properties

  @objc var uniqueID: String { id?.uuidString ?? "" }

  /// As the sidebar shows it: a renamed page's name, "New Page" for one with no website yet.
  @objc var title: String {
    guard let page else { return "" }
    return page.isFreshNewPage ? "New Page" : page.overriddenTitle ?? page.title
  }

  /// What a name specifier (`tab "Inbox"`) compares.
  @objc var name: String { title }

  /// The address; empty for a New Page.
  @objc(URL) var url: String {
    get { pendingURL ?? (page?.isFreshNewPage == true ? "" : page?.url?.absoluteString ?? "") }
    set {
      guard let id else { pendingURL = newValue; return }
      // A javascript: address runs in the page: asked about as `dew navigate` asks about one (Chrome gates it with execute).
      if let commands = DewScripting.commands, let url = try? commands.url(from: newValue), DewScripting.isJavaScript(url),
         let command = NSScriptCommand.current() {
        return DewScripting.runAsDew(["navigate", "--tab", id.uuidString, "--", newValue], json: false, for: command) { _ in nil }
      }
      DewScripting.attempt {
        try DewScripting.requireBrowser()
        _ = try requirePage()
        DewScripting.app?.navigate(tabID: id, to: try DewScripting.url(from: newValue))
      }
    }
  }

  @objc var loading: Bool {
    guard case .loading = browserTab?.liveState.loadState else { return false }
    return true
  }

  /// Arc's: "pinned" for a locked page.
  @objc var location: String { page?.isLocked == true ? "pinned" : "unpinned" }

  @objc var isLocked: Bool {
    get { page?.isLocked ?? false }
    set {
      guard let id else { return }
      DewScripting.attempt {
        try DewScripting.requireBrowser()
        _ = try requirePage()
        DewScripting.app?.setTabLocked([id], locked: newValue)
      }
    }
  }

  @objc var isSide: Bool { page?.isInSideView ?? false }
  @objc var isMiniWindow: Bool { page?.isPoppedOut ?? false }

  @objc var isMuted: Bool {
    get { page?.isAudioMuted ?? false }
    set {
      guard let id else { return }
      DewScripting.attempt {
        _ = try requirePage()
        DewScripting.app?.setAudioMuted(id, muted: newValue)
      }
    }
  }

  @objc var isPlayingAudio: Bool { page?.isPlayingAudio ?? false }

  @objc var isLoaded: Bool {
    guard let tab = browserTab, let app = DewScripting.app else { return false }
    return app.runtime.browser(for: tab) != nil && !tab.liveState.isDiscarded
  }

  @objc var workspace: ScriptWorkspace? { page?.workspaceID.map { ScriptWorkspace(id: $0, window: nil) } }

  // MARK: Commands

  /// Runs `body` on the page, or fails the command (a closed page is "can't get").
  private func act(_ command: NSScriptCommand, _ body: (AppState, UUID) throws -> Void) -> Any? {
    guard let id, page != nil, let app = DewScripting.app else {
      DewScripting.fail("that page is closed", number: DewScripting.noSuchObject, command)
      return nil
    }
    DewScripting.attempt(command) { try body(app, id) }
    return nil
  }

  @objc func handlesReloadScriptCommand(_ command: NSScriptCommand) -> Any? {
    act(command) { app, id in app.reload(id, ignoringCache: false) }
  }

  /// Back and forward do nothing with nowhere to go, as in Chrome.
  @objc func handlesGoBackScriptCommand(_ command: NSScriptCommand) -> Any? {
    act(command) { app, id in app.goBack(id) }
  }

  @objc func handlesGoForwardScriptCommand(_ command: NSScriptCommand) -> Any? {
    act(command) { app, id in app.goForward(id) }
  }

  @objc func handlesStopScriptCommand(_ command: NSScriptCommand) -> Any? {
    // As the top bar's ✕: "Stopped loading <host>" is noted, as everywhere else.
    act(command) { app, _ in if let tab = browserTab { app.runtime.stop(tab) } }
  }

  /// As the page's ✕: Undo brings it back.
  @objc func handlesCloseScriptCommand(_ command: NSCloseCommand) -> Any? {
    act(command) { app, id in
      try DewScripting.requireBrowser()
      app.closeTab(id, source: .commandLine, stackUndo: false, userInitiated: true, canUndo: true)
    }
  }

  /// `execute … javascript "…"`: runs it in the page and returns its result as AppleScript values (`AppleScriptValue`;
  /// promises are awaited). It is `dew js --tab <page>` for the sender: behind "Allow agents" and the per-site question,
  /// which names the app that sent it.
  @objc func handlesExecuteJavascriptScriptCommand(_ command: NSScriptCommand) -> Any? {
    guard let id, page != nil else {
      DewScripting.fail("that page is closed", number: DewScripting.noSuchObject, command)
      return nil
    }
    guard let script = command.evaluatedArguments?["javascript"] as? String, !script.isEmpty else {
      DewScripting.fail("give execute the JavaScript to run (execute … javascript \"…\")", command)
      return nil
    }
    DewScripting.runAsDew(["js", "--tab", id.uuidString, "--", script], json: true, for: command) { response in
      AppleScriptValue.descriptor(fromJSON: response.stdout) ?? NSAppleEventDescriptor(string: response.stdout)
    }
    return nil
  }

  /// Goes to the page, as a click on it in the sidebar or `dew go`: its workspace comes forward with it (in the window
  /// that shows it, if one does).
  @objc func handlesSelectScriptCommand(_ command: NSScriptCommand) -> Any? {
    act(command) { app, id in
      try DewScripting.requireBrowser()
      app.goToTab(id)
    }
  }
}
