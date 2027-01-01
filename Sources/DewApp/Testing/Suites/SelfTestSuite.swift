#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private final class Fake {
  var frontmost = true, active = true, finder = true
  var finderCalls = 0, deactivations = 0, logs: [String] = []
  var pending: [(TimeInterval, @MainActor () -> Void)] = []
  @MainActor func runPending() { let now = pending; pending = []; for (_, work) in now { work() } }
}

/// Proves the harness itself on plain AppKit views (runs with the mock engine or the real one):
/// posted events reach local monitors, tracking loops and responders; capture/pixels, timing, frame pacing,
/// environment guards, process metrics, fixture server, invariant checker and the timeout helper all work.
final class SelfTestSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("selftest") { s in
      s.summary = "Harness self-test on native AppKit views (no web engine needed)."
      Self.addScreenshotsAppearActiveTest(s)

      s.test("input: local NSEvent monitors see posted events (postEvent) — sendEvent bypasses them") { ctx in
        let w = try await ctx.testWindow("monitor")
        var seen: [NSEvent.EventType] = []
        var mouseNumbers: [Int] = []
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .leftMouseDragged]) { e in
          if e.window === w {
            seen.append(e.type)
            if e.type != .keyDown { mouseNumbers.append(e.eventNumber) }
          }
          return e
        }
        ctx.onCleanup { if let monitor { NSEvent.removeMonitor(monitor) } }
        try await ctx.step("posted key + click + drag") {
          await E2EInput.press("q", in: w, via: .post)
          await E2EInput.click(at: NSPoint(x: 100, y: 100), in: w, via: .post)
          await E2EInput.drag(from: NSPoint(x: 100, y: 100), to: NSPoint(x: 160, y: 120), in: w, duration: 0.1, via: .post)
          await E2EInput.settle(0.1)
        }
        ctx.expect(seen.contains(.keyDown), "monitor saw posted keyDown", "\(seen)")
        ctx.expect(seen.contains(.leftMouseDown), "monitor saw posted leftMouseDown", "\(seen)")
        ctx.expect(seen.filter { $0 == .leftMouseDragged }.count >= 5, "monitor saw posted drag events", "\(seen.count)")
        ctx.expect(Set(mouseNumbers).count == mouseNumbers.count && mouseNumbers == mouseNumbers.sorted(),
                   "synthetic mouse events carry unique increasing eventNumbers (like hardware)", "\(mouseNumbers.prefix(5))")
        let before = seen.count
        await E2EInput.press("w", in: w, via: .send)
        await E2EInput.settle(0.1)
        ctx.metric("monitor.events_seen_via_sendEvent", Double(seen.count - before), unit: "count")
        ctx.log("sendEvent delivery was \(seen.count == before ? "NOT " : "")seen by the local monitor (expected: not seen)")
      }

      s.test("input: click an NSButton") { ctx in
        let w = try await ctx.testWindow("button")
        let target = E2ESelfTestTarget()
        let b = NSButton(title: "Press me", target: target, action: #selector(E2ESelfTestTarget.fire(_:)))
        b.frame = NSRect(x: 40, y: 40, width: 160, height: 40)
        w.contentView?.addSubview(b)
        await E2EInput.click(at: b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil), in: w)
        try await ctx.waitUntil("button action fired", timeout: 2) { target.count == 1 }
      }

      s.test("input: typing into an NSTextField (incl. shifted characters)") { ctx in
        let w = try await ctx.testWindow("typing")
        let f = NSTextField(frame: NSRect(x: 40, y: 200, width: 400, height: 28))
        w.contentView?.addSubview(f)
        w.makeFirstResponder(f)
        let text = "Hello, E2E 123! (dew_os) ?"
        await E2EInput.type(text, in: w)
        try await ctx.waitUntil("text field value", timeout: 3) { f.stringValue == text }
        await E2EInput.press(.delete, in: w)
        try await ctx.waitUntil("backspace removed one character", timeout: 2) { f.stringValue == String(text.dropLast()) }
      }

      s.test("background: a key nothing takes doesn't beep") { ctx in
        guard E2EBackground.enabled else { try ctx.skip("background mode only") }
        let w = try await ctx.testWindow("no responder")
        w.makeFirstResponder(nil)
        let before = E2EBackground.silencedBeeps
        await E2EInput.press("q", in: w)
        try await ctx.waitUntil("the beep for the unhandled key is kept quiet", timeout: 2) { E2EBackground.silencedBeeps > before }
      }

      s.test("background: the clipboard and find pasteboard are this app's own") { ctx in
        guard E2EBackground.enabled else { try ctx.skip("background mode only") }
        let system = try ctx.unwrap(E2EBackground.systemClipboard, "the Mac's clipboard")
        let changes = system.changeCount
        ctx.expect(NSPasteboard.general.name != .general, "NSPasteboard.general isn't the Mac's clipboard")
        ctx.expect(NSPasteboard(name: .general) === NSPasteboard.general, "asking for it by name gives the same one")
        ctx.expect(NSPasteboard(name: .find).name != .find, "the find pasteboard isn't the Mac's")
        let text = "e2e-\(UUID().uuidString)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        ctx.expectEqual(NSPasteboard.general.string(forType: .string), text, "copied here, read back here")
        ctx.expectEqual(system.changeCount, changes, "the Mac's clipboard wasn't written to")
      }

      s.test("input: modifier shortcuts carry flags + flagsChanged") { ctx in
        let w = try await ctx.testWindow("modifiers")
        var keys: [(String, NSEvent.ModifierFlags)] = []
        var flagChanges = 0
        let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { e in
          guard e.window === w else { return e }
          if e.type == .flagsChanged { flagChanges += 1 } else { keys.append((e.charactersIgnoringModifiers ?? "", e.modifierFlags.intersection(.deviceIndependentFlagsMask))) }
          return nil  // swallow (no beeps)
        }
        ctx.onCleanup { if let monitor { NSEvent.removeMonitor(monitor) } }
        await E2EInput.press("k", modifiers: .command, in: w)
        await E2EInput.press("j", modifiers: [.shift, .option], in: w)
        await E2EInput.press(.escape, in: w)
        await E2EInput.press(.downArrow, in: w)
        await E2EInput.settle(0.1)
        ctx.expectEqual(keys.count, 4, "4 keyDowns seen")
        if keys.count == 4 {
          ctx.expect(keys[0].0 == "k" && keys[0].1.contains(.command), "⌘K", "\(keys[0])")
          ctx.expect(keys[1].0.lowercased() == "j" && keys[1].1.contains(.shift) && keys[1].1.contains(.option), "⇧⌥J", "\(keys[1])")
          ctx.expect(keys[2].0 == "\u{1b}", "Esc")
          ctx.expect(keys[3].1.contains(.function), "↓ has .function flag")
        }
        ctx.expect(flagChanges >= 6, "flagsChanged press/release for each modifier", "\(flagChanges)")
      }

      s.test("input: drag through an AppKit tracking loop at 120 Hz with real timing", requires: [.foreground]) { ctx in
        let w = try await ctx.testWindow("drag")
        let v = E2ETrackingView(frame: NSRect(x: 20, y: 20, width: 600, height: 400))
        w.contentView?.addSubview(v)
        let from = v.convert(NSPoint(x: 50, y: 50), to: nil), to = v.convert(NSPoint(x: 550, y: 350), to: nil)
        let (posted, ms) = await ctx.measure("drag.duration") {
          await E2EInput.drag(from: from, to: to, in: w, duration: 0.5, hz: 120)
        }
        try await ctx.waitUntil("tracking loop finished", timeout: 2) { v.finished }
        ctx.expect(v.points.count >= Int(Double(posted) * 0.9), "tracking loop received ≥90% of \(posted) drag events", "\(v.points.count)")
        if let last = v.points.last { ctx.expect(hypot(last.x - 550, last.y - 350) < 2, "last drag point at target", "\(last)") }
        ctx.expect(ms > 500 && ms < 1500, "drag took real time (~0.5 s + holds)", "\(ms) ms")
        let gaps = zip(v.times.dropFirst(), v.times).map { ($0 - $1) * 1000 }
        if !gaps.isEmpty { ctx.metric("drag.event_interval", samples: gaps, keepSamples: false) }
      }

      s.test("input: middle click + scroll wheel via Quartz-backed events") { ctx in
        let w = try await ctx.testWindow("scroll")
        let v = E2ETrackingView(frame: NSRect(x: 20, y: 300, width: 200, height: 100))
        w.contentView?.addSubview(v)
        await E2EInput.click(at: v.convert(NSPoint(x: 100, y: 50), to: nil), in: w, button: .middle)
        try await ctx.waitUntil("otherMouseDown with button 2", timeout: 2) { v.otherButtons.contains(2) }
        let scroll = NSScrollView(frame: NSRect(x: 300, y: 20, width: 300, height: 260))
        let doc = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 4000))
        scroll.documentView = doc
        scroll.hasVerticalScroller = true
        w.contentView?.addSubview(scroll)
        doc.scroll(NSPoint(x: 0, y: 2000))  // middle of the document
        let before = scroll.contentView.bounds.origin.y
        await E2EInput.smoothScroll(dy: -400, at: scroll.convert(NSPoint(x: 150, y: 130), to: nil), in: w, duration: 0.4)
        await E2EInput.settle(0.3)
        let after = scroll.contentView.bounds.origin.y
        ctx.expect(abs(after - before) > 100, "scroll view moved", "before \(before) after \(after)")
      }

      s.test("cleanup: a popover a test leaves open is closed after it (as Esc would, else ordered out), naming the test") { ctx in
        let w = try await ctx.testWindow("popover left open")
        let anchor = NSView(frame: NSRect(x: 40, y: 200, width: 120, height: 30))
        w.contentView?.addSubview(anchor)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-popovers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        ctx.onCleanup { try? FileManager.default.removeItem(at: dir) }
        // Esc closes a transient one; an application-defined one ignores Esc, so it (and its shadow) is ordered out.
        for (name, behavior, outcome) in [("transient", NSPopover.Behavior.transient, "; closed"), ("application-defined", .applicationDefined, " ordered out")] {
          let before = E2ELeftoverWindows.transients()
          let popover = DewPopover()
          popover.behavior = behavior
          popover.animates = false
          let content = NSViewController()
          content.view = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 80))
          popover.contentViewController = content
          popover.show(relativeTo: anchor.bounds, of: anchor, side: .bottom)
          ctx.onCleanup { popover.closeNow() }
          try await ctx.waitUntil("the \(name) popover shows", timeout: 3) { popover.window?.isVisible == true }
          let test = "selftest/left a \(name) popover"
          let lines = await E2ELeftoverWindows.closeTransients(after: test, before: before, outputDirectory: dir)
          let named = lines.count == 1 && lines[0].contains("after \(test): ") && lines[0].contains("DewPopoverWindow")
          ctx.expect(named && lines[0].hasSuffix(outcome),
                     "\(name): one line naming the test and the popover, ending \"\(outcome)\"", "\(lines)")
          ctx.expect(E2ELeftoverWindows.transients().subtracting(before).isEmpty, "\(name): none of its windows still up")
          let again = await E2ELeftoverWindows.closeTransients(after: test, before: before, outputDirectory: dir)
          ctx.expectEqual(again, [], "\(name): nothing left, nothing more logged")
        }
        let file = (try? String(contentsOf: dir.appendingPathComponent("left-windows.txt"), encoding: .utf8)) ?? ""
        ctx.expectEqual(file.split(separator: "\n").count, 2, "both written to left-windows.txt")
      }

      // Background mode's own pointer (`E2EVirtualPointer`) against AppKit's tracking-area contract (NSTrackingArea.h):
      // without `.enabledDuringMouseDrag` an area isn't entered while a button is held, but on the mouse-up; an exit
      // always follows an entered, dragging or not.
      s.test("pointer (background mode): a drag across hovered views — the exit during the drag, the entered on the mouse-up") { ctx in
        guard E2EBackground.enabled else { try ctx.skip("checks background mode's own pointer (E2EVirtualPointer)") }
        let w = try await ctx.testWindow("hover drag")
        let a = E2EHoverProbeView(frame: NSRect(x: 40, y: 200, width: 200, height: 100))
        let c = E2EHoverProbeView(frame: NSRect(x: 400, y: 200, width: 200, height: 100))
        w.contentView?.addSubview(a)
        w.contentView?.addSubview(c)
        try await ctx.waitUntil("the window is on the test desktop", timeout: 3) { w.alphaValue > 0 }
        let pa = a.convert(NSPoint(x: a.bounds.midX, y: a.bounds.midY), to: nil)
        let pc = c.convert(NSPoint(x: c.bounds.midX, y: c.bounds.midY), to: nil)
        await E2EInput.hover(to: pa, in: w)
        ctx.expectEqual(a.events, ["entered"], "A entered")
        let g = await E2EDragGesture.begin(at: pa, in: w)
        await g.move(to: pc, duration: 0.15)
        ctx.expectEqual(a.events, ["entered", "exited"], "A's exit comes while dragging")
        ctx.expectEqual(c.events, [], "C isn't entered while the button is held")
        await g.release()
        ctx.expectEqual(c.events, ["entered"], "C is entered on the mouse-up")
        ctx.expectEqual(a.events, ["entered", "exited"], "nothing more for A")
      }

      // Rows rebuild their areas under the pointer. A removed area gets nothing more (AppKit sends no exit to it). A
      // replacement with the same owner and options carries the hover on, so a row doesn't light again or flicker
      // (`E2EVirtualPointer.successor`); one with another owner is a new area, entered on the next move. (The pointer
      // holds the areas it entered, so a new area can't get the address of one it still tracks and be taken for it:
      // this Mac's allocator never gave a freed area's address back in 50,000 tries, so that case can't be forced
      // here.)
      s.test("pointer (background mode): an area rebuilt under a still pointer carries the hover on in the AppKit app, one with another owner is entered, the old one gets nothing") { ctx in
        guard E2EBackground.enabled else { try ctx.skip("checks background mode's own pointer (E2EVirtualPointer)") }
        let w = try await ctx.testWindow("rebuilt area")
        let v = E2EHoverProbeView(frame: NSRect(x: 40, y: 200, width: 300, height: 200))
        w.contentView?.addSubview(v)
        try await ctx.waitUntil("the window is on the test desktop", timeout: 3) { w.alphaValue > 0 }
        let p = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
        await E2EInput.hover(to: p, in: w)
        for i in 1...5 {
          v.rebuildArea()
          await E2EInput.move(to: NSPoint(x: p.x + CGFloat(i), y: p.y), in: w)
        }
        ctx.expectEqual(v.events, ["entered"], "the same area again carries the hover on: entered once, no exit to a removed one")
        // A tracking area doesn't keep its owner: the test's cleanup holds it until the end.
        let other = E2EHoverProbeOwner(name: "other", into: v)
        ctx.onCleanup { withExtendedLifetime(other) {} }
        v.rebuildArea(owner: other)
        await E2EInput.move(to: NSPoint(x: p.x + 6, y: p.y), in: w)
        ctx.expectEqual(v.events.last, "entered other", "a replacement with another owner is entered on the next move")
        await E2EInput.move(to: NSPoint(x: 700, y: p.y), in: w)
        ctx.expectEqual(v.events.last, "exited other", "leaving the view, the last area is exited")
      }

      // An area made `.inVisibleRect` follows what of its view shows. A view that doesn't clip to its bounds (the default)
      // under ancestors that don't either has the whole window as its `visibleRect`; its area still covers only the view.
      s.test("pointer (background mode): a visible-rect area is entered over its view only, not elsewhere in the window") { ctx in
        guard E2EBackground.enabled else { try ctx.skip("checks background mode's own pointer (E2EVirtualPointer)") }
        let w = try await ctx.testWindow("visible-rect area")
        let v = E2EHoverProbeView(frame: NSRect(x: 40, y: 500, width: 300, height: 48), inVisibleRect: true)
        v.clipsToBounds = false
        w.contentView?.addSubview(v)
        try await ctx.waitUntil("the window is on the test desktop", timeout: 3) { w.alphaValue > 0 }
        let inside = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
        await E2EInput.hover(to: NSPoint(x: inside.x, y: 200), in: w)
        await E2EInput.move(to: NSPoint(x: 700, y: 300), in: w)
        ctx.expectEqual(v.events, [], "nothing while the pointer is elsewhere in the window (visibleRect \(v.visibleRect), bounds \(v.bounds))")
        await E2EInput.move(to: inside, in: w)
        ctx.expectEqual(v.events, ["entered"], "entered over the view")
        await E2EInput.move(to: NSPoint(x: inside.x, y: 200), in: w)
        ctx.expectEqual(v.events, ["entered", "exited"], "exited as the pointer leaves it")
      }

      s.test("capture: own window pixels without Screen Recording", requires: [.captures]) { ctx in
        let w = try await ctx.testWindow("capture")
        let colors: [(NSColor, String)] = [(.systemRed, "red"), (NSColor(srgbRed: 0, green: 0.8, blue: 0, alpha: 1), "green"), (NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), "blue")]
        var views: [NSView] = []
        for (i, (c, _)) in colors.enumerated() {
          let v = NSView(frame: NSRect(x: 40 + i * 180, y: 40, width: 160, height: 160))
          v.wantsLayer = true
          v.layer?.backgroundColor = c.usingColorSpace(.sRGB)!.cgColor
          w.contentView?.addSubview(v)
          views.append(v)
        }
        await E2EInput.settle(0.3)
        ctx.expect(E2ECapture.isAvailable, "CGWindowListCreateImage resolved via dlsym")
        let img = try ctx.unwrap(ctx.capture(w, "capture-selftest"), "window image captured")
        ctx.metric("capture.width_px", Double(img.width), unit: "px")
        for (v, (c, name)) in zip(views, colors) {
          let p = E2ECapture.pixel(in: v, at: NSPoint(x: 80, y: 80), image: img)
          let sc = c.usingColorSpace(.sRGB)!
          let expected = E2ECapture.Pixel(r: Int(sc.redComponent * 255), g: Int(sc.greenComponent * 255), b: Int(sc.blueComponent * 255))
          ctx.expect(p.map { $0.close(to: expected, tolerance: 40) } ?? false, "\(name) square pixel", "got \(p?.description ?? "nil") want \(expected)")
        }
        // The screen sampler, on its own connection (`E2EWindowConnection`) and on the app's main connection (its fallback):
        // the same pixels as the capture above, in its kept image, its mean color and its thumbnail.
        let whole = NSRect(origin: .zero, size: w.frame.size)
        for method in [E2EScreenSampler.Method.connection, .app] {
          let sampler = try ctx.unwrap(E2EScreenSampler(window: w, rect: whole, keepsImages: true, grid: 4, thumbnails: true, method: method),
                                       "screen sampler (\(method))")
          ctx.log("screen sampler asked for \(method): captures \(sampler.method)")
          ctx.expect(sampler.method == method, method == .connection ? "the screen sampler captures on its own connection"
                     : "the screen sampler captures on the app's main connection when asked", "\(sampler.method)")
          _ = await ctx.poll(timeout: 3) { sampler.snapshot.count >= 3 }
          let samples = sampler.stop()
          // The first sample with an image (the first capture keeps one).
          let first = try ctx.unwrap(samples.first { $0.image != nil }, "the sampler kept a capture (\(method))")
          let kept = first.image!
          // One pixel a point (nominal resolution), cut to the sampled region: the whole window here.
          ctx.expect(abs(kept.width - Int(whole.width)) <= 1 && abs(kept.height - Int(whole.height)) <= 1,
                     "\(method): the kept image is the region's size in points",
                     "\(kept.width)×\(kept.height) against \(Int(whole.width))×\(Int(whole.height)) pt")
          ctx.expect(samples.allSatisfy { $0.cells.count == 4 * 4 * 3 && $0.thumb != nil }, "\(method): every sample has its cells and thumbnail")
          for (v, (_, name)) in zip(views, colors) {
            let inApp = E2ECapture.pixel(in: v, at: NSPoint(x: 80, y: 80), image: img)
            let sampled = E2ECapture.pixel(in: v, at: NSPoint(x: 80, y: 80), image: kept)
            ctx.expect(inApp != nil && sampled.map { $0.close(to: inApp!, tolerance: 2) } == true,
                       "\(method), \(name) square: the sampler's pixel is the in-app capture's",
                       "sampler \(sampled?.description ?? "nil"), in app \(inApp?.description ?? "nil")")
          }
          let mean = try ctx.unwrap(E2EScreenSampler.mean(of: kept, part: whole, of: whole, at: 0), "mean of the kept image")
          ctx.expect(mean.distance(to: first) < 0.5, "\(method): the sample's mean color is its kept image's", "\(mean) vs \(first)")
          // A part of the window: the green square alone, cut from the window's image where it is.
          let square = views[1].convert(views[1].bounds.insetBy(dx: 20, dy: 20), to: nil)
          let part = try ctx.unwrap(E2EScreenSampler(window: w, rect: square, keepsImages: true, method: method), "a sampler of the green square")
          _ = await ctx.poll(timeout: 3) { part.snapshot.count >= 2 }
          let partSamples = part.stop()
          let green = try ctx.unwrap(E2ECapture.pixel(in: views[1], at: NSPoint(x: 80, y: 80), image: img), "the green square's pixel")
          let partMean = partSamples.last
          ctx.expect(partMean.map { abs($0.r - Double(green.r)) <= 3 && abs($0.g - Double(green.g)) <= 3 && abs($0.b - Double(green.b)) <= 3 } == true,
                     "\(method): a sampler of the green square sees only green", "\(partMean?.description ?? "no sample") against \(green)")
          ctx.expect(partSamples.first { $0.image != nil }.map { abs($0.image!.width - Int(square.width)) <= 1 } == true,
                     "\(method): its kept image is the square's width", "\(partSamples.first { $0.image != nil }?.image?.width ?? 0) against \(Int(square.width)) pt")
        }
      }

      // A 2x pixel run's window goes on a Retina screen the run makes (`PixelScreen.moveToTwoX`). Background mode keeps
      // every window on its test desktop, on the 1x main display, and moved it back there about a second later: the suites
      // captured at 1x then and passed, the pictures filed as 2x. Now a background run's 2x tests end ENV and keep no
      // picture. Here a 2x test of its own (a context of its own, so this one isn't ENV) moves a window and captures it.
      s.test("background: a 2x test ends ENV, its picture not kept (background windows stay at 1x)", requires: [.captures]) { ctx in
        guard E2EBackground.enabled, E2EBackground.spaceID != nil else {
          try ctx.skip("only a background run with a test desktop keeps windows at 1x")
        }
        guard PixelScreen.wantsTwoX else { try ctx.skip("a 2x run's check (DEW_E2E_PIXEL_2X=1)") }
        guard PixelScreen.hostDisplay == nil else { try ctx.skip("this host has a 2x screen of its own (the next test)") }
        let w = try await ctx.testWindow("retina", size: NSSize(width: 400, height: 300), foreground: false)
        let inner = E2EContext(runner: ctx.runner, suiteContext: ctx.suiteContext, test: "\(ctx.test) (its 2x test)")
        var moveBlocked: String?
        do { try await PixelScreen.moveToTwoX(w, inner) } catch let e as E2EEnvBlocked { moveBlocked = e.description }
        await ctx.sleep(2)   // a window put on another screen went back about a second in
        let name = "pixel/selftest/two-x"
        inner.capture(w, name)   // as a suite that places its own window and captures it
        ctx.log("its 2x test: move \(moveBlocked ?? "held"), then \(inner.environmentBlock ?? "not blocked"); window "
                + PixelScreen.describe(w))
        let reason = "the 2x screen can't hold in a background run"
        ctx.expect(moveBlocked?.contains(reason) == true, "the move to 2x ends the 2x test ENV", moveBlocked ?? "no ENV")
        ctx.expect(inner.environmentBlock?.contains(reason) == true, "a capture ends the 2x test ENV",
                   inner.environmentBlock ?? "no ENV")
        let picture = inner.artifactDirectory.appendingPathComponent(E2EContext.slug(name) + ".png")
        ctx.expect(!FileManager.default.fileExists(atPath: picture.path), "its picture, taken at 1x, isn't kept",
                   picture.lastPathComponent)
      }

      // On a test Mac with a 2x screen of its own (`--e2e-pixel-display`, `--e2e-pixel-space`), a background 2x run's window
      // goes to that screen's hidden desktop (`PixelScreen.hostScreen`, `E2EBackground.useDesktop`): at 2x, on no screen
      // shown (so no pointer reaches it), and both captures read its content at 2x.
      s.test("background: on the host's 2x screen a window stays at 2x on its hidden desktop, captured whole",
             requires: [.captures]) { ctx in
        guard E2EBackground.enabled, E2EBackground.spaceID != nil else {
          try ctx.skip("only a background run with a test desktop keeps windows on a desktop no screen shows")
        }
        guard PixelScreen.wantsTwoX else { try ctx.skip("a 2x run's check (DEW_E2E_PIXEL_2X=1)") }
        guard let space = PixelScreen.hostDisplay?.space else {
          try ctx.skip("no 2x screen of the host's given (--e2e-pixel-display, --e2e-pixel-space)")
        }
        let w = try await ctx.testWindow("host 2x", size: NSSize(width: 400, height: 300), foreground: false)
        let fill = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        fill.wantsLayer = true
        fill.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).cgColor
        w.contentView?.addSubview(fill)
        try await PixelScreen.moveToTwoX(w, ctx)
        @MainActor func shown() -> Bool {
          let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
          return list.contains { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue == w.windowNumber }
        }
        try await ctx.waitUntil("the window on the host screen's hidden desktop", timeout: 5) {
          E2EBackground.desktops(of: w) == [space] && w.backingScaleFactor == 2
        }
        await ctx.sleep(2)
        ctx.log("two seconds later: \(PixelScreen.describe(w)), frame \(NSStringFromRect(w.frame)), desktops "
                + "\(E2EBackground.desktops(of: w)), shown \(shown()), on the active desktop \(w.isOnActiveSpace)")
        ctx.expect(w.backingScaleFactor == 2, "at 2x two seconds later", PixelScreen.describe(w))
        ctx.expect(E2EBackground.desktops(of: w) == [space], "on the host screen's hidden desktop only",
                   "\(E2EBackground.desktops(of: w)), its hidden desktop \(space)")
        ctx.expect(!shown() && !w.isOnActiveSpace, "on no screen the window server shows (no pointer reaches it)")
        let red = E2ECapture.Pixel(r: 255, g: 0, b: 0)
        let server = try ctx.unwrap(PixelScreen.image(w, "selftest host 2x"), "window-server capture")
        let serverPixel = E2ECapture.pixel(in: fill, at: NSPoint(x: 200, y: 150), image: server)
        ctx.expect(server.width == Int(w.frame.width * 2) && serverPixel?.close(to: red) == true,
                   "the window-server capture is 2x and shows its content",
                   "\(server.width) px for \(Int(w.frame.width)) pt, middle \(serverPixel?.description ?? "nil")")
        let drawn = try ctx.unwrap(InAppWindowCapture.image(of: w, rect: nil), "in-app capture")
        let drawnPixel = E2ECapture.pixel(in: fill, at: NSPoint(x: 200, y: 150), image: drawn)
        ctx.expect(drawn.width == Int(w.frame.width * 2) && drawnPixel?.close(to: red) == true,
                   "the in-app capture is 2x and shows its content",
                   "\(drawn.width) px for \(Int(w.frame.width)) pt, middle \(drawnPixel?.description ?? "nil")")
      }

      s.test("timing: frame timer, signposts, monotonic measure") { ctx in
        let w = try await ctx.testWindow("timing")
        let timer = E2EFrameTimer()
        timer.start(on: w.contentView!)
        await ctx.sleep(1.0)
        timer.stop()
        let sum = timer.summary()
        ctx.expect(sum.frames >= 30, "display link delivered frames for 1 s", "\(sum.frames)")
        timer.record(into: ctx, prefix: "idle")
        let (_, ms) = await ctx.measure("sleep50") { await ctx.sleep(0.05) }
        ctx.expect(ms >= 45 && ms < 200, "measure(sleep 50 ms) plausible", "\(ms)")
      }

      s.test("env: foreground guard, window census, process metrics, crash scan") { ctx in
        let w = try await ctx.testWindow("env")
        do { try await ctx.env.ensureForeground(w); ctx.expect(true, "foreground acquired") }
        catch let e as E2EEnvBlocked { ctx.log("ENV-BLOCKED (reported, not failed): \(e.description)") }
        let census = ctx.env.windowCensus()
        ctx.metric("windows.total", Double(census.total), unit: "count")
        ctx.metric("windows.engine_owned", Double(census.engineOwned), unit: "count")
        let snap = E2EProcess.snapshot()
        ctx.expect(snap.processes.first?.residentBytes ?? 0 > 10_000_000, "own RSS > 10 MB", "\(snap.processes.first?.residentBytes ?? 0)")
        ctx.metric("process.rss_mb", Double(snap.residentBytes) / 1_048_576, unit: "MB")
        ctx.metric("process.footprint_mb", Double(snap.footprintBytes) / 1_048_576, unit: "MB")
        ctx.metric("process.helpers", Double(snap.helperCount), unit: "count")
        ctx.expect(snap.cpuNs > 0, "CPU time readable")
        ctx.expect(E2EProcess.startTime() != nil, "process start time via sysctl")
        let launch = ctx.runner.timeline.relative()
        ctx.expect(launch["hooksInstalled"] != nil && launch["didFinishLaunching"] != nil, "launch timeline recorded", "\(launch)")
        for (k, v) in launch { ctx.metric("launch.\(k)", v) }
        let reports = E2EEnvironment.crashReports(since: Date().addingTimeInterval(-86400 * 7))
        ctx.metric("crash_reports.last_7_days", Double(reports.count), unit: "count")
      }

      s.test("fixtures: server health, hit counters, reports", requires: [.fixtures]) { ctx in
        let f = try ctx.unwrap(ctx.fixtures, "fixtures client")
        ctx.expect(await f.healthy(), "server /__health")
        ctx.expect(f.altOrigin != nil && f.refusedOrigin != nil, "config loaded (alt + refused origins)")
        await f.resetHits()
        _ = try? await URLSession.shared.data(from: f.url("/tab", ["n": "1"]))
        _ = try? await URLSession.shared.data(from: f.url("/tab", ["n": "2"]))
        ctx.expectEqual(await f.hits("/tab"), 2, "hit counter")
        var req = URLRequest(url: f.url("/__report", ["key": "selftest.k"]))
        req.httpMethod = "POST"; req.httpBody = Data("{\"v\":42}".utf8)
        _ = try? await URLSession.shared.data(for: req)
        ctx.expectEqual(await f.report("selftest.k")["v"].int, 42, "report roundtrip")
      }

      s.test("invariants: tab-tree checker detects each rule") { ctx in
        func t(_ id: String, _ parent: String? = nil, _ area: E2ETabSnapshot.Area = .main) -> E2ETabSnapshot {
          E2ETabSnapshot(id: id, title: id, url: nil, parentID: parent, area: area)
        }
        let good = E2EWorkspaceSnapshot(id: "w", title: "W", tabs: [t("a"), t("b", "a"), t("c", "a"), t("d"), t("s", nil, .side)], primaryTabID: "a", secondaryTabID: "s")
        ctx.expect(E2ETabInvariants.check([good]).isEmpty, "valid tree passes", "\(E2ETabInvariants.check([good]))")
        func pinnedTab(_ id: String, pinned: Bool) -> E2ETabSnapshot { var x = t(id); x.isPinned = pinned; return x }
        var special = E2EWorkspaceSnapshot(id: "s", title: "S", isSpecial: true, tabs: [], index: 0)
        special.index = 0
        var regularAfter = E2EWorkspaceSnapshot(id: "r", title: "R", tabs: [t("r1")])
        regularAfter.index = 1
        var pending = E2EWorkspaceSnapshot(id: "w", title: "W", tabs: [t("a")])
        pending.pendingDeletionInList = 1
        let cases: [(String, [E2EWorkspaceSnapshot], E2ETreeContext)] = [
          ("2-depth", [E2EWorkspaceSnapshot(id: "w", title: "W", tabs: [t("a"), t("b", "a"), t("c", "b")])], E2ETreeContext()),
          ("3-contiguity", [E2EWorkspaceSnapshot(id: "w", title: "W", tabs: [t("a"), t("x"), t("b", "a")])], E2ETreeContext()),
          ("4-same-area", [E2EWorkspaceSnapshot(id: "w", title: "W", tabs: [t("a"), t("b", "a", .side)])], E2ETreeContext()),
          ("6-first-not-subpage", [E2EWorkspaceSnapshot(id: "w", title: "W", tabs: [t("b", "z"), t("z")])], E2ETreeContext()),
          ("7-primary", [E2EWorkspaceSnapshot(id: "w", title: "W", tabs: [t("a"), t("s", nil, .side)], primaryTabID: "s")], E2ETreeContext()),
          ("8-pending-deletion", [pending], E2ETreeContext()),
          ("9-locked-order", [E2EWorkspaceSnapshot(id: "w", title: "W", tabs: [pinnedTab("a", pinned: false), pinnedTab("b", pinned: true)])],
           E2ETreeContext(renderedTabRows: nil, renderedWorkspaceID: nil, checksPinnedSection: true)),
          ("10-special-last", [special, regularAfter], E2ETreeContext()),
          ("1-order", [E2EWorkspaceSnapshot(id: "w", title: "W", tabs: [t("a"), t("b")])],
           E2ETreeContext(renderedTabRows: ["b", "a"], renderedWorkspaceID: "w", checksPinnedSection: false)),
        ]
        for (rule, wss, c) in cases {
          let v = E2ETabInvariants.check(wss, context: c)
          ctx.expect(v.contains { $0.rule == rule }, "detects \(rule)", "\(v)")
        }
        let disk = [E2EWorkspaceSnapshot(id: "w", title: "W", tabs: [t("b"), t("a")])]
        ctx.expect(E2ETabInvariants.persisted(live: [E2EWorkspaceSnapshot(id: "w", title: "W", tabs: [t("a"), t("b")])], disk: disk)
                    .contains { $0.rule == "11-persistence" }, "detects 11-persistence (order differs on disk)")
        let dup = E2ETabInvariants.check([good, E2EWorkspaceSnapshot(id: "w2", title: "W2", tabs: [t("a")])])
        ctx.expect(dup.contains { $0.rule == "unique" }, "detects a tab in two workspaces")
        let cons = E2ETabInvariants.conservation(before: [good], after: [E2EWorkspaceSnapshot(id: "w", title: "W", tabs: [t("a"), t("b", "a")])])
        ctx.expect(cons.contains { $0.hasPrefix("lost") }, "conservation detects lost tabs", "\(cons)")
      }

      // Background mode: the Mac-wide modifier keys and mouse buttons Dew reads (`NSEvent.modifierFlags`,
      // `NSEvent.pressedMouseButtons`) are what the test's own posted events hold (E2EVirtualPointer). A real ⌘ held for
      // the whole Mac not reaching them is `held-input/background: …` (explicit: it presses ⌘ for the Mac).
      s.test("background: Dew's modifier and mouse-button reads are the test's own posted keys and buttons") { ctx in
        guard E2EBackground.enabled else { try ctx.skip("background mode only") }
        let w = try await ctx.testWindow("background modifiers", foreground: false)
        let four: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        E2EInput.modifierTransitions([.command, .option], down: true, in: w)
        ctx.expect(NSEvent.modifierFlags.intersection(four) == [.command, .option], "the test's ⌘⌥ down are held",
                   "0x\(String(NSEvent.modifierFlags.rawValue, radix: 16))")
        E2EInput.modifierTransitions([.command, .option], down: false, in: w)
        ctx.expect(NSEvent.modifierFlags.intersection(four).isEmpty, "and let go with their ups")
        let point = NSPoint(x: 40, y: 40)
        if let down = E2EInput.mouseEvent(.leftMouseDown, at: point, in: w) { E2EInput.dispatch(down) }
        ctx.expect(NSEvent.pressedMouseButtons == 1, "the test's left mouse down holds the left button", "\(NSEvent.pressedMouseButtons)")
        if let up = E2EInput.mouseEvent(.leftMouseUp, at: point, in: w) { E2EInput.dispatch(up) }
        ctx.expect(NSEvent.pressedMouseButtons == 0, "and its up lets go", "\(NSEvent.pressedMouseButtons)")
        await E2EInput.settle(0.1)
      }

      // Background mode: a non-activating panel made key is key inside Dew but leaves the Mac's keyboard with the app in
      // front (E2EBackgroundKeyFocus). Fails when a macOS update moves AppKit's key-focus steal past the replacement, or
      // takes away the calls the check asks (the window server, LaunchServices) (the check would be off).
      s.test("background: a panel taking key leaves the Mac's keyboard with the app in front") { ctx in
        guard E2EBackground.enabled else { try ctx.skip("background mode only") }
        switch await E2EBackgroundKeyFocus.settledKeyboard() {
        case .dewInFront:
          throw E2EEnvBlocked(description: "Dew is the app in front: there's no other app's keyboard to keep")
        case .unknown(let why), .unsettled(let why):
          ctx.expect(false, "macOS says who has the Mac's keyboard and who's in front", why)
          return
        case .leaked:
          ctx.expect(false, "before the panel: the Mac's keyboard is with \(E2EBackgroundKeyFocus.frontAppName), not Dew")
          return
        case .withFrontApp: break
        }
        let panel = NSPanel(contentRect: NSRect(x: 200, y: 200, width: 260, height: 120),
                            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 20, y: 40, width: 220, height: 24))
        panel.contentView?.addSubview(field)
        let asked = E2EBackgroundKeyFocus.intercepted
        panel.makeKeyAndOrderFront(nil)
        defer { panel.orderOut(nil) }
        try await ctx.waitUntil("the panel is key inside Dew", timeout: 5) { panel.isKeyWindow }
        panel.makeFirstResponder(field)
        await ctx.sleep(0.3)
        ctx.expect(E2EBackgroundKeyFocus.intercepted > asked, "AppKit asked for the Mac's keyboard through the replaced call",
                   "\(E2EBackgroundKeyFocus.intercepted - asked) asks")
        let keyboard = await E2EBackgroundKeyFocus.settledKeyboard()
        ctx.expect(keyboard == .withFrontApp, "the Mac's keyboard stays with \(E2EBackgroundKeyFocus.frontAppName)", "\(keyboard)")
        await E2EInput.type("ok", in: panel)
        try await ctx.waitUntil("keys the run sends still reach the panel's field", timeout: 3) { field.stringValue == "ok" }
        panel.orderOut(nil)
        try await ctx.waitUntil("hidden, the panel isn't key", timeout: 3) { !panel.isKeyWindow }
        await ctx.sleep(0.2)
        ctx.expect(!E2EScreenshotsAppearActive.realIsActive, "and Dew doesn't stay the active app after it")
        let after = await E2EBackgroundKeyFocus.settledKeyboard()
        ctx.expect(after == .withFrontApp, "nor has the Mac's keyboard", "\(after)")
        ctx.expect(E2EBackgroundKeyFocus.installProblem == nil, "the key-focus replacement is in place",
                   E2EBackgroundKeyFocus.installProblem ?? "")
      }

      // Background mode keeps Dew in the background when macOS hands it the front (E2EBackgroundFront): the Finder takes
      // it from Dew, once; no Finder (or it's relaunching) → one deactivate; still active → left, logged; no loop.
      s.test("background: macOS handing Dew the front gets it back once (the Finder, else a deactivate), never in a loop") { ctx in
        @MainActor func make(_ f: Fake) -> E2EBackgroundFront {
          E2EBackgroundFront(.init(isFrontmost: { f.frontmost }, isActive: { f.active },
                                   activateFinder: { f.finderCalls += 1; if f.finder { f.active = false; f.frontmost = false }; return f.finder },
                                   deactivate: { f.deactivations += 1 }, after: { f.pending.append(($0, $1)) }, log: { f.logs.append($0) }))
        }
        // The Finder takes the front: no deactivate.
        let a = Fake(), fa = make(a)
        fa.appBecameActive()
        ctx.expectEqual(a.finderCalls, 1, "Finder running: it's given the front")
        a.runPending(); a.runPending()
        ctx.expectEqual(a.deactivations, 0, "the Finder took it: no deactivate")
        // Not the frontmost app (another app took the front back before the notice): nothing.
        let b = Fake(); b.frontmost = false
        let fb = make(b); fb.appBecameActive()
        ctx.expect(b.finderCalls == 0 && b.pending.isEmpty && fb.handBacks == 0, "not frontmost: nothing is done")
        // No Finder and macOS keeps Dew active: one deactivate, then left as is, logged; no loop meanwhile.
        let c = Fake(); c.finder = false
        let fc = make(c)
        fc.appBecameActive()
        fc.appBecameActive()   // macOS hands it back within the window
        ctx.expectEqual(c.finderCalls, 1, "a second activation within the hand-back starts nothing")
        c.runPending()
        ctx.expectEqual(c.deactivations, 1, "still active 0.5 s on: one deactivate")
        c.runPending()
        ctx.expect(c.logs.contains { $0.contains("left as is") }, "still active after it: logged", "\(c.logs)")
        ctx.expectEqual(c.deactivations, 1, "no second deactivate")
        fc.appBecameActive()
        ctx.expectEqual(fc.handBacks, 2, "a later activation (after the window) is handed back again")
      }

      // The host's split runs (a mixed spec's untagged tests as a background pass, the tagged ones in the foreground
      // lane): each side runs exactly its tests, together all of them once, and a side with none of a suite drops it.
      s.test("runner: --e2e-foreground=only|skip keeps exactly the tagged / untagged tests of a selection") { ctx in
        let mixed = E2ESuite("fg-mixed") { m in
          m.test("a plain") { _ in }
          m.test("b front", requires: [.shellDriver, .foreground]) { _ in }
          m.test("c plain", requires: [.fixtures]) { _ in }
        }
        let plain = E2ESuite("fg-plain") { p in p.test("d plain") { _ in } }
        let front = E2ESuite("fg-front") { f in f.test("e front", requires: [.foreground]) { _ in } }
        let suites = [mixed, plain, front]
        func names(_ sel: [(E2ESuite, [E2ETestCase])]) -> [String] { sel.flatMap { s, t in t.map { "\(s.name)/\($0.name)" } } }
        let spec = "fg-*,fg-mixed/b*"
        let all = names(E2ERegistry.select(spec, from: suites, foreground: nil))
        let skip = names(E2ERegistry.select(spec, from: suites, foreground: .skip))
        let only = names(E2ERegistry.select(spec, from: suites, foreground: .only))
        ctx.expectEqual(all, names(E2ERegistry.select(spec, from: suites)), "no filter: the selection as before")
        ctx.expectEqual(skip, ["fg-mixed/a plain", "fg-mixed/c plain", "fg-plain/d plain"], "skip: the untagged tests, in order")
        ctx.expectEqual(only, ["fg-mixed/b front", "fg-front/e front"], "only: the tagged tests, in order")
        ctx.expectEqual(Set(skip + only), Set(all), "the two sides together are the whole selection")
        ctx.expect(Set(skip).isDisjoint(with: only), "no test on both sides")
        ctx.expect(E2ERegistry.select("fg-front", from: suites, foreground: .skip).isEmpty, "a side with no test of the spec selects nothing")
      }

      s.test("runner: --e2e-shard=i/N partitions a selection deterministically and composes with --e2e-foreground") { ctx in
        let mixed = E2ESuite("sh-mixed") { m in
          m.test("a plain") { _ in }
          m.test("b front", requires: [.foreground]) { _ in }
          m.test("c plain") { _ in }
          m.test("d plain") { _ in }
        }
        let extra = E2ESuite("sh-extra") { e in
          e.test("e plain") { _ in }
          e.test("f plain") { _ in }
        }
        let suites = [mixed, extra]
        func names(_ sel: [(E2ESuite, [E2ETestCase])]) -> [String] { sel.flatMap { s, t in t.map { "\(s.name)/\($0.name)" } } }
        let fullBg = names(E2ERegistry.select("sh-*", from: suites, foreground: .skip))
        ctx.expectEqual(fullBg.count, 5, "5 background tests selected")
        var union: [String] = []
        for i in 1...4 {
          let shard = try ctx.unwrap(E2EShard(index: i, total: 4), "shard \(i)/4")
          union += names(E2ERegistry.select("sh-*", from: suites, foreground: .skip, shard: shard))
        }
        ctx.expectEqual(union.count, fullBg.count, "no duplicates or drops across 4 shards")
        ctx.expectEqual(Set(union), Set(fullBg), "union of shards equals the background selection")
        let emptyShard = try ctx.unwrap(E2EShard(index: 6, total: 6), "shard 6/6")
        ctx.expect(E2ERegistry.select("sh-*", from: suites, foreground: .skip, shard: emptyShard).isEmpty, "shard index > count selects nothing")
        let probeKey = "DewE2EProcessDefaultProbe_\(UUID().uuidString)"
        ctx.setProcessDefault("shard-local", forKey: probeKey)
        ctx.expectEqual(UserDefaults.standard.string(forKey: probeKey), "shard-local", "process-local default visible via UserDefaults.standard")
        let bundleID = Bundle.main.bundleIdentifier ?? ""
        let persisted = bundleID.isEmpty ? nil : UserDefaults.standard.persistentDomain(forName: bundleID)?[probeKey]
        ctx.expect(persisted == nil, "process-local default does not write to shared persistent domain")
      }

      s.test("runner: timeout helper abandons a hung body") { ctx in
        let t0 = e2eNowNs()
        let outcome = await withTimeout(0.2) { try await Task.sleep(nanoseconds: 5_000_000_000) }
        let ms = Double(e2eNowNs() - t0) / 1e6
        if case .timedOut = outcome { ctx.expect(true, "timed out") } else { ctx.expect(false, "timed out", "\(outcome)") }
        ctx.expect(ms < 1000, "returned promptly", "\(ms) ms")
      }

      s.test("runner: a failure is ENV only when its step needed the foreground and focus was lost around it") { ctx in
        let steps = [E2EStepRecord(name: "type", startMs: 1000, durationMs: 500, passed: true),
                     E2EStepRecord(name: "check", startMs: 2000, durationMs: 400, passed: false)]
        func failure(at ms: Double, active: Bool? = true) -> [E2EAssertion] {
          [E2EAssertion(description: "x", passed: false, detail: nil, atMs: ms, appActive: active)]
        }
        let typing: [(atMs: Double, keyboard: Bool)] = [(1100, true), (1150, true)]
        let clickInCheck: [(atMs: Double, keyboard: Bool)] = [(2100, false)]
        let lossDuringTyping = [(startMs: 1200.0, endMs: 1400.0, ongoing: false, frontmost: "Other", ownApp: false)]
        let lossDuringCheck = [(startMs: 2200.0, endMs: 2300.0, ongoing: false, frontmost: "Other", ownApp: false)]

        // Focus lost in an earlier step; the failing step sent no input → a real failure.
        let a = E2EFocusAttribution.evaluate(assertions: failure(at: 2300), steps: steps, openStep: nil, fallbackFailureMs: 3000,
                                             inputs: typing, inactiveGuardRuns: [], focusLosses: lossDuringTyping)
        ctx.expect(!a.neededForeground && !(a.neededForeground && a.focusLost), "earlier focus loss doesn't excuse a later step", a.verdict)
        ctx.expectEqual(a.step, "check", "failing step found")
        // The failing step clicked and focus was lost inside it → ENV.
        let b = E2EFocusAttribution.evaluate(assertions: failure(at: 2300), steps: steps, openStep: nil, fallbackFailureMs: 3000,
                                             inputs: clickInCheck, inactiveGuardRuns: [], focusLosses: lossDuringCheck)
        ctx.expect(b.neededForeground && b.focusLost, "input + focus loss in the failing step → ENV", b.verdict)
        ctx.expect(b.verdict.hasPrefix("env-blocked"), "verdict says env-blocked", b.verdict)
        // Input but no focus loss → a real failure.
        let c = E2EFocusAttribution.evaluate(assertions: failure(at: 2300), steps: steps, openStep: nil, fallbackFailureMs: 3000,
                                             inputs: clickInCheck, inactiveGuardRuns: [], focusLosses: [])
        ctx.expect(c.neededForeground && !c.focusLost, "input without focus loss stays a failure", c.verdict)
        // The guard let the step run while inactive → needed + lost.
        let d = E2EFocusAttribution.evaluate(assertions: failure(at: 2300, active: false), steps: steps, openStep: nil, fallbackFailureMs: 3000,
                                             inputs: [], inactiveGuardRuns: [2010], focusLosses: [])
        ctx.expect(d.neededForeground && d.focusLost, "inactive guard pass in the failing step → ENV", d.verdict)
        // A timeout inside a step that never finished: the open step is the window.
        let e = E2EFocusAttribution.evaluate(assertions: [], steps: steps, openStep: ("wait", 2500), fallbackFailureMs: 9000,
                                             inputs: [(2600, true)], inactiveGuardRuns: [], focusLosses: [(8000, 8500, false, "Other", false)])
        ctx.expectEqual(e.step, "wait", "timeout attributed to the open step")
        ctx.expect(e.neededForeground && e.focusLost, "timeout: input in the step + focus loss within it → ENV", e.verdict)
        // A 34 ms blip with the app itself frontmost when sampled (guide-show, 2026-11-14) → not a focus loss.
        let blip = [(startMs: 2200.0, endMs: 2234.0, ongoing: false, frontmost: "Dew (com.dewbrowser.macos.dev, pid 42)", ownApp: true)]
        let f = E2EFocusAttribution.evaluate(assertions: failure(at: 2300), steps: steps, openStep: nil, fallbackFailureMs: 3000,
                                             inputs: clickInCheck, inactiveGuardRuns: [], focusLosses: blip)
        ctx.expect(f.neededForeground && !f.focusLost, "a blip back to the app itself before the check stays a failure", f.verdict)
        ctx.expect(f.verdict.contains("not counted"), "the verdict still lists the blip", f.verdict)
        // The app itself frontmost, but inactive longer than the sample delay (a non-activating panel holding keys) → ENV.
        let held = [(startMs: 2100.0, endMs: 2350.0, ongoing: false, frontmost: "Dew (com.dewbrowser.macos.dev, pid 42)", ownApp: true)]
        let g = E2EFocusAttribution.evaluate(assertions: failure(at: 2300), steps: steps, openStep: nil, fallbackFailureMs: 3000,
                                             inputs: clickInCheck, inactiveGuardRuns: [], focusLosses: held)
        ctx.expect(g.neededForeground && g.focusLost, "inactive past the check stays a focus loss", g.verdict)
        // Two failures, the first the one judged: whether Dew was behind on purpose is that failure's too, not a later one's.
        func two(firstOnPurpose: Bool) -> [E2EAssertion] {
          [E2EAssertion(description: "first", passed: false, detail: nil, atMs: 2300, appActive: false, behindOnPurpose: firstOnPurpose),
           E2EAssertion(description: "later", passed: false, detail: nil, atMs: 2900, appActive: false, behindOnPurpose: !firstOnPurpose)]
        }
        let stolen = E2EFocusAttribution.evaluate(assertions: two(firstOnPurpose: false), steps: steps, openStep: nil, fallbackFailureMs: 3000,
                                                  inputs: clickInCheck, inactiveGuardRuns: [], focusLosses: lossDuringCheck)
        ctx.expect(!stolen.behindOnPurpose && stolen.verdict.hasPrefix("env-blocked"),
                   "another app took the front at the first failure, Dew put behind before a later one: ENV", stolen.verdict)
        let own = E2EFocusAttribution.evaluate(assertions: two(firstOnPurpose: true), steps: steps, openStep: nil, fallbackFailureMs: 3000,
                                               inputs: clickInCheck, inactiveGuardRuns: [], focusLosses: lossDuringCheck)
        ctx.expect(own.behindOnPurpose && own.verdict.hasPrefix("kept"),
                   "Dew behind on purpose at the first failure, another app in front at a later one: the failure stays", own.verdict)
        // Dew gave the front away itself (a hide, a mini-window handing the keyboard back) and failed while behind: the
        // failure is its own. Another app taking the front from the one Dew gave it to starts a loss that counts.
        let handed = E2EFocusAttribution.evaluate(assertions: failure(at: 2300, active: false), steps: steps, openStep: nil,
                                                  fallbackFailureMs: 3000, inputs: clickInCheck, inactiveGuardRuns: [2250],
                                                  focusLosses: [(2200, 2400, false, "Finder", false)], handedOff: [0])
        ctx.expect(!handed.focusLost && handed.verdict.hasPrefix("kept") && handed.verdict.contains("Dew gave it the front"),
                   "a loss Dew started itself, failing inside it: the failure stays", handed.verdict)
        let taken = E2EFocusAttribution.evaluate(assertions: failure(at: 2300, active: false), steps: steps, openStep: nil,
                                                 fallbackFailureMs: 3000, inputs: clickInCheck, inactiveGuardRuns: [],
                                                 focusLosses: [(2100, 2250, false, "Finder", false), (2250, 2400, false, "Other", false)],
                                                 handedOff: [0])
        ctx.expect(taken.focusLost && taken.verdict.hasPrefix("env-blocked"),
                   "another app took the front from the one Dew gave it to: ENV", taken.verdict)
      }

      s.test("engine kit: browser + probe round-trip (mock or real engine)") { ctx in
        let url = ctx.fixtures?.url("/nav/a.html") ?? URL(string: "https://example.invalid/a")!
        let b = try await ctx.openBrowser(url, waitForLoad: !ctx.runner.engineIsMock)
        try await ctx.waitUntil("state callback delivered with committed URL", timeout: 20) { b.probe.changes(.url) > 0 && b.state.url?.path == url.path }
        ctx.metric("engine.is_mock", ctx.runner.engineIsMock ? 1 : 0, unit: "bool")
        ctx.log("engine: \(ctx.engine.versionDescription)")
      }
    }]
  }
}

