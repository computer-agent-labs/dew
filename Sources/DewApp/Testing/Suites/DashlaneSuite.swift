#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Dashlane's in-page menu ("webcard") under login fields shows in Dew.
/// Real shell, a Dew-created tab, a real posted click into the username field; checks the webcard frame, its size
/// and that it paints. Needs Dashlane loaded (unpacked from the Web Store CRX):
///   scripts/run-e2e.sh dashlane --extra "--load-extension=/tmp/dashlane/x"
/// More pages (network): `--e2e-dashlane-urls=https://account.ycombinator.com/,…` in `--extra`.
final class DashlaneSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("dashlane", explicitOnly: true) { s in
      s.summary = "Dashlane's webcard under a login field after a real click, in a Dew tab of the real shell."
      let req: Set<E2ERequirement> = [.shellDriver, .foreground, .fixtures, .realEngine]

      s.test("webcard: a real click into a login field shows Dashlane's menu, sized and painting", timeout: 240, requires: req) { ctx in
        await ctx.engine.extensions.refresh()
        guard let dashlane = ctx.engine.extensions.installed.first(where: { $0.name.hasPrefix("Dashlane") }) else {
          try ctx.skip("Dashlane not loaded (--extra \"--load-extension=<unpacked Dashlane>\")")
        }
        ctx.log("extension: \(dashlane.name) \(dashlane.version) enabled=\(dashlane.isEnabled)")
        var urls = [try ctx.fixture("/passwords/login.html")]
        let extra = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--e2e-dashlane-urls=") }
        urls += (extra?.split(separator: "=", maxSplits: 1).last ?? "").split(separator: ",").compactMap { URL(string: String($0)) }
        let (d, w) = try await ctx.shell()
        await ctx.sleep(3)   // Dashlane's service worker starts after the extension loads
        let t = try await ctx.workspace(d, "Dashlane", tree: urls.indices.map { ("p\($0)", []) }, urls: urls)
        // Dew's side (real-profile runs: why Dashlane may be off in a workspace). No names, URLs or ids.
        if let extensions = E2ECommandDriver.system?.extensions {
          let model = extensions.model
          let scope: String
          switch model.scope(of: dashlane.id, in: UUID(uuidString: t.ws)) {
          case .global: scope = "all workspaces"
          case .workspace: scope = "this workspace only"
          case .disabled: scope = "not active here (\(model.settings.workspaceActiveIDs.values.filter { $0.contains(dashlane.id) }.count) other workspace(s))"
          }
          ctx.log("Dew: Dashlane scope \(scope); default password manager: \(extensions.currentPasswordManager == dashlane.id ? "Dashlane" : extensions.currentPasswordManager == ExtensionDefaults.builtIn ? "Dew Keychain" : "another")")
          await ctx.engine.extensions.refresh()
          ctx.log("Chrome: Dashlane enabled=\(ctx.engine.extensions.installed.first { $0.id == dashlane.id }?.isEnabled ?? false) unpacked=\(dashlane.isUnpacked)")
        }
        for (i, url) in urls.enumerated() {
          let label = url.host == "127.0.0.1" ? "fixture" : (url.host ?? "page")
          let id = t["p\(i)"]
          try await ctx.clickRow(d, w, id)
          let br = try await ctx.readyBrowser(d, w, id, fixtureReady: label == "fixture", timeout: 30)
          // Dashlane's content script classifies the fields (document_end + analysis).
          let classified = await ctx.poll(timeout: 15, interval: 0.25) {
            ((try? await ctx.js(br, "document.querySelectorAll('[data-kwimpalastatus]').length").int) ?? 0) > 0
          }
          let field = try await ctx.js(br, """
            (() => { const sel = 'input[type=email],input[autocomplete~=username],input[autocomplete~=email],input[name*=email i],input[name*=user i],input[id*=email i],input[type=text]';
              const el = [...document.querySelectorAll(sel)].find(e => e.offsetWidth > 0 && e.offsetHeight > 0);
              if (!el) return null; const r = el.getBoundingClientRect(); return {x: r.left + r.width / 2, y: r.top + r.height / 2}; })()
            """)
          guard let fx = field["x"].double, let fy = field["y"].double else {
            ctx.expect(false, "\(label): a login field on the page", field.brief())
            continue
          }
          let zoom = pow(1.2, br.state.zoomLevel)
          let v = br.view
          let p = v.convert(NSPoint(x: fx * zoom, y: v.isFlipped ? fy * zoom : v.bounds.height - fy * zoom), to: nil)
          ctx.log("\(label): classified=\(classified) click at page (\(Int(fx)),\(Int(fy))) hit \(ctx.hitViewName(w, p))")
          await E2EInput.click(at: p, in: w)
          let (sized, all) = await DashlaneWebcardProbe.waitForSizedFrame(br, timeout: 8)
          await ctx.sleep(0.6)   // the webcard fades in
          let image = ctx.capture(w, "dashlane-\(label)")
          let region = sized.flatMap { f in image.flatMap { DashlaneWebcardProbe.imageRect(f.rect, handle: br, image: $0) } }
          let teal = region.map { DashlaneWebcardProbe.tealPixels(image, in: $0) } ?? 0
          let page = try await ctx.js(br, "({focus: document.hasFocus(), vis: document.visibilityState, active: document.activeElement && (document.activeElement.tagName + '#' + document.activeElement.id)})")
          let detail = "frames=\(all) teal=\(teal) page=\(page.brief()) key=\(w.isKeyWindow) active=\(NSApp.isActive)"
          ctx.log("\(label): \(detail)")
          ctx.expect(classified, "\(label): Dashlane's content script classified the login fields")
          ctx.expect(sized != nil, "\(label): the webcard frame is in the page with a size", detail)
          if image != nil { ctx.expect(teal > 150, "\(label): the webcard paints (Dashlane teal inside its frame)", detail) }
        }
      }

