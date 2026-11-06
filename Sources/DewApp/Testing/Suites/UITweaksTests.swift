import AppKit
import DewCore
import SwiftUI

/// Tweak records: Settings › Tweaks shows once there's a tweak, lists each with its
/// switch and versions, removes what's picked, and turns them all off and back on (the ⌥ start too); the command bar's
/// two rows follow.
extension UISuites {
  func addTweaksTests(_ s: E2ESuite) {
    s.test("tweaks: Settings › Tweaks shows once there's a tweak; a row's switch turns it off, its versions take it back, Remove takes picked ones away, and the button turns all tweaks off and back on, the ⌥ start included",
           timeout: 60, requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let library = app.library
      let before = Set(library.tweaks.map(\.id))
      ctx.onCleanup {
        env.modals.dismiss()
        for t in library.tweaks where !before.contains(t.id) { library.removeTweak(id: t.id) }
        library.setAllTweaksOff(false)
      }
      @MainActor func click(_ id: String, _ what: String, in window: NSWindow? = nil) async throws {
        let target = window ?? w
        let frame = try await ctx.visibleControl(id, in: target, what)
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: target)
      }
      @MainActor func row(_ command: CommandID) -> CommandRow? { env.definition(command)?.row?(env) }

      // No tweaks: no tab, no command rows.
      for t in library.tweaks { library.removeTweak(id: t.id) }
      env.modals.present(.accountPreferences(.tweaks))
      try await ctx.waitUntil("Settings opens on General", timeout: 3) { E2EViewFrames.frame("preferences.category.General", in: w) != nil }
      ctx.expect(E2EViewFrames.frame("preferences.category.Tweaks", in: w) == nil, "no Tweaks tab without a tweak")
      ctx.expect(row(.showTweaks) == nil && row(.turnOffAllTweaks) == nil, "no tweak rows in the command bar")
      env.modals.dismiss()

      // Two tweaks, as Dew Agent would have them kept: a page tweak, and a command changed once.
      let shorts = try library.addTweak(TweakRecipe(name: "No Shorts", emoji: "🩳", kind: .page, scope: TweakWhere(site: "youtube.com"),
                                                    steps: [.object(["hide": .object(["role": .string("region"), "name": .string("Shorts")])])]),
                                        source: TweakSource(by: "Dew Agent", whileReading: "youtube.com")).get()
      let open = LiveValue.object(["open": .string("https://mail.example")])
      let morning = try library.addTweak(TweakRecipe(name: "Morning", emoji: "☀️", kind: .command, steps: [open])).get()
      _ = library.changeTweak(morning.id, to: TweakRecipe(name: "Morning, split", emoji: "☀️", kind: .command, steps: [open, open]), by: "Dew Agent")
      ctx.expectEqual(row(.showTweaks)?.subtitle, "2 tweaks", "the Tweaks row counts them")
      ctx.expectEqual(row(.turnOffAllTweaks)?.title, "Turn off all tweaks", "the command bar offers to turn them off")

      env.modals.present(.accountPreferences(.tweaks))
      let shortsID = "tweak.\(shorts.id.uuidString)", morningID = "tweak.\(morning.id.uuidString)"
      _ = try await ctx.visibleControl("preferences.row.\(shortsID)", in: w, "No Shorts' row")
      _ = try await ctx.visibleControl("preferences.category.Tweaks", in: w, "the Tweaks tab")
      ctx.capture(w, "settings-tweaks")

      // The switch: off, and still listed.
      try await click("preferences.toggle.\(shortsID)", "No Shorts' switch")
      try await ctx.waitUntil("No Shorts is off", timeout: 3) { library.tweak(withID: shorts.id)?.isOn == false }
      ctx.expect(!library.activeTweaks.contains { $0.id == shorts.id }, "and doesn't run")

      // Versions: back to version 1, kept as version 3.
      try await click("preferences.versions.\(morningID)", "Morning's versions")
      var menu: NSWindow?
      try await ctx.waitUntil("the versions open", timeout: 3) {
        menu = NSApp.windows.first { $0.isVisible && E2EViewFrames.frame("preferences.menuCell.\(morningID).version.1", in: $0) != nil }
        return menu != nil
      }
      ctx.capture(try ctx.unwrap(menu, "the versions"), "settings-tweaks-versions")
      try await click("preferences.menuCell.\(morningID).version.1", "version 1", in: menu)
      try await ctx.waitUntil("Morning is back to version 1's recipe, as version 3", timeout: 3) {
        library.tweak(withID: morning.id).map { $0.recipe.name == "Morning" && $0.version == 3 } == true
      }

      // All off, and back on.
      try await click("preferences.button.tweaks.action", "Turn off all tweaks")
      try await ctx.waitUntil("all tweaks are off", timeout: 3) { library.tweaksOff && library.activeTweaks.isEmpty }
      ctx.expectEqual(row(.turnOffAllTweaks)?.title, "Turn tweaks back on", "and then to turn them back on")
      ctx.capture(w, "settings-tweaks-all-off")
      try await click("preferences.button.tweaks.action", "Turn tweaks back on")
      try await ctx.waitUntil("back on", timeout: 3) { !library.tweaksOff }
      ctx.expectEqual(library.activeTweaks.map(\.id), [morning.id], "No Shorts keeps its own switch")

      // The ⌥ start: off until turned back on here.
      library.tweaksHeldThisLaunch = true
      ctx.expect(library.activeTweaks.isEmpty, "nothing runs while held")
      // The launch toast says so, and turns them back on.
      app.services.pageTweaks.showHeldToast()
      var held: Toast?
      try await ctx.waitUntil("“Tweaks are off for now”", timeout: 5) {
        held = app.toasts.visibleToasts.first { $0.title == "Tweaks are off for now" }
        return held != nil
      }
      ctx.expectEqual(held?.action?.title, "Turn back on", "its button")
      held?.action?.perform()
      try await ctx.waitUntil("the toast's button ends the hold", timeout: 3) { !library.tweaksHeldThisLaunch }
      // And Settings' button does too.
      library.tweaksHeldThisLaunch = true
      try await click("preferences.button.tweaks.action", "Turn tweaks back on")
      try await ctx.waitUntil("the hold ends", timeout: 3) { !library.tweaksHeldThisLaunch && !library.tweaksOff }

      // Picked, then removed; the tab stays while it's open.
      try await click("preferences.row.\(shortsID)", "No Shorts' row")
      try await click("preferences.row.\(morningID)", "Morning's row")
      await ctx.sleep(0.3)
      try await click("preferences.button.tweaks.action", "Remove 2 tweaks")
      try await ctx.waitUntil("both went", timeout: 3) { library.tweaks.isEmpty }
      ctx.expect(E2EViewFrames.frame("preferences.category.Tweaks", in: w) != nil, "the tab stays while it's open")
      ctx.capture(w, "settings-tweaks-empty")
    }

