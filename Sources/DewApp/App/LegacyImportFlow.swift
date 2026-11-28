import AppKit
import DewCore

/// "Import from SigmaOS…": copy SigmaOS's store (+WAL/SHM) to a temp dir, read it off the main actor,
/// merge into the library, then import SigmaOS's WebKit cookies into the matching Chromium profiles (docs/cookies.md),
/// toast a summary. When macOS keeps SigmaOS's container from Dew, the Authorize panel on its `Data` folder first
/// (`allowReading`).
@MainActor
enum LegacyImportFlow {
  /// Shows the Authorize panel on a folder (`ImportFolderPanel`); true once the user chose Authorize (E2E: scripted).
  static var authorizeFolder: @MainActor (_ folder: URL, _ prompt: ImportFolderPanel.Prompt) async -> Bool = {
    await ImportFolderPanel.authorize($0, prompt: $1)
  }
  /// Whether macOS lets Dew list the folder now (E2E: a fixture folder counted as kept until it's authorized).
  static var canList: @Sendable (URL) -> Bool = { ImportFileAccess.canList($0) }
  /// Where SigmaOS's containers are looked for (nil: the real home; E2E: a fixture home).
  static var home: URL?

  /// The Authorize panel's guide line.
  static let folderPrompt = ImportFolderPanel.Prompt(line: "Click **Authorize** to import from SigmaOS", step: nil)

  /// Starts the import (the menu, the import window's SigmaOS row); it reports its own progress and result.
  static func run(app: AppState, storeURL explicit: URL? = nil) {
    Task { @MainActor in await importData(app: app, storeURL: explicit) }
  }

  /// The import, start to end (cookies included): "Bring it over" waits for it before reading SigmaOS's sign-in.
  static func importData(app: AppState, storeURL explicit: URL? = nil) async {
    let locator = LegacyStoreLocator(homeDirectory: home)
    let candidates = explicit.map { [$0] } ?? locator.candidateStoreURLs()
    // Only whether it's there: macOS answers that for a protected folder, and nothing is read yet.
    let store = await Task.detached(priority: .userInitiated) { candidates.first { FileManager.default.fileExists(atPath: $0.path) } }.value
    guard let store else {
      NSLog("SigmaOS import: no store on this Mac")
      failed(LegacyStoreReaderError.storeNotFound, app: app)
      return
    }
    switch await allowReading(LegacyStoreLocator.containerDataDirectory(forStoreURL: store)) {
    case .readable: break
    case .closed: return
    case .stillKept:
      failed(LegacyStoreReaderError.cannotOpen("still kept by macOS after Authorize"), app: app)
      return
    }
    // Off the main thread, like every read of SigmaOS's container.
    let copy = await Task.detached(priority: .userInitiated) { try? locator.copyToTemporaryDirectory(store) }.value
    guard let copy else {
      NSLog("SigmaOS import: the store couldn't be copied")
      failed(LegacyStoreReaderError.cannotOpen("copy failed"), app: app)
      return
    }
    await importCopy(copy, original: store, app: app, locator: locator)
  }

  /// What `allowReading` came to.
  enum Access: Equatable {
    /// Dew may read the folder: it already could (access granted before), or Authorize let it.
    case readable
    /// The panel was closed without Authorize: the import ends, as the user chose.
    case closed
    /// Authorized, but macOS still keeps it.
    case stillKept
  }

  /// SigmaOS's container `Data` folder, readable: at once when Dew may list it, else after the Authorize panel on
  /// it. macOS 27 keeps another team's container from Dew (SigmaOS is another team's app): every read fails with "Operation not permitted", with no prompt. One Authorize on `Data` lets Dew read the
  /// store, its `-wal` and `-shm`, the cookie stores and the sign-in, from then on (a relaunch, files SigmaOS writes later);
  /// a file picked in an open panel would open only itself (a SIP-on macOS 27.2 VM, 2026-11-27).
  static func allowReading(_ data: URL) async -> Access {
    let list = canList
    if await Task.detached(priority: .userInitiated, operation: { list(data) }).value { return .readable }
    guard await authorizeFolder(data, folderPrompt) else {
      NSLog("SigmaOS import: the folder panel was closed")
      return .closed
    }
    if await Task.detached(priority: .userInitiated, operation: { list(data) }).value { return .readable }
    NSLog("SigmaOS import: authorized, but macOS still keeps the folder")
    return .stillKept
  }

  /// "Bring it over": SigmaOS's folder readable before either half reads it (the data, the sign-in). False when the
  /// user closed the panel or macOS still keeps it; true with no SigmaOS container to read (nothing to ask for).
  static func allowReadingForBringOver(app: AppState) async -> Bool {
    let locator = LegacyStoreLocator(homeDirectory: home)
    guard let data = await Task.detached(priority: .userInitiated, operation: { locator.dataDirectoryToRead() }).value else { return true }
    switch await allowReading(data) {
    case .readable: return true
    case .closed: return false
    case .stillKept:
      failed(LegacyStoreReaderError.cannotOpen("still kept by macOS after Authorize"), app: app)
      return false
    }
  }

