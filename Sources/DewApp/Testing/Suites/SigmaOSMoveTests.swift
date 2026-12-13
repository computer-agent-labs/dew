#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// SigmaOS's data after setup: nothing asks for it, and Settings has no row for it (setup's import step and File ›
/// Import from Browser bring it over). Tests never read the installed SigmaOS.
extension DewAccountSuites {
  func addSigmaOSMoveTests(_ s: E2ESuite) {
    let ui: Set<E2ERequirement> = [.fixtures, .shellDriver]

    s.test("SigmaOS's data after setup: nothing asks after a new or returning account's sign-in, and Settings › Account has no SigmaOS row",
           requires: ui) { ctx in
      try await E2EDew.resetMock(ctx)
      let backend = try E2EDew.backend(ctx)
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap(E2EDew.app, "app")
      let env = try ctx.unwrap(app.commandSystem?.env, "commands")
      // A test run doesn't offer SigmaOS's data unless it asks (`DewBackend.offersSigmaOSData`).
      let oldOffers = backend.offersSigmaOSData
      backend.offersSigmaOSData = true
      defer {
        backend.offersSigmaOSData = oldOffers
        env.modals.dismiss()
        backend.account.logOut()
      }
      // Nothing asks: not a new account's sign-in, not a returning one's that skipped setup. Setup's import step and
      // File › Import from Browser are where SigmaOS's data comes over.
      for (name, newAccount) in [("a new account", true), ("a returning account", false)] {
        try await E2EDew.signIn(ctx, email: "offer@example.com", name: "Offer", newAccount: newAccount)
        let asked = await ctx.poll(timeout: 1.5) { env.modals.modal != nil }
        ctx.expect(!asked, "no question after \(name)'s sign-in", "\(String(describing: env.modals.modal))")
        backend.account.logOut()
      }
      try await E2EDew.signIn(ctx, email: "offer@example.com", name: "Offer")

      env.modals.present(.accountPreferences(.account))
      _ = try await ctx.visibleControl("preferences.sync.tile.Cookies", in: w, "Account's Sync")
      ctx.expect(E2EViewFrames.frame("account.importSigmaOS", in: w) == nil, "no SigmaOS row")
      await ctx.sleep(0.3)
      ctx.capture(w, "account-no-sigmaos-row")
    }

    // Without SigmaOS here, in Dew's own build: its server isn't asked.
    s.addTests(at: "sigmaOSMove.withoutSigmaOS")
  }
}
