#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

/// Which accessibility elements carry a container's id (explicit only: `--e2e=axids`; the app's container ids).
/// An id set on a container that isn't an element goes to the elements inside it, over their own ids (the toast stack,
/// `content.toastStack`); the app had such ids on plain views that are in no accessibility tree. Each state below is
/// built and, for each id, the run's log lists the elements an assistive app reads with it (role, words, children) and
/// every element inside the container's E2E frame (role, id, words), so two runs diff line for line. Nothing is checked
/// (a state that can't be built is logged and skipped). Read in-process through the accessibility API
/// (`AXUIElementCreateApplication(getpid())`), as the toast's test does: no Accessibility grant is needed for the app's
/// own elements.
final class AXContainerIDSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("axids", explicitOnly: true) { s in
      s.summary = "The elements that carry a container's accessibility id, per state (no checks)"
      s.test("pages: new page, title bar, error card, raccoon offer, trouble, slow page, popped out, HTML fullscreen",
             timeout: 300, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
        try await AXContainerIDsRun(ctx).pages()
      }
      s.test("prompts: sign in, open app, files", timeout: 120, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
        try await AXContainerIDsRun(ctx).prompts()
      }
      s.addTests(at: "dewAgent")
      s.test("mini-window: its tip", timeout: 120, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
        try await AXContainerIDsRun(ctx).miniWindowTip()
      }
      s.test("reports: a report's thread, its icon and the crash report's paperclip", timeout: 120, requires: [.shellDriver, .foreground]) { ctx in
        try await AXContainerIDsRun(ctx).reportThread()
      }
    }]
  }
}

@MainActor
final class AXContainerIDsRun {
  let ctx: E2EContext
  init(_ ctx: E2EContext) { self.ctx = ctx }

  // MARK: States

  func pages() async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    try await ctx.env.ensureForeground(w)
    let t = try await ctx.workspace(d, "AX ids", tree: [("a", []), ("b", [])], urls: [try ctx.fixture("/nav/a.html"), try ctx.fixture("/nav/b.html")])
    try await ctx.clickRow(d, w, t["a"])
    let browser = try await ctx.readyBrowser(d, w, t["a"])
    let tab = try ctx.unwrap(UUID(uuidString: t["a"]).flatMap(app.findTab), "page a")
    try await ctx.waitUntil("page a titled", timeout: 10) { tab.title == "Nav A" }
    await settle()
    dump("page", ids: [("topbar.titleBar", "topbar.titleBar")], in: w)

    await state("site settings") {
      NotificationCenter.default.post(name: TitlePill.showSiteSettings, object: tab.id)
      let (popover, _) = try await E2EWindowHelpers.frameInAnyWindow(ctx, "topbar.sitePreferences", timeout: 3)
      ctx.onCleanup { popover.orderOut(nil) }
      await settle()
      dump("site settings", ids: [("topbar.sitePreferences", "topbar.sitePreferences")], in: popover)
      await E2EInput.press(.escape, in: popover)
      await ctx.sleep(0.4)
      if popover.isVisible { await E2EInput.click(at: NSPoint(x: 300, y: 300), in: w) }
      await ctx.sleep(0.4)
    }

    await state("error card") {
      ctx.onCleanup { tab.liveState.loadState = .loaded(nil) }
      tab.liveState.loadState = .loaded(LoadError(code: -105, description: "ERR_NAME_NOT_RESOLVED", failedURL: nil))
      try await ctx.waitUntil("the card", timeout: 5) { E2EViewFrames.frame("content.errorPage", in: w) != nil }
      await settle()
      dump("error card", ids: [("content.errorPage", "content.errorPage")], in: w)
      tab.liveState.loadState = .loaded(RaccoonE2E.offline(ctx, app, tab))
      try await ctx.waitUntil("Play", timeout: 5) { E2EViewFrames.frame(RaccoonE2E.play, in: w) != nil }
      await settle()
      dump("offline card", ids: [("content.errorPage", "content.errorPage")], in: w)
    }

