#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import AVFoundation
import DewCore
import LocalAuthentication

/// Developer tooling for visual verification without Screen Recording permission.
///
/// Launch flags (unknown flags are passed through by `LaunchOptions`):
/// - `--ui-demo` seeds demo workspaces/tabs when the library is empty.
/// - `--ui-demo-tabs=N` seeds N extra tabs (perf).
/// - `--ui-sidebar-placement=right` puts the sidebar there first (Settings › General "Sidebar position"), so every
///   scenario captures it on that side.
/// - `--ui-scenario=a,b,…|all` runs scenarios, capturing the main window after each into
///   `--ui-snapshot-dir=<dir>` (PNG via in-process `CGWindowListCreateImage`; open popovers into `<name>-popover<i>.png`,
///   mini-windows into `<name>-mini<i>.png`),
///   then quits unless `--ui-stay`. A fixed stand-in desktop is drawn under the Liquid Glass frame
///   (`AppState.showsStandInDesktop`), so the glass shows the same thing on any desktop, hidden or not.
@MainActor
enum UIScenarios {
  /// Scenarios the build adds to `Scenario`'s: an object found by name at run time, none in a build without them.
  static let extras = (NSClassFromString("DewUIScenarioExtras") as? NSObject.Type)?.init() as? any UIScenarioExtras

  /// Every scenario's name: `Scenario`'s, then `extras`'.
  static var allNames: [String] { Scenario.allCases.map(\.rawValue) + (extras?.names ?? []) }

  /// A scenario by its name, `Scenario`'s or one of `extras`'.
  @MainActor
  struct Named {
    let name: String

    init?(_ name: String) {
      guard Scenario(rawValue: name) != nil || UIScenarios.extras?.names.contains(name) == true else { return nil }
      self.name = name
    }

    func perform(app: AppState, window: NSWindow) async {
      if let scenario = Scenario(rawValue: name) {
        await scenario.perform(app: app, window: window)
      } else {
        await UIScenarios.extras?.perform(name, app: app, window: window)
      }
    }

    func reset(app: AppState) async {
      if let scenario = Scenario(rawValue: name) {
        await scenario.reset(app: app)
      } else {
        await UIScenarios.extras?.reset(name, app: app)
      }
    }
  }

  /// `--ui-snapshot-dir` (scenarios that record a sequence write into it themselves).
  static var snapshotDir = URL(fileURLWithPath: "/tmp/dew-ui-snapshots")
  /// Extensions `wsextensions` pinned (its cleanup unpins only those).
  static var pinnedByScenario: [String] = []
  /// The mock engine's extensions and their settings before `wssettingsunlisted` / `wssettingsnoneon` (their reset puts
  /// them back).
  static var extensionsBeforeScenario: (installed: [ExtensionInfo], settings: ExtensionSettings)?
  /// The side panel's width before `extensions` / `extensionsempty` / `extensionsscroll` set it to the usual 400 pt (600 pt
  /// for `extensionswide` / `extensionsnopm`).
  static var panelWidthBeforeScenario: CGFloat?
  /// The page `rowiconframes` adds (its reset closes it).
  static var rowIconFramesTab: UUID?

  /// Every view of `type` under `root`, depth first.
  static func views<T: NSView>(of type: T.Type, in root: NSView?) -> [T] {
    guard let root else { return [] }
    return root.subviews.flatMap { ([$0 as? T].compactMap { $0 }) + views(of: type, in: $0) }
  }

  /// No downloads left in the panel: running ones canceled, then every one cleared (the `downloads…` scenarios start
  /// and end with none, whatever ran before them).
  static func clearDownloads(_ app: AppState) async {
    for entry in app.downloads.activeEntries { entry.item?.cancel() }
    try? await Task.sleep(for: .milliseconds(100))
    app.downloads.clearInactive()
  }
  /// The pages with no icon of their own the `dewmark…` scenarios add (`addMarkPages`).
  static var markPages: [BrowserTab] = []
  /// The app icon before `dewmarklive` switched it (its reset picks it again).
  static var iconBefore: AppIconController.Choice?

  /// Pages with no icon of their own, in `ws`: a New Page (shown) and Acknowledgements (Dew's own), a site with no
  /// favicon (no such site: Google's service has nothing for it either), and a file on the Mac.
  static func addMarkPages(app: AppState, in ws: Workspace) {
    let pages: [(URL, String)] = [(BrowserTab.newPageURL, "New Page"), (URL(string: "dew://acknowledgements")!, "Acknowledgements"),
                                  (URL(string: "https://wiki.intranet.invalid/")!, "Team wiki"),
                                  (URL(fileURLWithPath: "/Users/me/notes.html"), "notes.html")]
    for (url, title) in pages {
      let tab = BrowserTab(url: url, title: title)
      ws.addToTabs(tab)
      markPages.append(tab)
    }
    if let newPage = markPages.first { app.actions.goToTab(newPage) }
    app.refreshDisplayedTabs(immediately: true)
  }
  /// The incognito workspace the `wsoverview…` scenarios add.
  static var overviewIncognito: Workspace?
  /// The workspaces `wsoverviewlong…` adds, so the strip runs past the sheet (their reset deletes them).
  static var overviewExtra: [Workspace] = []
  /// Expert Mode before `keycapscheatsheet*` turned it on (their reset puts it back).
  static var expertModeBefore: Bool?
  /// The remaps before an anywhere… scenario changed them (Delete workspace on ⌥⌘N).
  static var remapsBefore: [String: [Shortcut]]?
  /// The sidebar's width before `appletsfournarrow` narrowed it (its reset puts it back).
  static var sidebarWidthBefore: CGFloat?
  /// The workspace `extghostswitch` left (its reset goes back).
  static var extGhostHome: Workspace?
  /// The Side pages `toolbarrowplain` / `toolbarrowext` / `toolbarrownarrow` moved to Main (their reset moves them back).
  static var sideTabsMoved: [BrowserTab] = []
  /// The importer's locator before `importoptions*` pointed it at an empty home, and that home (their reset puts the
  /// locator back and removes the home).
  static var importLocatorBefore: BrowserImportLocator?
  static var importHome: URL?
  /// `sigmaosfolder`'s stand-in home for SigmaOS's container (a folder of its own in the home folder).
  static let sigmaOSStandInHome = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Dew Scenario", isDirectory: true)

  static var importWindowBefore: (window: NSWindow, frame: NSRect)?
  /// The page `visitname*` / `hindsight*` found the shown tab on, for after.
  static var visitNameTabURL: URL?

  /// Runs the shown `BasicButton` with accessibility id `id` in `window` as its click would.
  static func press(_ id: String, in window: NSWindow) {
    func find(_ view: NSView) -> BasicButton? {
      if let button = view as? BasicButton, button.accessibilityIdentifier() == id, !button.isHiddenOrHasHiddenAncestor {
        return button
      }
      return view.subviews.lazy.compactMap(find).first
    }
    guard let root = window.contentView, let button = find(root) else {
      NSLog("UIScenarios: no shown button %@", id)
      return
    }
    button.action?()
  }

