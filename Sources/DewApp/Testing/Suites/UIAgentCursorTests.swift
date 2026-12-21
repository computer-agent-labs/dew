#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The agent's pointer and the person taking a page over, with the real `dew` binary as an agent runs it: the pointer
/// and the box round what it acts on land on the
/// element (scrolled, in a frame, zoomed), drawn over the page and not in its own screenshot unless asked; the person's
/// pointer, click or keys on the page pause the agent's next input until Resume agent. Window captures for review
/// (`agent-cursor-*.png`).
extension UISuites {
  func addAgentCursorTests(_ s: E2ESuite) {
    s.test("agent cursor: the pointer and a box round what the agent acts on, on the element when scrolled, in a frame and zoomed; "
           + "in the page's screenshot only when asked", timeout: 150, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      let page = try await cursorPage(ctx, "E2E pointer")
      let (w, id, dew, env, view) = (page.window, page.id, page.dew, page.env, page.view)
      let presence = AgentPresence.shared
      let tabID = UUID(uuidString: id)!
      ctx.expect(presence.cursors[tabID] == nil, "no pointer before the agent acts")

      // Clicks: the box is the button's, in the page view's points, and drawn there.
      try await clickAndCheck(ctx, page, "#top", what: "a button", capture: "agent-cursor-click.png")
      let pointer = try ctx.unwrap(E2EViewFrames.frame("agent.cursor.pointer.\(id)", in: w), "the pointer is drawn")
      let tip = try ctx.unwrap(presence.cursors[tabID]?.point, "the pointer's point")
      let overlay = try ctx.unwrap(E2EViewFrames.frame("agent.cursor.\(id)", in: w), "the overlay")
      ctx.expect(abs(pointer.minX - (overlay.minX + tip.x)) < 1.5 && abs(pointer.maxY - (overlay.maxY - tip.y)) < 1.5,
                 "the pointer's tip is on the click's point", "pointer \(pointer) overlay \(overlay) tip \(tip)")
      let clicks = await dew(["js", "__clicks.join(',')", "--tab", id], env).json as? String
      ctx.expectEqual(clicks, "top", "and the click went to the button")

      // Scrolled into view first: the box is where the button is now.
      try await clickAndCheck(ctx, page, "#far", what: "a button far down", capture: "agent-cursor-scrolled.png")
      _ = await dew(["scroll", "top", "--tab", id], env)

      // A frame Dew can see into: the button inside it, offset by the frame.
      let inner = try await rect(dew, env, id, "(() => { const f = document.querySelector('#same'), r = f.contentDocument.querySelector('#inner').getBoundingClientRect(), o = f.getBoundingClientRect(); return [o.left + r.left, o.top + r.top, r.width, r.height]; })()")
      try await clickAndCheck(ctx, page, "\(Int(inner.midX)),\(Int(inner.midY))", what: "a button in a frame", expected: inner,
                              capture: "agent-cursor-frame.png")
      ctx.expectEqual(await dew(["js", "__clicks.at(-1)", "--tab", id], env).json as? String, "inner", "the click reached it")

      // Another site's frame: the pointer only (Dew can't see what's in it).
      let other = try await rect(dew, env, id, "(r => [r.left, r.top, r.width, r.height])(document.querySelector('#other').getBoundingClientRect())")
      let across = await dew(["click", "\(Int(other.minX + 90)),\(Int(other.minY + 40))", "--tab", id], env)
      ctx.expect(across.status == 0, "a click in another site's frame", across.stderr)
      ctx.expect(presence.cursors[tabID]?.target == nil, "no box: Dew can't see into it", String(describing: presence.cursors[tabID]))
      ctx.expect(presence.cursors[tabID]?.point != nil, "the pointer still shows where it clicked")

      // Typing into a field, and a list picked from: their boxes.
      let typed = await dew(["type", "hello", "--into", "#field", "--tab", id], env)
      ctx.expect(typed.status == 0, "dew type --into", typed.stderr)
      try expectBox(ctx, page, try await elementRect(dew, env, id, "#field"), "the field typed into")
      let picked = await dew(["select", "#size", "Medium", "--tab", id], env)
      ctx.expect(picked.status == 0, "dew select", picked.stderr)
      try expectBox(ctx, page, try await elementRect(dew, env, id, "#size"), "the list picked from")
      // By ref, as Dew Agent picks (the box from where the ref lands): the list, and one in a frame Dew can see into, the box
      // offset by the frame.
      _ = await dew(["click", "#top", "--tab", id], env)
      let items = (await dew(["snapshot", "--tab", id], env).json as? [String: Any])?["items"] as? [[String: Any]] ?? []
      let lists = items.filter { $0["role"] as? String == "combobox" }
      let sizeRef = try ctx.unwrap(lists.first { $0["value"] as? String == "Medium" }?["ref"] as? Int, "the list's ref")
      let byRef = await dew(["select", "@\(sizeRef)", "Large", "--tab", id], env)
      ctx.expect(byRef.status == 0, "dew select by ref", byRef.stderr)
      try expectBox(ctx, page, try await elementRect(dew, env, id, "#size"), "the list picked from by ref")
      let framedRef = try ctx.unwrap(lists.first { $0["value"] as? String == "Vanilla" }?["ref"] as? Int, "the framed list's ref")
      let framed = await dew(["select", "@\(framedRef)", "Chocolate", "--tab", id], env)
      ctx.expect(framed.status == 0, "dew select by ref in a frame", framed.stderr)
      // lint: spelling-ok the fixture page's element id
      let flavor = try await rect(dew, env, id, "(() => { const f = document.querySelector('#same'), r = f.contentDocument.querySelector('#flavour').getBoundingClientRect(), o = f.getBoundingClientRect(); return [o.left + r.left, o.top + r.top, r.width, r.height]; })()")
      try expectBox(ctx, page, flavor, "the list in a frame, by ref")
      // lint: spelling-ok the fixture page's element id
      let flavorValue = await dew(["js", "document.querySelector('#same').contentDocument.querySelector('#flavour').value", "--tab", id], env).json as? String
      ctx.expectEqual(flavorValue, "Chocolate", "picked in the frame")

      // Zoomed to 150 %: the box still sits on the button.
      let browser = try ctx.unwrap(page.app.runtime.browser(for: page.tab), "the page's browser")
      ctx.onCleanup { browser.setZoomLevel(0) }
      browser.setZoomLevel(log(1.5) / log(1.2))
      try await ctx.waitUntil("the page is zoomed", timeout: 5) {
        let ratio = await dew(["js", "devicePixelRatio", "--tab", id], env).json as? Double ?? 0
        return abs(ratio / w.backingScaleFactor - 1.5) < 0.02
      }
      try await clickAndCheck(ctx, page, "#second", what: "a button, zoomed", capture: "agent-cursor-zoomed.png")
      browser.setZoomLevel(0)

      // The page's own screenshot leaves the pointer out; --cursor draws it in.
      _ = await dew(["click", "#top", "--tab", id], env)
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-cursor-\(UUID().uuidString)")
      ctx.onCleanup { try? FileManager.default.removeItem(at: folder) }
      let plainPath = folder.appendingPathComponent("plain.png").path, withPath = folder.appendingPathComponent("with.png").path
      let plain = await dew(["screenshot", plainPath, "--tab", id], env)
      let with = await dew(["screenshot", withPath, "--tab", id, "--cursor"], env)
      ctx.expect(plain.status == 0 && with.status == 0, "both page screenshots", plain.stderr + with.stderr)
      ctx.expectEqual(await dew(["screenshot", "--cursor"], env).status, 2, "--cursor needs a page")
      let plainImage = try ctx.unwrap(Self.loadImage(plainPath), "the plain screenshot")
      let withImage = try ctx.unwrap(Self.loadImage(withPath), "the one with the pointer")
      let box = try ctx.unwrap(presence.pointed[tabID]?.target, "where the box is")
      let scale = Double(plainImage.width) / view.bounds.width
      // On the top-left bracket's top arm, above the button.
      let frame = AgentCursorBox.frame(box), drawn = frame.insetBy(dx: 1.25, dy: 1.25)
      let curve = min(AgentCursorBox.radius(frame), drawn.width / 4, drawn.height / 4)
      let along = (curve + AgentBrackets.arm(side: drawn.width, radius: curve)) / 2
      let edge = CGPoint(x: (drawn.minX + along) * scale, y: drawn.minY * scale)
      let far = CGPoint(x: Double(plainImage.width) - 20, y: Double(plainImage.height) - 20)
      ctx.expect(Self.pixel(plainImage, at: edge) != Self.pixel(withImage, at: edge), "the box is drawn in with --cursor",
                 "\(String(describing: Self.pixel(plainImage, at: edge))) vs \(String(describing: Self.pixel(withImage, at: edge)))")
      ctx.expectEqual(Self.pixel(plainImage, at: far), Self.pixel(withImage, at: far), "and nothing else changes")
      ctx.expect(Self.pixel(plainImage, at: edge) == Self.pixel(plainImage, at: CGPoint(x: edge.x - 6 * scale, y: edge.y)),
                 "the page's own picture has no box: it's Dew's, not the page's")
      if let data = FileManager.default.contents(atPath: withPath) { _ = ctx.attach(data, name: "agent-cursor-page-screenshot.png") }

      // Gone with the marker; nothing on a page no agent acted on.
      try await ctx.waitUntil("the pointer goes with the marker", timeout: AgentPresence.linger + 3) {
        E2EViewFrames.frame("agent.cursor.pointer.\(id)", in: w) == nil
      }
      let person = await dew(["open", try ctx.fixture("/agent/cursor.html").absoluteString, "--wait", "--timeout", "15"], [:])
      let personID = try ctx.unwrap((person.json as? [String: Any])?["id"] as? String, "a page of the person's")
      ctx.onCleanup { _ = await dew(["close", personID], [:]) }
      _ = await dew(["js", "1", "--tab", personID], [:])
      ctx.expect(presence.cursors[UUID(uuidString: personID)!] == nil, "a page only read has no pointer")
      ctx.expect(E2EViewFrames.frame("agent.cursor.box.\(personID)", in: w) == nil, "and no box")
    }

    s.test("agent cursor: the person's pointer, click or keys on the page pause the agent's next command until it's handed back",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      try requireOneAgentAcrossCommands(ctx)
      let page = try await cursorPage(ctx, "E2E takeover")
      let (w, id, dew, env, view) = (page.window, page.id, page.dew, page.env, page.view)
      let presence = AgentPresence.shared
      let tabID = UUID(uuidString: id)!
      ctx.onCleanup {
        DewCommands.pausedWaitLimit = 600
        if presence.isPaused(tabID) { presence.resumePage(tabID) }
      }
      let inWindow = view.convert(view.bounds, to: nil)
      let middle = NSPoint(x: inWindow.midX, y: inWindow.midY)
      let offPage = NSPoint(x: inWindow.minX - 120, y: inWindow.midY)
      let clicks = { try await self.pageValue(page, "__clicks.join(',')") as? String }
      @MainActor func waits(_ what: String) async throws {
        try await ctx.waitUntil("\(what) waits", timeout: 5) { presence.takeover.isWaited(on: tabID) }
      }
      @MainActor func personClicks() async throws {
        await E2EInput.click(at: NSPoint(x: inWindow.maxX - 40, y: inWindow.minY + 40), in: w)
        try await ctx.waitUntil("the person's click pauses it", timeout: 3) { presence.isPaused(tabID) }
      }

      // Before any input, moving over the page does nothing (only reading it).
      await E2EInput.hover(to: middle, in: w)
      await E2EInput.hover(to: NSPoint(x: middle.x + 30, y: middle.y), in: w)
      try await Task.sleep(for: .milliseconds(300))
      ctx.expect(!presence.isPaused(tabID), "nothing is watched before the agent acts")

      // The agent acts; the person's pointer resting there isn't a move. Moving it is.
      ctx.expectEqual(await dew(["click", "#top", "--tab", id], env).status, 0, "the agent clicks")
      try await Task.sleep(for: .milliseconds(300))
      ctx.expect(!presence.isPaused(tabID), "a resting pointer doesn't pause it")
      await E2EInput.hover(to: NSPoint(x: middle.x + 40, y: middle.y + 10), in: w)
      do {
        try await ctx.waitUntil("moving over the page pauses it", timeout: 3) { presence.isPaused(tabID) }
      } catch {
        try ctx.fail("moving over the page didn't pause it: \(presence.takeoverWatch.explain(NSPoint(x: middle.x + 40, y: middle.y + 10), in: w))")
      }
      ctx.expect(E2EViewFrames.frame("agent.cursor.pointer.\(id)", in: w) == nil, "the agent's pointer goes: the page is the person's")
      ctx.expect(E2EViewFrames.frame("agent.glow.\(id)", in: w) == nil, "and the glow")

      // Paused by the pointer alone: the agent's click waits, and goes ahead a moment after the pointer leaves the page.
      let afterPointer = Task { let r = await dew(["click", "#second", "--tab", id], env); return (status: r.status, stderr: r.stderr, stdout: r.stdout) }
      try await waits("the click")
      try await Task.sleep(for: .milliseconds(600))
      ctx.expectEqual(try await clicks(), "top", "nothing was clicked while the pointer was over the page")
      await E2EInput.hover(to: offPage, in: w)
      let left = Date()
      let done = await afterPointer.value
      ctx.expect(done.status == 0, "the click went ahead once the pointer left", "\(done.status) \(done.stderr)")
      ctx.expect(Date().timeIntervalSince(left) < AgentTakeover<AgentCallerKey>.pointerLeftFor + 1.5, "about 3 s after it left",
                 "\(Date().timeIntervalSince(left)) s")
      ctx.expect(done.stderr.contains(DewCommands.pausedNotice), "with the notice while it waited", done.stderr)
      ctx.expect(done.stdout.contains("waitedForPerson"), "and says it waited", done.stdout)
      ctx.expectEqual(try await clicks(), "top,second", "it clicked then")

      // A click on the page is the person's until Resume agent. A script and a reload wait too, reading doesn't.
      try await personClicks()
      let resume = try await settledFrame(ctx, "Resume agent on the marker", "agent.marker.resume.\(id)", in: w)
      _ = ctx.capture(w, "agent-cursor-paused.png")
      let read = await dew(["text", "--tab", id], env)
      ctx.expect(read.status == 0 && !presence.takeover.isWaited(on: tabID), "reading the page doesn't wait", read.stderr)
      let script = Task { let r = await dew(["js", "document.title", "--tab", id], env); return (status: r.status, stderr: r.stderr) }
      try await waits("dew js")
      let reload = Task { let r = await dew(["reload", "--tab", id], env); return (status: r.status, stdout: r.stdout) }
      try await ctx.waitUntil("dew reload waits too", timeout: 5) { presence.pauseWaiters[tabID]?.count == 2 }
      await E2EInput.hover(to: offPage, in: w)
      try await Task.sleep(for: .seconds(AgentTakeover<AgentCallerKey>.pointerLeftFor + 0.5))
      ctx.expect(presence.isPaused(tabID), "a click's pause doesn't end when the pointer leaves")
      // Another page in front for a while (the person fetching something to finish the form), then back: still theirs.
      let fetched = await dew(["open", try ctx.fixture("/nav/a.html").absoluteString, "--wait", "--timeout", "15"], [:])
      let fetchedID = try ctx.unwrap((fetched.json as? [String: Any])?["id"] as? String, "another page in front")
      try await ctx.waitUntil("the page left the window", timeout: 5) { view.window == nil }
      try await Task.sleep(for: .seconds(1.5))
      ctx.expect(presence.isPaused(tabID) && presence.pauseWaiters[tabID]?.count == 2, "a click's pause outlasts another page in front")
      page.app.goToTab(tabID)
      try await ctx.waitUntil("back on the page", timeout: 5) { view.window === w }
      _ = await dew(["close", fetchedID], [:])
      try await Task.sleep(for: .milliseconds(300))
      ctx.expect(presence.isPaused(tabID), "and it's still theirs when they come back")
      let resumeAgain = try await settledFrame(ctx, "Resume agent on the marker", "agent.marker.resume.\(id)", in: w)
      await E2EInput.click(at: NSPoint(x: resumeAgain.midX, y: resumeAgain.midY), in: w)
      let ran = await script.value, reloaded = await reload.value
      ctx.expect(ran.status == 0 && ran.stderr.contains(DewCommands.pausedNotice), "the script ran once handed back", "\(ran.status) \(ran.stderr)")
      ctx.expect(reloaded.status == 0 && reloaded.stdout.contains("waitedForPerson"), "and the reload", "\(reloaded.status) \(reloaded.stdout)")
      try await ctx.waitUntil("the page is back", timeout: 10) { (try? await self.pageValue(page, "Array.isArray(window.__clicks)")) as? Bool == true }

      // On its way off Resume agent the pointer crossing the page doesn't pause it again.
      await E2EInput.hover(to: middle, in: w)
      await E2EInput.hover(to: NSPoint(x: middle.x - 60, y: middle.y - 20), in: w)
      try await Task.sleep(for: .milliseconds(400))
      ctx.expect(!presence.isPaused(tabID), "the pointer crossing the page just after Resume doesn't pause it")

      // dew press waiting on the person doesn't blind the watch or hold Dew back from coming forward.
      ctx.expectEqual(await dew(["click", "#field", "--tab", id], env).status, 0, "the agent clicks the field")
      try await personClicks()
      let before = presence.takeover.pauses[tabID]?.lastInput
      let press = Task { let r = await dew(["press", "return"], [:]); return r.status }
      try await waits("dew press")
      ctx.expectEqual(AppActivation.dewCommandsRunning, 0, "nothing holds Dew back while it waits")
      try await Task.sleep(for: .milliseconds(50))
      await E2EInput.click(at: NSPoint(x: inWindow.maxX - 60, y: inWindow.minY + 60), in: w)
      try await ctx.waitUntil("the person's clicks are still seen", timeout: 3) { presence.takeover.pauses[tabID]?.lastInput != before }
      presence.resumePage(tabID)
      ctx.expectEqual(await press.value, 0, "the press went ahead once handed back")

      // Dew's own UI: an agent can't press Resume agent itself (refused, still paused). Dew's own commands on the page in
      // front, and dew ui scroll on the page, wait for it.
      try await personClicks()
      let resumeNow = try await settledFrame(ctx, "Resume agent on the marker", "agent.marker.resume.\(id)", in: w)
      let selfResume = await dew(["ui", "click", "\(Int(resumeNow.midX)),\(Int(w.frame.height - resumeNow.midY))"], [:])
      ctx.expectEqual(selfResume.status, DewCommands.AgentExit.asking, "dew ui click on Resume agent is refused")
      ctx.expect(presence.isPaused(tabID), "and the page is still the person's")
      ctx.expectEqual(await dew(["ui", "key", "space"], [:]).status, DewCommands.AgentExit.asking, "so are dew ui keys")
      let onPage = "\(Int(middle.x)),\(Int(w.frame.height - middle.y))"
      for (what, argv) in [("dew run reloadPage", ["run", "reloadPage"]), ("dew press cmd+r", ["press", "cmd+r"]),
                           ("dew ui scroll on the page", ["ui", "scroll", "200", "--at", onPage])] {
        if !presence.isPaused(tabID) { try await personClicks() }
        let running = Task { let r = await dew(argv, [:]); return (status: r.status, stderr: r.stderr) }
        try await waits(what)
        presence.resumePage(tabID)
        let result = await running.value
        ctx.expect(result.status == 0 && result.stderr.contains(DewCommands.pausedNotice), "\(what) went ahead once handed back",
                   "\(result.status) \(result.stderr)")
        try await ctx.waitUntil("the page is back", timeout: 10) { (try? await self.pageValue(page, "Array.isArray(window.__clicks)")) as? Bool == true }
      }

      // Out of time: nothing sent, exit 6.
      try await personClicks()
      DewCommands.pausedWaitLimit = 1.5
      let late = await dew(["click", "#second", "--tab", id], env)
      DewCommands.pausedWaitLimit = 600
      ctx.expectEqual(late.status, 6, "a click that waited past the limit")
      ctx.expect(late.stderr.contains("nothing was sent"), "says nothing was sent", late.stderr)

      // Keys typed into the page pause it too.
      presence.resumePage(tabID)
      ctx.expectEqual(await dew(["click", "#field", "--tab", id], env).status, 0, "the agent clicks the field")
      w.makeFirstResponder(view)
      await E2EInput.press("x", in: w)
      try await ctx.waitUntil("keys into the page pause it", timeout: 3) { presence.isPaused(tabID) }
      ctx.expectEqual(presence.takeover.pauses[tabID]?.input, .keys, "paused by keys")

      // Stop while it waits: exit 10 at once, and the pause goes with it.
      let stopped = Task { await dew(["click", "#top", "--tab", id], env).status }
      try await waits("the click")
      let stop = try await settledFrame(ctx, "Stop on the marker", "agent.marker.stop.\(id)", in: w)
      await E2EInput.click(at: NSPoint(x: stop.midX, y: stop.midY), in: w)
      ctx.expectEqual(await stopped.value, DewCommands.AgentExit.stopped, "Stop ends the waiting click")
      ctx.expect(!presence.isPaused(tabID), "and its pause")
      presence.resume(page.key)

      // The session ending while its click waits: the click fails, nothing reaches the page, and the marker goes. Only
      // with sessions (Dew's own build, `CursorPage.short`).
      if !page.short.isEmpty {
        ctx.expectEqual(await dew(["click", "#top", "--tab", id], env).status, 0, "the agent clicks again")
        let clicked = try await clicks()
        try await personClicks()
        let orphan = Task { let r = await dew(["click", "#second", "--tab", id], env); return (status: r.status, stderr: r.stderr) }
        try await waits("the click")
        ctx.expectEqual(await dew(["session", "end", page.short], [:]).status, 0, "the session ends")
        let ended = await orphan.value
        ctx.expect(ended.status != 0 && ended.stderr.contains("ended"), "the waiting click fails, saying the session ended", "\(ended.status) \(ended.stderr)")
        try await Task.sleep(for: .milliseconds(500))
        ctx.expectEqual(try await clicks(), clicked, "nothing reached the page")
        ctx.expect(!presence.isPaused(tabID), "the pause went with the session")
        try await ctx.waitUntil("its marker and pointer go", timeout: AgentPresence.linger + 2) {
          presence.marks[tabID] == nil && E2EViewFrames.frame("agent.cursor.pointer.\(id)", in: w) == nil
        }
      }

      // Popped out into a mini-window, a click's pause stays the person's; the page closing while a click waits fails it.
      ctx.expectEqual(await dew(["click", "#top", "--tab", id], [:]).status, 0, "another caller clicks")
      try await personClicks()
      let (driver, _) = try await ctx.shell()
      ctx.onCleanup { page.app.effects.miniWindows.close(tabID: tabID) }
      await driver.e2eOpenMiniWindow(tabID: id)
      try await ctx.waitUntil("the page is in a mini-window", timeout: 5) { view.window != nil && view.window !== w }
      // The page's marker in the mini-window, and the main window's view of the page without it: each window keeps its own
      // marker end, so once the mini-window shows it neither window's overlay lays out again. (Keyed by page alone, the
      // two overlays wrote over each other's end and laid each other out without end, at times past AppKit's limit.)
      try await ctx.waitUntil("its marker in the mini-window", timeout: 5) {
        view.window.map { E2EViewFrames.frame("agent.marker.\(id)", in: $0) != nil } == true
      }
      let laidOut = AgentPageOverlay.e2eLayouts
      try await Task.sleep(for: .milliseconds(500))
      ctx.expectEqual(AgentPageOverlay.e2eLayouts - laidOut, 0, "neither window's overlay lays out again over 0.5 s")
      try await Task.sleep(for: .milliseconds(500))
      ctx.expect(presence.isPaused(tabID), "a mini-window doesn't end the person's pause")
      let closing = Task { let r = await dew(["click", "#second", "--tab", id], [:]); return (status: r.status, stderr: r.stderr) }
      try await waits("the click")
      page.app.closeTab(tabID, source: .commandLine, stackUndo: false, userInitiated: true, canUndo: true)
      let closed = await closing.value
      ctx.expect(closed.status != 0 && closed.stderr.contains("the page was closed"), "the waiting click fails: the page was closed",
                 "\(closed.status) \(closed.stderr)")
      ctx.expect(!presence.isPaused(tabID), "and the pause is gone")
    }

    s.test("agent cursor: what drawing the pointer costs a click", timeout: 150,
           requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let page = try await cursorPage(ctx, "E2E pointer cost")
      let commands = try ctx.unwrap(page.delegate.dewCommands, "the app's dew commands")
      let bot = AgentIdentity(name: "E2E Agent", key: "e2e-cursor-\(UUID().uuidString.prefix(6))", kind: .agent, session: Self.thisProcess())
      ctx.onCleanup { DewCommands.drawsAgentCursor = true }
      var on: [Double] = [], off: [Double] = []
      for round in 0..<26 {
        let draws = round % 2 == 0
        DewCommands.drawsAgentCursor = draws
        let started = Date()
        let result = await dewAs(bot, commands, ["click", round % 4 < 2 ? "#top" : "#second", "--tab", page.id], session: page.short)
        let ms = Date().timeIntervalSince(started) * 1000
        try ctx.require(result.status == 0, "click \(round)", result.stderr)
        if round >= 2 { if draws { on.append(ms) } else { off.append(ms) } }
      }
      ctx.metric("agent click with the pointer", samples: on)
      ctx.metric("agent click without it", samples: off)
      let median = { (xs: [Double]) in xs.sorted()[xs.count / 2] }
      ctx.metric("agent pointer cost (median difference)", median(on) - median(off))
    }
  }

