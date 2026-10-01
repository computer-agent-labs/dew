import AppKit
import DewCore
import SwiftUI

/// Developer tooling for visual verification without Screen Recording permission (UI track).
///
/// Launch flags (unknown flags are passed through by `LaunchOptions`):
/// - `--ui-demo` seeds demo workspaces/tabs when the library is empty.
/// - `--ui-demo-tabs=N` seeds N extra tabs (perf).
/// - `--ui-scenario=a,b,…|all` runs scenarios, capturing the main window after each into
///   `--ui-snapshot-dir=<dir>` (PNG via in-process `CGWindowListCreateImage`; open popovers into `<name>-popover<i>.png`,
///   mini-windows into `<name>-mini<i>.png`),
///   then quits unless `--ui-stay`. A fixed stand-in desktop is drawn under the Liquid Glass frame
///   (`AppState.showsStandInDesktop`), so the glass shows the same thing on any desktop, hidden or not.
@MainActor
enum UIScenarios {
  /// `--ui-snapshot-dir` (scenarios that record a sequence write into it themselves).
  static var snapshotDir = URL(fileURLWithPath: "/tmp/dew-ui-snapshots")

  static func run(app: AppState, window: NSWindow, options: LaunchOptions) {
    let flags = options.passthroughSwitches
    if let out = flags["ui-dump-session"].flatMap({ $0 }) {
      // Session-restore check: dump what was restored (counts + structure), then quit.
      let lib = app.library
      let summary: [String: Any] = [
        "workspaces": lib.workspaces.map { ws in
          ["title": ws.title ?? "", "tabs": ws.tabs.count, "children": ws.tabs.filter(\.isSubTab).count,
           "side": ws.tabs.filter(\.displayInSideView).count, "locked": ws.tabs.filter(\.locked).count,
           "primary": ws.primaryTab?.url?.absoluteString ?? ""] as [String: Any]
        },
        "current": lib.currentWorkspace?.title ?? "",
        "tabOrder": lib.currentWorkspace?.tabs.map { $0.title ?? "" } ?? []
      ]
      if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
        try? data.write(to: URL(fileURLWithPath: out))
      }
      NSApp.terminate(nil)
      return
    }
    if flags["ui-demo"] != nil || flags["ui-demo-tabs"] != nil {
      DemoContent.seed(app: app, extraTabs: flags["ui-demo-tabs"].flatMap { $0 }.flatMap(Int.init) ?? 0)
    }
    if let perfOut = flags["ui-perf"].flatMap({ $0 }) {
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(1500))
        await UIPerf.run(app: app, window: window, out: URL(fileURLWithPath: perfOut))
        FileHandle.standardError.write("ui-perf done: \(perfOut)\n".data(using: .utf8)!)
        if flags["ui-stay"] == nil { NSApp.terminate(nil) }
      }
      return
    }
    guard let list = flags["ui-scenario"].flatMap({ $0 }) else { return }
    app.showsStandInDesktop = true
    let dir = URL(fileURLWithPath: (flags["ui-snapshot-dir"].flatMap { $0 } ?? "/tmp/dew-ui-snapshots") as String)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    snapshotDir = dir
    let names = list == "all" ? Scenario.allCases.map(\.rawValue) : list.split(separator: ",").map(String.init)
    let stay = flags["ui-stay"] != nil
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(900))
      for name in names {
        guard let scenario = Scenario(rawValue: name) else { continue }
        await scenario.perform(app: app, window: window)
        try? await Task.sleep(for: .milliseconds(700))
        WindowSnapshot.write(window: window, to: dir.appendingPathComponent("\(name).png"))
        // Popovers are windows of their own (Workspace Settings, tooltips): `<name>-popover<i>.png`.
        let popovers = NSApp.windows.filter { $0 !== window && $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
        for (i, popover) in popovers.enumerated() {
          WindowSnapshot.write(window: popover, to: dir.appendingPathComponent("\(name)-popover\(i).png"))
        }
        // Mini-windows: `<name>-mini<i>.png`.
        for (i, mini) in NSApp.windows.filter({ $0 is MiniWindow && $0.isVisible }).enumerated() {
          WindowSnapshot.write(window: mini, to: dir.appendingPathComponent("\(name)-mini\(i).png"))
        }
        await scenario.reset(app: app)
        try? await Task.sleep(for: .milliseconds(300))
      }
      FileHandle.standardError.write("ui-scenarios done: \(dir.path)\n".data(using: .utf8)!)
      if !stay { NSApp.terminate(nil) }
    }
  }

  /// Posts a key down/up pair through `NSApp` (seen by the local monitors like real input).
  @MainActor
  static func postKey(_ characters: String, modifiers: NSEvent.ModifierFlags = [], window: NSWindow) {
    let keyCodes: [String: UInt16] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
                                      "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38,
                                      "k": 40, "n": 45, "m": 46, " ": 49, "\u{1b}": 53]
    let code = keyCodes[characters.lowercased()] ?? 0
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: window.windowNumber, context: nil, characters: characters,
                                      charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) {
        NSApp.postEvent(event, atStart: false)
      }
    }
  }

  enum Scenario: String, CaseIterable {
    case main, themed, hover, split, floating, drag, error, popup, toast, find, newpage, dark, confirm, downloads, extensions, miniwindow,
      wsicon, wssettings, wsrename, wsiconanim, rename, select, collapsed, loading, fullscreen, focus,
      commandbar, commandtyped, commandpalette, editurl, cheatsheet, htmlfullscreen, emptyworkspace, onboarding,
      solid, preferences, floatingopen

    @MainActor
    func perform(app: AppState, window: NSWindow) async {
      let ws = app.currentWorkspace
      switch self {
      case .main:
        if let t = ws?.primaryTabs.dropFirst(1).first { app.actions.goToTab(t) }
      case .themed:
        // A page with a coloured top (the mock engine's theme-colour header): the URL row's band takes its colour.
        if let t = ws?.primaryTabs.first(where: { $0.url.map(MockPage.hasThemeColor) == true }) { app.actions.goToTab(t) }
        try? await Task.sleep(for: .milliseconds(400))
      case .hover:
        break
      case .split:
        if let side = ws?.secondaryTabs.first { app.actions.goToTab(side) }
        app.effects.setSplitScreen(open: true)
      case .floating:
        app.layout.toggleLeftPanel(focusMode: false)
      case .drag:
        guard let ws, ws.primaryTabs.count > 3, let table = app.dragController.tabList?.table else { return }
        let tab = ws.primaryTabs[1]
        // Start the drag and move over the 4th main row without releasing (snapshot shows the projection).
        app.dragController.beginTabDrag(tab)
        if let rowIndex = app.dragController.tabList?.rows.firstIndex(where: { $0.tab === ws.primaryTabs[3] }) {
          let rect = table.rect(ofRow: rowIndex)
          let inWindow = table.convert(NSPoint(x: rect.midX + rect.width * 0.3, y: rect.maxY - 6), to: nil)
          if let e = NSEvent.mouseEvent(with: .leftMouseDragged, location: inWindow, modifierFlags: [], timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
            app.dragController.handleDragged(e)
          }
        }
      case .error:
        if let ws, let t = app.actions.createTab(in: ws, url: URL(string: "https://error.test/-105")!, switchToTab: true) {
          app.runtime.ensureBrowser(for: t)
        }
      case .popup:
        if let t = ws?.primaryTab, let b = app.runtime.browser(for: t) as? MockBrowserHandle {
          b.simulateWindowOpen(url: URL(string: "https://accounts.example.com/signin"), disposition: .newPopup,
                               features: PopupFeatures(width: 480, height: 560, isPopup: true))
        }
      case .toast:
        if let t = ws?.primaryTabs.last { app.actions.removeTab(t) }
      case .find:
        if let t = app.focusedTab {
          t.liveState.findQuery = "lorem"
          t.liveState.isFinding = true
          app.runtime.browser(for: t)?.find("lorem", forward: true, matchCase: false, findNext: false)
        }
      case .newpage:
        app.newPage(inSide: false)
      case .dark:
        app.preferences.colorScheme = .dark
        app.updatePalette()
      case .confirm:
        if let ws { app.actions.confirmClearWorkspace(ws) }
      case .commandbar:
        // Same path as the top bar's Lazy Search button.
        app.openCommandBar?(CommandBarRequest(mode: .search))
      case .commandtyped:
        // Posted key events: keyboard monitor → pipeline → Lazy Search field (real input path).
        app.openCommandBar?(CommandBarRequest(mode: .search))
        try? await Task.sleep(for: .milliseconds(400))
        for character in "wiki" { UIScenarios.postKey(String(character), window: window) }
      case .commandpalette:
        // ⌘K posted through NSApp: the pipeline consumes it (the menu's ⌘K must not toggle it closed again).
        UIScenarios.postKey("k", modifiers: .command, window: window)
      case .cheatsheet:
        app.toggleSideView(.cheatSheet)
      case .onboarding:
        if let onboarding = (NSApp.delegate as? AppDelegate)?.onboarding {
          onboarding.skipsIntro = true
          onboarding.allowsDefaultBrowserChange = false
          app.onboarding = onboarding
          try? await Task.sleep(for: .milliseconds(1200))
        }
      case .emptyworkspace:
        app.actions.createWorkspace(title: "Empty", icon: "🌱", goTo: true)
        try? await Task.sleep(for: .milliseconds(600))  // the wallpaper cross-fade (0.3 s)
      case .htmlfullscreen:
        // Page asks for element fullscreen (mock: state flip; real engine: element.requestFullscreen()).
        if let tab = app.displayedPrimaryTab, let browser = app.runtime.browser(for: tab) {
          if let mock = browser as? MockBrowserHandle { mock.simulateHTMLFullscreen(true) }
          else { _ = try? await browser.evaluateJavaScript("document.documentElement.requestFullscreen()", userGesture: true) }
          try? await Task.sleep(for: .seconds(1.5))
          let v = browser.view
          let log = "fullscreenTab=\(app.htmlFullscreenTab?.id == tab.id) windowFS=\(window.styleMask.contains(.fullScreen)) view=\(v.convert(v.bounds, to: nil)) content=\(window.contentView?.bounds ?? .zero)\n"
          try? log.write(toFile: "/tmp/dew-ui-htmlfs.txt", atomically: true, encoding: .utf8)
        }
      case .editurl:
        if let t = app.focusedTab { app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: t.id))) }
      case .downloads:
        (app.engine as? MockBrowserEngine)?.simulateDownload(filename: "Quarterly report.pdf", duration: .seconds(30))
        app.rightPanel.sideViewType = .downloadManager
        app.rightPanel.showing = true
      case .extensions:
        app.rightPanel.sideViewType = .extensions
        app.rightPanel.showing = true
      case .miniwindow:
        if let t = ws?.primaryTabs.first { app.effects.openMiniWindows(for: [t]) }
      case .wsicon:
        ws?.liveState.editingAttribute = .icon
      case .wsiconanim:
        // Workspace Settings, then its icon button's change: the popover every ~30 ms while the picker opens
        // (`wsiconanim-f<NN>.png`) and its window frame (`wsiconanim-frames.txt`).
        ws?.liveState.editingAttribute = .settings
        try? await Task.sleep(for: .milliseconds(900))
        ws?.liveState.editingAttribute = .icon
        var log = ""
        let start = Date()
        for i in 0..<24 {
          if let popover = NSApp.windows.first(where: { $0 !== window && $0.isVisible && String(describing: type(of: $0)).contains("Popover") }) {
            WindowSnapshot.write(window: popover, to: UIScenarios.snapshotDir.appendingPathComponent(String(format: "wsiconanim-f%02d.png", i)))
            log += String(format: "%4.0f ms  %@\n", Date().timeIntervalSince(start) * 1000, NSStringFromRect(popover.frame))
          }
          try? await Task.sleep(for: .milliseconds(30))
        }
        try? log.write(to: UIScenarios.snapshotDir.appendingPathComponent("wsiconanim-frames.txt"), atomically: true, encoding: .utf8)
      case .wssettings:
        ws?.liveState.editingAttribute = .settings
      case .wsrename:
        ws?.liveState.editingAttribute = .title
      case .rename:
        if let t = ws?.primaryTab { app.sidebar.renamingTabID = t.id }
      case .select:
        if let ws, ws.primaryTabs.count > 4 {
          app.actions.toggleSelection(ws.primaryTabs[3])
          app.actions.toggleSelection(ws.primaryTabs[4])
        }
      case .collapsed:
        if let t = ws?.primaryTabs.first(where: { !$0.childTabs.isEmpty }) { app.actions.toggleCollapse(t) }
      case .loading:
        if let ws, let t = app.actions.createTab(in: ws, url: URL(string: "https://slow.test/loading")!, switchToTab: true) {
          app.runtime.ensureBrowser(for: t)
        }
      case .fullscreen:
        window.toggleFullScreen(nil)
        try? await Task.sleep(for: .seconds(1.5))
      case .focus:
        app.toasts.post(app.focus.toggleFocusMode())
      case .solid:
        // The solid frame ("Liquid Glass" off), to compare with `main`.
        app.setBoolPreference(.liquidGlass, false)
        if let t = ws?.primaryTabs.dropFirst(1).first { app.actions.goToTab(t) }
      case .preferences:
        app.commandSystem?.env.modals.present(.accountPreferences(.general))
      case .floatingopen:
        // The floating sidebar, revealed over the page (as by the left-edge hover, which would hide it again).
        app.layout.toggleLeftPanel(focusMode: false)
        try? await Task.sleep(for: .milliseconds(400))
        withAppAnimation(.fastSnap) { app.layout.showLeftPanel = true }
        try? await Task.sleep(for: .milliseconds(400))
      }
    }

    @MainActor
    func reset(app: AppState) async {
      switch self {
      case .htmlfullscreen:
        // Esc through the real key path (posted event → monitors → page → engine key delegate).
        guard let window = app.mainWindow else { break }
        UIScenarios.postKey("\u{1b}", window: window)
        try? await Task.sleep(for: .seconds(1.5))
        let v = app.displayedPrimaryTab.flatMap { app.runtime.browser(for: $0)?.view }
        let log = "afterEsc fullscreenTab=\(app.htmlFullscreenTab != nil) windowFS=\(window.styleMask.contains(.fullScreen)) view=\(v.map { $0.convert($0.bounds, to: nil) } ?? .zero)\n"
        if let h = FileHandle(forWritingAtPath: "/tmp/dew-ui-htmlfs.txt") { h.seekToEndOfFile(); h.write(log.data(using: .utf8)!); h.closeFile() }
      case .onboarding:
        app.onboarding = nil
      case .emptyworkspace:
        if let ws = app.currentWorkspace, ws.title == "Empty" { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
      case .split, .downloads, .extensions, .cheatsheet:
        app.rightPanel.showing = false
        app.rightPanel.sideViewType = .home
      case .floating:
        app.layout.toggleLeftPanel(focusMode: false)
      case .floatingopen:
        app.layout.showLeftPanel = false
        app.layout.toggleLeftPanel(focusMode: false)
      case .drag:
        app.dragController.finish()
      case .popup, .confirm:
        while app.modals.current != nil { app.modals.dismiss() }
      case .commandbar, .commandtyped, .commandpalette, .editurl:
        app.commandSystem?.env.modals.dismiss()
      case .dark:
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .find:
        app.focusedTab?.liveState.isFinding = false
      case .miniwindow:
        for t in app.effects.miniWindowTabs { app.effects.miniWindows.close(tabID: t.id) }
      case .wsicon, .wssettings, .wsrename, .wsiconanim:
        app.currentWorkspace?.liveState.editingAttribute = nil
      case .rename:
        app.sidebar.renamingTabID = nil
      case .select:
        if let ws = app.currentWorkspace { app.actions.clearSelection(in: ws) }
      case .collapsed:
        if let t = app.currentWorkspace?.primaryTabs.first(where: { $0.collapseChildren }) { app.actions.toggleCollapse(t) }
      case .fullscreen:
        NSApp.mainWindow?.toggleFullScreen(nil)
        try? await Task.sleep(for: .seconds(1.5))
      case .focus:
        app.toasts.post(app.focus.toggleFocusMode())
      case .solid:
        app.setBoolPreference(.liquidGlass, true)
      case .preferences:
        app.commandSystem?.env.modals.dismiss()
      default:
        break
      }
      app.refreshDisplayedTabs(immediately: true)
    }
  }
}

