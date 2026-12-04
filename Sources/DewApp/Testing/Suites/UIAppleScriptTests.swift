#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import OSAKit

/// Dew's AppleScript dictionary, driven with the scripts Raycast and other launchers
/// send, compiled and run by AppleScript itself (OSAKit) and aimed at this build by its path. They run inside Dew, on a
/// thread of their own, so their events come to Dew's main thread through the Apple Event Manager as another app's do:
/// macOS stops an `osascript` Dew starts (-1743, "Not authorized to send Apple events", on a test Mac) and would ask
/// the person on a Mac at work, while a process's events to itself are never asked about. Scripts leave out `activate`:
/// macOS handles it, not the dictionary, and in background mode it would take the screen.
extension UISuites {
  func addAppleScriptTests(_ s: E2ESuite) {
    s.test("applescript: Chrome's terms: the front page, every page, open, switch, navigate, reload, back, close",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ws = await d.e2eCreateWorkspace(title: "AppleScript")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let a = try ctx.fixture("/nav/a.html").absoluteString, b = try ctx.fixture("/nav/b.html").absoluteString
      @MainActor func mainTitle() -> String? { app.primaryTabID.flatMap(app.tab)?.title }
      @MainActor func pages() -> [TabSummary] { UUID(uuidString: ws).map(app.pages(inWorkspace:)) ?? [] }

      // Opening: Chrome's two forms.
      let made = await Self.appleScript("tell front window to make new tab with properties {URL:\"\(a)\"}")
      try ctx.require(made.ok, "make new tab in the front window", made.err)
      ctx.expect(made.out.hasPrefix("tab id \""), "make answers with the new page", made.out)
      try await ctx.waitUntil("Nav A is the main page", timeout: 15) { mainTitle() == "Nav A" }
      let made2 = await Self.appleScript("make new tab at end of tabs of window 1 with properties {URL:\"\(b)\"}")
      try ctx.require(made2.ok, "make new tab at end of tabs of window 1", made2.err)
      try await ctx.waitUntil("Nav B is the main page", timeout: 15) { mainTitle() == "Nav B" }
      ctx.expectEqual(pages().count, 2, "both pages are in the workspace in front")

      // Reading: the lines launchers use most.
      let front = await Self.appleScript("get {URL, title} of active tab of front window")
      ctx.expectEqual(front.out, "{\"\(b)\", \"Nav B\"}", "URL and title of the active tab of the front window")
      ctx.expectEqual(await Self.appleScript("count tabs of front window").out, "2", "count tabs")
      let titles = await Self.appleScript("get title of every tab of front window")
      ctx.expect(titles.out.contains("\"Nav A\"") && titles.out.contains("\"Nav B\""), "title of every tab", titles.out)
      let windowID = await Self.appleScript("get id of front window as inches as string")
      ctx.expect(Int(windowID.out.trimmingCharacters(in: CharacterSet(charactersIn: "\""))) != nil,
                 "a window id is a number as text (Raycast reads it as inches)", windowID.out)
      let id = windowID.out.trimmingCharacters(in: CharacterSet(charactersIn: "\""))

      // Raycast's Chrome "search tabs" listing, as written (its favicon JavaScript left out).
      let listing = await Self.appleScript("""
        set _output to ""
        repeat with w in windows
          set _w_id to get id of w as inches as string
          set _tab_index to 1
          repeat with t in tabs of w
            set _title to get title of t
            set _url to get URL of t
            set _output to (_output & _title & "~~~" & _url & "~~~" & _w_id & "~~~" & _tab_index & linefeed)
            set _tab_index to _tab_index + 1
          end repeat
        end repeat
        _output
        """)
      try ctx.require(listing.ok, "Raycast's listing script", listing.err)
      let rows = listing.out.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).replacingOccurrences(of: "\\n", with: "\n").components(separatedBy: "\n").filter { !$0.isEmpty }
      let rowA = try ctx.unwrap(rows.first { $0.hasPrefix("Nav A~~~") }, "Nav A's row in \(rows)")
      let indexA = try ctx.unwrap(rowA.components(separatedBy: "~~~").last, "Nav A's index")
      ctx.expect(rowA.contains("~~~\(a)~~~\(id)~~~"), "the row has its URL and window id", rowA)

      // Raycast's Chrome "switch to tab", as written (`activate` left out).
      let switched = await Self.appleScript("""
        set _wnd to first window where id is \(id)
        set index of _wnd to 1
        set active tab index of _wnd to \(indexA)
        """)
      try ctx.require(switched.ok, "Raycast's switch script", switched.err)
      try await ctx.waitUntil("Nav A is the main page again", timeout: 5) { mainTitle() == "Nav A" }
      ctx.expectEqual(await Self.appleScript("get active tab index of front window").out, indexA, "active tab index reads back")
      let tooFar = await Self.appleScript("set active tab index of front window to 99")
      ctx.expect(!tooFar.ok && tooFar.err.contains("no tab 99"), "an index past the end is refused", tooFar.err)

      // Navigating, reloading, going back; Raycast's close.
      try ctx.require(await Self.appleScript("set URL of active tab of front window to \"\(b)\"").ok, "set URL")
      try await ctx.waitUntil("the page went to Nav B", timeout: 15) { mainTitle() == "Nav B" && pages().count == 2 }
      try ctx.require(await Self.appleScript("tell active tab of front window to reload").ok, "reload")
      try ctx.require(await Self.appleScript("go back active tab of front window").ok, "go back")
      try await ctx.waitUntil("back on Nav A", timeout: 15) { mainTitle() == "Nav A" }
      let refused = await Self.appleScript("make new tab with properties {URL:\"javascript:alert(1)\"}")
      ctx.expect(!refused.ok && refused.err.contains("execute"), "a new page at a javascript: address is refused", refused.err)
      try ctx.require(await Self.appleScript("close active tab of front window").ok, "close the active tab")
      try await ctx.waitUntil("one page left", timeout: 5) { pages().count == 1 }

      // A page that's gone is AppleScript's "can't get".
      let gone = await Self.appleScript("get URL of tab id \"00000000-0000-0000-0000-000000000000\"")
      ctx.expect(!gone.ok && gone.err.contains("-1728"), "a closed page can't be got", gone.err)
    }