  struct CursorPage {
    let window: NSWindow
    let app: AppState
    let delegate: AppDelegate
    let tab: BrowserTab
    let id: String
    /// The agent's session, in Dew's own build; empty without sessions, where the agent is its own process.
    let short: String
    let key: AgentCallerKey
    let view: NSView
    let dew: @MainActor ([String], [String: String]) async -> DewResult
    var env: [String: String] { short.isEmpty ? [:] : ["DEW_SESSION": short] }
  }

  /// An agent's page (agent/cursor.html, or `fixture`), the one in front of the person, so what it shows is in their
  /// window: its session's, in a build with sessions (Dew's own); else the agent's own, by its process.
  @MainActor func cursorPage(_ ctx: E2EContext, _ name: String, fixture: String = "/agent/cursor.html") async throws -> CursorPage {
    let (d, w) = try await ctx.shell()
    let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
    let app = try ctx.unwrap(delegate.appState, "app state")
    let dew = try await agentDew(ctx, delegate)
    let ws = await d.e2eCreateWorkspace(title: name)
    ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
    await d.e2eSelectWorkspace(id: ws)
    var short = ""
    var key: AgentCallerKey?
    if AppExtras.commandLine != nil {
      let started = await dew(["session", "start", name, "--agent", "E2E Agent", "--no-window"], [:])
      short = try ctx.unwrap((started.json as? [String: Any])?["short"] as? String, "the session")
      let sessionID = try ctx.unwrap(((started.json as? [String: Any])?["id"] as? String).flatMap(UUID.init(uuidString:)), "its id")
      key = .session(sessionID)
      ctx.onCleanup { [short] in
        AgentPresence.shared.resume(.session(sessionID))
        _ = await dew(["session", "end", short], [:])
      }
    }
    let opened = await dew(["open", try ctx.fixture(fixture).absoluteString, "--wait", "--timeout", "15"], [:])
    let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the page")
    let tab = try ctx.unwrap(app.library.tab(withID: UUID(uuidString: id)!), "its tab")
    if fixture == "/agent/cursor.html" {
      try await ctx.waitUntil("the frames loaded", timeout: 10) {
        await dew(["js", "!!document.querySelector('#same').contentDocument?.querySelector('#inner')", "--tab", id], [:]).json as? Bool == true
      }
    }
    let view = try ctx.unwrap(app.runtime.browser(for: tab)?.view, "the page's view")
    try ctx.require(view.window === w, "the page is in the person's window")
    // Without sessions, the agent is the one marked on the page it opened.
    let agent = try ctx.unwrap(key ?? AgentPresence.shared.marks[tab.id]?.key, "the agent's key")
    if key == nil { ctx.onCleanup { AgentPresence.shared.resume(agent) } }
    return CursorPage(window: w, app: app, delegate: delegate, tab: tab, id: id, short: short, key: agent, view: view, dew: dew)
  }