  static func run(app: AppState, window: NSWindow, options: LaunchOptions) {
    let flags = options.passthroughSwitches
    // Explicit, interactive setup for the signed app identity; never request persistent TCC grants during suites.
    // Use only after camera, microphone and screen-recording permissions are authorized for testing.
    if flags["ui-request-media-permissions"] != nil {
      Task { @MainActor in
        for kind: AVMediaType in [.audio, .video] {
          if AVCaptureDevice.authorizationStatus(for: kind) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: kind)
          }
        }
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        let status = "media permissions: microphone=\(AVCaptureDevice.authorizationStatus(for: .audio).rawValue) camera=\(AVCaptureDevice.authorizationStatus(for: .video).rawValue) screen=\(CGPreflightScreenCaptureAccess())\n"
        FileHandle.standardError.write(Data(status.utf8))
      }
      return
    }
    if let out = flags["ui-dump-session"].flatMap({ $0 }) {
      // Session-restore check: dump what was restored (counts + structure), then quit.
      let lib = app.library
      let summary: [String: Any] = [
        "workspaces": lib.workspaces.map { ws in
          ["title": ws.title ?? "", "tabs": ws.tabs.count, "children": ws.tabs.filter(\.isSubTab).count,
           "side": ws.tabs.filter(\.displayInSideView).count, "locked": ws.tabs.filter(\.pinned).count,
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
    if let placement = flags["ui-sidebar-placement"].flatMap({ $0 }).flatMap(SidebarPlacement.init(rawValue:)) {
      app.sidebarPlacement = placement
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
    let names = list == "all" ? allNames : list.split(separator: ",").map(String.init)
    let stay = flags["ui-stay"] != nil
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(900))
      for name in names {
        guard let scenario = Named(name) else { continue }
        await scenario.perform(app: app, window: window)
        nameIncognitoWorkspaces(app)
        try? await Task.sleep(for: .milliseconds(700))
        // A typed scenario whose text never reached its field: said, and listed for `ui-snapshots.sh` to fail on.
        if let mismatch = typedFieldMismatch(name, window: window) {
          FileHandle.standardError.write(Data("ui-scenarios: \(mismatch)\n".utf8))
          let list = dir.appendingPathComponent("typed-fields-empty.txt")
          let before = (try? String(contentsOf: list, encoding: .utf8)) ?? ""
          try? (before + mismatch + "\n").write(to: list, atomically: true, encoding: .utf8)
        }
        WindowSnapshot.write(window: window, to: dir.appendingPathComponent("\(name).png"))
        // A Tips card floats in a panel of its own: drawn into the snapshot where it is (`<name>-card.png`: close up).
        HintScenarios.writeSnapshot(name: name, window: window, dir: dir)
        // Popovers are windows of their own (Workspace Settings, tooltips): `<name>-popover<i>.png`.
        let popovers = NSApp.windows.filter {
          $0 !== window && $0.isVisible && ($0 is ToolTipWindow || String(describing: type(of: $0)).contains("Popover"))
        }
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

  /// The mock engine's extensions Dew knows (1Password, uBlock Origin Lite…) get their real icons from the app's assets
  /// instead of the mock's colored circles.
  @MainActor
  static func giveKnownExtensionsTheirIcons(_ app: AppState) {
    guard let mock = (app.engine.underlying as? MockBrowserEngine)?.mockExtensions else { return }
    for known in ExtensionDefaults.passwordManagers + ExtensionDefaults.adBlockers {
      guard let name = known.assetName, let image = NSImage(named: name), let tiff = image.tiffRepresentation,
            let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
      mock.setIconPNG(known.id, png)
    }
  }

  /// Waits (up to 5 s) until no tile the favorite picker shows is still loading its icon, the network's included: a tile
  /// whose icon came in late drew the globe in one run's capture and the site's icon in another's.
  @MainActor
  static func waitForPickerIcons(window: NSWindow) async {
    func picker(in view: NSView) -> FavoritePickerView? {
      (view as? FavoritePickerView) ?? view.subviews.lazy.compactMap(picker(in:)).first
    }
    guard let found = ([window] + NSApp.windows).lazy.compactMap({ $0.contentView.flatMap(picker(in:)) }).first else { return }
    for _ in 0..<50 {
      let loading = found.shownSections.flatMap(\.choices).contains {
        FaviconLoader.shared.rowIcon(engineImage: nil, faviconURL: $0.faviconURL, pageURL: $0.url, isPrivate: false) == .loading
      }
      if !loading { break }
      try? await Task.sleep(for: .milliseconds(100))
    }
    try? await Task.sleep(for: .milliseconds(200))   // the tiles redraw
  }

  /// An incognito workspace gets its name and emoji at random (`RandomWorkspaceNames`), so two runs' captures of one
  /// would differ by them: one a scenario made, still on its random pair, takes the name and emoji the shell and top bar
  /// captures give theirs. One the scenario named itself (Research, Kept) keeps its own.
  @MainActor
  static func nameIncognitoWorkspaces(_ app: AppState) {
    let random = Set(RandomWorkspaceNames.all.map { "\($0.icon) \($0.title.lowercased())" })
    for ws in app.library.workspaces where ws.isPrivate {
      guard let title = ws.title, let icon = ws.icon, random.contains("\(icon) \(title.lowercased())") else { continue }
      ws.title = "Pixel private"
      ws.icon = "🎨"
    }
  }

  /// Every page and favorite in the library on a well-known site gets that site's bundled icon (`signin-fav-<name>`) as
  /// the icon its row or tile asks the network for (Google's service; a favorite asks the site's own `/favicon.ico`
  /// first), so it draws the same icon every run. The network doesn't always send the same file: Google's service sent
  /// youtube.com's in two encodings, which differ along the icon's edge, and a pixel capture then differed between two
  /// runs of one build. Lazy Search's rows ask by another key (`FaviconURL.forPage`: a page's site, and Google's own
  /// icon for every Google site), which gets the bundled icon of the site that key names, so it's what the network
  /// would send there: Google's on Gmail's row, and nothing for a site Dew ships no icon for (nytimes.com, though
  /// cooking.nytimes.com has one). The search engine's row asks the same way for its search page's icon.
  @MainActor
  static func giveKnownSitesFixedIcons(_ app: AppState) {
    let loader = FaviconLoader.shared
    func bundled(_ url: URL) -> NSImage? {
      SetupPreviewSpec.bundledFavicon(for: url).flatMap { NSImage(named: "signin-fav-\($0)") }
    }
    var pages: [(url: URL, isFavorite: Bool)] = (app.library.allTabs + app.library.allFavorites)
      .filter { $0.faviconURL == nil }.compactMap { tab in tab.url.map { ($0, tab.isFavorite) } }
    if let engine = app.commandSystem?.env.settings.settings.preferredSearchEngine, case .favicon(let page, _) = engine.icon {
      pages.append((page, false))
    }
    for (url, isFavorite) in pages {
      if let image = bundled(url) {
        if let site = FaviconLoader.faviconURL(forSite: url) { loader.store(image, for: site) }
        // A favorite's own icon, where `FaviconLoader` looks first: `/favicon.ico` at the page's origin.
        if isFavorite, let host = url.host(), let own = URL(string: "\(url.scheme ?? "https")://\(host)/favicon.ico") {
          loader.store(image, for: own)
        }
      }
      guard let key = FaviconURL.forPage(url), key != FaviconLoader.faviconURL(forSite: url) else { continue }
      let named = key.host() == "www.google.com" && key.path == "/favicon.ico" ? "www.google.com"
        : URLComponents(url: key, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "domain" }?.value
      if let named, let site = URL(string: "https://\(named)"), let image = bundled(site) {
        loader.store(image, for: key)
        // Lazy Search keeps the icons it loaded: one an earlier step had from the network gives way too.
        app.commandSystem?.imageCache.store(image, for: key)
      }
    }
  }

  /// Scrolls every Settings page under `view` (a scroll view the page's height, or `height`) to its end.
  @MainActor
  static func scrollToBottom(in view: NSView?, height: CGFloat = SettingsMetrics.pageHeight) {
    guard let view else { return }
    if let scroll = view as? NSScrollView, abs(scroll.contentView.bounds.height - height) < 2,
       let document = scroll.documentView {
      let end = document.isFlipped ? max(0, document.bounds.height - scroll.contentView.bounds.height) : 0
      scroll.contentView.scroll(to: NSPoint(x: 0, y: end))
      scroll.reflectScrolledClipView(scroll.contentView)
    }
    view.subviews.forEach { scrollToBottom(in: $0, height: height) }
  }

  /// Types `text` as posted keys into the key window: into the editable field whose placeholder is `placeholder` (made
  /// first responder), or wherever the focus is (`nil`).
  @MainActor
  static func typeText(_ text: String, intoFieldWithPlaceholder placeholder: String?, window: NSWindow) {
    let target = NSApp.keyWindow ?? window
    if let placeholder {
      func field(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable, field.placeholderString == placeholder { return field }
        return view.subviews.lazy.compactMap(field(in:)).first
      }
      if let found = ([target, window] + NSApp.windows).lazy.compactMap({ $0.contentView.flatMap(field(in:)) }).first {
        found.window?.makeFirstResponder(found)
        for character in text { postKey(String(character), window: found.window ?? target) }
        return
      }
    }
    for character in text { postKey(String(character), window: target) }
  }

  /// Settings › Shortcuts scrolled until `id`'s row is in sight (the list is lazy: rows further down aren't there yet).
  @MainActor
  static func scrollShortcuts(to id: CommandID, window: NSWindow) async {
    guard let list = UIAnchors.frame("preferences.shortcuts.list", in: window) else { return }
    @MainActor func inSight() -> Bool {
      UIAnchors.frame("preferences.shortcuts.row.\(id.rawValue)", in: window).map { list.insetBy(dx: -1, dy: 1).contains($0) } ?? false
    }
    // As the E2E specs scroll it (scroll events at the list), which reach a background Dew's list.
    for _ in 0..<60 where !inSight() {
      await E2EInput.smoothScroll(dy: -(list.height / 3), at: NSPoint(x: list.midX, y: list.midY), in: window, duration: 0.15)
      try? await Task.sleep(for: .milliseconds(100))
    }
  }

  /// Puts `text` in `field` as typing would: the field takes the focus and its editor inserts the text (its delegate
  /// sees the change). Posted keys into the key window when there is no field.
  @MainActor
  static func insertText(_ text: String, into field: NSTextField?, window: NSWindow) {
    guard let field, let host = field.window, host.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
      for character in text { postKey(String(character), window: NSApp.keyWindow ?? window) }
      return
    }
    editor.insertText(text, replacementRange: editor.selectedRange())
  }

  /// What each scenario types into a field, by name. Its capture is of that text, so the runs that capture it check the
  /// field has it (`typedFieldMismatch`) rather than capture a field still on its placeholder.
  static let typedText = ["commandtyped": "wiki", "commandlocked": "wiki", "commandlockedside": "wiki", "privatesearch": "wiki",
                          "privatehistory": "pull", "privatecommand": "incog", "wsoverviewsearch": "git", "appletpickertyped": "lin"]

  /// Why scenario `name`'s focused field doesn't hold what it typed (`typedText`), or nil when it does or it types
  /// nothing. The field may show more after it (Lazy Search completes an address inline).
  @MainActor
  static func typedFieldMismatch(_ name: String, window: NSWindow) -> String? {
    guard let text = typedText[name] else { return nil }
    guard let editor = window.firstResponder as? NSTextView else { return "\(name): no field has the focus to hold \"\(text)\"" }
    return editor.string.lowercased().hasPrefix(text) ? nil : "\(name): the field has \"\(editor.string)\", not \"\(text)\""
  }

  /// Types `text` into `window`'s focused field, a key at a time. Posted keys while Dew is the active app (the real
  /// input path: monitors, pipeline, field). A background run's Dew is never active, and AppKit drops a plain key when no
  /// window is key, so there the field's editor inserts each key itself once it has the focus.
  @MainActor
  static func typeIntoFocusedField(_ text: String, window: NSWindow) async {
    if NSApp.isActive {
      for character in text { postKey(String(character), window: window) }
      return
    }
    for _ in 0..<50 where !(window.firstResponder is NSTextView) { try? await Task.sleep(for: .milliseconds(20)) }
    guard let editor = window.firstResponder as? NSTextView else { return }
    for character in text { editor.insertText(String(character), replacementRange: editor.selectedRange()) }
  }

  /// Scrolls every scroll view taller than 200 pt that starts right of `minX` in the window down by `amount` (the side
  /// panel's list).
  @MainActor
  static func scrollDown(in view: NSView?, by amount: CGFloat, rightOf minX: CGFloat) {
    guard let view else { return }
    if let scroll = view as? NSScrollView, scroll.bounds.height > 200, scroll.convert(scroll.bounds, to: nil).minX > minX,
       let document = scroll.documentView {
      let clip = scroll.contentView
      let limit = max(0, document.frame.height - clip.bounds.height)
      let y = document.isFlipped ? min(limit, clip.bounds.minY + amount) : max(0, clip.bounds.minY - amount)
      clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
      scroll.reflectScrolledClipView(clip)
    }
    view.subviews.forEach { scrollDown(in: $0, by: amount, rightOf: minX) }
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
    case main, themed, hover, split, floating, drag, error, certdate, certdatedark, certdateclock, certdateclockdark, popup, popupdark, toast, toasts, toastshover, toastsdark, toastkeys, toastkeysdark, savefailed, savefaileddark, sigmaospwfailmodal, sigmaostouchid, sidehome, sidehomedark, keycapsprefs, keycapsprefsdark, keycapscheatsheet,
      keycapscheatsheetdark, keycapscommands, keycapscommandsdark, anywhereclash, anywhereclashdark, anywhererefused, anywhererefuseddark, find, newpage, dark, confirm, downloads, downloadsstates, downloadsstatesdark, downloadshover, downloadshoverdark, downloadsempty, downloadsemptydark, flaggeddownload, flaggeddownloaddark, quitdownloads, extensions, extensionsdark, extensionsempty, extensionsscroll, extensionswide, extensionsnopm, miniwindow, minilinktip,
      wsicon, wssettings, wssettingsunlisted, wssettingsnoneon, wsrename, wsiconanim, rename, rowiconframes, select, collapsed, loading, fullscreen, focus,
      commandbar, commandtyped, commandpalette, editurl, cheatsheet, cheatsheetscrolled, htmlfullscreen, emptyworkspace, onboarding, setup, setupapps, setupardia, setupdia, setupsigmaos, setupprofiles, setupblocker,
      solid, preferences, floatingopen, focusopen, floatingopendark, peekframes, slideframes, bigswitch, nowplaying, nowplayingdark, extghost,
      extghostback, extghostfloat, extghostinstall, extghostswitch, commandlocked, commandlockedside, commandpin, toastpinned,
      appletsempty, appletsone, appletstwo, appletsthree, favorites, appletopen, appletsfour, appletpicker, appletpickertyped, appletdrop, appletsdark, appletsownprofile,
      appletnumbers, appletreorder, appletsfive, appletdropthree, appletdropone, appletdropempty, appletsfournarrow, sidebarresizing, appletsemptyresizing, appletcolumnframes,
      appletsprivate, appletsprivateopen, appletsprivateempty,
      wsextensions, whatsnew, whatsnewearlier, whatsnewlong, whatsnewlongend, whatsnewcode, whatsnewcodedark, updateready, updatereadyanim, updatereadywide, updatereadynarrow, updatereadydark, updatereadylight, updatereadymagicdark, updaterestarting, updatedownloading, updatedownloadingdark, updatecouldntdownload, updatecouldntdownloaddark, updatechecking, updatecheckingdark, updateuptodate, updateuptodatedark, updatecouldntcheck, updatecouldntcheckdark, privatews, privatesearch, privatewsdark, privatethemed, privatesplit, privatenewpage, privatenewpagetyped, privatenewpagereused, privateleft, privatefloating,
      privatecommand, privateshortcut, privatequiet, darkmac,
      longlist, longlistend, longlistside, longlistsideone, longlistfresh, longlistfade, longlistdrag, longlistdragempty,
      privatehistory, syncprefs, autosyncprefs, privatebadgesdark, privatebadgesin, privatebadges,
      prefslinks, prefsdewagent, prefsaccount, prefsshortcuts, prefswebsites, prefswebdata, prefsprofiles, prefspasswords, prefsadvanced, prefsadvancedend, askdew, askdewtyped, askdewsent,
      prefslook, prefslookdark, prefssitesearch, prefssitesearchdark, prefscustomengine, prefstranslatetyped, themepicker, themepickerdark, themegradient, themegradientdark, themenewpage, themeprefs,
      themepickerprivate, themepickerprivatemacdark, themesolid, themesoliddark, themefloating, themefloatingdark,
      wsthemeplain, wsthemeplaindark, wsthemewindow, wsthemewindowdark, wsthemerow, wsthemerowdark, wsthemerowplain,
      wsthemepicker, wsthemepickerdark, wsthemefirst, wsthemesearch, wsthemeprefs, wsthemelight, wsthemepersonal, wsthemepersonalall,
      wsthemenew, wsthemenewpicked, wsthemecolors, wsthemecolorsdark, wsthemerowsage, wsthemerowsagedark, wsthemepersonalnone,
      wsthemepickerswatch, wsthemepickerswatchdark, wsthemenewreturn,
      sidebarall, sidebaralldark, sidebarhover, sidebarhoverdark, longlistupdate, longlistupdatedark,
      toolbarrow, toolbarrowdark, toolbarrowplain, toolbarrowext, toolbarrowextdark, toolbarrownarrow,
      folders, foldersdark, foldershover, foldershoverdark, dividerhover, dividerhoverdark, folderpeek, folderpeekdark, folderpeekdivider,
      sideswitchframes,
      stripfolder, stripallpages, fullscreenmenubar,
      wsrowrest, wsrowrestdark, wsrowbubble, wsrow, wsrowdark, wsrowcmd, wsrowcmddark, wsrowhidden, wsrownarrow, wsrowtwo, wsrowmany,
      wsrowclip, wsrowclipdark,
      peek, wshud, sitesettings, importfile, importfilemany, importfileproblem, importfilenone, importsheet, importsheetmany, importsheetshort, importmorebrowsers, setupmorebrowsers, importoptions, importoptionsdark, importoptionschrome, importempty, importpasswords, importpasswordsdark,
      importpasswordschrome, importpasswordschromedark, importpasswordssigmaos, importpasswordssigmaosdark, importpasswordssigmaoszero, renamemodal, listmodal, lockedurl,
      guidedrop, guidelow, guidescreen, guideswitch, guidemic, guidefolders, guidefoldersindew, guidefoldersclosed, guidegranted, guidelater,
      guideindew, guiderelaunch, guideclosed, guidedark, signin, signindark, dewmark, dewmarkdark, dewmarkoverview, dewmarkoverviewdark, dewmarklive, dewmarkloading, dewmarksearch, dewmarksearchdark,
      guideopening, guideopeningdark, folderguide, folderguidefirst, folderguidesecond, folderguidelow, sigmaosfolder,
      setupchromeauthorize, importchromeauthorize, importchromewaiting, migrationmodal,
      promptcam, promptcamdark, promptcammic, promptcammicdark, promptscreen, promptscreendark,
      promptnotescreen, promptnotecammic, promptnotemiconly, promptnotescreendark, promptnotecammicdark, promptnotemiconlydark,
      promptlocation, promptnotifications, promptclipboard, promptcamoldengine,
      screenpicker, screenpickerdark, screenpickerwindow, screenpickerwindowdark, screenpickerthispage, screenpickerthispagedark,
      screenpickerscreen, screenpickerscreendark, screensharing, screensharingdark, screensharingstop, screensharingstopdark,
      extneedsyoutoast, extneedsyou, extneedsyouprompt, extasksformore, extasksremoval,
      extsyncadded, extsyncaddedone, extuninstalled, extuninstalledsynced,
      extlaunch, extlaunchdark, swipechain,
      wsoverview, wsoverviewdark, wsoverviewsearch, wsoverviewdrag, wsoverviewend, wsoverviewlong, wsoverviewlongkeys,
      shelvesempty, shelves, shelvesdark, shelfpicker, shelfpickerdark, shelfopenconfirm, shelfopenedfolder, shelvesstarlead, shelvesstarlist, shelvesstarchip, shelvestophit, shelvesimported, tagshelves, shelfpickeralso, shelveshashlead, shelvesexportcommand, shelvesexported, shelfrename, shelfrenameedit, shelfnameedit, newshelfedit,
      visitnamehere, visitnameleft, visitnameback, hindsightread, hindsightaddress,
      quickempty, quickemptyrebound, quickemptyunbound, quickemptylive, quickemptynarrowed, quickemptywidened, shelvesemptyunbound,
      bookmarksempty, bookmarksemptyunbound,
      sidetipbar, sidetipbardark, sidetipbarnarrow, sidetipnewpage, sidetipnewpagedark, sidetipnewpagewide, sidetipside, sidetipprivate,
      hintcard, hintcarddark, hintrow, hintrowdark, hintlong, hintnarrow, hintmastered, hintclick, hintchecks, hintrealclick, hintentrance, tourdraw,
      tourstep1, tourstep1dark, tourstep2, tourstep2dark, tourstep3, tourstep3dark, tourstep4, tourstep5, tourstep5dark, toursidebar, toursidebar2, toursidebar3, toursidebar4, tourrow, tourhop, tourhopback,
      tourfinale, tourfinaledark

    @MainActor
    func perform(app: AppState, window: NSWindow) async {
      let ws = app.currentWorkspace
      switch self {
      case .extlaunch, .extlaunchdark:
        // The extension launcher (a list modal), light and dark, the first row highlighted.
        let dark = self == .extlaunchdark
        app.preferences.colorScheme = dark ? .dark : .light
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.updatePalette()
        UIScenarios.giveKnownExtensionsTheirIcons(app)
        app.commandSystem?.env.modals.present(.extensionLauncher)
        try? await Task.sleep(for: .milliseconds(600))
      case .extasksformore, .extasksremoval:
        // An extension's own request (its permissions.request / uninstallSelf), asked in Dew's prompt (light).
        app.preferences.colorScheme = .light
        app.updatePalette()
        UIScenarios.giveKnownExtensionsTheirIcons(app)
        (app.engine.underlying as? MockBrowserEngine)?.mockExtensions.simulateExtensionPrompt(
          self == .extasksformore ? .permissions : .removal, extensionID: "aeblfdkhhhdcdjpifhhbdiojplfjncoa",
          lines: self == .extasksformore ? ["Read and change your bookmarks", "Read your browsing history"] : [])
        try? await Task.sleep(for: .milliseconds(500))
      case .extsyncadded, .extsyncaddedone, .extuninstalled, .extuninstalledsynced:
        // Live sync's extension toasts (light): the account's extensions came in from another Mac (three, one), and an
        // uninstall here, with sync off and on (`SyncedExtensionInstalls`).
        app.preferences.colorScheme = .light
        app.updatePalette()
        let toast: ToastRequest
        switch self {
        case .extsyncadded: toast = ExtensionsSystem.syncedInstallsToast(count: 3, firstName: "Dark Reader")
        case .extsyncaddedone: toast = ExtensionsSystem.syncedInstallsToast(count: 1, firstName: "Dark Reader")
        case .extuninstalled: toast = ExtensionsSystem.uninstalledToast(name: "Dark Reader", fromOtherMacs: false)
        default: toast = ExtensionsSystem.uninstalledToast(name: "Dark Reader", fromOtherMacs: true)
        }
        app.extensions?.context.showToast(toast)
        try? await Task.sleep(for: .milliseconds(600))
      case .extneedsyoutoast, .extneedsyou, .extneedsyouprompt:
        // uBlock Origin Lite's update asked for every site and Chrome turned it off (light): the one-time toast, its
        // grayed "!" icon pinned in the title row and in the manager, and Dew's prompt with what it asks for.
        app.preferences.colorScheme = .light
        app.updatePalette()
        UIScenarios.giveKnownExtensionsTheirIcons(app)
        let ubol = ExtensionDefaults.recommendedAdBlockerID
        (app.engine.underlying as? MockBrowserEngine)?.mockExtensions
          .simulatePermissionsIncrease(ubol, newPermissions: ["Read and change all your data on all websites"])
        try? await Task.sleep(for: .milliseconds(300))
        if let ws, let model = app.extensions?.model, !model.isPinned(ubol, in: ws.id) {
          model.setPinned(ubol, in: ws.id, pinned: true)
          UIScenarios.pinnedByScenario.append(ubol)
        }
        if self == .extneedsyou {
          app.rightPanel.sideViewType = .extensions
          app.rightPanel.showing = true
        }
        if self == .extneedsyouprompt { app.extensions?.reviewNewPermissions(ubol) }
        try? await Task.sleep(for: .milliseconds(500))
      case .sidetipbar, .sidetipbardark, .sidetipbarnarrow, .sidetipnewpage, .sidetipnewpagedark, .sidetipnewpagewide, .sidetipside, .sidetipprivate,
           .hintcard, .hintcarddark, .hintrow, .hintrowdark, .hintlong, .hintnarrow, .hintmastered, .hintclick, .hintchecks, .hintrealclick, .hintentrance, .tourdraw,
           .tourstep1, .tourstep1dark, .tourstep2, .tourstep2dark, .tourstep3, .tourstep3dark, .tourstep4, .tourstep5, .tourstep5dark, .toursidebar, .toursidebar2, .toursidebar3, .toursidebar4, .tourrow, .tourhop, .tourhopback,
           .tourfinale, .tourfinaledark:
        // The Tips cards over the demo data (`HintScenarios`): the hint card beside the New Page row and beside the
        // active page's row, a long one, one in the narrowest window, one going home, one clicked; the tour's three steps
        // and its last card. Light, and `…dark`. `hintentrance` and `tourdraw` record the motion as frames.
        await HintScenarios.perform(rawValue, app: app, window: window)
      case .guidedrop, .guidelow, .guidescreen, .guideswitch, .guidemic, .guidefolders, .guidefoldersindew, .guidefoldersclosed, .guidegranted,
           .guidelater, .guideindew, .guiderelaunch, .guideclosed, .guidedark:
        // The guide's strip in each of its states, docked to a stand-in for System Settings' window
        // (`PermissionGuideSnapshots`: `<name>-docked.png`, `<name>-guide.png`).
        typealias R = PermissionGuide.Request
        // The strip follows the Mac's appearance, not the app's: forced dark here (`PermissionGuide.appearanceOverride`).
        if self == .guidedark { PermissionGuide.appearanceOverride = NSAppearance(named: .darkAqua) }
        let dir = UIScenarios.snapshotDir
        switch self {
        case .guidedrop, .guidedark:
          await PermissionGuideSnapshots.run(R(permission: .fullDiskAccess),
                                             phase: .waiting, pane: .fullDiskAccess, name: rawValue, dir: dir)
        case .guidelow:
          // System Settings' window 60 pt above the Dock: short of room, the strip over its bottom by what it's short.
          await PermissionGuideSnapshots.run(R(permission: .fullDiskAccess), phase: .waiting, pane: .fullDiskAccess,
                                             atScreenBottom: true, name: rawValue, dir: dir)
        case .guidescreen:
          await PermissionGuideSnapshots.run(R(permission: .screenRecording), phase: .waiting,
                                             pane: .screenRecording, name: rawValue, dir: dir)
        case .guideswitch:
          var camera = R(permission: .camera)
          camera.step = (1, 2)
          await PermissionGuideSnapshots.run(camera, phase: .waiting, pane: .camera, name: rawValue, dir: dir)
        case .guidemic:
          var mic = R(permission: .microphone)
          mic.step = (2, 2)
          await PermissionGuideSnapshots.run(mic, phase: .waiting, pane: .camera, name: rawValue, dir: dir)
        case .guidefolders:
          await PermissionGuideSnapshots.run(R(permission: .filesAndFolders(appName: "Google Chrome")),
                                             phase: .waiting, pane: .filesAndFolders, name: rawValue, dir: dir)
        case .guidefoldersindew, .guidefoldersclosed:
          // Files & Folders: back in Dew with Chrome's switch still off (Dew tries again as it comes to the front), or
          // System Settings closed while it waits.
          await PermissionGuideSnapshots.run(R(permission: .filesAndFolders(appName: "Google Chrome")), phase: .waiting,
                                             settingsGone: self == .guidefoldersclosed, waitingInDew: self == .guidefoldersindew,
                                             pane: .filesAndFolders, name: rawValue, dir: dir)
        case .guidegranted:
          await PermissionGuideSnapshots.run(R(permission: .camera), phase: .granted,
                                             pane: .camera, name: rawValue, dir: dir)
        case .guidelater:
          // Full Disk Access on with macOS's own "Quit & Reopen" up: Later.
          await PermissionGuideSnapshots.run(R(permission: .fullDiskAccess), phase: .granted, asksForLater: true,
                                             pane: .fullDiskAccess, name: rawValue, dir: dir)
        case .guideindew:
          // Back in Dew before macOS shows Dew the switch: "isn't on yet", the reopen offered too.
          await PermissionGuideSnapshots.run(R(permission: .screenRecording), phase: .waiting, waitingInDew: true,
                                             pane: .screenRecording, name: rawValue, dir: dir)
        case .guiderelaunch:
          await PermissionGuideSnapshots.run(R(permission: .screenRecording),
                                             phase: .needsRelaunch, pane: .screenRecording, name: rawValue, dir: dir)
        default:
          await PermissionGuideSnapshots.run(R(permission: .microphone), phase: .waiting,
                                             settingsGone: true, pane: .camera, name: rawValue, dir: dir)
        }
      case .folderguide, .folderguidefirst, .folderguidesecond, .folderguidelow, .sigmaosfolder:
        // Safari's folder panel (the real one) with its guide docked under it (`ImportFolderGuide`): one folder, step 1
        // and 2 of 2, and at the screen's bottom edge (the strip inside, pointing down). Never authorizes: it's closed
        // after the capture. `<name>.png` is Dew's own capture of the two windows; `<name>-window.txt` the panel's window
        // number, for a capture from outside (`screencapture -l`, which takes the panel's own drawing too).
        app.preferences.colorScheme = .light
        app.updatePalette()
        let locator = BrowserImportLocator()
        let second = self == .folderguidesecond
        var folder = second ? locator.safariContainer : locator.dataDirectory(for: .safari)
        let names = second ? "tabs and logins" : self == .folderguide ? "bookmarks" : "bookmarks and history"
        let step: (index: Int, count: Int)? = self == .folderguide ? nil : (second ? 2 : 1, 2)
        var prompt = ImportFolderPanel.Prompt(line: "Click **Authorize** to import your \(names)", step: step)
        if self == .sigmaosfolder {
          // SigmaOS's import (setup's and the import window's, `ImportSystem.authorizeFolders`): its container's Data
          // folder, here a stand-in with SigmaOS's layout under the home folder, so the panel's columns read like a real
          // one (the snapshot host has no SigmaOS; the reset removes it).
          let home = UIScenarios.sigmaOSStandInHome
          folder = SigmaOSStoreLocator(homeDirectory: home).containerDataDirectory(bundleID: SigmaOSStoreLocator.releaseBundleID)
          for sub in ["Library/Application Support/SigmaOS", "Documents/DataStores", "Library/Preferences"] {
            try? FileManager.default.createDirectory(at: folder.appendingPathComponent(sub), withIntermediateDirectories: true)
          }
          prompt = ImportFolderPanel.Prompt(line: "Click **Authorize** to import from SigmaOS", step: nil)
        }
        Task { @MainActor in _ = await ImportFolderPanel.authorize(folder, prompt: prompt) }
        try? await Task.sleep(for: .milliseconds(1500))
        guard let panel = NSApp.windows.first(where: { $0 is NSOpenPanel && $0.isVisible }) else { break }
        if self == .folderguidelow, let visible = panel.screen?.visibleFrame {
          panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: visible.minY))
          try? await Task.sleep(for: .milliseconds(600))
        }
        let dir = UIScenarios.snapshotDir
        try? "\(panel.windowNumber)\n".write(to: dir.appendingPathComponent("\(rawValue)-window.txt"), atomically: true, encoding: .utf8)
        PermissionGuideSnapshots.compose([panel] + (panel.childWindows ?? []), to: dir.appendingPathComponent("\(rawValue)-dew.png"))
        let geometry = "panel \(panel.frame) screen \(panel.screen?.visibleFrame ?? .zero)\n"
          + (panel.childWindows ?? []).map { "strip \($0.frame) visible \($0.isVisible)\n" }.joined()
        try? geometry.write(to: dir.appendingPathComponent("\(rawValue)-geometry.txt"), atomically: true, encoding: .utf8)
        // Time for the capture from outside, and for the panel to list the folder.
        try? await Task.sleep(for: .seconds(5))
        // The screen as it is (Dew's own windows, the panel's drawing included; `--e2e-screen-capture`): `<name>-screen.png`.
        if let screen = panel.screen, let image = E2ECapture.screenImage(screen), let png = E2ECapture.pngData(image) {
          try? png.write(to: dir.appendingPathComponent("\(rawValue)-screen.png"))
        }
        try? await Task.sleep(for: .seconds(1))
        ImportFolderPanel.cancel()
        try? await Task.sleep(for: .milliseconds(400))
      case .guideopening, .guideopeningdark:
        // While System Settings opens, before its window (and the strip) is up: Dew says so.
        app.preferences.colorScheme = self == .guideopeningdark ? .dark : .light
        app.updatePalette()
        PermissionGuide.shared.onOpening?(true)
        try? await Task.sleep(for: .milliseconds(700))
      case .promptlocation, .promptnotifications, .promptclipboard:
        // A site's location / notifications / clipboard prompt: location can be allowed this visit only (its "Remember for
        // this site"), the others only for good ("Always allow").
        app.preferences.colorScheme = .light
        app.updatePalette()
        let kind: PermissionKind = self == .promptlocation ? .geolocation : self == .promptnotifications ? .notifications : .clipboard
        let request = MockPermissionRequest.make(origin: URL(string: "https://maps.example"), kinds: [kind])
        request.canAllowOnce = kind == .geolocation
        app.modals.present(.permission(request, tabTitle: "Maps"))
        try? await Task.sleep(for: .milliseconds(500))
      case .promptcam, .promptcamdark, .promptcammic, .promptcammicdark, .promptscreen, .promptscreendark,
           .promptnotescreen, .promptnotecammic, .promptnotemiconly, .promptnotescreendark, .promptnotecammicdark, .promptnotemiconlydark,
           .promptcamoldengine:
        // A site's camera / microphone / screen prompt, with and without macOS's note under the list (`PermissionRowsView`).
        app.preferences.colorScheme = rawValue.hasSuffix("dark") ? .dark : .light
        app.updatePalette()
        let site = URL(string: "https://meet.example")
        let name = rawValue.hasSuffix("dark") ? String(rawValue.dropLast(4)) : rawValue
        var kinds: Set<MediaCaptureKind> = [.camera]
        var turnedOff: Set<MediaCaptureKind> = []
        switch name {
        case "promptcam", "promptcamoldengine": SystemPermission.statusOverride = [.camera: .granted]
        case "promptcammic":
          kinds = [.camera, .microphone]
          SystemPermission.statusOverride = [.camera: .granted, .microphone: .granted]
        case "promptscreen":
          kinds = [.screenVideo]
          SystemPermission.statusOverride = [.screenRecording: .granted]
        case "promptnotescreen":
          kinds = [.screenVideo]
          SystemPermission.statusOverride = [.screenRecording: .denied]
        case "promptnotemiconly":
          // Asked only about the microphone; the site has the camera already, which macOS keeps from Dew.
          kinds = [.microphone]
          turnedOff = [.camera]
          SystemPermission.statusOverride = [.camera: .denied, .microphone: .granted]
        default:
          kinds = [.camera, .microphone]
          SystemPermission.statusOverride = [.camera: .denied, .microphone: .denied]
        }
        let request = MockMediaCaptureRequest(origin: site, kinds: kinds, site: kinds.contains(.screenVideo) ? nil : site)
        request.macOSTurnedOff = turnedOff
        // An engine with Chromium patch 0033 grants camera / microphone this visit only; "promptcamoldengine" is one without.
        request.canAllowOnce = !kinds.contains(.screenVideo) && self != .promptcamoldengine
        app.modals.present(.mediaCapture(request, tabTitle: "Meet", isPrivate: false))
        try? await Task.sleep(for: .milliseconds(500))
      case .screenpicker, .screenpickerdark, .screenpickerwindow, .screenpickerwindowdark, .screenpickerthispage,
           .screenpickerthispagedark, .screenpickerscreen, .screenpickerscreendark:
        // Dew's screen share picker (`ScreenSharePickerView`) for a request like Meet's Present (sound, the asking page
        // left out): the workspace's pages live, the first asking, a page chosen; A window chosen (displaySurface
        // "window", no sound of its own: the sound row keeps its place); Entire screen chosen; a page asking for itself
        // (preferCurrentTab).
        app.preferences.colorScheme = rawValue.hasSuffix("dark") ? .dark : .light
        app.updatePalette()
        let pages = Array((ws?.primaryTabs ?? []).prefix(5))
        for page in pages { app.runtime.ensureBrowser(for: page, startsHidden: true) }
        let name = rawValue.hasSuffix("dark") ? String(rawValue.dropLast(4)) : rawValue
        let request = MockMediaCaptureRequest(origin: URL(string: "https://meet.google.com"), kinds: [.screenVideo, .screenAudio])
        request.screenShare = ScreenShareOptions(thisPageOnly: name == "screenpickerthispage",
                                                 excludesAskingPage: name != "screenpickerthispage",
                                                 preferred: name == "screenpickerwindow" ? .window : name == "screenpickerscreen" ? .screen : nil,
                                                 pageSound: true, screenSound: true)
        let watched = WatchedMediaCaptureRequest(request)
        watched.picker = app.effects.screenSharePicker(for: request, askedBy: pages.first)
        app.modals.present(.mediaCapture(watched, tabTitle: "Meet", isPrivate: false))
        try? await Task.sleep(for: .milliseconds(800))
      case .screensharing, .screensharingdark, .screensharingstop, .screensharingstopdark:
        // While sharing: the first page shares the second (both rows marked, Stop on hover), the fourth under the pointer
        // offers "Share this page instead". `screensharingstop` and its dark twin: the shared page's mark under the pointer
        // (its stop glyph).
        app.preferences.colorScheme = self == .screensharingdark || self == .screensharingstopdark ? .dark : .light
        app.updatePalette()
        let pages = Array((ws?.primaryTabs ?? []).prefix(4))
        for page in pages { app.runtime.ensureBrowser(for: page, startsHidden: true) }
        if pages.count == 4, let meet = app.runtime.browser(for: pages[0]) as? MockBrowserHandle,
           let shown = app.runtime.browser(for: pages[1]) {
          meet.simulateScreenShare(ScreenShareState(id: 1, kind: .page, sharedPage: shown.id, canSwitch: true))
          if self == .screensharingstop || self == .screensharingstopdark {
            pages[1].liveState.sidebarHover = .row
            ScreenSharePicker.scenarioStopHover = pages[1].id
          } else {
            pages[3].liveState.sidebarHover = .row
          }
        }
        try? await Task.sleep(for: .milliseconds(500))
      case .main:
        if let t = ws?.primaryTabs.dropFirst(1).first { app.actions.goToTab(t) }
      case .themed:
        // A page with a colored top (the mock engine's theme-color header): the URL row's band takes its color.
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
        guard let ws else { return }
        UIScenarios.holdDrag(app: app, window: window, in: ws)
      case .error:
        if let ws, let t = app.actions.createTab(in: ws, url: URL(string: "https://error.test/-105")!, switchToTab: true) {
          app.runtime.ensureBrowser(for: t)
        }
      case .certdate, .certdatedark, .certdateclock, .certdateclockdark:
        // A certificate's date error (ERR_CERT_DATE_INVALID); `…clock`: Dew's server says the Mac's clock is 3 days ahead.
        app.preferences.colorScheme = self == .certdatedark || self == .certdateclockdark ? .dark : .light
        app.updatePalette()
        let clockOff = self == .certdateclock || self == .certdateclockdark
        ServerClock.shared.setReadingForTesting(serverOffset: clockOff ? -3 * 86_400 : nil)
        if let ws, let t = app.actions.createTab(in: ws, url: URL(string: "https://error.test/-201")!, switchToTab: true) {
          app.runtime.ensureBrowser(for: t)
        }
      case .popup, .popupdark:
        // `popupdark`: the action bar's glass in the dark theme.
        if self == .popupdark {
          app.preferences.colorScheme = .dark
          app.updatePalette()
        }
        if let t = ws?.primaryTab, let b = app.runtime.browser(for: t) as? MockBrowserHandle {
          b.simulateWindowOpen(url: URL(string: "https://accounts.example.com/signin"), disposition: .newPopup,
                               features: PopupFeatures(width: 480, height: 560, isPopup: true))
        }
      case .toast:
        if let t = ws?.primaryTabs.last { app.actions.removeTab(t) }
      case .toasts, .toastshover, .toastsdark:
        // Three toasts stacked (a download, a progress bar, Undo), kept on screen; fanned out as the pointer hovers them.
        if self == .toastsdark {
          app.preferences.colorScheme = .dark
          app.updatePalette()
        }
        app.toasts.post(Toast(id: "ui.toast.progress", title: "Downloading…", text: "Archive.zip", icon: "arrow.down.circle.fill",
                              sticky: true, progress: 0.4))
        app.toasts.post(Toast(id: "ui.toast.undo", title: "Page closed", sticky: true,
                              action: Toast.Action(title: "Undo", shortcutHint: ["command", "Z"]) {}))
        app.toasts.post(Toast(id: "ui.toast.done", title: "Download complete!", text: "Shottr-1.9.3b.dmg", icon: "arrow.down.circle.fill",
                              iconColorRole: .success, sticky: true, action: Toast.Action(title: "Show in Finder") {}))
        // At rest even with the pointer resting over the stack (hover only reports changes).
        app.toasts.isHovered = self == .toastshover
        try? await Task.sleep(for: .milliseconds(self == .toastshover ? 900 : 600))
      case .savefailed, .savefaileddark:
        // A save that didn't go through (a full disk): the sticky warning, then the other failures' wording above it.
        if self == .savefaileddark {
          app.preferences.colorScheme = .dark
          app.updatePalette()
        }
        app.toasts.post(AppServices.saveFailureToast(.other))
        app.toasts.post(Toast(id: "ui.toast.saveFailed.disk", title: AppServices.saveFailureToast(.diskFull).title,
                              text: AppServices.saveFailureToast(.diskFull).text, icon: "exclamationmark.triangle.fill",
                              iconColorRole: .failure, sticky: true))
        try? await Task.sleep(for: .milliseconds(600))
      case .sigmaospwfailmodal:
        // The same failure as the import sheet's modal: "Try again" (main action) and "Done". Light.
        app.commandSystem?.env.modals.present(.sensitiveOperation(SensitiveOperation(
          title: SigmaOSPasswordImport.readFailure.title,
          message: SigmaOSPasswordImport.readFailure.text,
          icon: .symbol("exclamationmark.triangle.fill"),
          buttons: [ModalButton(title: "Try again", style: .mainAction) {},
                    ModalButton(title: "Done", style: .cancelAction) {}])))
        try? await Task.sleep(for: .milliseconds(600))
      case .sigmaostouchid:
        // The real macOS authentication sheet before passwords come over — Touch ID on a Mac that has it, the
        // password sheet on one that doesn't (the capture host has none, so it shows the password version). Drives the
        // real `LAContext` with the shipping reason (`SigmaOSPasswordImportFlow.passwordAuthReason`) so macOS draws its
        // own sheet; never the helper or the keychain. Needs a foreground run with screen capture
        // (`--e2e-screen-capture`): the sheet is a system (SecurityAgent) window, so `<name>-screen.png` has it and
        // `<name>.png` is Dew behind it; `<name>-window.txt` is the sheet's window number, for an
        // outside `screencapture -l`. Canceled after the capture (`context.invalidate()`) so the run can quit.
        app.preferences.colorScheme = .light
        app.updatePalette()
        app.isKeyWindow = true
        try? await Task.sleep(for: .milliseconds(400))
        let authContext = LAContext()
        Task { _ = try? await authContext.evaluatePolicy(.deviceOwnerAuthentication,
                                                         localizedReason: SigmaOSPasswordImportFlow.passwordAuthReason) }
        try? await Task.sleep(for: .seconds(2))
        let touchIDDir = UIScenarios.snapshotDir
        // The SecurityAgent / loginwindow sheet's window number, for an outside `screencapture -l`.
        if let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
           let sheet = info.first(where: { owner in
             let name = owner[kCGWindowOwnerName as String] as? String
             return name == "SecurityAgent" || name == "loginwindow" || name == "UserNotificationCenter"
           }), let number = sheet[kCGWindowNumber as String] as? Int {
          try? "\(number)\n".write(to: touchIDDir.appendingPathComponent("\(rawValue)-window.txt"), atomically: true, encoding: .utf8)
        }
        if let screen = NSScreen.main, let image = E2ECapture.screenImage(screen), let png = E2ECapture.pngData(image) {
          try? png.write(to: touchIDDir.appendingPathComponent("\(rawValue)-screen.png"))
        }
        try? await Task.sleep(for: .seconds(3))  // time for an outside capture too
        authContext.invalidate()
        try? await Task.sleep(for: .milliseconds(400))
      case .toastkeys, .toastkeysdark:
        // Key caps in a toast's action, as `ShortcutStore.keycaps` spells them: ⌘Z, and three-key ⇧⌘K and ⌥⌘←,
        // in a fanned-out stack.
        if self == .toastkeysdark {
          app.preferences.colorScheme = .dark
          app.updatePalette()
        }
        app.toasts.post(Toast(id: "ui.toast.keys.two", title: "Page closed", sticky: true,
                              action: Toast.Action(title: "Undo", shortcutHint: ["command", "Z"]) {}))
        app.toasts.post(Toast(id: "ui.toast.keys.three", title: "Pages tidied", sticky: true,
                              action: Toast.Action(title: "Undo", shortcutHint: ["shift", "command", "K"]) {}))
        app.toasts.post(Toast(id: "ui.toast.keys.arrow", title: "Page moved", sticky: true,
                              action: Toast.Action(title: "Undo", shortcutHint: ["command", "option", "arrow.left"]) {}))
        app.toasts.isHovered = true
        try? await Task.sleep(for: .milliseconds(900))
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
      case .dewmark, .dewmarkdark, .dewmarkoverview, .dewmarkoverviewdark:
        // Pages with no icon of their own (`addMarkPages`), in the sidebar (`…overview`: and in the Workspaces sheet),
        // light or dark.
        app.preferences.colorScheme = rawValue.hasSuffix("dark") ? .dark : .light
        app.updatePalette()
        if let ws { UIScenarios.addMarkPages(app: app, in: ws) }
        if self == .dewmarkoverview || self == .dewmarkoverviewdark { app.commandSystem?.env.modals.present(.workspaceOverview) }
        try? await Task.sleep(for: .milliseconds(900))
      case .dewmarkloading:
        // Two sites this profile has never seen, a real one (Wikipedia) and one with no icon anywhere: pictures in the first
        // moments, while their icons are still looked for (`dewmarkloading-<ms>.png`: the quiet placeholder, not the Dew
        // mark), then this scenario's own once they've settled (Wikipedia's icon, the made-up site's mark).
        app.preferences.colorScheme = .light
        app.updatePalette()
        if let ws {
          for (url, title) in [("https://www.wikipedia.org/", "Wikipedia"), ("https://no-icon.intranet.invalid/", "Fresh site")] {
            let tab = BrowserTab(url: URL(string: url)!, title: title)
            ws.addToTabs(tab)
            UIScenarios.markPages.append(tab)
          }
        }
        app.refreshDisplayedTabs(immediately: true)
        var waited = 0
        for ms in [16, 50, 100, 200] {
          try? await Task.sleep(for: .milliseconds(ms - waited))
          waited = ms
          WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent("dewmarkloading-\(ms)ms.png"))
        }
        try? await Task.sleep(for: .milliseconds(2500))
      case .dewmarksearch, .dewmarksearchdark:
        // Lazy Search with "wiki" in its field over the `dewmark` pages: the open made-up site ("Team wiki") has no icon, so
        // its row shows the Dew mark; light or dark.
        app.preferences.colorScheme = self == .dewmarksearchdark ? .dark : .light
        app.updatePalette()
        if let ws { UIScenarios.addMarkPages(app: app, in: ws) }
        try? await Task.sleep(for: .milliseconds(1500))
        app.openCommandBar?(CommandBarRequest(mode: .search))
        try? await Task.sleep(for: .milliseconds(400))
        app.commandSystem?.currentLazySearchModel?.searchText = "wiki"
        try? await Task.sleep(for: .milliseconds(2000))
      case .dewmarklive:
        // Live, in one window with nothing rebuilt: the `dewmark` pages, then the app icon switched through all five, then
        // back to Dew's and the look light → dark → light, a picture after each (`dewmarklive-<step>.png`).
        app.preferences.colorScheme = .light
        app.updatePalette()
        if let ws { UIScenarios.addMarkPages(app: app, in: ws) }
        try? await Task.sleep(for: .milliseconds(900))
        UIScenarios.iconBefore = AppIconController.shared.choice
        var step = 0
        func picture(_ name: String) async {
          try? await Task.sleep(for: .milliseconds(600))
          step += 1
          WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent(String(format: "dewmarklive-%02d-%@.png", step, name)))
        }
        for choice: AppIconController.Choice in [.dew, .luna, .mars, .nebula, .neptune, .dew] {
          AppIconController.shared.select(choice)
          await picture("icon-\(choice.rawValue)")
        }
        for scheme: ColorSchemeSetting in [.dark, .light] {
          app.preferences.colorScheme = scheme
          app.updatePalette()
          await picture("look-\(scheme.rawValue)")
        }
      case .signin, .signindark:
        // The Sign in to Dew card, signed out, over the window (its Dew mark above the heading); light or dark.
        app.preferences.colorScheme = self == .signindark ? .dark : .light
        app.updatePalette()
        app.commandSystem?.env.modals.present(.signIn)
        try? await Task.sleep(for: .milliseconds(700))
      case .confirm:
        if let ws { app.actions.confirmClearWorkspace(ws) }
      case .whatsnew, .whatsnewearlier:
        // After an update from 0.0.3: the card is about 0.0.4, a short update, and 0.0.3 and 0.0.2 are under
        // Earlier updates, in the same fixed notes height: 0.0.3's heading over its three two-line notes, then the rest
        // scrolls (`whatsnewearlier` opens there).
        app.preferences.colorScheme = .light
        app.updatePalette()
        WhatsNewModalView.opensOnEarlier = self == .whatsnewearlier
        let history = WhatsNewHistory(releases: [
          .init(build: 5, version: "0.0.4", notes: ["Sign-in prompts now show in the mini-window you're using",
                                                    "Extension popups open right under their icon"]),
          .init(build: 4, version: "0.0.3", notes: [
            "The side panel always stays inside the window, even after you resize it or move it to another display",
            "In the Workspaces sheet, cards you scroll to show their pages, and the ones you pass stop loading them",
            "Quick Search finds open pages in every workspace, and the pages you closed today too",
          ]),
          .init(build: 3, version: "0.0.2", notes: [
            "Drag the divider between split pages to resize them, or double-click it to give both pages the same width",
            "Pages you pin keep their place after a relaunch",
          ]),
        ])
        app.modals.present(.whatsNew(history.card(afterUpdateFrom: 4, currentBuild: 5, currentVersion: "0.0.4")))
        try? await Task.sleep(for: .milliseconds(300))
        WhatsNewModalView.opensOnEarlier = false
      case .whatsnewlong, .whatsnewlongend:
        // More lines than fit in the card's notes area: the list scrolls and fades at the bottom until its end, and at
        // the top once scrolled (`whatsnewlongend` scrolls to the end first). Updated from 0.0.46, which is under Earlier
        // updates.
        app.preferences.colorScheme = .light
        app.updatePalette()
        let history = WhatsNewHistory(releases: [
          .init(build: 48, version: "0.0.47", notes: [
            "Dew asks before an agent reads or controls a site, lets you allow it on just that site or every site",
            "Agents using dew get their own workspace, a visible marker with Stop, and can ask you to step in",
            "`dew select` picks from drop-down lists, and `dew tools` uses the tools a site offers agents",
            "With AI agents off, Dew now asks whether to let an agent use it, instead of sending it to Settings",
            "AI agents can't allow a page's camera, location or notifications: Dew asks you instead",
            "Agents can drive their own Dew workspace with Playwright and other tools",
            "Sign-in prompts now show in the mini-window you're using",
            "Extension popups open right under their icon",
          ]),
          .init(build: 47, version: "0.0.46", notes: ["The side panel always stays inside the window"]),
        ])
        app.modals.present(.whatsNew(history.card(afterUpdateFrom: 47, currentBuild: 48, currentVersion: "0.0.47")))
        if self == .whatsnewlongend {
          try? await Task.sleep(for: .milliseconds(500))
          // The scroll view holding the notes list, whatever its height.
          let notes = E2EViewFrames.tagged("whatsNew.list", in: window)?.view.enclosingScrollView
          UIScenarios.scrollToBottom(in: notes, height: notes?.contentView.bounds.height ?? 0)
          try? await Task.sleep(for: .milliseconds(500))
        }
      case .whatsnewcode, .whatsnewcodedark:
        // Inline markdown in the notes: `code` on its highlight, **bold** and *italic*, a link as plain text; the card
        // follows the theme (white, or dark in `whatsnewcodedark`).
        app.preferences.colorScheme = self == .whatsnewcodedark ? .dark : .light
        app.updatePalette()
        let history = WhatsNewHistory(releases: [
          .init(build: 48, version: "0.0.47", notes: [
            "`dew select` picks from drop-down lists, and `dew tools` uses the tools a site offers agents",
            "Agents **always** ask before reading a site, *once* per site; see [the guide](https://example.com)",
            "Pages load faster",
          ]),
          .init(build: 47, version: "0.0.46", notes: ["The side panel always stays inside the window"]),
        ])
        app.modals.present(.whatsNew(history.card(afterUpdateFrom: 47, currentBuild: 48, currentVersion: "0.0.47")))
      case .updateready:
        // On a Mac set to light, whatever this one is set to (the mockup is light). The card's icon animation
        // (about 2 s, `UpdateReadyIcon`) ends before the capture.
        NSApp.appearance = NSAppearance(named: .aqua)
        app.readyUpdateVersion = "0.0.4"
        try? await Task.sleep(for: .milliseconds(2300))
      case .updatereadyanim:
        // The card's icon animation: the main window every ~80 ms after the card appears (`updatereadyanim-f<NN>.png`).
        NSApp.appearance = NSAppearance(named: .aqua)
        app.readyUpdateVersion = "0.0.4"
        for i in 0..<30 {
          WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent(String(format: "updatereadyanim-f%02d.png", i)))
          try? await Task.sleep(for: .milliseconds(80))
        }
      case .updatereadydark, .updatereadylight:
        // The card in the Dark and Light themes (Magic: `updateready`, `updatereadymagicdark`).
        app.preferences.colorScheme = self == .updatereadydark ? .dark : .light
        app.updatePalette()
        app.readyUpdateVersion = "0.0.4"
        try? await Task.sleep(for: .milliseconds(2300))
      case .updatereadymagicdark:
        NSApp.appearance = NSAppearance(named: .darkAqua)
        app.readyUpdateVersion = "0.0.4"
        try? await Task.sleep(for: .milliseconds(2300))
      case .updatereadywide, .updatereadynarrow:
        // The update card at the widest and narrowest sidebar (it shrinks its text at the narrowest).
        UIScenarios.sidebarWidthBefore = app.layout.leftPanelWidth
        app.layout.leftPanelWidth = self == .updatereadywide ? LayoutState.maxLeftPanelWidth : LayoutState.minLeftPanelWidth
        NSApp.appearance = NSAppearance(named: .aqua)
        app.readyUpdateVersion = "0.0.4"
        try? await Task.sleep(for: .milliseconds(2300))
      case .updaterestarting, .updatedownloading, .updatedownloadingdark, .updatecouldntdownload, .updatecouldntdownloaddark:
        // The card's answer to Restart (`ReadyUpdateFlow`), in light (Magic) or dark.
        let dark = self == .updatedownloadingdark || self == .updatecouldntdownloaddark
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.readyUpdateVersion = "0.0.4"
        switch self {
        case .updaterestarting: app.updateCardState = .restarting
        case .updatedownloading, .updatedownloadingdark: app.updateCardState = .downloading(version: "0.0.5")
        default: app.updateCardState = .failed(version: "0.0.5", restarts: true)
        }
        try? await Task.sleep(for: .milliseconds(2300))
      case .updatechecking, .updatecheckingdark, .updateuptodate, .updateuptodatedark, .updatecouldntcheck, .updatecouldntcheckdark:
        // Check for updates' answers in the card, with no update ready (`ReadyUpdateFlow`), in light (Magic) or dark.
        let dark = [.updatecheckingdark, .updateuptodatedark, .updatecouldntcheckdark].contains(self)
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        switch self {
        case .updatechecking, .updatecheckingdark: app.updateCardState = .checking
        case .updateuptodate, .updateuptodatedark: app.updateCardState = .upToDate(version: "0.0.4")
        default: app.updateCardState = .checkFailed
        }
        try? await Task.sleep(for: .milliseconds(2300))
      case .commandbar:
        // Same path as the top bar's Lazy Search button.
        app.openCommandBar?(CommandBarRequest(mode: .search))
      case .commandtyped:
        // Typed into Lazy Search's field: posted keys in front (keyboard monitor → pipeline → field, the real input path),
        // the field's editor in a background run, where no key would reach it.
        app.openCommandBar?(CommandBarRequest(mode: .search))
        try? await Task.sleep(for: .milliseconds(400))
        await UIScenarios.typeIntoFocusedField("wiki", window: window)
      case .commandpin:
        // Lazy Search with "pin" typed: Pin page's row and its icon.
        app.openCommandBar?(CommandBarRequest(mode: .search))
        try? await Task.sleep(for: .milliseconds(400))
        app.commandSystem?.currentLazySearchModel?.searchText = "pin"
        try? await Task.sleep(for: .milliseconds(800))
      case .toastpinned:
        // The front page pinned: its "Pinned" toast with the pin.
        if let t = ws?.primaryTab, !t.pinned { app.actions.togglePin(t) }
        try? await Task.sleep(for: .milliseconds(900))
      case .commandlocked, .commandlockedside:
        // Lazy Search with "wiki" typed and a field chip pinned (⌥ Replace, or ⇧ Side Page): its key down and tinted, as
        // a double tap of the modifier leaves it. The same in both builds.
        app.openCommandBar?(CommandBarRequest(mode: .search))
        try? await Task.sleep(for: .milliseconds(400))
        await UIScenarios.typeIntoFocusedField("wiki", window: window)
        try? await Task.sleep(for: .milliseconds(300))
        app.commandSystem?.currentLazySearchModel?.togglePin(self == .commandlocked ? .here : .side)
        try? await Task.sleep(for: .milliseconds(500))
      case .commandpalette:
        // ⌘K posted through NSApp: the pipeline consumes it (the menu's ⌘K must not toggle it closed again).
        UIScenarios.postKey("k", modifiers: .command, window: window)
      case .cheatsheet:
        app.toggleSideView(.cheatSheet)
      case .keycapsprefs, .keycapsprefsdark, .keycapscheatsheet, .keycapscheatsheetdark, .keycapscommands, .keycapscommandsdark:
        // Key caps' before/after: Settings › Shortcuts, the cheat sheet (in Expert Mode, which lists ⌥ / ⌃ keys) and the
        // command bar's commands filtered to "window": New window ⌥⌘N, close window ⇧⌘W (two modifiers, in macOS's
        // order).
        if [.keycapsprefsdark, .keycapscheatsheetdark, .keycapscommandsdark].contains(self) {
          app.preferences.colorScheme = .dark
          app.updatePalette()
        }
        switch self {
        case .keycapsprefs, .keycapsprefsdark:
          app.commandSystem?.env.modals.present(.accountPreferences(.shortcuts))
          try? await Task.sleep(for: .milliseconds(600))
          UIScenarios.typeText("window", intoFieldWithPlaceholder: "Search shortcuts", window: window)
        case .keycapscheatsheet, .keycapscheatsheetdark:
          if let env = app.commandSystem?.env {
            UIScenarios.expertModeBefore = env.settings.settings.expertMode
            env.settings.settings.expertMode = true
          }
          app.toggleSideView(.cheatSheet)
          try? await Task.sleep(for: .milliseconds(600))
          UIScenarios.typeText("window", intoFieldWithPlaceholder: "Search Commands", window: window)
        default:
          UIScenarios.postKey("k", modifiers: .command, window: window)
          try? await Task.sleep(for: .milliseconds(900))
          // The bar's own field (it isn't in the main window's views): text put in its editor, as typing does.
          UIScenarios.insertText("window", into: CommandBarFieldRegistry.field, window: window)
        }
        try? await Task.sleep(for: .milliseconds(600))
      case .anywhereclash, .anywhereclashdark, .anywhererefused, .anywhererefuseddark:
        // Search from anywhere (⌥⌘N) as an ordinary command: it and Delete workspace on ⌃⌥K clash, and
        // Search from anywhere's recorder with J pressed says why it can't be its key (`<name>-popover0.png`). The same
        // steps on main make the before: no clash there, and no word on J.
        if [.anywhereclashdark, .anywhererefuseddark].contains(self) {
          app.preferences.colorScheme = .dark
          app.updatePalette()
        }
        guard let env = app.commandSystem?.env else { break }
        UIScenarios.remapsBefore = env.settings.settings.remappedCommands
        env.modals.present(.accountPreferences(.shortcuts))
        try? await Task.sleep(for: .milliseconds(600))
        if self == .anywhereclash || self == .anywhereclashdark {
          // Keys no other command has, so main (where New Window was ⌥⌘N) shows Search from anywhere clashing with nothing.
          let keys = Shortcut("k", [.control, .option])
          env.shortcuts.setShortcuts([keys], for: .searchFromAnyApp)
          env.shortcuts.setShortcuts([keys], for: .deleteWorkspace)
          await UIScenarios.scrollShortcuts(to: .deleteWorkspace, window: window)
        } else {
          await UIScenarios.scrollShortcuts(to: .searchFromAnyApp, window: window)
          try? await Task.sleep(for: .milliseconds(600))
          env.keyboard.recording = (.searchFromAnyApp, Shortcut("n", [.command, .option]))
          try? await Task.sleep(for: .milliseconds(500))
          env.keyboard.recordingRefused = Shortcut("j")
        }
        try? await Task.sleep(for: .milliseconds(600))
      case .cheatsheetscrolled:
        // The cheat sheet scrolled 120 pt: its rows under the scroll's top edge (soft from macOS 26).
        app.toggleSideView(.cheatSheet)
        try? await Task.sleep(for: .milliseconds(600))
        UIScenarios.scrollDown(in: window.contentView, by: 120, rightOf: (window.contentView?.bounds.width ?? 0) / 2)
        try? await Task.sleep(for: .milliseconds(400))
      case .onboarding:
        // The setup's first page in the card.
        if let system = SetupSnapshots.makeSystem(app: app) {
          app.onboarding = system
          try? await Task.sleep(for: .milliseconds(1500))
        }
      case .setup:
        // The setup's pages, light and dark, into the snapshot folder (`SetupSnapshots`).
        await SetupSnapshots.run(app: app, window: window)
      case .setupapps:
        await SetupSnapshots.runApps(app: app, window: window)
      case .setupardia:
        await SetupSnapshots.runArdia(app: app, window: window)
      case .setupdia:
        await SetupSnapshots.runDia(app: app, window: window)
      case .setupsigmaos:
        await SetupSnapshots.runSigmaOS(app: app, window: window)
      case .setupblocker:
        await SetupSnapshots.runImportedBlocker(app: app, window: window)
      case .setupprofiles:
        await SetupSnapshots.runProfiles(app: app, window: window)
      case .setupchromeauthorize, .importchromeauthorize:
        await SetupSnapshots.runChromeAuthorize(app: app, window: window, inSetup: self == .setupchromeauthorize, name: rawValue)
      case .importchromewaiting:
        await SetupSnapshots.runImportWaiting(app: app, window: window, name: rawValue)
      case .migrationmodal:
        await SetupSnapshots.runMigrationModal(app: app, window: window)
      case .setupmorebrowsers, .importmorebrowsers:
        await SetupSnapshots.runMoreBrowsers(app: app, window: window, inSetup: self == .setupmorebrowsers)
      case .emptyworkspace:
        app.actions.createWorkspace(title: "Empty", icon: "🌱", goTo: true)
        try? await Task.sleep(for: .milliseconds(600))  // the wallpaper cross-fade (0.3 s)
      case .privatews, .privatesearch, .privatewsdark, .privatethemed, .privatesplit, .privateleft, .privatefloating:
        // An incognito workspace with one page open (⇧W, then a page): `privatesearch` with Lazy Search typed into,
        // `privatewsdark` on a Mac set to dark, `privatethemed` on a page with a colored top (Magic would take it),
        // `privatesplit` with a side page (the side pill's tag), `privatefloating` with the floating sidebar out,
        // `privateleft` back in the workspace it was made from (the window normal again, the incognito tile among the others).
        let from = app.currentWorkspace
        if self == .privatewsdark {
          NSApp.appearance = NSAppearance(named: .darkAqua)
          try? await Task.sleep(for: .milliseconds(300))
        }
        let ws = app.actions.createPrivateWorkspace()
        let url = self == .privatethemed ? "https://theme.test/" : "https://news.ycombinator.com/"
        if let t = app.actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true) {
          app.runtime.ensureBrowser(for: t)
        }
        if self == .privatesplit,
           let side = app.actions.createTab(in: ws, url: URL(string: "https://en.wikipedia.org/")!, displayInSideView: true) {
          app.runtime.ensureBrowser(for: side)
          app.actions.goToTab(side)
          app.effects.setSplitScreen(open: true)
        }
        try? await Task.sleep(for: .milliseconds(600))
        if self == .privatesearch {
          app.openCommandBar?(CommandBarRequest(mode: .search))
          try? await Task.sleep(for: .milliseconds(400))
          await UIScenarios.typeIntoFocusedField("wiki", window: window)
        }
        if self == .privateleft, let from { app.actions.goToWorkspace(from) }
        if self == .privatefloating {
          app.layout.toggleLeftPanel(focusMode: false)
          try? await Task.sleep(for: .milliseconds(400))
          withAppAnimation(.fastSnap) { app.layout.showLeftPanel = true }
          try? await Task.sleep(for: .milliseconds(400))
        }
      case .privatebadges, .privatebadgesdark, .privatebadgesin:
        // Incognito workspaces with names and emoji of their own, the hat and glasses in their tiles' top-right corner:
        // three named ones, one from ⇧W (a random pair), and one made before random
        // names (the hat as its icon: no badge). `privatebadges` back in the workspace they were made from (a light
        // sidebar), `privatebadgesdark` on a Mac set to dark, `privatebadgesin` in the ⇧W one (Ink glass). `privatebadges`
        // is last in `all`: its reset leaves them, for `--ui-stay`.
        let from = app.currentWorkspace
        if self == .privatebadgesdark {
          NSApp.appearance = NSAppearance(named: .darkAqua)
          try? await Task.sleep(for: .milliseconds(300))
        }
        for (title, icon, url) in [("Research", "🔬", "https://arxiv.org/"), ("Gifts", "🎁", "https://www.etsy.com/"), ("Health", "💊", "https://www.nhs.uk/")] {
          let ws = app.actions.createWorkspace(title: title, icon: icon, isPrivate: true)
          if let t = app.actions.createTab(in: ws, url: URL(string: url)!, switchToTab: true) { app.runtime.ensureBrowser(for: t) }
        }
        let old = app.actions.createWorkspace(title: "Incognito", icon: Workspace.incognitoIcon, isPrivate: true, closesWhenEmpty: true)
        if let t = app.actions.createTab(in: old, url: URL(string: "https://en.wikipedia.org/")!, switchToTab: true) { app.runtime.ensureBrowser(for: t) }
        let quick = app.actions.createPrivateWorkspace()
        if let t = app.actions.createTab(in: quick, url: URL(string: "https://news.ycombinator.com/")!, switchToTab: true) {
          app.runtime.ensureBrowser(for: t)
        }
        try? await Task.sleep(for: .milliseconds(600))
        if self != .privatebadgesin, let from { app.actions.goToWorkspace(from) }
      case .privatehistory:
        // Lazy Search in an ⇧W workspace, "pull" typed: the banner, your history and other workspaces' pages (read only:
        // they open here), no Dew Agent placeholder. The history is the command bar's synthetic one (the demo has none).
        let ws = app.actions.createPrivateWorkspace()
        if let t = app.actions.createTab(in: ws, url: URL(string: "https://news.ycombinator.com/")!, switchToTab: true) {
          app.runtime.ensureBrowser(for: t)
        }
        app.commandSystem?.env.syntheticHistory = [
          HistoryEntry(url: URL(string: "https://github.com/dewbrowser/dew/pull/412")!, lastVisitTitle: "Sidebar polish by ada · Pull Request #412",
                       visitScore: 900, lastVisit: Date(timeIntervalSinceNow: -3600)),
          HistoryEntry(url: URL(string: "https://git-scm.com/docs/git-rebase")!, lastVisitTitle: "Git - git-rebase Documentation",
                       visitScore: 400, lastVisit: Date(timeIntervalSinceNow: -86400)),
        ]
        try? await Task.sleep(for: .milliseconds(600))
        app.openCommandBar?(CommandBarRequest(mode: .search))
        try? await Task.sleep(for: .milliseconds(400))
        await UIScenarios.typeIntoFocusedField("pull", window: window)
      case .syncprefs:
        // Settings › Account › Sync: Workspaces & Pages and Cookies (the third tile is a grayed-out
        // "Incognito · Never synced", 6B).
        app.commandSystem?.env.modals.present(.accountPreferences(.account))
        try? await Task.sleep(for: .milliseconds(500))
      case .autosyncprefs:
        app.commandSystem?.env.modals.present(.autoSyncPreferences)
        try? await Task.sleep(for: .milliseconds(500))
      case .prefslinks, .prefsdewagent, .prefsaccount, .prefsshortcuts, .prefswebsites, .prefswebdata, .prefsprofiles, .prefspasswords,
           .prefsadvanced:
        // Every Settings tab, for the settings redesign's before/after rounds.
        let category: PreferencesCategory = switch self {
        case .prefslinks: .pagesAndLinks
        case .prefsdewagent: .dewAgent
        case .prefsaccount: .account
        case .prefsshortcuts: .shortcuts
        case .prefswebsites: .websiteSettings(.settings)
        case .prefswebdata: .websiteSettings(.manageWebsiteData)
        case .prefsprofiles: .profiles
        case .prefspasswords: .passwordManager
        default: .advanced
        }
        app.commandSystem?.env.modals.present(.accountPreferences(category))
        try? await Task.sleep(for: .milliseconds(500))
      case .prefsadvancedend:
        // Settings › Advanced scrolled to its end: in a build without AI, History (Hindsight).
        app.commandSystem?.env.modals.present(.accountPreferences(.advanced))
        try? await Task.sleep(for: .milliseconds(500))
        for page in NSApp.windows.compactMap({ MotionMeasure.find(SettingsPage.self, in: $0.contentView) }) {
          guard let scroll = MotionMeasure.find(NSScrollView.self, in: page), let doc = scroll.documentView else { continue }
          doc.scroll(NSPoint(x: 0, y: max(0, doc.bounds.height - scroll.contentView.bounds.height)))
        }
        try? await Task.sleep(for: .milliseconds(300))
      case .askdew, .askdewtyped, .askdewsent:
        // Ask Dew's panel, in the Light theme: in a build without Dew Agent the panel with only its field (`AskDewPanel`),
        // empty, with a question typed, and after it was sent (the person's bubble; nothing is asked).
        app.preferences.colorScheme = .light
        app.updatePalette()
        app.rightPanel.sideViewType = .assistant
        app.rightPanel.showing = true
        try? await Task.sleep(for: .milliseconds(400))
        if self != .askdew, let panel = MotionMeasure.find(AskDewPanel.self, in: window.contentView) {
          panel.typeForSnapshot("What time does the shop on this page open on Sundays?", send: self == .askdewsent)
        }
        try? await Task.sleep(for: .milliseconds(400))
      case .prefssitesearch, .prefssitesearchdark:
        // Settings › General › Site Search in the Light (or Dark) theme, with two keywords of the person's own: one new,
        // one that replaces a built-in keyword; and Dew's own "maps" turned off.
        app.preferences.colorScheme = self == .prefssitesearchdark ? .dark : .light
        app.updatePalette()
        if let env = app.commandSystem?.env {
          env.settings.settings.siteSearchShortcuts = ["hn": "https://hn.algolia.com/?q=%s", "yt": "https://music.youtube.com/search?q=%s"]
          env.settings.settings.siteSearchOff = ["maps"]
          env.modals.present(.accountPreferences(.siteSearch))
        }
        try? await Task.sleep(for: .milliseconds(500))
      case .prefscustomengine, .prefstranslatetyped:
        // Settings › General with a custom search engine (picked in "Change search engine"), or Settings › AI with a
        // language typed in the translator: each menu shows the one in use.
        if let env = app.commandSystem?.env {
          env.settings.settings.preferredSearchEngine = .custom("https://www.startpage.com/do/search?q=%s")
          app.preferences.preferredLanguage = "Klingon"
          env.modals.present(.accountPreferences(self == .prefscustomengine ? .general : .dewAgent))
        }
        try? await Task.sleep(for: .milliseconds(500))
      case .wsthemeplain, .wsthemeplaindark, .wsthemewindow, .wsthemewindowdark, .wsthemerow, .wsthemerowdark, .wsthemerowplain,
           .wsthemepicker, .wsthemepickerdark, .wsthemefirst, .wsthemesearch, .wsthemeprefs, .wsthemelight, .wsthemepersonal,
           .wsthemepersonalall, .wsthemenew, .wsthemenewpicked, .wsthemerowsage, .wsthemerowsagedark, .wsthemepersonalnone,
           .wsthemepickerswatch, .wsthemepickerswatchdark, .wsthemenewreturn:
        // A workspace's own colors (`Workspace.theme`), the app on Magic (Light for `wsthemelight`, Personal's Mandarin
        // for `wsthemepersonal…`): the window with none (`plain`) and with Dusk's two colors, its settings' Theme row
        // (with colors, or none), its picker (with colors, or opened on none: the workspace still follows the app;
        // on Personal with the scope row, on the workspace or on All workspaces), Lazy Search's command, Settings ›
        // Look's line, and a new workspace's popover (as made, and with Lilac picked); the row with Sage, one of its own
        // three, and the picker on Personal with no colors of its own. On a light Mac, or a dark one.
        if [.wsthemeplaindark, .wsthemewindowdark, .wsthemerowdark, .wsthemepickerdark, .wsthemerowsagedark,
            .wsthemepickerswatchdark].contains(self) {
          NSApp.appearance = NSAppearance(named: .darkAqua)
          try? await Task.sleep(for: .milliseconds(300))
        }
        let personal = [.wsthemepersonal, .wsthemepersonalall, .wsthemepersonalnone].contains(self)
        app.preferences.colorScheme = self == .wsthemelight ? .light : personal ? .custom : .magic
        app.preferences.customTheme = CustomTheme.default
        if let ws, ![.wsthemeplain, .wsthemeplaindark, .wsthemerowplain, .wsthemefirst, .wsthemenew, .wsthemenewpicked,
                     .wsthemepersonalnone, .wsthemepickerswatch, .wsthemepickerswatchdark, .wsthemenewreturn].contains(self) {
          let sage = [.wsthemerowsage, .wsthemerowsagedark].contains(self)
          app.setWorkspaceTheme(CustomTheme.default.taking(sage ? CustomTheme.colorPresets[3] : CustomTheme.gradientPresets[4]), for: ws.id)
        }
        app.updatePalette()
        try? await Task.sleep(for: .milliseconds(400))
        switch self {
        case .wsthemerow, .wsthemerowdark, .wsthemerowplain, .wsthemerowsage, .wsthemerowsagedark: ws?.liveState.editingAttribute = .settings
        case .wsthemepicker, .wsthemepickerdark, .wsthemefirst, .wsthemepersonal, .wsthemepersonalnone:
          if let ws { app.showWorkspaceThemePicker(ws.id) }
        case .wsthemepersonalall: app.showThemePicker()
        case .wsthemepickerswatch, .wsthemepickerswatchdark:
          // Sage in the Theme row opens the live picker with the reset arrow.
          if let ws {
            ws.liveState.editingAttribute = .settings
            try? await Task.sleep(for: .milliseconds(500))
            app.openWorkspaceThemePicker(fromSettingsOf: ws, preset: CustomTheme.colorPresets[3])
          }
        case .wsthemenewreturn:
          // A new workspace's name typed ("Trip"), Sage picked in its Theme row: its settings come
          // back with the typed name, Sage chosen.
          let made = app.actions.createWorkspace(title: "", icon: "", editTitle: true)
          try? await Task.sleep(for: .milliseconds(500))
          made.liveState.typedTitle = "Trip"
          try? await Task.sleep(for: .milliseconds(300))
          app.openWorkspaceThemePicker(fromSettingsOf: made, preset: CustomTheme.colorPresets[3])
          try? await Task.sleep(for: .milliseconds(800))
          app.showsThemePicker = false
        case .wsthemenew, .wsthemenewpicked:
          let made = app.actions.createWorkspace(title: "", icon: "", editTitle: true)
          try? await Task.sleep(for: .milliseconds(500))
          if self == .wsthemenewpicked {
            app.setWorkspaceTheme(CustomTheme.default.taking(CustomTheme.colorPresets[6]), for: made.id)
          }
        case .wsthemesearch:
          app.openCommandBar?(CommandBarRequest(mode: .search))
          try? await Task.sleep(for: .milliseconds(400))
          app.commandSystem?.currentLazySearchModel?.searchText = "workspace theme"
          try? await Task.sleep(for: .milliseconds(800))
        case .wsthemeprefs:
          // Look's Theme row is on Settings › Appearance, near its top.
          app.commandSystem?.env.modals.present(.accountPreferences(.appearance))
          try? await Task.sleep(for: .milliseconds(800))
        default: break
        }
        try? await Task.sleep(for: .milliseconds(500))
      case .wsthemecolors, .wsthemecolorsdark:
        // The window over a new page (the day's picture) as Home's own colors change: Default (the app on Magic), each
        // of the Theme row's 7 swatches, Dusk's two colors, then Default again with the app on Personal
        // (`wsthemecolors[dark]-<NN>-<name>.png`). On a light Mac, or a dark one.
        if self == .wsthemecolorsdark {
          NSApp.appearance = NSAppearance(named: .darkAqua)
          try? await Task.sleep(for: .milliseconds(300))
        }
        app.preferences.colorScheme = .magic
        app.preferences.customTheme = CustomTheme.default
        _ = app.newPage(inSide: false)
        app.updatePalette()
        try? await Task.sleep(for: .milliseconds(800))
        let presets = CustomTheme.colorPresets + [CustomTheme.gradientPresets[4]]
        var steps: [(name: String, theme: CustomTheme?)] = [("default", nil)]
        steps += presets.map { ($0.name.lowercased().replacingOccurrences(of: " ", with: "-"), CustomTheme.default.taking($0)) }
        for (i, step) in steps.enumerated() {
          if let id = ws?.id { app.setWorkspaceTheme(step.theme, for: id) }
          app.updatePalette()
          try? await Task.sleep(for: .milliseconds(700))
          WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent(
            String(format: "%@-%02d-%@.png", rawValue, i, step.name)))
        }
        if let id = ws?.id { app.setWorkspaceTheme(nil, for: id) }
        app.preferences.colorScheme = .custom
        app.updatePalette()
        try? await Task.sleep(for: .milliseconds(700))
        WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent(
          String(format: "%@-%02d-app-personal.png", rawValue, steps.count)))
      case .prefslook, .prefslookdark:
        // Settings › General scrolled to Look: the theme's cards, in the Light (or Dark) theme.
        app.preferences.colorScheme = self == .prefslookdark ? .dark : .light
        app.updatePalette()
        app.commandSystem?.env.modals.present(.accountPreferences(.general))
        try? await Task.sleep(for: .milliseconds(500))
        UIScenarios.scrollToBottom(in: window.contentView)
        try? await Task.sleep(for: .milliseconds(300))
      case .themepicker, .themepickerdark, .themegradient, .themegradientdark, .themenewpage, .themeprefs,
           .themesolid, .themesoliddark, .themefloating, .themefloatingdark, .themepickerprivate, .themepickerprivatemacdark:
        // The Custom theme (on Magic's HSLuv rails): Sunrise's two colors (Mandarin to Blush) at the default
        // intensity, some grain; light or dark; the picker open, or the window alone, a new page, or Settings' Theme cards;
        // or its fill on the solid frame, or in the floating sidebar's panel (ThemeFrameFill's other two places).
        var theme = CustomTheme.default.taking(CustomTheme.gradientPresets[0])
        theme.grain = 0.35
        theme.appearance = [.themepickerdark, .themegradientdark, .themesoliddark, .themefloatingdark].contains(self) ? .dark : .light
        app.preferences.customTheme = theme
        app.preferences.colorScheme = .custom
        app.updatePalette()
        switch self {
        case .themepicker, .themepickerdark: app.showsThemePicker = true
        case .themepickerprivate, .themepickerprivatemacdark:
          // In an incognito workspace, on a light or a dark Mac: Edit theme shows its message in place of the controls.
          if self == .themepickerprivatemacdark {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(for: .milliseconds(300))
          }
          let ws = app.actions.createPrivateWorkspace()
          if let t = app.actions.createTab(in: ws, url: URL(string: "https://news.ycombinator.com/")!, switchToTab: true) {
            app.runtime.ensureBrowser(for: t)
          }
          try? await Task.sleep(for: .milliseconds(600))
          app.showThemePicker()
        case .themenewpage: _ = app.newPage(inSide: false)
        case .themeprefs:
          app.commandSystem?.env.modals.present(.accountPreferences(.general))
          try? await Task.sleep(for: .milliseconds(500))
          UIScenarios.scrollToBottom(in: window.contentView)
        case .themesolid, .themesoliddark:
          app.forcesSolidFrame = true
        case .themefloating, .themefloatingdark:
          app.layout.toggleLeftPanel(focusMode: false)
          try? await Task.sleep(for: .milliseconds(400))
          withAppAnimation(.fastSnap) { app.layout.showLeftPanel = true }
          try? await Task.sleep(for: .milliseconds(400))
        default: break
        }
        try? await Task.sleep(for: .milliseconds(600))
      case .privatecommand:
        // ⌘K, "incog": the command that makes an incognito workspace, its symbol and ⇧W.
        UIScenarios.postKey("k", modifiers: .command, window: window)
        try? await Task.sleep(for: .milliseconds(400))
        await UIScenarios.typeIntoFocusedField("incog", window: window)
      case .privateshortcut:
        // ⇧W posted from the normal workspace: a new incognito workspace with Lazy Search open. (⇧⌘N waits for the page to
        // pass on the key, which the mock engine never does: `KeyEventPipelineTests` covers it.)
        UIScenarios.postKey("W", modifiers: .shift, window: window)
        try? await Task.sleep(for: .milliseconds(800))
      case .darkmac:
        // The normal workspace on a Mac set to dark (to compare with `privatewsdark`).
        NSApp.appearance = NSAppearance(named: .darkAqua)
        try? await Task.sleep(for: .milliseconds(300))
      case .privatenewpage:
        // ⇧W's command: a new incognito workspace, its New Page with its own search open.
        app.commandSystem?.env.run(.createPrivateWorkspace)
        try? await Task.sleep(for: .milliseconds(600))
      case .privatenewpagetyped:
        // The same with "wiki" typed into its own search: the rows' card under the field, the hat faded out. Typed with
        // motion off: a background run's window isn't on screen, so the window server never plays the hat's fade.
        app.commandSystem?.env.run(.createPrivateWorkspace)
        try? await Task.sleep(for: .milliseconds(600))
        let policy = AnimationPolicy.app
        AnimationPolicy.app = .disabled
        app.commandSystem?.env.currentLazySearchModel()?.searchText = "wiki"
        try? await Task.sleep(for: .milliseconds(900))
        AnimationPolicy.app = policy
      case .privatenewpagereused:
        // An incognito workspace kept when emptied (a renamed one), its pane empty (the incognito page with no search),
        // then ⌘T there: the same view gets its New Page's search, the hat moved down under the field.
        _ = app.actions.createWorkspace(title: "Kept", icon: Workspace.incognitoIcon, isPrivate: true, closesWhenEmpty: false)
        try? await Task.sleep(for: .milliseconds(600))
        app.commandSystem?.env.run(.newPage)
        try? await Task.sleep(for: .milliseconds(900))
      case .privatequiet:
        // The same New Page with its search at rest (no session: the field, its placeholder and chips).
        app.actions.createPrivateWorkspace()
        app.actions.newPage(openCommandBar: false)
        try? await Task.sleep(for: .milliseconds(600))
      case .htmlfullscreen:
        // Page asks for element fullscreen (mock: state flip; real engine: element.requestFullscreen()).
        if let tab = app.displayedPrimaryTab, let browser = app.runtime.browser(for: tab) {
          if let mock = browser as? MockBrowserHandle { mock.simulateHTMLFullscreen(true) }
          else { _ = try? await browser.evaluateJavaScript("document.documentElement.requestFullscreen()", userGesture: true) }
          try? await Task.sleep(for: .seconds(1.5))
          let v = browser.view
          let fullscreenWindow = app.htmlFullscreenWindows.first { $0.tab === tab }?.window
          let log = "fullscreenTab=\(fullscreenWindow != nil) ownWindow=\(v.window === fullscreenWindow) fullscreenWindowFS=\(fullscreenWindow?.styleMask.contains(.fullScreen) ?? false) windowFS=\(window.styleMask.contains(.fullScreen)) view=\(v.convert(v.bounds, to: nil)) content=\(fullscreenWindow?.contentView?.bounds ?? .zero) title=\(fullscreenWindow?.title ?? "")\n"
          try? log.write(toFile: "/tmp/dew-ui-htmlfs.txt", atomically: true, encoding: .utf8)
        }
      case .editurl:
        if let t = app.focusedTab { app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: t.id))) }
      case .downloads:
        // One that failed (the connection dropped), under one still running.
        let mock = app.engine.underlying as? MockBrowserEngine
        mock?.simulateDownload(filename: "Holiday photos.zip", duration: .milliseconds(200), fails: true)
        mock?.simulateDownload(filename: "Quarterly report.pdf", duration: .seconds(30))
        app.rightPanel.sideViewType = .downloadManager
        app.rightPanel.showing = true
        try? await Task.sleep(for: .seconds(1))
      case .quitdownloads:
        // ⌘Q's first press while a download runs: "Quitting Dew?" says it will stop.
        (app.engine.underlying as? MockBrowserEngine)?.simulateDownload(filename: "Quarterly report.pdf", duration: .seconds(30))
        try? await Task.sleep(for: .milliseconds(500))
        app.commandSystem?.env.modals.present(.quitting)
      case .downloadsstates, .downloadsstatesdark, .downloadshover, .downloadshoverdark, .downloadsempty, .downloadsemptydark:
        // The Downloads panel in each of its states, light or dark: none at all, or (newest first) one running, one that
        // failed, one canceled, and two finished (a PDF opens, anything else shows in Finder). `downloadshover`: the
        // pointer on the finished PDF's row (its hover fill and Show in Finder).
        app.preferences.colorScheme = rawValue.hasSuffix("dark") ? .dark : .light
        app.updatePalette()
        await UIScenarios.clearDownloads(app)
        let empty = self == .downloadsempty || self == .downloadsemptydark
        if !empty, let mock = app.engine.underlying as? MockBrowserEngine {
          mock.simulateDownload(filename: "Holiday photos.zip", duration: .milliseconds(100))
          mock.simulateDownload(filename: "Quarterly report.pdf", duration: .milliseconds(100))
          let cancelled = mock.simulateDownload(filename: "Brand assets.sketch", duration: .seconds(60))
          try? await Task.sleep(for: .milliseconds(200))
          cancelled.cancel()
          mock.simulateDownload(filename: "Fonts.dmg", duration: .milliseconds(150), fails: true)
          mock.simulateDownload(filename: "Design review.mov", totalBytes: 800_000_000, duration: .seconds(4))
        }
        app.rightPanel.sideViewType = .downloadManager
        app.rightPanel.showing = true
        try? await Task.sleep(for: .seconds(1))
        if self == .downloadshover || self == .downloadshoverdark,
           let row = UIScenarios.views(of: DownloadsSide.Row.self, in: window.contentView).first(where: { $0.entry.filename == "Quarterly report.pdf" }),
           let event = NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) {
          row.mouseEntered(with: event)
          try? await Task.sleep(for: .milliseconds(300))
        }
      case .flaggeddownload, .flaggeddownloaddark:
        // Safe Browsing flags two downloads (Chrome holds them): the warning toasts and the downloads view rows. The
        // second finishes well after the first, so its toast is the front card every run (finished together, either was).
        app.preferences.colorScheme = self == .flaggeddownloaddark ? .dark : .light
        app.updatePalette()
        await UIScenarios.clearDownloads(app)
        let mock = app.engine.underlying as? MockBrowserEngine
        mock?.simulateDownload(filename: "Setup Assistant.command", duration: .milliseconds(300), flagged: .dangerous)
        mock?.simulateDownload(filename: "invoice-0042.pkg", duration: .milliseconds(800), flagged: .uncommon)
        app.rightPanel.sideViewType = .downloadManager
        app.rightPanel.showing = true
        try? await Task.sleep(for: .seconds(1.5))
      case .sidehome, .sidehomedark:
        // The right panel's home: its rows' shortcuts in text key caps.
        if self == .sidehomedark {
          app.preferences.colorScheme = .dark
          app.updatePalette()
        }
        app.rightPanel.sideViewType = .home
        app.rightPanel.showing = true
        try? await Task.sleep(for: .milliseconds(600))
      case .extensions, .extensionsdark, .extensionsempty, .extensionsscroll, .extensionswide, .extensionsnopm:
        // The Extensions panel at its usual width: with five installed (the password manager and the ad blocker, two
        // active everywhere, one in this workspace, the unpacked one off), or with none, or (`extensionsscroll`) with nine
        // more active everywhere, so the panel scrolls (with `-AppleShowScrollBars Always`, beside a scroll bar).
        // `extensionswide`: the five at 600 pt (five columns, "Ad blocker" about its column's width), light;
        // `extensionsnopm`: the same with Dew's own passwords, so the ad blocker is the row's only default.
        if let mock = (app.engine.underlying as? MockBrowserEngine)?.mockExtensions, let model = app.extensions?.model {
          UIScenarios.extensionsBeforeScenario = (mock.installed, model.settings)
          if self == .extensionsempty {
            mock.installed = []
          } else {
            UIScenarios.giveKnownExtensionsTheirIcons(app)
            for (id, name, hue) in [("eimadpbcbfnmbkopoojfekhnkhdbieeh", "Dark Reader", 0.08), ("kbfnbcaeplbcioakkpcpgfkobkghlhen", "Grammarly", 0.42),
                                    ("bmnlcjabgnpnenekpadlanbbkooimhnj", "Honey", 0.12)] where !mock.installed.contains(where: { $0.id == id }) {
              mock.installed.append(ExtensionInfo(id: id, name: name, version: "1.0", description: "", isEnabled: true,
                                                  iconPNG: MockExtensionsController.icon(hue: hue), hasPopup: true, optionsURL: nil,
                                                  homepageURL: nil, isUnpacked: false, permissions: []))
            }
            if self == .extensionsscroll {
              let more = ["Momentum", "Loom", "Pocket", "Wappalyzer", "JSON Viewer", "ColorZilla", "Tampermonkey", "Rakuten", "Toby"]
              for (i, name) in more.enumerated() {
                let id = String(repeating: "p", count: 31) + String(UnicodeScalar(UInt8(ascii: "a") + UInt8(i)))
                guard !mock.installed.contains(where: { $0.id == id }) else { continue }
                mock.installed.append(ExtensionInfo(id: id, name: name, version: "1.0", description: "", isEnabled: true,
                                                    iconPNG: MockExtensionsController.icon(hue: Double(i) / 9), hasPopup: true, optionsURL: nil,
                                                    homepageURL: nil, isUnpacked: false, permissions: []))
              }
            }
          }
          model.reloadInstalled()
          if self != .extensionsempty {
            model.setDefaultPasswordManager(self == .extensionsnopm ? ExtensionDefaults.builtIn : "aeblfdkhhhdcdjpifhhbdiojplfjncoa")
            model.setDefaultAdBlocker(ExtensionDefaults.recommendedAdBlockerID)
            if let ws { model.move("bmnlcjabgnpnenekpadlanbbkooimhnj", to: .workspace(ws.id), from: ws.id) }
            model.setPinned("eimadpbcbfnmbkopoojfekhnkhdbieeh", in: ws?.id, pinned: true)
          }
        }
        UIScenarios.panelWidthBeforeScenario = app.rightPanel.savedWidth
        let wide = self == .extensionswide || self == .extensionsnopm
        if wide || self == .extensionsdark {
          app.preferences.colorScheme = self == .extensionsdark ? .dark : .light
          app.updatePalette()
        }
        app.rightPanel.width = wide ? 600 : RightPanelState.initialWidth
        app.rightPanel.sideViewType = .extensions
        app.rightPanel.showing = true
      case .miniwindow:
        if let t = ws?.primaryTabs.first { app.effects.openMiniWindows(for: [t]) }
      case .minilinktip:
        // A link from another app in its mini-window, with its first-time tip (`MiniWindowExternalTip`).
        if let t = ws?.primaryTabs.first {
          app.effects.openMiniWindows(for: [t], external: true)
          app.effects.miniWindows.showTipForScenario()
          try? await Task.sleep(for: .milliseconds(600))
        }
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
      case .wssettingsunlisted, .wssettingsnoneon:
        // Workspace Settings before the engine's first listing after launch (nothing to say about extensions yet), and
        // once listed with none on in the workspace (the line shows).
        if let mock = (app.engine.underlying as? MockBrowserEngine)?.mockExtensions, let model = app.extensions?.model, let ws {
          UIScenarios.extensionsBeforeScenario = (mock.installed, model.settings)
          if self == .wssettingsunlisted {
            mock.installed = []
            mock.isInstalledListCurrent = false
            model.reloadInstalled()
          } else {
            for info in model.activeExtensions(in: ws.id) { model.move(info.id, to: .disabled, from: ws.id) }
          }
        }
        ws?.liveState.editingAttribute = .settings
      case .wsrename:
        ws?.liveState.editingAttribute = .title
      case .rename:
        if let t = ws?.primaryTab { app.sidebar.renamingTabID = t.id }
      case .rowiconframes:
        // A page row's icon going and coming back for a rename (`TabRowIcon`'s pivot), captured on every frame it can:
        // the first page's row, whose icon has shown its image (`rowiconframes-shown-<in|out>-f<NN>.png`), and a new
        // page's at the list's end whose icon never had one (Dew's mark), so it comes back without the pivot
        // (`rowiconframes-new-…`). Times in `rowiconframes.txt`.
        guard let ws, let shown = ws.primaryTabs.first,
              let fresh = app.actions.createTab(in: ws, url: URL(string: "dew://acknowledgements")!, switchToTab: false) else { break }
        UIScenarios.rowIconFramesTab = fresh.id
        try? await Task.sleep(for: .milliseconds(900))
        var log = ""
        for (name, tab) in [("shown", shown), ("new", fresh)] {
          for phase in ["in", "out"] {
            let start = Date()
            app.sidebar.renamingTabID = phase == "in" ? tab.id : nil
            for i in 0..<20 {
              WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent(
                String(format: "rowiconframes-\(name)-\(phase)-f%02d.png", i)))
              log += String(format: "%@ %@ f%02d %4.0f ms\n", name, phase, i, Date().timeIntervalSince(start) * 1000)
              try? await Task.sleep(for: .milliseconds(4))
            }
            try? await Task.sleep(for: .milliseconds(600))
          }
        }
        try? log.write(to: UIScenarios.snapshotDir.appendingPathComponent("rowiconframes.txt"), atomically: true, encoding: .utf8)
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
        // The solid frame (as in full screen, or the frame on macOS 15), to compare with `main`.
        app.forcesSolidFrame = true
        if let t = ws?.primaryTabs.dropFirst(1).first { app.actions.goToTab(t) }
      case .preferences:
        app.commandSystem?.env.modals.present(.accountPreferences(.general))
      case .peek:
        // A link from a pinned page to another site: Peek over the page.
        guard let t = ws?.primaryTab, let b = app.runtime.browser(for: t) as? MockBrowserHandle else { return }
        t.pinned = true
        t.pinnedURL = t.url
        app.preferences.peekPinnedPageLinks = true
        b.simulateNavigation(to: URL(string: "https://en.wikipedia.org/wiki/Dew")!, userGesture: true, isRedirect: false)
        try? await Task.sleep(for: .milliseconds(900))
      case .listmodal:
        app.commandSystem?.env.modals.present(.changePreferredColorScheme)
      case .hindsightread, .hindsightaddress:
        // Pages Hindsight kept as markdown, a shop's (light): "From pages you read" for a word, its passage the page's
        // words, not its images' addresses (read); the bar opened on another page of the same shop, with nothing from what
        // was kept (address).
        guard let env = app.commandSystem?.env, let hindsight = app.services.hindsight,
              let t = ws?.primaryTab else { return }
        app.preferences.colorScheme = .light
        app.updatePalette()
        hindsight.turnOn()
        guard let store = await hindsight.openedStore() else { return }
        let cdn = "https://cdn.lanternshop.example/store_item_assets"
        let pages = [
          HindsightPage(url: URL(string: "https://lanternshop.example/app/4217/paper-lanterns")!, title: "Paper lanterns – Lantern Shop", text: """
            [![](\(cdn)/4217/header.jpg?t=1731)](https://lanternshop.example/app/4217)
            ![](\(cdn)/4217/ss_1.jpg) ![](\(cdn)/4217/ss_2.jpg) ![](\(cdn)/4217/ss_3.jpg)
            # Paper **lanterns**
            > Made by hand by [Lantern Works](https://lanternshop.example/developer/lanternworks)
            Hang paper lanterns along the porch: each one glows for *six hours* on a single candle. Care tips at https://lanternshop.example/help.
            """, capturedAt: Date().addingTimeInterval(-2 * 86_400)),
          HindsightPage(url: URL(string: "https://lanternshop.example/app/5120/brass-lanterns")!, title: "Brass lanterns – Lantern Shop", text: """
            ![](\(cdn)/5120/header.jpg?t=1729) ![](\(cdn)/5120/ss_1.jpg)
            ## Brass lanterns
            - [Storm-proof](https://lanternshop.example/tag/storm) brass lanterns keep a flame lit in wind and rain.
            - Ships in a gift box.
            """, capturedAt: Date().addingTimeInterval(-6 * 86_400)),
        ]
        for page in pages { _ = try? await store.keep(page) }
        UIScenarios.visitNameTabURL = t.url
        if self == .hindsightread {
          env.modals.present(.lazySearch(LazySearchRequest(text: "lanterns")))
        } else {
          app.runtime.navigate(t, to: URL(string: "https://lanternshop.example/app/9001/glass-lanterns")!)
          try? await Task.sleep(for: .milliseconds(900))
          env.editTabURL(t.id)
        }
        try? await Task.sleep(for: .milliseconds(900))
      case .visitnamehere, .visitnameleft, .visitnameback:
        // A page kept on Shelves under a name of its own (light): the tab shows it there (here), the next page's own title
        // once a link leads on (left), and the name again back on the page (back).
        guard let t = ws?.primaryTab, let b = app.runtime.browser(for: t) as? MockBrowserHandle else { return }
        app.preferences.colorScheme = .light
        app.updatePalette()
        UIScenarios.visitNameTabURL = t.url
        // From another page first, so the visit counts as one (the scenario before may have ended on GitHub).
        app.runtime.navigate(t, to: URL(string: "https://news.ycombinator.com/")!)
        try? await Task.sleep(for: .milliseconds(900))
        let kept = URL(string: "https://github.com/")!
        _ = app.library.saveToUnsorted(url: kept, title: "GitHub")
        app.library.renameShelfPage(url: kept, to: "My GitHub", ownTitle: "GitHub")
        app.runtime.navigate(t, to: kept)
        try? await Task.sleep(for: .milliseconds(900))
        if self != .visitnamehere {
          b.simulateNavigation(to: URL(string: "https://en.wikipedia.org/wiki/Dew")!, userGesture: true, isRedirect: false)
          try? await Task.sleep(for: .milliseconds(900))
        }
        if self == .visitnameback {
          app.runtime.goBack(t)
          try? await Task.sleep(for: .milliseconds(900))
        }
      case .shelvesempty, .shelves, .shelvesdark, .shelfpicker, .shelfpickerdark, .shelfopenconfirm, .shelfopenedfolder, .shelvesstarlead, .shelvesstarlist, .shelvesstarchip, .shelvestophit, .shelvesimported, .tagshelves, .shelfpickeralso, .shelveshashlead, .shelvesexportcommand, .shelvesexported, .shelfrename, .shelfrenameedit, .shelfnameedit, .newshelfedit:
        // Shelves: empty; filled, Unsorted's pages at all three ages; the picker on a saved page (in
        // dark too); Open on a shelf of 64 pages asking first.
        guard let env = app.commandSystem?.env else { return }
        DemoContent.clearShelves(app: app)
        if self == .shelvesdark || self == .shelfpickerdark {
          app.preferences.colorScheme = .dark
          app.updatePalette()
        }
        if self == .shelvesimported {
          DemoContent.seedImportedShelves(app: app)
        } else if self == .tagshelves {
          // Tags become shelves: a person's tags and an older import's "chrome" tag, moved.
          DemoContent.seedTagShelves(app: app)
        } else if self != .shelvesempty && self != .newshelfedit {
          DemoContent.seedShelves(app: app)
        }
        switch self {
        case .shelvesstarlead:
          // `*` typed: the Bookmarks row first, with the tab key.
          env.modals.present(.lazySearch(LazySearchRequest(text: "*")))
        case .shelveshashlead:
          // `#`, where tags were: the same Bookmarks row.
          env.modals.present(.lazySearch(LazySearchRequest(text: "#")))
        case .shelvesstarlist:
          // ★ Bookmarks (Tab on `*`): the shelves, then their pages under their path.
          env.modals.present(.lazySearch(LazySearchRequest(filter: .bookmarks(scopeID: nil, path: nil))))
        case .shelvesstarchip:
          // ★ scoped to Recipes › Baking: its chip, and the folder's pages (Bread's under their path).
          if let baking = app.library.shelfPlaces.first(where: { $0.path == "Recipes › Baking" }) {
            env.modals.present(.lazySearch(LazySearchRequest(filter: .bookmarks(scopeID: baking.id, path: baking.path))))
          }
        case .shelvesexportcommand:
          // ⌘K (the commands filter, as `lazySearchCommands` opens it) with "export book" typed: Export bookmarks.
          env.modals.present(.lazySearch(LazySearchRequest(text: "export book", filter: .command)))
        case .shelvesexported:
          // Shelves, and the toast Export bookmarks leaves once the file is written (the save panel is the system's).
          env.modals.present(.shelves)
          let file = await app.library.exportShelves()
          var toast = ShelfExport.doneToast(pages: file.pages, fileName: ShelfExport.defaultFileName()) {}
          toast.sticky = true
          app.toasts.post(toast)
        case .shelvestophit:
          // A shelved page in Top Hits with its ★ chip.
          env.modals.present(.lazySearch(LazySearchRequest(text: "sourdough")))
        case .shelfpicker, .shelfpickerdark:
          guard let tab = ws?.primaryTab, let url = tab.url else { return }
          let title = tab.overriddenTitle ?? tab.title ?? ""
          app.library.saveToUnsorted(url: url, title: title)
          env.modals.present(.shelfPicker(ShelfPickerRequest(url: url, title: title)))
        case .shelfrename, .shelfrenameedit:
          // A page row's pencil on hover (Serious Eats on Recipes), and its name being edited in place.
          if let row = app.library.shelvedPages(for: URL(string: "https://www.seriouseats.com/")!).first {
            ShelvesModalView.scenarioRows = .init(hovered: row.id, renaming: self == .shelfrenameedit ? row.id : nil,
                                                  draft: "Serious Eats – weeknight ideas")
          }
          env.modals.present(.shelves)
        case .shelfnameedit:
          // Recipes' name being edited in its card's header (⋯ › Rename), a new name typed.
          if let recipes = app.library.shelves.first(where: { $0.title == "Recipes" }) {
            ShelvesModalView.scenarioRows = .init(draft: "Recipes to try", renamingShelf: recipes.id)
          }
          env.modals.present(.shelves)
        case .newshelfedit:
          // The New shelf card clicked and a name typed, with no shelves yet (so the card is in view).
          ShelvesModalView.scenarioRows = .init(draft: "Reading", newShelf: true)
          env.modals.present(.shelves)
        case .shelfpickeralso:
          // A page on Recipes and Baking, the picker up, ⌥ held: "Also here" on the highlighted Unsorted, "Here" on both.
          guard let tab = ws?.primaryTab, let url = tab.url else { return }
          let title = tab.overriddenTitle ?? tab.title ?? ""
          for path in ["Recipes", "Recipes › Baking"] {
            if let place = app.library.shelfPlaces.first(where: { $0.path == path }) { app.library.alsoPlacePage(url: url, title: title, in: place.id) }
          }
          env.modals.present(.shelfPicker(ShelfPickerRequest(url: url, title: title)))
          try? await Task.sleep(for: .milliseconds(500))
          DemoContent.postOption(true, in: app)
        case .shelfopenedfolder:
          // Open on Recipes: its pages as a folder at the end of this workspace's Main (Baking and Bread as dividers),
          // its first page shown.
          // As Open does: the modal closes first.
          env.modals.dismiss()
          try? await Task.sleep(for: .milliseconds(300))
          if let recipes = app.library.shelves.first(where: { $0.title == "Recipes" }) { app.openShelf(recipes.id) }
          try? await Task.sleep(for: .milliseconds(800))
          // The demo workspace fills Main: scrolled to its end, the whole folder shows above the pinned New Page row.
          if let table = app.dragController.tabList?.table {
            table.scrollRowToVisible(max(0, table.numberOfRows - 1))
          }
          try? await Task.sleep(for: .milliseconds(500))
          return
        case .shelfopenconfirm:
          env.modals.present(.shelves)
          try? await Task.sleep(for: .milliseconds(300))
          if let big = app.library.shelves.first(where: { $0.title == DemoContent.bigShelfTitle }) { ShelfOpening.open(big.id, env: env) }
        default:
          env.modals.present(.shelves)
        }
        try? await Task.sleep(for: .milliseconds(800))
      case .quickempty, .quickemptyrebound, .quickemptyunbound, .quickemptylive, .quickemptynarrowed, .quickemptywidened,
           .shelvesemptyunbound, .bookmarksempty,
           .bookmarksemptyunbound:
        // Sentences that say what to press: with the default
        // key, a key of the person's own, and none bound. Empty Quick, empty Shelves, and Bookmarks with nothing saved.
        guard let env = app.commandSystem?.env else { return }
        switch self {
        case .quickemptyrebound: env.shortcuts.setShortcuts([Shortcut("k", [.command, .option])], for: .goToQuick)
        case .quickemptyunbound: env.shortcuts.setShortcuts([], for: .goToQuick)
        case .shelvesemptyunbound, .bookmarksemptyunbound: env.shortcuts.setShortcuts([], for: .savePage)
        default: break
        }
        switch self {
        case .quickempty, .quickemptyrebound, .quickemptyunbound, .quickemptylive, .quickemptynarrowed, .quickemptywidened:
          // The reference sidebar: the workspace row and the Pinned section (Classic sidebar off), where empty Quick
          // says what it's for (the workspace column has no line there).
          app.preferences.enableWorkspaceRow = true
          if self == .quickemptylive {
            // A narrow sidebar, set before Quick's rows are made: Q's line takes 2 lines there, ⌥⌘K's 3.
            UIScenarios.sidebarWidthBefore = app.layout.leftPanelWidth
            app.layout.leftPanelWidth = 250
            try? await Task.sleep(for: .milliseconds(500))
          }
          // Quick's rows made at one end of the sidebar's widths, then its edge dragged to the other, one width a frame,
          // and let go there: the line takes its height at each width (`TabListController.tableWidthChanged`).
          let resize: (from: CGFloat, to: CGFloat)? = switch self {
          case .quickemptynarrowed: (LayoutState.maxLeftPanelWidth, LayoutState.minLeftPanelWidth)
          case .quickemptywidened: (LayoutState.minLeftPanelWidth, LayoutState.maxLeftPanelWidth)
          default: nil
          }
          if let resize {
            UIScenarios.sidebarWidthBefore = app.layout.leftPanelWidth
            app.layout.leftPanelWidth = resize.from
            try? await Task.sleep(for: .milliseconds(500))
          }
          let quick = app.actions.ensureQuick()
          app.actions.goToWorkspace(quick)
          for tab in quick.tabs { app.actions.removeTab(tab, userInitiated: false, canUndo: false) }
          app.refreshDisplayedTabs(immediately: true)
          try? await Task.sleep(for: .milliseconds(500))
          if let resize {
            let step: CGFloat = resize.to > resize.from ? 2 : -2
            for x in stride(from: resize.from, through: resize.to, by: step) {
              app.sidebar.liveResizeWidth = x
              try? await Task.sleep(for: .milliseconds(16))
            }
            app.layout.leftPanelWidth = resize.to
            app.sidebar.liveResizeWidth = nil
            try? await Task.sleep(for: .milliseconds(500))
          }
          if self == .quickemptylive {
            // Rebound while empty Quick shows: the row grows with the longer line (`TabListController.trackQuickKeys`).
            env.shortcuts.setShortcuts([Shortcut("k", [.command, .option])], for: .goToQuick)
            try? await Task.sleep(for: .milliseconds(500))
          }
        case .shelvesemptyunbound:
          DemoContent.clearShelves(app: app)
          env.modals.present(.shelves)
        case .bookmarksempty, .bookmarksemptyunbound:
          DemoContent.clearShelves(app: app)
          env.modals.present(.lazySearch(LazySearchRequest(filter: .bookmarks(scopeID: nil, path: nil))))
        default:
          break
        }
        try? await Task.sleep(for: .milliseconds(800))
      case .lockedurl:
        // Edit pinned URL with its hint pill (it fades in after 0.5 s).
        guard let t = ws?.primaryTab else { return }
        t.pinned = true
        t.pinnedURL = t.url
        app.commandSystem?.env.modals.present(.editPinnedUrl(tabID: t.id))
        try? await Task.sleep(for: .milliseconds(1200))
      case .wshud:
        // The workspace switcher: the sidebar hidden and ⌘ held.
        app.layout.showLeftPanel = false
        try? await Task.sleep(for: .milliseconds(300))
        app.sidebar.showWorkspaceNumbers = true
        try? await Task.sleep(for: .milliseconds(400))
      case .sitesettings:
        app.commandSystem?.env.modals.present(.preferencesList())
      case .importfile, .importfilemany, .importfileproblem, .importfilenone:
        // Import bookmarks with Safari the only browser (`importfilemany`: six, folded under More browsers;
        // `importfilenone`: none), and the Bookmarks file row under them; `importfileproblem`: after a file that isn't a
        // bookmarks file, its line under the row. Light, an empty home.
        guard let importer = app.commandSystem?.importer else { break }
        app.preferences.colorScheme = .light
        app.updatePalette()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("dew-ui-import-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        UIScenarios.importLocatorBefore = importer.locator
        UIScenarios.importHome = home
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.presentImport(types: [.bookmarks])
        guard let flow = importer.currentFlow else { break }
        let browsers: [ImportBrowser] = switch self {
        case .importfilenone: []
        case .importfilemany: [.chrome, .dia, .brave, .firefox, .edge, .safari]
        default: [.safari]
        }
        flow.browsers = browsers.map {
          ImportBrowserOption(browser: $0, isInstalled: true, hasData: true, isDefault: false, permission: $0 == .safari ? .fullDiskAccess : nil, summary: nil)
        }
        flow.browser = flow.browsers.first?.browser
        if self == .importfileproblem { flow.bookmarksFileProblem = .notABookmarksFile }
        try? await Task.sleep(for: .milliseconds(800))
      case .importsheet, .importsheetmany, .importsheetshort:
        // The browser picker with tiles of every text length (none, one line, two), as on a Mac with many browsers. An
        // empty home, so the picker's own scan finds nothing to write over these summaries. `importsheetmany`: every
        // browser and the SigmaOS tile (six rows: the grid stops at 330 pt and scrolls under its title);
        // `importsheetshort`: those in a 440 pt window (the grid gives way, down to one row).
        if self == .importsheetshort {
          UIScenarios.importWindowBefore = (window, window.frame)
          window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - 440, width: window.frame.width, height: 440), display: true)
          try? await Task.sleep(for: .milliseconds(400))
        }
        guard let importer = app.commandSystem?.importer else {
          app.commandSystem?.env.modals.present(.syncBrowserView(importTypes: nil))
          break
        }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("dew-ui-import-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        UIScenarios.importLocatorBefore = importer.locator
        UIScenarios.importHome = home
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.presentImport()
        let tabs = "open tabs · history · logins"
        var tiles: [(ImportBrowser, String?, ImportPermission?)] = [
          (.safari, nil, .fullDiskAccess), (.chrome, nil, nil), (.arc, "2 spaces · 7 pinned · 4 favorites", nil),
          (.dia, "2 profiles · open tabs · bookmarks", nil), (.brave, nil, nil), (.firefox, nil, nil), (.edge, nil, nil), (.comet, tabs, nil),
          (.opera, nil, nil), (.vivaldi, nil, nil), (.helium, tabs, nil), (.aside, "open tabs · bookmarks · history", nil),
          (.ardia, "2 profiles · 5 pinned · 4 top apps", nil), (.sidekick, tabs, nil),
        ]
        if self != .importsheet {
          tiles += [(.zen, nil, nil), (.atlas, tabs, nil), (.orion, "bookmarks · history", nil), (.sigmaOS, nil, .browserData)]
        }
        importer.currentFlow?.browsers = tiles.map { browser, summary, permission in
          ImportBrowserOption(browser: browser, isInstalled: true, hasData: true, isDefault: false, permission: permission, summary: summary)
        }
      case .importoptions, .importoptionsdark, .importoptionschrome:
        // The import's options popover with counts as after a scan (Safari: 71 bookmarks, 6,144 pages, 113 sites, no
        // open tabs; Chrome adds a second profile and passwords). An empty home, so nothing real is read or asked for.
        guard let importer = app.commandSystem?.importer else { break }
        app.preferences.colorScheme = self == .importoptionsdark ? .dark : .light
        app.updatePalette()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("dew-ui-import-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        UIScenarios.importLocatorBefore = importer.locator
        UIScenarios.importHome = home
        importer.locator = BrowserImportLocator(homeDirectory: home)
        let browser: ImportBrowser = self == .importoptionschrome ? .chrome : .safari
        importer.presentImport(browser: browser)
        guard let flow = importer.currentFlow else { break }
        // The real count (of the empty home) finishes first, so it can't overwrite the fake one.
        for _ in 0..<100 where flow.scanning { try? await Task.sleep(for: .milliseconds(100)) }
        let counts: [ImportDataType: Int] = [.bookmarks: 71, .history: 6_144, .cookies: 113, .passwords: 42, .session: 0, .extensions: 5]
        flow.kinds = browser.supportedTypes.map { type in
          var kind = ImportKindOption(type: type, browser: browser)
          kind.count = counts[type]
          return kind
        }
        flow.selectedTypes = Set(browser.supportedTypes).subtracting([.session])
        if browser == .chrome {
          flow.profiles = [ImportProfile(name: "Personal", directory: home.appendingPathComponent("Default")),
                           ImportProfile(name: "Work", directory: home.appendingPathComponent("Profile 1"))]
          flow.profile = flow.profiles.first
        }
      case .importempty:
        // Import from Safari with no kind picked (an empty home, so nothing real is read or asked for): Start is
        // disabled, in the shared button styles' disabled look.
        guard let importer = app.commandSystem?.importer else { break }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("dew-ui-import-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        UIScenarios.importLocatorBefore = importer.locator
        UIScenarios.importHome = home
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.presentImport(browser: .safari)
        for _ in 0..<100 where importer.currentFlow?.scanning == true { try? await Task.sleep(for: .milliseconds(100)) }
        importer.currentFlow?.selectedTypes = []
      case .renamemodal:
        if let t = ws?.primaryTab { app.commandSystem?.env.modals.present(.renameTab(tabID: t.id)) }
      case .importpasswords, .importpasswordsdark, .importpasswordschrome, .importpasswordschromedark, .importpasswordssigmaos, .importpasswordssigmaosdark, .importpasswordssigmaoszero:
        // "Import your passwords into Dew!" on its Safari & Passwords app tab, its Chrome tab, or its SigmaOS tab (the
        // one-click "Bring passwords from SigmaOS"); light, and `…dark`. `…sigmaoszero` opens on Safari with no SigmaOS
        // count, to show the SigmaOS source absent from the row.
        let dark = self == .importpasswordsdark || self == .importpasswordschromedark || self == .importpasswordssigmaosdark
        app.preferences.colorScheme = dark ? .dark : .light
        app.updatePalette()
        ImportPasswordsView.scenarioSource = switch self {
        case .importpasswordschrome, .importpasswordschromedark: .chrome
        case .importpasswordssigmaos, .importpasswordssigmaosdark: .sigmaos
        default: .safari
        }
        // The SigmaOS source shows only in a run that may touch SigmaOS data AND when the helper counted some on this
        // Mac; set both for the capture. `…sigmaoszero` sets the count to 0, so the source stays hidden.
        if self == .importpasswordssigmaos || self == .importpasswordssigmaosdark {
          app.backend?.offersSigmaOSData = true
          app.backend?.sigmaOSPasswordCount = 36
        }
        if self == .importpasswordssigmaoszero {
          app.backend?.offersSigmaOSData = true
          app.backend?.sigmaOSPasswordCount = 0
        }
        app.commandSystem?.env.modals.present(.importView(.passwords), keyboardShortcut: false)
      case .floatingopen, .floatingopendark:
        // The floating sidebar, revealed as a panel over the page (as by the left-edge hover, which would hide it again).
        if self == .floatingopendark {
          app.preferences.colorScheme = .dark
          app.updatePalette()
        }
        app.layout.toggleLeftPanel(focusMode: false)
        try? await Task.sleep(for: .milliseconds(400))
        withAppAnimation(.fastSnap) { app.layout.showLeftPanel = true }
        try? await Task.sleep(for: .milliseconds(400))
      case .peekframes:
        // The floating sidebar coming out and going back with favorites, captured on every frame it can
        // (`peekframes-in-f<NN>.png`, `peekframes-out-f<NN>.png`, times in `peekframes.txt`).
        DemoContent.seedFavorites(app: app, count: 4)
        app.layout.toggleLeftPanel(focusMode: false)
        try? await Task.sleep(for: .milliseconds(900))
        var log = ""
        for phase in ["in", "out"] {
          let start = Date()
          withAppAnimation(.fastSnap) { app.layout.showLeftPanel = phase == "in" }
          for i in 0..<30 {
            WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent(String(format: "peekframes-\(phase)-f%02d.png", i)))
            log += String(format: "%@ f%02d %4.0f ms\n", phase, i, Date().timeIntervalSince(start) * 1000)
            try? await Task.sleep(for: .milliseconds(4))
          }
          try? await Task.sleep(for: .milliseconds(600))
        }
        try? log.write(to: UIScenarios.snapshotDir.appendingPathComponent("peekframes.txt"), atomically: true, encoding: .utf8)
      case .nowplaying, .nowplayingdark:
        // The player card at the sidebar's bottom (`NowPlayingCard`): the demo's "Lo-fi beats" page left playing in the
        // background, a track with next and previous, the same in both builds (a copy is judged by it).
        app.preferences.colorScheme = self == .nowplayingdark ? .dark : .light
        app.updatePalette()
        guard let ws, let yt = ws.primaryTabs.first(where: { $0.title == "Lo-fi beats to code to" }),
              let page = app.runtime.ensureBrowser(for: yt) as? MockBrowserHandle else { break }
        page.simulateMediaSession(PageMediaSession(isPlaying: true, title: "Lo-fi beats to code to", artist: "Lofi Girl",
                                                   canGoNext: true, canGoPrevious: true))
        try? await Task.sleep(for: .milliseconds(1200))
      case .bigswitch:
        // A switch into and out of a 500-page workspace, 3 times each way (`bigswitch.txt`): per switch, the time from the
        // switch to the end of its run-loop turn (layout and commit included), the list's rows and the row views it made,
        // the row layouts, and the window's views (what AppKit walks for the next key view). The same in both builds.
        guard let home = app.currentWorkspace else { break }
        let big = app.actions.createWorkspace(title: "Big", icon: "📚", goTo: false)
        for i in 0..<500 { big.addToTabs(BrowserTab(url: URL(string: "https://example.com/page/\(i)")!, title: "Big page \(i)")) }
        try? await Task.sleep(for: .milliseconds(500))
        func views(_ v: NSView) -> Int { 1 + v.subviews.reduce(0) { $0 + views($1) } }
        var log = ""
        for round in 0..<3 {
          for target in [big, home] {
            SwitchCost.reset()
            SidebarCellCounters.layouts = 0
            SidebarCellCounters.layoutMs = 0
            SidebarCellCounters.rootLayouts = 0
            let t0 = CACurrentMediaTime()
            SwitchCost.untilEndOfTurn("bigswitch.turn")
            app.actions.goToWorkspace(target)
            let call = (CACurrentMediaTime() - t0) * 1000
            try? await Task.sleep(for: .milliseconds(600))
            let turn = SwitchCost.stats["bigswitch.turn"]?.ms ?? -1
            var made = 0
            app.dragController.tabList?.table?.enumerateAvailableRowViews { _, _ in made += 1 }
            let rows = app.dragController.tabList?.rows.count ?? -1
            let parts = SwitchCost.stats.filter { $0.key != "bigswitch.turn" }.sorted { $0.value.ms > $1.value.ms }.prefix(6)
              .map { "\($0.key) \(String(format: "%.1f", $0.value.ms))ms×\($0.value.count)" }.joined(separator: ", ")
            log += String(format: "round %d to %@: call %.1f ms, to end of turn %.1f ms; list rows %d, row views made %d, row layouts %d (%.1f ms), root layouts %d, window views %d; parts: %@\n",
                          round, target === big ? "Big (500)" : "Home", call, turn, rows, made, SidebarCellCounters.layouts,
                          SidebarCellCounters.layoutMs, SidebarCellCounters.rootLayouts, window.contentView.map(views) ?? -1, parts)
          }
        }
        try? log.write(to: UIScenarios.snapshotDir.appendingPathComponent("bigswitch.txt"), atomically: true, encoding: .utf8)
        app.actions.deleteWorkspace(big, undoable: false, userInitiated: false)
      case .slideframes:
        // The slides `shell-perf/core` presses, each captured on every frame it can, there and back
        // (`slideframes-<slide>-<way>-f<NN>.png`, times in `slideframes.txt`): the motion proof's frames,
        // the same in the app.
        var log = ""
        let slides: [(String, () -> Void)] = [
          ("split", { app.toggleSplitScreen() }),
          ("sidebar", { withAppAnimation(.fastSnap) { app.layout.toggleLeftPanel(focusMode: app.focus.focusMode) } }),
          ("focus", { app.toasts.post(withFocusModeToggle { app.focus.toggleFocusMode() }) }),
          ("cmdT", {
            if app.commandSystem?.env.modals.modal == nil { app.openCommandBar?(CommandBarRequest(mode: .search)) }
            else { app.commandSystem?.env.modals.dismiss() }
          }),
        ]
        for (name, toggle) in slides {
          for way in ["there", "back"] {
            let start = Date()
            toggle()
            for i in 0..<30 {
              WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent(String(format: "slideframes-\(name)-\(way)-f%02d.png", i)))
              log += String(format: "%@ %@ f%02d %4.0f ms\n", name, way, i, Date().timeIntervalSince(start) * 1000)
              try? await Task.sleep(for: .milliseconds(4))
            }
            try? await Task.sleep(for: .milliseconds(700))
          }
        }
        try? log.write(to: UIScenarios.snapshotDir.appendingPathComponent("slideframes.txt"), atomically: true, encoding: .utf8)
      case .sideswitchframes:
        // Settings › General "Sidebar position" changed, left → right → left, with the sidebar hidden, then shown, each
        // captured on every frame it can (`sideswitchframes-<hidden|shown>-<there|back>-f<NN>.png`): nothing sweeps across
        // the page on the way.
        var log = ""
        for state in ["hidden", "shown"] {
          app.setLeftPanel(showing: state == "shown", floating: state == "hidden")
          try? await Task.sleep(for: .milliseconds(800))
          for (way, placement) in [("there", SidebarPlacement.right), ("back", SidebarPlacement.left)] {
            let start = Date()
            app.sidebarPlacement = placement
            for i in 0..<20 {
              WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent(
                String(format: "sideswitchframes-\(state)-\(way)-f%02d.png", i)))
              log += String(format: "%@ %@ f%02d %4.0f ms\n", state, way, i, Date().timeIntervalSince(start) * 1000)
              try? await Task.sleep(for: .milliseconds(4))
            }
            try? await Task.sleep(for: .milliseconds(600))
          }
        }
        app.setLeftPanel(showing: true, floating: false)
        try? log.write(to: UIScenarios.snapshotDir.appendingPathComponent("sideswitchframes.txt"), atomically: true, encoding: .utf8)
      case .focusopen:
        // Focus mode, then the sidebar peeking out as by the override key or the left edge: the panel, no top bar.
        app.toasts.post(app.focus.toggleFocusMode())
        try? await Task.sleep(for: .milliseconds(800))
        withAppAnimation(.fastSnap) { app.layout.showLeftPanel = true }
        try? await Task.sleep(for: .milliseconds(400))
      case .appletsempty:
        DemoContent.clearFavorites(app: app)
      case .wsrowrest, .wsrowrestdark, .wsrowbubble, .wsrow, .wsrowdark, .wsrowcmd, .wsrowcmddark, .wsrowhidden, .wsrownarrow,
           .wsrowtwo, .wsrowmany, .wsrowclip, .wsrowclipdark, .swipechain:
        // The workspace row (Settings › Advanced › Experimental): the sidebar of `sidebarall` without the
        // column; at rest, the icon lifted, the row pinned open, ⌘ held (numbers), ⌘ held with the sidebar hidden, the
        // narrowest sidebar, enough workspaces for two rows and for three that scroll (the block a column beside them), and
        // `…clip` the opening as frames (`<name>-clip/NNN.png`, slowed down 8×).
        let dark = [.wsrowrestdark, .wsrowdark, .wsrowcmddark, .wsrowclipdark].contains(self)
        app.preferences.colorScheme = dark ? .dark : .light
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        app.updatePalette()
        app.preferences.enableWorkspaceRow = true
        app.workspaceRowSettingChanged()
        app.toasts.clearAll()
        if !app.layout.showLeftPanel { app.layout.showLeftPanel = true }
        // Junk drawer holds loose pages and links from other apps: one page so its icon is lit in the bottom bar.
        let quick = app.actions.ensureQuick()
        if quick.tabs.isEmpty { _ = app.actions.createTab(in: quick, url: URL(string: "https://docs.example.com/shared/roadmap")!) }
        DemoContent.seedFavorites(app: app, count: 6)
        if let ws { DemoContent.seedFolder(app: app, in: ws) }
        if self == .wsrowmany || self == .wsrowtwo || self == .swipechain {
          let icons = ["📚", "🏠", "✈️", "🎧", "🧪", "🛒", "🎮", "📈", "🌱", "🧘", "🍳", "📷", "🎨", "🧭", "🎲", "🪴"]
          for (i, icon) in icons.prefix(self == .wsrowtwo ? 4 : icons.count).enumerated() {
            _ = app.actions.createWorkspace(title: "Space \(i + 1)", icon: icon, goTo: false)
          }
        }
        if let other = app.library.visibleWorkspaces.first(where: { $0 !== app.currentWorkspace && !$0.isSpecial }) {
          other.showBadge = true
        }
        if self == .wsrownarrow {
          UIScenarios.sidebarWidthBefore = app.layout.leftPanelWidth
          app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth
        }
        app.refreshDisplayedTabs(immediately: true)
        try? await Task.sleep(for: .milliseconds(700))
        let row = app.workspaceRow!
        switch self {
        case .wsrowbubble:
          row.debugRaiseBubble()
        case .wsrow, .wsrowdark, .wsrownarrow, .wsrowtwo, .wsrowmany:
          row.iconClicked()
        case .wsrowcmd, .wsrowcmddark:
          app.sidebar.showWorkspaceNumbers = true
          row.commandHoldBegan()
        case .wsrowhidden:
          app.layout.toggleLeftPanel(focusMode: false)
          try? await Task.sleep(for: .milliseconds(600))
          app.sidebar.showWorkspaceNumbers = true
          row.commandHoldBegan()
          try? await Task.sleep(for: .milliseconds(400))
        case .wsrowclip, .wsrowclipdark:
          // Slowed 8× so the in-process captures (~20 ms each) catch the drop's frames.
          row.view?.dripTimeScale = 8
          let dir = UIScenarios.snapshotDir.appendingPathComponent("\(rawValue)-clip")
          try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
          row.debugRaiseBubble()
          try? await Task.sleep(for: .milliseconds(150))
          row.iconClicked()
          let start = CACurrentMediaTime()
          var i = 0
          while CACurrentMediaTime() - start < 6.0 {
            WindowSnapshot.write(window: window, to: dir.appendingPathComponent(String(format: "%03d.png", i)))
            i += 1
            try? await Task.sleep(for: .milliseconds(15))
          }
          row.view?.dripTimeScale = 1
        case .swipechain:
          // One quick chain of three workspace swipes, as WorkspaceSwipePerfSuite's fingers make them (the shared row
          // controller's debug swipe hooks, the real callback path), 3 s in so a frame capture started with the launch
          // catches it: the presentation cover holds the panes through the chain and fades 0.12 s once 0.1 s passes still.
          if let first = app.library.visibleWorkspacesInThisWindow.first(where: { !$0.isSpecial }) { app.actions.goToWorkspace(first) }
          try? await Task.sleep(for: .seconds(3))
          for k in 0..<3 {
            guard let token = row.debugBeginSwipe() else { break }
            for step in 1...12 {
              row.debugSwipe(token, amount: -0.05 * CGFloat(step))
              try? await Task.sleep(for: .milliseconds(16))
            }
            row.debugSwipe(token, amount: -0.6, ended: true)
            for amount in [0.72, 0.84] as [CGFloat] {
              try? await Task.sleep(for: .milliseconds(16))
              row.debugSwipe(token, amount: -amount)
            }
            if k == 2 {
              try? await Task.sleep(for: .milliseconds(16))
              row.debugSwipe(token, amount: -1, complete: true)
            }
          }
          try? await Task.sleep(for: .milliseconds(1500))
          NSLog("Dew swipechain: chain played, presentation holds %d, held now %@", app.presentationHolds,
                app.presentationHold == nil ? "no" : "yes")
        default:
          break
        }
        try? await Task.sleep(for: .milliseconds(600))
      case .fullscreenmenubar:
        // Full screen with the menu bar down (as the pointer at the top brings it) and the auto-hidden top bar revealed,
        // with `--ui-sidebar-placement=left|top|bottom`: the cards go down with the bar, a bottom strip stays on the
        // window's bottom.
        window.toggleFullScreen(nil)
        try? await Task.sleep(for: .seconds(1.6))
        app.layout.autoHideTopBar = true
        app.layout.shiftTopBar = true
        withAppAnimation(nil) { app.layout.showTopBar = true }
        try? await Task.sleep(for: .milliseconds(700))
      case .stripfolder, .stripallpages:
        // The sidebar at the top (`--ui-sidebar-placement=top`): a folder's pill's drop-down, or the ☰ list of every page.
        DemoContent.seedFavorites(app: app, count: 4)
        if let ws { DemoContent.seedFolder(app: app, in: ws) }
        app.refreshDisplayedTabs(immediately: true)
        try? await Task.sleep(for: .milliseconds(600))
        if self == .stripallpages {
          app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
        } else {
          app.sidebar.stripDropDown = ws?.folders.first?.id
        }
        try? await Task.sleep(for: .milliseconds(700))
      case .sidebarall, .sidebaralldark, .sidebarhover, .sidebarhoverdark:
        // Every part of the sidebar at once: favorites, the title, pages with subpages, a
        // pinned page, a folder with a loose page and a divider, the Side section and the footer; `…hover` with a row
        // hovered (✓ and ⋯) and two pages selected.
        if self == .sidebaralldark || self == .sidebarhoverdark {
          app.preferences.colorScheme = .dark
          app.updatePalette()
        }
        DemoContent.seedFavorites(app: app, count: 6)
        if let ws { DemoContent.seedFolder(app: app, in: ws) }
        if self == .sidebarhover || self == .sidebarhoverdark, let ws {
          let roots = ws.primaryTabs.filter { $0.parent == nil }
          if roots.count > 2 { roots[1].liveState.sidebarHover = .row }
          if let cal = ws.primaryTabs.first(where: { $0.title == "Google Calendar" }),
             let yt = ws.primaryTabs.first(where: { $0.title == "Lo-fi beats to code to" }) {
            app.actions.toggleSelection(cal)
            app.actions.toggleSelection(yt)
          }
        }
        app.refreshDisplayedTabs(immediately: true)
        try? await Task.sleep(for: .milliseconds(900))
      case .toolbarrow, .toolbarrowdark, .toolbarrowplain, .toolbarrowext, .toolbarrowextdark, .toolbarrownarrow:
        // The top of the sidebar: the top bar's left segment, the
        // favorites, the title row, the actions row under it (Tidy's broom, Clear) and the first pages. `toolbarrow(dark)`
        // with the demo's Side pages (a split screen: the Main label under the title); `plain` without them (no label);
        // `ext(dark)` plain with the enabled extensions pinned on the row; `narrow` that at the narrowest sidebar.
        // The Mac's own appearance either way, so the light states stay light on a Mac set to dark.
        let dark = self == .toolbarrowdark || self == .toolbarrowextdark
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if dark {
          app.preferences.colorScheme = .dark
        }
        app.updatePalette()
        DemoContent.seedFavorites(app: app, count: 6)
        if self != .toolbarrow && self != .toolbarrowdark, let ws {
          UIScenarios.sideTabsMoved = ws.secondaryTabs
          for tab in UIScenarios.sideTabsMoved { tab.displayInSideView = false }
        }
        if self == .toolbarrowext || self == .toolbarrowextdark || self == .toolbarrownarrow, let ws, let model = app.extensions?.model {
          for info in model.installed where info.isEnabled && !model.isPinned(info.id, in: ws.id) {
            model.setPinned(info.id, in: ws.id, pinned: true)
            UIScenarios.pinnedByScenario.append(info.id)
          }
        }
        if self == .toolbarrownarrow {
          UIScenarios.sidebarWidthBefore = app.layout.leftPanelWidth
          app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth
        }
        app.refreshDisplayedTabs(immediately: true)
        try? await Task.sleep(for: .milliseconds(900))
      case .folderpeek, .folderpeekdark, .folderpeekdivider:
        // The folder peek: "Reading" (closed) peeked, or the closed "Later" divider in "Design"; the popover
        // is `<name>-popover0.png`.
        app.preferences.colorScheme = self == .folderpeekdark ? .dark : .light
        app.updatePalette()
        if let ws { DemoContent.seedFolderScene(app: app, in: ws) }
        app.refreshDisplayedTabs(immediately: true)
        try? await Task.sleep(for: .milliseconds(600))
        let design = DemoContent.sceneFolders.first
        let target = self == .folderpeekdivider ? design?.dividers.last?.id : DemoContent.sceneFolders.dropFirst().first?.id
        app.sidebar.peekItemID = target
        try? await Task.sleep(for: .milliseconds(900))
      case .folders, .foldersdark, .foldershover, .foldershoverdark, .dividerhover, .dividerhoverdark:
        // Every folder and divider state at once: an open folder with a loose page, an open
        // divider and a closed one; a closed folder with its shown page under it; an empty folder; `…hover` with the
        // open folder's row hovered (⋯ and ✓).
        app.preferences.colorScheme = [.foldersdark, .foldershoverdark, .dividerhoverdark].contains(self) ? .dark : .light
        app.updatePalette()
        if let ws { DemoContent.seedFolderScene(app: app, in: ws) }
        app.refreshDisplayedTabs(immediately: true)
        try? await Task.sleep(for: .milliseconds(900))
        // After the list's own hover pass (a refresh works it out again from the pointer).
        if self == .foldershover || self == .foldershoverdark { app.sidebar.hoveredFolderItemID = DemoContent.sceneFolders.first?.id }
        // `dividerhover…`: the open "Planning" divider's row.
        if self == .dividerhover || self == .dividerhoverdark { app.sidebar.hoveredFolderItemID = DemoContent.sceneFolders.first?.dividers.first?.id }
      case .extghost:
        // The "New extension!" ghost on the workspace title row: an installed extension, not pinned here, marked as just
        // installed (what a fresh install leaves), the same in both builds.
        if let ws, let model = app.extensions?.model,
           let info = model.installed.first(where: { $0.isEnabled && !model.isPinned($0.id, in: ws.id) && !model.isDefault($0.id) }) {
          model.newlyInstalledID = info.id
        }
        try? await Task.sleep(for: .milliseconds(800))
      case .extghostback, .extghostfloat, .extghostinstall, .extghostswitch:
        // The ghost against the sidebar: `extghostback` marks the extension, hides the sidebar and brings it back (the
        // ghost shows again); `extghostfloat` marks it with the sidebar hidden and floating, not shown (no ghost);
        // `extghostinstall` hides the sidebar, marks it while hidden, then brings the sidebar back (the ghost shows);
        // `extghostswitch` marks it, then goes to another workspace, whose title row is made after the ghost (as at
        // launch): the ghost shows there. The same in both builds.
        guard let model = app.extensions?.model else { break }
        var target = ws
        if self == .extghostswitch {
          UIScenarios.extGhostHome = ws
          target = app.library.visibleWorkspacesInThisWindow.first { !$0.isSpecial && $0.id != ws?.id }
        }
        guard let target,
              let info = model.installed.first(where: { $0.isEnabled && !model.isPinned($0.id, in: target.id) && !model.isDefault($0.id) })
        else { break }
        switch self {
        case .extghostback:
          model.newlyInstalledID = info.id
          try? await Task.sleep(for: .milliseconds(600))
          withAppAnimation(.fastSnap) { app.layout.showLeftPanel = false }
          try? await Task.sleep(for: .milliseconds(600))
          withAppAnimation(.fastSnap) { app.layout.showLeftPanel = true }
        case .extghostfloat:
          app.layout.showLeftPanel = false
          try? await Task.sleep(for: .milliseconds(400))
          model.newlyInstalledID = info.id
        case .extghostinstall:
          app.layout.showLeftPanel = false
          try? await Task.sleep(for: .milliseconds(400))
          model.newlyInstalledID = info.id
          try? await Task.sleep(for: .milliseconds(600))
          withAppAnimation(.fastSnap) { app.layout.showLeftPanel = true }
        default:
          model.newlyInstalledID = info.id
          try? await Task.sleep(for: .milliseconds(600))
          app.actions.goToWorkspace(target)
        }
        try? await Task.sleep(for: .milliseconds(1000))
      case .wsextensions:
        // The workspace title row with the favorites above it and the mock engine's enabled extensions pinned at its end.
        DemoContent.seedFavorites(app: app, count: 6)
        if let ws, let model = app.extensions?.model {
          for info in model.installed where info.isEnabled && !model.isPinned(info.id, in: ws.id) {
            model.setPinned(info.id, in: ws.id, pinned: true)
            UIScenarios.pinnedByScenario.append(info.id)
          }
        }
      case .favorites:
        DemoContent.seedFavorites(app: app, count: 6)
      case .appletopen:
        DemoContent.seedFavorites(app: app, count: 6)
        if let slack = app.library.favorites(for: app.currentWorkspace).first(where: { $0.url?.host() == "app.slack.com" }) {
          app.actions.goToFavorite(slack)
        }
      case .appletsone, .appletstwo, .appletsthree:
        // One favorite over two columns and the "+" at the row's end; two and the "+" fill the row; three fill it alone.
        DemoContent.seedFavorites(app: app, count: [.appletsone: 1, .appletstwo: 2][self] ?? 3)
      case .appletsfour:
        DemoContent.seedFavorites(app: app, count: 4)
      case .appletsfive:
        DemoContent.seedFavorites(app: app, count: 5)
      case .appletsfournarrow:
        // The narrowest sidebar: four tiles don't fit in a row there, so three and one.
        UIScenarios.sidebarWidthBefore = app.layout.leftPanelWidth
        app.layout.leftPanelWidth = LayoutState.minLeftPanelWidth
        DemoContent.seedFavorites(app: app, count: 4)
      case .sidebarresizing:
        // The sidebar dragged narrower than its narrowest (letting go would hide it), as in the report: the favorite
        // columns that no longer fit hide and the rest grow to fill the row; the top bar's clean-up and Lazy Search
        // hide, the stoplights and the toggle push the page's row along (`sidebarresizing-w<width>.png` on the way down).
        DemoContent.seedFavorites(app: app, count: 6)
        for width: CGFloat in [180, 175, 160, 152, 125, 100, 60, 20] {
          app.sidebar.liveResizeWidth = width
          try? await Task.sleep(for: .milliseconds(400))
          WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent("sidebarresizing-w\(Int(width)).png"))
        }
        app.sidebar.liveResizeWidth = 152
      case .appletcolumnframes:
        // A resize drag crossing the narrowest sidebar and back, captured on every frame it can: the last column goes and
        // comes back at once, and the others grow and shrink with it (`appletcolumnframes-<hide|show>-f<NN>.png`).
        DemoContent.seedFavorites(app: app, count: 6)
        app.sidebar.liveResizeWidth = Metrics.sidebarMinWidth + 1
        try? await Task.sleep(for: .milliseconds(500))
        for (phase, width) in [("hide", Metrics.sidebarMinWidth - 1), ("show", Metrics.sidebarMinWidth + 1)] {
          app.sidebar.liveResizeWidth = width
          for i in 0..<12 {
            WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent(String(format: "appletcolumnframes-\(phase)-f%02d.png", i)))
            try? await Task.sleep(for: .milliseconds(8))
          }
          try? await Task.sleep(for: .milliseconds(400))
        }
      case .appletsemptyresizing:
        // The same with no favorite: nothing above the title.
        DemoContent.clearFavorites(app: app)
        app.sidebar.liveResizeWidth = 152
      case .appletnumbers:
        // ⌥ held: the favorites' ⌥ numbers (the places ⌥ + their number would open now), Slack open.
        DemoContent.seedFavorites(app: app, count: 6)
        if let slack = app.library.favorites(for: app.currentWorkspace).first(where: { $0.url?.host() == "app.slack.com" }) {
          app.actions.goToFavorite(slack)
        }
        if let env = app.commandSystem?.env { env.keyboard.favoriteBadgePlaces = env.favoriteShortcutPlaces() }
      case .appletreorder:
        // The first favorite dragged over the third's place (not released): the tiles in the order it would make.
        DemoContent.seedFavorites(app: app, count: 6)
        try? await Task.sleep(for: .milliseconds(300))
        let tiles = app.library.favorites(for: app.currentWorkspace)
        guard tiles.count > 2, let section = app.sidebar.dropFrames.favorites, let content = window.contentView else { return }
        let frame = FavoriteGrid.frames(places: tiles.count, width: section.width)[2].offsetBy(dx: section.minX, dy: section.minY)
        app.dragController.beginFavoriteDrag(tiles[0])
        let point = NSPoint(x: frame.midX, y: content.bounds.height - frame.midY)
        if let e = NSEvent.mouseEvent(with: .leftMouseDragged, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
          app.dragController.handleDragged(e)
        }
      case .wsoverviewend:
        // The Workspaces sheet opened on the last of the demo's four workspaces (light): the strip a little wider than
        // the sheet, centered on that card and so scrolled to its end, the first card cut at the sheet's left edge.
        app.preferences.colorScheme = .light
        app.updatePalette()
        if let last = app.library.workspaces.last(where: { !$0.isPrivate }) { app.actions.goToWorkspace(last) }
        try? await Task.sleep(for: .milliseconds(300))
        app.commandSystem?.env.modals.present(.workspaceOverview)
        try? await Task.sleep(for: .milliseconds(1000))
      case .wsoverview, .wsoverviewdark, .wsoverviewsearch, .wsoverviewdrag:
        // The Workspaces sheet over the demo's workspaces (folders and dividers in the first), an incognito one among
        // them (its pages kept back); `…search` with a search typed, `…drag` with a page held over another card.
        app.preferences.colorScheme = self == .wsoverviewdark ? .dark : .light
        app.updatePalette()
        if let ws { DemoContent.seedFolderScene(app: app, in: ws) }
        let incognito = app.actions.createPrivateWorkspace(goTo: false)
        _ = app.actions.createTab(in: incognito, url: URL(string: "https://example.com/private")!)
        app.actions.moveWorkspace(incognito, to: 2)   // in the picture, not past the sheet's edge
        UIScenarios.overviewIncognito = incognito
        app.commandSystem?.env.modals.present(.workspaceOverview)
        try? await Task.sleep(for: .milliseconds(700))
        if self == .wsoverviewsearch { await UIScenarios.typeIntoFocusedField("git", window: window) }
        if self == .wsoverviewdrag, let state = WorkspaceOverviewState.shown, let page = ws?.primaryTabs.first,
           let target = app.library.workspaces.first(where: { $0 !== ws && !$0.isPrivate }), let frame = state.cardFrames[target.id] {
          state.beginDrag(page, at: CGPoint(x: frame.midX, y: frame.midY))
        }
        try? await Task.sleep(for: .milliseconds(600))
      case .wsoverviewlong, .wsoverviewlongkeys:
        // The Workspaces sheet with long lists and more cards than fit (light): `…long` as it opens (the lists fade at
        // their bottoms, the strip at its right); `…longkeys` after → walked five cards on from this one, past the
        // sheet's right edge (the strip scrolled, fading at both sides, the raised card clear of the fade).
        app.preferences.colorScheme = .light
        app.updatePalette()
        guard let ws else { return }
        DemoContent.seedLongList(app: app, in: ws, sidePages: 0)
        for (index, (title, icon)) in [("Books", "📖"), ("Travel", "✈️"), ("Music", "🎧"), ("Errands", "🛒")].enumerated() {
          let extra = app.actions.createWorkspace(title: title, icon: icon, goTo: false)
          for i in 0..<(index.isMultiple(of: 2) ? 28 : 6) {
            let tab = BrowserTab(url: URL(string: "https://example\(i % 23).com/\(title.lowercased())\(i)")!, title: "\(title) page \(i + 1)")
            extra.addToTabs(tab)
          }
          UIScenarios.overviewExtra.append(extra)
        }
        app.refreshDisplayedTabs(immediately: true)
        app.commandSystem?.env.modals.present(.workspaceOverview)
        try? await Task.sleep(for: .milliseconds(700))
        if self == .wsoverviewlongkeys, let state = WorkspaceOverviewState.shown {
          for _ in 0..<6 { _ = state.moveCard(right: true); try? await Task.sleep(for: .milliseconds(300)) }
        }
        try? await Task.sleep(for: .milliseconds(600))
      case .appletpicker, .appletpickertyped:
        DemoContent.seedFavorites(app: app, count: 4)
        app.commandSystem?.env.modals.present(.favoritePicker)
        try? await Task.sleep(for: .milliseconds(500))
        if self == .appletpickertyped { await UIScenarios.typeIntoFocusedField("lin", window: window) }
        try? await Task.sleep(for: .milliseconds(800))
        await UIScenarios.waitForPickerIcons(window: window)
      case .appletdrop, .appletdropthree, .appletdropone, .appletdropempty:
        // A page dragged over the favorites (not released): the outline around the whole set lights up as the drop target
        // (with one, the "+"'s place kept empty inside it); with none, the drop area that comes in with the drag.
        let counts: [Scenario: Int] = [.appletdropthree: 3, .appletdropone: 1, .appletdropempty: 0]
        if counts[self] == 0 { DemoContent.clearFavorites(app: app) } else { DemoContent.seedFavorites(app: app, count: counts[self] ?? 4) }
        try? await Task.sleep(for: .milliseconds(300))
        guard let ws, ws.primaryTabs.count > 2, let content = window.contentView else { return }
        app.dragController.beginTabDrag(ws.primaryTabs[2])
        // With none, the set (and its drop frame) comes in once the drag has begun.
        try? await Task.sleep(for: .milliseconds(400))
        guard let frame = app.sidebar.dropFrames.favorites else { return }
        let point = NSPoint(x: frame.midX, y: content.bounds.height - frame.midY)
        if let e = NSEvent.mouseEvent(with: .leftMouseDragged, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
          app.dragController.handleDragged(e)
        }
      case .appletsdark:
        DemoContent.seedFavorites(app: app, count: 6)
        if let slack = app.library.favorites(for: app.currentWorkspace).first(where: { $0.url?.host() == "app.slack.com" }) {
          app.actions.goToFavorite(slack)
        }
        app.preferences.colorScheme = .dark
        app.updatePalette()
      case .appletsownprofile:
        // A workspace with its own profile: its own (empty) set, not the shared six.
        DemoContent.seedFavorites(app: app, count: 6)
        let separate = app.actions.createWorkspace(title: "Separate", icon: "🔐", ownProfile: true, goTo: true)
        _ = app.actions.createTab(in: separate, url: URL(string: "https://github.com/dewbrowser")!, switchToTab: true, title: "dewbrowser · GitHub")
      case .appletsprivate, .appletsprivateopen, .appletsprivateempty:
        // An incognito workspace shows the shared set, only to open: two tiles and no "+" in its
        // place; `appletsprivateopen` with the first open (no incognito tag: it's the shared favorite); `appletsprivateempty`
        // with no favorite: nothing above the title.
        DemoContent.seedFavorites(app: app, count: self == .appletsprivateempty ? 0 : 2)
        let ws = app.actions.createPrivateWorkspace()
        if let t = app.actions.createTab(in: ws, url: URL(string: "https://news.ycombinator.com/")!, switchToTab: true) {
          app.runtime.ensureBrowser(for: t)
        }
        if self == .appletsprivateopen, let first = app.library.favorites(for: ws).first { app.actions.goToFavorite(first) }
        try? await Task.sleep(for: .milliseconds(600))
      case .longlistupdate, .longlistupdatedark:
        // The densest bottom of the sidebar: favorites, a list too long for the window (its New Page row pinned on the
        // bottom edge), three side pages, and the update card waiting above the footer.
        guard let ws else { break }
        if self == .longlistupdatedark {
          app.preferences.colorScheme = .dark
          app.updatePalette()
        }
        DemoContent.seedFavorites(app: app, count: 6)
        DemoContent.seedLongList(app: app, in: ws, sidePages: 3)
        app.readyUpdateVersion = "0.0.4"
        app.refreshDisplayedTabs(immediately: true)
        try? await Task.sleep(for: .milliseconds(700))
      case .longlist, .longlistend, .longlistside, .longlistsideone, .longlistfresh, .longlistfade, .longlistdrag, .longlistdragempty:
        // The New Page row pinned to the bottom of a list too long for the window; with side pages
        // the Side section on the list's bottom edge, as tall as its pages (`longlistsideone`) or stopped at 70 % of the
        // window's height (`longlistside`), and there too while a page is dragged.
        guard let ws else { break }
        DemoContent.seedLongList(app: app, in: ws, sidePages: self == .longlistside ? 10 : self == .longlistsideone ? 1 : 0)
        switch self {
        case .longlistend: if let last = ws.primaryTabs.last { app.actions.goToTab(last) }
        case .longlistfresh: if let fresh = app.actions.newPage(openCommandBar: false) { DemoContent.longListTabs.append(fresh) }
        case .longlistfade: if let page = ws.primaryTabs.first(where: { $0.title == "Long list page 16" }) { app.actions.goToTab(page) }
        case .longlistdragempty:
          // The demo's side pages go to Main (back in `reset`): an empty Side section, its drop area on the bottom edge
          // with the split screen's icon. Only their flag, so the split screen stays as it is (the
          // action opens or closes it).
          DemoContent.movedSidePages = ws.secondaryTabs
          for tab in DemoContent.movedSidePages { tab.displayInSideView = false }
        default: break
        }
        app.refreshDisplayedTabs(immediately: true)
        try? await Task.sleep(for: .milliseconds(400))
        guard let list = app.dragController.tabList, let table = list.table, let container = list.container else { break }
        if self == .longlistdrag || self == .longlistdragempty {
          // Held over the 4th page: its slot in Main, and the Side section on the bottom edge.
          UIScenarios.holdDrag(app: app, window: window, in: ws)
        } else if self == .longlistfade, let active = ws.activeTab.flatMap({ list.rowIndex(ofTab: $0.id) }), let pin = container.sticky {
          // The selected page straddles the pinned row's top edge: its pill fades out over the last 24 pt above it.
          table.scroll(NSPoint(x: 0, y: table.rect(ofRow: active).midY - pin.top))
        } else if self == .longlistfresh {
          // The fresh New Page (the last page) hides the row's button: scrolled to the top, nothing is pinned and the
          // pages use the list's full height.
          table.scroll(.zero)
        }
        try? await Task.sleep(for: .milliseconds(300))
        DemoContent.logLongList(app: app, scenario: rawValue)
      }
    }

    @MainActor
    func reset(app: AppState) async {
      switch self {
      case .screensharing, .screensharingdark, .screensharingstop, .screensharingstopdark:
        ScreenSharePicker.scenarioStopHover = nil
        for page in app.currentWorkspace?.primaryTabs ?? [] {
          (app.runtime.browser(for: page) as? MockBrowserHandle)?.simulateScreenShare(nil)
          page.liveState.sidebarHover = .none
        }
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .quitdownloads:
        if app.commandSystem?.env.modals.modal == .quitting { app.commandSystem?.env.modals.dismiss() }
        for entry in app.downloads.activeEntries { entry.item?.cancel() }
      case .extasksformore, .extasksremoval:
        app.extensions?.answerExtensionPrompt(allow: false)
        app.cards.dismissAllInWindow()
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .extsyncadded, .extsyncaddedone, .extuninstalled, .extuninstalledsynced:
        app.toasts.clearAll()
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .extneedsyoutoast, .extneedsyou, .extneedsyouprompt:
        app.cards.dismissAllInWindow()
        try? await (app.engine.underlying as? MockBrowserEngine)?.mockExtensions.acceptNewPermissions(ExtensionDefaults.recommendedAdBlockerID)
        if let ws = app.currentWorkspace, let model = app.extensions?.model {
          for id in UIScenarios.pinnedByScenario { model.setPinned(id, in: ws.id, pinned: false) }
        }
        UIScenarios.pinnedByScenario = []
        app.rightPanel.showing = false
        app.rightPanel.sideViewType = .home
        app.toasts.clearAll()
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .sidetipbar, .sidetipbardark, .sidetipbarnarrow, .sidetipnewpage, .sidetipnewpagedark, .sidetipnewpagewide, .sidetipside, .sidetipprivate,
           .hintcard, .hintcarddark, .hintrow, .hintrowdark, .hintlong, .hintnarrow, .hintmastered, .hintclick, .hintchecks, .hintrealclick, .hintentrance, .tourdraw,
           .tourstep1, .tourstep1dark, .tourstep2, .tourstep2dark, .tourstep3, .tourstep3dark, .tourstep4, .tourstep5, .tourstep5dark, .toursidebar, .toursidebar2, .toursidebar3, .toursidebar4, .tourrow, .tourhop, .tourhopback,
           .tourfinale, .tourfinaledark:
        await HintScenarios.reset(rawValue, app: app, window: app.window)
      case .folderguide, .folderguidefirst, .folderguidesecond, .folderguidelow, .sigmaosfolder:
        ImportFolderPanel.cancel()
        if self == .sigmaosfolder { try? FileManager.default.removeItem(at: UIScenarios.sigmaOSStandInHome) }
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .guideopening, .guideopeningdark:
        PermissionGuide.shared.onOpening?(false)
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .promptcam, .promptcamdark, .promptcammic, .promptcammicdark, .promptscreen, .promptscreendark,
           .promptnotescreen, .promptnotecammic, .promptnotemiconly, .promptnotescreendark, .promptnotecammicdark, .promptnotemiconlydark,
           .promptcamoldengine, .promptlocation, .promptnotifications, .promptclipboard,
           .screenpicker, .screenpickerdark, .screenpickerwindow, .screenpickerwindowdark, .screenpickerthispage,
           .screenpickerthispagedark, .screenpickerscreen, .screenpickerscreendark:
        app.cards.dismissAllInWindow()
        SystemPermission.statusOverride = [:]
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .guidedrop, .guidelow, .guidescreen, .guideswitch, .guidemic, .guidefolders, .guidefoldersindew, .guidefoldersclosed, .guidegranted,
           .guidelater, .guideindew, .guiderelaunch, .guideclosed, .guidedark:
        PermissionGuide.shared.cancel()
        if self == .guidedark { PermissionGuide.appearanceOverride = nil }
      case .htmlfullscreen:
        // Esc through the real key path (posted event → monitors → page → engine key delegate), in the fullscreen window.
        guard let window = app.mainWindow else { break }
        UIScenarios.postKey("\u{1b}", window: app.htmlFullscreenWindows.first?.window ?? window)
        try? await Task.sleep(for: .seconds(1.5))
        let v = app.displayedPrimaryTab.flatMap { app.runtime.browser(for: $0)?.view }
        let log = "afterEsc fullscreenTab=\(!app.htmlFullscreenTabs.isEmpty) windowFS=\(window.styleMask.contains(.fullScreen)) view=\(v.map { $0.convert($0.bounds, to: nil) } ?? .zero)\n"
        if let h = FileHandle(forWritingAtPath: "/tmp/dew-ui-htmlfs.txt") { h.seekToEndOfFile(); h.write(log.data(using: .utf8)!); h.closeFile() }
      case .onboarding, .setup, .setupapps, .setupardia, .setupdia, .setupsigmaos, .setupprofiles, .setupblocker, .setupchromeauthorize, .importchromeauthorize, .importchromewaiting, .migrationmodal,
           .setupmorebrowsers, .importmorebrowsers:
        app.onboarding = nil
        app.commandSystem?.importer?.dismiss()
        SetupSnapshots.undo()
        NSApp.appearance = nil
      case .whatsnew, .whatsnewearlier, .whatsnewlong, .whatsnewlongend, .whatsnewcode, .whatsnewcodedark:
        app.modals.remove(id: "whatsNew")
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .updateready, .updatereadyanim:
        app.readyUpdateVersion = nil
        NSApp.appearance = nil
      case .updatereadydark, .updatereadylight:
        app.readyUpdateVersion = nil
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .updatereadymagicdark:
        app.readyUpdateVersion = nil
        NSApp.appearance = nil
      case .updaterestarting, .updatedownloading, .updatedownloadingdark, .updatecouldntdownload, .updatecouldntdownloaddark,
           .updatechecking, .updatecheckingdark, .updateuptodate, .updateuptodatedark, .updatecouldntcheck, .updatecouldntcheckdark:
        app.readyUpdateVersion = nil
        app.updateCardState = .ready
        NSApp.appearance = nil
      case .updatereadywide, .updatereadynarrow:
        app.readyUpdateVersion = nil
        NSApp.appearance = nil
        if let width = UIScenarios.sidebarWidthBefore { app.layout.leftPanelWidth = width }
        UIScenarios.sidebarWidthBefore = nil
      case .emptyworkspace:
        if let ws = app.currentWorkspace, ws.title == "Empty" { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
      case .privatews, .privatesearch, .privatewsdark, .privatethemed, .privatesplit, .privatenewpage, .privatenewpagetyped, .privatenewpagereused, .privateleft, .privatefloating,
           .privateshortcut, .privatequiet:
        app.commandSystem?.env.modals.dismiss()
        if self == .privatesplit {
          app.rightPanel.showing = false
          app.rightPanel.sideViewType = .home
        }
        if self == .privatefloating {
          app.layout.showLeftPanel = false
          app.layout.toggleLeftPanel(focusMode: false)
        }
        for ws in app.library.workspaces where ws.isPrivate { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
        if self == .privatewsdark { NSApp.appearance = nil }
      case .privatecommand, .syncprefs, .autosyncprefs, .prefslinks, .prefsdewagent, .prefsaccount, .prefsshortcuts, .prefswebsites, .prefswebdata,
           .prefsprofiles, .prefspasswords, .prefsadvanced, .prefsadvancedend:
        app.commandSystem?.env.modals.dismiss()
      case .askdew, .askdewtyped, .askdewsent:
        app.rightPanel.showing = false
        app.rightPanel.sideViewType = .home
        app.extras.get { AskDewTranscript() }.messages = []
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .prefslook, .prefslookdark:
        app.commandSystem?.env.modals.dismiss()
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .wsthemeplain, .wsthemeplaindark, .wsthemewindow, .wsthemewindowdark, .wsthemerow, .wsthemerowdark, .wsthemerowplain,
           .wsthemepicker, .wsthemepickerdark, .wsthemefirst, .wsthemesearch, .wsthemeprefs, .wsthemelight, .wsthemepersonal,
           .wsthemepersonalall, .wsthemenew, .wsthemenewpicked, .wsthemerowsage, .wsthemerowsagedark, .wsthemepersonalnone,
           .wsthemepickerswatch, .wsthemepickerswatchdark, .wsthemenewreturn:
        app.commandSystem?.env.modals.dismiss()
        app.showsThemePicker = false
        for ws in app.library.workspaces { ws.liveState.editingAttribute = nil }
        if [.wsthemenew, .wsthemenewpicked, .wsthemenewreturn].contains(self), let made = app.currentWorkspace, made.title?.isEmpty != false {
          app.actions.deleteWorkspace(made, undoable: false, userInitiated: false)
        }
        if let id = app.currentWorkspace?.id { app.setWorkspaceTheme(nil, for: id) }
        app.preferences.colorScheme = .magic
        NSApp.appearance = nil
        app.updatePalette()
      case .wsthemecolors, .wsthemecolorsdark:
        if let id = app.currentWorkspace?.id { app.setWorkspaceTheme(nil, for: id) }
        app.preferences.colorScheme = .magic
        NSApp.appearance = nil
        app.updatePalette()
      case .prefscustomengine, .prefstranslatetyped:
        app.commandSystem?.env.modals.dismiss()
        app.commandSystem?.env.settings.settings.preferredSearchEngine = .google
        app.preferences.preferredLanguage = TranslationLanguage.defaultPreferred()
      case .prefssitesearch, .prefssitesearchdark:
        app.commandSystem?.env.modals.dismiss()
        app.commandSystem?.env.settings.settings.siteSearchShortcuts = [:]
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .themepicker, .themepickerdark, .themegradient, .themegradientdark, .themenewpage, .themeprefs,
           .themesolid, .themesoliddark, .themefloating, .themefloatingdark, .themepickerprivate, .themepickerprivatemacdark:
        app.commandSystem?.env.modals.dismiss()
        app.showsThemePicker = false
        if [.themepickerprivate, .themepickerprivatemacdark].contains(self) {
          for ws in app.library.workspaces where ws.isPrivate { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
          if self == .themepickerprivatemacdark { NSApp.appearance = nil }
        }
        if [.themesolid, .themesoliddark].contains(self) { app.forcesSolidFrame = false }
        if [.themefloating, .themefloatingdark].contains(self) {
          app.layout.showLeftPanel = false
          app.layout.toggleLeftPanel(focusMode: false)
        }
        app.preferences.customTheme = .default
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .privatehistory:
        app.commandSystem?.env.modals.dismiss()
        app.commandSystem?.env.syntheticHistory = []
        for ws in app.library.workspaces where ws.isPrivate { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
      case .privatebadgesdark, .privatebadgesin:
        for ws in app.library.workspaces where ws.isPrivate { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
        if let home = app.library.workspaces.first { app.actions.goToWorkspace(home) }
        if self == .privatebadgesdark { NSApp.appearance = nil }
      case .darkmac:
        NSApp.appearance = nil
      case .wsrowrest, .wsrowrestdark, .wsrowbubble, .wsrow, .wsrowdark, .wsrowcmd, .wsrowcmddark, .wsrowhidden, .wsrownarrow,
           .wsrowtwo, .wsrowmany, .wsrowclip, .wsrowclipdark, .swipechain:
        app.sidebar.showWorkspaceNumbers = false
        app.workspaceRow.commandHoldEnded()
        // Back to the column only for Classic sidebar (its switch shown); without it the row is everyone's sidebar.
        if app.preferences.classicSidebarShown { app.preferences.enableWorkspaceRow = false }
        app.workspaceRowSettingChanged()
        app.layout.showLeftPanel = true
        if let width = UIScenarios.sidebarWidthBefore {
          app.layout.leftPanelWidth = width
          UIScenarios.sidebarWidthBefore = nil
        }
        for ws in app.library.workspaces where ws.title?.hasPrefix("Space ") == true {
          app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false)
        }
        for ws in app.library.workspaces { ws.showBadge = false }
        if let ws = app.currentWorkspace { DemoContent.clearFolder(app: app, in: ws) }
        DemoContent.clearFavorites(app: app)
        app.toasts.clearAll()
        app.preferences.colorScheme = .magic
        NSApp.appearance = nil
        app.updatePalette()
      case .fullscreenmenubar:
        app.layout.shiftTopBar = false
        app.layout.showTopBar = false
        app.layout.autoHideTopBar = false
        NSApp.mainWindow?.toggleFullScreen(nil)
        try? await Task.sleep(for: .seconds(1.5))
      case .stripfolder, .stripallpages:
        app.sidebar.stripDropDown = nil
        if let ws = app.currentWorkspace { DemoContent.clearFolder(app: app, in: ws) }
        DemoContent.clearFavorites(app: app)
      case .sidebarall, .sidebaralldark, .sidebarhover, .sidebarhoverdark:
        if let ws = app.currentWorkspace {
          for tab in ws.tabs { tab.liveState.sidebarHover = .none }
          ws.liveState.selection = []
          DemoContent.clearFolder(app: app, in: ws)
        }
        DemoContent.clearFavorites(app: app)
        app.toasts.clearAll()
        if self == .sidebaralldark || self == .sidebarhoverdark {
          app.preferences.colorScheme = .magic
          app.updatePalette()
        }
      case .toolbarrow, .toolbarrowdark, .toolbarrowplain, .toolbarrowext, .toolbarrowextdark, .toolbarrownarrow:
        DemoContent.clearFavorites(app: app)
        for tab in UIScenarios.sideTabsMoved { tab.displayInSideView = true }
        UIScenarios.sideTabsMoved = []
        if let ws = app.currentWorkspace, let model = app.extensions?.model {
          for id in UIScenarios.pinnedByScenario { model.setPinned(id, in: ws.id, pinned: false) }
        }
        UIScenarios.pinnedByScenario = []
        if let width = UIScenarios.sidebarWidthBefore { app.layout.leftPanelWidth = width }
        UIScenarios.sidebarWidthBefore = nil
        app.refreshDisplayedTabs(immediately: true)
        NSApp.appearance = nil
        if self == .toolbarrowdark || self == .toolbarrowextdark {
          app.preferences.colorScheme = .magic
        }
        app.updatePalette()
      case .folders, .foldersdark, .foldershover, .foldershoverdark, .dividerhover, .dividerhoverdark, .folderpeek, .folderpeekdark, .folderpeekdivider:
        app.sidebar.hoveredFolderItemID = nil
        app.sidebar.peekItemID = nil
        if let ws = app.currentWorkspace { DemoContent.clearFolderScene(app: app, in: ws) }
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .sidehome, .sidehomedark:
        app.rightPanel.showing = false
        if self == .sidehomedark {
          app.preferences.colorScheme = .magic
          app.updatePalette()
        }
      case .downloadsstates, .downloadsstatesdark, .downloadshover, .downloadshoverdark, .downloadsempty, .downloadsemptydark:
        await UIScenarios.clearDownloads(app)
        app.rightPanel.showing = false
        app.rightPanel.sideViewType = .home
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .flaggeddownload, .flaggeddownloaddark:
        for entry in app.downloads.activeEntries where entry.danger != .none { entry.item?.cancel() }
        app.rightPanel.showing = false
        app.rightPanel.sideViewType = .home
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .split, .downloads, .cheatsheet, .cheatsheetscrolled:
        app.rightPanel.showing = false
        app.rightPanel.sideViewType = .home
        // The 30 s download it started: canceled, or it ran on into the next scenes (the toolbar's progress) and ended
        // in one of them ("Download complete!").
        if self == .downloads { for entry in app.downloads.activeEntries { entry.item?.cancel() } }
      case .floating:
        app.layout.toggleLeftPanel(focusMode: false)
      case .floatingopen, .floatingopendark:
        app.layout.showLeftPanel = false
        app.layout.toggleLeftPanel(focusMode: false)
        if self == .floatingopendark {
          app.preferences.colorScheme = .magic
          app.updatePalette()
        }
      case .focusopen:
        app.layout.showLeftPanel = false
        app.toasts.post(app.focus.toggleFocusMode())
      case .peekframes:
        app.layout.toggleLeftPanel(focusMode: false)
        DemoContent.clearFavorites(app: app)
      case .extghost:
        app.extensions?.model.newlyInstalledID = nil
      case .extghostback, .extghostfloat, .extghostinstall, .extghostswitch:
        app.extensions?.model.newlyInstalledID = nil
        app.layout.showLeftPanel = true
        if let home = UIScenarios.extGhostHome { app.actions.goToWorkspace(home) }
        UIScenarios.extGhostHome = nil
      case .nowplaying, .nowplayingdark:
        if let yt = app.currentWorkspace?.primaryTabs.first(where: { $0.title == "Lo-fi beats to code to" }),
           let page = app.runtime.browser(for: yt) as? MockBrowserHandle {
          page.simulateMediaSession(nil)
        }
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .drag:
        app.dragController.finish()
      case .popup, .confirm:
        app.cards.dismissAllInWindow()
      case .popupdark:
        app.cards.dismissAllInWindow()
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .certdate, .certdatedark, .certdateclock, .certdateclockdark:
        ServerClock.shared.setReadingForTesting(serverOffset: nil)
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .commandbar, .commandtyped, .commandpalette, .editurl, .commandlocked, .commandlockedside:
        app.commandSystem?.env.modals.dismiss()
      case .keycapsprefs, .keycapsprefsdark, .keycapscheatsheet, .keycapscheatsheetdark, .keycapscommands, .keycapscommandsdark:
        app.commandSystem?.env.modals.dismiss()
        if self == .keycapscheatsheet || self == .keycapscheatsheetdark {
          app.rightPanel.showing = false
          app.rightPanel.sideViewType = .home
          if let before = UIScenarios.expertModeBefore { app.commandSystem?.env.settings.settings.expertMode = before }
          UIScenarios.expertModeBefore = nil
        }
        if [.keycapsprefsdark, .keycapscheatsheetdark, .keycapscommandsdark].contains(self) {
          app.preferences.colorScheme = .magic
          app.updatePalette()
        }
      case .anywhereclash, .anywhereclashdark, .anywhererefused, .anywhererefuseddark:
        if let env = app.commandSystem?.env {
          env.keyboard.recording = nil
          env.modals.dismiss()
          if let before = UIScenarios.remapsBefore { env.settings.settings.remappedCommands = before }
          env.shortcuts.rebuild()
        }
        UIScenarios.remapsBefore = nil
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .dark:
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .dewmark, .dewmarkdark, .dewmarkoverview, .dewmarkoverviewdark, .dewmarklive, .dewmarkloading, .dewmarksearch, .dewmarksearchdark:
        if let icon = UIScenarios.iconBefore { AppIconController.shared.select(icon) }
        UIScenarios.iconBefore = nil
        app.commandSystem?.env.modals.dismiss()
        for tab in UIScenarios.markPages { tab.workspace?.removeFromTabs(tab) }
        UIScenarios.markPages = []
        if let first = app.currentWorkspace?.primaryTabs.first { app.actions.goToTab(first) }
        app.refreshDisplayedTabs(immediately: true)
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .signin, .signindark:
        app.commandSystem?.env.modals.dismiss()
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .toasts, .toastshover, .toastsdark, .toastkeys, .toastkeysdark, .savefailed, .savefaileddark:
        app.toasts.clearAll()
        app.toasts.isHovered = false
        if self == .toastsdark || self == .toastkeysdark || self == .savefaileddark {
          app.preferences.colorScheme = .magic
          app.updatePalette()
        }
      case .sigmaospwfailmodal, .sigmaostouchid:
        // Clear the summary toasts and dismiss any modal so neither leaks into the next scene's capture.
        app.toasts.clearAll()
        app.toasts.isHovered = false
        app.commandSystem?.env.modals.dismiss()
        app.backend?.sigmaOSPasswordCount = nil
        // The light scenarios restore the default dark palette so a later scene isn't captured light.
        switch self {
        case .sigmaostouchid:
          app.preferences.colorScheme = .magic
          app.updatePalette()
        default: break
        }
      case .find:
        app.focusedTab?.liveState.isFinding = false
      case .miniwindow, .minilinktip:
        for t in app.effects.miniWindowTabs { app.effects.miniWindows.close(tabID: t.id) }
      case .wsicon, .wssettings, .wsrename, .wsiconanim:
        app.currentWorkspace?.liveState.editingAttribute = nil
      case .wssettingsunlisted, .wssettingsnoneon, .extensions, .extensionsdark, .extensionsempty, .extensionsscroll, .extensionswide, .extensionsnopm:
        app.currentWorkspace?.liveState.editingAttribute = nil
        if self != .wssettingsunlisted && self != .wssettingsnoneon {
          // The panel as it was; the extensions, defaults, scopes and pins come back with the settings below.
          if self == .extensionswide || self == .extensionsnopm || self == .extensionsdark {
            app.preferences.colorScheme = .magic
            app.updatePalette()
          }
          if let width = UIScenarios.panelWidthBeforeScenario { app.rightPanel.width = width }  // its saved width (this opens it)
          UIScenarios.panelWidthBeforeScenario = nil
          app.rightPanel.showing = false
          app.rightPanel.sideViewType = .home
        }
        if let mock = (app.engine.underlying as? MockBrowserEngine)?.mockExtensions, let model = app.extensions?.model,
           let before = UIScenarios.extensionsBeforeScenario {
          mock.installed = before.installed
          mock.isInstalledListCurrent = true
          model.reloadInstalled()
          model.replaceSettings(before.settings)
        }
        UIScenarios.extensionsBeforeScenario = nil
      case .rename:
        app.sidebar.renamingTabID = nil
      case .rowiconframes:
        app.sidebar.renamingTabID = nil
        if let id = UIScenarios.rowIconFramesTab, let tab = app.findTab(id) {
          app.actions.removeTab(tab, userInitiated: false, canUndo: false)
        }
        UIScenarios.rowIconFramesTab = nil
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
        app.forcesSolidFrame = false
      case .preferences:
        app.commandSystem?.env.modals.dismiss()
      case .peek:
        app.cards.dismissAllInWindow(closingPopups: true)
        if let t = app.currentWorkspace?.primaryTab { t.pinned = false }
      case .hindsightread, .hindsightaddress:
        app.cards.dismissAllInWindow()
        if let t = app.currentWorkspace?.primaryTab, let url = UIScenarios.visitNameTabURL, t.url != url { app.runtime.navigate(t, to: url) }
        UIScenarios.visitNameTabURL = nil
        await app.services.hindsight?.turnOff()
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .visitnamehere, .visitnameleft, .visitnameback:
        DemoContent.clearShelves(app: app)
        if let t = app.currentWorkspace?.primaryTab, let url = UIScenarios.visitNameTabURL {
          app.runtime.navigate(t, to: url)
          t.overriddenTitle = nil
        }
        UIScenarios.visitNameTabURL = nil
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .wshud:
        app.sidebar.showWorkspaceNumbers = false
        app.layout.showLeftPanel = true
      case .sitesettings, .renamemodal:
        app.commandSystem?.env.modals.dismiss()
      case .importsheet, .importsheetmany, .importsheetshort:
        if let before = UIScenarios.importWindowBefore { before.window.setFrame(before.frame, display: true) }
        UIScenarios.importWindowBefore = nil
        // The importer's own dismiss: it lets go of the flow too, so the next scenario's browsers go into its new one.
        guard let importer = app.commandSystem?.importer else { app.commandSystem?.env.modals.dismiss(); break }
        importer.dismiss()
        if let locator = UIScenarios.importLocatorBefore { importer.locator = locator }
        UIScenarios.importLocatorBefore = nil
        if let home = UIScenarios.importHome { try? FileManager.default.removeItem(at: home) }
        UIScenarios.importHome = nil
      case .importoptions, .importoptionsdark, .importoptionschrome, .importempty, .importfile, .importfilemany, .importfileproblem, .importfilenone:
        guard let importer = app.commandSystem?.importer else { break }
        importer.dismiss()
        if let locator = UIScenarios.importLocatorBefore { importer.locator = locator }
        UIScenarios.importLocatorBefore = nil
        if let home = UIScenarios.importHome { try? FileManager.default.removeItem(at: home) }
        UIScenarios.importHome = nil
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .listmodal:
        app.commandSystem?.env.modals.dismiss()
      case .importpasswords, .importpasswordsdark, .importpasswordschrome, .importpasswordschromedark, .importpasswordssigmaos, .importpasswordssigmaosdark, .importpasswordssigmaoszero:
        app.commandSystem?.env.modals.dismiss()
        ImportPasswordsView.scenarioSource = nil
        app.backend?.sigmaOSPasswordCount = nil
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .shelvesempty, .shelves, .shelvesdark, .shelfpicker, .shelfpickerdark, .shelfopenconfirm, .shelfopenedfolder, .shelvesstarlead, .shelvesstarlist, .shelvesstarchip, .shelvestophit, .shelvesimported, .tagshelves, .shelfpickeralso, .shelveshashlead, .shelvesexportcommand, .shelvesexported, .shelfrename, .shelfrenameedit, .shelfnameedit, .newshelfedit:
        if self == .shelfpickeralso { DemoContent.postOption(false, in: app) }
        ShelvesModalView.scenarioRows = .init()
        app.cards.dismissAllInWindow()
        if self == .shelvesexported { app.toasts.dismiss(id: ShelfExport.toastID) }
        // The picker, Shelves and the open-confirm are command modals, not page questions: closed too, so none leaks into
        // the next scene.
        app.commandSystem?.env.modals.dismiss()
        if self == .shelfopenedfolder, let ws = app.currentWorkspace, let folder = ws.folders.first(where: { $0.name == "Recipes" }) {
          for page in FolderLayout.pages(in: folder) { ws.removeFromTabs(page) }
          ws.removeFolder(folder)
          FolderLayout.normalize(ws)
        }
        DemoContent.clearShelves(app: app)
        if self == .shelvesdark || self == .shelfpickerdark {
          app.preferences.colorScheme = .magic
          app.updatePalette()
        }
      case .extlaunch, .extlaunchdark:
        app.commandSystem?.env.modals.dismiss()
        NSApp.appearance = nil
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .lockedurl:
        app.commandSystem?.env.modals.dismiss()
        if let t = app.currentWorkspace?.primaryTab { t.pinned = false }
      case .favorites, .appletopen, .appletsfour, .appletsempty, .appletsone, .appletstwo, .appletsthree:
        DemoContent.clearFavorites(app: app)
      case .appletnumbers:
        app.commandSystem?.env.keyboard.favoriteBadgePlaces = []
        DemoContent.clearFavorites(app: app)
      case .appletreorder:
        app.dragController.finish()
        DemoContent.clearFavorites(app: app)
      case .wsextensions:
        if let ws = app.currentWorkspace, let model = app.extensions?.model {
          for id in UIScenarios.pinnedByScenario { model.setPinned(id, in: ws.id, pinned: false) }
        }
        UIScenarios.pinnedByScenario = []
        DemoContent.clearFavorites(app: app)
      case .wsoverviewend:
        app.commandSystem?.env.modals.dismiss()
        if let home = app.library.workspaces.first { app.actions.goToWorkspace(home) }
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .wsoverview, .wsoverviewdark, .wsoverviewsearch, .wsoverviewdrag:
        WorkspaceOverviewState.shown?.cancelDrag()
        app.commandSystem?.env.modals.dismiss()
        if let incognito = UIScenarios.overviewIncognito { app.actions.deleteWorkspace(incognito, undoable: false, userInitiated: false) }
        UIScenarios.overviewIncognito = nil
        if let ws = app.currentWorkspace { DemoContent.clearFolderScene(app: app, in: ws) }
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .wsoverviewlong, .wsoverviewlongkeys:
        app.commandSystem?.env.modals.dismiss()
        for extra in UIScenarios.overviewExtra { app.actions.deleteWorkspace(extra, undoable: false, userInitiated: false) }
        UIScenarios.overviewExtra = []
        DemoContent.clearLongList(app: app)
        app.preferences.colorScheme = .magic
        app.updatePalette()
      case .appletpicker, .appletpickertyped:
        app.commandSystem?.env.modals.dismiss()
        DemoContent.clearFavorites(app: app)
      case .appletdrop, .appletdropthree, .appletdropone, .appletdropempty:
        app.dragController.finish()
        DemoContent.clearFavorites(app: app)
      case .appletsfive:
        DemoContent.clearFavorites(app: app)
      case .sidebarresizing, .appletsemptyresizing, .appletcolumnframes:
        app.sidebar.liveResizeWidth = nil
        DemoContent.clearFavorites(app: app)
      case .appletsfournarrow:
        if let width = UIScenarios.sidebarWidthBefore { app.layout.leftPanelWidth = width }
        UIScenarios.sidebarWidthBefore = nil
        DemoContent.clearFavorites(app: app)
      case .appletsdark:
        app.preferences.colorScheme = .magic
        app.updatePalette()
        DemoContent.clearFavorites(app: app)
      case .appletsownprofile:
        if let ws = app.currentWorkspace, ws.title == "Separate" { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
        DemoContent.clearFavorites(app: app)
      case .appletsprivate, .appletsprivateopen, .appletsprivateempty:
        for ws in app.library.workspaces where ws.isPrivate { app.actions.deleteWorkspace(ws, undoable: false, userInitiated: false) }
        DemoContent.clearFavorites(app: app)
      case .longlistupdate, .longlistupdatedark:
        app.readyUpdateVersion = nil
        DemoContent.clearLongList(app: app)
        DemoContent.clearFavorites(app: app)
        if self == .longlistupdatedark {
          app.preferences.colorScheme = .magic
          app.updatePalette()
        }
      case .longlist, .longlistend, .longlistside, .longlistsideone, .longlistfresh, .longlistfade, .longlistdrag, .longlistdragempty:
        if self == .longlistdrag || self == .longlistdragempty { app.dragController.finish() }
        for tab in DemoContent.movedSidePages { tab.displayInSideView = true }
        DemoContent.movedSidePages = []
        DemoContent.clearLongList(app: app)
      case .quickempty, .quickemptyrebound, .quickemptyunbound, .quickemptylive, .quickemptynarrowed, .quickemptywidened,
           .shelvesemptyunbound, .bookmarksempty,
           .bookmarksemptyunbound:
        app.commandSystem?.env.modals.dismiss()
        if [.quickempty, .quickemptyrebound, .quickemptyunbound, .quickemptylive, .quickemptynarrowed, .quickemptywidened].contains(self),
           app.preferences.classicSidebarShown {
          app.preferences.enableWorkspaceRow = false
        }
        app.sidebar.liveResizeWidth = nil
        if let width = UIScenarios.sidebarWidthBefore { app.layout.leftPanelWidth = width }
        UIScenarios.sidebarWidthBefore = nil
        for id in [CommandID.goToQuick, .savePage] { app.commandSystem?.env.shortcuts.resetToDefault(id) }
      default:
        break
      }
      app.refreshDisplayedTabs(immediately: true)
    }
  }

  /// Picks up the 2nd main page and holds it over the 4th main row without releasing (the snapshot shows the
  /// projection).
  @MainActor
  static func holdDrag(app: AppState, window: NSWindow, in ws: Workspace) {
    guard ws.primaryTabs.count > 3, let list = app.dragController.tabList else { return }
    app.dragController.beginTabDrag(ws.primaryTabs[1])
    guard let i = list.rows.firstIndex(where: { $0.tab === ws.primaryTabs[3] }), let (table, row) = list.place(ofRow: i) else { return }
    let rect = table.rect(ofRow: row)
    let inWindow = table.convert(NSPoint(x: rect.midX + rect.width * 0.3, y: rect.maxY - 6), to: nil)
    if let e = NSEvent.mouseEvent(with: .leftMouseDragged, location: inWindow, modifierFlags: [], timestamp: 0,
                                  windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
      app.dragController.handleDragged(e)
    }
  }
}

/// Demo data for screenshots / manual testing.
@MainActor
enum DemoContent {
  /// The shelf `shelfopenconfirm` opens: more pages than Open takes without asking.
  static let bigShelfTitle = "Long reads"

  /// Shelves for the screenshots: Unsorted with pages saved today, 12 days and 45 days ago (all three looks), a Recipes
  /// shelf with folders two levels deep, a Swift shelf, and Long reads (64 pages).
  static func seedShelves(app: AppState) {
    let library = app.library
    let now = Date()
    let day: TimeInterval = 86_400
    let unsorted: [(String, String, Double)] = [
      ("https://www.nytimes.com/section/technology", "Technology – The New York Times", 0),
      ("https://news.ycombinator.com/item?id=1", "Show HN: A tiny text editor", 1),
      ("https://www.theverge.com/tech", "The Verge – Tech", 3),
      ("https://www.wired.com/category/science/", "Science | WIRED", 12),
      ("https://arstechnica.com/science/", "Science – Ars Technica", 20),
      ("https://www.bbc.com/future", "BBC Future", 45),
      ("https://www.quantamagazine.org/", "Quanta Magazine", 60),
    ]
    for (url, title, age) in unsorted.reversed() {
      library.saveToUnsorted(url: URL(string: url)!, title: title, at: now - age * day)
    }
    let recipes = library.addShelf(title: "Recipes", icon: "🍞", at: now)
    for (url, title) in [("https://www.seriouseats.com/", "Serious Eats"), ("https://cooking.nytimes.com/", "NYT Cooking")] {
      library.placePage(url: URL(string: url)!, title: title, in: recipes.id, at: now)
    }
    let baking = folder("Baking", in: recipes.id, library: library, at: now)
    library.placePage(url: URL(string: "https://www.kingarthurbaking.com/recipes")!, title: "King Arthur Baking recipes", in: baking.id, at: now)
    let bread = folder("Bread", in: baking.id, library: library, at: now)
    for (url, title) in [("https://www.theperfectloaf.com/", "The Perfect Loaf"), ("https://www.kingarthurbaking.com/recipes/sourdough", "Sourdough")] {
      library.placePage(url: URL(string: url)!, title: title, in: bread.id, at: now)
    }
    let weeknight = folder("Weeknight", in: recipes.id, library: library, at: now)
    library.placePage(url: URL(string: "https://www.budgetbytes.com/")!, title: "Budget Bytes", in: weeknight.id, at: now)

    let swift = library.addShelf(title: "Swift", icon: "🦅", at: now)
    for (url, title) in [("https://developer.apple.com/documentation/swiftui", "SwiftUI | Apple Developer Documentation"),
                         ("https://www.swift.org/documentation/", "Swift.org – Documentation"),
                         ("https://www.hackingwithswift.com/", "Hacking with Swift")] {
      library.placePage(url: URL(string: url)!, title: title, in: swift.id, at: now)
    }
    let concurrency = folder("Concurrency", in: swift.id, library: library, at: now)
    library.placePage(url: URL(string: "https://www.swift.org/migration/documentation/migrationguide/")!, title: "Swift 6 migration guide",
                      in: concurrency.id, at: now)

    let reads = library.addShelf(title: bigShelfTitle, icon: "📖", at: now)
    for i in 1...64 {
      library.placePage(url: URL(string: "https://en.wikipedia.org/wiki/Special:Random?n=\(i)")!, title: "Wikipedia article \(i)", in: reads.id, at: now)
    }
  }

  /// Shelves as a Chrome import makes them: a bookmarks bar with loose pages and folders two levels deep, and
  /// other bookmarks with a folder and loose pages, dated over the past years.
  static func seedImportedShelves(app: AppState) {
    let now = Date()
    func page(_ title: String, _ url: String, daysAgo: Double) -> ImportedBookmarkNode {
      .bookmark(title: title, url: url, added: now - daysAgo * 86_400)
    }
    let bar: [ImportedBookmarkNode] = [
      page("Gmail", "https://mail.google.com/", daysAgo: 1_400),
      page("Calendar", "https://calendar.google.com/", daysAgo: 1_390),
      page("GitHub", "https://github.com/", daysAgo: 1_200),
      .folder(title: "Work", children: [
        page("Linear", "https://linear.app/", daysAgo: 400),
        page("Figma", "https://www.figma.com/files/recent", daysAgo: 380),
        .folder(title: "Docs", children: [
          page("Swift.org – Documentation", "https://www.swift.org/documentation/", daysAgo: 300),
          page("SwiftUI | Apple Developer Documentation", "https://developer.apple.com/documentation/swiftui", daysAgo: 290),
          page("MDN Web Docs", "https://developer.mozilla.org/en-US/", daysAgo: 600),
        ]),
        .folder(title: "Design", children: [
          page("Human Interface Guidelines", "https://developer.apple.com/design/human-interface-guidelines/", daysAgo: 500),
          page("Refactoring UI", "https://www.refactoringui.com/", daysAgo: 700),
        ]),
      ]),
      .folder(title: "Reading", children: [
        page("Quanta Magazine", "https://www.quantamagazine.org/", daysAgo: 90),
        page("Ars Technica", "https://arstechnica.com/", daysAgo: 200),
        page("The Atlantic", "https://www.theatlantic.com/", daysAgo: 220),
      ]),
    ]
    let other: [ImportedBookmarkNode] = [
      .folder(title: "Travel", children: [
        page("Lisbon – Wikivoyage", "https://en.wikivoyage.org/wiki/Lisbon", daysAgo: 800),
        page("Rome2Rio", "https://www.rome2rio.com/", daysAgo: 810),
        .folder(title: "Japan", children: [
          page("Japan Guide", "https://www.japan-guide.com/", daysAgo: 950),
          page("JR Pass", "https://www.jrpass.com/", daysAgo: 940),
        ]),
      ]),
      page("Wirecutter", "https://www.nytimes.com/wirecutter/", daysAgo: 1_000),
      page("Hacker News", "https://news.ycombinator.com/", daysAgo: 1_100),
    ]
    guard let database = try? AppDatabase.inMemory() else { return }
    BrowserImportApplier(library: app.library, database: database)
      .shelveBookmarks(ImportedBookmarks(bar: bar, other: other), source: "chrome", now: now)
  }

  private static func folder(_ title: String, in parent: String, library: BrowserLibrary, at date: Date) -> ShelfItem {
    library.addShelfFolder(title: title, in: parent, at: date)!
  }

  /// Shelves made from tags (`TagShelves`): Reading (teal) and Work (red) with a page on both, Recipes (green), and an
  /// older import's "chrome" tag whose loose bookmark lands on a Chrome shelf.
  static func seedTagShelves(app: AppState) {
    let now = Date()
    let day: TimeInterval = 86_400
    let reading = TagShelves.Tag(id: UUID().uuidString, name: "Reading", color: "teal", sortKey: 0)
    let work = TagShelves.Tag(id: UUID().uuidString, name: "Work", color: "red", sortKey: 1)
    let recipes = TagShelves.Tag(id: UUID().uuidString, name: "Recipes", color: "green", sortKey: 2)
    let chrome = TagShelves.Tag(id: UUID().uuidString, name: "chrome", color: "orange", sortKey: 3)
    let pages: [TagShelves.Page] = [
      .init(url: "https://www.swift.org/documentation/", title: "Swift.org – Documentation", lastVisit: now - 2 * day, tagIDs: [work.id, reading.id]),
      .init(url: "https://www.quantamagazine.org/", title: "Quanta Magazine", lastVisit: now - 9 * day, tagIDs: [reading.id]),
      .init(url: "https://www.theatlantic.com/technology/", title: "The Atlantic – Technology", lastVisit: now - 40 * day, tagIDs: [reading.id]),
      .init(url: "https://linear.app/team/issues", title: "Linear – Issues", lastVisit: now - day, tagIDs: [work.id, chrome.id]),
      .init(url: "https://www.figma.com/files", title: "Figma", lastVisit: now - 3 * day, tagIDs: [work.id]),
      .init(url: "https://www.seriouseats.com/", title: "Serious Eats", lastVisit: now - 60 * day, tagIDs: [recipes.id, chrome.id]),
      .init(url: "https://www.kingarthurbaking.com/recipes", title: "King Arthur Baking recipes", lastVisit: now - 20 * day, tagIDs: [recipes.id]),
      .init(url: "https://news.ycombinator.com/", title: "Hacker News", lastVisit: now - 5 * day, tagIDs: [chrome.id]),
    ]
    app.library.shelveTags(TagShelves.Source(tags: [reading, work, recipes, chrome], pages: pages), now: now)
  }

  /// ⌥ pressed or let go, as the key would (a list watching ⌥ hears it: `ModalSearchList`).
  static func postOption(_ down: Bool, in app: AppState) {
    guard let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: down ? .option : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                       isARepeat: false, keyCode: 58) else { return }
    WindowInput.dispatch(event, via: .post)   // posted, as before; background mode's ⌥ follows it (E2EVirtualPointer)
  }

  static func clearShelves(app: AppState) {
    app.library.removeShelfItems(app.library.shelves.map(\.id))
    app.library.clearUnsorted()
  }

  /// The favorites of the reference: Instagram, Google, Slack, Figma, Threads, Discord.
  static let favoriteURLs = ["https://www.instagram.com", "https://www.google.com", "https://app.slack.com/client",
                           "https://www.figma.com/files", "https://www.threads.com", "https://discord.com/app"]

  /// Exactly the first `count` demo favorites (Slack and Figma loaded, like the design's fixture).
  static func seedFavorites(app: AppState, count: Int) {
    clearFavorites(app: app)
    for url in favoriteURLs.prefix(count) {
      guard let tab = app.actions.addFavorite(url: URL(string: url)!, open: false) else { continue }
      if ["app.slack.com", "www.figma.com"].contains(tab.url?.host() ?? "") { app.runtime.ensureBrowser(for: tab, startsHidden: true) }
    }
    app.refreshDisplayedTabs(immediately: true)
  }

  static func clearFavorites(app: AppState) {
    for tab in app.library.allFavorites {
      app.effects.unload(tab)
      app.library.removeFavorite(tab)
    }
  }

  /// The `sidebarall` folder: "Design" holding Figma loose and a "Planning" divider with Linear and a new page.
  static var demoFolder: PageFolder?
  static var demoFolderTabs: [BrowserTab] = []

  static func seedFolder(app: AppState, in ws: Workspace) {
    guard demoFolder == nil,
          let figma = ws.primaryTabs.first(where: { $0.title?.hasPrefix("Figma") == true }),
          let linear = ws.primaryTabs.first(where: { $0.title?.hasPrefix("Linear") == true }) else { return }
    let brief = BrowserTab(url: URL(string: "https://docs.google.com/document/d/brief")!, title: "Q4 product brief")
    ws.addToTabs(brief)
    demoFolderTabs = [brief]
    guard case .folder(let folder)? = app.actions.group([figma, linear, brief]) else { return }
    app.actions.renameFolder(folder, as: "Design")
    if let divider = app.actions.createDivider(with: [linear, brief], in: folder) {
      app.actions.renameDivider(divider, as: "Planning")
    }
    demoFolder = folder
  }

  static func clearFolder(app: AppState, in ws: Workspace) {
    if let folder = demoFolder { app.actions.removeFolder(folder) }
    for tab in demoFolderTabs { tab.workspace?.removeFromTabs(tab) }
    demoFolder = nil
    demoFolderTabs = []
  }

  /// The `folders` scene: "Design" open (Figma loose, "Planning" open with Linear and a brief, "Later" closed with two
  /// pages), "Reading" closed with its shown page under it, and an empty "Ideas".
  static var sceneFolders: [PageFolder] = []
  static var sceneTabs: [BrowserTab] = []

  static func seedFolderScene(app: AppState, in ws: Workspace) {
    guard sceneFolders.isEmpty,
          let figma = ws.primaryTabs.first(where: { $0.title?.hasPrefix("Figma") == true }),
          let linear = ws.primaryTabs.first(where: { $0.title?.hasPrefix("Linear") == true }) else { return }
    func page(_ url: String, _ title: String) -> BrowserTab {
      let tab = BrowserTab(url: URL(string: url)!, title: title)
      ws.addToTabs(tab)
      sceneTabs.append(tab)
      return tab
    }
    let brief = page("https://docs.google.com/document/d/brief", "Q4 product brief")
    let moodboard = page("https://www.are.na/dew/moodboard", "Moodboard – Are.na")
    let inter = page("https://fonts.google.com/specimen/Inter", "Inter – Google Fonts")
    let pasta = page("https://cooking.nytimes.com/recipes/pasta-al-limone", "Pasta al limone – NYT Cooking")
    let essay = page("https://paulgraham.com/greatwork.html", "How to Do Great Work")
    let verge = page("https://www.theverge.com", "The Verge")
    guard case .folder(let design)? = app.actions.group([figma, linear, brief, moodboard, inter]) else { return }
    app.actions.renameFolder(design, as: "Design")
    if let planning = app.actions.createDivider(with: [linear, brief], in: design) {
      app.actions.renameDivider(planning, as: "Planning")
    }
    if let later = app.actions.createDivider(with: [moodboard, inter], in: design) {
      app.actions.renameDivider(later, as: "Later")
      later.isCollapsed = true
    }
    sceneFolders.append(design)
    if case .folder(let reading)? = app.actions.group([pasta, essay, verge]) {
      app.actions.renameFolder(reading, as: "Reading")
      reading.isCollapsed = true
      sceneFolders.append(reading)
      app.actions.goToTab(essay)
    }
    if let ideas = app.actions.createFolder(in: ws, name: "Ideas") { sceneFolders.append(ideas) }
  }

  static func clearFolderScene(app: AppState, in ws: Workspace) {
    for folder in sceneFolders { app.actions.removeFolder(folder) }
    for tab in sceneTabs { tab.workspace?.removeFromTabs(tab) }
    sceneFolders = []
    sceneTabs = []
    if let gh = ws.primaryTabs.first(where: { $0.title?.hasPrefix("dewbrowser") == true }) { app.actions.goToTab(gh) }
    app.refreshDisplayedTabs(immediately: true)
  }

  /// The pages the long-list scenarios add, and the New Page `longlistfresh` opens (their reset removes them).
  static var longListTabs: [BrowserTab] = []
  /// The demo's side pages `longlistdragempty` moved to Main.
  static var movedSidePages: [BrowserTab] = []

  static func seedLongList(app: AppState, in ws: Workspace, sidePages: Int) {
    for i in 0..<(30 + sidePages) {
      let side = i >= 30
      let tab = BrowserTab(url: URL(string: "https://example\(i % 37).com/long\(i)")!, title: side ? "Side page \(i - 29)" : "Long list page \(i + 1)")
      tab.displayInSideView = side
      ws.addToTabs(tab)
      longListTabs.append(tab)
    }
    app.refreshDisplayedTabs(immediately: true)
  }

  static func clearLongList(app: AppState) {
    for tab in longListTabs { tab.workspace?.removeFromTabs(tab) }
    longListTabs = []
    if let first = app.currentWorkspace?.primaryTabs.first { app.actions.goToTab(first) }
  }

  /// The list's geometry for the long-list scenarios: `/tmp/dew-ui-longlist.txt`.
  static func logLongList(app: AppState, scenario: String) {
    guard let list = app.dragController.tabList, let container = list.container, let table = list.table else { return }
    let pin = container.sticky.map { "\($0.section.rawValue) top \($0.top) height \($0.height)" } ?? "none"
    let visible = table.rows(in: table.visibleRect)
    let views = container.subviews.map { "\(type(of: $0)) \($0.frame)\($0.isHidden ? " hidden" : "")" }.joined(separator: "; ")
    let layer = container.scroll.layer
    let flips = "scroll layer geometryFlipped \(layer?.isGeometryFlipped ?? false) contentsAreFlipped \(layer?.contentsAreFlipped() ?? false) mask \(layer?.mask != nil)"
    let log = "\(scenario): \(flips) list \(container.bounds.size) pin \(pin) visible rows \(visible.location)..<\(visible.location + visible.length) of \(list.rows.count) [\(views)]\n"
    let url = URL(fileURLWithPath: "/tmp/dew-ui-longlist.txt")
    if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(log.data(using: .utf8)!); h.closeFile() }
  }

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
    news.pinned = true
    news.pinnedURL = news.url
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
    if InAppWindowCapture.isOn {
      // Called on the main thread (the scenarios', the permission guide's snapshots).
      let drawn = MainActor.assumeIsolated { UIClipFrame(ms: 0, image: InAppWindowCapture.image(of: window, rect: nil) ?? Self.blank) }.image
      return drawn === Self.blank ? nil : drawn
    }
    guard let handle = dlopen(nil, RTLD_NOW), let sym = dlsym(handle, "CGWindowListCreateImage") else { return nil }
    let fn = unsafeBitCast(sym, to: CreateImage.self)
    // kCGWindowListOptionIncludingWindow = 1 << 3, kCGWindowImageBoundsIgnoreFraming = 1 << 0, BestResolution = 1 << 3
    return fn(.null, 1 << 3, UInt32(window.windowNumber), (1 << 0) | (1 << 3))?.takeRetainedValue()
  }

  /// One clear pixel, for a frame that couldn't be drawn (`image(of:)` gives nil for it).
  nonisolated(unsafe) static let blank: CGImage = {
    let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
    return context.makeImage()!
  }()

  @discardableResult
  static func write(window: NSWindow, to url: URL) -> Bool {
    window.displayIfNeeded()
    guard let cg = image(of: window) else { return false }
    let rep = NSBitmapImageRep(cgImage: cg)
    guard let data = rep.representation(using: .png, properties: [:]) else { return false }
    return (try? data.write(to: url)) != nil
  }

  /// The screen in `rect` (AppKit coordinates), every window on it: what another process draws into one of ours (the
  /// open panel's service) too. Needs Screen Recording.
  @discardableResult
  static func writeScreen(_ rect: NSRect, to url: URL) -> Bool {
    guard let handle = dlopen(nil, RTLD_NOW), let sym = dlsym(handle, "CGWindowListCreateImage") else { return false }
    let fn = unsafeBitCast(sym, to: CreateImage.self)
    let top = NSScreen.screens.first?.frame.height ?? 0
    let flipped = CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    // kCGWindowListOptionOnScreenOnly = 1 << 0, kCGNullWindowID, BestResolution = 1 << 3
    guard let cg = fn(flipped, 1 << 0, 0, 1 << 3)?.takeRetainedValue(),
          let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return false }
    return (try? data.write(to: url)) != nil
  }
}

