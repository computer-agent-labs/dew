#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

/// Accessibility dumps (explicit only: `--e2e=axdump`, for the AppKit twin's parity check): in today's
/// app and the twin alike, builds a few standard states and writes the window's whole accessibility tree for each to the
/// run's artifacts, with a summary. Nothing is checked: the tree is the result, for diffing the two apps' runs.
///
/// The states, on made-up pages (the fixture server's `/tab?n=N`, titled "Tab N") in workspaces of the suite's own, the
/// window 1440 × 900 pt (or the screen's visible size, if smaller), the pointer parked over the page:
/// 1. `docked-5`: five pages (one a sub-page) and a folder "Reading" holding two of them, the sidebar docked, page 1 shown;
/// 2. `slid-away`: the same, the sidebar slid away (⌘←'s hidden, floating);
/// 3. `command-bar`: the same docked, Lazy Search (⌘T) open and empty;
/// 4. `settings`: the same docked, Settings › General open;
/// 5. `docked-40`: forty pages and a folder holding pages 3 and 4, the sidebar docked, page 1 shown.
///
/// Each state is walked three times:
/// - `ax-<state>.json` / `.txt` (only when the app is already trusted for Accessibility, `AXIsProcessTrusted()`: the
///   suite never raises the permission prompt): through the accessibility API (`AXUIElement` on this very app, every window it lists),
///   as VoiceOver reads it. That's also what turns SwiftUI's elements on: SwiftUI builds them for an assistive client.
/// - `ns-<state>.json` / `.txt`: through the NSAccessibility protocol from each visible window (its attribute values, the
///   unignored children AppKit hands an assistive client), without the accessibility server in between.
/// - `md-<state>.json` / `.txt`: through the modern NSAccessibility getters (`accessibilityRole()`, `accessibilityLabel()`,
///   `accessibilityChildren()`…), as the accessibility server reads a view that sets or overrides them. The legacy
///   attribute API (`ns-*`) doesn't see those on an AppKit view: in the twin's first run (aa15a7e10, untrusted) its buttons
///   came out AXUnknown with no label or id, today's `TopBarChromeNSView` group too. A view that isn't an element stands for
///   its own children; an action is listed where the object has its legacy name or overrides the modern performer. Without
///   trust (no `ax-*`), this is the walk to diff; with it, `ax-*` stays the one VoiceOver reads.
/// A node: role, subrole, title, label (AXDescription), help, identifier, value, enabled, frame (window points, top-left
/// origin, from the main window's top-left), actions (but the ones every element has: AXScrollToVisible, AXShowDefaultUI,
/// AXShowAlternateUI), children. A web area's children are left out (the page's own tree: the same engine in both apps).
/// Text is normalised so two runs diff: the fixture server's address is `{fixtures}`, a page's id `{pageN}`, the folder's
/// `{folder:Reading}`, the suite's workspaces `{ws:five}` / `{ws:forty}`, any other id `{uuidK}` in order of first sight.
///
/// Today's sidebar column builds no elements until SwiftUI re-runs it after accessibility comes on (see
/// `LiveColumnHost`): each docked state slides the sidebar away and back after the first walk, as VoiceOver's user would
/// reach it, before the dump. `summary.json` / `summary.txt`: per state and walk, the node count and depth, roles,
/// identifiers (ids collapsed to `*`), static texts, controls with no name, and elements outside the window or of no size.
final class AXDumpSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("axdump", explicitOnly: true) { s in
      s.summary = "The window's accessibility tree in five states, written to the artifacts (no checks): today's app vs the twin"
      s.test("accessibility tree: docked, slid away, command bar, Settings, long list", timeout: 300,
             requires: [.shellDriver, .fixtures]) { ctx in
        try await AXDumpRun(ctx).run()
      }
    }]
  }
}

// MARK: - The run

@MainActor
private final class AXDumpRun {
  let ctx: E2EContext
  let names = AXDumpNormalizer()
  var states: [[String: Any]] = []
  var lines: [String] = []
  var failed: [String] = []

  init(_ ctx: E2EContext) { self.ctx = ctx }

  /// The app the dump is of (once one of two; kept so the files read the same).
  let appKind = "appkit"
  /// The accessibility API walk only when this app is already trusted for Accessibility: `AXIsProcessTrusted()` asks
  /// nothing, but an AXUIElement call from an untrusted app can raise macOS's permission prompt on a bare test Mac. Never
  /// `AXIsProcessTrustedWithOptions` with the prompt option. Untrusted: no ax-* files, the ns-* walk only.
  let axTrusted = AXIsProcessTrusted()

