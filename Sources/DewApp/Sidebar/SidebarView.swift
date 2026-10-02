import AppKit
import DewCore
import SwiftUI

/// Left panel: workspace column (44 pt + 8) and tab column (applets, the workspace title, tab list with a
/// 5 pt bottom fade, footer). Drawn directly on the frame colour. The tab column lists the current workspace.
struct SidebarView: View {
  @Environment(AppState.self) private var app

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      WorkspaceListView()
        .frame(width: Metrics.workspaceTilePitch)
        .padding(.trailing, 8)
      if let workspace = app.currentWorkspace {
        TabColumnView(workspace: workspace)
          .padding(.trailing, 8)
          .padding(.bottom, 8)
      } else {
        Spacer()
      }
    }
    .padding(.leading, 8)
    .padding(.top, 1)
    .onHover { app.layout.hoveringLeftPanel = $0 }
    // The applets reach 1 pt above the frame (centred on the first workspace tile): the pointer on them is in the sidebar.
    .onGeometryChange(for: CGRect.self, of: { g in
      var frame = g.frame(in: .global)
      frame.origin.y -= 2
      frame.size.height += 2
      return frame
    }) { app.sidebar.frameInWindow = $0 }
    .onDisappear {
      app.sidebar.frameInWindow = nil
    }
  }
}

struct TabColumnView: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app

  /// From the applets to the title's pill, and from that pill to the first page's (more than between
  /// pages, which are 4 pt apart).
  static let appletsToTitle: CGFloat = 16
  static let titleToFirstPage: CGFloat = 12

  var body: some View {
    let showsApplets = app.actions.showsApplets(in: workspace)
    VStack(alignment: .leading, spacing: 0) {
      if showsApplets {
        // Centred on the first workspace tile (2026-10-01): both columns start level and an applet is taller than
        // a workspace tile (42 vs 38 pt), so the applets start 2 pt above the tile's top (1 pt above this view's frame,
        // see `SidebarView`).
        AppletsSectionView(workspace: workspace)
          .padding(.top, (Metrics.workspaceTileSize - AppletGrid.tileHeight) / 2)
          .padding(.bottom, Self.appletsToTitle)
      }
      // Back above the first page (2026-10-01), at a page row's size (its pill; the rows below are 40 pt with the
      // pill 2 pt down). Without applets it's centred on the first workspace tile, like the applets (36 pt to its 38).
      WorkspaceTitleView(workspace: workspace)
        .padding(.top, showsApplets ? 0 : (Metrics.workspaceTileSize - Metrics.tabPillHeight) / 2)
        .padding(.bottom, Self.titleToFirstPage - (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2)
      // Its pages fade out over their last 5 pt (`TabListContainerView`), above a pinned New Page row too. It reaches
      // into the column's margins (the rows stay on the column's edges), so a selected page's shadow isn't cut off.
      TabListTable(workspace: workspace)
        .padding(.horizontal, -TabListContainerView.bleed)
        .onDrop(of: [.url, .fileURL], isTargeted: nil) { providers in
          for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
              guard let url else { return }
              Task { @MainActor in app.actions.createTab(in: workspace, url: url, switchToTab: true) }
            }
          }
          return true
        }
      SidebarFooterView()
        .padding(.top, 5)
    }
  }
}

/// Workspace column: tiles (38 pt in a 44 pt pitch), "+" button, special workspaces pinned at
/// the bottom. Tiles are drag sources (reorder) and drop targets (tabs → move to workspace).
struct WorkspaceListView: View {
  @Environment(AppState.self) private var app

  var body: some View {
    let visible = app.library.visibleWorkspaces
    let regular = visible.filter { !$0.isSpecial }
    let special = visible.filter(\.isSpecial)
    let projected = app.sidebar.workspaceDrag?.projected(regular) ?? regular
    VStack(spacing: 0) {
      ScrollView(.vertical, showsIndicators: false) {
        VStack(spacing: 0) {
          ForEach(Array(projected.enumerated()), id: \.element.id) { index, ws in
            WorkspaceTileButton(workspace: ws, number: app.sidebar.showWorkspaceNumbers && index < 9 ? index + 1 : nil)
          }
          NewWorkspaceButton(hasWorkspaces: !regular.isEmpty)
            .padding(.vertical, 1)
        }
        .padding(.vertical, -3)
        .padding(.horizontal, 3)
        .animationWrapper(.easeInOut(duration: 0.1), value: projected.map(\.id))
      }
      .padding(.horizontal, -3)
      // The visible part of the scrolling column: tiles scrolled out of it keep frames inside the window (under the
      // special tiles / below the column) but can't be clicked or dropped on.
      .background(GeometryReader { g in
        Color.clear
          .onAppear { app.sidebar.dropFrames.workspaceListViewport = g.frame(in: .global) }
          .onChange(of: g.frame(in: .global)) { _, f in app.sidebar.dropFrames.workspaceListViewport = f }
      })
      Spacer(minLength: 0)
      VStack(spacing: 0) {
        ForEach(special) { ws in
          WorkspaceTileButton(workspace: ws, number: nil, inScrollingList: false)
        }
      }
    }
    .padding(.bottom, 7)
  }
}