  /// Clicks `target` as the agent, then checks the box is the element's (`expected`, else the target's own box after the
  /// click), in the page view's points, and drawn there.
  @MainActor func clickAndCheck(_ ctx: E2EContext, _ page: CursorPage, _ target: String, what: String, expected: CGRect? = nil,
                                capture: String) async throws {
    let result = await page.dew(["click", target, "--tab", page.id], page.env)
    try ctx.require(result.status == 0, "the agent clicks \(what)", result.stderr)
    var css: CGRect
    if let expected { css = expected } else { css = try await elementRect(page.dew, page.env, page.id, target) }
    try expectBox(ctx, page, css, what)
    try await Task.sleep(for: .milliseconds(250))
    _ = ctx.capture(page.window, capture)
  }

  /// The box over the page is `css` (the element's box in CSS pixels), at the page's zoom: in the state and on screen.
  @MainActor func expectBox(_ ctx: E2EContext, _ page: CursorPage, _ css: CGRect, _ what: String) throws {
    let tabID = UUID(uuidString: page.id)!
    let target = try ctx.unwrap(AgentPresence.shared.cursors[tabID]?.target, "a box round \(what)")
    // Zoom from the page's own pixel ratio, apart from how the box was worked out.
    let zoom = Self.lastZoom[page.id] ?? 1
    let want = CGRect(x: css.minX * zoom, y: css.minY * zoom, width: css.width * zoom, height: css.height * zoom)
    let close = abs(target.minX - want.minX) < 1.5 && abs(target.minY - want.minY) < 1.5 && abs(target.width - want.width) < 1.5
      && abs(target.height - want.height) < 1.5
    ctx.expect(close, "the box is round \(what)", "box \(target) want \(want) (zoom \(zoom))")
    if let overlay = E2EViewFrames.frame("agent.cursor.\(page.id)", in: page.window) {
      let pageFrame = page.view.convert(page.view.bounds, to: nil)
      ctx.expect(abs(overlay.minX - pageFrame.minX) < 1 && abs(overlay.maxY - pageFrame.maxY) < 1 && abs(overlay.width - pageFrame.width) < 1,
                 "the pointer's layer lies on the page's view", "layer \(overlay) page \(pageFrame)")
    }
  }

