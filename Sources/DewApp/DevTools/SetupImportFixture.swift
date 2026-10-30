import AppKit
import DewCore

/// A stand-in importer for the setup's snapshots and E2E (`SetupImporting`): the design mocks' browsers (Arc first, as
/// the default) and Arc's rows, and an import that lands an Arc-like sidebar through the app's real applier — three
/// spaces, pinned pages locked, a folder, and the favorites as applets — without reading any browser on the Mac.
@MainActor
final class SetupImportFixture: SetupImporting {
  weak var app: AppState?
  /// Seconds each kind takes (progress shows).
  var step: Double = 0.25
  /// Kinds that fail ("Your Mac's password wasn't given").
  var failing: [SetupImportKind: String] = [:]
  /// What `run` brought, for tests.
  private(set) var createdWorkspaceIDs: [UUID] = []
  private(set) var addedApplets: [UUID] = []

  init(app: AppState?) {
    self.app = app
  }

  func sources() async -> [SetupImportSource] {
    func source(_ browser: String, _ name: String, _ summary: String?, default isDefault: Bool = false) -> SetupImportSource {
      let appURL = ImportBrowser(rawValue: browser).flatMap(ImportSystemSetupImporter.appURL)
      return SetupImportSource(id: browser, name: name, summary: summary, appURL: appURL, isSystemDefault: isDefault,
                               bringsApplets: browser == "arc" || browser == "zen")
    }
    return [
      source("arc", "Arc", "3 spaces · 48 pinned · 6 favorites", default: true),
      source("chrome", "Chrome", "2 profiles · 184 bookmarks"),
      source("safari", "Safari", "312 bookmarks · 6 months of history"),
      source("zen", "Zen", nil), source("brave", "Brave", nil), source("firefox", "Firefox", nil), source("dia", "Dia", nil),
      source("edge", "Edge", nil), source("opera", "Opera", nil), source("vivaldi", "Vivaldi", nil), source("orion", "Orion", nil),
    ]
  }

  func items(for source: SetupImportSource) async -> [SetupImportItem] {
    guard source.bringsApplets else {
      return [
        SetupImportItem(id: "tabs", kind: .openTabs, symbol: "macwindow.on.rectangle", title: "Open tabs", landsAs: "Workspaces",
                        count: "12", target: .workspaces),
        SetupImportItem(id: "pinned", kind: .openTabs, symbol: "lock.fill", title: "Pinned tabs", landsAs: "Locked pages", count: "3",
                        target: .lockedPages),
        SetupImportItem(id: "bookmarks", kind: .bookmarks, symbol: "bookmark.fill", title: "Bookmarks", count: "184"),
        SetupImportItem(id: "passwords", kind: .passwords, symbol: "key.fill", title: "Passwords", count: "214", permission: .keychain),
        SetupImportItem(id: "history", kind: .history, symbol: "clock.arrow.circlepath", title: "History", count: "6 months"),
        SetupImportItem(id: "extensions", kind: .extensions, symbol: "puzzlepiece.extension.fill", title: "Extensions", count: "5",
                        isOnByDefault: false),
      ]
    }
    // In the picture's order, top to bottom: applets, workspaces, locked pages, folders; then what has no place in it.
    return [
      SetupImportItem(id: "favorites", kind: .sidebar, symbol: "star.fill", title: "Favorites", landsAs: "Applets", count: "6", target: .applets),
      SetupImportItem(id: "spaces", kind: .sidebar, symbol: "square.stack.3d.up.fill", title: "Spaces", landsAs: "Workspaces", count: "3",
                      target: .workspaces),
      SetupImportItem(id: "pinned", kind: .sidebar, symbol: "lock.fill", title: "Pinned tabs", landsAs: "Locked pages", count: "48",
                      target: .lockedPages),
      SetupImportItem(id: "folders", kind: .sidebar, symbol: "folder.fill", title: "Folders", count: "12", target: .folders),
      SetupImportItem(id: "splits", kind: .sidebar, symbol: "rectangle.split.2x1.fill", title: "Split views", landsAs: "Side pages", count: "4"),
      SetupImportItem(id: "passwords", kind: .passwords, symbol: "key.fill", title: "Passwords", count: "214", permission: .keychain),
      SetupImportItem(id: "history", kind: .history, symbol: "clock.arrow.circlepath", title: "History", count: "6 months"),
      SetupImportItem(id: "extensions", kind: .extensions, symbol: "puzzlepiece.extension.fill", title: "Extensions", count: "5",
                      isOnByDefault: false),
    ]
  }

  func run(_ source: SetupImportSource, kinds: Set<SetupImportKind>,
           progress: @escaping @MainActor (SetupImportProgress) -> Void) async -> SetupImportResult {
    var result = SetupImportResult(sourceName: source.name)
    let order = SetupImportKind.allCases.filter(kinds.contains)
    var done: Set<SetupImportKind> = []
    var landedSidebar = false
    for (index, kind) in order.enumerated() {
      progress(SetupImportProgress(fraction: Double(index) / Double(order.count), current: kind, done: done))
      try? await Task.sleep(for: .seconds(step))
      if let reason = failing[kind] {
        result.failed[kind] = reason
        continue
      }
      if kind == .sidebar || kind == .openTabs, !landedSidebar, let app {
        landedSidebar = true
        result.appletsAdded += await landSidebar(of: source, in: app)
      }
      result.landed.insert(kind)
      done.insert(kind)
    }
    progress(SetupImportProgress(fraction: 1, done: done))
    return result
  }

