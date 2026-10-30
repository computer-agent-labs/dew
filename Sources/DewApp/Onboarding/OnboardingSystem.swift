import AppKit
import Observation
import DewCore
import SwiftUI

/// The setup after sign-in, in the sign-in's card: bring your things over from another browser, pick your apps (only
/// when the import brought none), the look, the basics, the default browser and the welcome card. `SetupView` draws it;
/// this holds where it is and drives what each page sets: the import (through `SetupImporting`), the applets, the
/// colour scheme, the search engine, the password manager and ad blocker, Dew Agent, the shortcut mode, the
/// default browser and the Dock.
@MainActor
@Observable
final class OnboardingSystem {
  @ObservationIgnored let commands: CommandSystem
  @ObservationIgnored let store: OnboardingStateStore
  let model = OnboardingModel()
  /// Nil: no import page content (tests, a build without the importer): Start fresh only.
  @ObservationIgnored let importer: (any SetupImporting)?
  /// The window setup runs in: its library (the preview, the applets).
  @ObservationIgnored weak var app: AppState?

  // MARK: Import

  /// The browsers found (`SetupImporting.sources`), the system default first.
  private(set) var sources: [SetupImportSource] = []
  private(set) var loadingSources = false
  var selectedSourceID: String? { didSet { if oldValue != selectedSourceID { updatePath() } } }
  /// "More browsers" opened: every browser in a scrolling list.
  var showsAllSources = false
  /// What the browser picked can bring.
  private(set) var items: [SetupImportItem] = []
  private(set) var loadingItems = false
  private(set) var selectedKinds: Set<SetupImportKind> = []
  /// While bringing it over.
  private(set) var progress: SetupImportProgress?
  /// What landed (the done state, and the preview from then on).
  private(set) var result: SetupImportResult?
  /// Why nothing (or not everything) came over, in plain words.
  private(set) var importProblem: String?
  /// "Start fresh": no import, Pick your apps next.
  private(set) var startedFresh = false

  // MARK: Apps

  /// Pick your apps' tiles: popular apps of the applet catalog, with their bundled icons.
  struct AppChoice: Identifiable, Hashable {
    let id: String
    let name: String
    let icon: String
  }

  static let appChoices: [AppChoice] = [
    AppChoice(id: "gmail", name: "Gmail", icon: "gmail"), AppChoice(id: "google calendar", name: "Calendar", icon: "calendar"),
    AppChoice(id: "slack", name: "Slack", icon: "slack"), AppChoice(id: "notion", name: "Notion", icon: "notion"),
    AppChoice(id: "figma", name: "Figma", icon: "figma"), AppChoice(id: "spotify", name: "Spotify", icon: "spotify"),
    AppChoice(id: "whatsapp", name: "WhatsApp", icon: "whatsapp"), AppChoice(id: "chatgpt", name: "ChatGPT", icon: "chatgpt"),
    AppChoice(id: "linear", name: "Linear", icon: "linear"), AppChoice(id: "github", name: "GitHub", icon: "github"),
    AppChoice(id: "youtube", name: "YouTube", icon: "youtube"), AppChoice(id: "discord", name: "Discord", icon: "discord"),
  ]

  /// Picked tiles, in the order picked.
  private(set) var pickedApps: [String] = []
  /// The applets setup added, by tile: going back and unpicking one takes it off again.
  @ObservationIgnored private var addedApplets: [String: UUID] = [:]

  // MARK: Default browser

  private(set) var defaultBrowserName: String?
  private(set) var defaultBrowserURL: URL?
  private(set) var dewIsDefault = false
  /// macOS's prompt is up (the wait after asking).
  private(set) var askingForDefault = false
  /// Asked, and Dew isn't the default: the page says so.
  private(set) var defaultDeclined = false

  // MARK: Welcome

  var keepInDock = true
  /// Dew is already in the Dock: the tick is left out (read when the welcome card shows).
  private(set) var isInDock = false

  // MARK: Preview

  /// The new page's wallpaper colour (Magic's tint in the preview).
  private(set) var wallpaperAccent: Color?

  // MARK: Shell hooks

