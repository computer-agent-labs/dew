#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A hand test (13 Nov): after many panel presses and workspace switches, the sidebar's rows stopped answering the
/// pointer and clicks. Many docked show / hide presses (some reversed at once, some three in a row) mixed with
/// workspace switches, page changes and row clicks; then, settled with the sidebar shown, the pointer at a row must
/// meet its list and a click there must open its page. Explicit only; a busy Mac (several runs at once) brings the
/// fault out most.
final class SidebarAbuseSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("sidebar-abuse", explicitOnly: true) { s in
      s.summary = "Sidebar rows still take the pointer and clicks after many panel presses, switches and page changes."
      s.test("rows still answer the pointer and clicks after many presses, switches and page changes", timeout: 900,
             requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
        try await SidebarAbuse.run(ctx)
      }
    }]
  }
}

@MainActor
enum SidebarAbuse {
  static func run(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let content = try ctx.unwrap(w.contentView, "content view")
    let names = (1...24).map { "p\($0)" }
    let a = try await ctx.workspace(d, "Abuse A", tree: names.map { ($0, []) })
    let b = try await ctx.workspace(d, "Abuse B", tree: names.map { ($0, []) })
    let (floating, shown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
    ctx.onCleanup { app.setLeftPanel(showing: shown, floating: floating) }
    app.setLeftPanel(showing: true, floating: false)
    await ctx.sleep(1)
    let toggle = { (NSApp.delegate as? AppDelegate)?.toggleSidebar(nil) }
    let main = try ctx.unwrap(w as? MainWindow, "main window")
    // A click into the shown page, as a person goes back to reading between presses.
    func pageClick() async {
      var best: NSView?
      func walk(_ view: NSView) {
        if view is BrowserContainerView, view.bounds.width > (best?.bounds.width ?? 0) { best = view }
        for sub in view.subviews { walk(sub) }
      }
      walk(content)
      guard let card = best else { return }
      await E2EInput.click(at: card.convert(NSPoint(x: card.bounds.midX, y: card.bounds.midY), to: nil), in: w)
      await ctx.sleep(0.6)
    }
    await pageClick()
    var page = 0
    for i in 0..<60 {
      // Each round's first press waits for the shell to settle and the workspace switcher to go.
      for _ in 0..<60 where main.isShellMoving || app.sidebar.flashWorkspaceSwitcher || app.sidebar.showWorkspaceNumbers {
        await ctx.sleep(0.05)
      }
      toggle()
      let current = d.e2eCurrentWorkspaceID() == a.ws ? a : b
      switch i % 6 {
      case 0: await ctx.sleep(0.04); toggle()                                  // reversed at once
      case 1: await d.e2eSelectWorkspace(id: current.ws == a.ws ? b.ws : a.ws) // a switch right after
      case 2: page = (page + 1) % names.count; await d.e2eSelectTab(id: current.order[page])
      case 3:
        if app.layout.showLeftPanel, let f = d.e2eSidebarRowFrame(tabID: current.order[(page + 3) % names.count]) {
          await E2EInput.click(at: NSPoint(x: f.minX + min(70, f.width / 3), y: f.midY), in: w)
        }
      case 4: await ctx.sleep(0.05); toggle(); await ctx.sleep(0.05); toggle()  // three presses in a row
      default: await ctx.sleep(0.35)
      }
      await ctx.sleep(Double.random(in: 0.02...0.2))
    }
    if !app.layout.showLeftPanel { toggle() }
    await ctx.sleep(1.5)
    await pageClick()

    func chain(_ v: NSView?) -> String {
      v.map { sequence(first: $0, next: \.superview).prefix(6).map { String(describing: type(of: $0)) }.joined(separator: " < ") } ?? "nil"
    }
    let ws = d.e2eCurrentWorkspaceID() == a.ws ? a : b
    let rowID = ws.order[(page + 5) % names.count]
    let f = try ctx.unwrap(d.e2eSidebarRowFrame(tabID: rowID), "a sidebar row laid out to click")
    let p = NSPoint(x: f.minX + min(70, f.width / 3), y: f.midY)
    let v = content.hitTest(content.superview?.convert(p, from: nil) ?? p)
    let inList = v.map { sequence(first: $0, next: \.superview).contains { $0 is NSTableView } } ?? false
    ctx.log("the pointer at a row (\(NSStringFromPoint(p))) meets: \(chain(v))")
    ctx.expect(inList, "the pointer at a sidebar row meets its list (hover and clicks reach it)", chain(v))
    let clickedAt = CACurrentMediaTime()
    await E2EInput.click(at: p, in: w)
    for _ in 0..<100 where app.currentWorkspace?.primaryTab?.id.uuidString != rowID { await ctx.sleep(0.05) }
    let opened = app.currentWorkspace?.primaryTab?.id.uuidString == rowID
    ctx.log("the click on the row \(opened ? "opened its page after \(Int((CACurrentMediaTime() - clickedAt) * 1000)) ms" : "did not open its page in 5 s")")
    ctx.expect(opened, "a click on a sidebar row opens its page", "shown \(app.currentWorkspace?.primaryTab?.id.uuidString ?? "nil")")
  }
}
