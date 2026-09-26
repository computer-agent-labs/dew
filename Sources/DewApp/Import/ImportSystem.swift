import AppKit
import Observation
import DewCore
import SwiftUI

/// "Import from other browsers":
/// the browser grid, the "Import from {Browser}" step with its profile / data-type options, folder authorization for
/// Safari, the Keychain prompt for Chromium cookies, the spinner, the result toast / "Oops…" alert and the offer to add
/// the same extensions from the Chrome Web Store.
///
/// Wiring: create once after `CommandSystem` (and `ExtensionsSystem`), e.g.
/// ```
/// let importer = ImportSystem(commands: commandSystem, library: app.library, database: app.database, engine: engine)
/// importer.onImportApplied = { _ in Task { await app.historyIndex.load(from: app.historyStore); app.refreshDisplayedTabs(immediately: true) } }
/// importer.importLegacySigmaOS = { LegacyImportFlow.run(app: app) }
/// ```
/// and call `presentImport()` from a menu item ("Import from Browser…"). The command bar's "Migrate browser" /
/// "Import bookmarks|cookies|history|extensions|pages" commands present the same flow through `.syncBrowserView`.
@MainActor
@Observable
final class ImportSystem {
  @ObservationIgnored let commands: CommandSystem
  @ObservationIgnored let library: BrowserLibrary
  @ObservationIgnored let database: AppDatabase
  @ObservationIgnored weak var engine: (any BrowserEngine)?
  @ObservationIgnored var locator = BrowserImportLocator()
  /// Keychain by default; the snapshot driver / tests swap it.
  @ObservationIgnored var keyProvider: any SafeStorageKeyProvider = KeychainSafeStorageKeyProvider()
  /// Resolve browser app icons through Launch Services (off for snapshots: symbols only).
  @ObservationIgnored var usesAppIcons = true

  // MARK: App hooks

  /// Called after an import changed the library / history / tags: reload the history index, refresh the sidebar.
  @ObservationIgnored var onImportApplied: (BrowserImportSummary) -> Void = { _ in }
  /// "SigmaOS" tile in the browser grid (hidden when nil).
  @ObservationIgnored var importLegacySigmaOS: (() -> Void)?

  /// The flow shown by the current `.syncBrowserView` presentation (views observe the flow itself).
  @ObservationIgnored private(set) var flow: ImportFlow?
  @ObservationIgnored private var flowModalID: UUID?
  /// Carried into the next presentation (spinner → extension offer).
  @ObservationIgnored private var carriedFlow: ImportFlow?

  var env: CommandEnvironment { commands.env }
  var context: any CommandContext { commands.env.context }

  init(commands: CommandSystem, library: BrowserLibrary, database: AppDatabase, engine: (any BrowserEngine)?) {
    self.commands = commands
    self.library = library
    self.database = database
    self.engine = engine
    commands.importer = self
    Task { @MainActor [weak self] in self?.loadAppIcons() }
  }

  // MARK: Entry points

  /// Opens the import modal (all data types, or `types` only; a single type starts as soon as a browser is picked).
  func presentImport(types: [ImportDataType]? = nil, browser: ImportBrowser? = nil) {
    loadAppIcons()
    let flow = ImportFlow(presetTypes: types)
    if let browser { select(browser, in: flow) }
    carriedFlow = flow
    env.modals.present(.syncBrowserView(importTypes: types?.map(\.migrationType)), keyboardShortcut: false)
  }

  /// The flow for a `.syncBrowserView` presentation (a fresh one per modal id, like Lazy Search).
  func flow(modalID: UUID, importTypes: [MigrationImportType]?) -> ImportFlow {
    if let flow, flowModalID == modalID { return flow }
    let next = carriedFlow ?? ImportFlow(presetTypes: importTypes.map { $0.compactMap(ImportDataType.init) })
    carriedFlow = nil
    flow = next
    flowModalID = modalID
    return next
  }

  // MARK: Browsers

  /// Browsers offered for the flow (a single-type import only lists browsers supporting it —
  /// no Safari / Firefox for extensions, no Arc for bookmarks).
  func browsers(for flow: ImportFlow) -> [ImportBrowser] {
    guard let preset = flow.presetTypes else { return ImportBrowser.allCases }
    return ImportBrowser.allCases.filter { browser in preset.allSatisfy(browser.supportedTypes.contains) }
  }

  /// Installed browsers' app URLs (icons are put in the image cache once, outside view updates).
  @ObservationIgnored private var appURLs: [ImportBrowser: URL] = [:]

