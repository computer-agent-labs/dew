import AppKit
import DewCore

/// Settings › Account › Sync's "Restore a previous version" (`VersionHistoryRow` and `VersionHistoryList`, in AppKit):
/// the row opens the list over Settings, a version's Restore asks first (the question replaces the list; Cancel brings
/// it back), and the list shows the restore going on, then closes with the toast. The state is DewCore's
/// `VersionHistoryModel`, one per sync service, so today's app and the twin show the same.
@MainActor
enum TwinVersionHistory {
  private static let models = NSMapTable<SyncService, VersionHistoryModel>.weakToStrongObjects()

  private static func model(_ sync: SyncService) -> VersionHistoryModel {
    if let model = models.object(forKey: sync) { return model }
    let model = VersionHistoryModel()
    models.setObject(model, forKey: sync)
    return model
  }

  /// The row, under "Sync now"; unavailable while Workspaces & Pages doesn't sync on this Mac.
  static func row(sync: SyncService, env: CommandEnvironment, app: AppState) -> TwinSettings.Row {
    TwinSettings.Row(title: VersionHistoryModel.sheetTitle, subtitle: "Your sidebar and Shelves, up to 7 days back.",
                     control: .link(value: nil, id: "sync.versions") { open(sync: sync, env: env, app: app, reload: true) },
                     unavailable: !sync.autoSync.contains(.session))
  }

  private static func open(sync: SyncService, env: CommandEnvironment, app: AppState, reload: Bool) {
    guard let sheets = TwinPreferences.sheets(for: env) else { return }
    let model = model(sync)
    if reload { Task { await model.load(sync.live) } }
    let content = TwinSettingsPage(app: app, id: "versions") {
      groups(model, sync: sync) { entry in confirm(entry, sync: sync, env: env, app: app) }
    }
    var sheet = TwinSettingsSheet(id: "versions", kind: .panel(title: VersionHistoryModel.sheetTitle, content: content, footer: nil))
    sheet.subtitle = VersionHistoryModel.sheetSubtitle
    sheets.present(sheet: sheet)
  }

  private static func confirm(_ entry: VersionHistoryEntry, sync: SyncService, env: CommandEnvironment, app: AppState) {
    guard let sheets = TwinPreferences.sheets(for: env) else { return }
    let model = model(sync)
    let context = env.context
    sheets.ask("versions.confirm", model.confirmation(entry, restore: {
      open(sync: sync, env: env, app: app, reload: false)
      Task { @MainActor in
        guard await model.restore(entry, live: sync.live) else { return }
        context.showToast(VersionHistoryModel.restoredToast(entry, clock: model.clock(entry)))
        TwinPreferences.sheets(for: env)?.closeSheet()
      }
    }, cancel: { open(sync: sync, env: env, app: app, reload: false) }))
  }

  /// The list's groups from the model: a spinner while it loads, the error with Try again, why it's empty, or a row per
  /// version with Restore (a spinner on the one being restored).
  static func groups(_ model: VersionHistoryModel, sync: SyncService, restore: @escaping (VersionHistoryEntry) -> Void) -> [TwinSettings.Group] {
    switch model.state {
    case .loading:
      return [TwinSettings.Group(title: nil, footer: nil, rows: [TwinSettings.Row(title: "", control: .spinner)])]
    case .failed(let message):
      return [TwinSettings.Group(title: nil, footer: nil, rows: [
        TwinSettings.Row(title: message, control: .button(title: "Try again", prominent: false, id: "versions.retry") {
          Task { await model.load(sync.live) }
        }, warning: true),
      ])]
    case .loaded(let entries) where entries.isEmpty:
      return [TwinSettings.Group(title: nil, footer: nil, rows: [TwinSettings.Row(title: VersionHistoryModel.empty)])]
    case .loaded(let entries):
      var groups: [TwinSettings.Group] = []
      if let error = model.restoreError {
        groups.append(TwinSettings.Group(title: nil, footer: nil, rows: [TwinSettings.Row(title: error, warning: true)]))
      }
      let rows = entries.map { entry -> TwinSettings.Row in
        var row = model.restoring == entry.id
          ? TwinSettings.Row(title: model.title(entry), subtitle: model.subtitle(entry), control: .spinner)
          : TwinSettings.Row(title: model.title(entry), subtitle: model.subtitle(entry),
                             control: .button(title: "Restore", prominent: false, id: "versions.restore.\(entry.id)") { restore(entry) })
        row.controlDisabled = model.restoring != nil
        row.frameID = "preferences.versions.row.\(entry.id)"
        return row
      }
      groups.append(TwinSettings.Group(title: nil, footer: nil, rows: rows))
      return groups
    }
  }
}
