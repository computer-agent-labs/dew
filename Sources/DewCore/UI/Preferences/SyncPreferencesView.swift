import SwiftUI

/// Settings › Account › Sync: the auto-sync tiles and what
/// they do, when this Mac last synced (or why it couldn't), "Sync now", and "Restore a previous version" (version
/// history, `VersionHistoryRow`). Signed out, the status and versions are left out (Account's sign-in is the one way in).
/// The tiles are this Mac's: turning sync off here leaves the other Macs syncing.
struct SyncSettingsGroups: View {
  let backend: DewBackend
  let sync: SyncService
  var signedIn = true
  /// The sync tiles' narrowest width (Settings › Account beside the member card passes less).
  var minimumTileWidth = AutoSyncGrid.defaultMinimumTileWidth
  /// For version history's row (its toast); without it, no row.
  var env: CommandEnvironment?

  var body: some View {
    SettingsGroup("Sync", footer: sync.autoSync.isEmpty ? "Syncing is off on this Mac. Pick what to sync above to turn it on."
                                                          : "Changes reach your other Macs within seconds.") {
      // The preference changes on every tap (no notification), syncing at once when on.
      AutoSyncGrid(selection: sync.autoSync, idPrefix: "preferences.sync.tile", minimumTileWidth: minimumTileWidth) {
        sync.setAutoSync($0, showNotification: false)
      }
        .settingsRowPadding()
      if signedIn { status }
      if signedIn, let env { VersionHistoryRow(env: env, sync: sync) }
    }
  }

  // MARK: Status

  private var status: some View {
    // Refreshes "3 min. ago" while shown.
    TimelineView(.periodic(from: .now, by: 30)) { context in
      SettingsRow(statusTitle(now: context.date), subtitle: sync.lastError) {
        SettingsButton("Sync now", prominent: true, id: "sync.syncNow") { Task { await sync.syncNow() } }
          .e2eFrame("preferences.sync.syncNow")
          .disabled(sync.status.isSyncing || sync.autoSync.isEmpty)
      }
      .accessibilityIdentifier("preferences.sync.status")
    }
  }

  private func statusTitle(now: Date) -> String {
    if sync.status.isSyncing { return "Syncing…" }
    guard let lastSync = sync.lastSync else { return "Not synced yet" }
    return "Last synced \(SyncService.relative(lastSync, now: now))"
  }
}

/// The auto-sync tiles, three across: 🗂 Workspaces & Pages, 🍪 Cookies, and third a greyed-out
/// Incognito tile saying incognito workspaces never sync (2026-10-12; whether they should is still open).
/// A tap follows `AutoSyncOptions.toggling` (the session is on
/// whenever anything is). Each tile is tagged `<idPrefix>.<title>`.
public struct AutoSyncGrid: View {
  public let selection: AutoSyncOptions
  public var idPrefix: String
  /// Each tile's narrowest width.
  public var minimumTileWidth: CGFloat
  public let select: (AutoSyncOptions) -> Void

  public static let defaultMinimumTileWidth: CGFloat = 150

  public init(selection: AutoSyncOptions, idPrefix: String, minimumTileWidth: CGFloat = defaultMinimumTileWidth,
              select: @escaping (AutoSyncOptions) -> Void) {
    self.selection = selection
    self.idPrefix = idPrefix
    self.minimumTileWidth = minimumTileWidth
    self.select = select
  }

  /// Narrower than the sheet's (Account beside the member card): titles may wrap, so every tile keeps two lines for its
  /// title and two for its text, and the rows line up.
  private var narrow: Bool { minimumTileWidth < Self.defaultMinimumTileWidth }
  private var lines: Int? { narrow ? 2 : nil }

  public var body: some View {
    // Old `GridSelectView(paddingCompact: true)`: 10 pt spacing, 1 pt inset, r5.
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: minimumTileWidth), alignment: .top), count: AutoSyncOptions.tiles.count + 1),
              alignment: .center, spacing: 10) {
      ForEach(AutoSyncOptions.tiles, id: \.rawValue) { option in
        let tile = option.tile
        PrefGridTile(icon: .symbol(tile.icon), title: tile.title, text: tile.text, textLines: lines, titleLines: lines,
                     selected: selection.contains(option)) {
          select(selection.toggling(option))
        }
        .accessibilityIdentifier("\(idPrefix).\(tile.title)")
        .e2eFrame("\(idPrefix).\(tile.title)")
      }
      PrefGridTile(icon: .custom(DewSymbol.incognito.rawValue), title: "Incognito", text: "Never synced", textLines: lines,
                   titleLines: lines, selected: false) {}
        .disabled(true)
        // Readable (it says something), still plainly not a choice.
        .opacity(narrow ? 0.62 : 0.45)
        .accessibilityIdentifier("\(idPrefix).Incognito")
        .e2eFrame("\(idPrefix).Incognito")
    }
    .padding(1)
    .smoothCornerRadius(5)
  }
}
