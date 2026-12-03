import Foundation
import DewCore

/// SigmaOS as a source like the other browsers (`ImportBrowser.sigmaOS`): the same pick, heads-up, Authorize panel on
/// its container's `Data` folder and result, with its own count and import. Its store is read whole, once, by the
/// count (`SigmaOSImportScanner`), and merged by `LegacyImportService` (workspaces with their pages and site settings,
/// tags as Shelves, history: the ticked ones); then its cookies into the matching profiles (`LegacyCookieImporter`),
/// then its saved passwords behind Touch ID (`bringOverSigmaOSPasswords`). Nothing goes to Dew's server.
extension ImportSystem {
  /// Counts SigmaOS's store off the main actor (a private copy, read whole) and its saved passwords (no Touch ID). A
  /// container macOS keeps from Dew is `blocked`: the page goes back to its step (`blocked`).
  @discardableResult
  func scanSigmaOS(_ flow: ImportFlow) -> Task<Void, Never> {
    // A dev copy or test run never reads this Mac's real SigmaOS, whatever reached here (it isn't listed for them).
    let locator = locator
    let read: @Sendable (BrowserImportLocator) -> SigmaOSImportScanner.Result
    if !offersSigmaOS, isRealHome {
      read = { _ in SigmaOSImportScanner.Result(scan: BrowserImportScan(browser: .sigmaOS, profiles: [])) }
    } else {
      read = readSigmaOS
    }
    let countPasswords = countSigmaOSPasswords
    let run = UUID()
    flow.scanRun = run
    flow.scanning = true
    let task = Task { @MainActor [weak self, weak flow] in
      let result = await Task.detached(priority: .userInitiated) { read(locator) }.value
      var scan = result.scan
      if result.snapshot != nil, let count = await countPasswords?() { scan.counts[.passwords] = count }
      guard let self, let flow, flow.browser == .sigmaOS, flow.scanRun == run else { return }
      flow.scanning = false
      flow.sigmaOS = result
      // Read once: picked again, its folder is listed then (`listsAtPick`). Kept from Dew: forgotten.
      if scan.blocked {
        SigmaOSFolderAccess.noteRefused(in: self.defaults)
      } else if result.snapshot != nil {
        SigmaOSFolderAccess.noteRead(in: self.defaults)
      }
      if scan.blocked {
        flow.scan = scan
        if flow.stage == .chooseBrowser { flow.access = .denied } else { self.blocked(flow, browser: .sigmaOS) }
        return
      }
      // Not read (gone since, or not SigmaOS's): the counts stay unknown, so the import reads again and says why.
      guard result.snapshot != nil else {
        flow.scan = scan
        return
      }
      flow.apply([scan])
    }
    flow.scanTask = task
    return task
  }

