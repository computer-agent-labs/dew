import AppKit
import DewCore
import SwiftUI

/// The workspace row's icons (`WorkspaceRowView` hosts them; Core Animation moves them), sized as a page row: 36 pt
/// slots, every icon in the same 28 pt cell (an emoji and a picture take the same room, so the gaps are even). `WorkspaceGridPlan` places them (2026-11-09/10): one line while everything fits, then the workspaces in
/// balanced rows beside the anchored block's column (the special workspaces, then "+"), the workspaces scrolling past
/// three rows. Their places are the plan's slots, so their drop frames are worked out natively rather than reported by
/// SwiftUI.
enum WorkspaceRowSlots {
  /// A tile's own width in its slot (the slot is `WorkspaceGridPlan.pitch(width:)` wide, never less).
  static let pitch: CGFloat = WorkspaceGridPlan.minimumPitch
  /// A slot's height: a page row's pill.
  static let height: CGFloat = WorkspaceGridPlan.slotHeight
  /// The cell: the selected workspace's chip, the hover's, the drop target's.
  static let cell: CGFloat = 28
  /// From a slot's edges to its cell.
  static let insetX: CGFloat = (pitch - cell) / 2
  static let insetY: CGFloat = (height - cell) / 2
  /// The row's 10 pt corners minus the 4 pt above the cell: concentric.
  static let cellRadius: CGFloat = Metrics.tabRowCornerRadius - insetY

  /// The regular workspaces in the row's order (a dragged tile at its projected place).
  @MainActor static func regular(_ app: AppState) -> [Workspace] {
    let regular = app.library.visibleWorkspaces.filter { !$0.isSpecial }
    return app.sidebar.workspaceDrag?.projected(regular) ?? regular
  }

  @MainActor static func special(_ app: AppState) -> [Workspace] {
    app.library.visibleWorkspaces.filter(\.isSpecial)
  }

  /// Where the tiles go across `width` (`WorkspaceGridPlan`).
  @MainActor static func plan(_ app: AppState, width: CGFloat) -> WorkspaceGridPlan {
    WorkspaceGridPlan(regular: regular(app).map(\.id), special: special(app).map(\.id), create: true,
                      across: WorkspaceGridPlan.across(width: width))
  }

  @MainActor static func byID(_ app: AppState) -> [UUID: Workspace] {
    Dictionary(app.library.visibleWorkspaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
  }

  /// ⌘1…⌘9 go to the first nine visible workspaces, specials included (`BrowserActions.goToWorkspace(number:)`).
  @MainActor static func numbers(_ app: AppState) -> [UUID: Int] {
    var out: [UUID: Int] = [:]
    for (i, ws) in app.library.visibleWorkspaces.prefix(9).enumerated() { out[ws.id] = i + 1 }
    return out
  }
}

/// The scrolling part: the regular workspaces (and a special one waiting to join the block), in the plan's slots.
struct WorkspaceRowStrip: View {
  let controller: WorkspaceRowController
  @Environment(AppState.self) private var app

  var body: some View {
    let width = controller.rowFrame.width
    let plan = WorkspaceRowSlots.plan(app, width: width)
    let byID = WorkspaceRowSlots.byID(app)
    let numbers = WorkspaceRowSlots.numbers(app)
    ZStack(alignment: .topLeading) {
      ForEach(Array(plan.flow.enumerated()), id: \.element.item) { index, cell in
        if case .workspace(let id) = cell.item, let workspace = byID[id] {
          let slot = plan.flowSlot(cell, width: width)
          WorkspaceRowTile(controller: controller, workspace: workspace, slot: index, number: numbers[id])
            .frame(width: slot.width, height: slot.height)
            .offset(x: slot.minX, y: slot.minY)
        }
      }
    }
    // From the host's top-left corner, where the slots' frames are worked out from.
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .accessibilityHidden(!controller.isInteractive)
    .onChange(of: plan, initial: true) { _, _ in controller.planChanged() }
  }
}

/// The anchored block: the special workspaces (Shared with me), then "+"; the row's right end in one line, a column
/// beside the workspaces' rows otherwise.
struct WorkspaceRowPinned: View {
  let controller: WorkspaceRowController
  @Environment(AppState.self) private var app