  /// The zoom each page had when it last measured a box (`rect`).
  @MainActor static var lastZoom: [String: Double] = [:]

  @MainActor func elementRect(_ dew: @MainActor ([String], [String: String]) async -> DewResult, _ env: [String: String], _ id: String,
                              _ selector: String) async throws -> CGRect {
    try await rect(dew, env, id, "(r => [r.left, r.top, r.width, r.height])(document.querySelector(\(DewCommands.jsString(selector))).getBoundingClientRect())")
  }

  /// A box the page measures (`[left, top, width, height]`), and its zoom then (`lastZoom`).
  @MainActor func rect(_ dew: @MainActor ([String], [String: String]) async -> DewResult, _ env: [String: String], _ id: String,
                       _ script: String) async throws -> CGRect {
    let answer = await dew(["js", "[...\(script), devicePixelRatio]", "--tab", id], env).json as? [Double] ?? []
    guard answer.count == 5 else { throw E2EFailure(description: "the page didn't measure \(script): \(answer)") }
    let backing = NSApp.windows.first { $0.isVisible }?.backingScaleFactor ?? 2
    Self.lastZoom[id] = answer[4] / backing
    return CGRect(x: answer[0], y: answer[1], width: answer[2], height: answer[3])
  }

  /// A value from the page, read straight through DevTools (not `dew js`, which waits while the person has the page).
  @MainActor func pageValue(_ page: CursorPage, _ expression: String) async throws -> Any? {
    guard let browser = page.app.runtime.browser(for: page.tab) else { throw E2EFailure(description: "the page has no browser") }
    let answer = try await browser.devToolsMethod("Runtime.evaluate", params: ["expression": expression, "returnByValue": true])
    let json = try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any]
    return (json?["result"] as? [String: Any])?["value"]
  }

  static func loadImage(_ path: String) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
  }

  static func pixel(_ image: CGImage, at point: CGPoint) -> [UInt8]? {
    WindowServerCapture.pixel(image, atTopLeftPoint: point, scale: 1).map { [UInt8($0.r), UInt8($0.g), UInt8($0.b)] }
  }
}

