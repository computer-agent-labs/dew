#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// "This page's project", against a real server: `python3 -m http.server` run from a
/// project folder made for the test (a `package.json`, a `.git`, a page titled as a Vite template). The title pill's
/// project button names it, its card opens, the page reads as the project, the refused page names it once the server
/// stops and loads by itself when it's back, and Settings' switch turns all of it off.
extension UISuites {
  func addLocalProjectTests(_ s: E2ESuite) {
    s.test("local projects: a local page's project button names the folder serving it and opens its card, a dev template's title reads as the project, the refused page names it and loads by itself when the server is back, and the switch turns it off",
           timeout: 180, requires: [.shellDriver, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let wasOn = app.preferences.localProjects
      app.setBoolPreference(.localProjects, true)
      ctx.onCleanup { app.setBoolPreference(.localProjects, wasOn) }

      // The project: a folder with its files in the home folder (as people keep them: "~/…" on the card), outside the
      // folders macOS guards.
      let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("dew-e2e-\(UUID().uuidString.prefix(6).lowercased())")
      let folder = base.appendingPathComponent("storefront", isDirectory: true)
      try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
      ctx.onCleanup { try? FileManager.default.removeItem(at: base) }
      // No dev script: Dew can't start it (that's the dev servers spec), so the refused page offers its terminal.
      try #"{"name": "storefront"}"#.write(to: folder.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
      try "ref: refs/heads/cart-drawer\n".write(to: folder.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
      try "[remote \"origin\"]\n\turl = git@github.com:northwind/storefront.git\n".write(to: folder.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
      try "<!doctype html><title>Vite + React + TS</title><h1 style='font:600 32px -apple-system;margin:48px'>Northwind Coffee</h1>"
        .write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)

      // Its server, on a free port.
      let port = try ctx.unwrap(Self.freePort(), "a free port")
      var server: Process?
      @MainActor func startServer() async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1"]
        p.currentDirectoryURL = folder
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        server = p
        try await ctx.waitUntil("the server listens on \(port)", timeout: 20, poll: 0.2) { PortProbe.isListening(port: port) }
      }
      @MainActor func stopServer() async throws {
        server?.terminate()
        server?.waitUntilExit()
        server = nil
        try await ctx.waitUntil("the server stopped", timeout: 10, poll: 0.2) { !PortProbe.isListening(port: port) }
      }
      ctx.onCleanup { server?.terminate() }
      try await startServer()

      let url = try ctx.unwrap(URL(string: "http://localhost:\(port)/"), "url")
      let t = try await ctx.workspace(d, "Local", tree: [("page", [])], urls: [url])
      let id = try ctx.unwrap(t["page"], "page")
      try await ctx.clickRow(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "tab")

      // Found: the folder, its branch, the tool and the command, and the page's name.
      try await ctx.waitUntil("Dew finds the project serving the page", timeout: 15) { app.localProjects.found(for: tab.url) != nil }
      let found = try ctx.unwrap(app.localProjects.found(for: tab.url), "found")
      ctx.expect(found.project.name == "storefront", "named from package.json", found.project.name)
      ctx.expect(found.project.folder.path == folder.resolvingSymlinksInPath().path, "the server's folder", found.project.folder.path)
      ctx.expect(found.project.branch == "cart-drawer", "its branch, from .git/HEAD", "\(found.project.branch ?? "none")")
      ctx.expect(found.project.repository?.absoluteString == "https://github.com/northwind/storefront", "its repository",
                 "\(found.project.repository?.absoluteString ?? "none")")
      ctx.expect(found.tool.contains("http.server"), "the tool serving it", found.tool)
      ctx.expect(found.command?.contains("http.server") == true, "the command that starts it", "\(found.command ?? "none")")
      ctx.expect(!found.allInterfaces, "bound to loopback only: no Open on your phone")
      try await ctx.waitUntil("the template's title reads as the project", timeout: 5) { tab.drawnTitle == "storefront" }
      ctx.expect(tab.title == "Vite + React + TS", "the page's own title is untouched", "\(tab.title ?? "")")
      ctx.expect(tab.userFacingTitle == "Vite + React + TS" && tab.titleForTabRow == "Vite + React + TS",
                 "what AI features read keeps the page's own title", "\(tab.titleForTabRow)")

      // The project button in the title pill, and its card.
      let chip = try await ctx.visibleControl("topbar.localProject", in: w, "project button")
      ctx.capture(w, "local-project-page")
      await E2EInput.click(at: NSPoint(x: chip.midX, y: chip.midY), in: w)
      let card = try await E2EWindowHelpers.frameInAnyWindow(ctx, "localProject.card", timeout: 5)
      ctx.expect(card.frame.width > 300, "the card opens under the button", "\(card.frame)")
      ctx.expect(E2EViewFrames.frame("localProject.finder", in: card.window) != nil, "the card offers Finder")
      ctx.expect(E2EViewFrames.frame("localProject.terminal", in: card.window) != nil, "the card offers a terminal")
      try await self.windowAtRest(ctx, "the card settled", in: card.window)
      ctx.capture(card.window, "local-project-card")
      ctx.capture(w, "local-project-card-window")
      await E2EInput.click(at: NSPoint(x: chip.midX, y: chip.midY), in: w)
      try await ctx.waitUntil("the card closes", timeout: 3) {
        !NSApp.windows.contains { $0.isVisible && E2EViewFrames.frame("localProject.card", in: $0) != nil }
      }

      // Remembered for the refused page.
      let remembered = try ctx.unwrap(app.localProjects.remembered(for: url), "remembered")
      ctx.expect(remembered.name == "storefront" && remembered.command?.contains("http.server") == true, "the port's project is remembered")

      // The server stops: the page names the project, offers its terminal and command, and comes back by itself.
      try await stopServer()
      app.runtime.reload(tab)
      try await ctx.waitUntil("the reload is refused", timeout: 15) {
        tab.liveState.loadState.error?.code == ErrorPageContent.NetError.connectionRefused
      }
      _ = try await ctx.visibleControl("content.errorPage.openTerminal", in: w, "Open in Terminal")
      _ = try await ctx.visibleControl("content.errorPage.copyCommand", in: w, "Copy command")
      try await self.windowAtRest(ctx, "the refused page settled", in: w)
      ctx.capture(w, "local-project-refused")
      // The button says so, and keeps saying so after a fresh look (more than 3 s on, then a click looks again).
      @MainActor func notRunning() -> Bool {
        if case .notRunning? = app.localProjects.state(for: tab.url)?.state { return true }
        return false
      }
      try await ctx.waitUntil("the button says the project isn't running", timeout: 3) { notRunning() }
      ctx.expect(tab.drawnTitle == "storefront", "the row keeps the project's name on the refused page", "\(tab.drawnTitle ?? "")")
      // Past the 3 s a look stays fresh (`LocalProjects.freshFor`): it says so all the while.
      _ = await ctx.poll(timeout: 3.5) { !notRunning() }
      let stopped = try await ctx.visibleControl("topbar.localProject", in: w, "project button while stopped")
      await E2EInput.click(at: NSPoint(x: stopped.midX, y: stopped.midY), in: w)
      let stoppedCard = try await E2EWindowHelpers.frameInAnyWindow(ctx, "localProject.notRunning.terminal", timeout: 5)
      ctx.expect(E2EViewFrames.frame("localProject.notRunning.copy", in: stoppedCard.window) != nil, "the card offers the command")
      _ = await ctx.poll(timeout: 1) { !notRunning() }
      if case .notRunning? = app.localProjects.state(for: tab.url)?.state {} else {
        ctx.expect(false, "a fresh look keeps it not running", "\(String(describing: app.localProjects.state(for: tab.url)?.state))")
      }
      ctx.expect(E2EViewFrames.frame("topbar.localProject", in: w) != nil, "the button stays")
      ctx.capture(stoppedCard.window, "local-project-not-running-card")
      await E2EInput.click(at: NSPoint(x: stopped.midX, y: stopped.midY), in: w)
      try await ctx.waitUntil("the card closes", timeout: 3) {
        !NSApp.windows.contains { $0.isVisible && E2EViewFrames.frame("localProject.notRunning.terminal", in: $0) != nil }
      }
      ctx.expect(app.localProjects.portChecks > 0, "the refused page checks its port", "\(app.localProjects.portChecks)")
      try await startServer()
      try await ctx.waitUntil("the page loads by itself once the port answers", timeout: 12) {
        tab.liveState.loadState == .loaded(nil) && tab.title == "Vite + React + TS"
      }
      // Back within seconds of the refused look: found again, not stuck on "not running".
      try await ctx.waitUntil("the project is found again once the page is back", timeout: 8) {
        app.localProjects.found(for: tab.url) != nil
      }
      ctx.expect(E2EViewFrames.frame("topbar.localProject", in: w) != nil, "the button is back to the project's name")

      // Off: no button, the page's own title, nothing kept.
      app.setBoolPreference(.localProjects, false)
      try await ctx.waitUntil("the button goes", timeout: 3) { E2EViewFrames.frame("topbar.localProject", in: w) == nil }
      ctx.expect(tab.drawnTitle == "Vite + React + TS", "the page's own title again", "\(tab.drawnTitle ?? "")")
      ctx.expect(app.localProjects.memory.projects.isEmpty, "what Dew kept is forgotten")

      // Off, a stopped local page is Dew's usual page: Try Again, none of the project's wording,
      // no port check (the page stays refused after the server is back, until the usual retries or the person).
      try await stopServer()
      app.runtime.reload(tab)
      try await ctx.waitUntil("the reload is refused", timeout: 15) {
        tab.liveState.loadState.error?.code == ErrorPageContent.NetError.connectionRefused
      }
      _ = try await ctx.visibleControl("content.errorPage.action", in: w, "Try Again")
      ctx.expect(E2EViewFrames.frame("content.errorPage.openTerminal", in: w) == nil, "no Open in Terminal with the switch off")
      ctx.expect(app.localProjects.state(for: tab.url) == nil, "no project state with the switch off")
      let checks = app.localProjects.portChecks
      // The port watch would check each second: 2.5 s of none.
      _ = await ctx.poll(timeout: 2.5) { app.localProjects.portChecks != checks }
      ctx.expect(app.localProjects.portChecks == checks, "no port check with the switch off", "\(app.localProjects.portChecks - checks) made")
      try await startServer()
      ctx.capture(w, "local-project-refused-switch-off")
    }

    // The card toggles the QR under `withAppAnimation`, so it fades in and out (a rebuild that snaps fails
    // `expectMotion`). The closing is captured for comparison only (nothing below the QR moves).
    s.test("local projects: Open on your phone fades the card's QR in and out",
           timeout: 90, requires: [.shellDriver, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let wasOn = app.preferences.localProjects
      app.setBoolPreference(.localProjects, true)
      ctx.onCleanup { app.setBoolPreference(.localProjects, wasOn) }
      // The phone row needs a network address: a Mac with none has nothing to show (skipped, not failed).
      guard ProjectApps.networkAddress() != nil else { try ctx.skip("this Mac has no network address for the phone row") }
      let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("dew-e2e-\(UUID().uuidString.prefix(6).lowercased())")
      let folder = base.appendingPathComponent("storefront", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      ctx.onCleanup { try? FileManager.default.removeItem(at: base) }
      try #"{"name": "storefront"}"#.write(to: folder.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
      try "<!doctype html><title>Storefront</title><h1>Northwind Coffee</h1>".write(to: folder.appendingPathComponent("index.html"),
                                                                                  atomically: true, encoding: .utf8)
      // Every interface, as `vite --host` serves: the card offers the phone.
      let port = try ctx.unwrap(Self.freePort(), "a free port")
      let server = Process()
      server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
      server.arguments = ["-m", "http.server", String(port), "--bind", "0.0.0.0"]
      server.currentDirectoryURL = folder
      server.standardOutput = FileHandle.nullDevice
      server.standardError = FileHandle.nullDevice
      try server.run()
      ctx.onCleanup { server.terminate() }
      try await ctx.waitUntil("the server listens on \(port)", timeout: 20, poll: 0.2) { PortProbe.isListening(port: port) }

      let url = try ctx.unwrap(URL(string: "http://localhost:\(port)/"), "url")
      let t = try await ctx.workspace(d, "Phone", tree: [("page", [])], urls: [url])
      let id = try ctx.unwrap(t["page"], "page")
      try await ctx.clickRow(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "tab")
      try await ctx.waitUntil("Dew finds the project serving the page", timeout: 15) { app.localProjects.found(for: tab.url) != nil }
      ctx.expect(app.localProjects.found(for: tab.url)?.allInterfaces == true, "served on every interface")

      let chip = try await ctx.visibleControl("topbar.localProject", in: w, "project button")
      await E2EInput.click(at: NSPoint(x: chip.midX, y: chip.midY), in: w)
      let phone = try await E2EWindowHelpers.frameInAnyWindow(ctx, "localProject.phone", timeout: 5)
      let card = phone.window
      @MainActor func cardAtRest(_ what: String) async throws {
        try await ctx.waitUntilSteady(what, timeout: 3) {
          card.contentView.map { Self.layersAtRest(in: $0) } == true ? card.frame : nil
        }
      }
      try await cardAtRest("the card settled")
      ctx.expect(E2EViewFrames.frame("localProject.qr", in: card) == nil, "no QR until asked")
      let closed = card.frame.height
      try await ctx.expectMotion(card, "pixel/local-projects/card/qr-open", of: "localProject.qr", "the QR's appearing", fade: .appears) {
        await E2EInput.click(at: NSPoint(x: phone.frame.midX, y: phone.frame.midY), in: card)
      }
      try await cardAtRest("the card at its height with the QR")
      ctx.expect(card.frame.height > closed + 140, "the card grew by the QR", "\(closed) → \(card.frame.height)")
      ctx.capture(card, "local-project-card-qr")
      let row = try ctx.unwrap(E2EViewFrames.frame("localProject.phone", in: card), "the phone row")
      try await ctx.captureMotion(card, "pixel/local-projects/card/qr-close", appearance: "light", frames: [0, 15, 30, 45, 60, 90, 120, 150, 200, 300]) {
        await E2EInput.click(at: NSPoint(x: row.midX, y: row.midY), in: card)
      }
      try await cardAtRest("the card back at its height")
      ctx.expect(E2EViewFrames.frame("localProject.qr", in: card) == nil, "the QR goes on a second click")
      ctx.expect(abs(card.frame.height - closed) < 1, "the card is back to its height", "\(closed) → \(card.frame.height)")
    }

    // In a narrower and narrower window (three pinned extensions in the row) the project button goes to its icon, then
    // into the title's "…" overflow, and the title keeps its least: the page's title is never unreadable while the
    // project button still shows. Its card still opens from the "…" it folded into.
    s.test("local projects: in a narrow window the project button goes to its icon and then into the title's … before the title is squeezed",
           timeout: 120, requires: [.shellDriver, .realEngine, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let panel = app.rightPanel
      // The side page's width as the person keeps it (`savedWidth`, kept while it's closed too): the test sets it to 300,
      // which the next side page would open at.
      let (wasOn, frameBefore, wasShowing, wasWidth) = (app.preferences.localProjects, w.frame, panel.showing, panel.savedWidth)
      app.setBoolPreference(.localProjects, true)
      ctx.onCleanup {
        app.setBoolPreference(.localProjects, wasOn)
        w.setFrame(frameBefore, display: true)
        panel.width = wasWidth
        if panel.isShowingOrOpening != wasShowing { app.toggleSplitScreen() }
      }
      let url = try await Self.serveProject(ctx, branch: "cart-drawer-redesign", title: "Northwind Coffee: order history")
      let t = try await ctx.workspace(d, "Local narrow", tree: [("page", [])], urls: [url])
      let id = try ctx.unwrap(t["page"], "page")
      try await ctx.clickRow(d, w, id)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "tab")
      try await ctx.waitUntil("Dew finds the project serving the page", timeout: 15) { app.localProjects.found(for: tab.url) != nil }
      try await ctx.waitUntil("the page's title", timeout: 10) { tab.drawnTitle == "Northwind Coffee: order history" }
      _ = try await ctx.visibleControl("topbar.localProject", in: w, "project button")
      // A side page beside it (the main card narrower still as the window narrows).
      let workspace = try ctx.unwrap(tab.workspace, "workspace")
      // Three pinned extensions in its row: inline, they keep the title no less room (the project button folds first).
      let model = try ctx.unwrap(app.extensions?.model, "extensions")
      let made = [try await ctx.probeExtension(),
                  try await UISuites.madeExtension(ctx, name: "Reading List", symbol: "bookmark.fill", color: .systemOrange),
                  try await UISuites.madeExtension(ctx, name: "Night Owl", symbol: "moon.fill", color: .systemPurple)]
      for info in made {
        try await ctx.waitUntil("Dew lists \(info.name)", timeout: 10) { model.installed.contains { $0.id == info.id } }
        model.setPinned(info.id, in: workspace.id, pinned: true)
      }
      ctx.onCleanup { for info in made { model.setPinned(info.id, in: workspace.id, pinned: false) } }
      // Its page is served from this checkout (a git work tree too): the side page's pill has a project button of its own.
      let sidePage = try ctx.unwrap(app.actions.createTab(in: workspace, url: try ctx.fixture("/nav/a.html"), switchToTab: true,
                                                          displayInSideView: true), "side page")
      try await ctx.waitUntil("the split screen shows", timeout: 10) { panel.showing }
      try await ctx.waitUntil("the side page's project", timeout: 15) { app.localProjects.found(for: sidePage.url) != nil }
      let sideWords = ceil(((sidePage.drawnTitle ?? "") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width)
      let sideReadable = min(sideWords, 60) - 2
      panel.width = 300
      workspace.liveState.focusedOn = .primary
      // The title's words readable: 60 pt of them at least (its own words' frame; the breadcrumb and favicon before them
      // aren't words), or all of them for a shorter title.
      let readable: CGFloat = 60
      var states: [String] = []
      var foldedAt: CGFloat?
      for width in stride(from: CGFloat(1100), through: 600, by: -25) {
        w.setFrame(NSRect(x: frameBefore.minX, y: frameBefore.minY, width: width, height: frameBefore.height), display: true)
        try await self.windowAtRest(ctx, "\(Int(width)) pt: the top bar settled", in: w)
        // Its words' own frame; on a build without it (main), the title's less the favicon and its 4 pt.
        @MainActor func words(_ id: String) -> CGRect? {
          E2EViewFrames.frame("topbar.titleWords.\(id)", in: w)
            ?? E2EViewFrames.frame("topbar.title.\(id)", in: w).map { CGRect(x: $0.minX + 20, y: $0.minY, width: max(0, $0.width - 20), height: $0.height) }
        }
        let title = words(id)
        let chip = E2EViewFrames.frame("topbar.localProject", in: w)
        let more = E2EViewFrames.frame("topbar.overflow.titleBar", in: w)
        let sideTitle = words(sidePage.id.uuidString)
        let sideChip = E2EViewFrames.frame("topbar.side.localProject", in: w)
        let state = "\(Int(width)): title \(title.map { "\(Int($0.width))" } ?? "none"), project \(chip.map { "\(Int($0.width))" } ?? "folded"), … \(more == nil ? "no" : "yes")"
          + " | side title \(sideTitle.map { "\(Int($0.width))" } ?? "none"), its project \(sideChip.map { "\(Int($0.width))" } ?? "folded")"
        states.append(state)
        ctx.capture(w, "narrow/\(Int(width))")
        if (title?.width ?? 0) < readable {
          ctx.expect(chip == nil, "\(Int(width)) pt: the title is squeezed only once the project button is in the …", state)
        }
        // With the sidebar floating the workspace's breadcrumb leads the title: its name gives way first ("☆ … /"), so the
        // title keeps its words while the breadcrumb has more than its least.
        if let crumb = E2EViewFrames.frame("topbar.title.\(id)", in: w), let words = title, words.width < readable {
          ctx.expect(crumb.width - words.width - 20 < 70, "\(Int(width)) pt: the breadcrumb gives way before the title", state)
        }
        if (sideTitle?.width ?? 0) < sideReadable {
          ctx.expect(sideChip == nil, "\(Int(width)) pt: the side page's title is squeezed only once its project button is in a …", state)
        }
        if chip == nil, foldedAt == nil { foldedAt = width }
      }
      ctx.log("narrow window: " + states.joined(separator: "; "))
      ctx.expect(foldedAt != nil, "the project button folds into the … somewhere down to 600 pt", states.last ?? "")
      // From the "…" (at the width the button folded, where the "…" is on the main card): its row opens the project's card.
      if let foldedAt {
        w.setFrame(NSRect(x: frameBefore.minX, y: frameBefore.minY, width: foldedAt, height: frameBefore.height), display: true)
        try await self.windowAtRest(ctx, "at the width it folded: the top bar settled", in: w)
      }
      if foldedAt != nil, let more = E2EViewFrames.frame("topbar.overflow.titleBar", in: w) {
        await E2EInput.click(at: NSPoint(x: more.midX, y: more.midY), in: w)
        let row = try await E2EWindowHelpers.frameInAnyWindow(ctx, "buttonOverflow.localProject", timeout: 5)
        await E2EInput.click(at: NSPoint(x: row.frame.midX, y: row.frame.midY), in: row.window)
        let card = try await E2EWindowHelpers.frameInAnyWindow(ctx, "localProject.card", timeout: 5)
        ctx.expect(card.frame.width > 300, "the project's card opens from the …", "\(card.frame)")
        ctx.capture(w, "narrow/card-from-overflow")
        E2EInput.pressNow(.escape, in: card.window)
        try await ctx.waitUntil("the card closes", timeout: 3) {
          !NSApp.windows.contains { $0.isVisible && E2EViewFrames.frame("localProject.card", in: $0) != nil }
        }
      }
      // The side page's pill: its project button in a "…" of its own when its title needs the room, listed there too.
      if E2EViewFrames.frame("topbar.side.localProject", in: w) == nil, let more = E2EViewFrames.frame("topbar.side.overflow.titleBar", in: w) {
        await E2EInput.click(at: NSPoint(x: more.midX, y: more.midY), in: w)
        let row = try await E2EWindowHelpers.frameInAnyWindow(ctx, "buttonOverflow.localProject", timeout: 5)
        ctx.capture(row.window, "narrow/side-overflow-list")
        E2EInput.pressNow(.escape, in: row.window)
      }
    }

    // The panel's home opening beside a page whose row then has less room (four pinned extensions, each inline while the
    // row has room for it; the sidebar docked): the row folds in design rule M14's order, the project button to its
    // icon first, then the pinned extensions into the puzzle, and the project button into the row's "…" only once none
    // of them is inline.
    // Opened at the panel's kept 300 pt and then wider, until the project button folds; at that width, opening it again
    // folds the project button into the "…" on the move, and closing it brings the button back out, not left clear (and
    // still taking clicks) where it was.
    s.test("local projects: the panel's home opening folds the project button into the …, and closing it brings the button back",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let model = try ctx.unwrap(app.extensions?.model, "extensions")
      let panel = app.rightPanel
      let prefs = app.preferences
      let (wasOn, wasLayout, frame) = (prefs.localProjects, prefs.buttonLayout, w.frame)
      let (sidebarShown, sidebarFloating) = (app.layout.showLeftPanel, app.layout.leftPanelFloatingEnabled)
      // The side panel's and the sidebar's widths as the person keeps them (`savedWidth`, `savedLeftPanelWidth`, kept while
      // they're closed too): the test sets both, which the next test's would open at.
      let (wasShowing, wasWidth, wasSidebarWidth) = (panel.isShowingOrOpening, panel.savedWidth, app.layout.savedLeftPanelWidth)
      ctx.onCleanup {
        app.setBoolPreference(.localProjects, wasOn)
        prefs.buttonLayout = wasLayout
        panel.width = wasWidth
        if panel.isShowingOrOpening != wasShowing { panel.showing = wasShowing }
        app.layout.leftPanelWidth = wasSidebarWidth
        app.setLeftPanel(showing: sidebarShown, floating: sidebarFloating)
        w.setFrame(frame, display: true)
      }
      app.setBoolPreference(.localProjects, true)
      prefs.buttonLayout = .standard
      app.setLeftPanel(showing: true, floating: false)
      app.layout.leftPanelWidth = LayoutState.defaultLeftPanelWidth
      // The panel's kept width: set while it's closed, it opens on its home at that width, and closes again.
      panel.width = 300
      if panel.isShowingOrOpening { panel.showing = false }
      try await ctx.waitUntil("the panel closed at its kept 300 pt", timeout: 5) { !panel.isShowingOrOpening && panel.savedWidth == 300 }
      let made = [try await ctx.probeExtension(),
                  try await UISuites.madeExtension(ctx, name: "Reading List", symbol: "bookmark.fill", color: .systemOrange),
                  try await UISuites.madeExtension(ctx, name: "Night Owl", symbol: "moon.fill", color: .systemPurple),
                  try await UISuites.madeExtension(ctx, name: "Clip Notes", symbol: "paperclip", color: .systemGreen)]
      for info in made {
        try await ctx.waitUntil("Dew lists \(info.name)", timeout: 10) { model.installed.contains { $0.id == info.id } }
      }
      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 1040, height: frame.height), display: true)
      // A page served from this checkout (a git work tree): its row has a project button.
      let ids = try await ctx.workspace(d, "Local home", tree: [("main", [])], urls: [try ctx.fixture("/nav/a.html")])
      let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      await d.e2eSelectWorkspace(id: ids.ws)
      _ = try await ctx.readyBrowser(d, w, try ctx.unwrap(ids["main"], "main page"))
      for info in made { model.setPinned(info.id, in: ws.id, pinned: true) }
      ctx.onCleanup { for info in made { model.setPinned(info.id, in: ws.id, pinned: false) } }
      let pinned = model.pinnedExtensions(in: ws.id).map(\.id)
      try ctx.require(pinned.count == made.count, "four pinned", "\(pinned)")
      // The pinned extensions' icons in the row; the rest are in the puzzle's list.
      @MainActor func inline() -> [String] { pinned.filter { E2EViewFrames.frame("extension.pinned.\(ids.ws).\($0)", in: w) != nil } }
      // The button itself (its anchor is a probe view inside it): shown, and not left clear.
      @MainActor func chip() -> NSView? {
        var view = UIAnchors.tagged("topbar.localProject", in: w)?.view
        while let v = view, !(v is LocalProjectChip) { view = v.superview }
        return view
      }
      @MainActor func chipShows() -> Bool {
        guard let chip = chip() else { return false }
        return !chip.isHiddenOrHasHiddenAncestor && (chip.layer?.opacity ?? 1) > 0.99
      }
      @MainActor func chipState() -> String {
        chip().map { "hidden \($0.isHiddenOrHasHiddenAncestor), opacity \($0.layer?.opacity ?? -1), \(Int($0.frame.width)) pt" } ?? "not shown"
      }
      // At its icon: its label is its icon's alone, whatever room the row had to start with.
      @MainActor func chipAtIcon() -> Bool { (chip() as? LocalProjectChip)?.label.map { $0 == $0.iconOnly } ?? false }
      try await ctx.waitUntil("the project button shows", timeout: 15) { chipShows() }
      try await self.windowAtRest(ctx, "the top bar settled", in: w)
      ctx.log("home closed: \(inline().count) pinned inline, project button \(chipState())")
      // What the row shows: the pinned extensions inline and the project button's width (nil: in the "…"). The row folds
      // in design rule M14's order: while a pinned extension is inline, the project button shows, and once one has folded,
      // it's at its icon.
      @MainActor func row(_ when: String) -> (pins: Int, chip: CGFloat?) {
        let pins = inline()
        let state = "\(when): \(pins.count) pinned inline, project button \(chipState())"
        ctx.log(state)
        if !pins.isEmpty {
          ctx.expect(chipShows(), "\(when): the project button stays out of the … while a pinned extension is inline", state)
        }
        if pins.count < pinned.count, chipShows() {
          ctx.expect(chipAtIcon(),
                     "\(when): the project button went to its icon before a pinned extension folded", state)
        }
        return (pins.count, chipShows() ? chip()?.frame.width : nil)
      }
      app.toggleSidePage()
      try await ctx.waitUntil("the panel's home opens", timeout: 5) { panel.showing }
      try await self.windowAtRest(ctx, "the panel's home open, the row settled", in: w)
      var last = row("home open at \(Int(panel.width)) pt")
      // Wider until the project button folds: a narrower row never shows more than a wider one.
      var foldedAt: CGFloat? = last.chip == nil ? panel.width : nil
      for width in stride(from: panel.width + 20, through: panel.maxWidth, by: 20) where foldedAt == nil {
        panel.width = width
        try await self.windowAtRest(ctx, "home at \(Int(width)) pt: the row settled", in: w)
        let now = row("home at \(Int(panel.width)) pt")
        ctx.expect(now.pins <= last.pins && (now.chip ?? 0) <= (last.chip ?? 0) + 0.5,
                   "home at \(Int(panel.width)) pt: the narrower row shows no more than the wider one",
                   "\(last.pins) pinned inline and \(last.chip.map { "\(Int($0)) pt" } ?? "folded"), then \(now.pins) and \(now.chip.map { "\(Int($0)) pt" } ?? "folded")")
        last = now
        if now.chip == nil { foldedAt = panel.width }
      }
      // Still shown at the panel's widest: the sidebar at its widest too.
      if foldedAt == nil {
        app.layout.leftPanelWidth = LayoutState.maxLeftPanelWidth
        try await self.windowAtRest(ctx, "the sidebar at its widest: the row settled", in: w)
        let now = row("home at \(Int(panel.width)) pt, the sidebar at its widest")
        ctx.expect(now.pins <= last.pins && (now.chip ?? 0) <= (last.chip ?? 0) + 0.5,
                   "the sidebar at its widest: the narrower row shows no more than the wider one")
        last = now
        if now.chip == nil { foldedAt = panel.width }
      }
      try ctx.require(foldedAt != nil, "the project button folds into the … by the panel's widest home",
                      "\(last.pins) pinned inline, project button \(chipState())")
      let width = try ctx.unwrap(foldedAt, "the width it folded at")
      app.toggleSidePage()
      try await ctx.waitUntil("the panel's home closes", timeout: 5) { !panel.isShowingOrOpening }
      try await self.windowAtRest(ctx, "the panel's home closed, the row settled", in: w)
      ctx.expect(chipShows(), "the panel's home closing brings the project button back out of the …", chipState())
      // Opening it again, at that width (its kept one now): the project button folds into the "…" on the move.
      app.toggleSidePage()
      try await ctx.waitUntil("the panel's home opens again", timeout: 5) { panel.showing }
      try await self.windowAtRest(ctx, "the panel's home open again, the row settled", in: w)
      let opened = row("home opened again at \(Int(panel.width)) pt (folded at \(Int(width)))")
      ctx.expect(opened.chip == nil && opened.pins == 0,
                 "the panel's home opening folds the project button into the …, the pinned extensions already in the puzzle",
                 "\(opened.pins) pinned inline, project button \(chipState())")
      app.toggleSidePage()
      try await ctx.waitUntil("the panel's home closes again", timeout: 5) { !panel.isShowingOrOpening }
      try await self.windowAtRest(ctx, "the panel's home closed again, the row settled", in: w)
      ctx.log("home closed: project button \(chipState())")
      ctx.expect(chipShows(), "closing it again brings the project button back out of the …", chipState())
    }
  }

  /// A project folder in the home folder ("storefront", a `package.json` and a `.git` on `branch`, a page titled `title`)
  /// served by `python3 -m http.server` on a free port until the test ends: the page's address.
  @MainActor static func serveProject(_ ctx: E2EContext, branch: String, title: String) async throws -> URL {
    let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("dew-e2e-\(UUID().uuidString.prefix(6).lowercased())")
    let folder = base.appendingPathComponent("storefront", isDirectory: true)
    try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
    ctx.onCleanup { try? FileManager.default.removeItem(at: base) }
    try #"{"name": "storefront"}"#.write(to: folder.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
    try "ref: refs/heads/\(branch)\n".write(to: folder.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
    try "<!doctype html><title>\(title)</title><h1>\(title)</h1>".write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    let port = try ctx.unwrap(freePort(), "a free port")
    let server = Process()
    server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    server.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1"]
    server.currentDirectoryURL = folder
    server.standardOutput = FileHandle.nullDevice
    server.standardError = FileHandle.nullDevice
    try server.run()
    ctx.onCleanup { server.terminate() }
    try await ctx.waitUntil("the server listens on \(port)", timeout: 20, poll: 0.2) { PortProbe.isListening(port: port) }
    return try ctx.unwrap(URL(string: "http://localhost:\(port)/"), "url")
  }

  /// A TCP port nothing listens on now.
  static func freePort() -> Int? {
    let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let ok = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
    }
    return ok ? Int(UInt16(bigEndian: address.sin_port)) : nil
  }
}