    s.test("applescript: Dew's terms and Arc's: workspaces, spaces, select, pinned, properties, run command",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let one = await d.e2eCreateWorkspace(title: "AppleScript one")
      let two = await d.e2eCreateWorkspace(title: "AppleScript two")
      ctx.onCleanup {
        await d.e2eDeleteWorkspace(id: one)
        await d.e2eDeleteWorkspace(id: two)
        if let made = app.workspaces.first(where: { $0.title == "AppleScript made" }) { await d.e2eDeleteWorkspace(id: made.id.uuidString) }
      }
      await d.e2eSelectWorkspace(id: one)
      // `tabs` are every page of every workspace in sidebar order, and earlier specs leave workspaces holding /nav/a.html,
      // so this spec's page carries its own query for `first tab whose URL is` to find it and no other.
      let a = try ctx.fixture("/nav/a.html", ["applescript": one]).absoluteString, b = try ctx.fixture("/nav/b.html").absoluteString

      let titles = await Self.appleScript("get title of every workspace")
      ctx.expect(titles.out.contains("\"AppleScript one\"") && titles.out.contains("\"AppleScript two\""), "title of every workspace", titles.out)
      ctx.expectEqual(await Self.appleScript("get title of active workspace of front window").out, "\"AppleScript one\"", "the window's workspace")

      // A page made in a workspace not in front stays there, and the front one doesn't change.
      let made = await Self.appleScript("make new tab at workspace \"AppleScript two\" with properties {URL:\"\(b)\"}")
      try ctx.require(made.ok, "make new tab at a workspace", made.err)
      let page = try ctx.unwrap(made.out.components(separatedBy: "\"").dropFirst().first, "the new page's id in \(made.out)")
      ctx.expectEqual(app.tab(try ctx.unwrap(UUID(uuidString: page), "a page id"))?.workspaceID?.uuidString, two, "it's in that workspace")
      ctx.expectEqual(app.currentWorkspaceID?.uuidString, one, "the front workspace stayed")
      try ctx.require(await Self.appleScript("tell front window to make new tab with properties {URL:\"\(a)\"}").ok, "a page in the front one")

      // Arc's: a space focused through the window, a tab selected by id, every tab's properties.
      try ctx.require(await Self.appleScript("tell front window to tell space \"AppleScript two\" to focus").ok, "focus a space")
      try await ctx.waitUntil("AppleScript two is in front", timeout: 5) { app.currentWorkspaceID?.uuidString == two }
      try ctx.require(await Self.appleScript("tell front window to tell (first tab whose id is \"\(page)\") to select").ok, "select a tab")
      ctx.expectEqual(app.primaryTabID?.uuidString, page, "the page selected is the main page")
      let spaceTabs = await Self.appleScript("get id of every tab of space \"AppleScript two\"")
      ctx.expect(spaceTabs.out.contains(page), "id of every tab of a space", spaceTabs.out)
      let properties = await Self.appleScript("tell first window to get properties of every tab")
      ctx.expect(properties.ok && properties.out.contains("Nav B"), "properties of every tab (Arc's listing)", properties.err + properties.out)
      // Back to the other workspace by selecting one of its pages.
      try ctx.require(await Self.appleScript("select (first tab whose URL is \"\(a)\")").ok, "select a page in another workspace")
      try await ctx.waitUntil("AppleScript one is in front", timeout: 5) { app.currentWorkspaceID?.uuidString == one }

      // Pinned pages, as Dew says and as Arc says.
      try ctx.require(await Self.appleScript("set pinned of tab id \"\(page)\" to true").ok, "pin a page")
      ctx.expect(app.tab(UUID(uuidString: page)!)?.isPinned == true, "it's pinned")
      ctx.expectEqual(await Self.appleScript("get location of tab id \"\(page)\"").out, "\"pinned\"", "Arc's location says pinned")
      try ctx.require(await Self.appleScript("set pinned of tab id \"\(page)\" to false").ok, "unpin it")

      // Making a workspace.
      let workspace = await Self.appleScript("make new workspace with properties {title:\"AppleScript made\", icon:\"🧪\"}")
      try ctx.require(workspace.ok, "make new workspace", workspace.err)
      let madeWorkspace = app.workspaces.first { $0.title == "AppleScript made" }
      ctx.expectEqual(madeWorkspace?.icon, "🧪", "with its icon")
      ctx.expectEqual(app.currentWorkspaceID?.uuidString, one, "without going to it")

      // The command bar's commands.
      let ids = await Self.appleScript("get id of every command")
      ctx.expect(ids.out.contains("\"nextWorkspace\""), "id of every command", Self.scriptClip(ids.out))
      let ran = await Self.appleScript("run command \"nextWorkspace\"")
      try ctx.require(ran.ok, "run command by id", ran.err)
      try await ctx.waitUntil("it ran: another workspace is in front", timeout: 5) { app.currentWorkspaceID?.uuidString != one }
      let unknown = await Self.appleScript("run command \"no command is called this\"")
      ctx.expect(!unknown.ok && unknown.err.contains("no command"), "an unknown command is refused with dew's words", unknown.err)
      // What only the person runs, as through dew mcp: refused, and not listed.
      let links = app.preferences.showLinksOnHover
      let setting = await Self.appleScript("run command \"settings.toggleShowLinksOnHover\"")
      ctx.expect(!setting.ok && setting.err.contains("only the person"), "a setting is the person's to change", setting.err)
      ctx.expectEqual(app.preferences.showLinksOnHover, links, "and it didn't change")
      let paste = await Self.appleScript("run command \"pasteAndMatchStyle\"")
      ctx.expect(!paste.ok && paste.err.contains("only the person"), "pasting the clipboard into a page is the person's", paste.err)
      ctx.expect(!ids.out.contains("\"settings.") && !ids.out.contains("\"logOut\"") && !ids.out.contains("\"pasteAndMatchStyle\""),
                 "commands leaves them out", Self.scriptClip(ids.out))
      ctx.expectEqual(await Self.appleScript("exists command id \"logOut\"").out, "false", "Log Out isn't one of them")
    }