  func run() async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
    let fixtures = try ctx.unwrap(ctx.fixtures, "fixture server")
    names.fixtureBase = fixtures.baseURL
    let layout = app.layout
    let saved = (frame: w.frame, shown: layout.showLeftPanel, floating: layout.leftPanelFloatingEnabled,
                 workspace: d.e2eCurrentWorkspaceID())
    ctx.onCleanup {
      env.modals.dismiss()
      app.setLeftPanel(showing: saved.shown, floating: saved.floating)
      if let id = saved.workspace { await d.e2eSelectWorkspace(id: id) }
      w.setFrame(saved.frame, display: true)
    }
    if let screen = w.screen ?? NSScreen.main {
      let v = screen.visibleFrame
      let size = NSSize(width: min(1440, v.width), height: min(900, v.height))
      w.setFrame(NSRect(x: v.minX + (v.width - size.width) / 2, y: v.minY + (v.height - size.height) / 2,
                        width: size.width, height: size.height), display: true)
    }
    // The first walk turns the app's accessibility on.
    if axTrusted {
      let first = AXDumpWalker.axWindows(main: w, names: names)
      ctx.log("first walk (accessibility on): \(first.nodes) nodes, AX error \(first.error ?? "none")")
    } else {
      let first = AXDumpWalker.nsWindows(main: w, names: names)
      ctx.log("not trusted for Accessibility: no accessibility API walk (ax-* files skipped); first ns walk \(first.nodes) nodes")
    }
    await ctx.sleep(0.5)

    // 1-4: five pages and a folder.
    let five = try await workspace(d, app, title: "AX dump five", token: "ws:five", pages: 5,
                                   parents: [nil, nil, 1, nil, nil], folder: [3, 4])
    ctx.onCleanup { await d.e2eDeleteWorkspace(id: five) }
    await state("docked-5", app, w, pages: 5) {
      await self.dock(app, reshow: true)
    }
    await state("slid-away", app, w, pages: 5) {
      app.setLeftPanel(showing: false, floating: true)
      try await self.ctx.waitUntil("the sidebar slid away", timeout: 3) { !app.layout.showLeftPanel }
    }
    await state("command-bar", app, w, pages: 5) {
      await self.dock(app, reshow: true)
      env.presentLazySearch()
      try await self.ctx.waitUntil("Lazy Search open", timeout: 3) { app.commandSystem?.currentLazySearchModel != nil }
    }
    env.modals.dismiss()
    await ctx.sleep(0.5)
    await state("settings", app, w, pages: 5) {
      env.modals.present(.accountPreferences(.general))
      try await self.ctx.waitUntil("Settings open", timeout: 3) { env.modals.modal != nil }
    }
    env.modals.dismiss()
    await ctx.sleep(0.5)

    // 5: forty pages and a folder.
    let forty = try await workspace(d, app, title: "AX dump forty", token: "ws:forty", pages: 40,
                                    parents: Array(repeating: nil, count: 40), folder: [2, 3])
    ctx.onCleanup { await d.e2eDeleteWorkspace(id: forty) }
    await state("docked-40", app, w, pages: 40) {
      await self.dock(app, reshow: true)
    }

    // The window shell's other layouts (the shell / top bar / sidebar parity pass): a side page in split screen, focus
    // mode, the sidebar floating and shown, and the workspace row (closed, then open). After the standard states, so
    // they're as before; on the five-page workspace again.
    await d.e2eSelectWorkspace(id: five)
    await ctx.sleep(0.6)
    if let model = app.library.workspaces.first(where: { $0.id.uuidString == five }) {
      let panel = app.rightPanel
      let wasType = panel.sideViewType
      await state("split", app, w, pages: 6) {
        await self.dock(app, reshow: false)
        let side = try self.ctx.unwrap(app.actions.createTab(in: model, url: try self.ctx.fixture("/tab", ["n": "6"]), switchToTab: true,
                                                             displayInSideView: true), "side page")
        self.names.name(side.id.uuidString, "page6")
        try await self.ctx.waitUntil("the split shows", timeout: 10) { panel.showing }
      }
      if panel.isShowingOrOpening { app.toggleSplitScreen() }
      panel.sideViewType = wasType
      await ctx.sleep(0.6)
    }
    await state("focus-mode", app, w, pages: 5) {
      env.run(.focusMode)
      try await self.ctx.waitUntil("focus mode on", timeout: 3) { app.focus.focusMode }
    }
    if app.focus.focusMode { env.run(.focusMode) }
    await ctx.sleep(0.8)
    await state("floating-shown", app, w, pages: 5) {
      app.setLeftPanel(showing: true, floating: true)
      try await self.ctx.waitUntil("the sidebar floating", timeout: 3) { app.layout.leftPanelFloatingEnabled && app.layout.showLeftPanel }
    }
    await dock(app, reshow: false)
    var row: WorkspaceRowController?
    do {
      try workspaceRowOn(ctx, app)
      row = app.workspaceRow
    } catch {
      ctx.log("row states: not built (\(error))")
    }
    if let row {
      await state("row", app, w, pages: 5) { await self.dock(app, reshow: true) }
      await state("row-open", app, w, pages: 5) {
        if !row.isVisible { row.iconClicked() }
        try await self.ctx.waitUntil("the row open", timeout: 3) { row.isVisible }
      }
      if row.isVisible { row.iconClicked() }
      await ctx.sleep(0.6)
    }