  func openSettings(for permission: SetupImportPermission) {}

  /// Arc's sidebar as the mocks show it (or, for another browser, a Chrome-like one with no applets), applied like a
  /// real import; Arc's favorites then pinned as the applets.
  private func landSidebar(of source: SetupImportSource, in app: AppState) async -> Int {
    func tab(_ url: String, _ title: String, locked: Bool = false, folder: String? = nil) -> ImportedSessionTab {
      ImportedSessionTab(url: URL(string: url)!, title: title, locked: locked, folderPath: folder)
    }
    var payload = BrowserImportPayload(browser: ImportBrowser(rawValue: source.id) ?? .chrome)
    if source.bringsApplets {
      payload.session = [
        ImportedSessionWorkspace(title: Self.favoritesTitle, icon: "⭐️", tabs: [
          tab("https://mail.google.com/", "Gmail", locked: true), tab("https://calendar.google.com/", "Google Calendar", locked: true),
          tab("https://web.whatsapp.com/", "WhatsApp", locked: true), tab("https://open.spotify.com/", "Spotify", locked: true),
          tab("https://www.youtube.com/", "YouTube", locked: true), tab("https://chatgpt.com/", "ChatGPT", locked: true),
        ]),
        ImportedSessionWorkspace(title: "Personal", icon: "🌿", tabs: [
          tab("https://www.figma.com/files", "Figma – Launch site", locked: true), tab("https://linear.app/", "Linear", locked: true),
          tab("https://www.notion.so/", "Notion – Home", locked: true),
          tab("https://www.theverge.com/", "The Verge", folder: "Reading"),
          tab("https://cooking.nytimes.com/", "NYT Cooking", folder: "Reading"),
          tab("https://www.airbnb.com/lisbon", "Lisbon · Stays · Airbnb"), tab("https://www.instagram.com/", "Instagram"),
        ]),
        ImportedSessionWorkspace(title: "Work", icon: "💼", tabs: [
          tab("https://linear.app/", "Linear", locked: true), tab("https://www.figma.com/files", "Figma"),
        ]),
        ImportedSessionWorkspace(title: "Design", icon: "🎨", tabs: [
          tab("https://dribbble.com/", "Dribbble"), tab("https://www.pinterest.com/", "Pinterest"),
        ]),
      ]
    } else {
      payload.session = [
        ImportedSessionWorkspace(title: "Home", icon: "🏠", tabs: [
          tab("https://drive.google.com/", "My Drive – Google Drive", locked: true), tab("https://maps.google.com/", "Google Maps", locked: true),
          tab("https://www.pinterest.com/", "Pinterest", locked: true),
          tab("https://www.theverge.com/", "The Verge", folder: "Bookmarks"),
          tab("https://cooking.nytimes.com/", "NYT Cooking", folder: "Bookmarks"),
          tab("https://www.wikipedia.org/", "Wikipedia"),
        ]),
      ]
    }
    payload.succeeded = [.session]
    let before = Set(app.library.workspaces.map(\.id))
    _ = try? await BrowserImportApplier(library: app.library, database: app.database).apply(payload)
    let created = app.library.workspaces.filter { !before.contains($0.id) }
    createdWorkspaceIDs += created.map(\.id)
    var pinned = 0
    if let favorites = created.first(where: { $0.title == Self.favoritesTitle }) {
      for page in favorites.tabs where app.actions.canPinAsApplet(page) {
        page.locked = false
        if app.actions.pinAsApplet(page) {
          pinned += 1
          addedApplets.append(page.id)
        }
      }
      if favorites.tabs.isEmpty {
        app.actions.deleteWorkspace(favorites, undoable: false, userInitiated: false)
        createdWorkspaceIDs.removeAll { $0 == favorites.id }
      }
    }
    if let first = created.first(where: { $0.title != Self.favoritesTitle }) {
      first.primaryTab = first.tabs.first { $0.title == "The Verge" } ?? first.primaryTab
      // A fresh profile's empty starter gives way to what came over (as the app's importer does).
      ImportSystemSetupImporter.replaceEmptyStarter(in: app, with: first)
    }
    return pinned
  }

  private static let favoritesTitle = "Favorites (Arc)"

  /// Takes back what `run` brought (tests).
  func undo() {
    guard let app else { return }
    for id in addedApplets {
      if let tab = app.library.allApplets.first(where: { $0.id == id }) { app.library.removeApplet(tab) }
    }
    for id in createdWorkspaceIDs {
      if let workspace = app.library.workspaces.first(where: { $0.id == id }) {
        app.actions.deleteWorkspace(workspace, undoable: false, userInitiated: false)
      }
    }
    addedApplets = []
    createdWorkspaceIDs = []
  }
}