  /// Setup completed (persisted): the card gives way to the browser.
  @ObservationIgnored var onFinished: () -> Void = {}
  /// Snapshot/test builds: never touch the system default browser.
  @ObservationIgnored var allowsDefaultBrowserChange = true
  /// Snapshot/test builds: never touch the Dock.
  @ObservationIgnored var allowsDockChange = true
  /// Tests: the Dock as it would be.
  @ObservationIgnored var dock: any SetupDock = SystemDock()
  /// Snapshots: the account the welcome card names (none is signed in there).
  @ObservationIgnored var accountForSnapshots: (name: String, memberSince: Date?)?
  /// Completing starts the walkthrough (off for a returning account, and in tests).
  @ObservationIgnored var startsWalkthroughOnCompletion = true

  var env: CommandEnvironment { commands.env }

  init(commands: CommandSystem, importer: (any SetupImporting)?, userDataDirectory: URL) {
    self.commands = commands
    self.importer = importer
    self.store = OnboardingStateStore(userDataDirectory: userDataDirectory)
    model.canLeave = { [weak self] page in await self?.canLeave(page) ?? true }
    model.onComplete = { [weak self] in self?.finish() }
    refreshDefaultBrowser()
  }

  var needsOnboarding: Bool { store.shouldPresent() }

  /// Runs in `app`'s window: its library, and when it's done the card gives way to the browser there.
  func attach(to app: AppState) {
    self.app = app
    onFinished = { [weak app] in
      guard let app else { return }
      withAppAnimation(.slowSmooth) { app.onboarding = nil }
      app.refreshDisplayedTabs(immediately: true)
    }
  }

  func view(cornerRadius: CGFloat) -> some View { SetupView(system: self, cornerRadius: cornerRadius) }

  // MARK: Pages

  private func canLeave(_ page: OnboardingPage) async -> Bool {
    switch page {
    case .apps: applyPickedApps()
    case .defaultBrowser: return await makeDewDefault()
    case .welcome: keepInDockIfAsked()
    default: break
    }
    return true
  }

  /// The page changed: what it needs.
  func pageDidAppear() {
    switch model.page {
    case .importData:
      Task {
        if sources.isEmpty { await loadSources() }
        await loadWallpaperAccent()
      }
    case .look, .apps, .basics: Task { await loadWallpaperAccent() }
    case .defaultBrowser: refreshDefaultBrowser()
    case .welcome: isInDock = dock.contains(Bundle.main.bundleURL, bundleID: Bundle.main.bundleIdentifier)
    default: break
    }
  }

  private func finish() {
    store.markCompleted()
    onFinished()
  }

  /// A returning account already completed setup on another profile/device.
  func completeForReturningAccount() {
    guard !model.completed else { return }
    startsWalkthroughOnCompletion = false
    model.complete()
  }

  /// Pick your apps comes when the import brings no applets: the browser picked doesn't (anything but Arc or Zen), the
  /// import didn't, or there's no import.
  private func updatePath() {
    if startedFresh { model.showsApps = true; return }
    if let result { model.showsApps = result.appletsAdded == 0 && libraryAppletCount == 0; return }
    model.showsApps = !(selectedSource?.bringsApplets ?? false)
  }

  private var libraryAppletCount: Int { app.map { $0.library.applets(for: $0.library.currentWorkspace).count } ?? 0 }

  // MARK: Import

  var selectedSource: SetupImportSource? { sources.first { $0.id == selectedSourceID } }

  func loadSources() async {
    guard let importer, !loadingSources else { return }
    loadingSources = true
    let found = await importer.sources()
    sources = found
    loadingSources = false
    if selectedSourceID == nil || !found.contains(where: { $0.id == selectedSourceID }) { selectedSourceID = found.first?.id }
    updatePath()
  }

  /// Continue on the browsers: what the one picked brings.
  func showWhatComesOver() async {
    guard let source = selectedSource, let importer else {
      startFresh()
      return
    }
    model.importStage = .what
    importProblem = nil
    if loadedItemsSourceID != source.id {
      items = []
      loadingItems = true
      let loaded = await importer.items(for: source)
      guard selectedSourceID == source.id else { return }
      items = loaded
      loadedItemsSourceID = source.id
      selectedKinds = Set(loaded.filter(\.isOnByDefault).map(\.kind))
      loadingItems = false
    }
  }

  @ObservationIgnored private var loadedItemsSourceID: String?

  func toggle(_ kind: SetupImportKind) {
    guard progress == nil else { return }
    if selectedKinds.contains(kind) { selectedKinds.remove(kind) } else { selectedKinds.insert(kind) }
  }