    s.test("applescript: execute javascript answers in AppleScript's values, dew {…} runs dew, and both stop with Allow agents off",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ws = await d.e2eCreateWorkspace(title: "AppleScript JavaScript")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let a = try ctx.fixture("/nav/a.html").absoluteString
      @MainActor func mainTitle() -> String? { app.primaryTabID.flatMap(app.tab)?.title }
      try ctx.require(await Self.appleScript("tell front window to make new tab with properties {URL:\"\(a)\"}").ok, "make new tab")
      try await ctx.waitUntil("Nav A is the main page", timeout: 15) { mainTitle() == "Nav A" }
      let page = try ctx.unwrap(app.primaryTabID?.uuidString, "the page's id")
      @MainActor func run(_ script: String) async -> ScriptRun {
        await Self.appleScript("execute active tab of front window javascript \"\(script)\"")
      }

      ctx.expectEqual(await run("document.title").out, "\"Nav A\"", "text")
      ctx.expectEqual(await run("40 + 2").out, "42", "a whole number")
      ctx.expectEqual(await run("[1, 'two', {a: true}, null]").out, "{1, \"two\", {a:true}, missing value}", "a list, a record and null")
      ctx.expectEqual(await run("new Promise(r => setTimeout(() => r(2.5), 50))").out, "2.5", "a promise, once it settles")
      ctx.expectEqual(await run("undefined").out, "missing value", "undefined")
      let thrown = await run("throw new Error('nope')")
      ctx.expect(!thrown.ok && thrown.err.contains("nope"), "an exception is the script's error", thrown.err)
      let compiled = await Self.appleScript("execute (first tab whose id is \"\(page)\") javascript \"location.pathname\"")
      ctx.expectEqual(compiled.out, "\"/nav/a.html\"", "a tab by id, as Raycast's Brave script finds one")

      // A javascript: address runs in the page. As a bookmarklet, with `void`: a javascript: address that comes to a string
      // replaces the page's document with that text (as in Chrome), so the title it set lasts only until the new, untitled
      // document, and whether the tab sees it in between is the engine's timing.
      try ctx.require(await Self.appleScript("set URL of active tab of front window to \"javascript:void(document.title='Changed')\"").ok,
                      "set URL to a javascript: address")
      let ran = await ctx.poll(timeout: 5) { mainTitle() == "Changed" }
      if !ran {
        let page = await run("JSON.stringify({title: document.title, text: (document.body ? document.body.innerText : '').slice(0, 40), url: location.href})")
        ctx.log("after the javascript: address: the tab's title \(mainTitle() ?? "nil"); the page \(page.out) \(page.err)")
      }
      try ctx.require(ran, "the script ran in the page", mainTitle() ?? "nil")
      ctx.expectEqual(await Self.appleScript("get URL of active tab of front window").out, "\"\(a)\"", "and the page kept its address")

      // dew, through AppleScript.
      let tabs = await Self.appleScript("dew {\"tabs\", \"--json\"}")
      ctx.expect(tabs.ok && tabs.out.contains(page), "dew {\"tabs\", \"--json\"}", tabs.err + Self.scriptClip(tabs.out))
      let info = await Self.appleScript("dew \"tab \(page)\"")
      ctx.expect(info.ok && info.out.contains("/nav/a.html"), "dew \"tab <id>\", split as a shell would", info.err + info.out)
      let bad = await Self.appleScript("dew {\"no-such-command\"}")
      ctx.expect(!bad.ok && bad.err.contains("no command"), "dew's refusal is the script's error", bad.err)
      let follow = await Self.appleScript("dew {\"console\", \"--follow\"}")
      ctx.expect(!follow.ok && follow.err.contains("--follow"), "--follow, which streams until it's stopped, is refused", follow.err)


      // With Allow agents off, both are refused with Chrome's number; the rest of the dictionary still answers.
      let on = app.preferences.allowCommandLineControl
      ctx.onCleanup { app.setBoolPreference(.allowCommandLineControl, on) }
      app.setBoolPreference(.allowCommandLineControl, false)
      let off = await run("document.title")
      ctx.expect(!off.ok && off.err.contains("Let agents control Dew") && off.err.contains("(12)"), "execute is off with Let agents control Dew off", off.err)
      let dewOff = await Self.appleScript("dew {\"tabs\"}")
      ctx.expect(!dewOff.ok && dewOff.err.contains("(12)"), "so is dew", dewOff.err)
      ctx.expect(await Self.appleScript("get URL of active tab of front window").ok, "reading pages needs no setting")
    }