    await state("raccoon game") {
      let workspace = try ctx.unwrap(tab.workspace, "the page's workspace")
      ctx.onCleanup {
        RaccoonE2E.closeModal(app)
        tab.liveState.loadState = .loaded(nil)
        await RaccoonE2E.closeGamePages(d, workspace)
      }
      _ = try await RaccoonE2E.open(ctx, w)
      await settle()
      dump("raccoon game", ids: [("content.raccoonGame", "content.raccoonGame")], in: w)
      await RaccoonE2E.closeGamePages(d, workspace)
      tab.liveState.loadState = .loaded(nil)
      await d.e2eSelectTab(id: t["a"])
      await ctx.sleep(0.6)
    }

    await state("shelves") {
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      ctx.onCleanup { env.modals.dismiss() }
      env.modals.present(.shelves)
      try await ctx.waitUntil("Shelves open", timeout: 5) { env.modals.modal != nil }
      await settle()
      dump("shelves", ids: [("shelves.modal", nil)], in: w)
      env.modals.dismiss()
      await ctx.sleep(0.6)
    }

    if let makeAgents = PopoverGlassProbe.agentsPopover { await state("agents panel") {
      let content = try ctx.unwrap(w.contentView, "content view")
      let spot = DewPassthroughView(frame: NSRect(x: content.bounds.maxX - 360, y: content.bounds.maxY - 60, width: 24, height: 20))
      content.addSubview(spot)
      let agents = makeAgents()
      ctx.onCleanup {
        agents.close()
        spot.removeFromSuperview()
      }
      agents.show(relativeTo: spot.bounds, of: spot, preferredEdge: .minY)
      try await ctx.waitUntil("the agents panel opens", timeout: 3) {
        NSApp.windows.contains { $0 !== w && $0.isVisible && E2EViewFrames.frame("agents.panel", in: $0) != nil }
      }
      await settle()
      let panel = try ctx.unwrap(NSApp.windows.first { $0 !== w && $0.isVisible && E2EViewFrames.frame("agents.panel", in: $0) != nil }, "its window")
      dump("agents panel", ids: [("agents.panel", "agents.panel")], in: panel)
      agents.close()
      spot.removeFromSuperview()
    } }

    await state("trouble") {
      ctx.onCleanup { tab.liveState.trouble = nil }
      tab.liveState.trouble = .crashed(again: false)
      // (Its frame may not be tagged where it can be read: the card is read by its id, whatever the frame.)
      _ = await ctx.poll(timeout: 3) { E2EViewFrames.frame("content.pageTrouble.\(tab.id.uuidString)", in: w) != nil }
      await settle()
      dump("crashed", ids: [("content.pageTrouble", "content.pageTrouble.\(tab.id.uuidString)")], in: w)
      tab.liveState.trouble = nil
    }

    await state("slow page") {
      let live = tab.liveState
      ctx.onCleanup { live.slowPage = nil; live.navigationPendingSince = nil }
      let since = Date().addingTimeInterval(-25)
      live.navigationPendingSince = since
      live.slowPage = SlowPage.Record(since: since, url: URL(string: "https://slow.example"), inPage: true,
                                      documentGeneration: live.documentGeneration, browserGeneration: live.browserGeneration)
      _ = await ctx.poll(timeout: 5) { E2EViewFrames.frame("content.slowPage.\(tab.id.uuidString)", in: w) != nil }
      await settle()
      dump("slow page", ids: [("content.slowPage", "content.slowPage.\(tab.id.uuidString)")], in: w)
      live.slowPage = nil
      live.navigationPendingSince = nil
    }

    await state("popped out") {
      let live = tab.liveState
      ctx.onCleanup { live.miniWindowID = nil }
      live.miniWindowID = UUID()
      try await ctx.waitUntil("the placeholder", timeout: 5) {
        E2EViewFrames.frame("content.poppedOutPlaceholder.\(tab.id.uuidString)", in: w) != nil
      }
      await settle()
      dump("popped out", ids: [("content.poppedOutPlaceholder", "content.poppedOutPlaceholder.\(tab.id.uuidString)")], in: w)
      live.miniWindowID = nil
    }