  /// The import of the ticked kinds (`types`, each counted above 0): the store's parts in one merge, then the logins,
  /// then the passwords. Each kind comes in or fails on its own; the result goes the way every import's does
  /// (`finished`).
  func importSigmaOS(_ flow: ImportFlow, types: Set<ImportDataType>) {
    flow.stage = .importing
    flow.problem = nil
    flow.cancelFlag = ImportCancelFlag()
    flow.progress = ImportProgress(total: types.count)
    let cancel = flow.cancelFlag!
    let modalID: UUID? = if case .syncBrowserView = env.modals.modal { env.modals.modalID } else { nil }
    // The count hasn't landed (or the folder was only just authorized, or the last read failed): the import waits for it,
    // or reads the store again.
    let count = flow.sigmaOS?.snapshot == nil ? ((flow.scanning ? flow.scanTask : nil) ?? scanSigmaOS(flow)) : nil
    Task { @MainActor [weak self] in
      await count?.value
      guard flow.stage == .importing else {
        flow.progress = nil
        return
      }
      guard let self else { return }
      var summary = BrowserImportSummary(browser: .sigmaOS)
      guard let read = flow.sigmaOS, let snapshot = read.snapshot else {
        // The store couldn't be read: every kind asked for says so (Try again), none ends silently.
        for type in BrowserImporter.readOrder where types.contains(type) {
          summary.failures[type] = .unreadable("SigmaOS's store couldn't be read")
        }
        await self.finished(summary, flow: flow, modalID: modalID)
        return
      }
      // Counted only now (the folder was just authorized): a kind with none isn't read, and no Touch ID for no passwords.
      let types = types.filter { flow.kind(of: $0)?.count != 0 }
      flow.progress?.total = max(types.count, 1)
      let order = BrowserImporter.readOrder.filter(types.contains)
      guard !order.isEmpty else {
        flow.stage = .confirm
        flow.progress = nil
        flow.problem = ImportProblem(kind: .nothingFound, kinds: [], message: "There's nothing to import from SigmaOS on this Mac.")
        return
      }
      func stopped(_ type: ImportDataType) -> Bool {
        guard cancel.isCancelled else { return false }
        summary.failures[type] = .cancelled
        return true
      }

      // Workspaces, tags and history: one merge of the parts ticked, and of those with none (nothing to merge, but the
      // store brought whole is still marked as brought).
      var counts: [ImportDataType: Int] = [:]
      for type in [ImportDataType.session, .bookmarks, .history] { counts[type] = flow.kind(of: type)?.count }
      let parts = LegacyImportService.Parts.forImport(ticked: types, counts: counts)
      let merged = order.filter { [.session, .bookmarks, .history].contains($0) }
      if cancel.isCancelled {
        for type in merged { summary.failures[type] = .cancelled }
      } else if let first = merged.first {
        flow.handle(.reading(first))
        await Task.yield()
        do {
          let s = try LegacyImportService(library: library, database: database).apply(snapshot, force: true, parts: parts)
          if parts.contains(.workspaces) {
            summary.workspaces = s.workspaces + s.archivedWorkspaces
            summary.tabs = s.tabs
            summary.pinnedPages = s.pinnedPages
            summary.sidePages = s.sidePages
          }
          summary.shelves = s.shelves
          summary.historyItems = s.historyItems
          summary.visits = s.visits
          summary.succeeded.formUnion(merged)
          if summary.workspaces > 0 { replaceEmptyStarterWorkspace() }
          if parts.contains(.history) || parts.contains(.tags) { commands.prewarmLazySearch() }
        } catch {
          for type in merged { summary.failures[type] = .unreadable(String(describing: error)) }
        }
        for type in merged { flow.handle(.read(type, count: flow.kind(of: type)?.count ?? 0)) }
      }

      // The sites' logins: each store into the profile its workspace has here now (`LegacyCookieImportPlan`).
      if types.contains(.cookies), !stopped(.cookies) {
        flow.handle(.reading(.cookies))
        if let engine, let data = read.dataDirectory {
          var profiles: [UUID: ProfileKind] = [:]
          for workspace in library.workspaces + library.archivedWorkspaces { profiles[workspace.id] = workspace.persistentProfile }
          // Marked read only when every workspace with logins of its own has its profile here (Workspaces ticked now
          // or before): a store left out for want of one can still come over later.
          let allPlaced = !snapshot.workspaces.contains { $0.separateCookies && !$0.isPrivate && profiles[$0.id] == nil }
          let plan = await Task.detached(priority: .userInitiated) {
            LegacyCookieImportPlan.make(containerDataDirectory: data, userID: snapshot.userID, legacyWorkspaces: snapshot.workspaces,
                                        libraryProfiles: profiles)
          }.value
          let sites = await Task.detached(priority: .userInitiated) { SigmaOSImportScanner.signedInSites(in: plan) }.value
          let result = await LegacyCookieImporter(engine: engine).run(plan)
          if result.unreadableStores == 0, allPlaced { await LegacyImportService.markLoginsRead(in: database) }
          if !plan.sources.isEmpty, result.unreadableStores == plan.sources.count {
            summary.failures[.cookies] = .unreadable("SigmaOS's logins couldn't be read")
          } else {
            // The sites of the stores brought in (not those left out); none when none of their cookies came in.
            summary.cookies = result.imported > 0 ? (sites ?? 0) : 0
            summary.succeeded.insert(.cookies)
          }
          NSLog("SigmaOS import: logins %@", result.description)
        } else {
          summary.failures[.cookies] = .unreadable("No engine to keep SigmaOS's logins")
        }
        flow.handle(.read(.cookies, count: summary.cookies))
      }

      // Saved passwords: Touch ID, then the helper, then Dew's passwords (ones already saved here are kept).
      if types.contains(.passwords), !stopped(.passwords) {
        flow.progress?.current = .passwords
        flow.activePrompt = .touchID
        flow.promptLog.append(.touchID)
        flow.progress?.phase = .waitingForTouchID
        let outcome = await bringOverSigmaOSPasswords?() ?? .failed
        flow.activePrompt = nil
        flow.progress?.phase = .reading
        switch outcome {
        case .brought(let count):
          summary.passwords = count
          summary.succeeded.insert(.passwords)
        case .declined: summary.failures[.passwords] = .keychainDenied
        case .failed: summary.failures[.passwords] = .unreadable("SigmaOS's passwords couldn't be read")
        }
        flow.handle(.read(.passwords, count: summary.passwords))
      }
      await finished(summary, flow: flow, modalID: modalID)
    }
  }
}

/// No SigmaOS account source to bring one over (it went while the import started).
private struct SigmaOSAccountMissing: Error {}