/// A tile + its interactions: click → go to workspace, drag → reorder, tab drop target, context menu.
struct WorkspaceTileButton: View {
  let workspace: Workspace
  let number: Int?
  /// Regular tiles scroll with the column (their frames are clipped to its viewport); special tiles are pinned.
  var inScrollingList = true
  @Environment(AppState.self) private var app

  var body: some View {
    let drag = app.sidebar.workspaceDrag
    let isDropTarget = workspace.liveState.isTabDropTarget
    Button {
      app.actions.goToWorkspace(workspace)
    } label: {
      WorkspaceTileView(workspace: workspace,
                        isSelected: workspace === app.currentWorkspace,
                        isDropTarget: isDropTarget,
                        isDragPlaceholder: drag?.draggingWorkspace === workspace,
                        number: number)
        .frame(width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 10).onChanged { _ in
          guard !workspace.isSpecial else { return }
          app.dragController.beginWorkspaceDrag(workspace)
        })
    }
    .buttonStyle(BouncyButtonStyle.workspace)
    // The pointing hand on every tile: a click on the current one still acts (closes the right panel without a side
    // page, clears the badge).
    .pointerStyle(.link)
    .padding(3)
    .modifier(OptionalHelp(text: tooltip))
    .contextMenu { WorkspaceContextMenuContent(workspace: workspace) }
    .background(GeometryReader { g in
      Color.clear
        .onAppear { register(g.frame(in: .global)) }
        .onChange(of: g.frame(in: .global)) { _, f in register(f) }
    })
    .onDisappear {
      app.sidebar.dropFrames.workspaces[workspace.id] = nil
      app.sidebar.dropFrames.scrollingWorkspaceIDs.remove(workspace.id)
    }
  }

  private func register(_ frame: CGRect) {
    app.sidebar.dropFrames.workspaces[workspace.id] = frame.insetBy(dx: 3, dy: 3)
    if inScrollingList { app.sidebar.dropFrames.scrollingWorkspaceIDs.insert(workspace.id) }
  }

  private var tooltip: String {
    var s = workspace.displayTitle
    if let number { s += "  ⌘\(number)" }
    return s
  }
}

/// `.help` only when there is a text.
private struct OptionalHelp: ViewModifier {
  let text: String?
  func body(content: Content) -> some View {
    if let text { content.help(text) } else { content }
  }
}

struct NewWorkspaceButton: View {
  let hasWorkspaces: Bool
  @Environment(AppState.self) private var app

  var body: some View {
    let highlighted = app.sidebar.tabDrag?.hoveredTarget == .newWorkspaceButton
    Button {
      app.actions.createWorkspace(title: "", icon: "", editTitle: true)
    } label: {
      WorkspaceCreateButtonView(isHighlighted: highlighted, hasWorkspaces: hasWorkspaces)
        .frame(width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize)
    }
    .buttonStyle(BouncyButtonStyle.workspace)
    .pointerStyle(.link)
    .padding(3)
    .help("New workspace ⌘N")
    .background(GeometryReader { g in
      Color.clear
        .onAppear { app.sidebar.dropFrames.newWorkspaceButton = g.frame(in: .global).insetBy(dx: 3, dy: 3) }
        .onChange(of: g.frame(in: .global)) { _, f in app.sidebar.dropFrames.newWorkspaceButton = f.insetBy(dx: 3, dy: 3) }
    })
  }
}

/// Workspace tile / header context menu.
struct WorkspaceContextMenuContent: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app

  var body: some View {
    if workspace.isQuick {
      // Quick's name, icon and settings are Dew's, and it's never archived or deleted.
      Text(workspace.titleWithIcon())
      Divider()
      Button("Organize…") { AppExtras.appChat?.organize(workspace, in: app) }
        .disabled(AppExtras.appChat?.canOrganize(workspace, in: app) != true)
      Button("Clear") { app.actions.confirmClearWorkspace(workspace) }
        .disabled(workspace.tabs.allSatisfy(\.locked))
    } else {
      settings
    }
  }

  @ViewBuilder private var settings: some View {
    Text("Settings for \(workspace.titleWithIcon())")
    Divider()
    Button("Rename") { app.actions.goToWorkspace(workspace); workspace.liveState.editingAttribute = .title }
    Button("Change Icon") { app.actions.goToWorkspace(workspace); workspace.liveState.editingAttribute = .icon }
    Button("More Settings…") { app.actions.goToWorkspace(workspace); workspace.liveState.editingAttribute = .settings }
    Divider()
    Button("Clean up") { app.actions.confirmClearWorkspace(workspace) }
      .disabled(workspace.tabs.allSatisfy(\.locked))
    if workspace.closesWhenEmpty {
      Button("Delete") { app.actions.deleteWorkspace(workspace) }.disabled(workspace.isSpecial)
    } else {
      Button("Archive") { app.actions.archiveWorkspace(workspace) }.disabled(workspace.isSpecial)
    }
  }
}

/// Placeholder overlay (drag visuals live in the floating preview panel and in the rows themselves).
struct SidebarDragOverlay: View {
  let geometry: ShellGeometry
  var body: some View { EmptyView() }
}
