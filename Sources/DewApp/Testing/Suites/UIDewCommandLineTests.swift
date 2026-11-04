import AppKit
import DewCore

/// The `dew` command line tool, run as a user or an agent runs it: the binary inside the app, over
/// the profile's socket, with the app in the background. Opens, reads and clicks in a fixture page, takes a window
/// screenshot, changes a setting and a shortcut (both restored), then marks the page done; runs steps as a batch, and
/// reads a long page in parts.
extension UISuites {
  /// The agents' picker's script for what a pick at a point hands the agent (its scale), from the agents' tests'
  /// provider (`UIDewCommandLineAgentParts`); nil in a build without it.
  @MainActor static var agentPickScript: (@MainActor (CGPoint, Double) -> String)?
  /// Dew Agent's click gate on a page (`dew` as a chat's step runs it), given the test's commands, the page's browser and
  /// id, and its `js`, `put` and `clicks`; set as `agentPickScript` is.
  @MainActor static var judgedClickChecks: (@MainActor (E2EContext, DewCommands, any BrowserHandle, String,
                                                        @escaping @MainActor (String) async -> Any?,
                                                        @escaping @MainActor (String) async -> Void,
                                                        @escaping @MainActor () async -> String) async throws -> Void)?

  func addDewCommandLineTests(_ s: E2ESuite) {
    s.test("dew cli: Settings' Install button links the tool, and its row goes with the switch",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-\(UUID().uuidString)", isDirectory: true)
      DewCommandInstall.directoriesOverride = [scratch]
      let on = app.preferences.allowCommandLineControl
      ctx.onCleanup {
        DewCommandInstall.directoriesOverride = nil
        app.setBoolPreference(.allowCommandLineControl, on)
        env.modals.dismiss()
        try? FileManager.default.removeItem(at: scratch)
      }
      app.setBoolPreference(.allowCommandLineControl, true)
      env.modals.present(.accountPreferences(.advanced))
      let button = try await ctx.visibleControl("preferences.button.dewInstall", in: w, "Install button", scrollingIn: "preferences.advanced.list")
      await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
      let link = scratch.appendingPathComponent("dew")
      try await ctx.waitUntil("the link was made", timeout: 8) { (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil }
      ctx.expectEqual(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path),
                      DewInstaller.tool(inApp: Bundle.main.bundleURL).path, "it points at the tool in the app")
      try await ctx.waitUntil("the folder isn't on any PATH, so the row offers the line to add", timeout: 8) {
        E2EViewFrames.frame("preferences.button.dewCopyPathLine", in: w) != nil
      }
      let toggle = try await ctx.visibleControl("preferences.toggle.Control Dew from the command line", in: w, "the switch", scrollingIn: "preferences.advanced.list")
      await E2EInput.click(at: NSPoint(x: toggle.midX, y: toggle.midY), in: w)
      try await ctx.waitUntil("the switch went off", timeout: 3) { !app.preferences.allowCommandLineControl }
      try await ctx.waitUntil("the row went with it", timeout: 3) { E2EViewFrames.frame("preferences.button.dewCopyPathLine", in: w) == nil }
    }

    s.test("dew cli: open, read, click, screenshot, settings and shortcuts through the dew tool",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }

      let ws = await d.e2eCreateWorkspace(title: "Dew CLI")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)

      let page = try ctx.fixture("/nav/a.html")
      let opened = await dew("open", page.absoluteString, "--wait", "--timeout", "15")
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the new page's id")

      // What can't be used is refused: any of these could take the whole app down, or act on the wrong thing.
      for bad in [["click", "nan,1"], ["click", "1e300,0"], ["scroll", "nan"], ["ui", "click", "nan,1"], ["ui", "scroll", "inf"],
                  ["history", "--limit", "-1"], ["wait", "--timeout", "inf"], ["workspaces", "delete"], ["workspaces", "archive"],
                  ["type", "hello", "--sumbit"], ["workspaces", "delete", ""], ["workspaces", "archive", ""],
                  ["workspaces", "rename", "", "Renamed"], ["tab", ""], ["close", ""], ["js", "1", "--tab", ""]] {
        let result = await dewArgs(bad)
        ctx.expectEqual(result.status, 2, "dew \(bad.joined(separator: " ")) is a usage error")
      }
      ctx.expect(app.currentWorkspace?.id.uuidString == ws, "the workspace in front is still there")
      ctx.expectEqual(await dew("go", "-9223372036854775808").status, 1, "a number that isn't a page")

      // What isn't clearly one workspace or page is refused: nothing here may delete or close anything.
      let workspacesBefore = app.workspaces.count, pagesBefore = app.tabs.count
      // Three characters of an id: too short to be one, and if they're all digits, a number that isn't in the list.
      for vague in [["workspaces", "delete", "999"], ["workspaces", "delete", "dew cl"], ["workspaces", "archive", "dew cl"],
                    ["workspaces", "delete", ws.prefix(3).lowercased()], ["close", "999"], ["close", id.prefix(3).lowercased()]] {
        ctx.expectEqual(await dewArgs(vague).status, 1, "dew \(vague.joined(separator: " ")) is refused")
      }
      ctx.expectEqual(app.workspaces.count, workspacesBefore, "no workspace went")
      ctx.expectEqual(app.tabs.count, pagesBefore, "no page went")
      ctx.expectEqual(await dew("tabs", "--workspace", "dew cl").status, 0, "part of a title is enough just to read")
      ctx.expectEqual(await dew("tab", String(id.prefix(8))).status, 0, "a page by its short id")

