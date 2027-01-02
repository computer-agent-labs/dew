#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Encrypted sync on by default, against the mock server: an account the server has on is sealed by its first Mac with
/// nothing asked, and Settings › Account › Sync says it's on; the recovery code's card clears the sidebar's bottom row.
/// Light and dark captures. Never in a private run.
final class DewEncryptionOnSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("encryption-on") { s in
      s.summary = "Encrypted sync on by default: the first Mac seals the account, Settings says On, the recovery code card — mock server"
      s.test("an account that's on: its first Mac makes the key and seals everything without asking, and Settings says On",
             timeout: 120, requires: [.fixtures, .shellDriver]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        try await PixelScreen.moveToTwoX(w, ctx)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let modals = try ctx.unwrap(app.commandSystem?.env.modals, "modals")
        let email = "encryption-on@example.com"
        try await E2EDew.signIn(ctx, email: email, newAccount: true)
        let savedAutoSync = sync.autoSync
        let previousScheme = app.colorScheme
        ctx.onCleanup {
          modals.dismiss()
          sync.setAutoSync(savedAutoSync, showNotification: false)
          app.colorScheme = previousScheme
          RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
          app.recoveryNudgeChanged += 1
        }

        // As the server makes every new account.
        try await E2EDew.mock(ctx, "POST", "/__mock/encrypted-sync", body: ["email": email, "on": true])
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("on, sealed by this Mac", timeout: 60, poll: 0.3) {
          await live.syncNow()
          return live.serverSeals && live.hasHistoryKey && !live.encrypting && live.accountKeyID != nil
        }
        ctx.expect(modals.modal == nil, "nothing asked")
        let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
        let workspaces = records.filter { $0["collection"].string == "workspace" && $0["deleted"].bool != true }
        ctx.expect(!workspaces.isEmpty && workspaces.allSatisfy { ($0["fields"]["title"].string ?? "e1.").hasPrefix("e1.") },
                   "the workspaces went up sealed")

        ctx.expect(EncryptionRow.row(live) == .on, "the row reads On")
        modals.present(.accountPreferences(.account))
        _ = try await ctx.visibleControl("preferences.sync.recoveryCode", in: w, "the Recovery code row under it")
        await ctx.sleep(0.4)
        ctx.capture(w, "encryption-settings-on")
        app.colorScheme = .dark
        await ctx.sleep(0.8)
        ctx.capture(w, "encryption-settings-on-dark")
      }

      s.test("the recovery code card clears the sidebar's bottom row, in the sidebar people have and in Classic sidebar",
             timeout: 150, requires: [.fixtures, .shellDriver]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        try await PixelScreen.moveToTwoX(w, ctx)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let email = "encryption-cards@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let savedAutoSync = sync.autoSync
        let previousScheme = app.colorScheme
        ctx.onCleanup {
          sync.setAutoSync(savedAutoSync, showNotification: false)
          app.colorScheme = previousScheme
          RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
          app.recoveryNudgeChanged += 1
        }
        @MainActor func shoot(_ name: String) async {
          await ctx.sleep(0.6)
          ctx.capture(w, name)
          app.colorScheme = .dark
          await ctx.sleep(0.8)
          ctx.capture(w, name + "-dark")
          app.colorScheme = previousScheme
          await ctx.sleep(0.5)
        }
        /// The card shows, settled, and no button of the sidebar's bottom row is under it.
        @MainActor func clears(_ layout: String) async throws {
          let card = "sidebar.recoveryNudge"
          _ = try await ctx.visibleControl(card, in: w, "\(card) in \(layout)")
          await ctx.sleep(0.6)
          let f = try ctx.unwrap(E2EViewFrames.frame(card, in: w), card)
          let ids = ["sidebar.create", "sidebar.allWorkspaces"] + E2EViewFrames.ids(prefix: "sidebar.bottomWorkspace.", in: w)
          for b in ids.compactMap({ E2EViewFrames.visibleFrame($0, in: w) }) where b.width > 0 && b.height > 0 {
            ctx.expect(!f.intersects(b), "\(layout): \(card) clears the bottom row", "card \(NSStringFromRect(f)) button \(NSStringFromRect(b))")
          }
        }

        try await E2EDew.mock(ctx, "POST", "/__mock/encrypted-sync", body: ["email": email, "on": true])
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the recovery code card", timeout: 60, poll: 0.3) {
          await live.syncNow()
          return app.showsRecoveryNudge
        }
        try await clears("the sidebar people have")
        await shoot("recovery-nudge-default")
        await ctx.classicSidebarOn()
        try await clears("Classic sidebar")
        await shoot("recovery-nudge-classic")
      }
    }]
  }
}
