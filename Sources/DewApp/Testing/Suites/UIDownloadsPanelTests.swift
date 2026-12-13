#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The right panel's Downloads (`DownloadsSide`): what its header and rows do. Its looks are the `downloads…` UI
/// snapshots'.
extension UISuites {
  func addDownloadsPanelTests(_ s: E2ESuite) {
    s.test("downloads panel: Clear all shows once a download is done and leaves a running one; a finished PDF's row opens it in Dew; "
           + "its ✕, and Extensions' and Ask Dew's, close the panel, which opens next on the side home", timeout: 60, requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      let (wasType, wasShowing) = (panel.sideViewType, panel.showing)
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-downloads-panel-\(UUID().uuidString.prefix(8))")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let file = folder.appendingPathComponent("Quarterly report.pdf")
      try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: file)
      let notes = folder.appendingPathComponent("Meeting notes.txt")
      try Data("notes\n".utf8).write(to: notes)
      let running = PanelTestDownload(name: "Design review.mov", destination: nil, state: .inProgress)
      let finished = PanelTestDownload(name: file.lastPathComponent, destination: file, state: .completed)
      let text = PanelTestDownload(name: notes.lastPathComponent, destination: notes, state: .completed)
      let effects = try ctx.unwrap(app.effects, "the window's effects")
      let (wasOpen, wasReveal) = (effects.openFileInApp, effects.revealFileInFinder)
      var openedInApp: [URL] = [], revealed: [URL] = []
      effects.openFileInApp = { openedInApp.append($0) }
      effects.revealFileInFinder = { revealed.append($0) }
      ctx.onCleanup {
        effects.openFileInApp = wasOpen
        effects.revealFileInFinder = wasReveal
        panel.showing = false
        panel.sideViewType = wasType
        if wasShowing { panel.showing = true }
        running.state = .cancelled
        app.downloads.entry(for: running)?.update(from: running)
        app.downloads.clearInactive()
        if let ws = app.currentWorkspace {
          for tab in ws.tabs where tab.url == file {
            app.closeTab(tab.id, source: .app, stackUndo: false, userInitiated: false, canUndo: false)
          }
        }
        try? FileManager.default.removeItem(at: folder)
      }
      app.downloads.start(running)
      panel.sideViewType = .downloadManager
      panel.showing = true
      _ = try await ctx.visibleControl("sideView.downloads.row.\(running.id)", in: w, "the running download's row")
      ctx.expect(E2EViewFrames.frame("sideView.downloads.clearAll", in: w) == nil, "no Clear all while nothing has finished")

      app.downloads.start(finished)
      _ = try await ctx.visibleControl("sideView.downloads.clearAll", in: w, "Clear all, once one has finished")
      let row = try await ctx.visibleControl("sideView.downloads.row.\(finished.id)", in: w, "the finished PDF's row")
      await ctx.sleep(0.3)
      _ = ctx.capture(w, "downloads-panel")

      try await ctx.step("at rest, VoiceOver has the finished row as a button with Show in Finder, the running one with Cancel") {
        let rows = UIScenarios.views(of: DownloadsSide.Row.self, in: w.contentView)
        let done = try ctx.unwrap(rows.first { $0.entry.id == finished.id }, "the finished row")
        let going = try ctx.unwrap(rows.first { $0.entry.id == running.id }, "the running row")
        ctx.expect(done.isAccessibilityElement() && done.accessibilityRole() == .button, "the finished row is a button")
        ctx.expect(done.accessibilityLabel()?.hasPrefix(file.lastPathComponent) == true,
                   "the finished row is named by its file: \(done.accessibilityLabel() ?? "nil")")
        ctx.expect(done.accessibilityCustomActions()?.map(\.name) == ["Show in Finder"],
                   "the finished row's actions: \(done.accessibilityCustomActions()?.map(\.name) ?? [])")
        ctx.expect(going.isAccessibilityElement(), "the running row is an element")
        ctx.expect(going.accessibilityCustomActions()?.map(\.name) == ["Cancel download"],
                   "the running row's actions: \(going.accessibilityCustomActions()?.map(\.name) ?? [])")
      }

      try await ctx.step("a click on the finished PDF's row opens it in a page") {
        await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
        try await ctx.waitUntil("the PDF in a page", timeout: 5) { app.currentWorkspace?.tabs.contains { $0.url == file } == true }
      }

      try await ctx.step("a click on a finished text file's row opens it in its Mac app, not Finder; its Show in Finder reveals it") {
        panel.sideViewType = .downloadManager
        panel.showing = true
        app.downloads.start(text)
        let row = try await ctx.visibleControl("sideView.downloads.row.\(text.id)", in: w, "the text file's row")
        await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: w)
        try await ctx.waitUntil("the text file opened in its app", timeout: 3) { openedInApp == [notes] }
        ctx.expect(revealed.isEmpty, "the row's click doesn't show it in Finder: \(revealed)")
        ctx.expect(app.currentWorkspace?.tabs.contains { $0.url == notes } != true, "nor opens it in a page")
        let rows = UIScenarios.views(of: DownloadsSide.Row.self, in: w.contentView)
        let textRow = try ctx.unwrap(rows.first { $0.entry.id == text.id }, "the text file's row view")
        let show = try ctx.unwrap(textRow.accessibilityCustomActions()?.first { $0.name == "Show in Finder" }, "its Show in Finder")
        ctx.expect(show.handler?() == true, "Show in Finder runs")
        ctx.expect(revealed == [notes] && openedInApp == [notes], "Show in Finder reveals it and opens nothing: \(revealed), \(openedInApp)")
      }