    s.test("tweaks: a page tweak hides what it names on its site as the page loads (later content too) from Dew's own world, its switch puts the page back at once, and one that finds nothing has stopped working",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let library = app.library
      let services = app.services
      let before = Set(library.tweaks.map(\.id))
      ctx.onCleanup {
        for t in library.tweaks where !before.contains(t.id) { library.removeTweak(id: t.id) }
        library.setAllTweaksOff(false)
        library.tweakTrouble = [:]
      }
      services.pageTweaks.checkDelay = .seconds(1)
      ctx.onCleanup { services.pageTweaks.checkDelay = .seconds(4) }
      // Tweaks are per site, and an IP address isn't one: the fixture server as tweaks.localhost (Chromium sends every
      // *.localhost to this Mac).
      var parts = try ctx.unwrap(URLComponents(url: try ctx.fixture("/tweaks/page.html"), resolvingAgainstBaseURL: false), "fixture URL")
      parts.host = "tweaks.localhost"
      let url = try ctx.unwrap(parts.url, "fixture URL")
      let site = try ctx.unwrap(TweakCheck.site("tweaks.localhost"), "the fixture's site")

      let shorts = try library.addTweak(TweakRecipe(name: "No Shorts", emoji: "🩳", kind: .page, scope: TweakWhere(site: site), steps: [
        .object(["hide": .object(["role": .string("region"), "name": .string("Shorts"), "fallback": .string(".reel-shelf")])]),
        .object(["style": .object(["selector": .string("#text"), "set": .object(["color": .string("rgb(200, 0, 0)")])])]),
      ])).get()
      let gone = try library.addTweak(TweakRecipe(name: "No sidebar", emoji: "🧹", kind: .page, scope: TweakWhere(site: site),
                                                  steps: [.object(["hide": .object(["selector": .string("#sidebar-not-here")])])])).get()

      let t = try await ctx.workspace(d, "Tweaks page", tree: [("page", [])], urls: [url])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
      try await ctx.clickRow(d, w, t["page"])
      let b = try await ctx.readyBrowser(d, w, t["page"], fixtureReady: false)
      /// A page expression's value (the engine answers with JSON: a string comes quoted).
      @MainActor func js(_ script: String) async -> String? {
        guard let json = (try? await b.evaluateJavaScript(script, userGesture: false)) ?? nil else { return nil }
        let value = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed])
        return value as? String ?? json
      }
      @MainActor func display(_ id: String) async -> String? { await js("getComputedStyle(document.getElementById('\(id)')).display") }

      do {
        try await ctx.waitUntil("Shorts are hidden as the page loads, and the shelf added later too", timeout: 10) {
          let (a, b) = (await display("shorts"), await display("late")); return a == "none" && b == "none"
        }
      } catch {
        // What the tweaks' world saw, to say why.
        let report = (try? await PageTweakRuntime.evaluate(b, PageTweakScript.report)).map { "\($0 ?? "nil")" } ?? "evaluate failed"
        let shown = await display("shorts") ?? "nil"
        ctx.expect(false, "the tweaks' world", "report: \(report); shorts: \(shown); url: \(b.state.url?.absoluteString ?? "nil")")
        throw error
      }
      ctx.expectEqual(await display("news"), "block", "News stays")
      ctx.expectEqual(await js("getComputedStyle(document.getElementById('text')).color"), "rgb(200, 0, 0)", "the style step")
      ctx.expectEqual(await js("typeof self.__dewTweaks"), "undefined", "the page can't see Dew's tweak script")
      ctx.capture(w, "page-tweak-applied")

      // Its switch: the page is put back at once, then hidden again.
      library.setTweak(shorts.id, on: false)
      try await ctx.waitUntil("off: Shorts back", timeout: 5) {
        let (a, b) = (await display("shorts"), await display("late")); return a == "block" && b == "block"
      }
      ctx.expectEqual(await js("document.getElementById('text').style.color"), "", "the style it set is gone")
      library.setTweak(shorts.id, on: true)
      try await ctx.waitUntil("on again: hidden", timeout: 5) { await display("shorts") == "none" }
      library.setAllTweaksOff(true)
      try await ctx.waitUntil("all off: back", timeout: 5) { await display("shorts") == "block" }
      library.setAllTweaksOff(false)
      try await ctx.waitUntil("all on: hidden", timeout: 5) { await display("shorts") == "none" }

      // The one that finds nothing has stopped working once it missed on pages of the site three times in a row (here, the
      // first load and reloads); the one that finds its thing is fine.
      for attempt in 1...3 where library.tweakTrouble[gone.id] == nil {
        _ = try await b.evaluateJavaScript("location.reload()", userGesture: false)
        _ = attempt
        // Loaded, then checked a second later (`checkDelay`).
        for _ in 0..<40 where library.tweakTrouble[gone.id] == nil { await ctx.sleep(0.1) }
      }
      try await ctx.waitUntil("No sidebar stopped working", timeout: 10) { library.tweakTrouble[gone.id] == .stoppedMatching }
      ctx.expect(library.tweakTrouble[shorts.id] == nil, "No Shorts works")

      // The site menu lists the site's tweaks, each with its switch, the one that stopped saying so.
      let menu = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
      ctx.env.registerOwnWindow(menu)
      ctx.onCleanup { menu.orderOut(nil) }
      let pageTab = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap(library.tab(withID:)), "the page")
      let commands = try ctx.unwrap(app.commandSystem, "commands")
      menu.contentView = NSHostingView(rootView: commands.sitePreferencesPopover(host: url.host(), pageURL: url, tabID: pageTab.id)
        .environment(app.palette).background(Color(nsColor: .windowBackgroundColor)))
      menu.orderFront(nil)
      try await ctx.waitUntil("the site menu shows both tweaks", timeout: 5) {
        E2EViewFrames.frame("sitePreferences.tweak.\(shorts.id.uuidString)", in: menu) != nil
          && E2EViewFrames.frame("sitePreferences.tweak.\(gone.id.uuidString)", in: menu) != nil
          && E2EViewFrames.frame("sitePreferences.hideSomething", in: menu) != nil
      }
      await ctx.sleep(0.5)
      ctx.capture(menu, "site-menu-tweaks")
      menu.orderOut(nil)

      // Hide This: pointing at the promo hides it on the site, a tweak of the person's own; Undo takes it away.
      try await ctx.waitUntil("the reloaded page has its promo", timeout: 10) { await display("promo") == "block" }
      let rect = try ctx.unwrap(await js("JSON.stringify(document.getElementById('promo').getBoundingClientRect())"), "promo's box")
      let box = try ctx.unwrap((try? JSONSerialization.jsonObject(with: Data(rect.utf8))) as? [String: Double], "promo's box")
      let tab = try ctx.unwrap(UUID(uuidString: t["page"]).flatMap(library.tab(withID:)), "the page")
      let count = library.tweaks.count
      try await ctx.waitUntil("a tweak hides the promo", timeout: 10) {
        let shown = await display("promo"); return library.tweaks.count == count + 1 && shown == "none"
      }
      let hidden = try ctx.unwrap(library.tweaks.last, "the new tweak")
      ctx.expectEqual(hidden.recipe.scope.site, site, "for the site")
      ctx.expect(hidden.recipe.name.hasPrefix("Hide "), "named after what it hides", hidden.recipe.name)
      ctx.capture(w, "page-tweak-hide-this")

      // Another page of the site, laid out differently: nothing on it is hidden.
      var otherParts = parts
      otherParts.path = "/tweaks/other.html"
      let other = try ctx.unwrap(otherParts.url, "the other page")
      try await ctx.waitUntil("the other page loaded", timeout: 10) { await js("document.title") == "Tweaks fixture, another page" }
      await ctx.sleep(1.5)
      ctx.expectEqual(await js("[...document.querySelectorAll('body *')].filter(e => getComputedStyle(e).display === 'none').length"), "0",
                      "nothing hidden on another page of the site")
      try await ctx.waitUntil("back: the promo still hidden", timeout: 10) { await display("promo") == "none" }

      // A named section whose picked selector is only a path from the root (`main > section…`): kept by its name alone,
      // so the other page's section on the same path, named otherwise, is left alone.
      let dealsRect = try ctx.unwrap(await js("JSON.stringify(document.querySelector('section.deals').getBoundingClientRect())"), "Deals' box")
      let dealsBox = try ctx.unwrap((try? JSONSerialization.jsonObject(with: Data(dealsRect.utf8))) as? [String: Double], "Deals' box")
      let beforeDeals = library.tweaks.count
      try await ctx.waitUntil("Deals hidden by name", timeout: 10) {
        let shown = await js("getComputedStyle(document.querySelector('section.deals')).display")
        return library.tweaks.count == beforeDeals + 1 && shown == "none"
      }
      let deals = try ctx.unwrap(library.tweaks.last, "the Deals tweak")
      // An unnamed card with a test id: kept with its count here (one).
      let cardRect = try ctx.unwrap(await js("JSON.stringify(document.querySelector('[data-testid=card]').getBoundingClientRect())"), "the card's box")
      let cardBox = try ctx.unwrap((try? JSONSerialization.jsonObject(with: Data(cardRect.utf8))) as? [String: Double], "the card's box")
      let beforeCard = library.tweaks.count
      try await ctx.waitUntil("the card hidden", timeout: 10) {
        let shown = await js("getComputedStyle(document.querySelector('[data-testid=card]')).display")
        return library.tweaks.count == beforeCard + 1 && shown == "none"
      }
      let card = try ctx.unwrap(library.tweaks.last, "the card tweak")
      ctx.expectEqual(card.recipe.steps.first.flatMap(PageTweakStep.init)?.target?.count, 1, "kept with its count")
      ctx.expectEqual(deals.recipe.steps.first.flatMap(PageTweakStep.init)?.target?.selector, nil, "no path from the root kept")
      try await ctx.waitUntil("the other page again", timeout: 10) { await js("document.title") == "Tweaks fixture, another page" }
      await ctx.sleep(1.5)
      ctx.expectEqual(await js("getComputedStyle(document.querySelector('section.deals')).display"), "block",
                      "the other page's section on the same path stays")
      ctx.expectEqual(await js("[...document.querySelectorAll('[data-testid=card]')].filter(e => getComputedStyle(e).display === 'none').length"),
                      "0", "the other page's three cards all stay")
      try await ctx.waitUntil("back on the first page", timeout: 10) { await display("promo") == "none" }
      _ = app.undoStack.undo()
      try await ctx.waitUntil("Undo takes the card tweak away", timeout: 5) { !library.tweaks.contains { $0.id == card.id } }
      _ = app.undoStack.undo()
      try await ctx.waitUntil("Undo takes the Deals tweak away", timeout: 5) { !library.tweaks.contains { $0.id == deals.id } }

      _ = app.undoStack.undo()
      try await ctx.waitUntil("Undo: the tweak goes and the promo is back", timeout: 5) {
        let shown = await display("promo"); return !library.tweaks.contains { $0.id == hidden.id } && shown == "block"
      }

      // An incognito page of the site: untouched, the tweak on.
      ctx.expect(library.activeTweaks.contains { $0.id == shorts.id }, "No Shorts is on")
      let privateWorkspace = try ctx.unwrap(app.createPrivateWorkspace(), "an incognito workspace")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: privateWorkspace.uuidString) }
      let privatePage = try ctx.unwrap(app.createTab(url: url, options: TabOpenOptions(switchToTab: true, workspaceID: privateWorkspace)),
                                       "its page")
      let pb = try await ctx.readyBrowser(d, w, privatePage.uuidString, fixtureReady: false)
      try await ctx.waitUntil("the incognito page loaded", timeout: 10) {
        let title = (try? await pb.evaluateJavaScript("document.title", userGesture: false)) ?? nil
        return title == "\"Tweaks fixture\""
      }
      await ctx.sleep(1.5)
      let privateShorts = (try? await pb.evaluateJavaScript("getComputedStyle(document.getElementById('shorts')).display", userGesture: false)) ?? nil
      ctx.expectEqual(privateShorts, "\"block\"", "Shorts show on the incognito page")
      let privateWorld = (try? await PageTweakRuntime.evaluate(pb, PageTweakScript.report)) as? [String: Any]
      ctx.expect(privateWorld?.isEmpty ?? true, "no tweak plan reached its world")
    }

    // Hide This, pointing at what to hide on a page (the agents' picker): their tests.
    s.addTests(at: "tweaks.hideThis")

    s.test("tweaks: a user command is a command under Yours; run, it goes to its workspace and opens its pages there, then runs Dew's command; a shortcut set for it is matched; off, it's gone",
           timeout: 60, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let library = app.library
      let before = Set(library.tweaks.map(\.id))
      ctx.onCleanup {
        for t in library.tweaks where !before.contains(t.id) { library.removeTweak(id: t.id) }
        app.setFocusMode(false)
      }
      let target = try await ctx.workspace(d, "Tweak morning", tree: [("start", [])], urls: [try ctx.fixture("/nav/c.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: target.ws) }
      let workspace = try ctx.unwrap(UUID(uuidString: target.ws).flatMap(library.workspace(withID:)), "the workspace")
      let a = try ctx.fixture("/nav/a.html"), b = try ctx.fixture("/nav/b.html")
      let morning = try library.addTweak(TweakRecipe(name: "Morning", emoji: "☀️", kind: .command, steps: [
        .object(["workspace": .string(workspace.displayTitle)]),
        .object(["open": .string(a.absoluteString)]),
        .object(["open": .object(["url": .string(b.absoluteString), "side": .bool(true)])]),
        .object(["run": .string(CommandID.focusMode.rawValue)]),
      ])).get()
      let id = UserCommands.id(morning.id)
      let row = try ctx.unwrap(env.paletteCommands().first { $0.id == id }, "its command-bar row")
      ctx.expectEqual(row.row.category, .yours, "under Yours")
      ctx.expectEqual(row.row.title, "Morning", "its name")

      env.run(id)
      try await ctx.waitUntil("its workspace, with both pages", timeout: 10) {
        app.currentWorkspace === workspace && workspace.tabs.contains { $0.url == a } && workspace.tabs.contains { $0.url == b }
      }
      try await ctx.waitUntil("then Dew's command ran (focus mode)", timeout: 5) { env.lastExecutedCommandID == .focusMode }

      // A shortcut set for it (Settings › Shortcuts lists it) is in the mapping the keys go through.
      let key = Shortcut("m", [.command, .option, .control])
      env.shortcuts.setShortcuts([key], for: id)
      ctx.onCleanup { env.shortcuts.resetToDefault(id) }
      ctx.expect(env.shortcuts.appMapping[id]?.contains(key) == true, "its shortcut is matched",
                 "remappable: \(env.shortcuts.remappableIDs.contains(id)), extra: \(env.shortcuts.extraRemappableOrder.count), standard: \(String(describing: env.shortcuts.standardMapping[id])), app: \(String(describing: env.shortcuts.appMapping[id])), saved: \(String(describing: env.shortcuts.settings.settings.remappedCommands[id.rawValue]))")

      library.setTweak(morning.id, on: false)
      ctx.expect(!env.paletteCommands().contains { $0.id == id }, "off: no row")
      ctx.expect(env.definition(id) == nil, "off: its id runs nothing")
    }
  }
}