/// Demo data for screenshots / manual testing.
@MainActor
enum DemoContent {
  static func seed(app: AppState, extraTabs: Int) {
    let lib = app.library
    let actions = app.actions
    guard lib.allTabs.isEmpty else { return }
    let home = lib.currentWorkspace ?? actions.ensureWorkspaceExists()
    home.title = "Home"
    home.icon = "🏠"
    func add(_ ws: Workspace, _ url: String, title: String, parent: BrowserTab? = nil, side: Bool = false) -> BrowserTab {
      let tab = BrowserTab(url: URL(string: url)!, title: title)
      tab.displayInSideView = side
      ws.addToTabs(tab)
      tab.parent = parent
      return tab
    }
    let gh = add(home, "https://github.com/dewbrowser", title: "dewbrowser · GitHub")
    _ = add(home, "https://github.com/dewbrowser/pulls", title: "Pull requests", parent: gh)
    _ = add(home, "https://github.com/dewbrowser/issues", title: "Issues", parent: gh)
    let news = add(home, "https://news.ycombinator.com", title: "Hacker News")
    news.locked = true
    news.lockedURL = news.url
    _ = add(home, "https://www.figma.com/file/abc", title: "Figma – Dew Sidebar")
    _ = add(home, "https://calendar.google.com", title: "Google Calendar")
    _ = add(home, "https://www.youtube.com/watch?v=audio", title: "Lo-fi beats to code to")
    _ = add(home, "https://linear.app/dewbrowser", title: "Linear – Cycle 42")
    _ = add(home, "https://docs.swift.org", title: "Swift Documentation", side: true)
    _ = add(home, "https://developer.apple.com/documentation/swiftui", title: "SwiftUI | Apple Developer", side: true)
    // Perf fixture: every 5th extra tab is a parent of the next 4 (500 tabs ⇒ 100 parents).
    var lastParent: BrowserTab?
    for i in 0..<extraTabs {
      let isParent = i % 5 == 0
      let t = add(home, "https://example\(i % 37).com/page\(i)", title: "Example page \(i)", parent: isParent ? nil : lastParent)
      if isParent { lastParent = t }
    }
    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    _ = add(work, "https://mail.google.com", title: "Inbox (3)")
    _ = add(work, "https://notion.so/roadmap", title: "Roadmap")
    let reading = actions.createWorkspace(title: "Reading", icon: "📚", goTo: false)
    _ = add(reading, "https://arxiv.org/abs/1706.03762", title: "Attention Is All You Need")
    _ = actions.createWorkspace(title: "Design", icon: "🎨", goTo: false)
    actions.goToWorkspace(home)
    actions.goToTab(gh)
    app.refreshDisplayedTabs(immediately: true)
  }
}