/// A frame of a UI scenario's clip: a part of our own window, captured off the main thread (animations run on it), and
/// its time from the recording's start.
struct UIClipFrame: @unchecked Sendable {
  let ms: Int
  let image: CGImage

  /// Captures `rect` (screen points, top-left origin) of `windowNumber` as fast as it can for `seconds`.
  nonisolated static func record(windowNumber: Int, rect: CGRect, seconds: Double) async -> [UIClipFrame] {
    if InAppWindowCapture.isOn { return await InAppWindowCapture.record(windowNumber: windowNumber, rect: rect, seconds: seconds) }
    return await withCheckedContinuation { continuation in
      Thread.detachNewThread {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return continuation.resume(returning: []) }
        let fn = unsafeBitCast(sym, to: CreateImage.self)
        var frames: [UIClipFrame] = []
        let start = Date()
        while Date().timeIntervalSince(start) < seconds {
          // kCGWindowListOptionIncludingWindow, kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution
          // At most one frame per 8 ms (125 fps): enough for a 60 fps clip, without a gigabyte of near-duplicates.
          if let last = frames.last, Int(Date().timeIntervalSince(start) * 1000) - last.ms < 8 { usleep(1000); continue }
          guard let image = fn(rect, 1 << 3, UInt32(windowNumber), 1 | 1 << 3)?.takeRetainedValue() else { continue }
          frames.append(UIClipFrame(ms: Int(Date().timeIntervalSince(start) * 1000), image: image))
        }
        continuation.resume(returning: frames)
      }
    }
  }
}

