#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Encrypted sync on by default, against the mock server: an
/// existing account's nudge (held back by an older Mac, Not now), Settings › Account › Sync's Turn on with its dialog
/// naming the older Mac, an agent's Turn on refused, the row going to On; and a new account that starts on. Light and
/// dark captures. Never in a private run.
final class DewEncryptionOnSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("encryption-on") { s in
      s.summary = "Encrypted sync on by default: the nudge, Settings' Turn on and its dialog, a new account — mock server"
      s.test("an existing account: the nudge waits for an older Mac, Not now, then Settings' Turn on seals the account",
             timeout: 150, requires: [.fixtures, .shellDriver]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        let (_, w) = try await ctx.shell()
        try await PixelScreen.moveToTwoX(w, ctx)
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        let modals = try ctx.unwrap(app.commandSystem?.env.modals, "modals")
        // Made while the rollout is `manual`: an account from before, off.
        let email = "encryption-on@example.com"
        try await E2EDew.signIn(ctx, email: email)
        let savedAutoSync = sync.autoSync
        let previousScheme = app.colorScheme
        ctx.onCleanup {
          modals.dismiss()
          sync.setAutoSync(savedAutoSync, showNotification: false)
          app.colorScheme = previousScheme
          EncryptionOffer.forgetNudge(live: live, defaults: app.defaults)
          RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
          app.encryptionNudgeChanged += 1
        }
        // The recovery code's nudge would take the card's place once the account is sealed: not this test's.
        RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
        EncryptionOffer.forgetNudge(live: live, defaults: app.defaults)
        @MainActor func click(_ id: String) async throws {
          let f = try await ctx.visibleControl(id, in: w, id)
          await E2EInput.click(at: NSPoint(x: f.midX, y: f.midY), in: w)
        }
        @MainActor func shoot(_ name: String) async {
          await ctx.sleep(0.4)
          ctx.capture(w, name)
          app.colorScheme = .dark
          await ctx.sleep(0.8)
          ctx.capture(w, name + "-dark")
          app.colorScheme = previousScheme
          await ctx.sleep(0.5)
        }
        @MainActor func olderMac(sealing: Bool) async throws {
          let seen = Date().addingTimeInterval(-2 * 86_400).timeIntervalSince1970 * 1000
          try await E2EDew.mock(ctx, "POST", "/__mock/sync-device", body: ["email": email, "deviceId": "e2e-older-mac", "sealing": sealing, "seenAt": seen])
          await live.refreshEncryption()
        }

        // 1. The rollout at `nudge`, with a Mac on an older Dew: offered in Settings, but no card yet.
        try await E2EDew.mock(ctx, "POST", "/__mock/encrypted-sync-rollout", body: ["stage": "nudge"])
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the server asked", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return live.encryption?.offer == true
        }
        try await olderMac(sealing: false)
        ctx.expect(live.encryption?.olderMacs.count == 1 && live.encryption?.nudge == false, "an older Mac holds the nudge back")
        // (The first answer, before the older Mac was planted, may have shown it: it goes.)
        try await ctx.waitUntil("no card", timeout: 3) { !app.showsEncryptionNudge && E2EViewFrames.frame("sidebar.encryptionNudge", in: w) == nil }

        // 2. It updates: the card. Not now takes it away.
        try await olderMac(sealing: true)
        _ = try await ctx.visibleControl("sidebar.encryptionNudge", in: w, "the nudge")
        await shoot("encryption-nudge")
        try await click("sidebar.encryptionNudge.close")
        try await ctx.waitUntil("the card went", timeout: 5) {
          !app.showsEncryptionNudge && E2EViewFrames.frame("sidebar.encryptionNudge", in: w) == nil
        }

        // 3. Settings › Account › Sync: the row, then its dialog over Settings, with the older Mac's line.
        try await olderMac(sealing: false)
        modals.present(.accountPreferences(.account))
        _ = try await ctx.visibleControl("preferences.sync.encryption", in: w, "the row's Turn on")
        await shoot("encryption-settings-off")
        try await click("preferences.sync.encryption")
        try await ctx.waitUntil("the dialog", timeout: 10) { E2EViewFrames.frame("modal.button.\(EncryptionOffer.turnOn)", in: w) != nil }
        ctx.expect(modals.modal == .accountPreferences(.account), "over Settings, which stays")
        let message = app.encryptionOperation(from: "settings").message
        ctx.expect(message.contains("runs an older Dew"), "it names the older Mac", message)
        await shoot("encryption-dialog")

        // 4. An agent's Turn on is refused, and the account stays off.
        await AgentInput.during {
          app.encryptionOperation(from: "settings").buttons.first { $0.title == EncryptionOffer.turnOn }?.action()
        }
        ctx.expect(AgentInput.refused == EncryptionOffer.agentRefusal, "an agent's Turn on is refused", AgentInput.refused ?? "")
        AgentInput.refused = nil
        ctx.expectEqual(try await E2EDew.mock(ctx, "GET", "/__mock/state")["users"][email]["encryptedSync"].bool, nil, "still off")