    // The page in its full-screen window, and back: the page's view takes `htmlFullscreen` there, and its own id back
    // after (not the one kept in its pane). Loads the fullscreen fixture over page a.
    await state("html fullscreen") {
      ctx.onCleanup { if browser.state.isFullscreen { browser.exitFullscreen() } }
      ctx.log("PAGE VIEW before: id=\(Self.ids(of: browser.view))")
      let fw = try await ctx.enterHTMLFullscreen(d, w, t["a"], browser)
      await settle()
      dump("html fullscreen", ids: [("htmlFullscreen", nil)], in: fw)
      ctx.log("PAGE VIEW in full screen: id=\(Self.ids(of: browser.view))")
      // The full-screen window's own elements, read in-process (the app-wide walk may not reach its Space): which carry
      // the id, and what each carries once the page is back.
      let content = try ctx.unwrap(fw.contentView, "its content")
      let held = Self.inProcess(content).filter { $0.id == "htmlFullscreen" }
      ctx.log("IN-PROCESS htmlFullscreen in full screen: \(held.count) — \(held.map(\.kind).joined(separator: " · "))")
      browser.exitFullscreen()
      try await ctx.waitUntil("its window closes", timeout: 8) { !browser.state.isFullscreen && d.e2eHTMLFullscreenWindow(tabID: t["a"]) == nil }
      try await ctx.waitUntil("the page back in the browser window", timeout: 5) { browser.view.window === w }
      await settle()
      dump("html fullscreen, after", ids: [("htmlFullscreen", nil)], in: w)
      ctx.log("PAGE VIEW after: id=\(Self.ids(of: browser.view))")
      ctx.log("IN-PROCESS those after: \(held.map { "\($0.kind)=\(Self.identifier(of: $0.object))" }.joined(separator: " · "))")
      let window = try ctx.unwrap(w.contentView, "the window's content")
      ctx.log("IN-PROCESS htmlFullscreen in the window after: \(Self.inProcess(window).filter { $0.id == "htmlFullscreen" }.count)")
    }

