import AppKit

/// The two buttons in the sidebar's bottom corners with the workspace row on (All workspaces, the "+" with its create
/// menu): a quarter bigger than the row's 28 pt cells (2026-11-15), their chips' corners with them.
/// (Sidebar/SidebarView.swift's `SidebarCornerButton`, under today's name: the E2E suite UISidebarCreateMenuTests.swift
/// checks the corners' size by it.)
enum SidebarCornerButton {
  static let scale: CGFloat = 1.25
  static let cell: CGFloat = WorkspaceRowSlots.cell * scale
  static let radius: CGFloat = WorkspaceRowSlots.cellRadius * scale
}
