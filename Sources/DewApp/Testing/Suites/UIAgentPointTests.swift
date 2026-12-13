#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// What an agent points out to the person (`dew point`, `dew ask-human --point`), with the real `dew` binary as an
/// agent runs it: drawn over the page where the element is, kept there as
/// the page scrolls, and gone when its time is up, the agent clears it, the page changes or the question is answered.
/// Window captures for review (`agent-point-*.png`).
extension UISuites {
  func addAgentPointTests(_ s: E2ESuite) {
    s.test("agent point: a CAPTCHA pointed out with ask-human, two fields with labels, a note with an arrow",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      try requireOneAgentAcrossCommands(ctx)
      let page = try await cursorPage(ctx, "Sign up", fixture: "/agent/point.html")
      let (w, id, dew, env) = (page.window, page.id, page.dew, page.env)
      let presence = AgentPresence.shared
      let tabID = UUID(uuidString: id)!
      try await ctx.waitUntil("the verification frame loaded", timeout: 10) {
        await dew(["js", "document.querySelector('#verify').getBoundingClientRect().height", "--tab", id], [:]).json as? Double ?? 0 > 0
      }
      try await Task.sleep(for: .milliseconds(800))

      // A CAPTCHA, with the question.
      let asking = Task { Self.sendable(await dew(["ask-human", "Solve the CAPTCHA, then press Done", "--point", "#verify", "--tab", id], env)) }
      try await ctx.waitUntil("the question and its box are up", timeout: 10) {
        presence.question(on: tabID) != nil && presence.pointings(on: tabID).first?.item.rect != nil
      }
      try await Task.sleep(for: .milliseconds(700))
      _ = ctx.capture(w, "agent-point-captcha.png")
      // To VoiceOver, the banner's Skip and Done are buttons with their words, enabled (not read as dimmed), and its
      // press on Done answers.
      @MainActor func axButton(_ id: String) -> NSView? {
        func find(_ e: Any, _ depth: Int) -> NSView? {
          guard depth < 60, let e = e as? NSAccessibilityProtocol, e.accessibilityRole()?.rawValue != "AXWebArea" else { return nil }
          if let view = e as? NSView, view.accessibilityIdentifier() == id { return view }
          return (e.accessibilityChildren() ?? []).lazy.compactMap { find($0, depth + 1) }.first
        }
        return find(w, 0)
      }
      for (id, words) in [("agent.question.cant", "Skip"), ("agent.question.done", "Done")] {
        let button = axButton(id)
        ctx.expect(button?.accessibilityRole() == .button && button?.accessibilityLabel() == words,
                   "VoiceOver finds \(words) as a button", "\(button.map { "\($0.accessibilityRole()?.rawValue ?? "") \($0.accessibilityLabel() ?? "")" } ?? "none")")
        ctx.expect(button?.isAccessibilityEnabled() == true, "VoiceOver reads \(words) as enabled")
      }
      if let done = axButton("agent.question.done") {
        ctx.expect(done.accessibilityPerformPress(), "Done takes VoiceOver's press")
      } else if let question = presence.question(on: tabID) {
        presence.resolve(question.id, .done(nil))
      }
      let answered = await asking.value
      ctx.expect(answered.status == 0 && answered.answer == "done", "the person answered with Done", answered.stderr)
      ctx.expect(presence.pointings(on: tabID).isEmpty, "its box went with the answer")

      // The next question at once, while the last banner is still fading out: the old one going doesn't take the new
      // one's place off the list of what drawings keep clear of (its arrow starts there).
      let next = Task { Self.sendable(await dew(["ask-human", "Now press Submit", "--point", "#verify", "--tab", id], env)) }
      try await ctx.waitUntil("the next question is up", timeout: 10) { presence.question(on: tabID) != nil }
      try await Task.sleep(for: .milliseconds(700))
      ctx.expect(presence.keepClear[tabID]?["question"] != nil, "the new banner is kept clear of")
      if let question = presence.question(on: tabID) { presence.resolve(question.id, .done(nil)) }
      _ = await next.value

      // Two fields, each with a label.
      let email = await dew(["point", "#email", "Your work email", "--tab", id], env)
      ctx.expect(email.status == 0, "dew point #email", email.stderr)
      let company = await dew(["point", "#company", "As on your invoice", "--tab", id], env)
      ctx.expect(company.status == 0, "dew point #company", company.stderr)
      try await Task.sleep(for: .milliseconds(700))
      _ = ctx.capture(w, "agent-point-fields.png")
      // Each box is round its field, and its tag off the other's box.
      let emailCSS = try await elementRect(dew, env, id, "#email")
      let emailBox = try ctx.unwrap(E2EViewFrames.frame("agent.point.box.\(id).1", in: w), "the email box is drawn")
      let pageFrame = page.view.convert(page.view.bounds, to: nil)
      let zoom = Self.lastZoom[id] ?? 1
      ctx.expect(abs(emailBox.minX - (pageFrame.minX + emailCSS.minX * zoom - AgentPointingLayout.boxOutset)) < 1.5
                   && abs(emailBox.width - (emailCSS.width * zoom + AgentPointingLayout.boxOutset * 2)) < 1.5,
                 "the box is round the field", "box \(emailBox) field \(emailCSS) page \(pageFrame)")
      if let tag = E2EViewFrames.frame("agent.point.tag.\(id).2", in: w), let other = E2EViewFrames.frame("agent.point.box.\(id).1", in: w) {
        ctx.expect(!tag.intersects(other), "a tag doesn't cover the other box", "\(tag) \(other)")
      }

      // The page scrolls: the boxes follow (the watcher in Dew's world tells Dew), and once out of view a sign at the edge
      // shows the way.
      let before = try ctx.unwrap(presence.pointings(on: tabID).first?.item.rect, "the email box")
      _ = await dew(["js", "scrollBy(0, 120)", "--tab", id], env)
      try await ctx.waitUntil("the box followed the scroll", timeout: 3) {
        guard let now = presence.pointings(on: tabID).first?.item.rect else { return false }
        return abs(now.minY - (before.minY - 120)) < 1.5
      }
      _ = await dew(["js", "scrollBy(0, 400)", "--tab", id], env)
      try await ctx.waitUntil("edge signs for the boxes scrolled away", timeout: 3) {
        E2EViewFrames.frame("agent.point.edge.\(id).1", in: w) != nil && E2EViewFrames.frame("agent.point.edge.\(id).2", in: w) != nil
      }
      let signs = [1, 2].compactMap { E2EViewFrames.frame("agent.point.edge.\(id).\($0)", in: w) }
      ctx.expect(signs.count == 2 && !signs[0].intersects(signs[1]), "side by side, neither covering the other", "\(signs)")
      try await Task.sleep(for: .milliseconds(400))
      _ = ctx.capture(w, "agent-point-scrolled-away.png")
      _ = await dew(["js", "scrollTo(0, 0)", "--tab", id], env)
      let cleared = await dew(["point", "--clear", "--tab", id], env)
      ctx.expect(cleared.status == 0 && presence.pointings(on: tabID).isEmpty, "dew point --clear takes them down", cleared.stderr)

      // A note beside a heading goes past what follows it on its line (Wikipedia's "[edit]"), not over it.
      let heading = await dew(["point", "#details", "--note", "Fill these in, then press Create account", "--tab", id], env)
      ctx.expect(heading.status == 0, "dew point #details --note", heading.stderr)
      try await Task.sleep(for: .milliseconds(700))
      let edit = try await elementRect(dew, env, id, ".heading .edit")
      if let noteID = E2EViewFrames.ids(prefix: "agent.point.note.\(id).", in: w).first,
         let besideHeading = E2EViewFrames.frame(noteID, in: w) {
        let editEnd = pageFrame.minX + edit.maxX * (Self.lastZoom[id] ?? 1)
        ctx.expect(besideHeading.minX >= editEnd - 1, "the note goes past the heading's [edit]", "note \(besideHeading) [edit] ends \(editEnd)")
      } else {
        ctx.expect(false, "the note beside the heading is drawn")
      }
      _ = ctx.capture(w, "agent-point-heading.png")
      _ = await dew(["point", "--clear", "--tab", id], env)

      // A note with an arrow.
      let note = await dew(["point", "#promo", "--note", "Paste the code from your email here, then press Apply", "--arrow", "--tab", id], env)
      ctx.expect(note.status == 0, "dew point --note --arrow", note.stderr)
      try await Task.sleep(for: .milliseconds(900))
      _ = ctx.capture(w, "agent-point-arrow.png")
      _ = await dew(["point", "--clear", "--tab", id], env)
    }

    s.test("agent point: on the element in a frame Dew can see into, another site's frame boxed whole, zoomed, and a sign when out of view",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      let page = try await cursorPage(ctx, "E2E point frames")
      let (w, id, dew, env) = (page.window, page.id, page.dew, page.env)
      let presence = AgentPresence.shared
      let tabID = UUID(uuidString: id)!

      // A button in a frame Dew can see into, named by a point in it: its box, the frame's offset added.
      let inner = try await rect(dew, env, id, "(() => { const f = document.querySelector('#same'), r = f.contentDocument.querySelector('#inner').getBoundingClientRect(), o = f.getBoundingClientRect(); return [o.left + r.left, o.top + r.top, r.width, r.height]; })()")
      let inFrame = await dew(["point", "\(Int(inner.midX)),\(Int(inner.midY))", "In here", "--id", "inner", "--tab", id], env)
      ctx.expect(inFrame.status == 0, "dew point at a button in a frame", inFrame.stderr)
      try await waitForBox(ctx, page, "inner")
      try expectDrawnBox(ctx, page, "inner", inner, "the button in the frame")

      // Another site's frame: Dew can't see into it, so the frame itself is boxed.
      let other = try await elementRect(dew, env, id, "#other")
      let across = await dew(["point", "#other", "--note", "Sign in here", "--id", "other", "--tab", id], env)
      ctx.expect(across.status == 0, "dew point at another site's frame", across.stderr)
      try await waitForBox(ctx, page, "other")
      try expectDrawnBox(ctx, page, "other", other, "the other site's frame")
      ctx.expect(E2EViewFrames.frame("agent.point.note.\(id).other", in: w) != nil, "with its note")

      // Out of view: it says so, and a sign at the bottom edge shows the way.
      let far = await dew(["point", "#far", "Down here", "--id", "far", "--tab", id], env)
      ctx.expect(far.status == 0 && (far.json as? [String: Any])?["inView"] as? Bool == false, "dew point at something out of view says so",
                 "\(far.status) \(far.stderr)")
      try await ctx.waitUntil("a sign for it", timeout: 2) { E2EViewFrames.frame("agent.point.edge.\(id).far", in: w) != nil }
      let sign = try ctx.unwrap(E2EViewFrames.frame("agent.point.edge.\(id).far", in: w), "a sign for it")
      let pageFrame = page.view.convert(page.view.bounds, to: nil)
      ctx.expect(sign.minY - pageFrame.minY < 40, "at the page's bottom edge", "sign \(sign) page \(pageFrame)")
      try await Task.sleep(for: .milliseconds(400))
      _ = ctx.capture(w, "agent-point-frames.png")

      // Zoomed to 150 %: the boxes are still on their elements.
      let browser = try ctx.unwrap(page.app.runtime.browser(for: page.tab), "the page's browser")
      ctx.onCleanup { browser.setZoomLevel(0) }
      let top = await dew(["point", "#top", "First", "--id", "top", "--tab", id], env)
      ctx.expect(top.status == 0, "dew point #top", top.stderr)
      browser.setZoomLevel(log(1.5) / log(1.2))
      try await ctx.waitUntil("the page is zoomed", timeout: 5) {
        let ratio = await dew(["js", "devicePixelRatio", "--tab", id], env).json as? Double ?? 0
        return abs(ratio / w.backingScaleFactor - 1.5) < 0.02
      }
      let topCSS = try await elementRect(dew, env, id, "#top")
      try await ctx.waitUntil("the box followed the zoom", timeout: 3) {
        (try? self.expectDrawnBox(ctx, page, "top", topCSS, "the button, zoomed", quiet: true)) == true
      }
      try expectDrawnBox(ctx, page, "top", topCSS, "the button, zoomed")
      try await Task.sleep(for: .milliseconds(400))
      _ = ctx.capture(w, "agent-point-zoomed.png")
      browser.setZoomLevel(0)
      try await ctx.waitUntil("back to 100 %", timeout: 5) {
        let ratio = await dew(["js", "devicePixelRatio", "--tab", id], env).json as? Double ?? 0
        return abs(ratio / w.backingScaleFactor - 1) < 0.02
      }

      // The page's own screenshot leaves them out; --cursor draws them in.
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-point-\(UUID().uuidString)")
      ctx.onCleanup { try? FileManager.default.removeItem(at: folder) }
      let plainPath = folder.appendingPathComponent("plain.png").path, withPath = folder.appendingPathComponent("with.png").path
      let plain = await dew(["screenshot", plainPath, "--tab", id], env)
      let with = await dew(["screenshot", withPath, "--tab", id, "--cursor"], env)
      ctx.expect(plain.status == 0 && with.status == 0, "both page screenshots", plain.stderr + with.stderr)
      ctx.expect(((with.json as? [String: Any])?["what"] as? String ?? "").contains("what's pointed out"), "--cursor says it drew them",
                 with.stdout)
      let plainImage = try ctx.unwrap(Self.loadImage(plainPath), "the plain screenshot")
      let withImage = try ctx.unwrap(Self.loadImage(withPath), "the one with them")
      let topNow = try await elementRect(dew, env, id, "#top")
      let scale = Double(plainImage.width) / page.view.bounds.width
      // On the box's top-left bracket, along its top arm (past the corner's curve, short of the arm's end).
      let drawn = AgentPointingLayout.box(topNow).insetBy(dx: 1.25, dy: 1.25)
      let curve = min(8, (drawn.height + 2.5) / 2, drawn.width / 4, drawn.height / 4)
      let along = (curve + AgentBrackets.arm(side: drawn.width, radius: curve)) / 2
      let line = CGPoint(x: (drawn.minX + along) * scale, y: drawn.minY * scale)
      let corner = CGPoint(x: Double(plainImage.width) - 20, y: 20)
      ctx.expect(Self.pixel(plainImage, at: line) != Self.pixel(withImage, at: line), "the box is drawn in with --cursor",
                 "\(String(describing: Self.pixel(plainImage, at: line))) vs \(String(describing: Self.pixel(withImage, at: line)))")
      ctx.expectEqual(Self.pixel(plainImage, at: corner), Self.pixel(withImage, at: corner), "and nothing where none is")
      ctx.expect(Self.pixel(plainImage, at: line) == Self.pixel(plainImage, at: CGPoint(x: line.x - 8 * scale, y: line.y)),
                 "the page's own picture has no box")
      if let data = FileManager.default.contents(atPath: withPath) { _ = ctx.attach(data, name: "agent-point-page-screenshot.png") }

      // The page can't see any of it: no new element, and no binding in its own world.
      let seen = await dew(["js", "[typeof __dewPointMoved, typeof __dewPoint, typeof __dew]", "--tab", id], env).json as? [String]
      ctx.expectEqual(seen, ["undefined", "undefined", "undefined"], "the page's own scripts see no binding or watcher of Dew's")
      ctx.expect(presence.pointings(on: tabID).count == 4, "all four up")
    }

    s.test("agent point: goes after --for, with --clear, on a new page, on Stop and with the session; refuses what it can't draw",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      try requireOneAgentAcrossCommands(ctx)
      let page = try await cursorPage(ctx, "E2E point life")
      let (w, id, dew, env) = (page.window, page.id, page.dew, page.env)
      let presence = AgentPresence.shared
      let tabID = UUID(uuidString: id)!

      // Its time.
      let brief = await dew(["point", "#top", "Briefly", "--for", "1", "--tab", id], env)
      ctx.expect(brief.status == 0, "dew point --for 1", brief.stderr)
      try await ctx.waitUntil("it shows", timeout: 2) { E2EViewFrames.frame("agent.point.box.\(id).1", in: w) != nil }
      try await ctx.waitUntil("gone after a second", timeout: 4) { presence.pointings(on: tabID).isEmpty }
      try await ctx.waitUntil("and off the page", timeout: 2) { E2EViewFrames.frame("agent.point.box.\(id).1", in: w) == nil }

      // The same id replaces; listing; --clear one, then the rest.
      _ = await dew(["point", "#top", "One", "--id", "a", "--tab", id], env)
      let again = await dew(["point", "#second", "Two", "--id", "a", "--tab", id], env)
      ctx.expect((again.json as? [String: Any])?["replaced"] as? Bool == true, "the same id replaces it", again.stderr)
      _ = await dew(["point", "#field", "Three", "--tab", id], env)
      let list = await dew(["point", "--tab", id], env)
      ctx.expectEqual((list.json as? [[String: Any]])?.compactMap { $0["id"] as? String }, ["a", "1"], "dew point lists them")
      ctx.expectEqual(await dew(["point", "--clear", "a", "--tab", id], env).status, 0, "--clear a")
      ctx.expectEqual(presence.pointings(on: tabID).map(\.id), ["1"], "takes down a alone")
      ctx.expect(await dew(["point", "--clear", "nope", "--tab", id], env).status != 0, "--clear with an id that isn't up fails")
      _ = await dew(["point", "--clear", "--tab", id], env)
      ctx.expect(presence.pointings(on: tabID).isEmpty, "--clear takes down the rest")

      // Several at once: each its own id, all up (an id is taken before the page is asked).
      let racing = (0..<3).map { n in
        Task { Self.pointed(await dew(["point", ["#top", "#second", "#field"][n], "Race \(n)", "--tab", id], env)) }
      }
      var raced: [String] = []
      for task in racing {
        let result = await task.value
        ctx.expect(result.status == 0, "a point at the same time", result.stderr)
        if let got = result.id { raced.append(got) }
      }
      ctx.expectEqual(Set(raced), ["1", "2", "3"], "three ids")
      ctx.expectEqual(Set(presence.pointings(on: tabID).map(\.id)), ["1", "2", "3"], "and all three up")
      _ = await dew(["point", "--clear", "--tab", id], env)

      // A new document.
      _ = await dew(["point", "#top", "Here", "--tab", id], env)
      let moved = await dew(["navigate", try ctx.fixture("/agent/cursor.html?again").absoluteString, "--tab", id, "--wait", "--timeout", "15"], env)
      ctx.expect(moved.status == 0, "the page goes to a new document", moved.stderr)
      ctx.expect(presence.pointings(on: tabID).isEmpty, "what was pointed out went with the old one")

      // Stop, then the session ending.
      _ = await dew(["point", "#top", "Here", "--tab", id], env)
      presence.stop(page.key)
      ctx.expect(presence.pointings(on: tabID).isEmpty, "Stop takes them down")
      presence.resume(page.key)
      _ = await dew(["point", "#top", "Here", "--tab", id], env)
      ctx.expect(!presence.pointings(on: tabID).isEmpty, "up again after Resume")
      if !page.short.isEmpty {
        ctx.expectEqual(await dew(["session", "end", page.short], [:]).status, 0, "the session ends")
        ctx.expect(presence.pointings(on: tabID).isEmpty, "and they go with it")
      }

      // What it won't draw.
      let refusals: [([String], String)] = [
        (["point", "#top", String(repeating: "x", count: 41)], "a label over 40 characters"),
        (["point", "#top", "--note", String(repeating: "x", count: 141)], "a note over 140"),
        (["point", "#top", "--note", "Go to https://example.com"], "a web address"),
        (["point", "#top", "--arrow"], "--arrow without a note"),
        (["point", "#top", "a", "--note", "b"], "a label and a note"),
        (["point", "#top", "x", "--for", "601"], "--for over 600"),
        (["point", "#top", "x", "--id", "a b"], "an id with a space"),
      ]
      for (args, what) in refusals {
        ctx.expectEqual(await dew(args + ["--tab", id], [:]).status, 2, "refused: \(what)")
      }
      let missing = await dew(["point", "#nothing-here", "--tab", id], [:])
      ctx.expect(missing.status == 1 && missing.stderr.contains("nothing on the page matches"), "nothing there: said so", missing.stderr)
      ctx.expect(presence.pointings(on: tabID).isEmpty, "none of those put anything up")
    }
  }