    let summary: [String: Any] = ["app": appKind, "suite": "axdump", "states": states, "failed": failed, "axTrusted": axTrusted,
                                  "window": ["width": Double(w.frame.width), "height": Double(w.frame.height)]]
    attach(summary, name: "summary.json")
    let trust = axTrusted ? "accessibility API walk (ax-*), NSAccessibility walk (ns-*) and modern getters walk (md-*)"
      : "NOT trusted for Accessibility (AXIsProcessTrusted false): ax-* files skipped, ns-* and md-* walks only (SwiftUI may build fewer elements without an assistive client; diff md-*)"
    ctx.attach(Data((["axdump summary (\(appKind)), window \(Int(w.frame.width))x\(Int(w.frame.height)) pt", trust, ""] + lines)
      .joined(separator: "\n").utf8), name: "summary.txt")
    if !failed.isEmpty { throw E2EFailure(description: "states not built: \(failed.joined(separator: "; "))") }
  }

  /// A workspace of the suite's own: `pages` fixture pages (`parents[i]`: the index of page i's parent), the pages at
  /// `folder` (indices) moved into a folder "Reading", page 1 shown.
  func workspace(_ d: any E2EShellDriving, _ app: AppState, title: String, token: String, pages: Int, parents: [Int?],
                 folder: [Int]) async throws -> String {
    let ws = await d.e2eCreateWorkspace(title: title)
    names.name(ws, token)
    await d.e2eSelectWorkspace(id: ws)
    try await ctx.waitUntil("workspace \(title) current", timeout: 3) { d.e2eCurrentWorkspaceID() == ws }
    let urls = try (1...pages).map { try ctx.fixture("/tab", ["n": "\($0)"]) }
    let ids = await d.e2eCreateTabs(urls: urls, parents: parents, workspaceID: ws)
    try ctx.require(ids.count == pages, "made \(pages) pages", "\(ids.count)")
    for (i, id) in ids.enumerated() { names.name(id, "page\(i + 1)") }
    let ours = Set(ids)
    for extra in ctx.order(d, ws) where !ours.contains(extra) { await d.e2eCloseTab(id: extra) }
    let model = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ws }, "workspace \(title)")
    let moving = folder.compactMap { i in model.tabs.first { $0.id.uuidString == ids[i] } }
    let made = try ctx.unwrap(app.actions.createFolder(in: model, name: "Reading"), "folder")
    names.name(made.id.uuidString, "folder:Reading")
    app.actions.move(moving, into: made)
    await d.e2eSelectTab(id: ids[0])
    if !(await ctx.poll(timeout: 10) { self.ctx.tab(d, ids[0])?.title == "Tab 1" }) {
      ctx.log("page 1 not titled \"Tab 1\" in 10 s (\(ctx.tab(d, ids[0])?.title ?? "-")): dumped as it is")
    }
    return ws
  }

  /// The sidebar docked; `reshow`: slid away and back first, so the column is built with accessibility on.
  func dock(_ app: AppState, reshow: Bool) async {
    if reshow {
      app.setLeftPanel(showing: false, floating: true)
      await ctx.sleep(0.6)
    }
    app.setLeftPanel(showing: true, floating: false)
    await ctx.sleep(0.8)
  }

  /// Builds a state with `setUp`, settles it (no toasts, the pointer over the page, animations done) and writes both walks.
  func state(_ name: String, _ app: AppState, _ w: NSWindow, pages: Int, _ setUp: () async throws -> Void) async {
    do {
      try await setUp()
    } catch {
      failed.append("\(name): \(error)")
      ctx.log("\(name): not built (\(error)); dumped as it is")
    }
    for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
    if let content = w.contentView {
      await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 160, y: content.bounds.midY), in: w)
    }
    await ctx.sleep(1.2)
    for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
    await ctx.sleep(0.4)

    let ax = axTrusted ? AXDumpWalker.axWindows(main: w, names: names) : nil
    let ns = AXDumpWalker.nsWindows(main: w, names: names)
    let md = AXDumpWalker.mdWindows(main: w, names: names)
    let modalName = app.commandSystem?.env.modals.modal.map { names.text("\($0)") } ?? "none"
    let facts: [String: Any] = [
      "state": name, "pages": pages, "sidebarShown": app.layout.showLeftPanel,
      "sidebarFloating": app.layout.leftPanelFloatingEnabled, "modal": modalName,
      "lockedSection": app.preferences.lockedSectionEnabled,
      "window": ["width": Double(w.frame.width), "height": Double(w.frame.height)],
    ]
    for (walk, result) in ([ax.map { ("ax", $0) }, ("ns", ns), ("md", md)] as [(String, AXDumpResult)?]).compactMap({ $0 }) {
      var file = facts
      file["app"] = appKind
      file["walk"] = walk == "ax" ? "accessibility API (AXUIElement), as VoiceOver"
        : walk == "ns" ? "NSAccessibility protocol from the windows" : "modern NSAccessibility getters from the windows"
      file["error"] = result.error
      file["windows"] = result.windows.map(\.json)
      attach(file, name: "\(walk)-\(name).json")
      ctx.attach(Data(result.text.utf8), name: "\(walk)-\(name).txt")
    }
    var entry = facts
    entry["ax"] = ax.map { $0.stats.json as Any } ?? "skipped: not trusted for Accessibility"
    entry["ns"] = ns.stats.json
    entry["md"] = md.stats.json
    if let error = ax?.error { entry["axError"] = error }
    states.append(entry)
    let sidebar = app.layout.showLeftPanel ? (app.layout.leftPanelFloatingEnabled ? "floating" : "docked") : "slid away"
    lines += ["## \(name)  (pages \(pages), sidebar \(sidebar), modal \(modalName))"]
    lines += (ax?.stats.lines(walk: "ax") ?? ["ax: skipped (not trusted for Accessibility)"]) + ns.stats.lines(walk: "ns") + md.stats.lines(walk: "md") + [""]
    ctx.log("\(name): ax \(ax.map { "\($0.nodes)" } ?? "skipped") nodes, ns \(ns.nodes) nodes, md \(md.nodes) nodes")
  }

  /// A JSON attachment, checked first: an invalid object would raise in JSONSerialization.
  func attach(_ object: [String: Any], name: String) {
    guard JSONSerialization.isValidJSONObject(object) else { return ctx.log("\(name): not valid JSON, not written") }
    ctx.attachJSON(object, name: name)
  }
}