extension AgentTakeoverWatch {
  /// What the watch sees at a window point, for a failure message.
  @MainActor func explain(_ point: NSPoint, in window: NSWindow) -> String {
    let presence = AgentPresence.shared
    let content = window.contentView
    let hit = content?.hitTest(content?.superview?.convert(point, from: nil) ?? point)
    let chain = sequence(first: hit, next: { $0?.superview }).prefix(10).compactMap { $0.map { String(describing: type(of: $0)) } }
    let pages = presence.watchedPageViews.map { "\($0.0.uuidString.prefix(4)) same window \($0.1.window === window) hidden "
      + "\($0.1.isHiddenOrHasHiddenAncestor) at \($0.1.convert($0.1.bounds, to: nil)) hit inside \(hit?.isDescendant(of: $0.1) == true)" }
    let top = NSApp.window(withWindowNumber: NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0))
    return "watching \(timer != nil) pages \(pages) hit \(chain) pointer \(NSEvent.mouseLocation) under it \(String(describing: pageUnderPointer())) "
      + "top window there \(top.map { "\(type(of: $0)) ignores \($0.ignoresMouseEvents)" } ?? "not Dew's") paused \(presence.pauses.count) "
      + "active \(NSApp.isActive)"
  }
}

extension UISuites {
  /// Tests where several `dew` commands must be one agent's need a session: without one (a build without sessions) a
  /// caller is its process, and each `dew` the test starts from Dew is a process of its own, so a new agent. An agent's
  /// own commands share its process (`DewCaller.run`); Dew's own build runs these.
  func requireOneAgentAcrossCommands(_ ctx: E2EContext) throws {
    if AppExtras.commandLine == nil { try ctx.skip("needs one agent across several dew commands: a session, which this build doesn't have") }
  }