/// Captures our own window in-process (no Screen Recording permission needed for own windows).
@MainActor
enum WindowSnapshot {
  private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

  static func image(of window: NSWindow) -> CGImage? {
    guard let handle = dlopen(nil, RTLD_NOW), let sym = dlsym(handle, "CGWindowListCreateImage") else { return nil }
    let fn = unsafeBitCast(sym, to: CreateImage.self)
    // kCGWindowListOptionIncludingWindow = 1 << 3, kCGWindowImageBoundsIgnoreFraming = 1 << 0, BestResolution = 1 << 3
    return fn(.null, 1 << 3, UInt32(window.windowNumber), (1 << 0) | (1 << 3))?.takeRetainedValue()
  }

  @discardableResult
  static func write(window: NSWindow, to url: URL) -> Bool {
    window.displayIfNeeded()
    guard let cg = image(of: window) else { return false }
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let data = rep.representation(using: .png, properties: [:]) else { return false }
    return (try? data.write(to: url)) != nil
  }
}

/// A fixed stand-in for the desktop under the Liquid Glass frame in snapshots and tests (`AppState.showsStandInDesktop`):
/// the glass shows what's behind the window, which in background mode (a desktop that isn't shown) is nothing at all, and
/// on screen is whatever the user has there. It is drawn inside the window, under the glass, because the glass samples
/// its own window's content even on a hidden desktop, while windows behind it are only composited on a shown one. A
/// diagonal blue → yellow → green → red gradient with white stripes shows the blur, the tint and the glass's edges.
struct StandInDesktopView: View {
  var body: some View {
    LinearGradient(colors: [Color(red: 0.12, green: 0.44, blue: 0.85), Color(red: 0.95, green: 0.69, blue: 0.20),
                            Color(red: 0.17, green: 0.71, blue: 0.45), Color(red: 0.91, green: 0.25, blue: 0.18)],
                   startPoint: .topLeading, endPoint: .bottomTrailing)
      .overlay(alignment: .leading) {
        HStack(spacing: 90) {
          ForEach(0..<40, id: \.self) { _ in Color.white.opacity(0.55).frame(width: 30) }
        }
        .fixedSize(horizontal: true, vertical: false)
      }
      .clipped()
      .allowsHitTesting(false)
  }
}