    await state("new page") {
      let empty = await d.e2eCreateWorkspace(title: "AX ids empty \(Int.random(in: 100...999))")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: empty) }
      await d.e2eSelectWorkspace(id: empty)
      try await ctx.waitUntil("the new page's background", timeout: 5) { E2EViewFrames.frame("content.newPageBackground", in: w) != nil }
      await settle()
      dump("new page", ids: [("content.newPageBackground", "content.newPageBackground"), ("topbar.titleBar", "topbar.titleBar")], in: w)
    }
  }

  func prompts() async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    try await ctx.env.ensureForeground(w)
    let t = try await ctx.workspace(d, "AX ids prompts", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
    try await ctx.clickRow(d, w, t["a"])
    _ = try await ctx.readyBrowser(d, w, t["a"])
    let tabID = try ctx.unwrap(UUID(uuidString: t["a"]), "page a")
    ctx.onCleanup { _ = app.modals.take() }
    let cases: [(String, ModalPresenter.Modal)] = [
      ("modal.httpAuth", .httpAuth(StandInAuth())),
      ("modal.externalProtocol", .externalProtocol(StandInProtocol())),
      ("modal.fileAccess", .fileAccess(StandInFiles())),
    ]
    for (id, modal) in cases {
      await state(id) {
        app.modals.present(modal, for: tabID)
        try await ctx.waitUntil("\(id) up", timeout: 5) { app.modals.all.last?.id == modal.id }
        await settle()
        dump(id, ids: [(id, nil)], in: w)
        _ = app.modals.take()
        await ctx.sleep(0.6)
      }
    }
  }

  func miniWindowTip() async throws {
    let (d, _) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let tipsOn = app.preferences.enableNudges
    ctx.onCleanup {
      app.preferences.enableNudges = tipsOn
      app.tips.markSeen(.miniWindowLinks)
    }
    app.preferences.enableNudges = true
    app.performBackendAction(.resetNudges)
    let (_, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
    let id = tab.id.uuidString
    try await ctx.waitUntil("the tip shows", timeout: 3) { E2EViewFrames.frame("miniWindow.tip.\(id)", in: mini) != nil }
    await settle()
    dump("mini-window tip", ids: [("miniWindow.tip", "miniWindow.tip.\(id)")], in: mini)
  }

  /// A report with a crash report sent, its thread open (Help's Your reports): the dialog's icon and the paperclip.
  func reportThread() async throws {
    let (_, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    try await ctx.env.ensureForeground(w)
    let backend = try E2EDew.backend(ctx)
    try await E2EDew.resetMock(ctx)
    try await E2EDew.signIn(ctx, email: "axids@example.com", name: "AX ids")
    ctx.onCleanup { env.modals.dismiss() }
    let crash = DewReportAttachment(kind: .crash, name: "Dew-2026-11-26-101010.ips", text: "{\"app_name\":\"Dew\"}")
    let sent = try await backend.reports.send(DewReportSubmission(kind: .problem, text: "Pages go blank after my Mac wakes from sleep.",
                                                                  app: .init(version: "0.0.40 (43)", build: 43), mac: ReportDetails.current().mac,
                                                                  attachments: [crash]))
    await backend.reports.refresh()
    env.modals.present(.reports(code: sent.code))
    try await ctx.waitUntil("the thread", timeout: 8) { AXIDElement.walk().contains { $0.words.contains(sent.code) } }
    await settle()
    dump("report thread", ids: [("report.thread", nil)], in: w)
  }

  // MARK: Reading

  /// The accessibility id of a view, a cell or an element ("" for anything else).
  static func identifier(of object: Any) -> String {
    switch object {
    case let view as NSView: view.accessibilityIdentifier()
    case let cell as NSCell: cell.accessibilityIdentifier()
    case let element as NSAccessibilityElement: element.accessibilityIdentifier() ?? ""
    default: ""
    }
  }

  /// Every element under `root` as the app hands them out in-process (`accessibilityChildren()`, views and cells; an
  /// element of its own is a leaf, so a page's web tree is left out): each with its id and type.
  static func inProcess(_ root: NSView) -> [(object: AnyObject, id: String, kind: String)] {
    var out: [(object: AnyObject, id: String, kind: String)] = []
    func visit(_ child: Any, _ depth: Int) {
      guard depth < 40, out.count < 3000 else { return }
      out.append((child as AnyObject, identifier(of: child), "\(type(of: child))"))
      let children: [Any]
      switch child {
      case let view as NSView: children = view.accessibilityChildren() ?? []
      case let cell as NSCell: children = cell.accessibilityChildren() ?? []
      default: children = []
      }
      for next in children { visit(next, depth + 1) }
    }
    visit(root, 0)
    return out
  }

  /// A view's id and, below it, the ids of the views in it that are elements (the page's view: which one takes a
  /// container's id is the engine's).
  static func ids(of view: NSView) -> String {
    func inner(_ view: NSView, _ depth: Int) -> [String] {
      guard depth < 4 else { return [] }
      return view.subviews.flatMap { sub -> [String] in
        (sub.isAccessibilityElement() ? ["\(type(of: sub))=\(sub.accessibilityIdentifier())"] : []) + inner(sub, depth + 1)
      }
    }
    return ([view.accessibilityIdentifier()] + inner(view, 0)).joined(separator: " ")
  }

  func settle() async { await ctx.sleep(1.0) }

  /// A state built by `body`; one that fails is logged and the next goes on.
  func state(_ name: String, _ body: () async throws -> Void) async {
    do { try await body() } catch { ctx.log("STATE \(name): not built (\(error))") }
  }

  /// For each id: the elements carrying it, and the elements inside its container's E2E frame (`frameTag` in `window`).
  func dump(_ name: String, ids: [(id: String, frameTag: String?)], in window: NSWindow) {
    let all = AXIDElement.walk()
    ctx.log("STATE \(name): \(all.count) elements")
    for (id, tag) in ids {
      let carrying = all.filter { $0.id == id }
      ctx.log("ID \(id): \(carrying.count) — \(carrying.map(\.brief).joined(separator: " · "))")
      guard let tag, let rect = E2EViewFrames.frame(tag, in: window) else {
        if tag != nil { ctx.log("IN \(id): no frame \(tag ?? "")") }
        continue
      }
      let screen = window.convertToScreen(rect)
      let top = (NSScreen.screens.first?.frame.maxY ?? 0) - screen.maxY
      let region = CGRect(x: screen.minX, y: top, width: screen.width, height: screen.height).insetBy(dx: -1, dy: -1)
      let inside = all.filter { region.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) && $0.role != "AXWindow" }
      ctx.log("IN \(id) (\(inside.count)): \(inside.prefix(40).map { "\($0.brief) id=\($0.id ?? "-")" }.joined(separator: " · "))")
    }
  }
}