    for (name, script) in [("execute every tab answers for each page, in order", "execute every tab of front window javascript \"location.pathname\""),
                           ("set URL of every tab to a javascript: address is refused, pointing to execute every tab",
                            "set URL of every tab of front window to \"javascript:document.title='Every'\"")] {
      s.test("applescript: \(name)", timeout: 60, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        let (d, _) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let ws = await d.e2eCreateWorkspace(title: "AppleScript every page")
        ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
        await d.e2eSelectWorkspace(id: ws)
        @MainActor func mainTitle() -> String? { app.primaryTabID.flatMap(app.tab)?.title }
        var ids: [UUID] = []
        for (path, title) in [("/nav/a.html", "Nav A"), ("/nav/b.html", "Nav B")] {
          let url = try ctx.fixture(path).absoluteString
          try ctx.require(await Self.appleScript("tell front window to make new tab with properties {URL:\"\(url)\"}").ok, "open \(path)")
          try await ctx.waitUntil("\(title) is the main page", timeout: 15) { mainTitle() == title }
          ids.append(try ctx.unwrap(app.primaryTabID, "its id"))
        }
        // In the window's order: the sidebar people have puts a new page at Main's top, so B above A.
        ctx.expectEqual(UUID(uuidString: ws).map(app.pages(inWorkspace:))?.map(\.id) ?? [], Array(ids.reversed()),
                        "the window shows the two pages, the newer first")
        let run = await Self.appleScript(script)
        if script.hasPrefix("execute") {
          ctx.expect(run.out == "{\"/nav/b.html\", \"/nav/a.html\"}", "one answer per page, in the window's order", run.err + run.out)
          let none = await Self.appleScript("execute (tabs of front window whose URL contains \"no-such-page\") javascript \"1\"")
          ctx.expect(none.ok && none.out == "{}", "no page matched: an empty list", none.err + none.out)
          // Arc's form, told to a page: one answer.
          let told = await Self.appleScript("tell front window\ntell active tab\nexecute javascript \"document.title\"\nend tell\nend tell")
          ctx.expectEqual(told.out, "\"Nav B\"", "execute told to a page, as Arc's scripts do")
          // The script gives up while the first page's script runs: the second page's never starts.
          let slow = "new Promise(r => setTimeout(() => { document.title = 'Ran'; r(1) }, 2000))"
          let gaveUp = await Self.appleScript("with timeout of 1 second\nexecute every tab of front window javascript \"\(slow)\"\nend timeout")
          ctx.expect(!gaveUp.ok && gaveUp.err.contains("(-1712)"), "the script timed out", gaveUp.err)
          try await Task.sleep(for: .seconds(3))
          ctx.expectEqual(app.tab(ids[0])?.title, "Nav A", "the second page's (A's) script never ran")
          // A New Page has no site and nothing to run in: missing value, alone or among pages, without asking.
          try ctx.require(await Self.appleScript("tell front window to make new tab").ok, "a New Page")
          try await ctx.waitUntil("the New Page is the main page", timeout: 10) { app.primaryTabID.flatMap(app.tab)?.isFreshNewPage == true }
          ctx.expectEqual(await Self.appleScript("execute active tab of front window javascript \"location.href\"").out, "missing value",
                          "execute in a New Page")
          let withNew = await Self.appleScript("execute every tab of front window javascript \"location.pathname\"")
          ctx.expect(withNew.ok && withNew.out.contains("\"/nav/a.html\"") && withNew.out.contains("\"/nav/b.html\"")
                     && withNew.out.contains("missing value"), "every tab with a New Page among them", withNew.err + withNew.out)
        } else {
          ctx.expect(!run.ok && run.err.contains("execute every tab"), "refused, pointing to execute every tab", run.err)
          try await Task.sleep(for: .milliseconds(500))
          ctx.expectEqual(ids.compactMap { app.tab($0)?.title }, ["Nav A", "Nav B"], "no page ran it")
          let everyURL = try ctx.fixture("/nav/a.html").absoluteString
          let plain = await Self.appleScript("set URL of every tab of front window to \"\(everyURL)\"")
          ctx.expect(plain.ok, "an ordinary address for every page is fine", plain.err)
          try await ctx.waitUntil("both pages went there", timeout: 10) { ids.allSatisfy { app.tab($0)?.title == "Nav A" } }
        }
      }
    }

