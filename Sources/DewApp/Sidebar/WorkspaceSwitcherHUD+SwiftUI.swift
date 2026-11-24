import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of WorkspaceSwitcherHUD (WorkspaceSwitcherHUD.swift): kept apart so the AppKit twin
// compiles the rest without SwiftUI.

/// Vertical list of workspace tiles at the left-centre (≤ 370 pt, the page cards' radius, triple shadow), sliding in from −50 pt;
/// at the right-centre, from +50 pt, with the sidebar on the right (the side its tiles are on).
struct WorkspaceSwitcherHUD: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  /// It floats 8 pt in from the window's edge: rounded like the page cards (11 pt in macOS 26's 16 pt window).
  private var cornerRadius: CGFloat { ShellGeometry.cardCornerRadius(windowCornerRadius: app.layout.windowCornerRadius) }

  var body: some View {
    // The workspace row shows workspaces itself (the real sidebar slides in instead).
    let visible = !app.workspaceRow.isOn && !app.layout.showLeftPanel
      && (app.sidebar.showWorkspaceNumbers || app.sidebar.flashWorkspaceSwitcher)
    let onRight = app.layout.sidebarOnRight
    ZStack(alignment: onRight ? .trailing : .leading) {
      if visible {
        ScrollView(.vertical, showsIndicators: false) {
          VStack(spacing: 5) {
            ForEach(Array(app.drawnWorkspaces.enumerated()), id: \.element.id) { index, ws in
              Button { app.pickWorkspace(ws) } label: {
                WorkspaceTileView(workspace: ws, isSelected: ws === app.currentWorkspace, isDropTarget: false,
                                  isDragPlaceholder: false, number: app.sidebar.showWorkspaceNumbers && index < 9 ? index + 1 : nil)
                  .frame(width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize)
              }
              .buttonStyle(BouncyButtonStyle.workspace)
              // Named for VoiceOver as the sidebar's tiles are (Dew's own draw a glyph, not an emoji to read).
              .accessibilityLabel(ws.displayTitle)
              .dewPointerStyle(.link)
              .dewToolTip(ws.displayTitle, shortcut: index < 9 ? app.keycaps(.goToWorkspace(index)) : [], side: onRight ? .leading : .trailing)
            }
          }
          .padding(8)
        }
        .frame(maxHeight: 370)
        .fixedSize(horizontal: true, vertical: true)
        .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(palette.background))
        .shadow(color: .black.opacity(0.05), radius: 48, y: 15)
        .shadow(color: .black.opacity(0.06), radius: 15, y: 10)
        .shadow(color: .black.opacity(0.32), radius: 3, y: 3)
        .padding(onRight ? .trailing : .leading, 8)
        .transition(.offset(x: onRight ? 50 : -50).combined(with: .opacity))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: onRight ? .trailing : .leading)
    .allowsHitTesting(visible)
    .animationWrapper(.interactiveSpring(response: 0.2), value: visible)
  }
}