  /// The permission macOS will ask for first, among what's ticked (the heads-up before it does).
  var upcomingPermission: SetupImportPermission? {
    let asked = items.filter { selectedKinds.contains($0.kind) }.compactMap(\.permission)
    for permission in [SetupImportPermission.fullDiskAccess, .browserData, .keychain] where asked.contains(permission) { return permission }
    return nil
  }

  /// "Bring it over": runs the import with progress, then shows what landed. Nothing landing keeps the page, says why
  /// and lets the user try again or start fresh.
  func bringItOver(only kinds: Set<SetupImportKind>? = nil) {
    guard let source = selectedSource, let importer, progress == nil else { return }
    let kinds = kinds ?? selectedKinds
    guard !kinds.isEmpty else { return }
    importProblem = nil
    model.importStage = .importing
    progress = SetupImportProgress(fraction: 0)
    Task { @MainActor [weak self] in
      let outcome = await importer.run(source, kinds: kinds) { [weak self] step in self?.progress = step }
      guard let self else { return }
      self.progress = nil
      // A retry adds to what came over before.
      var merged = outcome
      if let previous = self.result, previous.sourceName == outcome.sourceName {
        merged.landed.formUnion(previous.landed)
        merged.appletsAdded += previous.appletsAdded
        merged.failed = outcome.failed.filter { !previous.landed.contains($0.key) }
      }
      if merged.isEmpty {
        self.importProblem = Self.problemText(outcome, source: source)
        self.model.importStage = .what
        return
      }
      self.result = merged
      self.importProblem = merged.failed.isEmpty ? nil : Self.problemText(merged, source: source)
      self.updatePath()
      self.model.importStage = .done
    }
  }

  /// Tries the kinds that failed again.
  func retryFailed() {
    guard let failed = result?.failed, !failed.isEmpty else { return }
    bringItOver(only: Set(failed.keys))
  }

  private static func problemText(_ result: SetupImportResult, source: SetupImportSource) -> String {
    let reasons = Array(Set(result.failed.values)).sorted()
    if reasons.isEmpty { return "Nothing came over from \(source.name). Try again, or start fresh." }
    return reasons.joined(separator: " ")
  }

  /// "Start fresh": no import; the user's own (empty) library from now on, and Pick your apps next.
  func startFresh() {
    startedFresh = true
    model.showsApps = true
    model.go(to: .apps)
  }

  /// Back from what landed or from Pick your apps to the browsers keeps what came over; picking another browser and
  /// bringing it over adds to it.
  func chooseSource(_ id: String) {
    guard progress == nil else { return }
    selectedSourceID = id
  }

  // MARK: Apps

  /// Places left for picks: six less the applets already there (not counting setup's own picks).
  var appletPlaces: Int {
    let setupAdded = Set(addedApplets.values)
    let existing = app.map { $0.library.applets(for: $0.library.currentWorkspace).filter { !setupAdded.contains($0.id) }.count } ?? 0
    return max(0, BrowserLibrary.maxApplets - existing)
  }

  func togglePick(_ id: String) {
    if let index = pickedApps.firstIndex(of: id) {
      pickedApps.remove(at: index)
    } else if pickedApps.count < appletPlaces {
      pickedApps.append(id)
    }
  }

  /// Continue on Pick your apps: the picks become applets (not opened), and the ones unpicked since go.
  private func applyPickedApps() {
    guard let app else { return }
    for (id, tabID) in addedApplets where !pickedApps.contains(id) {
      if let tab = app.library.allApplets.first(where: { $0.id == tabID }) { app.library.removeApplet(tab) }
      addedApplets[id] = nil
    }
    for id in pickedApps where addedApplets[id] == nil {
      guard let catalog = AppletCatalog.all.first(where: { $0.id == id }) else { continue }
      if let tab = app.actions.addApplet(url: catalog.url, title: catalog.name, open: false) { addedApplets[id] = tab.id }
    }
  }

  /// "Skip for now".
  func skipApps() {
    pickedApps = Array(addedApplets.keys)
    model.advance()
  }

  // MARK: Look

  var colorScheme: ColorSchemeSetting {
    get { env.context.colorScheme }
    set { env.context.colorScheme = newValue }
  }

  /// The passwords the import brought ("214" from "Arc"), for The basics.
  var importedPasswords: (count: String, source: String)? {
    guard let result, result.landed.contains(.passwords),
          let count = items.first(where: { $0.kind == .passwords })?.count else { return nil }
    return (count, result.sourceName)
  }