  private static func failed(_ error: Error, app: AppState) {
    app.toasts.post(Toast(title: "Couldn't read your SigmaOS data", text: failureText(error), icon: "exclamationmark.triangle.fill",
                          iconColorRole: .failure))
  }

  /// The failure toast's line: what went wrong in plain words (the error itself goes to the log).
  static func failureText(_ error: Error) -> String {
    switch error as? LegacyStoreReaderError {
    case .notALegacyStore?: return "That file isn't SigmaOS's data."
    case .storeNotFound?: return "Dew couldn't find it."
    case .cannotOpen?, nil: return "Dew couldn't open it."
    }
  }

  private static func importCopy(_ copy: URL, original: URL, app: AppState, locator: LegacyStoreLocator) async {
    app.toasts.post(Toast(id: "legacy.import", title: "Importing from SigmaOS…", text: "", icon: "square.and.arrow.down", iconColorRole: .accent, sticky: true))
    let result = await Task.detached(priority: .userInitiated) { () -> Result<LegacySnapshot, Error> in
      defer { try? locator.removeTemporaryCopy(copy) }
      return Result { try LegacyStoreReader(storeURL: copy).read() }
    }.value
    switch result {
    case .success(let snapshot):
      do {
        let s = try LegacyImportService(library: app.library, database: app.database).apply(snapshot)
        for window in app.allWindows { window.refreshDisplayedTabs(immediately: true) }
        if !s.alreadyImported {
          // The imported default site settings, as after an edit in Preferences › Websites › Default.
          app.runtime.sitePreferenceDidChange(host: nil)
          app.enginePreferences.applyDefaultContentSettings()
          await historyDidChange(app)
        }
        // Cookies after the workspaces: a separate-cookies workspace's store goes to that workspace's profile.
        let cookies = await importCookies(containerDataDirectory: LegacyStoreLocator.containerDataDirectory(forStoreURL: original),
                                          snapshot: snapshot, app: app)
        app.toasts.dismiss(id: "legacy.import")
        let title = s.alreadyImported ? "Already imported" : "Imported from SigmaOS"
        let text = s.alreadyImported ? "" : s.text(logins: cookies.found > 0 ? cookies.imported : nil)
        app.toasts.post(Toast(title: title, text: text, icon: "checkmark.circle.fill", iconColorRole: .success))
      } catch {
        NSLog("SigmaOS import failed: %@", String(describing: error))
        app.toasts.dismiss(id: "legacy.import")
        app.toasts.post(Toast(title: "Couldn't import from SigmaOS", text: "Dew couldn't save it.", icon: "exclamationmark.triangle.fill",
                              iconColorRole: .failure))
      }
    case .failure(let error):
      NSLog("SigmaOS import: the store couldn't be read: %@", String(describing: error))
      app.toasts.dismiss(id: "legacy.import")
      app.toasts.post(Toast(title: "Couldn't read your SigmaOS data", text: failureText(error), icon: "exclamationmark.triangle.fill",
                            iconColorRole: .failure))
    }
  }

  /// Imported history: Lazy Search and History find it now, not after a relaunch (as the browser import does).
  private static func historyDidChange(_ app: AppState) async {
    await app.historyIndex.reload(from: app.history)
    app.commandSystem?.prewarmLazySearch()
  }

  // MARK: SigmaOS's cloud session

  /// history, tags and site settings, then its cookies into the matching profiles. Says what came over.
  static func importCloudSession(_ cloud: LegacyCloudSnapshot, app: AppState) async throws -> String {
    let s = try LegacyImportService(library: app.library, database: app.database).apply(cloud.snapshot)
    for window in app.allWindows { window.refreshDisplayedTabs(immediately: true) }
    if s.alreadyImported { return "It was already here." }
    app.runtime.sitePreferenceDidChange(host: nil)
    app.enginePreferences.applyDefaultContentSettings()
    await historyDidChange(app)
    // A separate-cookies workspace's store goes to that workspace's profile, as in the local import; private
    // workspaces have none.
    var profiles: [UUID: ProfileKind] = [:]
    for workspace in app.library.workspaces + app.library.archivedWorkspaces { profiles[workspace.id] = workspace.persistentProfile }
    let records = cloud.cookies.compactMap { store, cookies -> (store: LegacyCookieSource.Store, profile: ProfileKind, cookies: [CookieRecord])? in
      switch store {
      case .userDefault: return (store, .shared, cookies)
      case .workspace(let id):
        guard let profile = profiles[id], profile == .isolated(id: id.uuidString) else { return nil }
        return (store, profile, cookies)
      }
    }
    let cookies = await LegacyCookieImporter(engine: app.engine).run(records: records)
    NSLog("SigmaOS cloud session import: %ld workspaces, %ld pages, %ld history items; %@", s.workspaces + s.archivedWorkspaces, s.tabs,
          s.historyItems, cookies.description)
    return s.text(logins: cookies.found > 0 ? cookies.imported : nil)
  }