  /// The box drawn for `pointing` is round `css` (an element's box in the top document's CSS pixels) at the page's zoom.
  @MainActor @discardableResult
  func expectDrawnBox(_ ctx: E2EContext, _ page: CursorPage, _ pointing: String, _ css: CGRect, _ what: String, quiet: Bool = false) throws -> Bool {
    let entry = AgentPresence.shared.pointings(on: page.tab.id).first { $0.id == pointing }
    let drawn = try ctx.unwrap(E2EViewFrames.frame("agent.point.box.\(page.id).\(pointing)", in: page.window),
                               "a box round \(what) (measured \(String(describing: entry?.item.rect)))")
    let pageFrame = page.view.convert(page.view.bounds, to: nil)
    let zoom = Self.lastZoom[page.id] ?? 1, out = AgentPointingLayout.boxOutset
    // Window points, bottom left.
    let want = CGRect(x: pageFrame.minX + css.minX * zoom - out, y: pageFrame.maxY - (css.maxY * zoom + out),
                      width: css.width * zoom + out * 2, height: css.height * zoom + out * 2)
    let close = abs(drawn.minX - want.minX) < 1.5 && abs(drawn.minY - want.minY) < 1.5 && abs(drawn.width - want.width) < 1.5
      && abs(drawn.height - want.height) < 1.5
    if !quiet { ctx.expect(close, "the box is round \(what)", "drawn \(drawn) want \(want) (zoom \(zoom))") }
    return close
  }

  nonisolated static func pointed(_ result: DewResult) -> (status: Int32, stderr: String, id: String?) {
    (result.status, result.stderr, (result.json as? [String: Any])?["id"] as? String)
  }

  /// Waits for a pointing's box to be drawn (the overlay draws on its next pass).
  @MainActor func waitForBox(_ ctx: E2EContext, _ page: CursorPage, _ pointing: String) async throws {
    let entry = { AgentPresence.shared.pointings(on: page.tab.id).first { $0.id == pointing } }
    try await ctx.waitUntil("the box for \(pointing) is drawn (measured \(String(describing: entry()?.item.rect)))", timeout: 2) {
      E2EViewFrames.frame("agent.point.box.\(page.id).\(pointing)", in: page.window) != nil
    }
  }
}