  private func loadWallpaperAccent() async {
    guard wallpaperAccent == nil, let decoded = await WallpaperCache.image() else { return }
    let colors = await WallpaperCache.colors(of: decoded)
    wallpaperAccent = colors.accent.map { Color(red: $0.r, green: $0.g, blue: $0.b) }
  }

  /// Magic's tint: the page's colour (the new page's wallpaper), else a violet.
  var magicTint: Color { wallpaperAccent ?? Color(red: 0.36, green: 0.13, blue: 1.0) }

  // MARK: Basics

  var settings: CommandSettings { env.settings.settings }

  var extensionDefaults: (any ExtensionDefaultsProviding)? { env.extensions as? any ExtensionDefaultsProviding }

  /// Dew Agent renaming pages and previewing links (Preferences › Dew Agent): on when both are.
  var aiOn: Bool {
    guard let dewAgent = env.backend?.dewAgentSettings else { return true }
    return dewAgent.magicRename && dewAgent.magicPreviews
  }

  func setAI(_ on: Bool) {
    guard let dewAgent = env.backend?.dewAgentSettings else { return }
    dewAgent.magicRename = on
    dewAgent.magicPreviews = on
  }

  func setSearchEngine(_ engine: SearchEngine) { env.settings.settings.preferredSearchEngine = engine }
  func setShortcutMode(_ mode: ShortcutMappingMode) { env.setMappingMode(mode) }

  // MARK: Default browser

  func refreshDefaultBrowser() {
    let appURL = DefaultBrowser.systemDefaultBrowser()
    dewIsDefault = appURL.flatMap { Bundle(url: $0)?.bundleIdentifier } == Bundle.main.bundleIdentifier
    defaultBrowserURL = appURL
    defaultBrowserName = appURL.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
  }

  /// "Make Dew my default": asks macOS (the system shows its confirmation), then waits up to 6 s for the change.
  /// Stays on the page when declined, and says so.
  private func makeDewDefault() async -> Bool {
    refreshDefaultBrowser()
    if dewIsDefault { return true }
    guard allowsDefaultBrowserChange else { return true }
    askingForDefault = true
    defer { askingForDefault = false }
    _ = await DefaultBrowser.makeDewDefault()
    refreshDefaultBrowser()
    defaultDeclined = !dewIsDefault
    return dewIsDefault
  }

  // MARK: Welcome

  /// The account's name for the card ("you're in, Ada"): the first name.
  var memberName: String {
    if let account = accountForSnapshots { return account.name }
    let profile = env.backend?.account.profile
    let name = profile?.name.trimmingCharacters(in: .whitespaces) ?? ""
    if !name.isEmpty { return name }
    return profile?.email.split(separator: "@").first.map(String.init) ?? "friend"
  }

  var firstName: String { memberName.split(separator: " ").first.map(String.init) ?? memberName }

  /// When the account started (its first sign-in), if the backend says.
  var memberSince: Date? { accountForSnapshots.map(\.memberSince) ?? env.backend?.account.profile?.createdAt }

  private func keepInDockIfAsked() {
    guard keepInDock, !isInDock, allowsDockChange else { return }
    if dock.add(Bundle.main.bundleURL, bundleID: Bundle.main.bundleIdentifier) { isInDock = true }
  }

  // MARK: The preview

  /// The app on the right, as the page shows it: the example profile until an import landed or the user started fresh,
  /// then their own library; what the page sets marked on it.
  var previewSpec: SetupPreviewSpec {
    let usesLibrary = startedFresh || result != nil
    let library = app.map { SetupPreviewSpec.library($0.library) } ?? .example
    var spec = usesLibrary ? library : .example
    switch model.page {
    case .importData:
      switch model.importStage {
      case .pick:
        break
      case .what, .importing:
        let targets = Set(items.filter { selectedKinds.contains($0.kind) }.compactMap(\.target))
        spec.highlights = spec.highlights(for: targets)
        spec.badges = true
      case .done:
        // The same rings and badges, turned green.
        let landed = items.filter { result?.landed.contains($0.kind) == true }
        spec.highlights = spec.highlights(for: Set(landed.compactMap(\.target)))
        spec.badges = true
        spec.checkBadges = true
      }
    case .apps:
      // The applets there before setup, then the picks as they'll land.
      if let app { spec = SetupPreviewSpec.library(app.library, excludingApplets: Set(addedApplets.values)) }
      let picks = pickedApps.compactMap { id in Self.appChoices.first { $0.id == id } }
      spec = spec.withApplets(adding: picks.map { .asset($0.icon) })
      spec.dashedEmpty = true
      spec.highlights = [.applets]
    case .look, .basics, .defaultBrowser, .welcome:
      break
    }
    // The user's library takes its page's colour for the selection (the new page's wallpaper), as Magic does.
    if usesLibrary, let accent = wallpaperAccent {
      spec.accent = Self.mix(accent, with: .white, 0.78)
      spec.accentDark = Self.mix(accent, with: .black, 0.62)
    }
    if model.page != .importData, colorScheme == .magic { spec.frameTint = magicTint.opacity(0.15) }
    if model.page == .basics {
      spec.overlay = .lazySearch(lazySearchLook)
    }
    if model.page == .defaultBrowser {
      spec.overlay = .defaultBrowserAlert(current: defaultBrowserName ?? "Safari")
    }
    return spec
  }