/// Frames drawn from inside the app instead of the window server (`DEW_SNAPSHOT_IN_APP=1` or `--ui-snapshot-in-app`): the
/// window's own layer tree, as presented at that moment (animations mid-flight), rendered into a bitmap at the screen's
/// scale. It needs no screen-recording grant, and both builds draw it the same way. What it can't show: anything the
/// window server composes (Liquid Glass and other backdrops come out empty or flat), web pages and video drawn by the
/// engine's own surfaces, and the window's shadow. Off by default; the window-server capture stays the default.
enum InAppWindowCapture {
  /// Asked with the window's root layer just before a still's `render(in:)` (never a clip's frames, so a clip keeps one
  /// look): nil draws the presented tree as always; otherwise the layer to draw instead and what undoes its changes
  /// after. `InAppGlassCapture` sets it, so the glass draws as its tint over what's behind (`render(in:)` draws Apple's
  /// glass flat gray).
  @MainActor static var beforeRender: ((CALayer, NSWindow) -> (draw: CALayer, undo: () -> Void)?)?

  nonisolated static var isOn: Bool {
    ProcessInfo.processInfo.environment["DEW_SNAPSHOT_IN_APP"] == "1" || CommandLine.arguments.contains("--ui-snapshot-in-app")
  }

  /// `rect`: a part of the window in screen points, top-left origin (as `UIClipFrame.record` takes it); nil: all of it.
  /// `clip`: a frame of `record`'s, drawn as the presented tree always (`beforeRender` is for stills).
  @MainActor static func image(of window: NSWindow, rect: CGRect?, clip: Bool = false) -> CGImage? {
    guard let root = (window.contentView?.superview ?? window.contentView), let layer = root.layer else { return nil }
    let scale = window.backingScaleFactor
    var area = CGRect(origin: .zero, size: window.frame.size)
    if let rect, let primary = NSScreen.screens.first {
      // Screen top-left points to the window's own (bottom-left) points.
      let top = primary.frame.height - window.frame.maxY
      let x = rect.minX - window.frame.minX, yFromTop = rect.minY - top
      area = CGRect(x: x, y: window.frame.height - yFromTop - rect.height, width: rect.width, height: rect.height)
    }
    let width = Int((area.width * scale).rounded()), height = Int((area.height * scale).rounded())
    guard width > 0, height > 0,
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
    context.scaleBy(x: scale, y: scale)
    context.translateBy(x: -area.minX, y: -area.minY)
    // A flipped root draws top-down.
    if root.isFlipped {
      context.translateBy(x: 0, y: window.frame.height)
      context.scaleBy(x: 1, y: -1)
    }
    var drawn = layer.presentation() ?? layer
    var undo: (() -> Void)?
    if !clip, let swap = beforeRender?(layer, window) {
      drawn = swap.draw
      undo = swap.undo
    }
    drawn.render(in: context)
    undo?()
    return context.makeImage()
  }

