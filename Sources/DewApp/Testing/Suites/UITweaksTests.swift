
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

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
      ctx.expectEqual(held?.action?.title, "Turn on", "its button")
      await ctx.sleep(0.6)
      ctx.capture(w, "tweaks-held-toast")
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
      menu.contentView = Self.siteMenuView(app: app, commands: commands, host: url.host(), pageURL: url, tabID: pageTab.id)
      menu.orderFront(nil)
      try await ctx.waitUntil("the site menu shows both tweaks", timeout: 5) {
        E2EViewFrames.frame("sitePreferences.tweak.\(shorts.id.uuidString)", in: menu) != nil
          && E2EViewFrames.frame("sitePreferences.tweak.\(gone.id.uuidString)", in: menu) != nil
          && E2EViewFrames.frame("sitePreferences.hideSomething", in: menu) != nil
      }
      await ctx.sleep(0.5)
      ctx.capture(menu, "site-menu-tweaks")
      menu.orderOut(nil)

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
      // Its site menu says so, without the account's tweaks and their switches.
      let privateMenu = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 640), styleMask: [.borderless], backing: .buffered,
                                 defer: false)
      ctx.env.registerOwnWindow(privateMenu)
      ctx.onCleanup { privateMenu.orderOut(nil) }
      let privateTab = try ctx.unwrap(library.tab(withID: privatePage), "the incognito page")
      privateMenu.contentView = Self.siteMenuView(app: app, commands: commands, host: url.host(), privateProfile: app.privateProfile(of: privateTab),
                                                  pageURL: url, tabID: privatePage)
      privateMenu.orderFront(nil)
      try await ctx.waitUntil("the incognito page's site menu says tweaks are off", timeout: 5) {
        E2EViewFrames.frame("sitePreferences.tweaks.incognito", in: privateMenu) != nil
      }
      ctx.expect(E2EViewFrames.frame("sitePreferences.tweak.\(shorts.id.uuidString)", in: privateMenu) == nil, "no tweak switches there")
      privateMenu.orderOut(nil)
    }

    // Hide This, pointing at what to hide on a page (the agents' picker): their tests.
    s.addTests(at: "tweaks.hideThis")

    s.test("tweaks: a command that presses something on a page clicks it, holds its key only on its site, and says so when it isn't there; a tweak shown before it's kept goes without a trace",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let library = app.library, services = app.services
      let before = Set(library.tweaks.map(\.id))
      ctx.onCleanup {
        services.pageTweaks.preview = nil
        for t in library.tweaks where !before.contains(t.id) { library.removeTweak(id: t.id) }
      }
      var parts = try ctx.unwrap(URLComponents(url: try ctx.fixture("/tweaks/page.html"), resolvingAgainstBaseURL: false), "fixture URL")
      parts.host = "tweaks.localhost"
      let url = try ctx.unwrap(parts.url, "fixture URL"), site = try ctx.unwrap(TweakCheck.site("tweaks.localhost"), "its site")
      let t = try await ctx.workspace(d, "Tweak press", tree: [("page", []), ("other", [])], urls: [url, try ctx.fixture("/nav/a.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
      try await ctx.clickRow(d, w, t["page"])
      let b = try await ctx.readyBrowser(d, w, t["page"], fixtureReady: false)
      @MainActor func js(_ script: String) async -> String? {
        guard let json = (try? await b.evaluateJavaScript(script, userGesture: false)) ?? nil else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed])) as? String ?? json
      }
      let target = LiveValue.object(["role": .string("button"), "name": .string("Next episode")])
      let next = try library.addTweak(TweakRecipe(name: "Next episode", emoji: "⏭️", kind: .command, scope: TweakWhere(site: site),
                                                  steps: [.object(["press": target])])).get()
      let id = UserCommands.id(next.id), key = Shortcut("n", [.option])
      env.shortcuts.setShortcuts([key], for: id)
      ctx.onCleanup { env.shortcuts.resetToDefault(id) }
      env.followUserCommands()
      ctx.expect(env.shortcuts.appMapping[id]?.contains(key) == true, "it holds its key on its site")
      env.run(id, keyboardShortcut: true)
      try await ctx.waitUntil("pressed once", timeout: 5) { await js("document.body.dataset.next || ''") == "1" }
      _ = await js("document.getElementById('next').remove()")
      env.run(id)
      try await ctx.waitUntil("it says it isn't there", timeout: 5) { app.toasts.visibleToasts.contains { $0.title == "Couldn't press “Next episode”" } }
      await ctx.sleep(0.6)
      ctx.capture(w, "tweak-press-missing")

      // Shown before it's kept: on the page, nowhere else, and gone with the card.
      let page = try ctx.unwrap(UUID(uuidString: t["page"]), "the page's id")
      services.pageTweaks.preview = (page, Tweak(recipe: TweakRecipe(name: "No news", kind: .page, scope: TweakWhere(site: site), steps: [
        .object(["hide": .object(["role": .string("region"), "name": .string("News")])])])))
      try await ctx.waitUntil("News hidden while it's shown", timeout: 5) { await js("getComputedStyle(document.getElementById('news')).display") == "none" }
      ctx.expect(!library.tweaks.contains { $0.recipe.name == "No news" }, "not kept")
      services.pageTweaks.preview = nil
      try await ctx.waitUntil("and back", timeout: 5) { await js("getComputedStyle(document.getElementById('news')).display") == "block" }

      try await ctx.clickRow(d, w, t["other"])
      try await ctx.waitUntil("on another site its key is the page's", timeout: 5) {
        env.followUserCommands()
        return env.definition(id) == nil && env.shortcuts.appMapping[id]?.contains(key) != true
      }
    }

    s.test("tweaks: a single key on a page's button runs on its site with single-key shortcuts off, before the page's own listener and from a frame, is typed in a field, is the page's on another site, and is off while one of Dew's commands has it",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let library = app.library, saved = env.settings.settings, before = Set(library.tweaks.map(\.id))
      ctx.onCleanup {
        env.modals.dismiss()
        for t in library.tweaks where !before.contains(t.id) { library.removeTweak(id: t.id) }
        env.settings.settings = saved
        env.shortcuts.rebuild()
      }
      // Classic as it comes: single keys off, and the website first when shortcuts clash.
      env.setMappingMode(.modern)
      env.setMappingMode(.classic)
      ctx.expect(!env.settings.settings.enableSingleKeyShortcuts && env.settings.settings.shortcutPreference == .preferWebsite, "Classic's own settings")
      var parts = try ctx.unwrap(URLComponents(url: try ctx.fixture("/tweaks/page.html"), resolvingAgainstBaseURL: false), "fixture URL")
      parts.host = "tweaks.localhost"
      let site = try ctx.unwrap(TweakCheck.site("tweaks.localhost"), "its site")
      let t = try await ctx.workspace(d, "Tweak key", tree: [("page", []), ("other", [])],
                                      urls: [try ctx.unwrap(parts.url, "fixture URL"), try ctx.fixture("/tweaks/page.html")])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
      let target = LiveValue.object(["role": .string("button"), "name": .string("Next episode")])
      let id = UserCommands.id(try library.addTweak(TweakRecipe(name: "Next episode", emoji: "⏭️", kind: .command, scope: TweakWhere(site: site),
                                                                steps: [.object(["press": target])])).get().id)
      env.shortcuts.setShortcuts([Shortcut("n")], for: id)
      ctx.onCleanup { env.shortcuts.resetToDefault(id) }

      /// The page, with a field, a frame of its own site, and a count of the N presses it sees: its first listener is the
      /// window's, in the capture phase, and the frame has one too.
      @MainActor func ready(_ name: String) async throws -> (any BrowserHandle, () async -> String) {
        try await ctx.clickRow(d, w, t[name])
        let b = try await ctx.readyBrowser(d, w, t[name], fixtureReady: false)
        _ = try await b.evaluateJavaScript("""
          (() => {
            const see = e => { if (e.key === 'n') document.body.dataset.seen = Number(document.body.dataset.seen || 0) + 1 };
            for (const type of ['keydown', 'keypress', 'keyup']) window.addEventListener(type, e => type === 'keydown' ? see(e) : e.key === 'n' && (document.body.dataset.seen = 'rest'), true);
            document.body.insertAdjacentHTML('afterbegin', '<input id="field"><iframe id="frame" style="display:block;width:300px;height:60px"></iframe>');
            const inside = document.getElementById('frame').contentWindow;
            inside.document.body.innerHTML = '<p>In a frame</p>';
            inside.addEventListener('keydown', see, true);
            return 1;
          })()
          """, userGesture: false)
        return (b, {
          let said = try? await b.evaluateJavaScript("[document.body.dataset.next || 0, document.body.dataset.seen || 0, document.getElementById('field').value].join(' ')",
                                                     userGesture: false)
          return (said ?? nil)?.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) ?? ""
        })
      }

      let (page, counts) = try await ready("page")
      try await ctx.env.ensureForeground(w)
      await E2EInput.click(at: try await ctx.windowPoint(for: "#text", handle: page), in: w)
      await E2EInput.press("n", in: w)
      let pressed = await ctx.poll(timeout: 5) { await counts() == "1 0 " }
      let pressedCounts = await counts()
      ctx.expect(pressed, "N presses the button, and the page doesn't see it (pressed, seen, typed)", pressedCounts)
      await E2EInput.click(at: try await ctx.windowPoint(for: "#frame", handle: page), in: w)
      let inFrame = await ctx.poll(timeout: 4) { ((try? await page.evaluateJavaScript("document.activeElement.id", userGesture: false)) ?? nil)?.contains("frame") == true }
      ctx.expect(inFrame, "the frame has the focus")
      await E2EInput.press("n", in: w)
      let framed = await ctx.poll(timeout: 5) { await counts() == "2 0 " }
      let framedCounts = await counts()
      ctx.expect(framed, "with the focus in a frame too, and the frame doesn't see it", framedCounts)
      await E2EInput.click(at: try await ctx.windowPoint(for: "#field", handle: page), in: w)
      try await ctx.waitUntil("the field has the keyboard", timeout: 4) { page.state.isEditableFocused }
      await E2EInput.press("n", in: w)
      let typed = await ctx.poll(timeout: 5) { await counts() == "2 rest n" }
      let typedCounts = await counts()
      ctx.expect(typed, "in a field N is typed", typedCounts)

      // Settings › Shortcuts shows the key as one that works, and as off, by name, once single keys are on and Copy link has
      // the key; light and dark.
      let appearance = NSApp.appearance
      ctx.onCleanup { NSApp.appearance = appearance }
      let copyLink = try ctx.unwrap(env.commandTitle(for: .copyLinkMainPage), "Copy link's name")
      for (key, off) in [(Shortcut("n"), String?.none), (Shortcut("l"), "Off while \(copyLink) has the same keys")] {
        env.settings.settings.enableSingleKeyShortcuts = off != nil
        env.settings.settings.shortcutPreference = off == nil ? .preferWebsite : .preferDew
        env.shortcuts.setShortcuts([key], for: id)
        await E2EInput.click(at: try await ctx.windowPoint(for: "#text", handle: page), in: w)
        env.followUserCommands()
        for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
          NSApp.appearance = NSAppearance(named: look)
          env.modals.present(.accountPreferences(.shortcuts))
          // The list draws only the rows in sight: search for it.
          try await ctx.waitUntil("the search field", timeout: 5) { UIAnchors.frame("preferences.shortcuts.search", in: w) != nil }
          let search = try ctx.unwrap(UIAnchors.frame("preferences.shortcuts.search", in: w), "the search field")
          await E2EInput.click(at: NSPoint(x: search.minX + 40, y: search.midY), in: w)
          try await ctx.waitUntil("the search field has the keyboard", timeout: 2) { w.firstResponder is NSTextView }
          await E2EInput.type("next ep", in: w, interval: 0.05)
          try await ctx.waitUntil("its row in Settings › Shortcuts", timeout: 5) { UIAnchors.frame("preferences.shortcuts.row.\(id.rawValue)", in: w) != nil }
          await ctx.sleep(0.6)
          ctx.expect((UIAnchors.frame("preferences.shortcuts.clash.\(id.rawValue)", in: w) != nil) == (off != nil), "why it's off, under its name")
          ctx.capture(w, "tweak-single-key-settings-\(off == nil ? "" : "off-")\(name)")
          env.modals.dismiss()
          await ctx.sleep(0.4)
        }
        ctx.expectEqual(env.shortcuts.keycaps(for: id), off == nil ? ["n"] : [], "its key in hints")
        ctx.expectEqual(env.shortcuts.offReason(key, for: id), off, "off in Settings")
      }
      await E2EInput.click(at: try await ctx.windowPoint(for: "#text", handle: page), in: w)
      await E2EInput.press("l", in: w)
      try await ctx.waitUntil("L copies the link, as ever", timeout: 5) { env.lastExecutedCommandID == .copyLinkMainPage }
      env.settings.settings.enableSingleKeyShortcuts = false
      env.settings.settings.shortcutPreference = .preferWebsite
      env.shortcuts.setShortcuts([Shortcut("n")], for: id)

      let (other, otherCounts) = try await ready("other")
      await E2EInput.click(at: try await ctx.windowPoint(for: "#text", handle: other), in: w)
      await E2EInput.press("n", in: w)
      let passed = await ctx.poll(timeout: 5) { await otherCounts() == "0 rest " }
      let passedCounts = await otherCounts()
      ctx.expect(passed, "on another site N is the page's", passedCounts)
    }

    s.test("tweaks: a rule closes a page of any site once it said one thing, now says another and is left, with Undo; one that said it from the start stays",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let library = app.library
      let status = PageTweakTarget(role: "region", name: "News")
      let trigger = RuleTrigger(had: PageCondition(part: status, text: ["The news"]), has: PageCondition(part: status, text: ["Delivered"]), pages: "/tweaks/page.html")
      let rule = try library.addTweak(TweakRecipe(name: "Close delivered orders", kind: .rule, scope: TweakWhere(site: "tweaks.localhost"),
                                                  steps: [RuleTweakStep.when(trigger).value, RuleTweakStep.closeAfterLeaving(seconds: 2).value])).get()
      ctx.onCleanup { library.removeTweak(id: rule.id) }
      var parts = try ctx.unwrap(URLComponents(url: try ctx.fixture("/tweaks/page.html"), resolvingAgainstBaseURL: false), "fixture URL")
      parts.host = "tweaks.localhost"
      let page = try ctx.unwrap(parts.url, "URL")
      let t = try await ctx.workspace(d, "Rules", tree: [("home", []), ("order", []), ("other", [])], urls: [try ctx.fixture("/nav/a.html"), page, page])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
      @MainActor func tab(_ id: String) -> BrowserTab? { UUID(uuidString: t[id]).flatMap { app.runtime.anyTab(withID: $0) } }
      @MainActor func closed(_ id: String) -> Bool { tab(id).map { $0.liveState.pendingDeletion } ?? true }
      @MainActor func says(_ words: String, _ b: any BrowserHandle) async {
        _ = try? await b.evaluateJavaScript("document.querySelector('#news p').textContent = '\(words)'", userGesture: false)
      }
      @MainActor func reads(_ b: any BrowserHandle) async -> PageReading.Answer? { await RuleTweakRuntime.read(b, [PageQuestion(trigger)])?.answers.first }

      try await ctx.clickRow(d, w, t["other"])
      let other = try await ctx.readyBrowser(d, w, t["other"], fixtureReady: false)
      try await ctx.waitUntil("Dew saw the first words on the other page", timeout: 10) { await reads(other)?.had == true }
      try await ctx.clickRow(d, w, t["order"])
      let order = try await ctx.readyBrowser(d, w, t["order"], fixtureReady: false)
      try await ctx.waitUntil("and on this one", timeout: 10) { await reads(order)?.had == true }
      await ctx.sleep(1)
      await says("Delivered today", order)
      ctx.expectEqual(await reads(order), .init(had: false, has: true), "what the page says now")
      await ctx.sleep(3)
      ctx.expect(!closed("order"), "never while it's shown")
      try await ctx.clickRow(d, w, t["home"])
      try await ctx.waitUntil("closed once left", timeout: 15) { closed("order") }
      let toast = try ctx.unwrap(app.toasts.visibleToasts.last { $0.title == "Page marked as done" }, "its toast")
      ctx.expect(toast.text.contains("” says “Delivered”"), "the toast says why", toast.text)
      await ctx.sleep(0.6)
      ctx.capture(w, "tweak-rule-closed")
      ctx.expect(!closed("other"), "the page that still says the first words stays")
      toast.action?.perform()
      try await ctx.waitUntil("Undo brings it back", timeout: 5) { !closed("order") }
    }

    // In the foreground: the needs-you cards show only while Dew is the active app.
    s.test("tweaks: a rule tells of a page in the background with a needs-you card (Go to page shows the page and ends it), and moves one to a folder in another workspace once it's left, with Undo",
           timeout: 200, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let library = app.library, needsYou = app.services.needsYou
      let status = PageTweakTarget(role: "region", name: "News")
      func says(_ words: String) -> PageCondition { PageCondition(part: status, text: [words]) }
      var parts = try ctx.unwrap(URLComponents(url: try ctx.fixture("/tweaks/page.html"), resolvingAgainstBaseURL: false), "fixture URL")
      parts.host = "tweaks.localhost"
      let page = try ctx.unwrap(parts.url, "URL")
      let work = try await ctx.workspace(d, "Work", tree: [("work", [])], urls: [try ctx.fixture("/nav/b.html")])
      let t = try await ctx.workspace(d, "Telling", tree: [("home", []), ("order", [])], urls: [try ctx.fixture("/nav/a.html"), page])
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: t.ws) }
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: work.ws) }
      let workID = try ctx.unwrap(UUID(uuidString: work.ws), "the other workspace")
      @MainActor func add(_ name: String, _ words: String, _ action: RuleTweakStep) throws -> Tweak {
        let trigger = RuleTrigger(had: says("The news"), has: says(words))
        let rule = try library.addTweak(TweakRecipe(name: name, kind: .rule, scope: TweakWhere(site: "tweaks.localhost"),
                                                    steps: [RuleTweakStep.when(trigger).value, action.value])).get()
        ctx.onCleanup { library.removeTweak(id: rule.id) }
        return rule
      }
      _ = try add("Tell me", "Changes requested", .needsYou)
      _ = try add("File it", "Delivered", .moveAfterLeaving(seconds: 2, to: RulePlace(workspaceID: workID, folder: "Done")))
      let orderID = try ctx.unwrap(UUID(uuidString: t["order"]), "the page")
      let order = try ctx.unwrap(app.runtime.anyTab(withID: orderID), "its page")
      @MainActor func now(_ words: String, _ b: any BrowserHandle) async {
        _ = try? await b.evaluateJavaScript("document.querySelector('#news p').textContent = '\(words)'", userGesture: false)
      }
      @MainActor func card() -> NeedsYou.Entry? { needsYou.cards(for: needsYou.host(of: app)).first { $0.kind == .pageRule && $0.tabID == orderID } }

      try await ctx.clickRow(d, w, t["order"])
      let b = try await ctx.readyBrowser(d, w, t["order"], fixtureReady: false)
      await ctx.sleep(1)
      try await ctx.clickRow(d, w, t["home"])
      try await ctx.waitUntil("the other page shows", timeout: 5) { ctx.isDisplayed(d, w, t["home"]) }
      await ctx.sleep(1)
      ctx.expect(card() == nil, "nothing to tell yet")
      await now("Changes requested", b)
      // Nobody touches anything: Dew's own look, about once a minute.
      try await ctx.waitUntil("its card", timeout: 80) { card().flatMap { E2EViewFrames.frame("needsYou.card.\($0.id)", in: w) } != nil }
      let entry = try ctx.unwrap(card(), "the card")
      ctx.expectEqual(entry.title, "“Changes requested” on tweaks.localhost", "what it says, and the site")
      ctx.expectEqual(entry.line, order.drawnRowTitle, "the page")
      ctx.expectEqual(needsYou.gateLog.last { $0.id == entry.id }?.posts, false, "a card, so no notification")
      await ctx.sleep(0.6)
      ctx.capture(w, "tweak-rule-needs-you")
      let goTo = try ctx.unwrap(E2EViewFrames.frame("needsYou.goTo.\(entry.id)", in: w), "its Go to page")
      await E2EInput.click(at: NSPoint(x: goTo.midX, y: goTo.midY), in: w)
      try await ctx.waitUntil("the page shows and its card is gone", timeout: 5) { ctx.isDisplayed(d, w, t["order"]) && card() == nil }

      await now("Delivered", b)
      try await ctx.clickRow(d, w, t["home"])
      try await ctx.waitUntil("moved once left", timeout: 15) { order.workspace?.id == workID }
      ctx.expectEqual(order.folderID.flatMap { order.workspace?.folder(withID: $0)?.name }, "Done", "in its folder")
      let toast = try ctx.unwrap(app.toasts.visibleToasts.last { $0.title.hasPrefix("Page moved to “Done” in") }, "its toast")
      await ctx.sleep(0.6)
      ctx.capture(w, "tweak-rule-moved")
      toast.action?.perform()
      try await ctx.waitUntil("Undo brings it back", timeout: 5) { order.workspace?.id.uuidString == t.ws && order.folderID == nil }
      ctx.expect(library.workspace(withID: workID)?.folders.isEmpty == true, "and takes the folder it made away")
      ctx.expect(ctx.isDisplayed(d, w, t["home"]), "without going to it")
    }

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

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  /// The site menu as a window's content, for the tweak suites (UITweaksTests.swift): `SitePreferencesView`, 350 wide,
  /// as the title pill's popover shows it, on the window's background.
  static func siteMenuView(app: AppState, commands: CommandSystem, host: String?, privateProfile: ProfileKind? = nil, pageURL: URL?,
                           tabID: UUID?) -> NSView {
    let root = SiteMenuRoot()
    root.wantsLayer = true
    root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    guard let editor = commands.sitePreferenceEditor(host: host, privateProfile: privateProfile, pageURL: pageURL) else { return root }
    let content = SitePreferencesView(editor: editor, env: commands.env, app: app, showsWebsiteData: true, tabID: tabID)
    content.frame = CGRect(x: 0, y: 0, width: 350, height: content.height(width: 350))
    root.addSubview(content)
    root.content = content
    return root
  }

  private final class SiteMenuRoot: NSView {
    weak var content: SitePreferencesView?
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      // Its height again once it's in the window (its rows measured there).
      if let content { content.frame = CGRect(x: 0, y: 0, width: 350, height: content.height(width: 350)) }
    }
  }
}
