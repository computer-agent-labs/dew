import Foundation

/// The anchors Help's guides may point at, each with a line on what it is: what Dew Agent reads when it writes a guide, and
/// what a guide is checked against before it plays.
///
/// An id's part in `<…>` varies: `tabRow.lock.<page>` is `tabRow.lock.` and a page's id. Every other anchor in the app is
/// for E2E tests only, under one of `UIAnchors.testOnlyPrefixes`. `UIAnchorCatalogueTests` checks both against the
/// sources: each entry here is still tagged somewhere, and each tag in the sources is either here or test-only, so a
/// renamed control breaks the build, not a guide.
extension UIAnchors {
  public struct Entry: Equatable, Sendable {
    /// The id, or its pattern with the varying part in `<…>` at the end.
    public let id: String
    public let description: String

    public init(_ id: String, _ description: String) {
      self.id = id
      self.description = description
    }

    /// The fixed part: the whole id, or what comes before `<`.
    public var prefix: String { id.firstIndex(of: "<").map { String(id[..<$0]) } ?? id }
    public var isPattern: Bool { id.contains("<") }

    public func matches(_ anchor: String) -> Bool {
      isPattern ? anchor.hasPrefix(prefix) && anchor.count > prefix.count : anchor == id
    }
  }

  /// Dew's own controls, by where they are.
  public static let shellAnchors: [Entry] = [
    // Top bar
    Entry("topbar.lazySearch", "Lazy Search, in the top bar: search your pages, history and the web, and run any of Dew's commands."),
    Entry("topbar.dewAgent", "Dew Agent, in the top bar: ask Dew's assistant, about the page or about Dew."),
    Entry("topbar.splitScreen", "Side page, in the top bar: opens a second page beside this one."),
    Entry("topbar.sidebarToggle", "Shows or hides the sidebar."),
    Entry("topbar.translator", "Translate, in the top bar while the page is in another language."),
    Entry("commandBar.field", "Lazy Search's text field, while Lazy Search is open: type a site, a page's name or a command."),
    // Sidebar
    Entry("sidebar", "The sidebar: the workspace's pages, folders and applets."),
    Entry("sidebar.workspaceTitle", "The workspace's name at the top of the sidebar."),
    Entry("sidebar.newWorkspace", "New workspace, under the workspaces on the sidebar's edge."),
    Entry("sidebar.allWorkspaces", "All workspaces: every workspace on one screen, to switch, search or arrange them."),
    Entry("sidebar.workspaceActions", "The row with Tidy and Clear, under the locked pages."),
    Entry("sidebar.tidy", "Tidy: puts the workspace's related pages together, and a big group in a folder. It can be undone."),
    Entry("sidebar.cleanUp", "Clear: closes the workspace's unlocked pages. Locked pages stay."),
    Entry("tabRow.row.<page>", "A page's row in the sidebar. Its lock, Done and ⋯ show while the pointer rests on it."),
    Entry("tabRow.lock.<page>", "A page's lock, in its sidebar row: a locked page stays, keeps its address, and comes back to it."),
    Entry("tabRow.done.<page>", "Mark as done, in a page's sidebar row: closes the page."),
    Entry("tabRow.options.<page>", "Page options (⋯), in a page's sidebar row."),
    Entry("folderRow.<folder>", "A folder's row in the sidebar."),
    Entry("applets", "The applets at the top of the sidebar: sites pinned there, one click away."),
    Entry("applets.add", "Add applets, at the top of the sidebar while there are none: pin a site there to keep it one click away."),
    // Workspaces
    Entry("workspaceRow.toggle", "The workspace's name above its pages (Classic sidebar off): shows the other workspaces."),
    Entry("workspaceRow.settings", "Workspace settings (⋯), beside the workspace's name on hover (Classic sidebar off)."),
    Entry("workspaceTitle.more", "Workspace settings (⋯), beside the workspace's name on hover."),
    Entry("workspaceSettings.name", "The workspace's name, in its settings."),
    Entry("workspaceSettings.icon", "The workspace's icon, in its settings."),
    Entry("workspaceSettings.profile", "The workspace's profile, in its settings: workspaces on another profile have their own logins and cookies."),
    Entry("workspaceOverview.search", "The search field in All workspaces."),
    Entry("workspaceOverview.card.<workspace>", "A workspace's card in All workspaces."),
    // On a page
    Entry("findBar", "Find on page, over the top of the page."),
    // Settings
    Entry("preferences.category.<section>", "A section in the Settings window's list (General, Websites, Shortcuts, AI…)."),
    Entry("preferences.close", "Closes the Settings window."),
    Entry("preferences.shortcuts.search", "Search shortcuts, in Settings › Shortcuts: finds a command to change its keys."),
    Entry("preferences.shortcuts.row.<command>", "A command's row in Settings › Shortcuts: click its keys to record new ones."),
  ]

