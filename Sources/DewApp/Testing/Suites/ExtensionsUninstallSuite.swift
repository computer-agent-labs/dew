import AppKit
import DewCore
import DewEngine

/// The bug this guards: Dashlane, the default password manager, couldn't be uninstalled ("Change password manager?
/// … you can't disable Dashlane", then only a chooser). Chosen again in Settings › Passwords and installed from the Web
/// Store, its title-row icon was a puzzle piece that did nothing.
///
/// Real shell, real engine, the Chrome Web Store (network): uninstall the default password manager the way the
/// manager's Uninstall does, then pick it again the way Settings › Passwords does and install it from the store page
/// that opens: once from a workspace on its own profile (the page's install, mirrored into Personal), once from a
/// Personal workspace. Explicit only (network; it uninstalls and reinstalls the profile's Dashlane):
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
        ctx.onCleanup {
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

        /// What Settings › Passwords does, then "Add to Dew" on the store page it opens and the install prompt's main
        /// button ("Only add to <workspace>"); then the title row: Dashlane's own icon, and a click opens its popup.
        @MainActor func installFromSettings(in tree: E2ETree, _ label: String) async throws {
          let ws = try ctx.unwrap(UUID(uuidString: tree.ws), "workspace id")
          env.modals.dismiss()
          // An open store page is reused (Dew switches to it): the last install's, in another workspace, goes first.
          for _ in 0..<5 {
            guard let open = env.context.webStoreTabID(for: id) else { break }
            await d.e2eCloseTab(id: open.uuidString)
          }
          try await ctx.waitUntil("\(label): its workspace is current", timeout: 10, poll: 0.3) {
            if env.context.currentWorkspaceID != ws { await d.e2eSelectWorkspace(id: tree.ws) }
            return env.context.currentWorkspaceID == ws
          }
          try await ctx.waitUntil("\(label): its workspace is shown", timeout: 5) { await ctx.rowFrame(d, tree["p"]) != nil }
          try await ctx.clickRow(d, w, tree["p"])
          try await ctx.step("\(label): pick Dashlane in Settings › Passwords, install it from the Web Store") {
            // Settings › Passwords open, Dashlane picked there (its picker sets it through this), Settings closed to get to
            // the store page it opened.
            env.modals.present(.accountPreferences(.passwordManager))
            await ctx.sleep(0.8)
            extensions.setDefaultPasswordManager(id)
            try await ctx.waitUntil("its Web Store page opens", timeout: 10) { env.context.webStoreTabID(for: id) != nil }
            await ctx.sleep(0.5)
            if case .accountPreferences = env.modals.modal { env.modals.dismiss() }
            let tabID = try ctx.unwrap(env.context.webStoreTabID(for: id), "store page")
            try await ctx.waitUntil("its browser", timeout: 15) { d.e2eBrowser(tabID: tabID.uuidString) != nil }
            let store = try ctx.unwrap(d.e2eBrowser(tabID: tabID.uuidString), "store page browser")
            ctx.log("\(label): store page in profile \(store.profile)")
            let button = "[...document.querySelectorAll('button')].find(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''))"
            try await ctx.waitUntil("the Web Store page shows Add to Dew", timeout: 45, poll: 0.25) {
              (try? await ctx.js(store, "!!(\(button))").bool) == true
            }
            // A real click (a script's click with a user gesture doesn't start the install in another profile's page).
            try await ctx.waitUntil("the store page is shown", timeout: 10) { store.view.window === w && !store.view.isHiddenOrHasHiddenAncestor }
            @MainActor func prompted() -> Bool {
              if case .installExtensionPrompt = env.modals.modal { return true }
              return false
            }
            // The store's button can take a moment to answer clicks after it shows: up to 3 clicks, the count logged.
            var clicks = 0
            while clicks < 3 && !prompted() {
              clicks += 1
              let rect = try await ctx.js(store, "(() => { const b = \(button); if (!b) return null; b.scrollIntoView({block: 'center'}); const r = b.getBoundingClientRect(); return {x: r.left + r.width / 2, y: r.top + r.height / 2, label: (b.innerText || '').trim()}; })()")
              await ctx.sleep(0.4)
              let x = try ctx.unwrap(rect["x"].double, "button x"), y = try ctx.unwrap(rect["y"].double, "button y")
              let zoom = pow(1.2, store.state.zoomLevel)
              let v = store.view
              let point = v.convert(NSPoint(x: x * zoom, y: v.isFlipped ? y * zoom : v.bounds.height - y * zoom), to: nil)
              ctx.log("\(label): click \(clicks) on \(rect["label"].brief()) hit \(ctx.hitViewName(w, point))")
              await E2EInput.click(at: point, in: w)
              _ = await ctx.poll(timeout: 8, interval: 0.1) { prompted() }
            }
            ctx.metric("\(label).addToDewClicks", Double(clicks), unit: "clicks")
            try await ctx.waitUntil("Dew's install prompt", timeout: 1) { prompted() }
            ctx.capture(w, "\(label)-install-prompt")
            extensions.answerInstall(.workspace(ws))
            try await ctx.waitUntil("Dew lists it", timeout: 150, poll: 0.25) { model.info(id) != nil }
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
          let icon = try ctx.unwrap(E2EViewFrames.frame(pinnedID, in: w) ?? E2EViewFrames.frame(ghostID, in: w), "title-row icon frame")
          ctx.capture(w, "\(label)-title-row")
          await E2EInput.hover(to: NSPoint(x: icon.midX, y: icon.midY), in: w)
          await E2EInput.click(at: NSPoint(x: icon.midX, y: icon.midY), in: w)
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
            try ctx.unwrap(buttons.first { $0.title == "Uninstall" }, "Uninstall button").action()
            // The toast comes once Dew is done with it (gone from Chrome's list, default and records cleared).
            let done = await ctx.poll(timeout: 30, interval: 0.1) {
              model.info(id) == nil && extensions.currentPasswordManager == ExtensionDefaults.builtIn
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

        let home = try await open("Uninstall Home", on: nil)
        let teamTree = try await open("Uninstall Team", on: team)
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