  /// Resolves the installed browsers' app icons (Launch Services) into the command image cache.
  func loadAppIcons() {
    guard usesAppIcons else { return }
    for browser in ImportBrowser.allCases where appURLs[browser] == nil {
      guard let appURL = browser.bundleIdentifiers.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first
      else { continue }
      let image = NSWorkspace.shared.icon(forFile: appURL.path)
      image.size = NSSize(width: 64, height: 64)
      commands.imageCache.store(image, for: appURL)
      appURLs[browser] = appURL
    }
  }

  func icon(for browser: ImportBrowser) -> IconSpec {
    guard usesAppIcons, let appURL = appURLs[browser] else { return .symbol(browser.iconFallback) }
    return .image(appURL, fallback: browser.iconFallback)
  }

  /// Key colour of the browser's icon, for the "Import from" button.
  func accent(for browser: ImportBrowser) -> Color? {
    guard case .image(let url, _) = icon(for: browser) else { return nil }
    return commands.imageCache.accentColor(for: url)
  }

  func hasData(_ browser: ImportBrowser) -> Bool { locator.hasData(for: browser) }

  func select(_ browser: ImportBrowser, in flow: ImportFlow) {
    flow.browser = browser
    flow.profiles = locator.profiles(for: browser)
    flow.profile = flow.profiles.first
    flow.selectedTypes = Set(flow.presetTypes ?? flow.initialTypes ?? browser.supportedTypes).intersection(browser.supportedTypes)
    flow.errorMessage = nil
    flow.needsFullDiskAccess = false
    flow.stage = .confirm
    if flow.singleImport { startImport(flow) }
  }

  func chooseOtherBrowser(_ flow: ImportFlow) {
    flow.browser = nil
    flow.profiles = []
    flow.profile = nil
    flow.stage = .chooseBrowser
  }

  func dismiss() {
    env.modals.dismiss()
    flow = nil
    flowModalID = nil
  }

  func importLegacy() {
    dismiss()
    importLegacySigmaOS?()
  }

  // MARK: Import

  /// Old `importAction` → `Migration.sync`: authorize Safari folders if needed, show the spinner, read off the main
  /// actor (the Keychain prompt for Chromium cookies appears here), apply, then report.
  func startImport(_ flow: ImportFlow) {
    guard let browser = flow.browser, !flow.selectedTypes.isEmpty, flow.stage != .importing else { return }
    flow.stage = .importing
    flow.errorMessage = nil
    flow.needsFullDiskAccess = false
    let types = flow.selectedTypes
    let profile = flow.profile
    // Started from the modal: closing it (Esc / click-out) before the import begins cancels it.
    let modalID: UUID? = if case .syncBrowserView = env.modals.modal { env.modals.modalID } else { nil }
    Task { @MainActor [weak self] in
      guard let self else { return }
      try? await Task.sleep(nanoseconds: 500_000_000) // old: let the "Import started…" state show
      guard flow.stage == .importing else { return } // "Reset import"
      if let modalID, self.env.modals.modalID != modalID {
        flow.stage = .confirm
        return
      }
      if browser == .safari, !(await self.authorizeSafari(types: types)) {
        flow.stage = .confirm
        return
      }
      if !flow.inline { self.env.modals.present(.spinner(.migration)) }
      let importer = BrowserImporter(locator: self.locator, keyProvider: self.keyProvider)
      let payload = await Task.detached(priority: .userInitiated) {
        importer.read(browser: browser, profile: profile, types: types)
      }.value
      await self.finish(payload, flow: flow)
    }
  }

  func resetImport(_ flow: ImportFlow) {
    flow.stage = .confirm
  }

  private func finish(_ payload: BrowserImportPayload, flow: ImportFlow) async {
    guard !payload.succeeded.isEmpty else {
      fail(payload, flow: flow)
      return
    }
    let summary: BrowserImportSummary
    do {
      let engine = self.engine
      summary = try await BrowserImportApplier(library: library, database: database).apply(payload) { cookies in
        await engine?.setCookies(cookies, profile: .shared) ?? 0
      }
    } catch {
      fail(payload, flow: flow)
      return
    }
    onImportApplied(summary)
    if !payload.history.isEmpty || payload.bookmarks != nil { commands.prewarmLazySearch() }

    let installed = Set((commands.extensions?.model.installed ?? []).map(\.id))
    let offered = summary.extensions.filter { !installed.contains($0.id) }
    if !offered.isEmpty {
      flow.summary = summary
      flow.extensions = offered
      flow.stage = .extensions
      if !flow.inline {
        carriedFlow = flow
        env.modals.present(.syncBrowserView(importTypes: flow.presetTypes?.map(\.migrationType)), keyboardShortcut: false)
      }
      return
    }
    close(flow)
    context.showToast(ToastRequest(id: "browserImport.done", title: "Migration successful", subtitle: resultSubtitle(summary),
                                   icon: "checkmark.circle.fill", importance: .critical, sentiment: .positive))
  }