  /// What a `dew` run in a task brings back (its JSON isn't Sendable): the status, stderr and `ask-human`'s answer.
  nonisolated static func sendable(_ result: DewResult) -> (status: Int32, stderr: String, answer: String?) {
    (result.status, result.stderr, (result.json as? [String: Any])?["answer"] as? String)
  }

  /// A view's frame (`e2eFrame`) once it shows.
  @MainActor func waitForFrame(_ ctx: E2EContext, _ description: String, _ id: String, in window: NSWindow) async throws -> NSRect {
    var found: NSRect?
    try await ctx.waitUntil(description, timeout: 10) {
      found = E2EViewFrames.frame(id, in: window)
      return found != nil
    }
    return try ctx.unwrap(found, description)
  }

  /// Whether `layer` has an active finite Core Animation (skipping infinite spinners and `isRemovedOnCompletion == false`
  /// finished layers).
  @MainActor private static func hasFiniteAnimation(_ layer: CALayer) -> Bool {
    guard let keys = layer.animationKeys() else { return false }
    for key in keys {
      if let anim = layer.animation(forKey: key),
         anim.isRemovedOnCompletion, anim.duration > 0, anim.repeatCount < 1000, anim.repeatDuration < 1000 {
        return true
      }
    }
    return false
  }

  /// Whether `view`, any ancestor up to its window, or any visible descendant has an active finite Core Animation.
  @MainActor static func hasActiveViewAnimation(_ view: NSView) -> Bool {
    var current: NSView? = view
    while let v = current {
      if let layer = v.layer, hasFiniteAnimation(layer) { return true }
      current = v.superview
    }
    func descendantAnimating(_ parent: NSView) -> Bool {
      for sub in parent.subviews where !sub.isHidden {
        if let layer = sub.layer, hasFiniteAnimation(layer) { return true }
        if descendantAnimating(sub) { return true }
      }
      return false
    }
    return descendantAnimating(view)
  }

