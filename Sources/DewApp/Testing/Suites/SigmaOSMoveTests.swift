#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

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
      // A test run doesn't offer it unless it asks (`DewBackend.offersSigmaOSData`).
      let oldOffers = backend.offersSigmaOSData
      backend.offersSigmaOSData = true
      var dataImports = 0
      var dataImported = false
      backend.sigmaOSInstalled = { true }
      backend.sigmaOSDataImported = { dataImported }
      backend.importSigmaOSData = { dataImports += 1 }
      app.defaults.removeObject(forKey: SigmaOSOffer.shownDefaultsKey)
      defer {
        backend.offersSigmaOSData = oldOffers
        backend.sigmaOSInstalled = oldInstalled
        backend.sigmaOSDataImported = oldImported
        backend.importSigmaOSData = oldImport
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
  }
}