      try await ctx.step("Clear all clears the finished ones, keeps the running one, and goes") {
        panel.sideViewType = .downloadManager
        panel.showing = true
        let clear = try await ctx.visibleControl("sideView.downloads.clearAll", in: w, "Clear all")
        await E2EInput.click(at: NSPoint(x: clear.midX, y: clear.midY), in: w)
        try await ctx.waitUntil("only the running one left", timeout: 3) { app.downloads.entries.map(\.id) == [running.id] }
        try await ctx.waitUntil("Clear all gone", timeout: 3) { E2EViewFrames.frame("sideView.downloads.clearAll", in: w) == nil }
      }

      /// A click on a side view's ✕ closes the panel showing that view all the way out (sampled each frame: no side home
      /// swapped in while it slides), and the panel's own toggle opens it next on the side home.
      @MainActor func closesToHome(_ anchor: String, _ name: String, shows: @escaping @MainActor () -> Bool) async throws {
        try await ctx.waitUntil("\(name) shown", timeout: 5) { panel.showing && shows() }
        await ctx.sleep(0.4)
        let close = try await ctx.visibleControl(anchor, in: w, "\(name)'s ✕")
        await E2EInput.click(at: NSPoint(x: close.midX, y: close.midY), in: w)
        try await ctx.waitUntil("the panel closing", timeout: 3) { !panel.isShowingOrOpening }
        let home = { UIScenarios.views(of: SplitHome.self, in: w.contentView).contains { !$0.isHiddenOrHasHiddenAncestor } }
        var frames = 0
        let start = CACurrentMediaTime()
        while shows(), CACurrentMediaTime() - start < 2 {
          ctx.expect(!home(), "\(name): no side home while the panel slides out (frame \(frames))")
          frames += 1
          await ctx.sleep(1.0 / 120)
        }
        ctx.log("\(name): shown for \(frames) samples as the panel slid out")
        ctx.expect(!shows(), "\(name): gone once the panel closed")
        panel.toggleShowing()
        try await ctx.waitUntil("\(name): the panel opens next on the side home", timeout: 3) {
          panel.showing && panel.sideViewType == .home && home()
        }
      }

      try await ctx.step("Downloads' ✕ closes the panel, which opens next on the side home") {
        panel.sideViewType = .downloadManager
        panel.showing = true
        try await closesToHome("sideView.downloads.close", "Downloads") {
          panel.sideViewType == .downloadManager
            && UIScenarios.views(of: DownloadsSide.self, in: w.contentView).contains { !$0.isHiddenOrHasHiddenAncestor }
        }
      }

      try await ctx.step("Extensions' ✕ does the same; Extensions opened straight from its command still shows Extensions") {
        panel.showing = false
        app.toggleSideView(.extensions)
        try await closesToHome("extensions.close", "Extensions") {
          panel.sideViewType == .extensions
            && UIScenarios.views(of: ExtensionsManager.self, in: w.contentView).contains { !$0.isHiddenOrHasHiddenAncestor }
        }
        panel.showing = false
        app.toggleSideView(.extensions)
        try await ctx.waitUntil("Extensions, straight from its command", timeout: 3) { panel.showing && panel.sideViewType == .extensions }
      }

      try await ctx.step("Ask Dew's ✕ does the same; Ask Dew opened straight from its command still shows Ask Dew") {
        panel.showing = false
        app.toggleSideView(.assistant)
        // Dew Agent's chat header, or Ask Dew's own panel in a build without Dew Agent.
        var anchor = ""
        try await ctx.waitUntil("Ask Dew's ✕ on screen", timeout: 5) {
          anchor = ["dewAgent.chat.close", "askDew.close"].first { E2EViewFrames.frame($0, in: w) != nil } ?? ""
          return !anchor.isEmpty
        }
        let close = anchor
        try await closesToHome(close, "Ask Dew") {
          panel.sideViewType == .assistant && E2EViewFrames.taggedView(close, in: w)?.isHiddenOrHasHiddenAncestor == false
        }
        panel.showing = false
        app.toggleSideView(.assistant)
        try await ctx.waitUntil("Ask Dew, straight from its command", timeout: 3) { panel.showing && panel.sideViewType == .assistant }
        panel.showing = false
      }

