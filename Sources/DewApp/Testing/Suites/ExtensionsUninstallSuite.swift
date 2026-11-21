import AppKit
import DewCore
import DewEngine

/// The bug this guards: Dashlane, the default password manager, couldn't be uninstalled ("Change password manager?
/// … you can't disable Dashlane", then only a chooser). Chosen again in Settings › Passwords and installed from the Web
/// Store, its title-row icon was a puzzle piece that did nothing.
///
/// Real shell, real engine, the Chrome Web Store (network): uninstall the default password manager the way the
/// manager's Uninstall does, then pick it again the way Settings › Passwords does: Dew installs it by itself, with no
/// store page. Once from a workspace on its own profile (the install goes into Personal, and Dew's
/// sync copies it into that profile), once from a Personal workspace. Explicit only (network; it uninstalls and
/// reinstalls the profile's Dashlane):
/// `scripts/run-e2e.sh extensions --profile <snapshot>`.
final class ExtensionsUninstallSuites: E2ESuiteProvider {
  static let dashlane = "fdjamakpfbbddfjaooikfcpapjohcfmg"

  override func suites() -> [E2ESuite] {
    [E2ESuite("extensions", explicitOnly: true) { s in
      s.summary = "Uninstall the default password manager, then install it again from Settings › Passwords (Web Store)."
      let req: Set<E2ERequirement> = [.shellDriver, .commandDriver, .realEngine, .fixtures]

      s.test("default password manager: uninstalls after a question, Dew Keychain takes over; picked again in Settings it installs with its own icon and opens its popup, from another profile's workspace and from Personal",
             timeout: 900, requires: req) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let system = try ctx.unwrap(app.commandSystem, "command system")
        let extensions = try ctx.unwrap(system.extensions, "extensions system")
        let model = extensions.model
        let env = system.env
        let id = Self.dashlane
        let team = app.actions.createProfile(name: "E2E Uninstall \(Int.random(in: 1000...9999))")
        // A pick installs its extension by itself, as for a user (off under automation: `installsDefaultExtensions`).
        extensions.installsDefaultExtensions = true
        ctx.onCleanup {
          extensions.installsDefaultExtensions = false
          env.modals.dismiss()
          app.actions.deleteProfile(team.id)
        }

        /// A workspace on `profile` (nil: Personal) showing a loaded fixture page.
        @MainActor func open(_ title: String, on profile: BrowserProfile?) async throws -> E2ETree {
          let tree = try await ctx.workspace(d, title, tree: [("p", [])], urls: [try ctx.fixture("/nav/a.html")])
          ctx.onCleanup { await d.e2eDeleteWorkspace(id: tree.ws) }
          let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
          let tab = try ctx.unwrap(UUID(uuidString: tree["p"]).flatMap { app.library.tab(withID: $0) }, "tab")
          try await ctx.clickRow(d, w, tree["p"])
          if let profile { app.actions.setProfile(profile.id, for: ws) }
          let kind = profile?.engineProfile ?? .shared
          try await ctx.waitUntil("\(title): a browser in its profile, loaded", timeout: 15) {
            app.runtime.browser(for: tab)?.profile == kind && tab.liveState.loadState == .loaded(nil)
          }
          return tree
        }

        @MainActor func inChrome() async -> Bool {
          await ctx.engine.extensions.refresh()
          return ctx.engine.extensions.installed.contains { $0.id == id }
        }

        @MainActor func describe(_ ws: UUID) -> String {
          guard let info = model.info(id) else { return "not installed" }
          return "\(info.version) icon=\(info.iconPNG?.count ?? 0) B popup=\(info.hasPopup) enabled=\(info.isEnabled) "
            + "scope=\(model.scope(of: id, in: ws)) pinned=\(model.isPinned(id, in: ws)) default=\(extensions.currentPasswordManager == id)"
        }

        /// What Settings › Passwords does: Dashlane picked there installs in the background, with no store page and no
        /// prompt (`DefaultExtensionInstalls`); then the title row: Dashlane's own icon, and a click opens its popup.
        @MainActor func installFromSettings(in tree: E2ETree, _ label: String) async throws {
          let ws = try ctx.unwrap(UUID(uuidString: tree.ws), "workspace id")
          env.modals.dismiss()
          try await ctx.waitUntil("\(label): its workspace is current", timeout: 10, poll: 0.3) {
            if env.context.currentWorkspaceID != ws { await d.e2eSelectWorkspace(id: tree.ws) }
            return env.context.currentWorkspaceID == ws
          }
          try await ctx.waitUntil("\(label): its workspace is shown", timeout: 5) { await ctx.rowFrame(d, tree["p"]) != nil }
          try await ctx.clickRow(d, w, tree["p"])
          try await ctx.step("\(label): pick Dashlane in Settings › Passwords; it installs from the Web Store by itself") {
            // Settings › Passwords open, Dashlane picked there (its picker sets it through this).
            env.modals.present(.accountPreferences(.passwordManager))
            await ctx.sleep(0.8)
            extensions.setDefaultPasswordManager(id)
            let landed = await ctx.poll(timeout: 180, interval: 0.25) {
              model.info(id) != nil && extensions.currentPasswordManager == id
            }
            try ctx.require(landed, "Dew lists it, the default",
                            "installed=\(model.info(id) != nil) default=\(extensions.currentPasswordManager) "
                              + "install=\(extensions.defaultInstallers[id].map { "\($0.state)" } ?? "none")")
            // (Dashlane opens its own sign-in page once it's in: no page count.)
            ctx.expect(env.context.webStoreTabID(for: id) == nil, "\(label): no store page")
            ctx.capture(w, "\(label)-installed")
            env.modals.dismiss()
          }
          ctx.log("\(label): listed: \(describe(ws))")
          // What the title row shows while Dashlane opens its own sign-in page: every second for 10 s.
          @MainActor func titleRow() -> String {
            let ghost = E2EViewFrames.frame("extension.newGhost.\(tree.ws).\(id)", in: w) != nil
            let pinned = E2EViewFrames.frame("extension.pinned.\(tree.ws).\(id)", in: w) != nil
            return "ghost=\(ghost) pinnedIcon=\(pinned) new=\(model.newlyInstalledID == id) engineIcon=\(model.info(id)?.iconPNG?.count ?? 0) B"
          }
          for second in 1...10 {
            await ctx.sleep(1)
            ctx.log("\(label): +\(second) s: \(describe(ws)) | \(titleRow()) | modal=\(env.modals.modal.map { "\($0)".prefix(40) } ?? "none")")
            if second == 1 || second == 10 { ctx.capture(w, "\(label)-after-\(second)s") }
          }
          let info = try ctx.unwrap(model.info(id), "\(label): installed")
          ctx.expectEqual(extensions.currentPasswordManager, id, "\(label): the default password manager")
          ctx.expectEqual(model.scope(of: id, in: ws), .global, "\(label): active everywhere")
          ctx.expect(model.isPinned(id, in: ws), "\(label): pinned to the title row")
          ctx.expect(extensions.icon(id) != nil, "\(label): its own icon (not the puzzle piece)", "iconPNG=\(info.iconPNG?.count ?? 0) B")
          ctx.expect(info.hasPopup && info.isEnabled, "\(label): enabled, with its popup", describe(ws))
          // Back on the workspace's page (the store page took the front), then a click on the icon the title row shows (the
          // pinned one, or the "New extension!" ghost if that's what's there).
          env.modals.dismiss()
          try await ctx.clickRow(d, w, tree["p"])
          let pinnedID = "extension.pinned.\(tree.ws).\(id)", ghostID = "extension.newGhost.\(tree.ws).\(id)"
          try await ctx.waitUntil("\(label): its title-row icon", timeout: 5) {
            E2EViewFrames.frame(pinnedID, in: w) != nil || E2EViewFrames.frame(ghostID, in: w) != nil
          }
          ctx.log("\(label): clicking: \(titleRow())")
          ctx.capture(w, "\(label)-title-row")
          if ctx.canUseRealInput(w) {
            // The ⋯ comes in while the title is hovered and the pinned icons move over for it (2026-11-10): the
            // pointer goes onto the icon first, then the click goes where the icon is once the ⋯ is in (clicked where it
            // was before the hover, it lands on the ⋯).
            let before = try ctx.unwrap(E2EViewFrames.frame(pinnedID, in: w) ?? E2EViewFrames.frame(ghostID, in: w), "title-row icon frame")
            await E2EInput.hover(to: NSPoint(x: before.midX, y: before.midY), in: w)
            for _ in 0..<50 {
              if let more = E2EViewFrames.frame("workspaceTitle.more", in: w),
                 let icon = E2EViewFrames.frame(pinnedID, in: w) ?? E2EViewFrames.frame(ghostID, in: w), icon.maxX <= more.minX + 1 { break }
              await ctx.sleep(0.02)
            }
            let icon = try ctx.unwrap(E2EViewFrames.frame(pinnedID, in: w) ?? E2EViewFrames.frame(ghostID, in: w), "title-row icon frame")
            await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: w)
          } else {
            extensions.togglePopup(id)  // what the icon's click does
          }
          let popup = await ctx.poll(timeout: 15, interval: 0.2) { extensions.popup?.extensionID == id && extensions.popup?.handle != nil }
          ctx.expect(popup, "\(label): a click on its icon opens its popup")
          if popup {
            await ctx.sleep(1.5)
            ctx.capture(w, "\(label)-popup")
            extensions.closePopup()
          }
        }

        /// The manager's Uninstall on the default password manager: a question first, then gone everywhere.
        @MainActor func uninstallDefault(_ label: String) async throws {
          try await ctx.step("\(label): uninstall the default password manager") {
            extensions.setDefaultPasswordManager(id)
            extensions.uninstall(id)
            @MainActor func asked() -> SensitiveOperation? {
              if case .sensitiveOperation(let operation) = env.modals.modal { return operation }
              return nil
            }
            try await ctx.waitUntil("Dew asks first", timeout: 5) { asked() != nil }
            let question = try ctx.unwrap(asked(), "the question")
            ctx.expectEqual(question.title, "Uninstall Dashlane?", "the question is about uninstalling it")
            ctx.capture(w, "\(label)-uninstall-question")
            let buttons = question.presentedButtons { env.modals.dismiss() }
            ctx.expectEqual(buttons.map(\.title), ["Uninstall", "Cancel"], "Uninstall or Cancel")
            let name = try ctx.unwrap(model.info(id)?.name, "its name")
            let earlierToasts = Set(app.toasts.toasts.map(\.id))
            try ctx.unwrap(buttons.first { $0.title == "Uninstall" }, "Uninstall button").action()
            // Done is the "… was uninstalled" toast: Dew shows it once it's done with it. Gone from the list and the
            // default back to Dew's own come earlier (Chrome's "removed" event, while the engine's uninstall is still
            // awaited); the icon is deleted after, just before the toast, and is checked below.
            let done = await ctx.poll(timeout: 30, interval: 0.1) {
              model.info(id) == nil && extensions.currentPasswordManager == ExtensionDefaults.builtIn
                && app.toasts.toasts.contains {
                  !earlierToasts.contains($0.id) && $0.title.hasPrefix(name) && $0.title.hasSuffix("uninstalled")
                }
            }
            ctx.log("\(label): toasts: \(app.toasts.visibleToasts.map(\.title))")
            if !done {
              // Why: the engine's lines about extensions and Chrome's dialogs.
              let log = ctx.runner.options.dataDirectory.appendingPathComponent("Chromium/dew-engine.log")
              let lines = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n")
                .filter { $0.contains("extension") || $0.contains("dialog") || $0.contains("uninstall") }.suffix(40)
              for line in lines { ctx.log("engine: \(line.prefix(220))") }
            }
            try ctx.require(done, "gone from Dew", "installed=\(model.info(id) != nil) default=\(extensions.currentPasswordManager == id ? "it" : "other")")
            ctx.expect(await !inChrome(), "gone from Chrome")
            ctx.expectEqual(extensions.currentPasswordManager, ExtensionDefaults.builtIn, "Dew Keychain is the password manager")
            ctx.expect(!model.settings.knownIDs.contains(id) && !model.settings.globalPinnedIDs.contains(id)
                       && !model.settings.globalActiveIDs.contains(id), "Dew forgot it", "\(model.settings)")
            ctx.expect(extensions.iconFileURL(id) == nil, "its saved icon is deleted")
            // Workspaces on other profiles: the engine's sync removes their copies (loaded ones; the others when they load).
            let profiles = Array(DewEngineBootstrap.isolatedExtensionSyncState(ctx.engine).reports.keys)
            let gone = await ctx.poll(timeout: 90, interval: 1) {
              for profile in profiles {
                if await DewEngineBootstrap.isolatedProfileExtensions(ctx.engine, profileID: profile)?.contains(where: { $0.id == id }) == true { return false }
              }
              return true
            }
            ctx.expect(gone, "gone from the \(profiles.count) loaded other profile(s) too")
          }
        }

        // Short names: a title's pinned icons give way to its whole name, and "E2E Uninstall Home 123"
        // left no room for Dashlane's.
        let home = try await open("PM", on: nil)
        let teamTree = try await open("Team", on: team)
        await ctx.engine.extensions.refresh()
        try await ctx.waitUntil("Dew has the engine's list", timeout: 15) { ctx.engine.extensions.isInstalledListCurrent }
        if model.info(id) == nil { try await installFromSettings(in: home, "first") }

        try await uninstallDefault("1")
        try await installFromSettings(in: teamTree, "from-other-profile")
        try await uninstallDefault("2")
        try await installFromSettings(in: home, "from-personal")
      }
    }]
  }
}
