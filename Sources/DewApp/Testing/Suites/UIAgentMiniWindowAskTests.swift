#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// An agent's question on a page open in a mini-window: its banner is drawn in that mini-window (`MiniWindowRoot`'s
/// `AgentPageOverlay`), at the top or off the element it points at, whole at the mini-window's smallest (its message
/// scrolls), and Done there answers it with the window staying open. The same page back in the main window's pane after.
/// On a first link from another app, the mini-window's tip waits while the question is up.
/// Captures light and dark (`agent-mini-ask-*`) for review.
extension UISuites {
  func addAgentMiniWindowAskTests(_ s: E2ESuite) {
    s.test("agent: a question on a page in a mini-window shows its banner in that window (at the top and pointed; default and smallest sizes; Done answers it and the window stays; the pane unchanged after; a first link's tip waits while it's up)",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine, .captures]) { [self] ctx in
      try requireOneAgentAcrossCommands(ctx)
      let page = try await cursorPage(ctx, "Mini asks", fixture: "/agent/point.html")
      let (w, app, tab, id, dew, env) = (page.window, page.app, page.tab, page.id, page.dew, page.env)
      let presence = AgentPresence.shared
      try await ctx.waitUntil("the verification frame loaded", timeout: 10) {
        await dew(["js", "document.querySelector('#verify').getBoundingClientRect().height", "--tab", id], [:]).json as? Double ?? 0 > 0
      }
      app.effects.openMiniWindows(for: [tab])
      try await ctx.waitUntil("its mini-window", timeout: 5) { app.services.miniWindows.window(for: tab.id) != nil }
      let mini = try ctx.unwrap(app.services.miniWindows.window(for: tab.id), "the mini-window")
      ctx.onCleanup { if app.services.miniWindows.window(for: tab.id) != nil { app.effects.returnFromMiniWindow(tab) } }
      try await ctx.waitUntil("the page in it", timeout: 5) { app.runtime.browser(for: tab)?.view.window === mini }
      await ctx.sleep(0.8)
      ctx.log("mini-window \(mini.frame.size), page \(app.runtime.browser(for: tab)?.view.frame.size ?? .zero)")

      @MainActor func pageFrame() -> CGRect {
        guard let view = app.runtime.browser(for: tab)?.view else { return .zero }
        return view.convert(view.bounds, to: nil)
      }
      /// The banner in the mini-window, whole on its page; none in the main window.
      @MainActor func banner(_ label: String) async -> CGRect? {
        _ = await ctx.poll(timeout: 5) { E2EViewFrames.frame("agent.question.done", in: mini) != nil }
        await ctx.sleep(0.7)
        let frame = E2EViewFrames.frame("agent.question", in: mini)
        ctx.expect(frame != nil, "\(label): its banner is in the mini-window")
        ctx.expect(E2EViewFrames.frame("agent.question", in: w) == nil, "\(label): and not in the main window")
        guard let frame else { return nil }
        let room = pageFrame().insetBy(dx: -1, dy: -1)
        ctx.expect(room.contains(frame), "\(label): whole on the page", "banner \(frame) page \(room)")
        // Its Done is the banner's last row: shown whole, the banner isn't cut off at the page's bottom.
        let done = E2EViewFrames.frame("agent.question.done", in: mini)
        ctx.expect(done.map { room.contains($0) && $0.height >= AgentBannerButton.height - 1 } == true,
                   "\(label): its Done whole on the page", "Done \(done.map { "\($0)" } ?? "none") page \(room)")
        return frame
      }
      @MainActor func ask(_ message: String, _ extra: [String]) -> Task<(status: Int32, stderr: String, answer: String?), Never> {
        Task { Self.sendable(await dew(["ask-human", message] + extra + ["--tab", id, "--timeout", "60"], env)) }
      }
      @MainActor func withdraw() async {
        if let question = presence.question(on: tab.id) { presence.resolve(question.id, .withdrawn) }
        _ = await ctx.poll(timeout: 3) { E2EViewFrames.frame("agent.question", in: mini) == nil }
      }

      // At the top, at its default size: Done in it answers, and the mini-window stays.
      let top = ask("Sign in to your account, then press Done", [])
      if let frame = await banner("top") {
        let width = min(440, pageFrame().width - 32)
        ctx.expect(abs(frame.width - width) <= 1 && abs(frame.maxY - (pageFrame().maxY - 12)) <= 1,
                   "top: 12 pt under the page's top, \(width) wide", "\(frame) page \(pageFrame())")
      }
      try await E2EWindowHelpers.captureBothAppearances(ctx, mini, "agent-mini-ask-top-default")
      if let done = E2EViewFrames.frame("agent.question.done", in: mini) {
        await E2EInput.click(at: NSPoint(x: done.midX, y: done.midY), in: mini)
      } else {
        await withdraw()
      }
      let answered = await top.value
      ctx.expect(answered.status == 0 && answered.answer == "done", "Done in the mini-window answers it", "\(answered.status) \(answered.stderr)")
      _ = await ctx.poll(timeout: 3) { E2EViewFrames.frame("agent.question", in: mini) == nil }
      ctx.expect(app.services.miniWindows.window(for: tab.id) === mini && mini.isVisible, "and the mini-window stays")

      // Pointed at the CAPTCHA, at its default size: off its box, `AgentQuestionPlace.width` wide.
      let pointed = ask("Solve the CAPTCHA, then press Done", ["--point", "#verify"])
      _ = await ctx.poll(timeout: 10) { presence.pointings(on: tab.id).first?.item.rect != nil }
      if let frame = await banner("pointed") {
        ctx.expect(abs(frame.width - AgentQuestionPlace.width) <= 1, "pointed: off the box, \(AgentQuestionPlace.width) wide", "\(frame)")
      }
      ctx.expect(!E2EViewFrames.ids(prefix: "agent.point.box.\(id).", in: mini).isEmpty, "pointed: its box is drawn in the mini-window")
      try await E2EWindowHelpers.captureBothAppearances(ctx, mini, "agent-mini-ask-pointed-default")
      await withdraw()
      _ = await pointed.value

      // At its smallest: a long message with a reply field fits the page, its message scrolling.
      mini.setFrame(mini.frameRect(forContentRect: CGRect(origin: mini.frame.origin, size: Metrics.miniWindowMin)), display: true)
      try await ctx.waitUntil("the mini-window at its smallest", timeout: 5) {
        abs((mini.contentView?.bounds.height ?? 0) - Metrics.miniWindowMin.height) <= 1
      }
      await ctx.sleep(0.6)
      let long = Array(repeating: "Open the invoice for March, check the amount against the order, and pick the card it goes on.", count: 8)
        .joined(separator: " ")
      for (name, extra) in [("top", ["--reply"]), ("pointed", ["--reply", "--point", "#verify"])] {
        let asking = ask(long, extra)
        if name == "pointed" { _ = await ctx.poll(timeout: 10) { presence.pointings(on: tab.id).first?.item.rect != nil } }
        _ = await banner("\(name), smallest")
        ctx.expect(E2EViewFrames.frame("agent.question.reply", in: mini) != nil, "\(name), smallest: its reply field shows")
        try await E2EWindowHelpers.captureBothAppearances(ctx, mini, "agent-mini-ask-\(name)-smallest")
        await withdraw()
        _ = await asking.value
      }

      // Back in the main window's pane, at its size there: as before.
      app.effects.returnFromMiniWindow(tab)
      try await ctx.waitUntil("the page back in the main window", timeout: 5) { app.runtime.browser(for: tab)?.view.window === w }
      await ctx.sleep(0.8)
      let pane = ask("Sign in to your account, then press Done", [])
      _ = try await waitForFrame(ctx, "the pane's banner", "agent.question.done", in: w)
      await ctx.sleep(0.7)
      if let frame = E2EViewFrames.frame("agent.question", in: w) {
        let width = min(440, pageFrame().width - 32)
        ctx.expect(abs(frame.width - width) <= 1, "pane: \(width) wide at the top", "\(frame) page \(pageFrame())")
      }
      try await E2EWindowHelpers.captureBothAppearances(ctx, w, "agent-pane-ask-top")
      // Out of sight (the banner hidden, or its page: under the sign-in or setup card), ↩ and esc are for what shows,
      // never Done or Skip; shown again, esc is Skip.
      @MainActor func paneBanner() -> AgentQuestionBanner? {
        func find(_ view: NSView) -> AgentQuestionBanner? {
          if let banner = view as? AgentQuestionBanner, !banner.isHiddenOrHasHiddenAncestor { return banner }
          return view.subviews.lazy.compactMap(find).first
        }
        return (w.contentView?.superview).flatMap(find)
      }
      w.makeFirstResponder(nil)
      let shownBanner = try ctx.unwrap(paneBanner(), "pane: its banner")
      shownBanner.isHidden = true
      await E2EInput.press(.returnKey, in: w)
      await E2EInput.press(.escape, in: w)
      await ctx.sleep(0.4)
      shownBanner.isHidden = false
      ctx.expect(presence.question(on: tab.id) != nil, "pane: ↩ and esc don't answer the question while its banner is out of sight")
      // Esc is the page's while it has the keys (`personIsTyping`), and the page back from the mini-window can take them
      // at any time: this step is about the banner being in sight again, so the keys are nobody's as it's pressed.
      let typingIn = w.firstResponder.map { "\(type(of: $0))" } ?? "none"
      w.makeFirstResponder(nil)
      await E2EInput.press(.escape, in: w)
      let skipped = await ctx.poll(timeout: 3) { presence.question(on: tab.id) == nil }
      ctx.expect(skipped, "pane: shown again, esc answers it", "first responder before: \(typingIn), now: \(w.firstResponder.map { "\(type(of: $0))" } ?? "none")")
      if let question = presence.question(on: tab.id) { presence.resolve(question.id, .withdrawn) }
      _ = await pane.value

      // A first link from another app, its "Fresh from another app" tip up, then an agent's command and a question on its
      // page: the tip waits
      // while the question is up (nothing over the banner, its Done the banner's own under the pointer), and comes back
      // once it's answered.
      let tipsOn = app.preferences.enableNudges
      ctx.onCleanup {
        app.preferences.enableNudges = tipsOn
        app.tips.markSeen(.miniWindowLinks)
      }
      app.preferences.enableNudges = true
      app.performBackendAction(.resetNudges)
      let (d, _) = try await ctx.shell()
      // Not made key: the test runs in the background, where another app is in front (the question and the tip don't
      // need the keys, and Done is clicked).
      let (_, linked, first) = try await ctx.externalMiniWindow(d, "/theme/blue.html", makeKey: false)
      ctx.onCleanup { if app.library.allTabs.contains(where: { $0 === linked }) { app.actions.removeTab(linked, canUndo: false) } }
      let tipID = "miniWindow.tip.\(linked.id.uuidString)"
      try await ctx.waitUntil("first link: its tip shows", timeout: 5) { E2EViewFrames.frame(tipID, in: first) != nil }
      // As an agent goes: a command on the page first (its marker stays up a moment after), then the question.
      let read = await dew(["js", "document.title", "--tab", linked.id.uuidString], env)
      ctx.expect(read.status == 0, "first link: an agent's command on its page", read.stderr)
      let linkedAsk = Task { Self.sendable(await dew(["ask-human", "Sign in to your account, then press Done", "--tab", linked.id.uuidString, "--timeout", "60"], env)) }
      _ = await ctx.poll(timeout: 5) { E2EViewFrames.frame("agent.question.done", in: first) != nil }
      await ctx.sleep(0.7)
      ctx.expect(E2EViewFrames.frame(tipID, in: first) == nil, "first link: its tip waits while the question is up")
      let firstDone = E2EViewFrames.frame("agent.question.done", in: first)
      let hit = firstDone.flatMap { first.contentView?.hitTest(NSPoint(x: $0.midX, y: $0.midY)) }
      ctx.expect(hit.map { sequence(first: $0, next: \.superview).contains { $0 is AgentQuestionBanner } } == true,
                 "first link: its banner's Done shows, nothing over it",
                 "Done \(firstDone.map { "\($0)" } ?? "none"), under it \(hit.map { "\(type(of: $0))" } ?? "none")")
      try await E2EWindowHelpers.captureBothAppearances(ctx, first, "agent-mini-ask-first-link")
      if let firstDone {
        await E2EInput.click(at: NSPoint(x: firstDone.midX, y: firstDone.midY), in: first)
      } else if let question = presence.question(on: linked.id) {
        presence.resolve(question.id, .withdrawn)
      }
      let linkedAnswer = await linkedAsk.value
      ctx.expect(linkedAnswer.status == 0 && linkedAnswer.answer == "done", "first link: Done answers it", "\(linkedAnswer.status) \(linkedAnswer.stderr)")
      let tipBack = await ctx.poll(timeout: 3) { E2EViewFrames.frame(tipID, in: first) != nil }
      ctx.expect(tipBack, "first link: its tip comes back once the question is answered")
    }