  var body: some View {
    let width = controller.rowFrame.width
    let plan = WorkspaceRowSlots.plan(app, width: width)
    let byID = WorkspaceRowSlots.byID(app)
    let numbers = WorkspaceRowSlots.numbers(app)
    ZStack(alignment: .topLeading) {
      ForEach(plan.block, id: \.item) { cell in
        let slot = plan.blockSlot(cell, width: width)
        Group {
          switch cell.item {
          case .workspace(let id):
            if let workspace = byID[id] { WorkspaceRowTile(controller: controller, workspace: workspace, slot: nil, number: numbers[id]) }
          case .create:
            WorkspaceRowCreateTile(controller: controller)
          }
        }
        .frame(width: slot.width, height: slot.height)
        .offset(x: slot.minX, y: slot.minY)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .accessibilityHidden(!controller.isInteractive)
  }
}

/// A workspace in the row: the column's tile, a click goes to it, a drag moves it (regular ones), its menu, its name
/// as a tooltip below it, and its ⌘ number once the row is open.
struct WorkspaceRowTile: View {
  let controller: WorkspaceRowController
  let workspace: Workspace
  /// Its place in the scrolling part's order (nil: in the block).
  let slot: Int?
  let number: Int?
  @Environment(AppState.self) private var app

  var body: some View {
    let drag = app.sidebar.workspaceDrag
    // Numbers and tooltips only on a row that's open and still (no drag, no menu).
    let showsNumber = controller.isSettledIdle && app.sidebar.showWorkspaceNumbers
      && (slot.map { controller.fullyVisibleSlots.contains($0) } ?? true)
    Button {
      guard controller.isInteractive else { return }
      controller.picked(workspace)
    } label: {
      WorkspaceRowIcon(workspace: workspace,
                       isSelected: workspace === app.currentWorkspace,
                       isHovered: controller.hoveredTile == workspace.id,
                       isDropTarget: workspace.liveState.isTabDropTarget,
                       isDragPlaceholder: drag?.draggingWorkspace === workspace)
        .frame(width: WorkspaceRowSlots.cell, height: WorkspaceRowSlots.cell)
        // Its number, not the tile's own (that one fades and scales in, out of step with the row's opening): only once the
        // row is open, and only on a tile wholly in view.
        .overlay(alignment: .bottomTrailing) {
          if showsNumber, let number { ShortcutNumberBadge(number: number).scaleEffect(0.8).offset(x: 6, y: 5) }
        }
        // ← → on a pinned row: a ring on the tile Return goes to.
        .overlay {
          if controller.keyboardFocus == workspace.id {
            RoundedRectangle(cornerRadius: WorkspaceRowSlots.cellRadius + 2, style: .continuous)
              .strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 2)
              .padding(-2)
              .allowsHitTesting(false)
          }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 10).onChanged { _ in
          guard controller.isInteractive, !workspace.isSpecial else { return }
          app.dragController.beginWorkspaceDrag(workspace)
        })
    }
    .buttonStyle(WorkspaceRowPressStyle())
    .dewPointerStyle(.link)
    // The row says which tile the pointer is on (`hoveredTile`), not SwiftUI's hover.
    .topBarToolTip(controller.isSettledIdle ? [tooltip] : [], externalHover: controller.hoveredTile == workspace.id, placement: .below)
    .contextMenu { WorkspaceContextMenuContent(workspace: workspace) }
    .frame(width: WorkspaceRowSlots.pitch, height: WorkspaceRowSlots.height)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityAddTraits(workspace === app.currentWorkspace ? [.isButton, .isSelected] : .isButton)
    .accessibilityIdentifier("workspaceRow.tile.\(workspace.id.uuidString)")
  }

  private var tooltip: TopBarToolTip {
    return TopBarToolTip(workspace.displayTitle, shortcut: number.map { app.keycaps(.goToWorkspace($0 - 1)) } ?? [])
  }

  private var accessibilityLabel: String {
    var parts = [workspace.displayTitle]
    if workspace.showBadge { parts.append("unread") }
    if workspace.isPrivate { parts.append("incognito") }
    if workspace !== app.currentWorkspace && app.isShownInAnotherWindow(workspace) { parts.append("in another window") }
    return parts.joined(separator: ", ")
  }
}

/// "+": a new workspace (a page dropped on it starts one with that page).
struct WorkspaceRowCreateTile: View {
  let controller: WorkspaceRowController
  @Environment(AppState.self) private var app

  var body: some View {
    let highlighted = app.sidebar.tabDrag?.hoveredTarget == .newWorkspaceButton
    Button {
      guard controller.isInteractive else { return }
      controller.dismiss()
      app.actions.createWorkspace(title: "", icon: "", editTitle: true)
    } label: {
      WorkspaceRowCreateIcon(isHighlighted: highlighted, isHovered: controller.hoveredTile == WorkspaceRowController.createFocusID)
        .frame(width: WorkspaceRowSlots.cell, height: WorkspaceRowSlots.cell)
        // Its whole chip, clear at rest, takes the click (not only the "+").
        .contentShape(Rectangle())
        .overlay {
          if controller.keyboardFocus == WorkspaceRowController.createFocusID {
            RoundedRectangle(cornerRadius: WorkspaceRowSlots.cellRadius + 2, style: .continuous)
              .strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 2)
              .padding(-2)
              .allowsHitTesting(false)
          }
        }
    }
    .buttonStyle(WorkspaceRowPressStyle())
    .dewPointerStyle(.link)
    .topBarToolTip(controller.isSettledIdle ? [TopBarToolTip("New workspace", shortcut: app.keycaps(.createWorkspace))] : [],
                   externalHover: controller.hoveredTile == WorkspaceRowController.createFocusID, placement: .below)
    .frame(width: WorkspaceRowSlots.pitch, height: WorkspaceRowSlots.height)
    .accessibilityLabel("New workspace")
    .accessibilityIdentifier("workspaceRow.create")
  }
}

