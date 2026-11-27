import AppKit
import DewCore
import SwiftUI

/// The workspaces, in the plan's slots (they scroll past three rows).
struct WorkspaceRowStrip: View {
  let controller: WorkspaceRowController
  @Environment(AppState.self) private var app

  var body: some View {
    if controller.isVisible {
      let width = controller.rowFrame.width
      let plan = WorkspaceRowSlots.plan(app, width: width)
      let byID = WorkspaceRowSlots.byID(app)
      let numbers = WorkspaceRowSlots.numbers(app)
      let specialIDs = WorkspaceRowSlots.special(app).map(\.id)
      ZStack(alignment: .topLeading) {
        ForEach(Array(plan.cells.enumerated()), id: \.element.id) { index, cell in
          if let workspace = byID[cell.id] {
            let slot = plan.slot(cell, width: width)
            WorkspaceRowTile(controller: controller, workspace: workspace, slot: index, number: numbers[cell.id])
              .frame(width: slot.width, height: slot.height)
              .offset(x: slot.minX, y: slot.minY)
          }
        }
      }
      // From the host's top-left corner, where the slots' frames are worked out from.
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .accessibilityHidden(!controller.isInteractive)
      .onChange(of: plan, initial: true) { _, _ in controller.planChanged() }
      .onChange(of: specialIDs) { _, _ in controller.planChanged() }
    }
  }
}

/// Recessed carved glass well matching `FolderCardSlice`'s inner shadow and bottom rim light,
/// tuned lighter in Light mode so it reads as a soft inset tray inside Liquid Glass.
struct DewCarvedWell: View {
  var cornerRadius: CGFloat = WorkspaceRowSlots.specialWellRadius
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    let dark = colorScheme == .dark
    shape
      .fill(palette.frameHighlight.opacity(dark ? 0.55 : 0.40))
      .overlay {
        shape.stroke(Color.black.opacity(dark ? 0.54 : 0.08), lineWidth: 3)
          .blur(radius: 1.6)
          .offset(x: 0.6, y: 1.1)
          .mask(shape)
        shape.strokeBorder(
          LinearGradient(colors: [.white.opacity(0), .white.opacity(dark ? 0.09 : 0.60)],
                         startPoint: .center, endPoint: .bottom),
          lineWidth: 0.75)
      }
      .allowsHitTesting(false)
  }
}

/// Pinned footer inside `WorkspaceRowView.content` (below `scroll`, clipped by the drip mask, never faded by scroll)
/// holding Dew's built-in workspaces (Junk drawer, Agent hub, and External links when non-empty) inside a
/// column-locked carved well that hugs only the filled columns.
struct WorkspaceRowSpecialFooter: View {
  let controller: WorkspaceRowController
  @Environment(AppState.self) private var app

  var body: some View {
    if controller.isVisible {
      let width = controller.rowFrame.width
      let footerH = WorkspaceRowSlots.footerHeight(app)
      let byID = WorkspaceRowSlots.byID(app)
      let numbers = WorkspaceRowSlots.numbers(app)
      let cells = WorkspaceRowSlots.footerCellFrames(app, width: width)
      let well = WorkspaceRowSlots.footerWellFrame(app, width: width)
      let regularCount = WorkspaceRowSlots.regular(app).count
      ZStack(alignment: .topLeading) {
        if let well {
          DewCarvedWell()
            .frame(width: well.width, height: well.height)
            .e2eFrame("workspaceRow.specialWell")
            .offset(x: well.minX, y: well.minY)
        }
        ForEach(Array(cells.enumerated()), id: \.element.0) { idx, entry in
          if let ws = byID[entry.0] {
            let rect = entry.1
            WorkspaceRowTile(controller: controller, workspace: ws, slot: regularCount + idx,
                             number: numbers[ws.id], isPinnedFooter: true)
              .frame(width: rect.width, height: rect.height)
              .e2eFrame("workspaceRow.special.\(ws.id.uuidString)")
              .offset(x: rect.minX, y: rect.minY)
          }
        }
      }
      .frame(width: max(1, width), height: max(0, footerH), alignment: .topLeading)
      .accessibilityHidden(!controller.isInteractive)
    }
  }
}