      // Opened behind, it loads when waited for, and reading a page that isn't loaded reads the page.
      let behind = await dew("open", page.absoluteString, "--background", "--wait", "--timeout", "15")
      ctx.expectEqual(behind.status, 0, "dew open --background --wait")
      let behindID = try ctx.unwrap((behind.json as? [String: Any])?["id"] as? String, "the page opened behind")
      ctx.expectEqual(await dew("js", "document.title", "--tab", behindID).json as? String, "Nav A", "dew js in a page opened behind")
      let another = await dew("open", try ctx.fixture("/nav/c.html").absoluteString, "--background")
      let anotherID = try ctx.unwrap((another.json as? [String: Any])?["id"] as? String, "a page opened behind, not waited for")
      let read = await dew("text", "--tab", anotherID)
      ctx.expect((read.json as? String)?.contains("Nav C") == true, "dew text on a page that wasn't loaded reads it", "\(read.json ?? "") \(read.stderr)")

      // Waiting for a navigation sees the new page, and a redirect doesn't keep it waiting.
      let onward = await dew("navigate", try ctx.fixture("/slow", ["ms": "800", "title": "Slow target"]).absoluteString, "--tab", behindID, "--wait", "--timeout", "15")
      ctx.expectEqual(onward.status, 0, "dew navigate --wait")
      ctx.expectEqual(await dew("js", "document.title", "--tab", behindID).json as? String, "Slow target", "--wait ended on the new page")

