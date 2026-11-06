import AppKit
import DewCore

/// "Import from SigmaOS…": copy SigmaOS's store (+WAL/SHM) to a temp dir, read it off the main actor,
/// merge into the library, then import SigmaOS's WebKit cookies into the matching Chromium profiles (docs/cookies.md),
/// toast a summary. Falls back to an open panel when the container isn't readable (TCC).
@MainActor
enum LegacyImportFlow {
  static func run(app: AppState, storeURL explicit: URL? = nil) {
    let locator = LegacyStoreLocator()
    let candidates = explicit.map { [$0] } ?? locator.candidateStoreURLs()
    for candidate in candidates where FileManager.default.fileExists(atPath: candidate.path) {
      if let copy = try? locator.copyToTemporaryDirectory(candidate) {
        importCopy(copy, original: candidate, app: app, locator: locator)
        return
      }
    }
    let panel = NSOpenPanel()
    panel.title = "Choose your SigmaOS data (Model.sqlite)"
    panel.message = "Select Model.sqlite in ~/Library/Containers/com.sigmaos.sigmaos.macos/Data/Library/Application Support/SigmaOS"
    panel.allowedContentTypes = []
    panel.directoryURL = candidates.first?.deletingLastPathComponent()
    panel.begin { response in
      MainActor.assumeIsolated {
        guard response == .OK, let url = panel.url, let copy = try? locator.copyToTemporaryDirectory(url) else { return }
        importCopy(copy, original: url, app: app, locator: locator)
      }
    }
  }

  private static func importCopy(_ copy: URL, original: URL, app: AppState, locator: LegacyStoreLocator) {
    app.toasts.post(Toast(id: "legacy.import", title: "Importing from SigmaOS…", text: "", icon: "square.and.arrow.down", iconColorRole: .accent, sticky: true))
    Task { @MainActor in
      let result = await Task.detached(priority: .userInitiated) { () -> Result<LegacySnapshot, Error> in
        Result { try LegacyStoreReader(storeURL: copy).read() }
      }.value
      try? locator.removeTemporaryCopy(copy)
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
          app.toasts.dismiss(id: "legacy.import")
          app.toasts.post(Toast(title: "Import failed", text: String(describing: error), icon: "exclamationmark.triangle.fill", iconColorRole: .failure))
        }
      case .failure(let error):
        app.toasts.dismiss(id: "legacy.import")
        app.toasts.post(Toast(title: "Couldn't read your SigmaOS data", text: String(describing: error), icon: "exclamationmark.triangle.fill", iconColorRole: .failure))
      }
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