  /// A view's frame once it has stopped moving (banners slide in, popovers fade in): two consecutive samples 50 ms
  /// apart with the same view and frame, its window opaque, no pending primary/side tab-switch debounce, and no active
  /// finite layer animations on the view, its ancestors, or its visible descendants.
  @MainActor func settledFrame(_ ctx: E2EContext, _ description: String, _ id: String, in window: NSWindow) async throws -> NSRect {
    @MainActor func panesSettled() -> Bool {
      guard let app = (window.windowController as? MainWindowController)?.app,
            !app.isClosed, !app.deferMainPaneUntilExternalLink, app.presentationHold == nil else { return true }
      return app.displayedPrimaryTab === app.mainPaneTab
        && (!app.splitScreenShowsSideTab || app.displayedSecondaryTab === app.currentWorkspace?.secondaryTab)
    }
    var last = try await waitForFrame(ctx, description, id, in: window)
    var lastView = E2EViewFrames.tagged(id, in: window).map { ObjectIdentifier($0.view) }
    var settled = panesSettled()
    await ctx.sleep(0.05)
    try await ctx.waitUntil("\(description) settled", timeout: 5, poll: 0.05) {
      guard panesSettled(), let hit = E2EViewFrames.tagged(id, in: window) else {
        settled = false
        lastView = nil
        return false
      }
      let viewID = ObjectIdentifier(hit.view)
      let ok = settled && viewID == lastView && hit.frame == last
        && window.alphaValue >= 0.99 && !Self.hasActiveViewAnimation(hit.view)
      last = hit.frame
      lastView = viewID
      settled = true
      return ok
    }
    return last
  }
}