// MARK: - Nodes

/// One element as dumped.
@MainActor
struct AXDumpNode {
  var role = "?"
  var subrole: String?
  var title: String?
  var label: String?
  var help: String?
  var identifier: String?
  var value: Any?
  var enabled: Bool?
  /// Window points from the main window's top-left, y down.
  var frame: CGRect?
  var actions: [String] = []
  var children: [AXDumpNode] = []
  var skipped: String?
  /// An element that doesn't answer part of the NSAccessibility protocol (the ns walk): its class and the methods it
  /// lacks, read from its modern getters instead. Never set for a full implementor, so a full tree's dump is unchanged.
  var partial: String?

  var json: [String: Any] {
    var out: [String: Any] = ["role": role]
    out["subrole"] = subrole
    out["title"] = title
    out["label"] = label
    out["help"] = help
    out["identifier"] = identifier
    out["value"] = value
    out["enabled"] = enabled
    if let f = frame { out["frame"] = [f.minX, f.minY, f.width, f.height].map(AXDumpNode.round) }
    if !actions.isEmpty { out["actions"] = actions }
    if !children.isEmpty { out["children"] = children.map(\.json) }
    out["childrenSkipped"] = skipped
    out["partial"] = partial
    return out
  }

  static func round(_ v: CGFloat) -> Double { v.isFinite ? (Double(v) * 10).rounded() / 10 : -1 }

  /// One line: role/subrole, then what's set, the frame last.
  var line: String {
    var parts = [subrole.map { "\(role)/\($0)" } ?? role]
    if let identifier { parts.append("id=\(identifier)") }
    if let title { parts.append("title=\"\(title)\"") }
    if let label { parts.append("label=\"\(label)\"") }
    if let value { parts.append("value=\(value)") }
    if let help { parts.append("help=\"\(help)\"") }
    if enabled == false { parts.append("disabled") }
    if !actions.isEmpty { parts.append("actions=\(actions.joined(separator: ","))") }
    // A null or infinite frame (CGRect.null's +inf origin) is printed as such: `Int(_:)` traps on it.
    func n(_ v: CGFloat) -> String { v.isFinite && abs(v) < 1e15 ? String(Int(v.rounded())) : "\(v)" }
    if let f = frame { parts.append("[\(n(f.minX)),\(n(f.minY)) \(n(f.width))x\(n(f.height))]") }
    if let skipped { parts.append("(children skipped: \(skipped))") }
    if let partial { parts.append("(partial: \(partial))") }
    return parts.joined(separator: " ")
  }

  func text(_ depth: Int = 0) -> [String] {
    [String(repeating: "  ", count: depth) + line] + children.flatMap { $0.text(depth + 1) }
  }
}

@MainActor
struct AXDumpWindow {
  var main: Bool
  var root: AXDumpNode
  var json: [String: Any] { ["main": main, "tree": root.json] }
}

/// Counts over a walk, for the summary.
@MainActor
struct AXDumpStats {
  var nodes = 0
  var depth = 0
  var windows = 0
  var roles: [String: Int] = [:]
  var identifiers: [String: Int] = [:]
  var staticTexts: [String] = []
  var unnamed: [String] = []
  var outside = 0
  var noSize = 0
  var disabled = 0
  var pageRows = 0
  var folderRows = 0

