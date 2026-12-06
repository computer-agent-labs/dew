import AppKit
import DewCore
import os

/// "Import from SigmaOS": copy SigmaOS's store (+WAL/SHM) to a temp dir, read it off the main actor,
/// merge into the library, then import SigmaOS's WebKit cookies into the matching Chromium profiles (docs/cookies.md),
/// toast a summary. When macOS keeps SigmaOS's container from Dew, the Authorize panel on its `Data` folder first
/// (`allowReading`). It logs outcomes and counts to Dew's import log (`importLog`), ending as every import does
/// (`ImportLogSummary`).
@MainActor
enum SigmaOSImportFlow {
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
    let locator = SigmaOSStoreLocator(homeDirectory: home)
    let candidates = explicit.map { [$0] } ?? locator.candidateStoreURLs()
    // Only whether it's there: macOS answers that for a protected folder, and nothing is read yet.
    let store = await Task.detached(priority: .userInitiated) { candidates.first { FileManager.default.fileExists(atPath: $0.path) } }.value
    guard let store else {
      importLog.notice("SigmaOS import: no store on this Mac")
      failed(SigmaOSStoreReaderError.storeNotFound, app: app)
      return
    }
    switch await allowReading(SigmaOSStoreLocator.containerDataDirectory(forStoreURL: store)) {
    case .readable: break
    case .closed: return
    case .stillKept:
      failed(SigmaOSStoreReaderError.cannotOpen("still kept by macOS after Authorize"), app: app)
      return
    }
    // Off the main thread, like every read of SigmaOS's container.
    let copy = await Task.detached(priority: .userInitiated) { try? locator.copyToTemporaryDirectory(store) }.value
    guard let copy else {
      importLog.notice("SigmaOS import: the store couldn't be copied")
      failed(SigmaOSStoreReaderError.cannotOpen("copy failed"), app: app)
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
      importLog.notice("SigmaOS import: the folder panel was closed")
      return .closed
    }
    if await Task.detached(priority: .userInitiated, operation: { list(data) }).value { return .readable }
    importLog.notice("SigmaOS import: authorized, but macOS still keeps the folder")
    return .stillKept
  }

  /// "Bring it over": SigmaOS's folder readable before either half reads it (the data, the sign-in). False when the
  /// user closed the panel or macOS still keeps it; true with no SigmaOS container to read (nothing to ask for).
  static func allowReadingForBringOver(app: AppState) async -> Bool {
    let locator = SigmaOSStoreLocator(homeDirectory: home)
    guard let data = await Task.detached(priority: .userInitiated, operation: { locator.dataDirectoryToRead() }).value else { return true }
    switch await allowReading(data) {
    case .readable: return true
    case .closed: return false
    case .stillKept:
      failed(SigmaOSStoreReaderError.cannotOpen("still kept by macOS after Authorize"), app: app)
      return false
    }
  }

  private static func failed(_ error: Error, app: AppState) {
    app.toasts.post(Toast(title: "Couldn't read your SigmaOS data", text: failureText(error), icon: "exclamationmark.triangle.fill",
                          iconColorRole: .failure))
  }

  /// The failure toast's line: what went wrong in plain words (the error itself goes to the log).
  static func failureText(_ error: Error) -> String {
    switch error as? SigmaOSStoreReaderError {
    case .notASigmaOSStore?: return "That file isn't SigmaOS's data."
    case .storeNotFound?: return "Dew couldn't find it."
    case .cannotOpen?, nil: return "Dew couldn't open it."
    }
  }

  private static func importCopy(_ copy: URL, original: URL, app: AppState, locator: SigmaOSStoreLocator) async {
    app.toasts.post(Toast(id: "sigmaos.import", title: "Importing from SigmaOS…", text: "", icon: "square.and.arrow.down", iconColorRole: .accent, sticky: true))
    let result = await Task.detached(priority: .userInitiated) { () -> Result<SigmaOSSnapshot, Error> in
      defer { try? locator.removeTemporaryCopy(copy) }
      return Result { try SigmaOSStoreReader(storeURL: copy).read() }
    }.value
    switch result {
    case .success(let snapshot):
      do {
        let s = try SigmaOSImportService(library: app.library, database: app.database).apply(snapshot)
        for window in app.allWindows { window.refreshDisplayedTabs(immediately: true) }
        if !s.alreadyImported {
          app.extensions?.takeSigmaOSPlaces(s.extensions.madeNow)
          // The imported default site settings, as after an edit in Preferences › Websites › Default.
          app.runtime.sitePreferenceDidChange(host: nil)
          app.enginePreferences.applyDefaultContentSettings()
          app.runtime.savedSiteSettings.refresh()
          await historyDidChange(app)
        }
        // Cookies after the workspaces: a separate-cookies workspace's store goes to that workspace's profile.
        let cookies = await importCookies(containerDataDirectory: SigmaOSStoreLocator.containerDataDirectory(forStoreURL: original),
                                          snapshot: snapshot, app: app)
        app.toasts.dismiss(id: "sigmaos.import")
        logFinished(SigmaOSImportCounts(snapshot), merged: s, cookies: cookies)
        let title = s.alreadyImported ? "Already imported" : "Imported from SigmaOS"
        let text = s.alreadyImported ? "" : s.text(logins: cookies.found > 0 ? cookies.imported : nil)
        app.toasts.post(Toast(title: title, text: text, icon: "checkmark.circle.fill", iconColorRole: .success))
      } catch {
        importLog.error("SigmaOS import: couldn't save it (\(ImportLogSummary.errorCode(error), privacy: .public))")
        logFinished(SigmaOSImportCounts(snapshot), merged: nil, cookies: nil)
        app.toasts.dismiss(id: "sigmaos.import")
        app.toasts.post(Toast(title: "Couldn't import from SigmaOS", text: "Dew couldn't save it.", icon: "exclamationmark.triangle.fill",
                              iconColorRole: .failure))
      }
    case .failure(let error):
      importLog.error("SigmaOS import: the store couldn't be read (\(ImportLogSummary.errorCode(error), privacy: .public))")
      logFinished(SigmaOSImportCounts(), merged: nil, cookies: nil)
      app.toasts.dismiss(id: "sigmaos.import")
      app.toasts.post(Toast(title: "Couldn't read your SigmaOS data", text: failureText(error), icon: "exclamationmark.triangle.fill",
                            iconColorRole: .failure))
    }
  }

  /// The import's last log line, in the shape every import's has (`ImportLogSummary`): found, what the store held and
  /// the cookies its stores had; brought, what the merge made and the cookies the engine took; skipped, all of a part
  /// that failed (`merged` nil: the merge; `cookies` nil: nothing read).
  private static func logFinished(_ counts: SigmaOSImportCounts, merged: SigmaOSImportService.Summary?,
                                  cookies: SigmaOSCookieImporter.Summary?) {
    var summary = BrowserImportSummary(browser: .sigmaOS)
    var found = counts.kinds
    let parts: [ImportDataType] = [.session, .bookmarks, .history]
    if let merged {
      // Already imported: nothing merged, so none of it is found again.
      if merged.alreadyImported { for type in parts { found[type] = 0 } }
      summary.succeeded.formUnion(parts)
      summary.workspaces = merged.workspaces + merged.archivedWorkspaces
      summary.tabs = merged.tabs
      summary.shelves = merged.shelves
      summary.historyItems = merged.historyItems
      summary.visits = merged.visits
    } else {
      for type in parts { summary.failures[type] = .unreadable("") }
    }
    if let cookies {
      found[.cookies] = cookies.found
      if cookies.found > 0, cookies.unreadableStores == cookies.stores.count {
        summary.failures[.cookies] = .unreadable("")
      } else {
        summary.succeeded.insert(.cookies)
        summary.cookies = cookies.imported
      }
    }
    importLog.notice("\(ImportLogSummary(summary, counts: found).line, privacy: .public)")
  }

  /// Imported history: Lazy Search and History find it now, not after a relaunch (as the browser import does).
  private static func historyDidChange(_ app: AppState) async {
    await app.historyIndex.reload(from: app.history)
    app.commandSystem?.prewarmLazySearch()
  }

  // MARK: Cookies

  /// The cookies-only run's report (`runCookiesOnly`), in the user data folder.
  static let cookieReportFile = "sigmaos-cookie-import.json"

  /// Imports SigmaOS's cookies into this profile's Chromium profiles and logs the counts (never names, values or
  /// domains). `snapshot` gives the account and SigmaOS's workspaces; without it both are discovered on disk.
  @discardableResult
  static func importCookies(containerDataDirectory: URL, snapshot: SigmaOSSnapshot?, app: AppState) async -> SigmaOSCookieImporter.Summary {
    var profiles: [UUID: ProfileKind] = [:]
    // Private workspaces have no persistent profile (SigmaOS kept nothing of theirs either): their stores are skipped.
    for workspace in app.library.workspaces + app.library.archivedWorkspaces { profiles[workspace.id] = workspace.persistentProfile }
    let plan = SigmaOSCookieImportPlan.make(containerDataDirectory: containerDataDirectory, userID: snapshot?.userID,
                                            sigmaOSWorkspaces: snapshot?.workspaces, libraryProfiles: profiles)
    let summary = await SigmaOSCookieImporter(engine: app.engine).run(plan)
    // Every store found was read: "Bring it over" needn't run the data half again for the logins.
    if summary.unreadableStores == 0 {
      await SigmaOSImportService.markLoginsRead(in: app.database)
    }
    let line = "\(summary.description) (stores=\(summary.stores.count) skippedWorkspaceStores=\(summary.skippedWorkspaceStores) "
      + "missingWorkspaceStores=\(summary.missingWorkspaceStores))"
    importLog.notice("SigmaOS cookie import: \(line, privacy: .public)")
    return summary
  }

  /// `--ui-import-sigmaos-cookies=<container Data dir>`: cookies only, into the current (already imported) profile.
  /// Reads SigmaOS's Core Data store (a private copy) for the account and the separate-cookies workspaces, imports, writes
  /// the counts to `<user data dir>/sigmaos-cookie-import.json` (`cookieReportFile`) and toasts them. `quitWhenDone`
  /// (`--ui-import-sigmaos-cookies-quit`): quit afterwards (the normal quit flow flushes Chromium's cookie store), so
  /// the next launch loads every page with the imported cookies.
  static func runCookiesOnly(containerDataDirectory: URL, app: AppState, userDataDirectory: URL, quitWhenDone: Bool = false) {
    app.toasts.post(Toast(id: "sigmaos.cookies", title: "Importing cookies from SigmaOS…", text: "", icon: "square.and.arrow.down", iconColorRole: .accent, sticky: true))
    Task { @MainActor in
      let locator = SigmaOSStoreLocator()
      let store = containerDataDirectory.appendingPathComponent("Library/Application Support/SigmaOS/Model.sqlite", isDirectory: false)
      let snapshot = await Task.detached(priority: .userInitiated) { () -> SigmaOSSnapshot? in
        guard let copy = try? locator.copyToTemporaryDirectory(store) else { return nil }
        defer { try? locator.removeTemporaryCopy(copy) }
        return try? SigmaOSStoreReader(storeURL: copy).read(maxHistoryItems: 0, maxVisitsPerItem: 0)
      }.value
      let summary = await importCookies(containerDataDirectory: containerDataDirectory, snapshot: snapshot, app: app)
      var report: [String: Any] = [
        "finishedAt": ISO8601DateFormatter().string(from: Date()),
        "storeRead": snapshot != nil,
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
      let file = userDataDirectory.appendingPathComponent(cookieReportFile, isDirectory: false)
      if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
        try? data.write(to: file, options: .atomic)
      }
      print("SIGMAOS-COOKIES \(summary.description) -> \(file.path)")
      app.toasts.dismiss(id: "sigmaos.cookies")
      let ok = summary.unreadableStores == 0 && !summary.stores.isEmpty
      app.toasts.post(Toast(title: ok ? "Imported cookies from SigmaOS" : "Cookie import incomplete", text: summary.description,
                            icon: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", iconColorRole: ok ? .success : .failure))
      if quitWhenDone { NSApp.terminate(nil) }
    }
  }
}