/// Shared monochrome glyph for built-in workspaces in `WorkspaceRowTitleView` and `WorkspaceTitlePreview`
/// so the top title and swipe preview match the tile glyph.
struct WorkspaceSpecialTitleGlyph: View {
  let workspace: Workspace
  @Environment(Palette.self) private var palette

  var body: some View {
    if let glyph = SpecialWorkspaceGlyph.glyph(for: workspace) {
      SpringGlyph(design: glyph.design, open: false, size: Metrics.workspaceTitleIconSize + 4)
        .id(glyph)
        .specialWorkspaceGlyphLook(workspace, accent: palette.accent)
        .grayedOutWorkspaceIcon(workspace.isGrayedOut && !workspace.agentsNeedYou, emphasized: true)
    }
  }
}

/// A workspace in the row: the column's tile, a click goes to it, a drag moves it (regular ones), its menu, its name
/// as a tooltip below it, and its ⌘ number once the row is open.
struct WorkspaceRowTile: View {
  let controller: WorkspaceRowController
  let workspace: Workspace
  /// Its place in the row's order.
  let slot: Int
  let number: Int?
  /// True for Dew's built-in tiles in the pinned footer (always wholly in view).
  var isPinnedFooter = false
  @Environment(AppState.self) private var app

  var body: some View {
    let drag = app.sidebar.workspaceDrag
    // Numbers and tooltips only on a row that's open and still (no drag, no menu).
    let showsNumber = controller.isSettledIdle && app.sidebar.showWorkspaceNumbers
      && (isPinnedFooter || controller.fullyVisibleSlots.contains(slot))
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
        // Pointer action: workspace-drag
        .gesture(DragGesture(minimumDistance: 10).onChanged { _ in
          guard controller.isInteractive, !workspace.isSpecial else { return }
          app.dragController.beginWorkspaceDrag(workspace)
        })
    }
    .hintAnchor(.homeWorkspaceTile, of: workspace.id)
    .hintAnchor(.quickButton, when: workspace.isQuick && controller.isInteractive)
    .hintAnchor(.agentsHubButton, when: workspace.isAgents && controller.isInteractive)
    .hintAnchor(.sharedWithMeButton, when: workspace.isSharedWithMe && controller.isInteractive)
    .buttonStyle(WorkspaceRowPressStyle())
    .dewPointerStyle(.link)
    // The row says which tile the pointer is on (`hoveredTile`), not SwiftUI's hover.
    .dewToolTip(controller.isSettledIdle ? [tooltip] : [], side: .below, externalHover: controller.hoveredTile == workspace.id)
    // Pointer action: workspace-menu
    .contextMenu { WorkspaceContextMenuContent(workspace: workspace) }
    // Centred in its slot (the cell takes the click, as `tile(at:)` finds it).
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityLabel)
    .accessibilityAddTraits(workspace === app.currentWorkspace ? [.isButton, .isSelected] : .isButton)
    .accessibilityIdentifier("workspaceRow.tile.\(workspace.id.uuidString)")
  }

  private var tooltip: DewToolTip {
    return DewToolTip(workspace.displayTitle, shortcut: number.map { app.keycaps(.goToWorkspace($0 - 1)) } ?? [])
  }

  private var accessibilityLabel: String {
    var parts = [workspace.displayTitle]
    if workspace.agentsNeedYou { parts.append("an agent needs you") }
    if workspace.isAgents, !workspace.isGrayedOut { parts.append("working") }
    if workspace.showBadge, !workspace.agentsNeedYou { parts.append("unread") }
    if workspace.isPrivate { parts.append("incognito") }
    if workspace !== app.currentWorkspace && app.isShownInAnotherWindow(workspace) { parts.append("in another window") }
    return parts.joined(separator: ", ")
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
      let showsChip = lit || (isHovered && !app.sidebar.isDragging)
      shape
        .fill(showsChip ? (lit ? (palette.neutralSelection?.tile ?? palette.accentComplement.opacity(0.25)) : palette.frameHighlight) : .clear)
        // A press sinks it half a point, as a page row's key (no emboss on the selected one: 2026-11-08).
        .offset(x: pressed ? 0.5 : 0, y: pressed ? 1 : 0)
      if shownElsewhere { PressedInGlass(cornerRadius: WorkspaceRowSlots.cellRadius).allowsHitTesting(false) }
      // Every icon in the same box: an emoji, a symbol and a picture take the same room (the gaps were uneven).
      // 15 pt (2026-11-16; it was 18), the glyph, its corners and its slot with it.
      let k = WorkspaceRowSlots.iconSize / 18
      // Agents while a chat works: its glyph in the accent, lit, not only less gray.
      Group {
        if let glyph = SpecialWorkspaceGlyph.glyph(for: workspace) {
          // Dew's own workspaces draw their glyph like the All workspaces box beside them (`SpecialWorkspaceGlyph`,
          // 2026-11-24): quiet at rest, its parts springing out on hover; Agents' in the accent while a chat works.
          SpringGlyph(design: glyph.design, open: isHovered && !app.sidebar.isDragging, size: 24 * k)
            .id(glyph)
            .specialWorkspaceGlyphLook(workspace, accent: palette.accent)
            .accessibilityLabel(workspace.displayTitle)
        } else {
          SidebarIconView(icon: icon, color: workspace.isAgents && !workspace.isGrayedOut ? palette.accent : nil,
                          font: .system(size: 15 * k).weight(.medium), size: WorkspaceRowSlots.iconSize, ignoreSizeForIcons: true,
                          imageCornerRadius: 4 * k, maxGlyphWidth: 20 * k)
        }
      }
        .frame(width: 20 * k, height: 20 * k)
        .grayedOutWorkspaceIcon(workspace.isGrayedOut && !workspace.agentsNeedYou, emphasized: isSelected || isHovered)
        .scaleEffect(shownElsewhere ? 0.92 : 1)
    }
    .overlay(alignment: .topTrailing) {
      if workspace.agentsNeedYou {
        // An agent waits on the person (2026-11-17): ✋, at full strength over the gray; the hand symbol in the
        // accent, ringed in the bar's colour.
        AgentsNeedYouBadge(size: 11, ring: palette.background)
          // Over the tile's corner, not past it.
          .offset(x: 1.5, y: -1.5)
      } else if workspace.showBadge && !isSelected {
        Circle().fill(palette.accent).frame(width: 6, height: 6).offset(x: 1, y: -1)
      } else if workspace.isPrivate && workspace.icon != Workspace.incognitoIcon {
        DewImage.symbol(.incognito).font(.system(size: 7)).foregroundStyle(Color.primary.opacity(0.6)).offset(x: 2, y: -2)
      }
    }
    .opacity(isDragPlaceholder ? 0.4 : 1)
    .animationWrapper(.easeOut(duration: 0.12), value: isHovered)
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
      .dewButtonPointer()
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

/// The Agents tile's ✋, seen from any workspace while an agent needs the person: the hand symbol in the accent, ringed in
/// `ring` (the bar's colour) so it reads over the tile's corner at 1x. The ring is the glyph drawn 1.5 pt out in eight
/// directions behind it. (The Agents hub's rows file declared it; this file is its one caller here.)
private struct AgentsNeedYouBadge: View {
  var size: CGFloat = 11
  let ring: Color
  @Environment(Palette.self) private var palette

  var body: some View {
    let glyph = Image(systemName: "hand.raised.fill").font(.system(size: size, weight: .semibold))
    ZStack {
      ForEach(0..<8, id: \.self) { i in
        let angle = Double(i) * .pi / 4
        glyph.foregroundStyle(ring).offset(x: 1.5 * cos(angle), y: 1.5 * sin(angle))
      }
      glyph.foregroundStyle(palette.accent)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("An agent needs you")
  }
}