  private var lazySearchLook: SetupPreviewSpec.LazySearch {
    let search = settings.preferredSearchEngine
    return SetupPreviewSpec.LazySearch(search: search.displayTitle, searchIcon: Self.icon(for: search), ai: aiOn)
  }

  // MARK: Icons and names

  /// `color` blended `fraction` of the way to `other`.
  static func mix(_ color: Color, with other: NSColor, _ fraction: CGFloat) -> Color {
    let base = NSColor(color).usingColorSpace(.sRGB) ?? .gray
    return Color(nsColor: base.blended(withFraction: fraction, of: other) ?? base)
  }

  /// A search engine's icon: bundled for the usual ones, else its site's.
  static func icon(for engine: SearchEngine) -> SetupPreviewSpec.Icon {
    switch engine {
    case .google: return .asset("google")
    case .perplexity: return .asset("perplexity")
    case .chatGPT: return .asset("chatgpt")
    case .duckDuckGo: return .asset("duckduckgo")
    case .bing: return .asset("bing")
    default: return .site(page: URL(string: engine.searchURLTemplate), favicon: nil)
    }
  }
}

// MARK: The Dock

/// The Dock's kept apps (`com.apple.dock` `persistent-apps`).
@MainActor
protocol SetupDock {
  func contains(_ appURL: URL, bundleID: String?) -> Bool
  /// Adds the app at the end of the kept apps; false when it couldn't.
  func add(_ appURL: URL, bundleID: String?) -> Bool
}

/// The real Dock: its preferences, then a restart of the Dock so it shows (as the Dock's own "Keep in Dock" would).
/// Only for an app in an Applications folder: a development build elsewhere is left out.
struct SystemDock: SetupDock {
  private static var domain: CFString { "com.apple.dock" as CFString }
  private static var key: CFString { "persistent-apps" as CFString }

  func contains(_ appURL: URL, bundleID: String?) -> Bool {
    let tiles = CFPreferencesCopyAppValue(Self.key, Self.domain) as? [[String: Any]] ?? []
    return tiles.contains { tile in
      guard let data = tile["tile-data"] as? [String: Any] else { return false }
      if let bundleID, (data["bundle-identifier"] as? String)?.caseInsensitiveCompare(bundleID) == .orderedSame { return true }
      let file = (data["file-data"] as? [String: Any])?["_CFURLString"] as? String
      return file.flatMap(URL.init(string:))?.standardizedFileURL.path == appURL.standardizedFileURL.path
    }
  }

  func add(_ appURL: URL, bundleID: String?) -> Bool {
    let path = appURL.standardizedFileURL.path
    let applications = ["/Applications/", NSHomeDirectory() + "/Applications/"]
    guard applications.contains(where: { path.hasPrefix($0) }), !contains(appURL, bundleID: bundleID) else { return false }
    var tiles = CFPreferencesCopyAppValue(Self.key, Self.domain) as? [[String: Any]] ?? []
    var data: [String: Any] = [
      "file-data": ["_CFURLString": appURL.absoluteString, "_CFURLStringType": 15],
      "file-label": FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: ""),
      "file-type": 41,
    ]
    if let bundleID { data["bundle-identifier"] = bundleID }
    tiles.append(["tile-data": data, "tile-type": "file-tile"])
    CFPreferencesSetAppValue(Self.key, tiles as CFArray, Self.domain)
    guard CFPreferencesAppSynchronize(Self.domain) else { return false }
    // The Dock reads its kept apps when it starts.
    let restart = Process()
    restart.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
    restart.arguments = ["Dock"]
    try? restart.run()
    return true
  }
}
