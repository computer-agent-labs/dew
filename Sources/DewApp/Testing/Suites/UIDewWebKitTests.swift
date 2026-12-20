#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import WebKit

/// `dew`'s page commands, and so Dew Agent's page tools, on a WebKit page: its DevTools calls answered from WebKit's
/// public API (`WebKitDevTools`). The fixture server is on the list for the test (`WebKitRoutingE2ESuites.setUp`), so
/// its pages open in WebKit.
extension UISuites {
  func addDewWebKitTests(_ s: E2ESuite) {
    s.test("dew cli: on a WebKit page, dew snapshot reads it, dew click and type fill a form, a drop-down list is never opened (a key moves its choice in the page, dew select picks), dew screenshot draws it, and console and network say they aren't available",
           timeout: 120, requires: [.shellDriver, .fixtures]) { [self] ctx in
      let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let ws = await d.e2eCreateWorkspace(title: "Dew on WebKit")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let opened = await dew("open", try ctx.fixture("/agent/contact-form.html").absoluteString, "--wait", "--timeout", "15")
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "its id")
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: id), "a tab id")), "its tab")
      let page = try ctx.unwrap(app.runtime.browser(for: tab) as? WebKitBrowserHandle, "a WebKit page")
      ctx.expect(page.capabilities.hasDevTools, "it answers DevTools calls")

      // Read: the snapshot through Dew's world.
      let snapshot = await dew("snapshot")
      ctx.expect(snapshot.status == 0, "dew snapshot", snapshot.stderr)
      let text = String(describing: snapshot.json ?? snapshot.stdout)
      ctx.expect(text.contains("First name") && text.contains("Send request"), "it read the form", String(text.prefix(300)))

      // A field: clicked, then typed into, with the keyboard (insertText and key events sent to the web view).
      let fieldClick = await dew("click", "#first")
      ctx.expect(fieldClick.status == 0, "dew click on a field", fieldClick.stderr)
      try await ctx.waitUntil("the field has the focus", timeout: 5) {
        await dew("js", "document.activeElement && document.activeElement.id").json as? String == "first"
      }
      // A field of Dew's focused but not typed in (Dew Agent's chat box after a question): the page still takes the keys,
      // and with Dew not in front, the field has the keyboard back once the input stops.
      let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
      field.alphaValue = 0.01
      try ctx.unwrap(w.contentView, "the window's content").addSubview(field)
      ctx.onCleanup { field.removeFromSuperview() }
      w.makeFirstResponder(field)
      @MainActor func fieldHasKeyboard() -> Bool { w.firstResponder === field || (w.firstResponder as? NSTextView)?.delegate === field }
      ctx.expect(fieldHasKeyboard(), "the field has the keyboard")
      let typed = await dew("type", "--into", "#last", "Lovelace")
      ctx.expect(typed.status == 0, "dew type --into", typed.stderr)
      try await ctx.waitUntil("typed into the field", timeout: 5) {
        await dew("js", "document.getElementById('last').value").json as? String == "Lovelace"
      }
      if !(w.isKeyWindow && NSApp.isActive) {
        try await ctx.waitUntil("Dew not in front: the field has the keyboard back", timeout: 5) { fieldHasKeyboard() }
      }
      ctx.expectEqual(await dew("key", "backspace").status, 0, "dew key backspace")
      try await ctx.waitUntil("a key reached the field", timeout: 5) {
        await dew("js", "document.getElementById('last').value").json as? String == "Lovelac"
      }

      // A drop-down list: never opened (its menu is native: it would wait for a person). The click focuses it and says
      // so; a key moves its choice in the page, with no menu; dew select picks.
      _ = await dew("js", "window.__events = []; const s = document.getElementById('service'); s.addEventListener('change', () => __events.push(s.value)); 1")
      let click = await dew("click", "#service")
      ctx.expect(click.status == 0, "dew click on the list", click.stderr)
      ctx.expectEqual((click.json as? [String: Any])?["clicked"] as? Bool, false, "not clicked: its menu would open outside the page")
      ctx.expectEqual(await dew("js", "document.activeElement && document.activeElement.id").json as? String, "service", "it has the focus")
      let keyStarted = Date()
      let key = await dew("key", "down")
      let keyMs = Date().timeIntervalSince(keyStarted) * 1000
      ctx.expect(key.status == 0, "dew key down on the focused list", key.stderr)
      ctx.expect(keyMs < 5000, "it didn't wait in a menu", "\(Int(keyMs)) ms")
      ctx.expectEqual(await dew("js", "document.getElementById('service').value").json as? String, "carpet", "down moved its choice")
      ctx.expectEqual(await dew("js", "window.__events").json as? [String], ["carpet"], "with change, as a person's pick")
      let picked = await dew("select", "#service", "window")
      ctx.expect(picked.status == 0, "dew select", picked.stderr)
      ctx.expectEqual(await dew("js", "document.getElementById('service').value").json as? String, "windows", "dew select picked")

      // A picture of the page.
      let shot = await dew("screenshot", "--page", "webkit.png")
      ctx.expect(shot.status == 0, "dew screenshot --page", shot.stderr)
      let image = NSImage(contentsOf: scratch.appendingPathComponent("webkit.png"))
      ctx.expect((image?.size.width ?? 0) > 100, "it drew the page")
      if let png = try? Data(contentsOf: scratch.appendingPathComponent("webkit.png")) { _ = ctx.attach(png, name: "dew-webkit-page.png") }

      // What WebKit has no public way to see says so.
      let console = await dew("console")
      ctx.expect(console.status != 0 && console.stderr.contains("isn't available on WebKit pages"), "dew console says it isn't available",
                 console.stderr)
    }

    s.test("dew cli: on a WebKit page, dew scroll moves the page and an inner scroller, dew point marks a field, dew text reads it, and another site's drop-down list never opens its menu",
           timeout: 120, requires: [.shellDriver, .fixtures]) { [self] ctx in
      let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let ws = await d.e2eCreateWorkspace(title: "WebKit scroll and point")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)

      // Scroll: the page, then an inner scroller under --selector (the page stays).
      let scrolling = await dew("open", try ctx.fixture("/agent/scroll.html").absoluteString, "--wait", "--timeout", "15")
      try ctx.require(scrolling.status == 0, "dew open", scrolling.stderr)
      let page = await dew("scroll", "400")
      ctx.expect(page.status == 0, "dew scroll 400", page.stderr)
      let y = (page.json as? [String: Any])?["scrollY"] as? Int ?? 0
      ctx.expect(y > 200, "the page scrolled", "\(String(describing: page.json))")
      _ = await dew("scroll", "top")
      let inner = await dew("scroll", "300", "--selector", "#inner")
      ctx.expect(inner.status == 0, "dew scroll --selector #inner", inner.stderr)
      ctx.expect(((inner.json as? [String: Any])?["scrollY"] as? Int ?? 0) > 100 && (inner.json as? [String: Any])?["scroller"] != nil,
                 "the inner scroller scrolled", "\(String(describing: inner.json))")
      ctx.expectEqual(await dew("js", "scrollY").json as? Int, 0, "and not the page")

      // Point and text on a form.
      let form = await dew("open", try ctx.fixture("/agent/contact-form.html").absoluteString, "--wait", "--timeout", "15")
      try ctx.require(form.status == 0, "dew open", form.stderr)
      let id = try ctx.unwrap((form.json as? [String: Any])?["id"] as? String, "its id")
      let point = await dew("point", "#email", "Your work email", "--tab", id)
      ctx.expect(point.status == 0, "dew point #email", point.stderr)
      try await ctx.waitUntil("the box is drawn round the field", timeout: 5) { E2EViewFrames.frame("agent.point.box.\(id).1", in: w) != nil }
      _ = await dew("point", "--clear", "--tab", id)
      let text = await dew("text", "--tab", id)
      ctx.expect(text.status == 0, "dew text", text.stderr)
      ctx.expect(String(describing: text.json ?? text.stdout).contains("Preferred time"), "it read the page's text", String(text.stdout.prefix(300)))

      // Another site's drop-down list in a frame: the press focuses it there and the key moves its choice there, through
      // the frame Dew knows (`WebKitDevTools.frames`); its native menu never opens.
      let framed = await dew("open", try ctx.fixture("/agent/select-frame.html").absoluteString, "--wait", "--timeout", "15")
      try ctx.require(framed.status == 0, "dew open", framed.stderr)
      let framedID = try ctx.unwrap((framed.json as? [String: Any])?["id"] as? String, "its id")
      let framedTab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: framedID), "a tab id")), "its tab")
      let framedPage = try ctx.unwrap(app.runtime.browser(for: framedTab) as? WebKitBrowserHandle, "a WebKit page")
      try await ctx.waitUntil("its frame said it's there", timeout: 10) { !framedPage.devTools.frames.isEmpty }
      let frame = try ctx.unwrap(framedPage.devTools.frames.values.first?.last, "the frame")
      @MainActor func inFrame(_ script: String) async -> Any? {
        try? await framedPage.webView.callAsyncJavaScript("return \(script);", arguments: [:], in: frame, contentWorld: .page)
      }
      @MainActor func menuOpen() -> Bool { NSApp.windows.contains { String(describing: type(of: $0)).contains("Menu") && $0.isVisible } }
      let started = Date()
      let click = await dew("click", "120,34")
      ctx.expect(click.status == 0, "dew click on the frame's list", click.stderr)
      ctx.expect(Date().timeIntervalSince(started) < 5, "it didn't wait in a menu")
      ctx.expect(!menuOpen(), "no native menu opened")
      ctx.expectEqual(await inFrame("document.activeElement && document.activeElement.id") as? String, "size", "the frame's list has the focus")
      let keyStarted = Date()
      let key = await dew("key", "down")
      ctx.expect(key.status == 0, "dew key down", key.stderr)
      ctx.expect(Date().timeIntervalSince(keyStarted) < 5, "the key didn't wait in a menu")
      ctx.expect(!menuOpen(), "still no native menu")
      ctx.expectEqual(await inFrame("document.getElementById('size').value") as? String, "s", "the key moved its choice in the frame")
    }

    s.test("dew cli: on a WebKit page, dew snapshot reads another site's frame (no secrets, roles, where to click) and a click at its point reaches it",
           timeout: 90, requires: [.shellDriver, .fixtures]) { [self] ctx in
      let (_, d, _) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      let (textDew, _) = try await dewTool(ctx, delegate, json: false)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let ws = await d.e2eCreateWorkspace(title: "WebKit frames")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let opened = await dew("open", try ctx.fixture("/dew/page-content.html").absoluteString, "--wait", "--timeout", "15")
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "its id")
      try await ctx.waitUntil("the page and its frames loaded", timeout: 10) { await dew("js", "document.readyState", "--tab", id).json as? String == "complete" }
      try? await Task.sleep(for: .seconds(1))
      let result = await dewArgs(["snapshot", "--tab", id])
      try ctx.require(result.status == 0, "dew snapshot", result.stderr)
      ctx.expect(!result.stdout.contains("frame-secret") && !result.stdout.contains("not-a-real-secret"), "no password", result.stdout)
      ctx.expect(!result.stdout.contains("5555") && !result.stdout.contains("4111"), "nothing typed in the frame's fields", result.stdout)
      let items = (result.json as? [String: Any])?["items"] as? [[String: Any]] ?? []
      func control(_ name: String) -> [String: Any]? { items.first { $0["kind"] as? String == "control" && $0["name"] as? String == name } }
      let frames = items.filter { $0["kind"] as? String == "frame" }
      ctx.expect(frames.count == 1 && frames.first?["seenInto"] as? Bool == true, "the other site's frame is read", "\(frames)")
      ctx.expect(control("Pay") != nil && control("Decoy button") == nil, "its content, not a hidden frame's", "\(items)")
      ctx.expectEqual(control("Secret")?["value"] as? String, "••••", "its password is set, not shown")
      ctx.expectEqual(control("Card number")?["value"] as? String, "••••", "and its card number")
      let pin = try ctx.unwrap(control("New PIN"), "an empty password field")
      ctx.expect(pin["value"] as? String != "••••", "an empty password isn't read as set", "\(pin)")
      ctx.expect(control("Confirm payment")?["point"] != nil, "a control in an open shadow root, with where to click it", "\(items)")
      ctx.expectEqual(control("Tip")?["role"] as? String, "button", "role=button")
      ctx.expectEqual(control("Remember card")?["role"] as? String, "checkbox", "role=checkbox")
      ctx.expectEqual(control("Terms")?["role"] as? String, "link", "role=link")
      ctx.expect(!items.contains { ($0["name"] as? String ?? "").contains("Off this frame") }, "what's placed off the frame's page isn't there")
      ctx.expect(control("Sign in")?["ref"] != nil, "the page's own controls keep their refs")
      let point = try ctx.unwrap(control("Pay")?["point"] as? [Int], "where to click Pay")
      let text = await textDew(["snapshot", "--tab", id]).stdout
      ctx.expect(text.contains("button \"Pay\" at \(point[0]),\(point[1])"), "the text says where to click it", text)
      let click = await dew("click", "\(point[0]),\(point[1])", "--tab", id)
      ctx.expect(click.status == 0, "dew click at its point", click.stderr)
      try await ctx.waitUntil("the click reached the frame's button", timeout: 5) {
        await dew("js", "window.__paid || 0", "--tab", id).json as? Int == 1
      }
    }

    s.test("dew cli: on a WebKit page with Dew in front, the agent's keys leave the person's field without the keyboard only until their next key, which lands there",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { [self] ctx in
      let (_, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let ws = await d.e2eCreateWorkspace(title: "WebKit keyboard")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let opened = await dew("open", try ctx.fixture("/agent/contact-form.html").absoluteString, "--wait", "--timeout", "15")
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      NSApp.activate(ignoringOtherApps: true)
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("Dew in front", timeout: 5) { NSApp.isActive && w.isKeyWindow }
      // The person's field (Dew Agent's chat box after a question) has the keyboard; the agent types into the page.
      let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
      field.alphaValue = 0.01
      try ctx.unwrap(w.contentView, "the window's content").addSubview(field)
      ctx.onCleanup { field.removeFromSuperview() }
      w.makeFirstResponder(field)
      @MainActor func fieldHasKeyboard() -> Bool { w.firstResponder === field || (w.firstResponder as? NSTextView)?.delegate === field }
      ctx.expect(fieldHasKeyboard(), "the field has the keyboard")
      let typed = await dew("type", "--into", "#last", "Lovelace")
      ctx.expect(typed.status == 0, "dew type --into", typed.stderr)
      try await ctx.waitUntil("typed into the page", timeout: 5) {
        await dew("js", "document.getElementById('last').value").json as? String == "Lovelace"
      }
      // No blur after the burst: in front, the page keeps the keyboard until the person's next key.
      try await Task.sleep(for: .seconds(1.5))
      ctx.expect(!fieldHasKeyboard(), "the page still has the keyboard after the input stops")
      // The person's key (posted through the app, as theirs is): the field has the keyboard before it's dispatched.
      @MainActor func personKey(_ character: String, _ code: UInt16) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
          let key = try ctx.unwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: w.windowNumber, context: nil, characters: character,
                                                    charactersIgnoringModifiers: character, isARepeat: false, keyCode: code), "a key")
          NSApp.postEvent(key, atStart: false)
        }
      }
      try personKey("x", 7)
      try await ctx.waitUntil("the person's key landed in their field", timeout: 5) {
        fieldHasKeyboard() && (field.currentEditor()?.string ?? field.stringValue) == "x"
      }
      // Their key wasn't the page taken over (the agent's next command would wait on it), and it isn't in the page.
      ctx.expectEqual(await dew("js", "document.getElementById('last').value").json as? String, "Lovelace",
                      "the agent's next command runs, and the key isn't in the page")

      // A click of the person's on a Dew button (Dew Agent's Stop, Allow, Send) moves no keyboard: their next key still
      // goes back to their field.
      try await Task.sleep(for: .seconds(1.6))
      let again = await dew("type", "--into", "#first", "Ada")
      ctx.expect(again.status == 0, "dew type --into again", again.stderr)
      ctx.expect(!fieldHasKeyboard(), "the page has the keyboard again")
      let button = NSButton(title: "Stop", target: nil, action: nil)
      button.frame = NSRect(x: 40, y: 40, width: 60, height: 24)
      try ctx.unwrap(w.contentView, "the window's content").addSubview(button)
      ctx.onCleanup { button.removeFromSuperview() }
      let at = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let click = try ctx.unwrap(NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                                      pressure: type == .leftMouseDown ? 1 : 0), "a click")
        NSApp.postEvent(click, atStart: false)
      }
      try await Task.sleep(for: .milliseconds(300))
      try personKey("y", 16)
      try await ctx.waitUntil("after a click on a button, the person's key landed in their field", timeout: 5) {
        fieldHasKeyboard() && (field.currentEditor()?.string ?? field.stringValue).hasSuffix("y")
      }
      ctx.expectEqual(await dew("js", "document.getElementById('first').value").json as? String, "Ada", "and not in the page")
    }

    // Foreground: the window a page is lent to (`WebKitAgentHost`) runs it as shown only on the desktop in use, which a
    // background run's hidden desktop isn't.
    s.test("dew cli: on WebKit, a page that isn't showing (a background tab, a covered window's, a hidden Dew's, a minimized window's) takes clicks, keys, scrolls and screenshots, with nothing coming forward, also beside a full-screen window, and goes back to sleep afterwards",
           timeout: 180, requires: [.shellDriver, .fixtures, .foreground]) { [self] ctx in
      let (app, d, w) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, scratch) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let ws = await d.e2eCreateWorkspace(title: "WebKit hidden")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let form = try ctx.fixture("/agent/contact-form.html").absoluteString
      @MainActor func open(_ args: String...) async throws -> (id: String, page: WebKitBrowserHandle) {
        let opened = await dewArgs(["open", form, "--wait", "--timeout", "15"] + args)
        try ctx.require(opened.status == 0, "dew open", opened.stderr)
        let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "its id")
        let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: id), "a tab id")), "its tab")
        return (id, try ctx.unwrap(app.runtime.browser(for: tab) as? WebKitBrowserHandle, "a WebKit page"))
      }
      let shown = try await open()
      let behind = try await open("--background")
      let setup = "document.body.insertAdjacentHTML('afterbegin', '<button id=hit style=\"display:block\" onclick=\"window.__hits=(window.__hits||0)+1\">Hit</button>'); "
        + "document.body.insertAdjacentHTML('beforeend', '<form id=need onsubmit=\"window.__sent=1; return false\"><input id=must required><button id=send>Send</button></form>"
        + "<input type=date id=when><button id=fs onclick=\"document.documentElement.requestFullscreen().catch(() => {})\">Full</button>"
        + "<video id=vid src=/engine/h264-aac.mp4 muted preload=auto width=160 height=90></video>"
        + "<button id=vfs onclick=\"try { vid.webkitEnterFullscreen() } catch (e) {}\">Video full</button>"
        + "<button id=pip onclick=\"vid.requestPictureInPicture().catch(() => {})\">PiP</button>'); "
        + "document.addEventListener('keydown', e => window.__key = e.key); document.documentElement.style.height = '5000px'; window.__ticks = 0; setInterval(() => window.__ticks++, 20); 1"
      for id in [shown.id, behind.id] { _ = await dew("js", setup, "--tab", id) }
      NSApp.activate(ignoringOtherApps: true)
      w.makeKeyAndOrderFront(nil)
      try await ctx.waitUntil("Dew in front", timeout: 5) { NSApp.isActive && w.isKeyWindow }
      // The person's keyboard in the shown page, as after a click there: the drives below leave it there.
      w.makeFirstResponder(shown.page.webView)
      try await ctx.waitUntil("the shown page has the keyboard", timeout: 5) {
        (w.firstResponder as? NSView)?.isDescendant(of: shown.page.webView) == true
      }

      /// Dew's windows on the screen that can be seen (alpha above 0), from the window server: WebKit's own windows included.
      @MainActor func shownWindows() -> [Int: String] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        var shown: [Int: String] = [:]
        for info in list where (info[kCGWindowOwnerPID as String] as? Int32) == ProcessInfo.processInfo.processIdentifier
          && (info[kCGWindowAlpha as String] as? Double ?? 0) > 0 {
          let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
          shown[info[kCGWindowNumber as String] as? Int ?? 0] = "layer \(info[kCGWindowLayer as String] as? Int ?? 0) \(bounds["Width"] ?? 0)x\(bounds["Height"] ?? 0)"
        }
        return shown
      }
      @MainActor func noneMoreShown(than before: [Int: String], _ name: String) {
        let more = shownWindows().filter { before[$0.key] == nil }
        ctx.expect(more.isEmpty, "\(name): no window of Dew's more on screen", more.values.sorted().joined(separator: ", "))
      }

      /// The person's screen as it was: Dew's window key and main, its keyboard where it was (unless the lent page had it:
      /// it went with the page), no window of Dew's more on screen, in the Window menu or in accessibility, the page lent
      /// to a transparent window that can't be key.
      @MainActor func nothingCameForward(_ page: WebKitBrowserHandle, _ name: String, keyboard front: NSResponder?, key: NSWindow?,
                                         main: NSWindow?, shown: [Int: String]) {
        noneMoreShown(than: shown, name)
        let keyboardStayed = w.firstResponder === front || (front as? NSView)?.isDescendant(of: page.webView) == true
        ctx.expect(NSApp.keyWindow === key && NSApp.mainWindow === main, "\(name): Dew's key and main window as they were",
                   "active \(NSApp.isActive), key \(NSApp.keyWindow.map { "\(type(of: $0))" } ?? "none"), main \(NSApp.mainWindow.map { "\(type(of: $0))" } ?? "none")")
        ctx.expect(keyboardStayed, "\(name): Dew's keyboard where it was",
                   "before \(front.map { "\(type(of: $0))" } ?? "none"), now \(w.firstResponder.map { "\(type(of: $0))" } ?? "none")")
        ctx.expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier, "\(name): Dew still the app in front")
        guard let host = page.agentHost else { ctx.expect(false, "\(name): the page is lent to a window of its own"); return }
        ctx.expect(host.alphaValue == 0 && host.ignoresMouseEvents && !host.canBecomeKey && !host.canBecomeMain && host.isExcludedFromWindowsMenu,
                   "\(name): that window is transparent, click-through, never key or main, not in the Window menu")
        ctx.expect(host.level == .statusBar, "\(name): above every window")
        ctx.expect(!host.isKeyWindow, "\(name): not key")
        ctx.expect(!(NSApp.accessibilityWindows() ?? []).contains { ($0 as AnyObject) === host }, "\(name): not in accessibility")
      }
      /// Drives the page with dew; the time its first call (a click) took.
      @discardableResult @MainActor func drives(_ id: String, _ page: WebKitBrowserHandle, hits: Int, _ name: String) async -> Duration {
        let front = w.firstResponder
        let (key, main) = (NSApp.keyWindow, NSApp.mainWindow)
        let before = shownWindows()
        let started = ContinuousClock.now
        let clicked = await dew("click", "#hit", "--tab", id)
        let firstCall = ContinuousClock.now - started
        ctx.expect(clicked.status == 0, "\(name): dew click", clicked.stderr)
        ctx.expectEqual(await dew("js", "window.__hits", "--tab", id).json as? Int, hits, "\(name): the click got there")
        let typed = await dew("type", "\(hits)", "--into", "#first", "--tab", id)
        ctx.expect(typed.status == 0, "\(name): dew type", typed.stderr)
        ctx.expect((await dew("js", "document.getElementById('first').value", "--tab", id).json as? String)?.hasSuffix("\(hits)") == true,
                   "\(name): the typing got there")
        ctx.expectEqual(await dew("key", "x", "--tab", id).status, 0, "\(name): dew key")
        ctx.expectEqual(await dew("js", "window.__key", "--tab", id).json as? String, "x", "\(name): the key got there")
        ctx.expectEqual(await dew("js", "document.hidden", "--tab", id).json as? Bool, false, "\(name): the page runs as shown")
        // As a page in a window that isn't in front: its field has the focus, the page not (`WebKitAgentHost`).
        ctx.expectEqual(await dew("js", "document.activeElement && document.activeElement.id", "--tab", id).json as? String, "first",
                        "\(name): its field has the focus")
        ctx.expectEqual(await dew("js", "document.hasFocus()", "--tab", id).json as? Bool, false, "\(name): the page, as behind a window, not")
        let ticks = await dew("js", "window.__ticks", "--tab", id).json as? Int ?? 0
        try? await Task.sleep(for: .milliseconds(500))
        ctx.expect((await dew("js", "window.__ticks", "--tab", id).json as? Int ?? 0) - ticks > 10, "\(name): its timers run",
                   "lent \(page.agentHost != nil), last drive ended because \(page.driveEndedBecause ?? "none ended")")
        let scrolled = await dew("scroll", "200", "--tab", id)
        ctx.expect(scrolled.status == 0, "\(name): dew scroll", scrolled.stderr)
        let file = "hidden-\(hits).png"
        let shot = await dew("screenshot", "--page", file, "--tab", id)
        ctx.expect(shot.status == 0 && NSImage(contentsOf: scratch.appendingPathComponent(file)) != nil, "\(name): the page draws for a screenshot", shot.stderr)
        nothingCameForward(page, name, keyboard: front, key: key, main: main, shown: before)
        return firstCall
      }

      // A background tab: no window at all. It stays a background tab.
      ctx.expectEqual(await dew("js", "document.hidden", "--tab", behind.id).json as? Bool, true, "a background tab is hidden")
      await drives(behind.id, behind.page, hits: 1, "a background tab")
      ctx.expect(behind.page.view.window == nil, "it's still a background tab")
      // For the brief: the person's screen while the agent drives the background tab, and the page the agent sees.
      if let screen = w.screen { _ = ctx.captureScreen(screen, "webkit-hidden-drive-screen") }
      if let png = try? Data(contentsOf: scratch.appendingPathComponent("hidden-1.png")) { _ = ctx.attach(png, name: "webkit-hidden-drive-agent-screenshot.png") }
      ctx.expect(!behind.page.discard(), "a page being driven isn't freed")
      // Shown during the drive: it comes back to its pane at once, and takes input there.
      ctx.expectEqual(await dew("go", behind.id).status, 0, "dew go to it")
      try await ctx.waitUntil("shown, it's back in its pane", timeout: 5) { behind.page.agentHost == nil && behind.page.webView.window === w }
      ctx.expectEqual(await dew("click", "#hit", "--tab", behind.id).status, 0, "dew click in its pane")
      ctx.expectEqual(await dew("js", "window.__hits", "--tab", behind.id).json as? Int, 2, "the click got there")
      ctx.expectEqual(await dew("go", shown.id).status, 0, "dew go back")

      // The window covered by another, as wide as the screen: the page goes to a window of its own, above every window, and
      // it shows live in its place.
      // A new one each time: macOS can read the window as uncovered under one put back up after `orderOut`.
      let screenFrame = try ctx.unwrap(w.screen, "its screen").frame
      @MainActor func coverWindow() -> NSWindow {
        let cover = NSWindow(contentRect: screenFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        cover.isReleasedWhenClosed = false
        cover.backgroundColor = .black
        cover.order(.above, relativeTo: w.windowNumber)
        ctx.onCleanup { cover.orderOut(nil) }
        return cover
      }
      var cover = coverWindow()
      try await ctx.waitUntil("covered, the page is hidden", timeout: 5) { await dew("js", "document.hidden", "--tab", shown.id).json as? Bool == true }
      ctx.expect(NSApp.keyWindow === w, "the cover doesn't take the key window")
      let mirroredStep = await drives(shown.id, shown.page, hits: 1, "a covered window's page")
      // Live in its place: what the agent changes on the page shows there, in the covered window's own picture (what Mission
      // Control, App Exposé and window thumbnails show).
      /// The page's color in its place, from the covered window's own picture: in its left margin, halfway down.
      @MainActor func colorInPlace() -> WindowServerCapture.Pixel? {
        let at = shown.page.view.convert(NSPoint(x: 10, y: shown.page.view.bounds.midY), to: nil)
        return WindowServerCapture.windowImage(w).flatMap {
          WindowServerCapture.pixel($0, atTopLeftPoint: CGPoint(x: at.x, y: w.frame.height - at.y), scale: w.backingScaleFactor)
        }
      }
      @MainActor func isMagenta(_ p: WindowServerCapture.Pixel?) -> Bool { p.map { $0.r > 200 && $0.g < 80 && $0.b > 200 } ?? false }
      /// The covered window's own picture as an artifact, the page still lent as it's taken.
      @MainActor func grab(_ name: String) {
        if let image = WindowServerCapture.windowImage(w), let png = WindowServerCapture.pngData(image) { ctx.attach(png, name: name + ".png") }
        ctx.expect(shown.page.agentHost != nil, "\(name): the page is still lent", "last drive ended because \(shown.page.driveEndedBecause ?? "none ended")")
      }
      let paint = "document.documentElement.style.background = 'rgb(255, 0, 255)'; 1"
      let unpaint = "document.documentElement.style.background = ''; 1"
      ctx.expect(shown.page.lentMirror != nil && !shown.page.view.subviews.contains { $0 is NSImageView }, "a live mirror of it stays in its place")
      grab("covered-window-before-change")
      ctx.expectEqual(await dew("js", paint, "--tab", shown.id).status, 0, "dew js: the page's background changed")
      try await ctx.waitUntil("the change shows in its place", timeout: 3) { isMagenta(colorInPlace()) }
      grab("covered-window-after-change")
      _ = await dew("js", unpaint, "--tab", shown.id)

      // WebKit's own pop-ups and full screen, asked for by the agent's clicks on the lent page, above every window: nothing
      // shows over the person's screen, nothing takes a click or the keyboard, and the desktop doesn't change.
      do {
        let front = w.firstResponder
        let (key, main) = (NSApp.keyWindow, NSApp.mainWindow)
        let before = shownWindows()
        let spaces = Changes()
        let spaceWatch = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                                                           queue: .main) { _ in MainActor.assumeIsolated { spaces.count += 1 } }
        defer { NSWorkspace.shared.notificationCenter.removeObserver(spaceWatch) }
        try await ctx.waitUntil("its video loaded", timeout: 10) { await dew("js", "vid.readyState", "--tab", shown.id).json as? Int ?? 0 >= 1 }
        /// A pop-up: WebKit made a window for it (so the step tests something), and it isn't on the screen.
        @MainActor func press(_ selector: String, _ name: String, popUp: Bool = false) async throws {
          let had = Set(NSApp.windows.map(ObjectIdentifier.init))
          ctx.expectEqual(await dew("click", selector, "--tab", shown.id).status, 0, "\(name): dew click")
          try await Task.sleep(for: .seconds(1))
          noneMoreShown(than: before, name)
          guard popUp else { return }
          let made = NSApp.windows.filter { !had.contains(ObjectIdentifier($0)) }
          ctx.expect(!made.isEmpty && made.allSatisfy { !$0.isVisible }, "\(name): WebKit's pop-up came, kept off the screen",
                     made.map { "\(type(of: $0)) visible \($0.isVisible) alpha \($0.alphaValue)" }.joined(separator: ", "))
        }
        try await press("#send", "a form's empty required field", popUp: true)
        ctx.expectEqual(await dew("js", "[window.__sent || 0, +document.getElementById('must').validity.valueMissing]", "--tab", shown.id).json as? [Int],
                        [0, 1], "the form wasn't sent: its field is still missing")
        // Its picker, when one comes, is kept off the screen as the bubble is.
        try await press("#when", "a date field")
        try await press("#fs", "the page going full screen")
        try await press("#vfs", "its video going full screen")
        try await press("#pip", "its video in Picture in Picture")
        ctx.expectEqual(await dew("js", "[!!document.fullscreenElement, vid.webkitDisplayingFullscreen, !!document.pictureInPictureElement]",
                                  "--tab", shown.id).json as? [Bool], [false, false, false], "no full screen or Picture in Picture in the page")
        ctx.expect(shown.page.webView.fullscreenState == .notInFullscreen && !shown.page.state.isInPictureInPicture,
                   "nor in WebKit's windows for them")
        ctx.expect(spaces.count == 0 && !w.styleMask.contains(.fullScreen), "the desktop didn't change")
        nothingCameForward(shown.page, "WebKit's pop-ups", keyboard: front, key: key, main: main, shown: before)
      }
      // From here on each cover comes right after the last one went. macOS doesn't count a window as covering while it
      // animates in, and the page still reads hidden until it has seen the last cover go: so a cover waits until the window
      // itself reads covered, and taking it away waits until the page reads shown again.
      @MainActor func uncovered(_ name: String) async throws {
        cover.orderOut(nil)
        try await ctx.waitUntil(name, timeout: 5) {
          guard shown.page.agentHost == nil, shown.page.webView.window === w, shown.page.lentMirror == nil,
                !shown.page.view.subviews.contains(where: { $0 is NSImageView }), shown.page.showsInPlace else { return false }
          return await dew("js", "document.hidden", "--tab", shown.id).json as? Bool == false
        }
      }
      @MainActor func covered(_ name: String) async throws {
        cover = coverWindow()
        try await ctx.waitUntil(name, timeout: 5) {
          guard !shown.page.showsInPlace else { return false }
          return await dew("js", "document.hidden", "--tab", shown.id).json as? Bool == true
        }
      }
      try await uncovered("uncovered, it's back in its window")

      // Where the window it's lent to can't be mirrored, its last picture stays in its place instead, and the drive works
      // as with the mirror.
      WindowMirror.contextNotFoundForTests = true
      ctx.onCleanup { WindowMirror.contextNotFoundForTests = false }
      try await covered("covered, no mirror: the page is hidden")
      let stillStarted = ContinuousClock.now
      let stillClick = await dew("click", "#hit", "--tab", shown.id)
      let stillStep = ContinuousClock.now - stillStarted
      ctx.expect(stillClick.status == 0, "no mirror: dew click", stillClick.stderr)
      ctx.expectEqual(await dew("js", "window.__hits", "--tab", shown.id).json as? Int, 2, "no mirror: the click got there")
      ctx.expect(shown.page.agentHost != nil && shown.page.lentMirror == nil && shown.page.view.subviews.contains { $0 is NSImageView },
                 "no mirror: its picture stays in its place")
      grab("covered-window-still-before-change")
      ctx.expectEqual(await dew("js", paint, "--tab", shown.id).status, 0, "no mirror: dew js")
      try? await Task.sleep(for: .seconds(1))
      ctx.expect(!isMagenta(colorInPlace()), "no mirror: the picture in its place is the one from before the change")
      grab("covered-window-still-after-change")
      _ = await dew("js", unpaint + "; window.__hits = 1", "--tab", shown.id)
      try await uncovered("no mirror: uncovered, it's back in its window")
      // The first call after a lend, with the mirror (no picture taken first) and without, a few times each.
      var times: [String: [Duration]] = ["mirror": [mirroredStep], "still picture": [stillStep]]
      for mirrored in [true, false, true, false, true, false] {
        WindowMirror.contextNotFoundForTests = !mirrored
        try await covered("covered for a timed click")
        let started = ContinuousClock.now
        let clicked = await dew("click", "#hit", "--tab", shown.id)
        times[mirrored ? "mirror" : "still picture", default: []].append(ContinuousClock.now - started)
        ctx.expect(clicked.status == 0, "timed click", clicked.stderr)
        ctx.expect(shown.page.agentHost != nil, "timed click: the page is lent", "last drive ended because \(shown.page.driveEndedBecause ?? "none ended")")
        try await uncovered("uncovered after a timed click")
      }
      WindowMirror.contextNotFoundForTests = false
      for (kind, list) in times.sorted(by: { $0.key < $1.key }) {
        ctx.log("first dew click after a lend, \(kind): " + list.map { "\(Int($0 / .milliseconds(1))) ms" }.joined(separator: ", "))
      }
      _ = await dew("js", "window.__hits = 1", "--tab", shown.id)

      // An outside agent's raw calls with no focus emulation first: a click starts the drive, and ending it puts the page back.
      cover = coverWindow()
      try await ctx.waitUntil("covered again", timeout: 5) { await dew("js", "document.hidden", "--tab", shown.id).json as? Bool == true }
      let at = try ctx.unwrap(await dew("js", "scrollTo(0, 0); const r = document.getElementById('hit').getBoundingClientRect(); [r.x + r.width / 2, r.y + r.height / 2]",
                                        "--tab", shown.id).json as? [Double], "the button's place")
      // A drive only for a page that doesn't show: the covered window can read uncovered for a moment around the click.
      let showedBefore = shown.page.showsInPlace
      for type in ["mousePressed", "mouseReleased"] {
        _ = try await shown.page.devToolsMethod("Input.dispatchMouseEvent", params: ["type": type, "x": at[0], "y": at[1], "button": "left", "clickCount": 1])
      }
      ctx.expectEqual(await dew("js", "window.__hits", "--tab", shown.id).json as? Int, 2, "a raw click got there")
      ctx.expect(showedBefore || shown.page.agentHost != nil, showedBefore ? "it showed as it came, so no drive was needed" : "and started a drive",
                 "last drive ended because \(shown.page.driveEndedBecause ?? "none ended"), window uncovered \(w.occlusionState.contains(.visible)), "
                   + "screen off \(WebKitBrowserHandle.screenOff)")
      _ = try await shown.page.devToolsMethod("Emulation.setFocusEmulationEnabled", params: ["enabled": false])
      ctx.expect(shown.page.agentHost == nil && shown.page.webView.window === w, "ending it puts the page back in its window")
      try await ctx.waitUntil("asleep again", timeout: 5) { await dew("js", "document.hidden", "--tab", shown.id).json as? Bool == true }
      cover.orderOut(nil)

      // Dew hidden, then the window minimized.
      NSApp.hide(nil)
      ctx.onCleanup { NSApp.unhideWithoutActivation() }
      try await ctx.waitUntil("hidden, the page is hidden", timeout: 5) { await dew("js", "document.hidden", "--tab", shown.id).json as? Bool == true }
      ctx.expectEqual(await dew("click", "#hit", "--tab", shown.id).status, 0, "Dew hidden: dew click")
      ctx.expectEqual(await dew("js", "window.__hits", "--tab", shown.id).json as? Int, 3, "Dew hidden: the click got there")
      ctx.expect(NSApp.isHidden, "Dew stays hidden")
      NSApp.unhide(nil)
      try await ctx.waitUntil("unhidden, it's back in its window", timeout: 5) { shown.page.agentHost == nil && shown.page.webView.window === w }
      w.miniaturize(nil)
      ctx.onCleanup { if w.isMiniaturized { w.deminiaturize(nil) } }
      try await ctx.waitUntil("minimized, the page is hidden", timeout: 5) { await dew("js", "document.hidden", "--tab", shown.id).json as? Bool == true }
      ctx.expectEqual(await dew("click", "#hit", "--tab", shown.id).status, 0, "minimized: dew click")
      ctx.expectEqual(await dew("js", "window.__hits", "--tab", shown.id).json as? Int, 4, "minimized: the click got there")
      ctx.expect(w.isMiniaturized, "the window stays minimized")
      w.deminiaturize(nil)
      try await ctx.waitUntil("back from the Dock, it's in its window", timeout: 5) { shown.page.agentHost == nil && shown.page.webView.window === w }

      // Dew's window in full screen, a desktop of its own with no desktop picture: the background tab runs all the same.
      w.toggleFullScreen(nil)
      ctx.onCleanup { if w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) } }
      try await ctx.waitUntil("full screen", timeout: 10) { w.styleMask.contains(.fullScreen) }
      try await Task.sleep(for: .seconds(1))
      await drives(behind.id, behind.page, hits: 3, "beside a full-screen window")
      _ = try await behind.page.devToolsMethod("Emulation.setFocusEmulationEnabled", params: ["enabled": false])
      w.toggleFullScreen(nil)
      try await ctx.waitUntil("out of full screen", timeout: 10) { !w.styleMask.contains(.fullScreen) }
      try await Task.sleep(for: .seconds(1))

      // Left alone, the background tab's drive ends and it sleeps again.
      ctx.expectEqual(await dew("click", "#hit", "--tab", behind.id).status, 0, "the background tab again")
      ctx.expect(behind.page.agentHost != nil, "driven")
      try await Task.sleep(for: WebKitBrowserHandle.drivenFor + .seconds(2))
      ctx.expect(behind.page.agentHost == nil, "left alone, the drive ends")
      ctx.expectEqual(await dew("js", "document.hidden", "--tab", behind.id).json as? Bool, true, "and the page sleeps again")
    }

    s.test("dew cli: a WebKit page's DevTools answers: isolated worlds per document, bindings, scripts for new documents (added and removed) and layout",
           timeout: 90, requires: [.shellDriver, .fixtures]) { [self] ctx in
      let (app, d, _) = try await WebKitRoutingE2ESuites.setUp(ctx, on: true)
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let ws = await d.e2eCreateWorkspace(title: "WebKit DevTools")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let opened = await dew("open", try ctx.fixture("/agent/select.html").absoluteString, "--wait", "--timeout", "15")
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "its id")
      let tab = try ctx.unwrap(app.library.tab(withID: try ctx.unwrap(UUID(uuidString: id), "a tab id")), "its tab")
      let page = try ctx.unwrap(app.runtime.browser(for: tab) as? WebKitBrowserHandle, "a WebKit page")
      @MainActor func call(_ method: String, _ params: [String: any Sendable] = [:]) async throws -> [String: Any] {
        let json = try await page.devToolsMethod(method, params: params)
        return try ctx.unwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], "\(method)'s answer")
      }

      // A world: one context per name and document, its globals its own, the page's DOM shared.
      let tree = try await call("Page.getFrameTree")
      let frame = try ctx.unwrap(((tree["frameTree"] as? [String: Any])?["frame"] as? [String: Any])?["id"] as? String, "the frame's id")
      let world = try ctx.unwrap(try await call("Page.createIsolatedWorld", ["frameId": frame, "worldName": "e2e"])["executionContextId"] as? Int,
                                 "a context")
      ctx.expectEqual(try await call("Page.createIsolatedWorld", ["frameId": frame, "worldName": "e2e"])["executionContextId"] as? Int, world,
                      "the same context for the same world and document")
      @MainActor func value(_ expression: String, in context: Int?, awaits: Bool = false) async throws -> Any? {
        var params: [String: any Sendable] = ["expression": expression, "returnByValue": true, "awaitPromise": awaits]
        if let context { params["contextId"] = context }
        let answer = try await call("Runtime.evaluate", params)
        if let exception = answer["exceptionDetails"] { return "exception: \(exception)" }
        return (answer["result"] as? [String: Any])?["value"]
      }
      _ = try await value("window.__e2eWorld = 7", in: world)
      ctx.expectEqual(try await value("window.__e2eWorld", in: world) as? Int, 7, "its own global")
      ctx.expect(try await value("window.__e2eWorld", in: nil) == nil, "not the page's")
      ctx.expectEqual(try await value("document.getElementById('size').options.length", in: world) as? Int, 6, "the page's DOM")
      ctx.expectEqual(try await value("Promise.resolve({a: [1, 'b']})", in: world, awaits: true) as? [String: [AnyHashable]], ["a": [1, "b"]],
                      "an awaited value, by value")
      ctx.expectEqual(try await value("var q = 2; q * 3", in: world) as? Int, 6, "statements, not only an expression")
      ctx.expect((try await value("throw new Error('nope')", in: world) as? String)?.contains("nope") == true, "an exception says so")

      // A binding in that world: the page's calls come back as events of its context.
      var calls: [(String, Int)] = []
      let token = page.observeDevToolsEvents { method, params in
        if method == "Runtime.bindingCalled", let payload = params["payload"] as? String, let context = params["executionContextId"] as? Int {
          calls.append((payload, context))
        }
      }
      ctx.onCleanup { _ = token }
      _ = try await call("Runtime.addBinding", ["name": "__e2eBinding", "executionContextName": "e2e"])
      _ = try await value("__e2eBinding('hello'); 1", in: world)
      try await ctx.waitUntil("the binding's call", timeout: 5) { !calls.isEmpty }
      ctx.expectEqual(calls.first?.0, "hello", "its payload")
      ctx.expectEqual(calls.first?.1, world, "from its world's context")

      // A script for new documents, in a world: on the next document; removed, not on the one after (Dew's own stay).
      let added = try ctx.unwrap(try await call("Page.addScriptToEvaluateOnNewDocument", ["source": "window.__e2eNew = 'yes'", "worldName": "e2e"])["identifier"] as? String,
                                 "its identifier")
      _ = await dew("reload", "--wait")
      try await ctx.waitUntil("the next document", timeout: 10) { (try? await value("document.readyState", in: nil)) as? String == "complete" }
      let next = try ctx.unwrap(try await call("Page.createIsolatedWorld", ["frameId": frame, "worldName": "e2e"])["executionContextId"] as? Int, "its context")
      ctx.expect(next != world, "a new document's context is new")
      ctx.expectEqual(try await value("window.__e2eNew", in: next) as? String, "yes", "the script ran in it")
      ctx.expect((try await value("window.__e2eWorld", in: world) as? String)?.hasPrefix("exception") == true, "the old document's context is gone")
      _ = try await call("Page.removeScriptToEvaluateOnNewDocument", ["identifier": added])
      _ = await dew("reload", "--wait")
      try await ctx.waitUntil("the document after", timeout: 10) { (try? await value("document.readyState", in: nil)) as? String == "complete" }
      let after = try ctx.unwrap(try await call("Page.createIsolatedWorld", ["frameId": frame, "worldName": "e2e"])["executionContextId"] as? Int, "its context")
      ctx.expect(try await value("window.__e2eNew", in: after) == nil, "removed: not run")
      let scripts = page.webView.configuration.userContentController.userScripts.map(\.source)
      ctx.expect(WebKitPageScripts.userScripts.allSatisfy { own in scripts.contains(own.source) }, "Dew's own scripts are still there")
      ctx.expect(!scripts.contains("window.__e2eNew = 'yes'"), "the removed one isn't")

      // Layout.
      let metrics = try await call("Page.getLayoutMetrics")
      ctx.expect(((metrics["cssLayoutViewport"] as? [String: Any])?["clientWidth"] as? Double ?? 0) > 100, "its viewport")
    }
  }
}

/// How many times something changed, counted from a notification (`dew cli: on WebKit, a page that isn't showing…`).
@MainActor private final class Changes {
  var count = 0
}