/// A workspace in the row: its icon in a 28 pt cell; the current one on a chip of the workspace tiles' selected colour,
/// a hovered one on the frame's hover chip, a page's drop target lit, a dot when it has something new, the bolt or hat
/// and glasses in its corner, pressed in when another window shows it.
struct WorkspaceRowIcon: View {
  let workspace: Workspace
  let isSelected: Bool
  /// The pointer is on it (`WorkspaceRowController.hoveredTile`).
  var isHovered = false
  let isDropTarget: Bool
  let isDragPlaceholder: Bool
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.workspaceRowPressed) private var workspaceRowPressed

  private var shownElsewhere: Bool { !isSelected && app.isShownInAnotherWindow(workspace) }
  private var icon: WorkspaceIcon { workspace.workspaceIcon }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: WorkspaceRowSlots.cellRadius, style: .continuous)
    let lit = isSelected || isDropTarget || isDragPlaceholder
    let pressed = workspaceRowPressed
    ZStack {
      shape
        .fill(lit ? (palette.neutralSelection?.tile ?? palette.accentComplement.opacity(0.25)) : palette.frameHighlight)
        .opacity(lit || isHovered && !app.sidebar.isDragging ? 1 : 0)
        // A press sinks it half a point, as a page row's key (no emboss on the selected one: 2026-11-08).
        .offset(x: pressed ? 0.5 : 0, y: pressed ? 1 : 0)
      if shownElsewhere { PressedInGlass(cornerRadius: WorkspaceRowSlots.cellRadius).allowsHitTesting(false) }
      // Every icon in the same 18 pt box: an emoji, a symbol and a picture take the same room (the gaps were uneven).
      SidebarIconView(icon: icon, color: nil,
                      font: .system(size: 15).weight(.medium), size: 18, ignoreSizeForIcons: true, imageCornerRadius: 4,
                      maxGlyphWidth: 20)
        .frame(width: 20, height: 20)
        // A workspace that's always there (Quick), while it's empty: grayed out (2026-11-16), a little less while
        // it's the one shown or under the pointer.
        .saturation(workspace.isGrayedOut ? 0 : 1)
        .opacity(workspace.isGrayedOut ? (isSelected || isHovered ? 0.7 : 0.45) : 1)
        .scaleEffect(shownElsewhere ? 0.92 : 1)
    }
    .overlay(alignment: .topTrailing) {
      if workspace.showBadge && !isSelected {
        Circle().fill(palette.accent).frame(width: 6, height: 6).offset(x: 1, y: -1)
      } else if workspace.isPrivate && workspace.icon != Workspace.incognitoIcon {
        DewImage.symbol(.incognito).font(.system(size: 7)).foregroundStyle(Color.primary.opacity(0.6)).offset(x: 2, y: -2)
      }
    }
    .opacity(isDragPlaceholder ? 0.4 : 1)
    .animationWrapper(.easeOut(duration: 0.12), value: isHovered)
  }
}

/// The row's "+": a new workspace (or, dragged onto, one with that page).
struct WorkspaceRowCreateIcon: View {
  let isHighlighted: Bool
  /// The pointer is on it (`WorkspaceRowController.hoveredTile`).
  var isHovered = false
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let on = isHighlighted || isHovered && !app.sidebar.isDragging
    ZStack {
      RoundedRectangle(cornerRadius: WorkspaceRowSlots.cellRadius, style: .continuous)
        .fill(palette.frameHighlight).opacity(on ? 1 : 0)
      Image(systemName: "plus").font(.system(size: 13, weight: on ? .semibold : .medium))
        .foregroundStyle(on ? palette.accentComplement : Color.secondary)
    }
    .animationWrapper(.easeOut(duration: 0.12), value: on)
  }
}

private struct WorkspaceRowPressedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
  /// The row's icon is held down (`WorkspaceRowPressStyle`).
  var workspaceRowPressed: Bool {
    get { self[WorkspaceRowPressedKey.self] }
    set { self[WorkspaceRowPressedKey.self] = newValue }
  }
}

/// A press in the row works like a page row's (`TabRowView`, "a mechanical keyboard key"): the chip goes flat and sinks
/// half a point, held at least 90 ms so a trackpad tap shows it too, and springs back (0.22 s, 0.82).
struct WorkspaceRowPressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    PressBody(configuration: configuration)
  }

  private struct PressBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var pressed = false
    @State private var since = Date.distantPast

    var body: some View {
      configuration.label
        .environment(\.workspaceRowPressed, pressed)
        .animationWrapper(.spring(response: 0.22, dampingFraction: 0.82), value: pressed)
        .onChange(of: configuration.isPressed) { _, down in
          if down {
            since = Date()
            pressed = true
          } else {
            let wait = max(0, 0.09 - Date().timeIntervalSince(since))
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { pressed = false }
          }
        }
    }
  }
}
