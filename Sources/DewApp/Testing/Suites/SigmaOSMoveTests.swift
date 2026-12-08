#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import GRDB

/// Bringing SigmaOS over from this Mac. Tests never read the installed SigmaOS: its container and its import are stood
/// in for here.
extension DewAccountSuites {
  func addSigmaOSMoveTests(_ s: E2ESuite) {
    let ui: Set<E2ERequirement> = [.fixtures, .shellDriver]

    s.test("SigmaOS on this Mac: no \"Bring over your SigmaOS data?\" after setup or after a sign-in that skipped it; Settings › Account keeps it",
           requires: ui) { ctx in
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
      backend.sigmaOSInstalled = { true }
      backend.sigmaOSDataImported = { false }
      backend.importSigmaOSData = { dataImports += 1 }
      backend.allowReadingSigmaOS = { true }
      defer {
        backend.offersSigmaOSData = oldOffers
        backend.sigmaOSInstalled = oldInstalled
        backend.sigmaOSDataImported = oldImported
        backend.importSigmaOSData = oldImport
        backend.allowReadingSigmaOS = oldAllow
        env.modals.dismiss()
        backend.account.logOut()
      }
      // SigmaOS here with all of it left, and nothing asks: not a new account's sign-in, not a returning one's that
      // skipped setup. Setup's import step is the only place it's offered.
      for (name, newAccount) in [("a new account", true), ("a returning account", false)] {
        try await E2EDew.signIn(ctx, email: "offer@example.com", name: "Offer", newAccount: newAccount)
        let asked = await ctx.poll(timeout: 1.5) { env.modals.modal != nil }
        ctx.expect(!asked, "no question after \(name)'s sign-in", "\(String(describing: env.modals.modal))")
        backend.account.logOut()
      }
      try await E2EDew.signIn(ctx, email: "offer@example.com", name: "Offer")
      ctx.capture(w, "sigmaos-no-offer-after-sign-in")
      ctx.expectEqual(dataImports, 0, "nothing brought by itself")

      // Settings › Account keeps it.
      env.modals.present(.accountPreferences(.account))
      _ = try await ctx.visibleControl("account.importSigmaOS", in: w, "Bring over your SigmaOS data")
      await ctx.sleep(0.3)
      ctx.capture(w, "account-sigmaos-row")
    }

    // Bring it over in Settings › Account with the SigmaOS account's half, in Dew's own build.
    s.addTests(at: "sigmaOSMove.offer")

    s.test("SigmaOS's folder kept by macOS: Bring it over asks once to Authorize its Data folder, with no file to pick; closed, nothing more",
           requires: ui) { ctx in
      let backend = try E2EDew.backend(ctx)
      _ = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      // A fixture home with SigmaOS's container: a store that's a database but not SigmaOS's, with its sidecars.
      let fm = FileManager.default
      let home = fm.temporaryDirectory.appendingPathComponent("dew-e2e-sigmaos-\(UUID().uuidString)")
      let data = home.appendingPathComponent("Library/Containers/\(SigmaOSStoreLocator.releaseBundleID)/Data")
      let folder = data.appendingPathComponent("Library/Application Support/SigmaOS")
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      let store = folder.appendingPathComponent("Model.sqlite")
      var configuration = Configuration()
      configuration.journalMode = .wal
      let queue = try DatabaseQueue(path: store.path, configuration: configuration)
      try await queue.write { try $0.execute(sql: "CREATE TABLE Z_METADATA (Z_VERSION INTEGER)") }
      let old = (SigmaOSImportFlow.home, SigmaOSImportFlow.canList, SigmaOSImportFlow.authorizeFolder)
      let oldInstalled = backend.sigmaOSInstalled
      defer {
        (SigmaOSImportFlow.home, SigmaOSImportFlow.canList, SigmaOSImportFlow.authorizeFolder) = old
        backend.sigmaOSInstalled = oldInstalled
        try? queue.close()
        try? fm.removeItem(at: home)
        app.toasts.clearAll()
      }
      // macOS keeps the folder until it's authorized: here, a mark the scripted panel leaves in it.
      var asked: [(folder: String, line: String)] = []
      var choosesAuthorize = false
      SigmaOSImportFlow.home = home
      SigmaOSImportFlow.canList = { FileManager.default.fileExists(atPath: $0.appendingPathComponent(".authorized").path) }
      SigmaOSImportFlow.authorizeFolder = { folder, prompt in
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

    // Without SigmaOS here, in Dew's own build: its server isn't asked.
    s.addTests(at: "sigmaOSMove.withoutSigmaOS")
  }
}