// MARK: - Helpers for self tests

@MainActor
final class E2ESelfTestTarget: NSObject {
  var count = 0
  @objc func fire(_ sender: Any?) { count += 1 }
}

/// Collects drag points through a classic AppKit tracking loop (`nextEvent(matching:)`), like custom drag engines.
final class E2ETrackingView: NSView {
  var points: [NSPoint] = []
  var times: [TimeInterval] = []
  var finished = false
  var otherButtons: [Int] = []
  override func mouseDown(with event: NSEvent) {
    points.removeAll(); times.removeAll(); finished = false
    while let e = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
      if e.type == .leftMouseUp { break }
      points.append(convert(e.locationInWindow, from: nil))
      times.append(ProcessInfo.processInfo.systemUptime)
    }
    finished = true
  }
  override func otherMouseDown(with event: NSEvent) { otherButtons.append(event.buttonNumber) }
}

/// One tracking area (entered / exited, active always) over the view; `events` lists what its areas got, in order.
final class E2EHoverProbeView: NSView {
  private(set) var events: [String] = []
  private var area: NSTrackingArea?

  /// With `inVisibleRect` the area is AppKit's visible-rect kind (rect zero, `.inVisibleRect`), as the top bar's are.
  private let inVisibleRect: Bool

  init(frame: NSRect, inVisibleRect: Bool = false) {
    self.inVisibleRect = inVisibleRect
    super.init(frame: frame)
    rebuildArea()
  }
  required init?(coder: NSCoder) { fatalError() }