        // 5. The person's: on, the key made here, everything sealed; the row reads On.
        let confirm = try ctx.unwrap(E2EViewFrames.frame("modal.button.\(EncryptionOffer.turnOn)", in: w), "Turn on")
        await E2EInput.click(at: NSPoint(x: confirm.midX, y: confirm.midY), in: w)
        try await ctx.waitUntil("on, sealed by this Mac", timeout: 60, poll: 0.3) {
          await live.syncNow()
          return live.encryptionOn && live.hasHistoryKey && !live.encrypting && live.accountKeyID != nil
        }
        let users = try await E2EDew.mock(ctx, "GET", "/__mock/state")["users"]
        ctx.expectEqual(users[email]["encryptedSync"].bool, true, "the account is on")
        let records = try await E2EDew.mock(ctx, "GET", "/__mock/records?email=\(email)")["records"].array ?? []
        let workspaces = records.filter { $0["collection"].string == "workspace" && $0["deleted"].bool != true }
        ctx.expect(!workspaces.isEmpty && workspaces.allSatisfy { ($0["fields"]["title"].string ?? "e1.").hasPrefix("e1.") },
                   "the workspaces went up sealed")
        ctx.expect(EncryptionOffer.row(live) == .on, "the row reads On")
        // The recovery code's nudge follows, as it does once an account is sealed: not this test's shot.
        RecoveryCodeNudge.notNow(live: live, defaults: app.defaults)
        RecoveryCodeNudge.notNow(live: live, defaults: app.defaults)
        app.recoveryNudgeChanged += 1
        try await ctx.waitUntil("the recovery code card went", timeout: 3) { E2EViewFrames.frame("sidebar.recoveryNudge", in: w) == nil }
        modals.present(.accountPreferences(.account))
        _ = try await ctx.visibleControl("preferences.sync.recoveryCode", in: w, "the Recovery code row under it")
        ctx.expect(E2EViewFrames.frame("preferences.sync.encryption", in: w) == nil, "no Turn on any more")
        await shoot("encryption-settings-on")
        ctx.expect(!app.showsEncryptionNudge, "no nudge once it's on")
      }

      s.test("both footer cards clear the sidebar's bottom row, in the sidebar people have and in Classic sidebar",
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
          EncryptionOffer.forgetNudge(live: live, defaults: app.defaults)
          RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
          app.encryptionNudgeChanged += 1
          app.recoveryNudgeChanged += 1
        }
        EncryptionOffer.forgetNudge(live: live, defaults: app.defaults)
        RecoveryCodeNudge.forget(live: live, defaults: app.defaults)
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
        @MainActor func clears(_ card: String, _ layout: String) async throws {
          _ = try await ctx.visibleControl(card, in: w, "\(card) in \(layout)")
          await ctx.sleep(0.6)
          let f = try ctx.unwrap(E2EViewFrames.frame(card, in: w), card)
          let ids = ["sidebar.create", "sidebar.allWorkspaces"] + E2EViewFrames.ids(prefix: "sidebar.bottomWorkspace.", in: w)
          for b in ids.compactMap({ E2EViewFrames.visibleFrame($0, in: w) }) where b.width > 0 && b.height > 0 {
            ctx.expect(!f.intersects(b), "\(layout): \(card) clears the bottom row", "card \(NSStringFromRect(f)) button \(NSStringFromRect(b))")
          }
        }

        // The encryption card, in the sidebar people have, then in Classic sidebar.
        try await E2EDew.mock(ctx, "POST", "/__mock/encrypted-sync-rollout", body: ["stage": "nudge"])
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the nudge", timeout: 30, poll: 0.3) {
          await live.syncNow()
          return app.showsEncryptionNudge
        }
        try await clears("sidebar.encryptionNudge", "the sidebar people have")
        await shoot("encryption-nudge-default")
        await ctx.classicSidebarOn()
        try await clears("sidebar.encryptionNudge", "Classic sidebar")
        await shoot("encryption-nudge-classic")

        // On: the recovery code card takes its place, in Classic sidebar, then in the sidebar people have.
        try await live.turnOnEncryption()
        try await ctx.waitUntil("the recovery code card", timeout: 60, poll: 0.3) {
          await live.syncNow()
          return app.showsRecoveryNudge
        }
        try await clears("sidebar.recoveryNudge", "Classic sidebar")
        await shoot("recovery-nudge-classic")
        app.setBoolPreference(.classicSidebar, false)
        await E2EInput.settle(0.3)
        try await clears("sidebar.recoveryNudge", "the sidebar people have")
        await shoot("recovery-nudge-default")
      }

      s.test("a new account starts on: its first Mac makes the key without asking", timeout: 90,
             requires: [.fixtures, .shellDriver]) { ctx in
        try DewSyncSuites.refusePrivateRun(ctx)
        try await E2EDew.resetMock(ctx)
        _ = try await ctx.shell()
        let app = try ctx.unwrap(E2EDew.app, "app")
        let backend = try E2EDew.backend(ctx)
        let sync = try ctx.unwrap(backend.sync, "cloud sync")
        let live = try ctx.unwrap(app.liveSync, "live sync")
        try await E2EDew.mock(ctx, "POST", "/__mock/encrypted-sync-rollout", body: ["stage": "new"])
        let email = "encryption-new@example.com"
        try await E2EDew.signIn(ctx, email: email, newAccount: true)
        let savedAutoSync = sync.autoSync
        ctx.onCleanup { sync.setAutoSync(savedAutoSync, showNotification: false) }
        sync.setAutoSync([.session], showNotification: false)
        try await ctx.waitUntil("the account's key made here", timeout: 60, poll: 0.3) {
          await live.syncNow()
          return live.serverSeals && live.hasHistoryKey && live.accountKeyID != nil
        }
        ctx.expect(app.commandSystem?.env.modals.modal == nil, "nothing asked")
        ctx.expect(EncryptionOffer.row(live) != .off, "no Turn on")
      }
    }]
  }
}
