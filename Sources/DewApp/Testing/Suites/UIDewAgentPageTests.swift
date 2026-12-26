#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// `dew` on what pages offer agents: a drop-down list drawn in the page while `dew` drives it
/// (Chromium patch 0011; without it, the fallback), picked with `dew select` or a click on an option, and a page's own
/// tools (WebMCP) listed and called with `dew tools`.
extension UISuites {
  func addDewAgentPageTests(_ s: E2ESuite) {
    s.test("dew cli: a drop-down list opened by dew click shows in the page's screenshot, and dew select picks an option",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let ws = await d.e2eCreateWorkspace(title: "Dew lists")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let opened = await dew("open", try ctx.fixture("/agent/select.html").absoluteString, "--wait", "--timeout", "15")
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      let inPage = ctx.engine.canKeepPopupsInPage
      ctx.log("engine draws popups in the page: \(inPage)")

      /// Dark pixels (text) where the list's rows show below it (CSS 22…218 × 52…200), in a `dew screenshot --page`.
      @MainActor func listRows(_ name: String) async throws -> Int {
        let shot = await dew("screenshot", "--page", name)
        try ctx.require(shot.status == 0, "dew screenshot --page", shot.stderr)
        let image = try ctx.unwrap(NSImage(contentsOf: scratch.appendingPathComponent(name)), "the screenshot")
        let rep = try ctx.unwrap(image.representations.first as? NSBitmapImageRep ?? NSBitmapImageRep(data: image.tiffRepresentation ?? Data()), "its pixels")
        let width = try ctx.unwrap(await dew("js", "innerWidth").json as? Double, "the page's width")
        let scale = Double(rep.pixelsWide) / width
        var dark = 0
        for y in stride(from: 52.0, to: 200, by: 1) {
          for x in stride(from: 22.0, to: 218, by: 1) {
            guard let c = rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB) else { continue }
            if c.redComponent + c.greenComponent + c.blueComponent < 1.5 { dark += 1 }
          }
        }
        if let png = try? Data(contentsOf: scratch.appendingPathComponent(name)) { _ = ctx.attach(png, name: "select-\(name)") }
        return dark
      }

      let closed = try await listRows("closed.png")
      ctx.expect(closed < 20, "nothing below the list while it's closed", "\(closed) dark pixels")
      if !NSApp.isActive {
        // In the background the in-page list (a window at menu level) would show over the person's other apps: not opened.
        let behind = await dew("click", "#size")
        ctx.expectEqual((behind.json as? [String: Any])?["clicked"] as? Bool, false, "Dew in the background: the list isn't clicked")
        ctx.expect(try await listRows("background.png") < 20, "and nothing opened")
        // The focused list opens its native menu on an arrow key: closed at once, so the key doesn't wait for a person.
        let keyStarted = Date()
        let key = await dew("key", "down")
        let keyMs = Date().timeIntervalSince(keyStarted) * 1000
        ctx.metric("dew.select.native_key_ms", keyMs)
        ctx.expectEqual(key.status, 0, "dew key down on the focused list")
        ctx.expect(keyMs < 5000, "it didn't wait in the menu", "\(Int(keyMs)) ms")
        ctx.expectEqual((key.json as? [String: Any])?["nativeListClosed"] as? Bool, true, "its native menu was closed, and says so")
        _ = await dew("js", "document.getElementById('size').value = 'xs'; 1")
      }
      // From here as if the page were in front: what the in-page list does, in a run that can't bring Dew forward.
      DewCommands.popupsInPageAnywhere = true
      ctx.onCleanup { DewCommands.popupsInPageAnywhere = false }
      let started = Date()
      let click = await dew("click", "#size")
      let clickMs = Date().timeIntervalSince(started) * 1000
      ctx.metric("dew.select.click_ms", clickMs)
      ctx.expectEqual(click.status, 0, "dew click on the list")
      let list = (click.json as? [String: Any])?["list"] as? [String: Any]
      ctx.expectEqual(list?["options"] as? [String], ["Extra small", "Small", "Medium", "Large", "Extra large", "Sold out"], "its options are reported")
      if inPage {
        ctx.expect(clickMs < 5000, "the click didn't wait in a menu", "\(Int(clickMs)) ms")
        let open = try await listRows("open.png")
        ctx.expect(open > 200, "its list is drawn in the page, in the screenshot", "\(open) dark pixels")
        // Keys move in the open list: two down and Return picks "Medium".
        ctx.expectEqual(await dew("key", "down down return").status, 0, "dew key in the list")
        try await ctx.waitUntil("the keys picked Medium", timeout: 5) { await dew("js", "document.getElementById('size').value").json as? String == "m" }
        ctx.expect(try await listRows("after-keys.png") < 20, "Return closed the list")
        _ = await dew("click", "#size")
        ctx.expect(try await listRows("open-again.png") > 200, "open again")
      } else {
        ctx.expectEqual((click.json as? [String: Any])?["clicked"] as? Bool, false, "without patch 0011: not clicked (a native menu would wait)")
        ctx.expect(try await listRows("not-opened.png") < 20, "and nothing opened")
      }
      _ = await dew("js", "window.__events = []")

      // dew select, by text, while the list may be open: picked, input then change, the list closed.
      let picked = await dew("select", "#size", "large")
      ctx.expectEqual(picked.status, 0, "dew select")
      ctx.expectEqual((picked.json as? [String: Any])?["picked"] as? String, "Large", "the exact text before a part of one (Extra large)")
      ctx.expectEqual(await dew("js", "document.getElementById('size').value").json as? String, "l", "the list's value")
      ctx.expectEqual(await dew("js", "window.__events").json as? [String], ["input:l", "change:l"], "input, then change")
      ctx.expect(try await listRows("after-select.png") < 20, "no list left open")
      // By value, and a click on an option (by its text) picks it the same way.
      ctx.expectEqual((await dew("select", "#size", "xs").json as? [String: Any])?["picked"] as? String, "Extra small", "by value")
      let optionClick = await dew("click", "text=Medium")
      ctx.expectEqual((optionClick.json as? [String: Any])?["picked"] as? String, "Medium", "dew click on an option picks it")
      ctx.expectEqual(await dew("js", "document.getElementById('size').value").json as? String, "m", "the list's value")
      // What can't be picked says why.
      let disabled = await dew("select", "#size", "sold out")
      ctx.expect(disabled.status == 1 && disabled.stderr.contains("disabled"), "a disabled option is refused", disabled.stderr)
      let missing = await dew("select", "#size", "huge")
      ctx.expect(missing.status == 1 && missing.stderr.contains("\"Extra small\""), "an option that isn't there lists the ones that are", missing.stderr)
      let notList = await dew("select", "label", "x")
      ctx.expect(notList.status == 1 && notList.stderr.contains("isn't a drop-down list"), "something else isn't a list", notList.stderr)
      // An option disabled by its group, or hidden, isn't picked either.
      _ = await dew("js", "document.getElementById('size').insertAdjacentHTML('beforeend', '<optgroup disabled label=g><option value=g1>Grouped</option></optgroup><option value=h hidden>Hidden</option>'); 1")
      ctx.expect((await dew("select", "#size", "grouped")).stderr.contains("disabled"), "an option of a disabled group is refused")
      ctx.expect((await dew("select", "#size", "h")).stderr.contains("hides"), "a hidden option is refused")

      // A list put in place of a cell's text, which goes away unsaved when it loses the focus (a table edited in place):
      // picked from without the focus ever leaving it, by a selector, a ref and dew fill, closed or open.
      _ = await dew("open", try ctx.fixture("/agent/edit-in-place.html").absoluteString, "--wait", "--timeout", "15")
      @MainActor func saved() async -> [String]? { await dew("js", "window.__saved.splice(0)").json as? [String] }
      @MainActor func left() async -> Int? { await dew("js", "window.__left").json as? Int }
      _ = await dew("click", "#change")
      let inPlace = await dew("select", "#plan", "Team")
      ctx.expect(inPlace.status == 0, "a list in place is picked from", inPlace.stdout + inPlace.stderr)
      ctx.expectEqual(await saved(), ["plan:Team"], "and the page saved it")
      _ = await dew("click", "#change")
      let shown = (await dew("snapshot").json as? [String: Any])?["items"] as? [[String: Any]] ?? []
      let plan = shown.first { $0["kind"] as? String == "control" && $0["name"] as? String == "Plan" }?["ref"] as? Int ?? 0
      let byRef = await dew("select", "@\(plan)", "Pro")
      ctx.expect(byRef.status == 0, "by its ref", byRef.stdout + byRef.stderr)
      _ = await dew("click", "#change")
      let filled = await dew("fill", "#plan", "Basic")
      ctx.expect(filled.status == 0, "by dew fill", filled.stdout + filled.stderr)
      ctx.expectEqual(await saved(), ["plan:Pro", "plan:Basic"], "both saved")
      if inPage {
        _ = await dew("click", "#change")
        ctx.expectEqual(await dew("click", "#plan").status, 0, "its list opened")
        ctx.expectEqual(await dew("js", "document.getElementById('plan').matches(':open')").json as? Bool, true, "and is open")
        let whileOpen = await dew("select", "#plan", "Team")
        ctx.expect(whileOpen.status == 0, "picked from while it's open", whileOpen.stdout + whileOpen.stderr)
        ctx.expectEqual(await saved(), ["plan:Team"], "and saved")
        ctx.expectEqual(await dew("js", "window.__keys").json as? [String], [], "closing it sent the page no key")
      }
      // Were the list to close just before the key that closes it, the page wouldn't hear the key either.
      let guarded = await dew("js", "(() => { \(DewCommands.closingList) document.body.insertAdjacentHTML('beforeend', '<select id=late><option>One</option></select>'); const late = document.getElementById('late'); window.__keys = []; late.addEventListener('keydown', e => __keys.push(e.key)); late.focus(); closingList(late); window.__closed = closedList; return 1 })()")
      ctx.expectEqual(guarded.status, 0, "a closed list with the focus: \(guarded.stderr)")
      _ = await dew("key", "escape")
      ctx.expectEqual(await dew("js", "window.__keys").json as? [String], [], "Escape doesn't reach the page")
      _ = await dew("js", "window.__closed(); 1")
      _ = await dew("key", "escape")
      ctx.expectEqual(await dew("js", "window.__keys").json as? [String], ["Escape"], "and does once the pick is over")
      _ = await dew("js", "document.getElementById('late').remove(); window.__keys = []; 1")
      // A text field in place, filled and typed into the same way.
      _ = await dew("click", "#rename")
      let renamed = await dew("fill", "#owner", "Bo")
      ctx.expect(renamed.status == 0, "a text field in place is filled", renamed.stdout + renamed.stderr)
      _ = await dew("key", "return")
      _ = await dew("click", "#rename")
      let typed = await dew("type", "Cy", "--into", "#owner")
      ctx.expect(typed.status == 0, "and typed into", typed.stdout + typed.stderr)
      _ = await dew("key", "return")
      let owners = await saved() ?? []
      ctx.expect(owners.first == "owner:Bo" && owners.count == 2 && owners[1].contains("Cy"), "both saved", owners.joined(separator: ", "))
      ctx.expectEqual(await left(), 0, "no field lost the focus before it was saved")
      // Really gone, or swapped for its twin as it takes the focus: nothing is picked, and it says so.
      _ = await dew("click", "#change")
      let goneItems = (await dew("snapshot").json as? [String: Any])?["items"] as? [[String: Any]] ?? []
      let goneRef = goneItems.first { $0["kind"] as? String == "control" && $0["name"] as? String == "Plan" }?["ref"] as? Int ?? 0
      _ = await dew("js", "document.getElementById('plan').blur(); 1")
      let gone = await dew("select", "@\(goneRef)", "Pro")
      ctx.expect(gone.status != 0 && gone.stderr.contains("@\(goneRef)"), "a list that went away isn't picked from", gone.stdout + gone.stderr)
      let swapped = await dew("select", "#swapped", "South")
      ctx.expect(swapped.status == 1 && swapped.stderr.contains("nothing was picked"), "nor one that took its place", swapped.stdout + swapped.stderr)
      ctx.expectEqual(await dew("js", "document.getElementById('swapped').value").json as? String, "North", "which keeps its value")
      ctx.expectEqual(await saved(), [], "and nothing was saved")

      // A page closed while dew holds its popups in the page, with its list open: no crash, Dew carries on.
      let second = await dew("open", try ctx.fixture("/agent/select.html").absoluteString, "--wait", "--timeout", "15")
      let secondID = try ctx.unwrap((second.json as? [String: Any])?["id"] as? String, "the second page's id")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let tab = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: secondID)!), "its tab")
      ctx.expectEqual(await dew("click", "#size", "--tab", secondID).status, 0, "its list opened")
      ctx.expectEqual(await dew("close", secondID).status, 0, "closed at once, within the hold")
      try await ctx.waitUntil("its browser closed", timeout: 15) { app.runtime.browser(for: tab) == nil }
      ctx.expectEqual(await dew("js", "1").json as? Int, 1, "Dew still answers")
    }

    // What an agent picks from: a drop-down list's options on its own snapshot line (an embedded form builder's, in a
    // frame of the same site, as formsmarts.com's), and a custom list's while it's closed.
    s.test("dew cli: dew snapshot says a drop-down list's options, in a frame of the same site too, and dew select picks one read there",
           timeout: 120, requires: [.shellDriver, .fixtures]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      let (dewTextArgs, _) = try await dewTool(ctx, delegate, json: false)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      @MainActor func dewText(_ args: String...) async -> String { (await dewTextArgs(args)).stdout }
      let ws = await d.e2eCreateWorkspace(title: "Dew list options")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let opened = await dew("open", try ctx.fixture("/agent/contact.html").absoluteString, "--wait", "--timeout", "15")
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      try await ctx.waitUntil("the framed form loaded", timeout: 10) {
        await dew("js", "!!document.getElementById('form').contentDocument?.getElementById('service')").json as? Bool == true
      }

      let text = await dewText("snapshot")
      _ = ctx.attach(Data(text.utf8), name: "snapshot-options.txt")
      let lines = text.split(separator: "\n").map(String.init)
      ctx.expect(lines.contains { $0.contains(#"combobox "Type of service *""#) }, "the list is in the snapshot", text)
      let service = try ctx.unwrap(lines.first { $0.contains(#"combobox "Type of service *""#) }, "the list's line")
      ctx.expect(service.hasSuffix(#"= "Select a service…" (required) options: "Select a service…" | "Carpet cleaning" | "Window cleaning" | "Gutter cleaning" | "Pressure washing (booked out)" (disabled) | "Something else" | "Deep cleaning of a whole house, kitchens and bathrooms included, with eco-frien…""#),
                 "its options on its line: the group's too, the disabled one marked, the hidden one left out, a label as shown, a long one cut", service)
      ctx.expect(!lines.contains { $0.contains(#"option "Window cleaning""#) }, "not said again as lines of their own", text)
      let when = try ctx.unwrap(lines.first { $0.contains(#"combobox "Preferred time""#) }, "the custom list's line")
      ctx.expect(when.hasSuffix(#"options: "Morning" | "Afternoon" | "Evening" (disabled)"#), "a closed custom list says its options", when)

      // The same in --json, and dew select by the list's ref and an option read there.
      let items = try ctx.unwrap((await dew("snapshot").json as? [String: Any])?["items"] as? [[String: Any]], "the snapshot's items")
      // The control, not its label's line of text (which has the same words).
      let controls = items.filter { $0["kind"] as? String == "control" }
      let list = try ctx.unwrap(controls.first { $0["name"] as? String == "Type of service *" }, "the list's item")
      let options = (list["options"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
      ctx.expect(options.count == 7, "seven it can show", options.joined(separator: ", "))
      let ref = try ctx.unwrap(list["ref"] as? Int, "the list's ref")
      let pick = try ctx.unwrap(options.first { $0.localizedCaseInsensitiveContains("window") }, "the window option")
      let picked = await dewText("select", "@\(ref)", pick)
      ctx.expectEqual(await dew("js", "document.getElementById('form').contentDocument.getElementById('service').value").json as? String, "windows",
                      "picked in the frame")
      ctx.expect(picked.contains(#"value "Select a service…" → "Window cleaning""#), "its answer says what's picked", picked)
      // An option as the snapshot shows it: by its label, and cut short ("…") as it was read.
      @MainActor func chosen() async -> String? {
        await dew("js", "document.getElementById('form').contentDocument.getElementById('service').value").json as? String
      }
      ctx.expect(await dew("select", "@\(ref)", "Something else").status == 0, "picked by its label")
      ctx.expectEqual(await chosen(), "other", "the labeled one")
      let cut = try ctx.unwrap(options.last, "the long option as read")
      ctx.expect(cut.hasSuffix("…"), "cut short in the snapshot", cut)
      let byCut = await dew("select", "@\(ref)", cut)
      ctx.expect(byCut.status == 0, "picked by what the snapshot showed", byCut.stderr)
      ctx.expectEqual(await chosen(), "deep", "the long one")

      // The custom list open: its options are controls of their own with refs, and its line no longer says them.
      let custom = try ctx.unwrap(controls.first { $0["name"] as? String == "Preferred time" }?["ref"] as? Int, "the custom list's ref")
      // Against the look before (closed): it opened, its options came as controls, and no "options now" with nothing.
      let openDiff = await dewText("click", "@\(custom)")
      ctx.expect(openDiff.contains("+expanded") && openDiff.contains(#"option "Afternoon""#), "its answer says it opened, with its options", openDiff)
      ctx.expect(!openDiff.contains("options now"), "not that its options went", openDiff)
      let open = await dewText("snapshot")
      ctx.expect(open.contains(#"option "Afternoon""#), "its options listed with refs", open)
      let openLine = open.split(separator: "\n").first { $0.contains(#"combobox "Preferred time""#) }.map(String.init) ?? ""
      ctx.expect(!openLine.contains("options:"), "and not on its line", openLine)
    }

    // The gate itself (`pageOnScreen`), with nothing bypassed: Dew in front, the page holding the window's focus.
    s.test("dew cli: with Dew in front and the page focused, dew click opens a list in the page, and again while it's open",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { [self] ctx in
      try ctx.require(ctx.engine.canKeepPopupsInPage, "an engine with Chromium patch 0011")
      let (d, w) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let ws = await d.e2eCreateWorkspace(title: "Dew list gate")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let opened = await dew("open", try ctx.fixture("/agent/select.html").absoluteString, "--wait")
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the page's id")
      let tab = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: id)!), "its tab")
      let browser = try ctx.unwrap(app.runtime.browser(for: tab), "its browser")
      w.makeKeyAndOrderFront(nil)
      NSApp.activate()
      try await ctx.waitUntil("Dew in front", timeout: 5) { NSApp.isActive && w.isKeyWindow }
      // The page takes the window's focus, as a click into it gives.
      @MainActor func pageView(_ view: NSView) -> NSView? {
        if String(describing: type(of: view)).contains("RenderWidgetHostViewCocoa") { return view }
        return view.subviews.lazy.compactMap(pageView).first
      }
      let page = try ctx.unwrap(pageView(browser.view), "the page's view")
      try ctx.require(w.makeFirstResponder(page), "the page focused")
      ctx.expect(!DewCommands.popupsInPageAnywhere, "nothing bypassed")
      let first = await dew("click", "#size")
      ctx.expectEqual(first.status, 0, "dew click on the list")
      ctx.expect((first.json as? [String: Any])?["clicked"] as? Bool != false, "it clicked (the gate let it)", "\(first.json ?? "nil")")
      await ctx.sleep(0.4)
      let listWindow = NSApp.windows.first { $0.isVisible && $0.level == .popUpMenu }
      ctx.expect(listWindow != nil, "its list opened in the page (a list window at menu level, no native menu)")
      ctx.log("the list's window is key: \(listWindow?.isKeyWindow ?? false); Dew's window main: \(w.isMainWindow), key: \(w.isKeyWindow)")
      let again = await dew("click", "#size")
      ctx.expect((again.json as? [String: Any])?["clicked"] as? Bool != false, "a second click while it's open passes the gate too", "\(again.json ?? "nil")")
      _ = await dew("key", "escape")
      let picked = await dew("select", "#size", "medium")
      ctx.expectEqual((picked.json as? [String: Any])?["picked"] as? String, "Medium", "and dew select picks")
    }

    s.test("dew cli: dew tools lists a page's own tools and calls one, its output marked untrusted",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let ws = await d.e2eCreateWorkspace(title: "Dew tools")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let page = try ctx.fixture("/agent/webmcp.html")
      try ctx.require((await dew("open", page.absoluteString, "--wait", "--timeout", "15")).status == 0, "dew open")
      try ctx.require(EngineWiring.webMCPAtLaunch, "test launches turn pages' tools on")
      try await ctx.waitUntil("the page registered its tools", timeout: 5) { await dew("js", "typeof document.modelContext").json as? String == "object" }

      let listed = await dew("tools")
      ctx.expectEqual(listed.status, 0, "dew tools")
      let data = listed.json as? [String: Any]
      ctx.expectEqual(data?["untrusted"] as? Bool, true, "marked untrusted")
      ctx.expectEqual(data?["source"] as? String, "page", "from the page")
      ctx.expectEqual(data?["origin"] as? String, "\(page.scheme!)://\(page.host!):\(page.port!)", "and its origin")
      let tools = data?["tools"] as? [[String: Any]] ?? []
      ctx.expectEqual(Set(tools.compactMap { $0["name"] as? String }), ["add", "slow", "fail", "search_flights"], "the script's and the form's tools")
      let add = tools.first { $0["name"] as? String == "add" }
      ctx.expectEqual(add?["kind"] as? String, "script", "a script's tool")
      ctx.expectEqual(((add?["inputSchema"] as? [String: Any])?["required"] as? [String]), ["a", "b"], "with its input schema")
      ctx.expectEqual(tools.first { $0["name"] as? String == "search_flights" }?["kind"] as? String, "form", "a form's tool")
      // Twice in a row lists them again (the domain is turned off and on).
      ctx.expectEqual(((await dew("tools").json as? [String: Any])?["tools"] as? [Any])?.count, 4, "a second listing")

      let called = await dew("tools", "call", "add", "{\"a\": 2, \"b\": 3}")
      ctx.expectEqual(called.status, 0, "dew tools call")
      let result = called.json as? [String: Any]
      ctx.expectEqual(result?["status"] as? String, "Completed", "completed")
      ctx.expectEqual(result?["untrusted"] as? Bool, true, "its output marked untrusted")
      ctx.expectEqual(DewCommands.toolText(result?["output"]), "5", "what it returned")
      ctx.expectEqual(await dew("js", "window.__calls").json as? [[Int]], [[2, 3]], "the page's tool ran with the input")

      let failed = await dew("tools", "call", "fail")
      ctx.expect(failed.status == 1 && failed.stderr.contains("failed"), "a tool that throws fails the command", failed.stderr)
      let missing = await dew("tools", "call", "nope")
      ctx.expect(missing.status == 1 && missing.stderr.contains("add"), "an unknown tool lists the page's", missing.stderr)
      let bad = await dew("tools", "call", "add", "[1]")
      ctx.expectEqual(bad.status, 2, "input that isn't a JSON object is a usage error")
    }
  }
}