  /// Each of `DewSettings.all` that has a control: where it's changed, as `settings.<key>`.
  public static var settingAnchors: [Entry] {
    DewSettings.all.compactMap { setting in
      guard settingsWithoutAnchor[setting.key] == nil else { return nil }
      let place = setting.key == "expert-mode" ? "in the Shortcuts cheat sheet" : "in Settings › \(setting.section)"
      return Entry("settings.\(setting.key)", "\(setting.title), \(place).")
    }
  }

  /// Settings with no control of their own to point at, and where they're changed instead.
  public static let settingsWithoutAnchor: [String: String] = [
    "tips": "No switch of its own: Settings › General's Tips and shortcut hints is reduce-hints.",
    "glass-background": "No switch in Settings; `dew settings` and Dew Agent change it.",
    "theme-colors": "The Custom theme's colours, in the theme picker that Custom opens (settings.theme).",
  ]

  public static var catalogue: [Entry] { shellAnchors + settingAnchors }

  /// What `id` is, if guides may point at it.
  public static func describe(_ id: String) -> String? {
    catalogue.first { $0.matches(id) }?.description
  }

  /// Anchors that only E2E tests use: the sheets, prompts and inner parts guides don't point at. A new anchor goes in
  /// `shellAnchors` with a description, or under one of these.
  public static let testOnlyPrefixes: [String] = [
    "account.", "agent.", "agentPermission.", "agentPick.", "agents.", "dewAgent.", "dewAgentReport.", "appletPicker.",
    "applets.dropZone", "applets.number.", "archivedWorkspaces.", "autofill.", "content.", "contentModal.",
    "dividerRow.", "extension.", "extensions.", "findBar.done.", "folderDropArea.", "folderRow.caret.",
    "folderRow.done.", "folderRow.icon.", "folderRow.options.", "import.", "lazySearch.", "miniWindow.", "modal.",
    "moveLinkRules.", "page.linkPreview", "pageTrouble.", "permissionGuide.", "preferences.ai.", "preferences.dewAgent.",
    "preferences.appIcon.", "preferences.externalLinks.", "preferences.hindsight.", "preferences.link.",
    "preferences.linkRules.", "preferences.menu.", "preferences.menuCell.", "preferences.profiles.", "preferences.row.",
    "preferences.siteSearch.", "preferences.sync.", "preferences.theme.", "preferences.toggle.",
    "preferences.versions.", "profilePicker.", "report.", "reports.", "setup.", "sidebar.crashNote", "sidebar.lockDrop",
    "sidebar.nowPlaying", "sidebar.sideLockLine", "sidebar.updateReady", "signin.", "sitePreferences.", "slowPage.",
    "tabRow.grip.", "themePicker", "toast.", "workspaceOverview.archived", "workspaceOverview.dragPreview",
    "workspaceOverview.header.", "workspaceOverview.noMatch", "workspaceOverview.page.", "workspaceOverview.snoozed.",
    "workspaceOverview.strip", "workspaceSettings.addExtension", "workspaceSettings.extension",
    "workspaceSettings.iconCell.", "workspaceSettings.iconPicker",
  ]
}
