import AppKit
import DewCore
import SwiftUI
import os

// SwiftUI's side of WorkspaceRowController (WorkspaceRowController.swift): kept apart so the AppKit twin
// compiles the rest without SwiftUI.

/// The sidebar's coordinate space the workspace title and the row lay out in (nonisolated, for geometry closures).
enum WorkspaceRowSpace {
  static let name = "workspaceRow.sidebar"
  static var space: CoordinateSpace { .named(name) }
}