  func resultSubtitle(_ summary: BrowserImportSummary) -> String? {
    var parts: [String] = []
    if !summary.detailText.isEmpty { parts.append(summary.detailText) }
    let failed = summary.failures.filter { $0.value != .unsupported }
    if !failed.isEmpty {
      let names = ImportDataType.allCases.filter { failed[$0] != nil }.map(\.title).joined(separator: ", ")
      let reason = failed.values.contains(.keychainDenied) ? " (Keychain access was denied)" : ""
      parts.append("Couldn't import: \(names)\(reason)")
    }
    return parts.isEmpty ? nil : parts.joined(separator: "\n")
  }

  /// Ends a flow: closes the modal, or hands back to the hosting page.
  private func close(_ flow: ImportFlow) {
    if flow.inline {
      flow.stage = .finished
      flow.onFinished?()
    } else {
      dismiss()
    }
  }

  private func fail(_ payload: BrowserImportPayload, flow: ImportFlow) {
    guard flow.inline else {
      presentFailure(payload)
      return
    }
    flow.stage = .confirm
    flow.needsFullDiskAccess = payload.failures.values.contains { if case .permissionDenied = $0 { return true } else { return false } }
    flow.errorMessage = flow.needsFullDiskAccess
      ? "macOS protects \(payload.browser.displayName)'s data: allow Dew in Full Disk Access, then try again."
      : "Looks like something went wrong with the import. Feel free to try again!"
  }

  func openFullDiskAccessSettings() {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
  }

  /// Old "Oops…" alert (with a Full Disk Access hint when macOS blocked the read).
  func presentFailure(_ payload: BrowserImportPayload) {
    flow = nil
    flowModalID = nil
    let denied = payload.failures.values.contains { if case .permissionDenied = $0 { return true } else { return false } }
    if denied {
      presentFullDiskAccessHelp(browser: payload.browser)
      return
    }
    let fish = ["🐠", "🐡", "🐟"].randomElement() ?? "🐠"
    env.modals.present(.sensitiveOperation(SensitiveOperation(
      title: "Oops…",
      message: "Looks like something went wrong with the import.\n\nFeel free to try again, or let us know if something feels fishy! \(fish)",
      icon: .symbol("👀"),
      buttons: [
        ModalButton(title: "Got it", style: .mainAction) {},
      ])))
  }

  func presentFullDiskAccessHelp(browser: ImportBrowser) {
    env.modals.present(.sensitiveOperation(SensitiveOperation(
      title: "Allow Dew to read \(browser.displayName)'s data",
      message: "macOS protects \(browser.displayName)'s history, bookmarks and tabs.\n\nAuthorize the folder when asked, or turn on Dew in System Settings › Privacy & Security › Full Disk Access, then try again.",
      icon: .symbol("lock.shield.fill"),
      buttons: [
        ModalButton(title: "Open System Settings", style: .mainAction) { [weak self] in self?.openFullDiskAccessSettings() },
        ModalButton(title: "Cancel", style: .cancelAction) {},
      ])))
  }

  // MARK: Safari folder access

  /// Safari's data is privacy-protected: when a file can't be read, ask the user to authorize its folder with the old
  /// open panel ("Choose the directory to import from"). Returns false when the user cancels.
  private func authorizeSafari(types: Set<ImportDataType>) async -> Bool {
    let importer = BrowserImporter(locator: locator, keyProvider: keyProvider)
    var folders: [URL] = []
    for file in importer.safariLocations(for: types) where ImportFileAccess.needsAuthorization(file) {
      let folder = file.deletingLastPathComponent()
      if !folders.contains(folder) { folders.append(folder) }
    }
    for folder in folders {
      guard await ImportFolderAuthorization.request(folder) else { return false }
    }
    return true
  }

  // MARK: Extensions

  static func webStoreURL(_ id: String) -> URL { URL(string: "https://chromewebstore.google.com/detail/\(id)")! }

  func isInstalled(_ id: String) -> Bool { commands.extensions?.model.info(id) != nil }

  /// Opens the extension's Web Store page ("Add to Chrome" there shows Dew's install prompt). Imported extensions
  /// install disabled (old behaviour); a password manager / ad blocker replaces a built-in default, like the old import.
  func requestInstall(_ extensionID: String, in flow: ImportFlow, switchToTab: Bool = true) {
    flow.requestedExtensionIDs.insert(extensionID)
    guard let extensions = commands.extensions else {
      context.createTab(url: Self.webStoreURL(extensionID), options: TabOpenOptions(switchToTab: switchToTab))
      return
    }
    if ExtensionDefaults.isPasswordManager(extensionID), extensions.currentPasswordManager == ExtensionDefaults.builtIn {
      extensions.setDefaultPasswordManager(extensionID)
    } else if ExtensionDefaults.isAdBlocker(extensionID), extensions.currentAdBlocker == ExtensionDefaults.builtIn {
      extensions.setDefaultAdBlocker(extensionID)
    } else {
      extensions.model.expectInstall(extensionID, scope: .disabled)
      context.createTab(url: Self.webStoreURL(extensionID), options: TabOpenOptions(switchToTab: switchToTab))
    }
  }

