import SwiftUI

/// Settings › Account › Sync's row: opens the list over Settings (every drill-in is a sheet, design rule K14). Here, beside "Sync
/// now", because it's what sync keeps (design rule K20). Unavailable while Workspaces & Pages doesn't sync on this Mac: a restore
/// wouldn't come back to it.
struct VersionHistoryRow: View {
  let env: CommandEnvironment
  let sync: SyncService
  @Environment(\.settingsSheets) private var sheets
  @State private var model = VersionHistoryModel()

  var body: some View {
    SettingsLinkRow(VersionHistoryModel.sheetTitle, subtitle: "Your sidebar and Shelves, up to 7 days back.", id: "sync.versions") {
      open(reload: true)
    }
    .settingsUnavailable(!sync.autoSync.contains(.session))
  }

  private func open(reload: Bool) {
    guard let sheets else { return }
    let model = model
    let live = sync.live
    if reload { Task { await model.load(live) } }
    sheets.present(.panel(id: "versions", title: VersionHistoryModel.sheetTitle, subtitle: VersionHistoryModel.sheetSubtitle) {
      VersionHistoryList(model: model, reload: { Task { await model.load(live) } }) { entry in confirm(entry) }
    })
  }

  /// The question replaces the list (one sheet at a time); Cancel brings the list back as it was.
  private func confirm(_ entry: VersionHistoryEntry) {
    guard let sheets else { return }
    let model = model
    let live = sync.live
    let context = env.context
    sheets.ask("versions.confirm", model.confirmation(entry, restore: {
      open(reload: false)
      Task { @MainActor in
        guard await model.restore(entry, live: live) else { return }
        context.showToast(VersionHistoryModel.restoredToast(entry, clock: model.clock(entry)))
        sheets.close()
      }
    }, cancel: { open(reload: false) }))
  }
}

/// The list: one row per version ("3:25 PM · 5 minutes ago", "6 workspaces, 52 pages") with Restore.
struct VersionHistoryList: View {
  let model: VersionHistoryModel
  let reload: () -> Void
  let restore: (VersionHistoryEntry) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      switch model.state {
      case .loading:
        ProgressView().controlSize(.small)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      case .failed(let message):
        failure(message, retry: reload)
      case .loaded(let entries) where entries.isEmpty:
        Text(VersionHistoryModel.empty)
          .font(SettingsMetrics.titleFont)
          .foregroundColor(SettingsMetrics.secondaryText)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .accessibilityIdentifier("preferences.versions.empty")
      case .loaded(let entries):
        if let error = model.restoreError { failure(error, retry: nil) }
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
              if index > 0 { SettingsHairline() }
              row(entry)
            }
          }
          .padding(1)
        }
        .frame(maxHeight: .infinity)
        .settingsCard()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .accessibilityIdentifier("preferences.versions")
  }

  private func row(_ entry: VersionHistoryEntry) -> some View {
    SettingsRow(model.title(entry), subtitle: model.subtitle(entry)) {
      if model.restoring == entry.id {
        ProgressView().controlSize(.small)
      } else {
        SettingsButton("Restore", id: "versions.restore.\(entry.id)") { restore(entry) }
          .disabled(model.restoring != nil)
      }
    }
    .accessibilityIdentifier("preferences.versions.row.\(entry.id)")
    .e2eFrame("preferences.versions.row.\(entry.id)")
  }

  /// One line in the failure colour, with the step that fixes it (design rule W9).
  private func failure(_ message: String, retry: (() -> Void)?) -> some View {
    HStack(spacing: 8) {
      Text(message)
        .font(SettingsMetrics.titleFont)
        .foregroundColor(.alert)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      if let retry { SettingsButton("Try again", id: "versions.retry", action: retry) }
    }
    .settingsRowPadding()
    .accessibilityIdentifier("preferences.versions.error")
  }
}
