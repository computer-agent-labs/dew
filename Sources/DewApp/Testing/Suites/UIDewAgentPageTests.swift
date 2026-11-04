import AppKit
import DewCore

/// `dew` on what pages offer agents: a drop-down list drawn in the page while `dew` drives it
/// (Chromium patch 0011; without it, the fallback), picked with `dew select` or a click on an option, and a page's own
/// tools (WebMCP) listed and called with `dew tools`.
extension UISuites {
  func addDewAgentPageTests(_ s: E2ESuite) {
    s.test("dew cli: a drop-down list opened by dew click shows in the page's screenshot, and dew select picks an option",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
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
