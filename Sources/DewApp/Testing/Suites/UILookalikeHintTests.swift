#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// A site whose name only looks like a well-known one (where Chrome shows its safety tip bubble) gets Dew's hint
/// (Chromium patch 0105), never Chrome's bubble: a toast over the page, "Did you mean google.com?", whose buttons are
/// Chromium's own. Open google.com puts the real site in the page's place; its ✕ lets the site be until Dew quits (a
/// private page asks again); a mini-window shows it too, and a failed page's error card in the pane none; a lookalike
/// that gets the full warning still gets the card.
/// Agents read the site it looks like (`dew tab`'s and `dew tabs`' `looksLike`, a line before a page read). Without the
/// patch, nothing shows and there's no Chrome window either: the test checks that, then ENV.
///
/// Two launches on one profile, as the lookalike warning's (`scripts/run-e2e.sh lookalike-hint`, explicit only):
/// security-warning-lookalike-seed puts an empty Safety Tips list in the engine's folder, and lookalike-hint-check opens
/// the names run-e2e.sh sends to the fixture server.
final class LookalikeHintE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [
      E2ESuite("lookalike-hint-check", explicitOnly: true) { s in
        s.test("lookalike hint: a site whose name only looks like google.com shows Dew's hint and no Chrome bubble; Open google.com goes there; its ✕ lets the site be and a private page asks again; a mini-window shows it; agents are told",
               timeout: 420, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
          let (d, w) = try await ctx.shell()
          try await PixelScreen.moveToTwoX(w, ctx)
          let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
          let app = try ctx.unwrap(delegate.appState, "app state")
          let tree = try await ctx.workspace(d, "Lookalike hint", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
          let main = try ctx.unwrap(UUID(uuidString: tree["main"]).flatMap { app.library.tab(withID: $0) }, "main tab")
          try await ctx.clickRow(d, w, tree["main"])
          _ = try await ctx.readyBrowser(d, w, tree["main"])
          // A background run's window isn't key, and the hint shows in the window in use, as its toasts.
          let wasKey = app.isKeyWindow
          app.isKeyWindow = true
          ctx.onCleanup { app.isKeyWindow = wasKey }
          let port = try ctx.unwrap(try ctx.fixture("/nav/a.html").port, "fixture port")
          @MainActor func address(_ host: String, _ path: String = "/nav/a.html") throws -> URL {
            try ctx.unwrap(URL(string: "http://\(host):\(port)\(path)"), host)
          }
          @MainActor func open(_ url: URL, label: String) async throws {
            app.runtime.navigate(main, to: url)
            try await ctx.waitUntil("\(label): the load ended", timeout: 30) {
              let state = app.runtime.browser(for: main)?.state
              return state?.isLoading == false && (main.liveState.loadState.error != nil || state?.documentURL?.host() == url.host())
            }
          }
          let toastID = LookalikeHintHost.toastID(main.id)
          @MainActor func toast(_ id: String? = nil) -> Toast? { app.toasts.toasts.first { $0.id == (id ?? toastID) } }
          /// The page at `url` gets the hint: Chromium's tip (it rates the page visible), the toast, and no Chrome window.
          @MainActor func expectHint(_ url: URL, label: String, toastID id: String? = nil) async {
            let tipped = await ctx.poll(timeout: 15) { main.liveState.safetyTip != nil && toast(id) != nil }
            let chrome = HttpOnlySiteE2E.chromeWindows()
            ctx.log("\(label): tip \(main.liveState.safetyTip.map { "\($0.url) → \($0.suggestedURL)" } ?? "none"), "
                      + "toast '\(toast(id)?.title ?? "none")', Chrome windows \(chrome.count)")
            ctx.expect(tipped, "\(label): Chromium's tip reached Dew and its hint shows")
            ctx.expect(chrome.isEmpty, "\(label): no Chrome bubble", "\(chrome.count) shown")
            ctx.expectEqual(main.liveState.safetyTip?.url.host(), url.host(), "\(label): for the page's site")
            ctx.expectEqual(main.liveState.safetyTip?.suggestedURL.host(), "google.com", "\(label): suggesting google.com")
            ctx.expectEqual(toast(id)?.title, "Did you mean google.com?", "\(label): its title")
            ctx.expectEqual(toast(id)?.text, "You're on \(url.host() ?? ""), a different site with a similar name.", "\(label): its text")
            ctx.expectEqual(toast(id)?.action?.title, "Open google.com", "\(label): its button")
          }
          /// The page at its next address gets no hint (a few seconds for one to come).
          @MainActor func expectNoHint(label: String) async {
            await ctx.sleep(3)
            ctx.expect(main.liveState.safetyTip == nil, "\(label): no tip", main.liveState.safetyTip.map { "\($0.url)" } ?? "")
            ctx.expect(toast() == nil, "\(label): no hint")
            ctx.expect(HttpOnlySiteE2E.chromeWindows().isEmpty, "\(label): no Chrome window")
          }

          // Chromium loads its list a few seconds after it starts, and lets every site through until then: a name that
          // gets the full warning tells when it's in. That one gets the card, never the hint.
          var warned = false
          for round in 1...20 where !warned {
            try await open(try address(SecurityWarningE2E.warmUpHost, "/nav/c.html?round=\(round)"), label: "first-\(round)")
            warned = main.liveState.loadState.error != nil
            if !warned { await ctx.sleep(3) }
          }
          ctx.expect(warned, "Chromium checks for lookalikes once its list is loaded (did the seed launch run on this profile?)")
          ctx.expect(main.liveState.safetyTip == nil && toast() == nil, "a full lookalike warning: its card, no hint")

          let swapped = try address("goolge.com")
          guard DewEngineCore.safetyTipAsksEmbedderSupported() else {
            try await open(swapped, label: "stock")
            await expectNoHint(label: "stock")
            try ctx.envBlocked("this engine doesn't ask Dew about its safety tip (no Chromium patch 0105)")
          }

          // Two letters swapped: the hint, and agents told. Open google.com puts the real site in its place.
          try await open(swapped, label: "swapped")
          await expectHint(swapped, label: "swapped")
          ctx.capture(w, "lookalike-hint-main")
          try await E2EWindowHelpers.captureBothAppearances(ctx, w, "lookalike-hint-main", always: true)
          let (dew, _) = try await UISuites().dewTool(ctx, delegate)
          let info = await dew(["tab", tree["main"]])
          ctx.log("dew tab: status \(info.status) \(info.stderr)")
          ctx.expectEqual((info.json as? [String: Any])?["looksLike"] as? String, main.liveState.safetyTip?.suggestedURL.absoluteString,
                          "dew tab: the site it looks like")
          let (plain, _) = try await UISuites().dewTool(ctx, delegate, json: false)
          let text = await plain(["text", "--tab", tree["main"]])
          ctx.expect((text.json as? String)?.hasPrefix("Note: goolge.com has a name like google.com; dew navigate ") == true,
                     "dew text starts with the note", String(text.stdout.prefix(200)) + text.stderr)

          // Another page in the pane, one that failed to load (its error card): no page's hint over it. Back to the
          // lookalike, its hint again.
          let refused = ctx.fixtures?.refusedOrigin ?? URL(string: "http://127.0.0.1:1/")!
          let failedID = await d.e2eCreateTab(url: refused, workspaceID: tree.ws, parentID: nil, select: true)
          let failed = try ctx.unwrap(UUID(uuidString: failedID).flatMap { app.library.tab(withID: $0) }, "the failed page")
          try await ctx.waitUntil("the other page's error card", timeout: 30) { failed.liveState.loadState.error != nil }
          let gone = await ctx.poll(timeout: 5) { !app.toasts.toasts.contains { $0.id.hasPrefix("lookalike.") } }
          ctx.expect(gone, "an error card in the pane: no hint over it, the page it left's included",
                     app.toasts.toasts.map(\.id).joined(separator: ", "))
          try await ctx.clickRow(d, w, tree["main"])
          await expectHint(swapped, label: "back from the error card")

          app.toasts.performAction(id: toastID)  // Open google.com
          try await ctx.waitUntil("Open google.com: google.com in its place", timeout: 30) {
            let state = app.runtime.browser(for: main)?.state
            return state?.isLoading == false && state?.documentURL?.host() == "google.com" && main.liveState.safetyTip == nil
          }
          ctx.expect(toast() == nil, "answered: the hint is gone")

          // The well-known name at the end of another: its ✕ lets the site be, its next page included.
          let tail = try address("login-google.com")
          try await open(tail, label: "tail")
          await expectHint(tail, label: "tail")
          app.toasts.dismissByPerson(id: toastID)  // ✕
          try await open(try address("login-google.com", "/nav/b.html"), label: "tail-again")
          await expectNoHint(label: "let be: its next page")

          // The same page in a mini-window: the hint there (a toast of the mini-window's own), while it looks key.
          try await open(swapped, label: "swapped-again")
          await expectHint(swapped, label: "swapped-again")
          await d.e2eOpenMiniWindow(tabID: tree["main"])
          try await ctx.waitUntil("mini-window open", timeout: 5) { d.e2eMiniWindow(tabID: tree["main"]) != nil }
          let mini = try ctx.unwrap(d.e2eMiniWindow(tabID: tree["main"]), "mini-window")
          ctx.env.registerOwnWindow(mini)
          try await PixelScreen.moveToTwoX(mini, ctx)
          ctx.onCleanup { app.effects.miniWindows.close(tabID: main.id) }
          app.effects.miniWindows.controller(for: mini)?.state.isKey = true
          let miniID = LookalikeHintHost.toastID(main.id, inMiniWindow: true)
          await expectHint(swapped, label: "mini-window", toastID: miniID)
          ctx.expect(toast() == nil, "the main window's hint went with the page")
          try await E2EWindowHelpers.captureBothAppearances(ctx, mini, "lookalike-hint-mini", always: true)
          app.effects.miniWindows.close(tabID: main.id)
          try await ctx.waitUntil("mini-window closed", timeout: 5) { d.e2eMiniWindow(tabID: tree["main"]) == nil }

          // A private page: its own Chromium profile, so the site let be in the other asks again there.
          let workspace = try ctx.unwrap(main.workspace, "the page's workspace")
          app.actions.editWorkspace(workspace, isPrivate: true, userInitiated: false)
          ctx.onCleanup { app.actions.editWorkspace(workspace, isPrivate: false, userInitiated: false) }
          try await ctx.waitUntil("the page is private", timeout: 10) { app.runtime.isPrivate(main) }
          _ = try await ctx.readyBrowser(d, w, tree["main"])
          try await open(tail, label: "private")
          await expectHint(tail, label: "private: asks again")
        }
      },
    ]
  }
}
