import AppKit
import DewCore
import SwiftUI

/// Holding ⌘ alone for 0.8 s shows workspace number badges (`TimestampedModifierFlags`); when the
/// sidebar is hidden the floating workspace switcher HUD appears instead. A workspace switch
/// while the sidebar is hidden flashes the HUD (0.1 s → hidden after 0.6 s).
@MainActor
final class CommandHoldMonitor {
  unowned let app: AppState
  private var monitor: Any?
  private var holdTask: Task<Void, Never>?

  init(app: AppState) { self.app = app }

  func install() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
      nonisolated(unsafe) let e = event
      MainActor.assumeIsolated { self?.handle(e) }
      return event
    }
  }

  private func handle(_ event: NSEvent) {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function, .numericPad])
    if event.type == .keyDown || flags != .command {
      holdTask?.cancel()
      holdTask = nil
      if app.sidebar.showWorkspaceNumbers && (event.type != .keyDown || flags != .command) {
        app.sidebar.showWorkspaceNumbers = false
      }
      return
    }
    guard holdTask == nil, !app.sidebar.showWorkspaceNumbers else { return }
    holdTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
      self?.app.sidebar.showWorkspaceNumbers = true
      self?.holdTask = nil
    }
  }
}

/// Vertical list of workspace tiles at the left-centre (≤ 370 pt, r8, triple shadow), sliding in from −50 pt.
struct WorkspaceSwitcherHUD: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let visible = !app.layout.showLeftPanel && (app.sidebar.showWorkspaceNumbers || app.sidebar.flashWorkspaceSwitcher)
    ZStack(alignment: .leading) {
      if visible {
        ScrollView(.vertical, showsIndicators: false) {
          VStack(spacing: 5) {
            ForEach(Array(app.library.visibleWorkspaces.enumerated()), id: \.element.id) { index, ws in
              Button { app.actions.goToWorkspace(ws) } label: {
                WorkspaceTileView(workspace: ws, isSelected: ws === app.currentWorkspace, isDropTarget: false,
                                  isDragPlaceholder: false, number: app.sidebar.showWorkspaceNumbers && index < 9 ? index + 1 : nil)
                  .frame(width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize)
              }
              .buttonStyle(BouncyButtonStyle.workspace)
              .pointerStyle(.link)
              .help(ws.displayTitle)
            }
          }
          .padding(8)
        }
        .frame(maxHeight: 370)
        .fixedSize(horizontal: true, vertical: true)
        .background(RoundedRectangle(cornerRadius: 8, style: .circular).fill(palette.background))
        .shadow(color: .black.opacity(0.05), radius: 48, y: 15)
        .shadow(color: .black.opacity(0.06), radius: 15, y: 10)
        .shadow(color: .black.opacity(0.32), radius: 3, y: 3)
        .padding(.leading, 8)
        .transition(.offset(x: -50).combined(with: .opacity))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .animationWrapper(.interactiveSpring(response: 0.2), value: visible)
  }
}