  /// A new area in place of the old one, owned by `owner` (the view itself by default).
  func rebuildArea(owner: AnyObject? = nil) {
    if let area { removeTrackingArea(area) }
    let new = inVisibleRect
      ? NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: owner ?? self)
      : NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: owner ?? self)
    addTrackingArea(new)
    area = new
  }

  override func mouseEntered(with event: NSEvent) { events.append("entered") }
  override func mouseExited(with event: NSEvent) { events.append("exited") }
  fileprivate func note(_ event: String) { events.append(event) }
}

/// Another owner for an `E2EHoverProbeView`'s area: what its area gets goes into the view's `events`, with its name.
final class E2EHoverProbeOwner: NSResponder {
  private let name: String
  private weak var view: E2EHoverProbeView?

  init(name: String, into view: E2EHoverProbeView) {
    self.name = name
    self.view = view
    super.init()
  }
  required init?(coder: NSCoder) { fatalError() }

  override func mouseEntered(with event: NSEvent) { view?.note("entered \(name)") }
  override func mouseExited(with event: NSEvent) { view?.note("exited \(name)") }
}

extension E2EContext {
  /// Plain AppKit test window (registered as "ours" for ghost-key accounting), closed after the test.
  func testWindow(_ name: String, size: NSSize = NSSize(width: 900, height: 600), foreground: Bool = true) async throws -> NSWindow {
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    w.title = "E2E self-test — \(name)"
    w.isReleasedWhenClosed = false
    w.contentView = NSView(frame: NSRect(origin: .zero, size: size))
    w.center()
    env.registerOwnWindow(w)
    w.makeKeyAndOrderFront(nil)
    onCleanup { w.orderOut(nil); w.close() }
    if foreground {
      try await env.ensureForeground(w)
      guardWindow = w
    }
    return w
  }
}