    s.test("applescript: execute asks once per site, naming the app that sent it, and the answers hold",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { ctx in
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let permissions = try ctx.unwrap(delegate.agentPermissions, "agent permissions")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      // The scripts here are Dew's own events (`appleScript`): the app that sent them is Dew.
      let key = UISuites.ownAppKey()
      let asked = permissions.asks, attention = permissions.drawsAttention, on = app.preferences.allowCommandLineControl
      permissions.asks = true
      permissions.drawsAttention = false
      app.setBoolPreference(.allowCommandLineControl, true)
      ctx.onCleanup {
        permissions.asks = asked
        permissions.drawsAttention = attention
        app.setBoolPreference(.allowCommandLineControl, on)
        for question in permissions.questions { permissions.dismissed(question) }
        permissions.store.removeAll(agentKey: key)
        env.modals.dismiss()
      }
      permissions.store.removeAll(agentKey: key)
      let ws = await d.e2eCreateWorkspace(title: "AppleScript asks")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let a = try ctx.fixture("/nav/a.html")
      let site = try ctx.unwrap(AgentSite.site(of: a), "the fixture's site")
      try ctx.require(await Self.appleScript("tell front window to make new tab with properties {URL:\"\(a.absoluteString)\"}").ok, "make new tab")
      try await ctx.waitUntil("Nav A is the main page", timeout: 15) { app.primaryTabID.flatMap(app.tab)?.title == "Nav A" }
      ctx.expect(!permissions.hasOpenQuestion, "opening a page asks nothing")
      let script = "execute active tab of front window javascript \"document.title\""

      @MainActor func question() async throws -> AgentQuestion {
        try await ctx.waitUntil("Dew asks", timeout: 10) { permissions.questions.first?.site == site }
        return try ctx.unwrap(permissions.questions.first, "the open question")
      }
      // Don't allow: the script's error is -1743, and the rest of this session's are refused without asking.
      async let denied = Self.appleScript(script)
      let first = try await question()
      ctx.expectEqual(first.agent.key, key, "the question names the app that sent the script")
      ctx.expectEqual(first.agent.bundleIdentifier, Bundle.main.bundleIdentifier, "by its bundle")
      try await ctx.waitUntil("the card is up", timeout: 5) { E2EViewFrames.frame("promptModal.button.Don't allow", in: w) != nil }
      ctx.capture(w, "applescript-execute-asks")
      permissions.answer(first, .deny)
      let refused = await denied
      ctx.expect(!refused.ok && refused.err.contains("(-1743)"), "Don't allow is the script's error", refused.err)
      let again = await Self.appleScript(script)
      ctx.expect(!again.ok && again.err.contains("(-1743)") && !permissions.hasOpenQuestion, "and holds without asking again", again.err)

      // A script that gives up (its event's timeout passes) stops waiting: allowed afterwards, nothing runs late, and
      // the answer holds for the next run.
      permissions.store.removeAll(agentKey: key)
      async let gaveUp = Self.appleScript("with timeout of 2 seconds\nexecute active tab of front window javascript \"document.title = 'Late'\"\nend timeout")
      let late = try await question()
      let timedOut = await gaveUp
      ctx.expect(!timedOut.ok && timedOut.err.contains("(-1712)"), "the script timed out waiting", timedOut.err)
      try await ctx.waitUntil("Dew stopped waiting too", timeout: 5) { !late.isWaitedFor }
      permissions.answer(late, .session)
      try await Task.sleep(for: .seconds(1))
      ctx.expectEqual(app.primaryTabID.flatMap(app.tab)?.title, "Nav A", "allowed after the script gave up, it didn't run late")
      ctx.expectEqual(await Self.appleScript(script).out, "\"Nav A\"", "and the answer holds: the next run runs")
      ctx.expect(!permissions.hasOpenQuestion, "without asking")

      // Allow for this session: it runs, and the next one runs without asking.
      permissions.store.removeAll(agentKey: key)
      async let allowed = Self.appleScript(script)
      permissions.answer(try await question(), .session)
      ctx.expectEqual(await allowed.out, "\"Nav A\"", "allowed, it runs")
      ctx.expectEqual(await Self.appleScript(script).out, "\"Nav A\"", "and runs again without asking")
      ctx.expect(!permissions.hasOpenQuestion, "no question the second time")
    }

    s.test("applescript: make new window, in either mode, and close it", timeout: 60, requires: [.shellDriver]) { ctx in
      _ = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let services = try ctx.unwrap(delegate.services, "services")
      let before = services.windows.open.count
      let made = await Self.appleScript("make new window")
      try ctx.require(made.ok, "make new window", made.err)
      let id = try ctx.unwrap(made.out.components(separatedBy: "\"").dropFirst().first, "the window's id in \(made.out)")
      ctx.onCleanup { _ = await Self.appleScript("close (every window whose id is \"\(id)\")") }
      ctx.expectEqual(services.windows.open.count, before + 1, "a window opened")
      ctx.expectEqual(await Self.appleScript("get mode of window id \"\(id)\"").out, "\"normal\"", "a normal window")
      ctx.expect(delegate.commandSystem?.env.modals.modal == nil, "without the command bar open over it")
      let changeMode = await Self.appleScript("set mode of window id \"\(id)\" to \"incognito\"")
      ctx.expect(!changeMode.ok, "mode can't change once it's open", changeMode.err)
      try ctx.require(await Self.appleScript("close window id \"\(id)\"").ok, "close it")
      try await ctx.waitUntil("it closed", timeout: 5) { services.windows.open.filter { !$0.isClosed }.count == before }

      let incognito = await Self.appleScript("make new window with properties {mode:\"incognito\"}")
      try ctx.require(incognito.ok, "make new window in incognito mode", incognito.err)
      let privateID = try ctx.unwrap(incognito.out.components(separatedBy: "\"").dropFirst().first, "its id")
      ctx.onCleanup { _ = await Self.appleScript("close (every window whose id is \"\(privateID)\")") }
      ctx.expectEqual(await Self.appleScript("get {mode, incognito} of window id \"\(privateID)\"").out, "{\"incognito\", true}", "it shows a private workspace")
      try ctx.require(await Self.appleScript("close window id \"\(privateID)\"").ok, "close it")
    }
  }