      // A workspace-scoped extension is disabled in Chrome while another workspace is current and enabled again on the
      // way back (ExtensionsModel.syncChromeEnabledState). Pages that stayed open keep their old, disconnected content
      // script (Chrome never injects manifest content scripts into existing pages) and Dashlane's service worker starts
      // over (locked). The default password manager is active everywhere, so it is never switched off.
      s.test("webcard: the default password manager survives a workspace round trip (was: installed as 'Only add to <workspace>')", timeout: 240, requires: req.union([.commandDriver])) { ctx in
        await ctx.engine.extensions.refresh()
        guard let dashlane = ctx.engine.extensions.installed.first(where: { $0.name.hasPrefix("Dashlane") }) else {
          try ctx.skip("Dashlane not loaded (--extra \"--load-extension=<unpacked Dashlane>\")")
        }
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let extensions = try ctx.unwrap(system.extensions, "extensions system")
        let model = extensions.model
        let (d, w) = try await ctx.shell()
        await ctx.sleep(3)
        let saved = model.settings
        ctx.onCleanup {
          model.replaceSettings(saved)
          await model.syncChromeEnabledState(for: extensions.currentWorkspaceID)
        }
        @MainActor func dashlaneEnabled() async -> Bool {
          await ctx.engine.extensions.refresh()
          return ctx.engine.extensions.installed.first { $0.id == dashlane.id }?.isEnabled ?? false
        }
        @MainActor func classified(_ br: any BrowserHandle) async -> Bool {
          await ctx.poll(timeout: 15, interval: 0.25) {
            ((try? await ctx.js(br, "document.querySelectorAll('[data-kwimpalastatus]').length").int) ?? 0) > 0
          }
        }
        /// Page open in `home`, round trip through `other`, click into the field of the page that stayed open.
        @MainActor func roundTrip(_ label: String) async throws -> (disabledMeanwhile: Bool, webcard: DashlaneWebcardProbe.Frame?, frames: [DashlaneWebcardProbe.Frame]) {
          let other = try await ctx.workspace(d, "DashlaneOther", tree: [("o", [])])
          let home = try await ctx.workspace(d, "DashlaneHome", tree: [("p", [])], urls: [try ctx.fixture("/passwords/login.html")])
          let homeID = try ctx.unwrap(UUID(uuidString: home.ws), "workspace uuid")
          // What the install prompt's main button does ("Only add to <workspace>").
          model.move(dashlane.id, to: .workspace(homeID), from: homeID)
          // What launch and every install run.
          extensions.activateDefaultsEverywhere()
          await model.syncChromeEnabledState(for: extensions.currentWorkspaceID)
          try await ctx.clickRow(d, w, home["p"])
          let br = try await ctx.readyBrowser(d, w, home["p"])
          ctx.log("\(label): scope \(model.scope(of: dashlane.id, in: homeID)), classified before the trip \(await classified(br))")
          await d.e2eSelectWorkspace(id: other.ws)
          let disabled = await ctx.poll(timeout: 5, interval: 0.2) { await !dashlaneEnabled() }
          await d.e2eSelectWorkspace(id: home.ws)
          _ = await ctx.poll(timeout: 10, interval: 0.2) { await dashlaneEnabled() }
          try await ctx.waitUntil("home page displayed", timeout: 5) { ctx.isDisplayed(d, w, home["p"]) }
          await ctx.sleep(3)   // a re-enabled extension's service worker starts again
          await E2EInput.click(at: try await ctx.windowPoint(for: "#u", handle: br), in: w)
          let (sized, all) = await DashlaneWebcardProbe.waitForSizedFrame(br, timeout: 8)
          ctx.log("\(label): Dashlane disabled in the other workspace \(disabled); page kept open: frames=\(all)")
          return (disabled, sized, all)
        }

        // Known limitation, measured (not asserted): any workspace-scoped extension is switched off in Chrome outside
        // its workspace, and pages kept open lose it until they load again.
        model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        let scoped = try await roundTrip("workspace-scoped, not the default")
        ctx.metric("dashlane.scoped_roundtrip_webcard", scoped.webcard == nil ? 0 : 1, unit: "shown")

        // Dashlane as the default password manager.
        model.setDefaultPasswordManager(dashlane.id)
        let asDefault = try await roundTrip("default password manager")
        ctx.expect(!asDefault.disabledMeanwhile, "the default password manager stays enabled in Chrome in other workspaces")
        ctx.expect(asDefault.webcard != nil, "its webcard shows in a page kept open across a workspace round trip", "frames=\(asDefault.frames)")
      }
    }]
  }
}