  func requestAllInstalls(_ flow: ImportFlow) {
    let pending = flow.extensions.filter { !isInstalled($0.id) && !flow.requestedExtensionIDs.contains($0.id) }
    for (index, item) in pending.enumerated() { requestInstall(item.id, in: flow, switchToTab: index == 0) }
    finishExtensions(flow, opened: pending.count)
  }

  func finishExtensions(_ flow: ImportFlow, opened: Int? = nil) {
    let summary = flow.summary
    close(flow)
    let count = opened ?? flow.requestedExtensionIDs.count
    let extensionsNote = count > 0 ? "Opened \(count) Chrome Web Store page\(count == 1 ? "" : "s") — click “Add to Chrome” on each." : nil
    let subtitle = [summary.flatMap(resultSubtitle), extensionsNote].compactMap { $0 }.joined(separator: "\n")
    context.showToast(ToastRequest(id: "browserImport.done", title: "Migration successful", subtitle: subtitle.isEmpty ? nil : subtitle,
                                   icon: "checkmark.circle.fill", importance: .critical, sentiment: .positive))
  }
}

/// State of one import presentation.
@MainActor
@Observable
final class ImportFlow {
  enum Stage: Equatable { case chooseBrowser, confirm, importing, extensions, finished }

  let presetTypes: [ImportDataType]?
  /// Hosted in a page (onboarding "Magic import") instead of the modal: no spinner / alerts, errors shown inline,
  /// `onFinished` called when done.
  var inline = false
  /// Types selected when a browser is picked (default: all it supports; onboarding: cookies + history).
  var initialTypes: [ImportDataType]?
  /// Inline error under the import button.
  var errorMessage: String?
  var needsFullDiskAccess = false
  @ObservationIgnored var onFinished: (() -> Void)?
  var stage: Stage = .chooseBrowser
  var browser: ImportBrowser?
  var profiles: [ImportProfile] = []
  var profile: ImportProfile?
  var selectedTypes: Set<ImportDataType> = []
  var showOptions = false
  var summary: BrowserImportSummary?
  var extensions: [ImportedExtension] = []
  var requestedExtensionIDs: Set<String> = []

  /// One preset type (e.g. "Import bookmarks") imports as soon as a browser is picked.
  var singleImport: Bool { presetTypes?.count == 1 }

  init(presetTypes: [ImportDataType]?) {
    self.presetTypes = presetTypes?.isEmpty == true ? nil : presetTypes
  }
}

extension ImportDataType {
  init?(_ type: MigrationImportType) {
    switch type {
    case .bookmarks: self = .bookmarks
    case .cookies: self = .cookies
    case .history: self = .history
    case .extensions: self = .extensions
    case .session: self = .session
    case .passwords: return nil
    }
  }

  var migrationType: MigrationImportType {
    switch self {
    case .bookmarks: return .bookmarks
    case .cookies: return .cookies
    case .history: return .history
    case .extensions: return .extensions
    case .session: return .session
    }
  }
}

/// An open panel pointed at a protected folder, which only lets the user pick that
/// folder (its ancestors stay navigable). Choosing it grants Dew access.
@MainActor
enum ImportFolderAuthorization {
  static func request(_ folder: URL) async -> Bool {
    let panel = NSOpenPanel()
    panel.title = "Choose the directory to import from"
    panel.message = "Please authorize access to this folder to allow Dew to migrate your browser information"
    panel.prompt = "Authorize"
    panel.showsHiddenFiles = false
    panel.showsToolbarButton = false
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.directoryURL = folder
    panel.isFloatingPanel = true
    let delegate = Delegate(target: folder)
    panel.delegate = delegate // weak
    let response = await withCheckedContinuation { (continuation: CheckedContinuation<NSApplication.ModalResponse, Never>) in
      panel.begin { continuation.resume(returning: $0) }
    }
    return withExtendedLifetime(delegate) { response == .OK && panel.url != nil }
  }

  @MainActor
  final class Delegate: NSObject, NSOpenSavePanelDelegate {
    let target: String
    init(target: URL) { self.target = target.standardizedFileURL.path }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
      let path = url.standardizedFileURL.path
      return target.hasPrefix(path)
    }

    func panel(_ sender: Any, validate url: URL) throws {
      guard url.standardizedFileURL.path == target else { throw CocoaError(.fileReadNoPermission) }
    }
  }
}