  // MARK: Cookies

  /// Imports SigmaOS's cookies into this profile's Chromium profiles and logs the counts (never names, values or
  /// domains). `snapshot` gives the account and SigmaOS's workspaces; without it both are discovered on disk.
  @discardableResult
  static func importCookies(containerDataDirectory: URL, snapshot: LegacySnapshot?, app: AppState) async -> LegacyCookieImporter.Summary {
    var profiles: [UUID: ProfileKind] = [:]
    // Private workspaces have no persistent profile (SigmaOS kept nothing of theirs either): their stores are skipped.
    for workspace in app.library.workspaces + app.library.archivedWorkspaces { profiles[workspace.id] = workspace.persistentProfile }
    let plan = LegacyCookieImportPlan.make(containerDataDirectory: containerDataDirectory, userID: snapshot?.userID,
                                           legacyWorkspaces: snapshot?.workspaces, libraryProfiles: profiles)
    let summary = await LegacyCookieImporter(engine: app.engine).run(plan)
    // Every store found was read: "Bring it over" needn't run the data half again for the logins.
    if summary.unreadableStores == 0 {
      await LegacyImportService.markLoginsRead(in: app.database)
    }
    NSLog("Dew SigmaOS cookie import: %@ (stores=%ld skippedWorkspaceStores=%ld missingWorkspaceStores=%ld)",
          summary.description, summary.stores.count, summary.skippedWorkspaceStores, summary.missingWorkspaceStores)
    return summary
  }

  /// `--ui-import-legacy-cookies=<container Data dir>`: cookies only, into the current (already imported) profile.
  /// Reads SigmaOS's Core Data store (a private copy) for the account and the separate-cookies workspaces, imports, writes
  /// the counts to `<user data dir>/legacy-cookie-import.json` and toasts them. `quitWhenDone`
  /// (`--ui-import-legacy-cookies-quit`): quit afterwards (the normal quit flow flushes Chromium's cookie store), so
  /// the next launch loads every page with the imported cookies.
  static func runCookiesOnly(containerDataDirectory: URL, app: AppState, userDataDirectory: URL, quitWhenDone: Bool = false) {
    app.toasts.post(Toast(id: "legacy.cookies", title: "Importing cookies from SigmaOS…", text: "", icon: "square.and.arrow.down", iconColorRole: .accent, sticky: true))
    Task { @MainActor in
      let locator = LegacyStoreLocator()
      let store = containerDataDirectory.appendingPathComponent("Library/Application Support/SigmaOS/Model.sqlite", isDirectory: false)
      let snapshot = await Task.detached(priority: .userInitiated) { () -> LegacySnapshot? in
        guard let copy = try? locator.copyToTemporaryDirectory(store) else { return nil }
        defer { try? locator.removeTemporaryCopy(copy) }
        return try? LegacyStoreReader(storeURL: copy).read(maxHistoryItems: 0, maxVisitsPerItem: 0)
      }.value
      let summary = await importCookies(containerDataDirectory: containerDataDirectory, snapshot: snapshot, app: app)
      var report: [String: Any] = [
        "finishedAt": ISO8601DateFormatter().string(from: Date()),
        "oldStoreRead": snapshot != nil,
        "found": summary.found,
        "imported": summary.imported,
        "skippedExpired": summary.skippedExpired,
        "unreadableStores": summary.unreadableStores,
        "skippedWorkspaceStores": summary.skippedWorkspaceStores,
        "missingWorkspaceStores": summary.missingWorkspaceStores,
        "guessedAccount": summary.guessedAccount,
      ]
      if let data = try? JSONEncoder().encode(summary.stores), let stores = try? JSONSerialization.jsonObject(with: data) {
        report["stores"] = stores
      }
      let file = userDataDirectory.appendingPathComponent("legacy-cookie-import.json", isDirectory: false)
      if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
        try? data.write(to: file, options: .atomic)
      }
      print("LEGACY-COOKIES \(summary.description) -> \(file.path)")
      app.toasts.dismiss(id: "legacy.cookies")
      let ok = summary.unreadableStores == 0 && !summary.stores.isEmpty
      app.toasts.post(Toast(title: ok ? "Imported cookies from SigmaOS" : "Cookie import incomplete", text: summary.description,
                            icon: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", iconColorRole: ok ? .success : .failure))
      if quitWhenDone { NSApp.terminate(nil) }
    }
  }
}