      // Last: in a 2x run it moves the window to the host's Retina screen.
      try await ctx.step("the ✕ (Downloads, Extensions, Ask Dew without Dew Agent) centered on the title in the right panel's "
                         + "headers at 200, 300 and 420 pt") {
        // A finished one again, so Downloads shows Clear all on Back's line.
        app.downloads.start(text)
        try await Self.checkBackCentered(ctx, app: app, in: w)
      }
    }
  }
}

extension UISuites {
  // lint: spelling-ok the captures' names, which baselines look up
  /// The ✕ (Downloads, Extensions, Ask Dew; `SidePanelHeader.chatCloseFrame`) or Back (‹, or "‹ Back") beside the title in
  /// each right panel header: its middle (the ✕'s box, the chevron's ink, or Back's words' capitals) on the middle of the
  /// title's capitals, the ✕s of all three at one place in from the panel's edge, and Clear all's and "+"'s on the same
  /// line, at the
  /// panel's least, usual and a wide width (Downloads stops at its 22 % of the window); each header captured in light and
  /// dark (`back-centred-<panel>-<width>-<look>`, its panel's frame in the window logged for cropping). Ask Dew's plain
  /// panel (`AskDewPanel`, a build without Dew Agent) stands in Extensions' place for its turn. In a 2x run the window
  /// goes to the Retina screen first (`PixelScreen.moveToTwoX`).
  @MainActor
  static func checkBackCentered(_ ctx: E2EContext, app: AppState, in w: NSWindow) async throws {
    try await PixelScreen.moveToTwoX(w, ctx)
    // lint: spelling-ok an E2E capture or suite name, which baselines and briefs look up
    ctx.log("back-centred: backing scale \(w.backingScaleFactor)")
    let panel = app.rightPanel
    let (wasWidth, wasScheme) = (panel.width, app.preferences.colorScheme)
    defer {
      app.preferences.colorScheme = wasScheme
      app.updatePalette()
      panel.width = wasWidth
    }
    /// The shown header's ✕ or Back, its title (the label beside it reading `title`) and the controls on the title's
    /// line (Downloads' Clear all, Extensions' "+"), in the window: each one's middle, up from the window's bottom.
    func centers(_ title: String) -> BackCenters? {
      let backs: [(NSView, CGFloat)] = UIScenarios.views(of: DewCloseButton.self, in: w.contentView).map { ($0, DewCloseButton.side / 2) }
      for (back, backMiddle) in backs where !back.isHiddenOrHasHiddenAncestor && back.bounds.width > 0 {
        guard let host = back.superview,
              let label = host.subviews.compactMap({ $0 as? NSTextField }).first(where: { $0.stringValue == title && !$0.isHidden })
        else { continue }
        // Up from the window's bottom: the top less the middle's depth.
        func line(_ view: NSView, _ middle: CGFloat) -> CGFloat { view.convert(view.bounds, to: nil).maxY - middle }
        let titleMiddle = label.firstBaselineOffsetFromTop - (label.font?.capHeight ?? 0) / 2
        var others: [(String, CGFloat)] = []
        for view in host.subviews where !view.isHidden {
          if let words = view as? BasicButton, let middle = words.capitalsMiddle { others.append(("Clear all", line(words, middle))) }
          if let glyph = view as? ModalGlyphButton, glyph.symbol == "plus" { others.append(("+", line(glyph, glyph.inkMiddle))) }
        }
        return BackCenters(back: line(back, backMiddle), title: line(label, titleMiddle), others: others,
                       panel: host.convert(host.bounds, to: nil), titleFrame: label.convert(label.bounds, to: nil), backView: back)
      }
      return nil
    }
    // Light and dark with a capture each in a shots run (`E2EShots`); otherwise the look the run has, no capture.
    let looks: [(String, ColorSchemeSetting?)] = E2EShots.enabled ? [("light", .light), ("dark", .dark)] : [("as is", nil)]
    /// Each header's ✕, in from its panel's leading edge, at the width being checked.
    var closeInsets: [String: CGFloat] = [:]
    func check(_ name: String, _ title: String, width: CGFloat) async throws {
      for (look, scheme) in looks {
        if let scheme {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          await ctx.sleep(0.4)
        }
        let found = centers(title)
        ctx.expect(found != nil, "\(name)'s Back and title found at \(Int(width)) (\(look))")
        guard let found else { continue }
        ctx.expect(abs(found.back - found.title) < 0.5, "\(name): Back centered on the title at \(Int(width)) (\(look))",
                   "\(found.back) / \(found.title)")
        for (other, middle) in found.others {
          ctx.expect(abs(middle - found.title) < 0.5, "\(name): \(other) centered on the title at \(Int(width)) (\(look))", "\(middle) / \(found.title)")
        }
        // No two controls on the title's line closer than 8 pt (Extensions' ⓘ and "+"; design rule S2).
        let row = found.backView.superview?.subviews.filter { !$0.isHidden && $0.frame.height > 0 && abs($0.frame.midY - found.backView.frame.midY) < 12 }
          .sorted { $0.frame.minX < $1.frame.minX } ?? []
        for (a, b) in zip(row, row.dropFirst()) where !(a is NSTextField) && !(b is NSTextField) {
          ctx.expect(b.frame.minX - a.frame.maxX >= 8, "\(name): \(type(of: a)) and \(type(of: b)) apart at \(Int(width))", "\(a.frame) / \(b.frame)")
        }
        let closes = found.backView is DewCloseButton
        ctx.expect(closes, "\(name): a ✕ at the title's start")
        closeInsets[name] = found.backView.convert(found.backView.bounds, to: nil).minX - found.panel.minX
        if closes {
          ctx.expect(found.backView.bounds.height >= SidePanelHeader.listIconsHeight && found.backView.bounds.width >= SidePanelHeader.listIconsHeight,
                     "\(name): its target no smaller than the header's icon buttons", "\(found.backView.bounds.size)")
          ctx.expect(found.backView.accessibilityLabel() == "Close", "\(name): \"Close\" to VoiceOver")
        }
        // lint: spelling-ok an E2E capture or suite name, which baselines and briefs look up
        ctx.log("back-centred-\(name)-\(Int(width))-\(look): panel \(found.panel), Back's line \(found.back), the title's \(found.title), "
                + "others \(found.others.map { "\($0.0) \($0.1)" }), title frame \(found.titleFrame), Back frame "
                + "\(found.backView.convert(found.backView.bounds, to: nil))")
        // lint: spelling-ok an E2E capture or suite name, which baselines and briefs look up
        if scheme != nil { _ = ctx.capture(w, "back-centred-\(name)-\(Int(width))-\(look)") }
      }
    }
    for width in [RightPanelState.minWidth, 300, 420] {
      panel.width = width
      panel.sideViewType = .downloadManager
      panel.showing = true
      await ctx.sleep(0.6)
      try await check("downloads", "Downloads", width: width)

      panel.sideViewType = .extensions
      await ctx.sleep(0.6)
      try await check("extensions", "Extensions", width: width)

      // Ask Dew's plain panel in Extensions' place, at its frame (Ask Dew's share of the window is Extensions').
      let extensions = try ctx.unwrap(UIScenarios.views(of: ExtensionsManager.self, in: w.contentView).first { !$0.isHiddenOrHasHiddenAncestor },
                                      "the Extensions panel")
      let host = try ctx.unwrap(extensions.superview, "its slot")
      let askDew = AskDewPanel(app: app)
      askDew.frame = extensions.frame
      extensions.isHidden = true
      host.addSubview(askDew)
      askDew.layoutSubtreeIfNeeded()
      defer {
        askDew.removeFromSuperview()
        extensions.isHidden = false
      }
      try await check("askdew", "Ask Dew", width: width)
      ctx.expect(Set(closeInsets.values).count == 1, "the ✕ at one place in every header at \(Int(width))", "\(closeInsets)")
      closeInsets = [:]
    }
  }
}

/// A right panel header's middles, up from the window's bottom (`checkBackCentered`).
@MainActor
private struct BackCenters {
  var back: CGFloat
  var title: CGFloat
  var others: [(String, CGFloat)]
  var panel: NSRect
  var titleFrame: NSRect
  var backView: NSView
}

/// A download the test sets itself (no page, no engine).
@MainActor
private final class PanelTestDownload: DownloadItem {
  let id = Int.random(in: 1_000_000...9_000_000)
  let url: URL? = URL(string: "https://example.com/e2e-downloads-panel")
  let suggestedFilename: String
  let destination: URL?
  var receivedBytes: Int64 = 300_000_000
  let totalBytes: Int64 = 800_000_000
  var state: DownloadState
  let mimeType = "application/octet-stream"
  let originatingBrowser: BrowserID? = nil
  let danger: DownloadDanger = .none

  init(name: String, destination: URL?, state: DownloadState) {
    suggestedFilename = name
    self.destination = destination
    self.state = state
  }

  func cancel() { state = .cancelled }
  func pause() {}
  func resume() {}
  func keepDangerous() -> Bool { false }
}
