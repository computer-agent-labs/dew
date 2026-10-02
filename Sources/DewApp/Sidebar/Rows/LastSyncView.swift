import DewCore
import SwiftUI

/// The sidebar footer's sync button (its text is
/// the tooltip): "Last save: 3 min. ago", "Saving…" with the arrows turning while syncing (upload or download),
/// "Auto-sync off", and the hover text "Click to save session to Cloud" while auto-sync is on. A click opens
/// Auto-sync preferences while auto-sync is off or signed out of Dew (it asks to sign in when turned on), else
/// syncs now.
struct LastSyncView: View {
  @Environment(AppState.self) private var app
  /// The 0.4 s "Saving…" ticks rest while the sidebar is hidden past the window's edge.
  @Environment(\.sidebarShown) private var sidebarShown

  var body: some View {
    let sync = app.backend.flatMap { $0.account.isSignedIn ? $0.sync : nil }
    let syncing = sync?.status.isSyncing == true
    TimelineView(.periodic(from: .now, by: syncing && sidebarShown ? 0.4 : 30)) { context in
      // The ellipsis grows every 0.4 s while syncing.
      let step = Int(context.date.timeIntervalSinceReferenceDate / 0.4)
      FooterButton(icon: "arrow.triangle.2.circlepath.circle.fill", tooltips: Self.tooltips(sync, now: context.date, step: step), id: "sync",
                   rotation: syncing ? Double(step % 2) * 180 : 0) {
        if let sync, !sync.autoSync.isEmpty {
          Task { await sync.syncNow() }
        } else {
          app.commandSystem?.run(.editAutoSyncPreferences)
        }
      }
    }
  }

  private static func tooltips(_ sync: SyncService?, now: Date, step: Int) -> [TopBarToolTip] {
    guard let sync else { return [TopBarToolTip("Auto-sync off")] }
    let text = SyncService.lastSyncText(status: sync.status, autoSync: sync.autoSync, hovering: false, lastSync: sync.lastSync, now: now,
                                        ellipsis: String(repeating: ".", count: step % 4))
    guard !sync.status.isSyncing, !sync.autoSync.isEmpty else { return [TopBarToolTip(text)] }
    return [TopBarToolTip(text), TopBarToolTip("Click to save session to Cloud")]
  }
}