  /// `UIClipFrame.record`'s frames, drawn on the main thread every 8 ms at most for `seconds`.
  nonisolated static func record(windowNumber: Int, rect: CGRect, seconds: Double) async -> [UIClipFrame] {
    await MainActor.run {
      FileHandle.standardError.write("ui-scenarios: frames drawn in-app (no glass, no page surfaces)\n".data(using: .utf8)!)
    }
    let start = Date()
    var frames: [UIClipFrame] = []
    while Date().timeIntervalSince(start) < seconds {
      let ms = Int(Date().timeIntervalSince(start) * 1000)
      let frame: UIClipFrame? = await MainActor.run {
        guard let window = NSApp.window(withWindowNumber: windowNumber),
              let picture = InAppWindowCapture.image(of: window, rect: rect, clip: true) else { return nil }
        return UIClipFrame(ms: ms, image: picture)
      }
      if let frame { frames.append(frame) }
      try? await Task.sleep(for: .milliseconds(8))
    }
    return frames
  }
}

/// Scenarios a build adds to `UIScenarios.Scenario`'s, by name (`UIScenarios.extras`).
@MainActor
protocol UIScenarioExtras: AnyObject {
  var names: [String] { get }
  func perform(_ name: String, app: AppState, window: NSWindow) async
  func reset(_ name: String, app: AppState) async
}