  static let controls: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
                                      "AXTextField", "AXSlider", "AXComboBox", "AXDisclosureTriangle", "AXLink"]

  mutating func add(_ node: AXDumpNode, depth: Int, window: CGSize?) {
    nodes += 1
    self.depth = max(self.depth, depth)
    roles[node.subrole.map { "\(node.role)/\($0)" } ?? node.role, default: 0] += 1
    if let id = node.identifier {
      identifiers[AXDumpNormalizer.collapse(id), default: 0] += 1
      if id.hasPrefix("tabRow.{page") { pageRows += 1 }
      if id.hasPrefix("folderRow.{folder") { folderRows += 1 }
    }
    if node.role == "AXStaticText" {
      staticTexts.append((node.value as? String) ?? node.label ?? node.title ?? "")
    }
    if Self.controls.contains(node.role), (node.title ?? "").isEmpty, (node.label ?? "").isEmpty {
      unnamed.append("\(node.role) \(node.identifier ?? "-")")
    }
    if node.enabled == false { disabled += 1 }
    if let f = node.frame {
      if f.width < 0.5 || f.height < 0.5 { noSize += 1 }
      if let window, !CGRect(origin: .zero, size: window).insetBy(dx: -1, dy: -1).intersects(f) { outside += 1 }
    }
    for child in node.children { add(child, depth: depth + 1, window: window) }
  }

  var json: [String: Any] {
    ["nodes": nodes, "depth": depth, "windows": windows, "roles": roles, "identifiers": identifiers,
     "staticTexts": staticTexts, "unnamedControls": unnamed, "outsideWindow": outside, "noSize": noSize,
     "disabled": disabled, "pageRows": pageRows, "folderRows": folderRows]
  }

  func lines(walk: String) -> [String] {
    let roleList = roles.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { "\($0.key) \($0.value)" }
    let ids = identifiers.sorted { $0.key < $1.key }.map { $0.value == 1 ? $0.key : "\($0.key) ×\($0.value)" }
    return [
      "\(walk): \(nodes) nodes in \(windows) window(s), depth \(depth); page rows \(pageRows), folder rows \(folderRows); outside the window \(outside), no size \(noSize), disabled \(disabled)",
      "  roles: \(roleList.joined(separator: ", "))",
      "  identifiers: \(ids.joined(separator: ", "))",
      "  static texts (\(staticTexts.count)): \(staticTexts.map { "\"\($0)\"" }.joined(separator: ", "))",
      "  controls with no name (\(unnamed.count)): \(unnamed.joined(separator: ", "))",
    ]
  }
}

@MainActor
struct AXDumpResult {
  var windows: [AXDumpWindow] = []
  var stats = AXDumpStats()
  var error: String?
  var nodes: Int { stats.nodes }
  var text: String {
    windows.flatMap { ["# window\($0.main ? " (main)" : "")"] + $0.root.text() + [""] }.joined(separator: "\n")
  }
}

// MARK: - Normalising

/// Makes two runs' text the same where only ids and the fixture server's port differ.
@MainActor
final class AXDumpNormalizer {
  var fixtureBase: URL?
  private var tokens: [String: String] = [:]
  private var next = 1
  private static let uuid = try! NSRegularExpression(pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}")
  private static let token = try! NSRegularExpression(pattern: "\\{[^}]*\\}")

  func name(_ id: String, _ token: String) { tokens[id.uppercased()] = "{\(token)}" }

  func text(_ raw: String) -> String {
    var s = raw
    if let base = fixtureBase {
      let root = base.absoluteString.hasSuffix("/") ? String(base.absoluteString.dropLast()) : base.absoluteString
      s = s.replacingOccurrences(of: root, with: "{fixtures}")
      if let host = base.host, let port = base.port { s = s.replacingOccurrences(of: "\(host):\(port)", with: "{fixtures}") }
    }
    let ns = s as NSString
    var out = ""
    var last = 0
    for match in Self.uuid.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
      out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
      let id = ns.substring(with: match.range).uppercased()
      if let known = tokens[id] {
        out += known
      } else {
        let made = "{uuid\(next)}"
        next += 1
        tokens[id] = made
        out += made
      }
      last = match.range.location + match.range.length
    }
    out += ns.substring(from: last)
    return out.count > 200 ? String(out.prefix(200)) + "…" : out
  }

  /// An identifier with its ids as `*` (`tabRow.{page3}` → `tabRow.*`).
  static func collapse(_ id: String) -> String {
    token.stringByReplacingMatches(in: id, range: NSRange(location: 0, length: (id as NSString).length), withTemplate: "*")
  }
}

// MARK: - Walking

@MainActor
enum AXDumpWalker {
  static let maxNodes = 8000
  static let maxDepth = 80
  /// Actions every element has; left out of the dump.
  static let commonActions: Set<String> = ["AXScrollToVisible", "AXShowDefaultUI", "AXShowAlternateUI"]

  // MARK: The accessibility API

