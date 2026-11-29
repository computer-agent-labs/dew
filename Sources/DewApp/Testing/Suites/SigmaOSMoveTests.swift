#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import GRDB

/// Bringing SigmaOS over, against the mock: a new account with SigmaOS on this Mac is offered its data once. Tests never
/// read the installed SigmaOS: its container and its import are stood in for here.
extension DewAccountSuites {
  func addSigmaOSMoveTests(_ s: E2ESuite) {
    let ui: Set<E2ERequirement> = [.fixtures, .shellDriver]

    s.test("a new account with SigmaOS on this Mac is offered its data once; Not now leaves it in Settings", requires: ui) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      let oldInstalled = backend.sigmaOSInstalled
      let oldImported = backend.sigmaOSDataImported
      let oldImport = backend.importSigmaOSData
      let oldAllow = backend.allowReadingSigmaOS
      // A test run doesn't offer it unless it asks (`DewBackend.offersSigmaOSData`).
      let oldOffers = backend.offersSigmaOSData
      backend.offersSigmaOSData = true
      var dataImports = 0
      var dataImported = false
      backend.sigmaOSInstalled = { true }
      backend.sigmaOSDataImported = { dataImported }
      backend.importSigmaOSData = { dataImports += 1 }
      backend.allowReadingSigmaOS = { true }
      app.defaults.removeObject(forKey: SigmaOSOffer.shownDefaultsKey)
      defer {
        backend.offersSigmaOSData = oldOffers
        backend.sigmaOSInstalled = oldInstalled
        backend.sigmaOSDataImported = oldImported
        backend.importSigmaOSData = oldImport
        backend.allowReadingSigmaOS = oldAllow
        env.modals.dismiss()
        backend.account.logOut()
      }

      // A new account: the sign-in, then "How should we call you?", then the offer.
      try await E2EDew.signIn(ctx, email: "offer@example.com", name: "Offer", newAccount: true)
      try await ctx.waitUntil("the offer shows", timeout: 5) {
        if case .sensitiveOperation(let op) = env.modals.modal { return op.title == SigmaOSOffer.title }
        return false
      }
      await ctx.sleep(0.4)
      ctx.capture(w, "sigmaos-offer")
      guard case .sensitiveOperation(let offer) = env.modals.modal else { _ = ctx.expect(false, "the offer is up"); return }
      ctx.expectEqual(offer.message, "Your workspaces, pages, history and logins from SigmaOS on this Mac.", "what comes")
      ctx.expectEqual(offer.buttons.map(\.title), ["Bring it over", "Not now"], "a clear, skippable prompt")
      try ctx.unwrap(offer.buttons.first { $0.title == "Not now" }, "Not now").action()
      ctx.expect(env.modals.modal == nil, "Not now closes it")
      ctx.expectEqual(dataImports, 0, "and brings nothing")

      // Once per profile: signing in again doesn't ask again.
      try await E2EDew.signIn(ctx, email: "offer@example.com", name: "Offer")
      await ctx.sleep(0.8)
      ctx.expect(env.modals.modal == nil, "not offered a second time")

      // Settings › Account keeps it: one click brings both halves.
      env.modals.present(.accountPreferences(.account))
      _ = try await ctx.visibleControl("account.importSigmaOS", in: w, "Bring over your SigmaOS data")
      await ctx.sleep(0.3)
      ctx.capture(w, "account-sigmaos-row")
      await backend.bringOverSigmaOS()
      ctx.expectEqual(dataImports, 1, "the data import ran")
      ctx.expectEqual(backend.account.profile?.name, "Offer", "a name given in Dew is kept")
      ctx.expect(DewExtras.core?.sigmaOSProfileWanted(backend) != true, "the profile came over")
      dataImported = true
      env.modals.dismiss()
      try await ctx.waitUntil("Settings closed", timeout: 3) { E2EViewFrames.frame("account.name", in: w) == nil }
      env.modals.present(.accountPreferences(.account))
      _ = try await ctx.visibleControl("account.name", in: w, "the account's name")
      await ctx.sleep(0.3)
      ctx.expect(E2EViewFrames.frame("account.importSigmaOS", in: w) == nil, "nothing left to bring over: the row goes")
      await ctx.sleep(0.3)
      ctx.capture(w, "account-sigmaos-brought-over")
    }

    s.test("SigmaOS's folder kept by macOS: Bring it over asks once to Authorize its Data folder, with no file to pick; closed, nothing more",
           requires: ui) { ctx in
      let backend = try E2EDew.backend(ctx)
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      // A fixture home with SigmaOS's container: a store that's a database but not SigmaOS's, with its sidecars.
      let fm = FileManager.default
      let home = fm.temporaryDirectory.appendingPathComponent("dew-e2e-sigmaos-\(UUID().uuidString)")
      let data = home.appendingPathComponent("Library/Containers/\(LegacyStoreLocator.releaseBundleID)/Data")
      let folder = data.appendingPathComponent("Library/Application Support/SigmaOS")
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      let store = folder.appendingPathComponent("Model.sqlite")
      var configuration = Configuration()
      configuration.journalMode = .wal
      let queue = try DatabaseQueue(path: store.path, configuration: configuration)
      try await queue.write { try $0.execute(sql: "CREATE TABLE Z_METADATA (Z_VERSION INTEGER)") }
      let old = (LegacyImportFlow.home, LegacyImportFlow.canList, LegacyImportFlow.authorizeFolder)
      let oldInstalled = backend.sigmaOSInstalled
      defer {
        (LegacyImportFlow.home, LegacyImportFlow.canList, LegacyImportFlow.authorizeFolder) = old
        backend.sigmaOSInstalled = oldInstalled
        try? queue.close()
        try? fm.removeItem(at: home)
        app.toasts.clearAll()
      }
      // macOS keeps the folder until it's authorized: here, a mark the scripted panel leaves in it.
      var asked: [(folder: String, line: String)] = []
      var choosesAuthorize = false
      LegacyImportFlow.home = home
      LegacyImportFlow.canList = { FileManager.default.fileExists(atPath: $0.appendingPathComponent(".authorized").path) }
      LegacyImportFlow.authorizeFolder = { folder, prompt in
        asked.append((folder.standardizedFileURL.path, prompt.line))
        if choosesAuthorize { try? Data().write(to: folder.appendingPathComponent(".authorized")) }
        return choosesAuthorize
      }
      backend.sigmaOSInstalled = { true }
      backend.account.logOut()
      app.toasts.clearAll()
      @MainActor func failures() -> [Toast] { app.toasts.toasts.filter { $0.iconColorRole == .failure } }

      await backend.bringOverSigmaOS()
      ctx.expectEqual(asked.map(\.folder), [data.standardizedFileURL.path], "one panel, on the container's Data folder (not a file, not the container)")
      ctx.expectEqual(asked.first?.line, "Click **Authorize** to import from SigmaOS", "the panel's guide line")
      ctx.expect(!NSApp.windows.contains { $0 is NSOpenPanel && $0.isVisible }, "no file picker")
      ctx.expect(failures().isEmpty, "closed: nothing read, no error")

      choosesAuthorize = true
      await backend.bringOverSigmaOS()
      ctx.expectEqual(asked.count, 2, "asked again, once")
      // Past macOS: the store and its sidecars copied and read (it isn't SigmaOS's, so the import says so).
      ctx.expectEqual(failures().map(\.text), ["That file isn't SigmaOS's data."], "the store was read")

      app.toasts.clearAll()
      await backend.bringOverSigmaOS()
      ctx.expectEqual(asked.count, 2, "Dew may read it now: no panel")
    }
  }
}