    // Keys typed into the banner's reply field go to the field, not to the mini-window's one-key shortcuts (D marks the
    // page done and closes the window): every letter, typed as the person types.
    s.test("agent: a reply typed into a question's banner in a mini-window reaches its field (every letter; no one-key shortcut fires, the window stays open)",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine, .foreground]) { [self] ctx in
      try requireOneAgentAcrossCommands(ctx)
      let page = try await cursorPage(ctx, "Mini reply", fixture: "/agent/point.html")
      let (app, tab, id, dew, env) = (page.app, page.tab, page.id, page.dew, page.env)
      app.effects.openMiniWindows(for: [tab])
      try await ctx.waitUntil("its mini-window", timeout: 5) { app.services.miniWindows.window(for: tab.id) != nil }
      let mini = try ctx.unwrap(app.services.miniWindows.window(for: tab.id), "the mini-window")
      ctx.onCleanup { if app.services.miniWindows.window(for: tab.id) != nil { app.effects.returnFromMiniWindow(tab) } }
      try await ctx.env.ensureForeground(mini)
      let asking = Task { () -> (status: Int32, stderr: String, reply: String?) in
        let r = await dew(["ask-human", "Which card did you pay with?", "--reply", "--tab", id, "--timeout", "60"], env)
        return (r.status, r.stderr, (r.json as? [String: Any])?["reply"] as? String)
      }
      ctx.onCleanup { if let question = AgentPresence.shared.question(on: tab.id) { AgentPresence.shared.resolve(question.id, .withdrawn) } }
      let field = try await settledFrame(ctx, "its reply field", "agent.question.reply", in: mini)
      await E2EInput.click(at: NSPoint(x: field.midX, y: field.midY), in: mini)
      await ctx.sleep(0.3)
      let text = "the quick brown fox jumps over the lazy dog"
      await E2EInput.type(text, in: mini)
      await ctx.sleep(0.5)
      ctx.expect(app.services.miniWindows.window(for: tab.id) === mini && mini.isVisible && app.library.tab(withID: tab.id) != nil,
                 "the mini-window stays open with its page")
      ctx.expect(AgentPresence.shared.question(on: tab.id) != nil, "the question is still up")
      let done = try await settledFrame(ctx, "its Done", "agent.question.done", in: mini)
      await E2EInput.click(at: NSPoint(x: done.midX, y: done.midY), in: mini)
      let answered = await asking.value
      ctx.expect(answered.status == 0 && answered.reply == text, "the reply reaches the agent as typed",
                 "\(answered.status) \(answered.reply ?? "none") \(answered.stderr)")
    }
  }
}