  static func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
  }

  static func point(_ v: CFTypeRef?) -> CGPoint? {
    guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var p = CGPoint.zero
    return AXValueGetValue(unsafeBitCast(v, to: AXValue.self), .cgPoint, &p) ? p : nil
  }

  static func size(_ v: CFTypeRef?) -> CGSize? {
    guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var s = CGSize.zero
    return AXValueGetValue(unsafeBitCast(v, to: AXValue.self), .cgSize, &s) ? s : nil
  }

  /// A value as JSON can hold it.
  static func plain(_ v: Any?, _ names: AXDumpNormalizer) -> Any? {
    guard let v else { return nil }
    if let s = v as? String { return names.text(s) }
    if let a = v as? NSAttributedString { return names.text(a.string) }
    if let u = v as? URL { return names.text(u.absoluteString) }
    if let n = v as? NSNumber {
      if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue }
      return n.doubleValue.isFinite ? n : "\(n)"
    }
    let object = v as AnyObject
    let type = CFGetTypeID(object)
    if type == AXValueGetTypeID() {
      var range = CFRange()
      if AXValueGetValue(unsafeBitCast(object, to: AXValue.self), .cfRange, &range) { return "range(\(range.location),\(range.length))" }
      return "<AXValue>"
    }
    if type == AXUIElementGetTypeID() { return "<element>" }
    if let list = v as? [Any] { return "<\(list.count) items>" }
    if let value = v as? NSValue { return "<\(String(cString: value.objCType))>" }
    return "<\(Swift.type(of: v))>"
  }

  static func nonEmpty(_ s: String?) -> String? { (s?.isEmpty ?? true) ? nil : s }

  /// The app's windows through the accessibility API, the one matching `main` first.
  static func axWindows(main: NSWindow, names: AXDumpNormalizer) -> AXDumpResult {
    var result = AXDumpResult()
    let app = AXUIElementCreateApplication(getpid())
    AXUIElementSetMessagingTimeout(app, 5)
    var list: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list)
    guard status == .success, let windows = list as? [AXUIElement] else {
      result.error = "AXWindows: AXError \(status.rawValue)"
      return result
    }
    let height = NSScreen.screens.first?.frame.maxY ?? 0
    let expected = CGPoint(x: main.frame.minX, y: height - main.frame.maxY)
    func isMain(_ e: AXUIElement) -> Bool {
      guard let p = point(attribute(e, kAXPositionAttribute)), let s = size(attribute(e, kAXSizeAttribute)) else { return false }
      return abs(p.x - expected.x) < 2 && abs(p.y - expected.y) < 2 && abs(s.width - main.frame.width) < 2
        && abs(s.height - main.frame.height) < 2
    }
    let ordered = windows.filter(isMain) + windows.filter { !isMain($0) }
    let origin = ordered.first.flatMap { isMain($0) ? point(attribute($0, kAXPositionAttribute)) : nil } ?? expected
    var budget = maxNodes
    for (i, e) in ordered.enumerated() {
      let root = axNode(e, depth: 0, origin: origin, names: names, budget: &budget)
      let isMainWindow = i == 0 && isMain(e)
      result.windows.append(AXDumpWindow(main: isMainWindow, root: root))
      result.stats.add(root, depth: 0, window: isMainWindow ? main.frame.size : nil)
    }
    result.stats.windows = result.windows.count
    if !result.windows.contains(where: \.main) { result.error = "the main window isn't among the app's \(windows.count) AX windows" }
    return result
  }

  static func axNode(_ e: AXUIElement, depth: Int, origin: CGPoint, names: AXDumpNormalizer, budget: inout Int) -> AXDumpNode {
    budget -= 1
    var node = AXDumpNode()
    node.role = (attribute(e, kAXRoleAttribute) as? String) ?? "?"
    node.subrole = nonEmpty(attribute(e, kAXSubroleAttribute) as? String)
    node.title = nonEmpty(attribute(e, kAXTitleAttribute) as? String).map(names.text)
    node.label = nonEmpty(attribute(e, kAXDescriptionAttribute) as? String).map(names.text)
    node.help = nonEmpty(attribute(e, kAXHelpAttribute) as? String).map(names.text)
    node.identifier = nonEmpty(attribute(e, kAXIdentifierAttribute) as? String).map(names.text)
    node.value = plain(attribute(e, kAXValueAttribute), names)
    node.enabled = attribute(e, kAXEnabledAttribute) as? Bool
    if let p = point(attribute(e, kAXPositionAttribute)), let s = size(attribute(e, kAXSizeAttribute)) {
      node.frame = CGRect(x: p.x - origin.x, y: p.y - origin.y, width: s.width, height: s.height)
    }
    var actions: CFArray?
    if AXUIElementCopyActionNames(e, &actions) == .success, let list = actions as? [String] {
      node.actions = list.filter { !commonActions.contains($0) }.sorted()
    }
    let kids = (attribute(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    if kids.isEmpty { return node }
    if node.role == "AXWebArea" {
      node.skipped = "web content, \(kids.count)"
    } else if depth >= maxDepth || budget <= 0 {
      node.skipped = "limit, \(kids.count)"
    } else {
      for kid in kids { node.children.append(axNode(kid, depth: depth + 1, origin: origin, names: names, budget: &budget)) }
    }
    return node
  }

  // MARK: The NSAccessibility protocol

  /// The legacy attribute API, as the accessibility server asks: AppKit bridges its views' and elements' properties to
  /// it, Chromium's elements implement it. A child that doesn't (an object answering only part of the protocol) is read
  /// through its modern getters, each only if it has it: the walk never sends a selector an object doesn't answer (an
  /// unrecognized selector is an uncaught exception, the app's end).
  static func ns(_ node: NSObject, _ attribute: NSAccessibility.Attribute) -> Any? {
    if node.responds(to: legacyValue) { return node.accessibilityAttributeValue(attribute) }
    guard let getter = modernGetters[attribute], node.responds(to: NSSelectorFromString(getter.selector)) else { return nil }
    // Key-value coding calls the getter and boxes a BOOL or a rect, as the legacy API returns them.
    return node.value(forKey: getter.key)
  }

  static let legacyValue = NSSelectorFromString("accessibilityAttributeValue:")
  static let legacyActions = NSSelectorFromString("accessibilityActionNames")
  static let frameGetter = NSSelectorFromString("accessibilityFrame")
  /// The modern getter (its key-value key and selector) for each attribute the walk reads.
  static let modernGetters: [NSAccessibility.Attribute: (key: String, selector: String)] = [
    .role: ("accessibilityRole", "accessibilityRole"),
    .subrole: ("accessibilitySubrole", "accessibilitySubrole"),
    .title: ("accessibilityTitle", "accessibilityTitle"),
    .description: ("accessibilityLabel", "accessibilityLabel"),
    .help: ("accessibilityHelp", "accessibilityHelp"),
    .identifier: ("accessibilityIdentifier", "accessibilityIdentifier"),
    .value: ("accessibilityValue", "accessibilityValue"),
    .enabled: ("accessibilityEnabled", "isAccessibilityEnabled"),
    .children: ("accessibilityChildren", "accessibilityChildren"),
  ]
  /// The standard actions and their modern performers (the three every element has are left out, as `commonActions`).
  static let modernActions: [(name: String, performer: String)] = [
    ("AXPress", "accessibilityPerformPress"), ("AXIncrement", "accessibilityPerformIncrement"),
    ("AXDecrement", "accessibilityPerformDecrement"), ("AXConfirm", "accessibilityPerformConfirm"),
    ("AXCancel", "accessibilityPerformCancel"), ("AXShowMenu", "accessibilityPerformShowMenu"),
    ("AXRaise", "accessibilityPerformRaise"), ("AXPick", "accessibilityPerformPick"),
    ("AXDelete", "accessibilityPerformDelete"),
  ]

  /// The visible windows through the NSAccessibility protocol, `main` first (engine-owned windows left out).
  static func nsWindows(main: NSWindow, names: AXDumpNormalizer) -> AXDumpResult {
    var result = AXDumpResult()
    let others = NSApp.windows.filter { w in
      w !== main && w.isVisible && w.alphaValue > 0.01 && !(E2EDrivers.engineIntrospection?.isEngineOwnedWindow(w) ?? false)
    }
    var budget = maxNodes
    for (i, window) in ([main] + others).enumerated() {
      let root = nsNode(window, depth: 0, window: main.frame, names: names, budget: &budget)
      result.windows.append(AXDumpWindow(main: i == 0, root: root))
      result.stats.add(root, depth: 0, window: i == 0 ? main.frame.size : nil)
    }
    result.stats.windows = result.windows.count
    return result
  }

  static func nsNode(_ e: NSObject, depth: Int, window: CGRect, names: AXDumpNormalizer, budget: inout Int) -> AXDumpNode {
    budget -= 1
    var node = AXDumpNode()
    node.role = (ns(e, .role) as? String) ?? "?"
    node.subrole = nonEmpty(ns(e, .subrole) as? String)
    node.title = nonEmpty(ns(e, .title) as? String).map(names.text)
    node.label = nonEmpty(ns(e, .description) as? String).map(names.text)
    node.help = nonEmpty(ns(e, .help) as? String).map(names.text)
    node.identifier = nonEmpty(ns(e, .identifier) as? String).map(names.text)
    node.value = plain(ns(e, .value), names)
    node.enabled = (ns(e, .enabled) as? NSNumber)?.boolValue
    // What it lacks (every check is false for a full implementor, whose tree reads as before).
    let hasLegacy = e.responds(to: legacyValue)
    let hasFrame = e.responds(to: frameGetter)
    let conforms = e is NSAccessibilityProtocol
    var lacks: [String] = []
    if !hasLegacy { lacks.append("accessibilityAttributeValue:") }
    if !e.responds(to: legacyActions) { lacks.append("accessibilityActionNames") }
    if conforms && !hasFrame { lacks.append("accessibilityFrame") }
    if !lacks.isEmpty { node.partial = "\(NSStringFromClass(type(of: e))) lacks \(lacks.joined(separator: ", "))" }
    // Screen points, y up: as the window's top-left, y down.
    var screen: CGRect?
    if conforms, hasFrame, let element = e as? NSAccessibilityProtocol {
      screen = element.accessibilityFrame()
    } else if let p = (ns(e, .position) as? NSValue)?.pointValue, let s = (ns(e, .size) as? NSValue)?.sizeValue {
      screen = CGRect(origin: p, size: s)
    } else if !hasLegacy, hasFrame, let rect = (e.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue {
      screen = rect
    }
    if let f = screen { node.frame = CGRect(x: f.minX - window.minX, y: window.maxY - f.maxY, width: f.width, height: f.height) }
    if e.responds(to: legacyActions) {
      node.actions = e.accessibilityActionNames().map(\.rawValue).filter { !commonActions.contains($0) }.sorted()
    } else {
      // A modern-only element's actions are the performers it has, as the accessibility server lists them.
      node.actions = modernActions.filter { e.responds(to: NSSelectorFromString($0.performer)) }.map(\.name).sorted()
    }
    let kids = (ns(e, .children) as? [Any])?.compactMap { $0 as? NSObject } ?? []
    if kids.isEmpty { return node }
    if node.role == "AXWebArea" {
      node.skipped = "web content, \(kids.count)"
    } else if depth >= maxDepth || budget <= 0 {
      node.skipped = "limit, \(kids.count)"
    } else {
      for kid in kids { node.children.append(nsNode(kid, depth: depth + 1, window: window, names: names, budget: &budget)) }
    }
    return node
  }
  // MARK: The modern NSAccessibility getters

  /// A modern getter's value through key-value coding, only if the object has the getter (`selector`; the key is the
  /// same but for enabled's `isAccessibilityEnabled`): nil otherwise, never an unrecognized selector.
  static func md(_ e: NSObject, _ key: String, selector: String? = nil) -> Any? {
    guard e.responds(to: NSSelectorFromString(selector ?? key)) else { return nil }
    return e.value(forKey: key)
  }

  /// The visible windows through the modern getters, `main` first (engine-owned windows left out), as `nsWindows`.
  static func mdWindows(main: NSWindow, names: AXDumpNormalizer) -> AXDumpResult {
    var result = AXDumpResult()
    let others = NSApp.windows.filter { w in
      w !== main && w.isVisible && w.alphaValue > 0.01 && !(E2EDrivers.engineIntrospection?.isEngineOwnedWindow(w) ?? false)
    }
    var budget = maxNodes
    for (i, window) in ([main] + others).enumerated() {
      let root = mdNode(window, depth: 0, window: main.frame, names: names, budget: &budget)
      result.windows.append(AXDumpWindow(main: i == 0, root: root))
      result.stats.add(root, depth: 0, window: i == 0 ? main.frame.size : nil)
    }
    result.stats.windows = result.windows.count
    return result
  }

  /// Its children as the server gathers them: a view that isn't an element stands for its own (unignored) children.
  static func mdChildren(_ e: NSObject, depth: Int) -> [NSObject] {
    let kids = (md(e, "accessibilityChildren") as? [Any])?.compactMap { $0 as? NSObject } ?? []
    guard depth < maxDepth else { return kids }
    return kids.flatMap { kid -> [NSObject] in
      if let view = kid as? NSView, !view.isAccessibilityElement() { return mdChildren(view, depth: depth + 1) }
      return [kid]
    }
  }

  private static let allowedSelector = NSSelectorFromString("isAccessibilitySelectorAllowed:")

  /// The legacy action names it has, and each standard action whose modern performer its class overrides (an NSView's,
  /// an NSAccessibilityElement's or an NSObject's own default doesn't count: AppKit lists those only when overridden).
  /// An action whose performer the element refuses (`isAccessibilitySelectorAllowed(_:)` false) isn't one, even when the
  /// legacy list names it.
  static func mdActions(_ e: NSObject) -> [String] {
    var names = Set<String>()
    var refused = Set<String>()
    if e.responds(to: legacyActions) { names.formUnion(e.accessibilityActionNames().map(\.rawValue)) }
    let base: AnyClass = e is NSView ? NSView.self : e is NSAccessibilityElement ? NSAccessibilityElement.self : NSObject.self
    for (name, performer) in modernActions {
      let selector = NSSelectorFromString(performer)
      guard e.responds(to: selector) else { continue }
      if e.responds(to: allowedSelector) {
        typealias Allowed = @convention(c) (AnyObject, Selector, Selector) -> Bool
        let allowed = unsafeBitCast(e.method(for: allowedSelector), to: Allowed.self)
        if !allowed(e, allowedSelector, selector) { refused.insert(name); continue }
      }
      if class_getInstanceMethod(type(of: e), selector) != class_getInstanceMethod(base, selector) { names.insert(name) }
    }
    return names.subtracting(refused).filter { !commonActions.contains($0) }.sorted()
  }

  static func mdNode(_ e: NSObject, depth: Int, window: CGRect, names: AXDumpNormalizer, budget: inout Int) -> AXDumpNode {
    budget -= 1
    var node = AXDumpNode()
    node.role = (md(e, "accessibilityRole") as? String) ?? "?"
    node.subrole = nonEmpty(md(e, "accessibilitySubrole") as? String)
    node.title = nonEmpty(md(e, "accessibilityTitle") as? String).map(names.text)
    node.label = nonEmpty(md(e, "accessibilityLabel") as? String).map(names.text)
    node.help = nonEmpty(md(e, "accessibilityHelp") as? String).map(names.text)
    node.identifier = nonEmpty(md(e, "accessibilityIdentifier") as? String).map(names.text)
    node.value = plain(md(e, "accessibilityValue"), names)
    node.enabled = (md(e, "accessibilityEnabled", selector: "isAccessibilityEnabled") as? NSNumber)?.boolValue
    if let f = (md(e, "accessibilityFrame") as? NSValue)?.rectValue {
      node.frame = CGRect(x: f.minX - window.minX, y: window.maxY - f.maxY, width: f.width, height: f.height)
    }
    node.actions = mdActions(e)
    let kids = mdChildren(e, depth: depth)
    if kids.isEmpty { return node }
    if node.role == "AXWebArea" {
      node.skipped = "web content, \(kids.count)"
    } else if depth >= maxDepth || budget <= 0 {
      node.skipped = "limit, \(kids.count)"
    } else {
      for kid in kids { node.children.append(mdNode(kid, depth: depth + 1, window: window, names: names, budget: &budget)) }
    }
    return node
  }
}