/// One element as an assistive app reads it.
@MainActor
private struct AXIDElement {
  var role: String
  var subrole: String?
  var id: String?
  var words: String
  var frame: CGRect
  var children: Int
  /// A button that takes VoiceOver's press (AXPress); nil for other roles.
  var presses: Bool?

  var brief: String {
    "\(subrole.map { "\(role)/\($0)" } ?? role) \"\(words)\"\(children > 0 ? " [\(children)]" : "")\(presses.map { $0 ? " +press" : " -press" } ?? "")"
  }

  /// Every element of this app's windows (not the menu bar, not a page's own tree).
  static func walk() -> [AXIDElement] {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    func frame(_ e: AXUIElement) -> CGRect {
      var point = CGPoint.zero, size = CGSize.zero
      if let p = attr(e, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID() { AXValueGetValue(p as! AXValue, .cgPoint, &point) }
      if let s = attr(e, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() { AXValueGetValue(s as! AXValue, .cgSize, &size) }
      return CGRect(origin: point, size: size)
    }
    var out: [AXIDElement] = []
    func visit(_ e: AXUIElement, _ depth: Int) {
      guard depth < 80, out.count < 6000 else { return }
      let role = attr(e, kAXRoleAttribute) as? String ?? "?"
      guard role != "AXMenuBar" else { return }
      let children = (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
      let words = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attr(e, $0) as? String }.filter { !$0.isEmpty }
      if depth > 0 {
        var presses: Bool?
        if role == kAXButtonRole as String {
          var names: CFArray?
          presses = AXUIElementCopyActionNames(e, &names) == .success && ((names as? [String]) ?? []).contains(kAXPressAction as String)
        }
        out.append(AXIDElement(role: role, subrole: attr(e, kAXSubroleAttribute) as? String, id: attr(e, kAXIdentifierAttribute) as? String,
                               words: String(words.joined(separator: " | ").prefix(60)), frame: frame(e), children: children.count,
                               presses: presses))
      }
      guard role != "AXWebArea" else { return }
      for child in children { visit(child, depth + 1) }
    }
    visit(AXUIElementCreateApplication(getpid()), 0)
    return out
  }
}

// MARK: - Stand-ins

@MainActor final class StandInAuth: HTTPAuthRequest {
  let origin = URL(string: "https://example.com")
  let realm = "Example"
  let isProxy = false
  func respond(username: String?, password: String?) {}
}

@MainActor final class StandInClientCertificate: ClientCertificateRequest {
  let host = "portal.example.com"
  let port = 443
  let isProxy = false
  let certificates = [Data([1]), Data([2])]
  private(set) var answers: [Int?] = []
  func respond(selectedIndex: Int?) { answers.append(selectedIndex) }
}

@MainActor final class StandInProtocol: ExternalProtocolRequest {
  let url = URL(string: "mailto:someone@example.com")!
  let origin = URL(string: "https://example.com")
  let userGesture = true
  func respond(open: Bool, remember: Bool) {}
}

@MainActor private final class StandInFiles: FileAccessQuestion {
  let kind = FileAccessQuestionKind.access
  let origin = URL(string: "https://example.com")
  let files = [FileAccessFile(path: "/Users/e2e/Project", name: "Project", isDirectory: true, access: .readwrite)]
  let isDirectory = true
  var onClose: (@MainActor () -> Void)?
  func respond(_ answer: FileAccessAnswer) {}
}