      // Waiting on a page doesn't keep a link from another app from coming forward; Dew's own actions, a moment, do.
      let slowPage = try ctx.fixture("/slow", ["ms": "1500", "title": "Slower target"]).absoluteString
      let waiting = Task { await dew("navigate", slowPage, "--tab", behindID, "--wait", "--timeout", "15").status }
      let behindTab = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: behindID)!), "the page opened behind")
      try await ctx.waitUntil("the page is loading", timeout: 5) {
        if case .loading = behindTab.liveState.loadState { return true }
        return false
      }
      ctx.expectEqual(AppActivation.dewCommandsRunning, 0, "nothing is held while a command waits on a page")
      ctx.expectEqual(await waiting.value, 0, "the wait finished")
      let running = Task { await dew("run", "toggleLeftPanel").status }
      try await ctx.waitUntil("dew run keeps Dew's focus away while it runs", timeout: 5) { AppActivation.dewCommandsRunning > 0 }
      ctx.expectEqual(await running.value, 0, "dew run")
      ctx.expectEqual(AppActivation.dewCommandsRunning, 0, "and lets go after")
      ctx.expectEqual(await dew("run", "toggleLeftPanel").status, 0, "the sidebar back as it was")

      // text= finds the thing, not what holds it, and a <progress> on the page doesn't throw.
      _ = await dew("js", "document.body.insertAdjacentHTML('afterbegin', '<progress value=3 max=10 style=\"display:block\"></progress><div id=wrap style=\"height:300px\"><span id=lone>Only here</span></div>'); window.__hit = null; document.addEventListener('click', e => window.__hit = e.target.id, true); 1", "--tab", id)
      let textClick = await dew("click", "text=nly her", "--tab", id)
      ctx.expectEqual(textClick.status, 0, "dew click text=")
      ctx.expectEqual(await dew("js", "window.__hit", "--tab", id).json as? String, "lone", "it clicked the text, not its wrapper")
      _ = await dew("js", "location.href = '/nav/a.html'; 1", "--tab", id)
      _ = await dew("wait", "--tab", id, "--timeout", "10")

      // A click that navigates a moment later: --wait sees it through, where the wait after it would have been too soon.
      let later = try ctx.fixture("/slow", ["ms": "300", "title": "Later target"]).absoluteString
      _ = await dew("js", "document.body.insertAdjacentHTML('afterbegin', `<button id=later style=\"display:block\" onclick=\"setTimeout(() => location.href = \(DewCommands.jsString(later).replacingOccurrences(of: "\"", with: "'")), 500)\">Later</button>`); 1", "--tab", id)
      ctx.expectEqual(await dew("click", "#later", "--tab", id, "--wait", "--timeout", "15").status, 0, "dew click --wait")
      ctx.expectEqual(await dew("js", "document.title", "--tab", id).json as? String, "Later target", "click --wait ended on the page it led to")
      _ = await dew("navigate", page.absoluteString, "--tab", id, "--wait", "--timeout", "10")

      // A page behind another takes input too (`wake`): it reports itself hidden, and Chromium would hold the events.
      ctx.expectEqual(await dew("js", "document.hidden", "--tab", behindID).json as? Bool, true, "the page behind is hidden")
      _ = await dew("js", "document.body.insertAdjacentHTML('afterbegin', '<button id=hit style=\"display:block\" onclick=\"window.__hits=(window.__hits||0)+1\">Hit</button><input id=field>'); document.addEventListener('keydown', e => window.__key = e.key); document.documentElement.style.height = '5000px'; 1", "--tab", behindID)
      ctx.expectEqual(await dew("click", "#hit", "--tab", behindID).status, 0, "dew click on the page behind")
      ctx.expectEqual(await dew("js", "window.__hits", "--tab", behindID).json as? Int, 1, "the click got there")
      ctx.expectEqual(await dew("type", "typed", "--into", "#field", "--tab", behindID).status, 0, "dew type on the page behind")
      ctx.expectEqual(await dew("js", "document.getElementById('field').value", "--tab", behindID).json as? String, "typed", "the typing got there")
      ctx.expectEqual(await dew("key", "x", "--tab", behindID).status, 0, "dew key on the page behind")
      ctx.expectEqual(await dew("js", "window.__key", "--tab", behindID).json as? String, "x", "the key got there")
      // `dew key` is for the page. With Dew active, Dew's shortcuts must not run first: x would never arrive, and these
      // would close the page in front and open one. Only a run with Dew in front can fail here: a VM, not background
      // mode.
      let pagesBeforeKeys = app.tabs.count
      for (keys, seen) in [("cmd+w", "w"), ("cmd+t", "t"), ("d", "d")] {
        ctx.expectEqual(await dew("key", keys, "--tab", behindID).status, 0, "dew key \(keys)")
        ctx.expectEqual(await dew("js", "window.__key", "--tab", behindID).json as? String, seen, "the page got \(keys)")
      }
      ctx.expectEqual(app.tabs.count, pagesBeforeKeys, "and Dew did nothing with them")
      ctx.expect(app.primaryTabID?.uuidString == id, "the page in front is still in front")
      let scrolled = await dew("scroll", "200", "--tab", behindID)
      ctx.expectEqual((scrolled.json as? [String: Any])?["scrollY"] as? Int, 200, "dew scroll on the page behind says where it ended")
      ctx.expectEqual(await dew("js", "Math.round(scrollY)", "--tab", behindID).json as? Int, 200, "and it is there")
      // A box in a page that scrolls too: the answer is about what moved. At its end, a wheel moves the page instead.
      _ = await dew("js", "document.body.insertAdjacentHTML('afterbegin', '<div id=box style=\"height:100px;overflow:auto\"><div style=\"height:1000px\"></div></div><iframe id=frame srcdoc=\"x\" style=\"display:block\"></iframe>'); 1", "--tab", behindID)
      let boxScrolled = (await dew("scroll", "100", "--selector", "#box", "--tab", behindID)).json as? [String: Any]
      ctx.expectEqual(boxScrolled?["scroller"] as? String, "div#box", "dew scroll --selector names the box")
      ctx.expectEqual(boxScrolled?["scrollY"] as? Int, 100, "and says where the box ended")
      ctx.expectEqual(await dew("js", "document.getElementById('box').scrollTop", "--tab", behindID).json as? Int, 100, "and it is there")
      let boxEnd = (await dew("scroll", "bottom", "--selector", "#box", "--tab", behindID)).json as? [String: Any]
      ctx.expectEqual(boxEnd?["scrollY"] as? Int, 900, "dew scroll bottom --selector moves the box")
      let pageAtEnd = await dew("js", "Math.round(scrollY)", "--tab", behindID).json as? Int ?? 0
      let chained = (await dew("scroll", "100", "--selector", "#box", "--tab", behindID)).json as? [String: Any]
      ctx.expect(chained?["scroller"] == nil, "with the box at its end, the wheel moves the page")
      ctx.expectEqual(chained?["scrollY"] as? Int, pageAtEnd + 100, "and it says where the page ended")
      ctx.expectEqual((await dew("scroll", "50", "--selector", "#frame", "--tab", behindID)).json.flatMap { ($0 as? [String: Any])?["scroller"] as? String }, "frame", "over a frame it says so, with no made-up number")
      ctx.expectEqual(await dew("scroll", "top", "--selector", "#frame", "--tab", behindID).status, 1, "dew scroll top refuses a frame")
      let behindShot = await dew("screenshot", "behind.png", "--tab", behindID)
      ctx.expect(behindShot.status == 1 && behindShot.stderr.contains("dew go"), "with no window it has no picture, and says what to do", behindShot.stderr)
      ctx.expect(app.primaryTabID?.uuidString == id, "none of that switched the page in front")

      // A limit shorter than the 3 s a navigation gets to begin: nothing began, so it isn't a page still loading.
      ctx.expectEqual(await dew("key", "tab", "--tab", id, "--wait", "--timeout", "1").status, 0, "a short --wait on input that navigates nowhere")

      // A page with an alert open answers nothing until it's answered: refused at once, and nothing lands afterwards.
      _ = await dew("js", "document.body.insertAdjacentHTML('afterbegin', '<button id=hit style=\"display:block\" onclick=\"window.__hits=(window.__hits||0)+1\">Hit</button>'); window.__hits = 0; setTimeout(() => alert('asking'), 0); 1", "--tab", id)
      try await ctx.waitUntil("the alert is up", timeout: 3) { await dew("dialog").json.map { "\($0)".contains("asking") } == true }
      for blocked in [["click", "#hit"], ["key", "enter"], ["type", "x"], ["scroll", "100"], ["js", "1"], ["text"]] {
        let started = Date()
        let refused = await dewArgs(blocked + ["--tab", id])
        ctx.expectEqual(refused.status, 1, "dew \(blocked[0]) with an alert open")
        ctx.expect(refused.stderr.contains("dew dialog"), "and it says what to do", refused.stderr)
        ctx.expect(Date().timeIntervalSince(started) < 3, "straight away", "\(Date().timeIntervalSince(started)) s")
      }
      // A picture of the page can't be had, but the window's shows the alert: neither may hang.
      let started = Date()
      ctx.expectEqual(await dew("screenshot", "asking.png", "--page").status, 1, "dew screenshot --page with an alert open")
      let asking = await dew("screenshot", "asking.png")
      ctx.expect(asking.status == 0, "dew screenshot with an alert open", asking.stderr)
      ctx.expect(Date().timeIntervalSince(started) < 5, "both straight away", "\(Date().timeIntervalSince(started)) s")
      let queued = await dew("js", "window.__queued = 1", "--tab", id)
      ctx.expect(queued.status == 1 && queued.stderr.contains("nothing was done"), "dew js is refused too", queued.stderr)
      ctx.expectEqual(await dew("dialog", "accept").status, 0, "dew dialog accept")
      try await Task.sleep(for: .milliseconds(400))
      ctx.expectEqual(await dew("js", "window.__hits", "--tab", id).json as? Int, 0, "the refused click never landed")
      let neverRan = await dew("js", "window.__queued === undefined", "--tab", id).json as? Bool
      ctx.expectEqual(neverRan, true, "the refused script never ran, not even afterwards")

      // Input that opens one is done: it says so at once. The script that opens one gets the same answer as the alert above.
      _ = await dew("js", "document.getElementById('hit').onclick = () => { window.__hits += 1; alert('clicked') }; 1", "--tab", id)
      let asks = await dew("click", "#hit", "--tab", id)
      ctx.expectEqual(asks.status, 0, "a click that opens an alert")
      ctx.expect((asks.json as? [String: Any])?["dialog"] != nil, "says what's asking", "\(asks.json ?? "")")
      ctx.expectEqual(await dew("dialog", "accept").status, 0, "answered")
      try await ctx.waitUntil("the page runs again", timeout: 3) { await dew("js", "window.__hits", "--tab", id).json as? Int == 1 }
      let scripted = await dew("js", "window.__ran = 1; alert('from a script')", "--tab", id)
      ctx.expectEqual(scripted.status, 1, "dew js that opens an alert")
      ctx.expect(scripted.stderr.contains("may have done") && !scripted.stderr.contains("nothing was"), "says the script ran", scripted.stderr)
      ctx.expectEqual(await dew("dialog", "dismiss").status, 0, "answered")
      ctx.expectEqual(await dew("js", "window.__ran", "--tab", id).json as? Int, 1, "it had")

      // Part of the input went through before the alert: it says so, and what's left isn't sent.
      _ = await dew("js", "window.__hits = 0; document.getElementById('hit').onclick = () => { window.__hits += 1; alert('first of two') }; document.addEventListener('keydown', e => { window.__keys = (window.__keys || '') + e.key; if (e.key === 'a') alert('after a') }); 1", "--tab", id)
      let twice = await dew("click", "#hit", "--double", "--tab", id)
      ctx.expectEqual(twice.status, 1, "a double click whose first click opens an alert")
      ctx.expect(twice.stderr.contains("partway") && !twice.stderr.contains("nothing was"), "says the first click landed", twice.stderr)
      ctx.expectEqual(await dew("dialog", "accept").status, 0, "answered")
      try await ctx.waitUntil("the page runs again", timeout: 3) { await dew("js", "window.__hits", "--tab", id).json as? Int == 1 }
      let keys = await dew("key", "a b", "--tab", id)
      ctx.expectEqual(keys.status, 1, "keys whose first opens an alert")
      ctx.expect(keys.stderr.contains("partway") && !keys.stderr.contains("nothing was"), "says the first key landed", keys.stderr)
      ctx.expectEqual(await dew("dialog", "accept").status, 0, "answered")
      try await ctx.waitUntil("the page runs again", timeout: 3) { await dew("js", "window.__keys", "--tab", id).json as? String == "a" }

      // The tool gives up on a page that's busy: when the page comes back, the click doesn't land after all.
      _ = await dew("js", "document.getElementById('hit').onclick = () => { window.__hits += 1 }; window.__hits = 0; setTimeout(() => { const end = Date.now() + 2500; while (Date.now() < end); }, 0); 1", "--tab", id)
      try await Task.sleep(for: .milliseconds(200))
      ctx.expectEqual(await dew("--timeout", "1", "click", "#hit", "--tab", id).status, 1, "the tool gave up")
      try await Task.sleep(for: .seconds(2))
      ctx.expectEqual(await dew("js", "window.__hits", "--tab", id).json as? Int, 0, "and nothing landed once the page was back")
      _ = await dew("navigate", page.absoluteString, "--tab", id, "--wait", "--timeout", "10")

      let tabs = await dew("tabs")
      ctx.expect((tabs.json as? [[String: Any]])?.contains { $0["id"] as? String == id } == true, "dew tabs lists the page", "\(tabs.json ?? "")")
      ctx.expectEqual(await dew("js", "document.title").json as? String, "Nav A", "dew js reads the page")

      let elements = await dew("elements")
      let links = ((elements.json as? [String: Any])?["elements"] as? [[String: Any]]) ?? []
      ctx.expect(links.contains { $0["name"] as? String == "B" }, "dew elements lists the B link", "\(links.prefix(6))")
      let clicked = await dew("click", "#to-b")
      ctx.expectEqual(clicked.status, 0, "dew click")
      _ = await dew("wait", "--timeout", "10")
      try await ctx.waitUntil("the click went to /nav/b.html", timeout: 10) {
        app.tab(UUID(uuidString: id)!)?.url?.path == "/nav/b.html"
      }

      let shot = await dew("screenshot", "window.png")
      let info = shot.json as? [String: Any]
      let file = scratch.appendingPathComponent("window.png")
      ctx.expect(shot.status == 0 && FileManager.default.fileExists(atPath: file.path), "dew screenshot wrote window.png", shot.stderr)
      let image = NSImage(contentsOf: file)
      ctx.expect((image?.size.width ?? 0) > 100 && (info?["width"] as? Int ?? 0) > 100, "the screenshot has the window in it", "\(info ?? [:])")

      let hints = app.preferences.reduceHints
      ctx.onCleanup { app.setBoolPreference(.reduceHints, hints) }
      let set = await dew("settings", "set", "reduce-hints", hints ? "off" : "on")
      ctx.expect(set.status == 0 && app.preferences.reduceHints == !hints, "dew settings set changes the preference", set.stderr)
      ctx.expectEqual(await dew("settings", "set", "reduce-hints", "maybe").status, 2, "a bad value is refused")

      let before = env.shortcuts.shortcuts(for: .goToQuick)
      ctx.onCleanup { env.shortcuts.setShortcuts(before, for: .goToQuick) }
      _ = await dew("shortcuts", "set", "goToQuick", "ctrl+opt+shift+9")
      ctx.expectEqual(env.shortcuts.shortcuts(for: .goToQuick), [Shortcut("9", [.control, .option, .shift])], "dew shortcuts set")
      _ = await dew("shortcuts", "reset", "goToQuick")
      ctx.expect(env.shortcuts.isDefault(.goToQuick), "dew shortcuts reset")
      // Q's id before Quick was one inbox still names it (an alias wherever an id comes in).
      _ = await dew("shortcuts", "set", "createEphemeralWorkspace", "ctrl+opt+shift+8")
      ctx.expectEqual(env.shortcuts.shortcuts(for: .goToQuick), [Shortcut("8", [.control, .option, .shift])],
                      "dew shortcuts set with the old id lands on goToQuick")
      _ = await dew("shortcuts", "reset", "createEphemeralWorkspace")
      ctx.expect(env.shortcuts.isDefault(.goToQuick), "dew shortcuts reset with the old id")

      let closed = await dew("close", id)
      ctx.expectEqual(closed.status, 0, "dew close")
      try await ctx.waitUntil("the page is done", timeout: 5) { app.tab(UUID(uuidString: id)!)?.isPendingDeletion ?? true }
      ctx.expectEqual(await dew("no-such-command").status, 2, "an unknown command exits 2")
    }

    s.test("dew cli: batch runs many steps in one call and stops at the first that fails; long output comes in parts",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let tool = DewInstaller.tool(inApp: Bundle.main.bundleURL)
      let profile = delegate.options.resolvedUserDataDirectory.path
      typealias Batch = (status: Int32, lines: [[String: Any]], stdout: String, stderr: String)
      /// `dew batch` as an agent runs it: the steps piped in (or in a file), a JSON line per step and the summary back.
      @MainActor func batch(_ steps: String, _ options: String..., json: Bool = true, file: Bool = false) async -> Batch {
        var args = ["--profile", profile, "--no-launch"] + (json ? ["--json"] : []) + ["batch"] + options
        var stdin: String? = steps
        if file {
          let url = scratch.appendingPathComponent("steps-\(UUID().uuidString.prefix(8)).txt")
          try? steps.write(to: url, atomically: true, encoding: .utf8)
          args.append(url.lastPathComponent)
          stdin = nil
        }
        let run = await Self.runDew(tool, args, in: scratch, stdin: stdin)
        let lines = run.stdout.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        return (run.status, lines, run.stdout, run.stderr)
      }
      func summary(_ run: Batch) -> [String: Any] { run.lines.last?["summary"] as? [String: Any] ?? [:] }

      let ws = await d.e2eCreateWorkspace(title: "Dew batch")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let page = try ctx.fixture("/dew/batch.html").absoluteString

      // One call opens the page, types, clicks and reads: each step works on the page in front, as separate calls do.
      let first = await batch("""
        # from a file, with a comment
        open \(page) --wait --timeout 15
        type 'hello batch' --into #field
        click #go
        text --selector #result
        """, file: true)
      try ctx.require(first.status == 0, "the batch ran", first.stderr + first.stdout)
      ctx.expectEqual(first.lines.count, 5, "a line per step, then the summary")
      ctx.expectEqual(first.lines.dropLast().map { $0["exitCode"] as? Int }, [0, 0, 0, 0], "every step did")
      ctx.expectEqual(first.lines.dropLast().map { $0["line"] as? Int }, [2, 3, 4, 5], "each says its line")
      ctx.expectEqual(first.lines[3]["data"] as? String, "got: hello batch", "the last step read what the click did")
      ctx.expectEqual(summary(first)["ok"] as? Bool, true, "the summary says it went")
      let id = try ctx.unwrap((first.lines[0]["data"] as? [String: Any])?["id"] as? String, "the page the batch opened")

      // Faster than the same steps as separate calls: one process and one socket round trip instead of five.
      let steps = [["type", "x", "--into", "#field", "--tab", id], ["click", "#go", "--tab", id], ["text", "--selector", "#result", "--tab", id],
                   ["js", "document.title", "--tab", id], ["elements", "--tab", id]]
      var separate: [Double] = [], together: [Double] = []
      for _ in 0..<5 {
        var started = Date()
        for step in steps {
          let run = await dewArgs(step)
          ctx.expectEqual(run.status, 0, "dew \(step[0])")
        }
        separate.append(Date().timeIntervalSince(started) * 1000)
        started = Date()
        let run = await batch(steps.map(DewBatch.display).joined(separator: "\n"))
        ctx.expectEqual(run.status, 0, "the same steps as a batch")
        together.append(Date().timeIntervalSince(started) * 1000)
      }
      ctx.metric("dew cli: 5 steps as separate calls", samples: separate)
      ctx.metric("dew cli: 5 steps as one batch", samples: together)
      let (calls, batched) = (separate.sorted()[2], together.sorted()[2])
      // Recorded, not asserted: on a loaded Mac wall-clock time swings more than the difference.
      ctx.log("5 steps: separate calls \(Int(calls)) ms, one batch \(Int(batched)) ms (medians of 5)")

      // A failing step stops it: its exit status is the batch's, the summary names it, and what comes after doesn't run.
      let script = "js 'window.__n = 1' --tab \(id)\nclick #missing --tab \(id)\njs 'window.__n = 2' --tab \(id)"
      let failing = await batch(script)
      ctx.expectEqual(failing.status, 1, "the failing step's exit status")
      ctx.expectEqual(summary(failing)["failed"] as? [Int], [2], "the summary names the step")
      ctx.expectEqual(summary(failing)["notRun"] as? Int, 1, "and what wasn't run")
      ctx.expect(failing.stderr.contains("step 2 of 3 failed"), "it says which on stderr", failing.stderr)
      ctx.expectEqual(await dew("js", "window.__n", "--tab", id).json as? Int, 1, "the step after it didn't run")
      let going = await batch(script, "--keep-going")
      ctx.expectEqual(going.status, 1, "--keep-going still says a step failed")
      ctx.expectEqual(summary(going)["ran"] as? Int, 3, "but runs them all")
      ctx.expectEqual(await dew("js", "window.__n", "--tab", id).json as? Int, 2, "the step after it ran")

      // What can't run is found before anything does.
      let unknown = await batch("js 'window.__n = 9' --tab \(id)\nnosuch thing")
      ctx.expect(unknown.status == 2 && unknown.stderr.contains("line 2") && unknown.stderr.contains("nothing was run"), "an unknown command", unknown.stderr)
      ctx.expectEqual(await dew("js", "window.__n", "--tab", id).json as? Int, 2, "and the step before it didn't run")
      for bad in ["batch -", "click #a; click #b", "type $HOME", "--json text", "sleep soon", "text --offset -1"] {
        ctx.expectEqual(await batch(bad).status, 2, "refused up front: \(bad)")
      }

      // Text: each step as typed, what it printed, how it went. A sleep is a step; the batch's time is its own.
      let text = await batch("js document.title --tab \(id)\nsleep 0.1", json: false)
      ctx.expect(text.status == 0 && text.stdout.contains("[1/2] js document.title") && text.stdout.contains("Dew batch")
                 && text.stdout.contains("done: 2 steps"), "the text transcript", text.stdout + text.stderr)
      let started = Date()
      let late = await batch("sleep 5\njs 1", "--timeout", "1")
      ctx.expectEqual(late.status, 6, "the batch's time ran out")
      ctx.expect(Date().timeIntervalSince(started) < 4, "and it answered then, not after the sleep", "\(Date().timeIntervalSince(started)) s")
      ctx.expectEqual(summary(late)["notRun"] as? Int, 1, "what was left didn't run")

      // A long page in parts: --max-chars and --offset, joined, are the whole.
      let full = try ctx.unwrap(await dew("text", "--selector", "#long", "--tab", id).json as? String, "the long paragraph")
      ctx.expectEqual(full.count, 20_000, "the paragraph is 20,000 characters")
      var joined = "", offset = 0, reads = 0
      while reads < 10 {
        let part = await dew("text", "--selector", "#long", "--tab", id, "--max-chars", "6000", "--offset", String(offset)).json as? [String: Any]
        joined += part?["content"] as? String ?? ""
        reads += 1
        guard let next = part?["nextOffset"] as? Int else { break }
        ctx.expectEqual(part?["more"] as? Int, 20_000 - next, "it says what's left")
        offset = next
      }
      ctx.expectEqual(reads, 4, "four parts of 6,000")
      ctx.expect(joined == full, "the parts joined are the page's text")
      let plain = await Self.runDew(tool, ["--profile", profile, "--no-launch", "text", "--selector", "#long", "--tab", id, "--max-chars", "100"], in: scratch)
      ctx.expectEqual(plain.stdout, String(full.prefix(100)) + "\n", "text output is that part")
      ctx.expect(plain.stderr.contains("truncated: 19900 more chars, use --offset 100"), "with the note on stderr", plain.stderr)
      ctx.expectEqual(await dew("text", "--selector", "#long", "--tab", id, "--offset", "20001").status, 1, "an offset past the end")
      let object = await dew("js", "({ a: 'x'.repeat(100) })", "--tab", id, "--max-chars", "20").json as? [String: Any]
      ctx.expect(object?["format"] as? String == "json" && (object?["content"] as? String)?.count == 20, "data that isn't text is cut from its JSON", "\(object ?? [:])")
      // The batch's --max-chars is every step's that has none of its own, and cuts only what's longer.
      let capped = await batch("text --selector #long --tab \(id)\ntext --selector #long --tab \(id) --max-chars 5\njs 'document.title' --tab \(id)",
                               "--max-chars", "50")
      let parts = capped.lines.dropLast(2).map { ($0["data"] as? [String: Any])?["content"] as? String }
      ctx.expectEqual(parts.map { $0?.count }, [50, 5], "a step's own --max-chars wins")
      ctx.expectEqual(capped.lines.dropLast().last?["data"] as? String, "Dew batch", "a short answer stays as the step gave it")
      // The step after "use --offset N": the batch's cap applies to it too, so it reads the next part, not all the rest.
      let next = await batch("text --selector #long --tab \(id) --offset 100", "--max-chars", "50")
      let nextPart = next.lines.first?["data"] as? [String: Any]
      ctx.expect((nextPart?["content"] as? String) == String(Array(full)[100..<150]) && nextPart?["nextOffset"] as? Int == 150,
                 "--offset alone in a batch with --max-chars", "\(nextPart ?? [:])")

      // A dialog that opens mid-batch: the step it stops fails and says so, nothing after it runs, and it's still open to answer.
      _ = await dew("js", "window.__n = 0; 1", "--tab", id)
      let asked = await batch("js 'setTimeout(() => alert(\"mid-batch\"), 0); 1' --tab \(id)\nsleep 0.5\nclick #go --tab \(id)\njs 'window.__n = 3' --tab \(id)")
      ctx.expectEqual(asked.status, 1, "the step the dialog stopped failed")
      ctx.expectEqual(summary(asked)["failed"] as? [Int], [3], "the click")
      ctx.expect((asked.lines.count > 2 ? asked.lines[2]["stderr"] as? String : nil)?.contains("dew dialog") == true, "and it says what to do", asked.stdout)
      ctx.expectEqual(await dew("dialog", "accept").status, 0, "the dialog is there to answer")
      ctx.expectEqual(await dew("js", "window.__n", "--tab", id).json as? Int, 0, "the step after it didn't run")

      // Turning the switch off mid-batch stops it between steps: what ran is reported, the rest isn't run.
      let app = try ctx.unwrap(delegate.appState, "app state")
      ctx.onCleanup { app.setBoolPreference(.allowCommandLineControl, true) }
      let switchOff = Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(300))
        app.setBoolPreference(.allowCommandLineControl, false)
      }
      let off = await batch("sleep 1\njs 'window.__n = 4' --tab \(id)")
      await switchOff.value
      app.setBoolPreference(.allowCommandLineControl, true)
      ctx.expectEqual(off.status, 4, "exit 4: the switch went off")
      ctx.expectEqual(summary(off)["ran"] as? Int, 1, "the step that was running finished")
      ctx.expect((summary(off)["stopped"] as? String)?.contains("turned off") == true, "the summary says why", off.stdout)
      try await ctx.waitUntil("the socket listens again", timeout: 5) { delegate.services?.commandLine?.isListening == true }
      ctx.expectEqual(await dew("js", "window.__n", "--tab", id).json as? Int, 0, "the step after it didn't run")
    }
  }

  typealias DewResult = (status: Int32, json: Any?, stderr: String)

  /// The tool in this app, ready to run: `dew --profile <this run's profile> --no-launch --json <args>`, its exit status
  /// and output; and a scratch folder it runs in.
  func dewTool(_ ctx: E2EContext, _ delegate: AppDelegate) async throws -> (run: @MainActor ([String]) async -> DewResult, scratch: URL) {
    let tool = DewInstaller.tool(inApp: Bundle.main.bundleURL)
    try ctx.require(FileManager.default.isExecutableFile(atPath: tool.path), "the dew tool is in the app", tool.path)
    try await ctx.waitUntil("the dew socket listens", timeout: 5) { delegate.services?.commandLine?.isListening == true }
    let profile = delegate.options.resolvedUserDataDirectory.path
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    ctx.onCleanup { try? FileManager.default.removeItem(at: scratch) }
    return ({ args in
      let run = await Self.runDew(tool, ["--profile", profile, "--no-launch", "--json"] + args, in: scratch)
      return (run.status, try? JSONSerialization.jsonObject(with: Data(run.stdout.utf8), options: [.fragmentsAllowed]), run.stderr)
    }, scratch)
  }

  typealias DewOutput = (status: Int32, stdout: String, stderr: String)

  /// Runs the tool with `args` in `folder`, `stdin` piped in when given (else nothing: an empty stdin). What it prints
  /// goes to files, not pipes, so a long answer can't fill a pipe and keep it from exiting.
  static func runDew(_ tool: URL, _ args: [String], in folder: URL, stdin: String? = nil) async -> DewOutput {
    let files = FileManager.default.temporaryDirectory.appendingPathComponent("dew-run-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    let outURL = files.appendingPathComponent("out"), errURL = files.appendingPathComponent("err"), inURL = files.appendingPathComponent("in")
    for url in [outURL, errURL] { FileManager.default.createFile(atPath: url.path, contents: nil) }
    FileManager.default.createFile(atPath: inURL.path, contents: Data((stdin ?? "").utf8))
    defer { try? FileManager.default.removeItem(at: files) }
    guard let out = try? FileHandle(forWritingTo: outURL), let err = try? FileHandle(forWritingTo: errURL),
          let input = try? FileHandle(forReadingFrom: inURL) else { return (-1, "", "couldn't make the tool's output files") }
    let status: Int32 = await withCheckedContinuation { continuation in
      let process = Process()
      process.executableURL = tool
      process.arguments = args
      process.currentDirectoryURL = folder
      process.standardOutput = out
      process.standardError = err
      process.standardInput = input
      process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
      do { try process.run() } catch { continuation.resume(returning: -1) }
    }
    try? out.close(); try? err.close(); try? input.close()
    return (status, (try? String(contentsOf: outURL, encoding: .utf8)) ?? "", (try? String(contentsOf: errURL, encoding: .utf8)) ?? "")
  }

  /// A window that's covered or an app that's hidden: only without `--disable-backgrounding-occluded-windows`, which every
  /// other run passes and no real launch does. It makes Chromium treat those pages as showing, so with it this proves
  /// nothing: `scripts/run-e2e.sh` leaves it out for this suite (explicit, and its own launch of `all`).
  func addDewCoveredWindowTests(_ s: E2ESuite) {
    s.test("dew cli: with the app hidden, every page takes input, and sleeps again afterwards",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      try ctx.require(!ProcessInfo.processInfo.arguments.contains("--disable-backgrounding-occluded-windows"), "run without the occlusion flag")
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let ws = await d.e2eCreateWorkspace(title: "Dew covered")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let page = try ctx.fixture("/nav/a.html").absoluteString
      let opened = await dew("open", page, "--wait", "--timeout", "15")
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the page's id")
      let setup = "document.body.insertAdjacentHTML('afterbegin', '<button id=hit style=\"display:block\" onclick=\"window.__hits=(window.__hits||0)+1\">Hit</button><input id=field>'); document.addEventListener('keydown', e => window.__key = e.key); document.documentElement.style.height = '5000px'; 1"
      _ = await dew("js", setup)

      NSApp.hide(nil)
      ctx.onCleanup { NSApp.unhideWithoutActivation() }
      try await ctx.waitUntil("the page reports itself hidden, as a real launch's does", timeout: 5) { await dew("js", "document.hidden").json as? Bool == true }

      // Going to the page again must not leave every page refusing.
      ctx.expectEqual(await dew("go", id).status, 0, "dew go")
      ctx.expectEqual(await dew("click", "#hit").status, 0, "dew click")
      ctx.expectEqual(await dew("js", "window.__hits").json as? Int, 1, "the click got there")
      ctx.expectEqual(await dew("type", "typed", "--into", "#field").status, 0, "dew type")
      ctx.expectEqual(await dew("js", "document.getElementById('field').value").json as? String, "typed", "the typing got there")
      ctx.expectEqual(await dew("key", "x").status, 0, "dew key")
      ctx.expectEqual(await dew("js", "window.__key").json as? String, "x", "the key got there")
      let scrolled = await dew("scroll", "200")
      ctx.expectEqual((scrolled.json as? [String: Any])?["scrollY"] as? Int, 200, "dew scroll says where it ended")
      ctx.expectEqual(await dew("js", "Math.round(scrollY)").json as? Int, 200, "and it is there")
      let shot = await dew("screenshot", "--page", "page.png")
      ctx.expect(shot.status == 0 && NSImage(contentsOf: scratch.appendingPathComponent("page.png")) != nil, "the page draws for a screenshot", shot.stderr)

      // A page opened while hidden, and the first page again once it has gone back to sleep.
      let second = await dew("open", page, "--wait", "--timeout", "15")
      let secondID = try ctx.unwrap((second.json as? [String: Any])?["id"] as? String, "the second page's id")
      _ = await dew("js", setup, "--tab", secondID)
      ctx.expectEqual(await dew("click", "#hit", "--tab", secondID).status, 0, "dew click on a page opened while hidden")
      ctx.expectEqual(await dew("js", "window.__hits", "--tab", secondID).json as? Int, 1, "the click got there")
      try await Task.sleep(for: DewCommands.awakeFor + .seconds(2))
      ctx.expectEqual(await dew("js", "document.hidden", "--tab", id).json as? Bool, true, "left alone, it sleeps again")
      ctx.expectEqual(await dew("click", "#hit", "--tab", id).status, 0, "dew click after that")
      ctx.expectEqual(await dew("js", "window.__hits", "--tab", id).json as? Int, 2, "the click got there")
    }
  }
}