  /// Opens this build in Script Editor, which shows its dictionary, and captures that window. Another app's window needs
  /// Screen Recording and the screen (not background mode), hence `.foreground`.
  static func addAppleScriptDictionaryCapture(_ s: E2ESuite) {
    s.test("applescript: Script Editor shows Dew's dictionary", timeout: 60, requires: [.captures, .foreground]) { ctx in
      if let why = E2ECapture.screenCaptureSkipReason { try ctx.envBlocked("a capture of another app's window: \(why)") }
      let editor = URL(fileURLWithPath: "/System/Applications/Utilities/Script Editor.app")
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = true
      let opened = try await NSWorkspace.shared.open([Bundle.main.bundleURL], withApplicationAt: editor, configuration: configuration)
      ctx.onCleanup { opened.terminate() }
      @MainActor func dictionaryWindow() -> CGWindowID? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.first { ($0[kCGWindowOwnerPID as String] as? pid_t) == opened.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 0 }
          .flatMap { $0[kCGWindowNumber as String] as? CGWindowID }
      }
      try await ctx.waitUntil("Script Editor shows the dictionary", timeout: 20) { dictionaryWindow() != nil }
      try? await Task.sleep(for: .seconds(2))  // its suites list fills in
      let id = try ctx.unwrap(dictionaryWindow(), "the dictionary window")
      let image = try ctx.unwrap(WindowServerCapture.windowsImage([id]), "a capture of it")
      if let png = E2ECapture.pngData(image) { _ = ctx.attach(png, name: "applescript-dictionary.png") }
      // Further down: the Browser Suite, then the Dew Suite, through the definitions pane's scroll bar (Accessibility).
      guard let bar = Self.tallestVerticalScrollBar(in: AXUIElementCreateApplication(opened.processIdentifier)) else {
        return ctx.log("no scroll bar found in Script Editor: only the first capture")
      }
      for (position, name) in [(0.45, "applescript-dictionary-middle.png"), (1.0, "applescript-dictionary-end.png")] {
        AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, position as CFNumber)
        try? await Task.sleep(for: .milliseconds(500))
        if let image = WindowServerCapture.windowsImage([id]), let png = E2ECapture.pngData(image) { _ = ctx.attach(png, name: name) }
      }
    }
  }

  /// The vertical scroll bar with the most height under `element`: Script Editor's definitions pane.
  private static func tallestVerticalScrollBar(in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
      var value: CFTypeRef?
      return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    func height(_ element: AXUIElement) -> CGFloat {
      guard let value = attribute(element, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return 0 }
      var size = CGSize.zero
      AXValueGetValue(value as! AXValue, .cgSize, &size)
      return size.height
    }
    var best: AXUIElement?
    if attribute(element, kAXRoleAttribute) as? String == kAXScrollBarRole,
       attribute(element, kAXOrientationAttribute) as? String == kAXVerticalOrientationValue {
      best = element
    }
    guard depth < 12, let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return best }
    for child in children {
      if let found = tallestVerticalScrollBar(in: child, depth: depth + 1), height(found) > best.map(height) ?? -1 { best = found }
    }
    return best
  }

  struct ScriptRun: Sendable {
    var status: Int32
    var out: String
    var err: String
    var ok: Bool { status == 0 }
  }

  /// `body` told to this build of Dew, by its path (unique to the run folder: never another checkout's dev Dew with the
  /// same bundle id).
  static func appleScript(_ body: String) async -> ScriptRun {
    await runAppleScript("tell application \"\(Bundle.main.bundlePath)\"\n\(body)\nend tell")
  }

  /// Compiles and runs AppleScript `source` on a thread of its own (the main thread must be free to handle the events it
  /// sends); the result in AppleScript's source form, as Script Editor and `osascript -s s` show it, or the error with
  /// its number.
  static func runAppleScript(_ source: String) async -> ScriptRun {
    await withCheckedContinuation { continuation in
      Thread.detachNewThread { continuation.resume(returning: compileAndRun(source)) }
    }
  }

  nonisolated private static func compileAndRun(_ source: String) -> ScriptRun {
    let script = OSAScript(source: source, language: OSALanguage(forName: "AppleScript"))
    var info: NSDictionary?
    func failure(_ info: NSDictionary?) -> ScriptRun {
      let number = (info?[OSAScriptErrorNumberKey] as? NSNumber)?.intValue ?? 0
      let message = info?[OSAScriptErrorMessageKey] as? String ?? "unknown error"
      return ScriptRun(status: 1, out: "", err: "\(message) (\(number))")
    }
    guard script.compileAndReturnError(&info) else { return failure(info) }
    var display: NSAttributedString?
    guard script.executeAndReturnDisplayValue(&display, error: &info) != nil else { return failure(info) }
    return ScriptRun(status: 0, out: display?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", err: "")
  }

  static func scriptClip(_ text: String) -> String { text.count > 300 ? String(text.prefix(300)) + "…" : text }
}
