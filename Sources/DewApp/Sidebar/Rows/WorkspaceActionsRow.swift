import DewCore
import SwiftUI

/// The workspace's hairline (Arc's setup): Tidy's broom and Clear side by side at its right end,
/// Clear's hover pill ending on the page pills' edge. It took the top bar's tornado (Clean up) and the title row's Tidy.
/// The line gives way first on a narrow sidebar: the pair keeps its size, and under 24 pt the line goes. While Tidy works
/// the line is an oscilloscope's trace (`TidyWaveLine`) and the broom sweeps (`TidyBroomButton`).
///
/// A row of the page list since 2026-11-11 (`SidebarRow.Kind.actions`; it was a view above the list): the Locked
/// section is above it, the New Page button and the rest under it, and Tidy and Clear act only on what's under it
/// (`LockedSection`). With pages above it, it starts with a lock: the place says they're locked, their rows carry no
/// lock. While a page is dragged it says "Drop above to lock" under the drop area (`LockDropAreaView`), and takes the
/// page too: the Locked section's end (`SidebarDropTarget.lockedSection`).
struct WorkspaceActionsRow: View {
  let workspace: Workspace
  /// The list's first row, right under the workspace's title (no Locked section above it).
  var atTop = true
  @Environment(AppState.self) private var app

  /// The hairline's own height; the title above keeps 10 pt from it (the line 21 pt under its pill).
  static let height: CGFloat = 22
  /// Under it to the first row's pill, with that row's own 2 pt: Clear's hover pill as far from the New Page button's
  /// as the title's is from the row (`TabColumnView.actionsToFirstPage`).
  static let roomBelow: CGFloat = TabColumnView.actionsToFirstPage - (Metrics.tabRowPitch - Metrics.tabPillHeight) / 2
  /// The row in the list: as the first row it starts right under the title's 10 pt; under the Locked section it keeps
  /// the same room above as below, so the last locked page is as far from the line as the New Page button.
  static func rowHeight(atTop: Bool) -> CGFloat { (atTop ? 0 : roomBelow) + height + roomBelow }

  var body: some View {
    let drag = app.sidebar.tabDrag
    Group {
      // (Not for what's above the line already: the list has no "Drop here to lock" for it.)
      // (Not in Quick: nothing is locked there.)
      if let drag, app.preferences.lockedSectionEnabled, !workspace.isQuick,
         !SidebarRowsBuilder.startsAboveHairline(drag) {
        LockDropHint(isTargeted: drag.hoveredTarget == .lockedSection)
      } else {
        let above = app.preferences.lockedSectionEnabled && LockedSection.isShown(in: workspace)
        HStack(spacing: 0) {
          if above { LockLineMark().padding(.leading, 7) }
          TidyWaveLine(workspace: workspace)
            .padding(.leading, above ? 6 : 7)
            .padding(.trailing, 8)
          HStack(spacing: 4) {
            TidyBroomButton(workspace: workspace)
            ClearWorkspaceButton(workspace: workspace)
          }
          .fixedSize()
          .layoutPriority(1)
          .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(app.sidebar.actionsButtonsWidth - width) > 0.5 { app.sidebar.actionsButtonsWidth = width }
          }
        }
        .padding(.leading, Metrics.tabContentInset - 7)
        .padding(.trailing, Metrics.tabContentInset - 10)
      }
    }
    .frame(height: Self.height)
    .dewToolTipLane()
    // (The hairline's own 22 pt, without the row's room above and below.)
    .uiAnchor("sidebar.workspaceActions")
    .padding(.top, atTop ? 0 : Self.roomBelow)
    .padding(.bottom, Self.roomBelow)
    .accessibilityElement(children: .contain)
    // (Unnamed with Classic sidebar on, as before the Locked section.)
    .accessibilityLabel(app.preferences.lockedSectionEnabled ? "Locked pages are above this line" : "")
  }
}

/// The lock a line starts with while pages are above it: they're locked. As big and as dark as the broom and Clear on
/// the line, in a favicon's box so it lines up with the pages' icons; pointed at, it says what it means.
struct LockLineMark: View {
  static let tip = "Pages above this line are locked. Done and Clear leave them."
  var ink = Color.primary.opacity(0.65)
  /// Main's line, which the workspace row's panel can cover (the Side section's never is).
  var coverable = true
  @Environment(AppState.self) private var app

  var body: some View {
    Image(systemName: "lock.fill").font(.system(size: 11, weight: .medium)).foregroundColor(ink)
      .frame(width: Metrics.faviconSize, height: WorkspaceActionsRow.height)
      .contentShape(Rectangle())
      // (Not under the workspace row's panel, as Tidy and Clear.)
      .dewToolTip(coverable && app.workspaceRow.coversActionsRow ? [] : [DewToolTip(Self.tip)], side: .trailing)
      .accessibilityHidden(true)
      .e2eFrame(coverable ? "sidebar.lockLineMark" : "sidebar.sideLockLineMark")
  }
}

/// The Side section's line: under its locked pages, above its New Side Page button, starting with the lock as Main's.
/// While a page is dragged it's where to drop it to lock it there: lit in the Side section's colour while it's the
/// target (`SidebarDropTarget.sideLockedSection`).
struct SideLockLine: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  /// As Main's hairline under its Locked section.
  static var rowHeight: CGFloat { WorkspaceActionsRow.rowHeight(atTop: false) }

  var body: some View {
    let drag = app.sidebar.tabDrag
    let targeted = drag?.hoveredTarget == .sideLockedSection
    HStack(spacing: 6) {
      LockLineMark(ink: targeted ? palette.accentAlt : Color.primary.opacity(0.65), coverable: false)
      Rectangle().fill(targeted ? palette.accentAlt.opacity(0.6) : Color.primary.opacity(0.14)).frame(height: targeted ? 1.5 : 0.5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      if drag != nil {
        Text("Drop to lock").font(.system(size: 12, weight: .medium)).lineLimit(1)
          .foregroundColor(targeted ? palette.accentAlt : Color.primary.opacity(0.5))
          .fixedSize()
      }
    }
    .padding(.leading, Metrics.tabContentInset)
    .padding(.trailing, Metrics.tabContentInset - 3)
    .frame(height: WorkspaceActionsRow.height)
    .dewToolTipLane()
    .background(palette.accentAlt.opacity(targeted ? 0.12 : 0))
    .smoothCornerRadius(7)
    .animationWrapper(.easeInOut(duration: 0.12), value: targeted)
    .e2eFrame("sidebar.sideLockLine")
    .padding(.vertical, WorkspaceActionsRow.roomBelow)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Locked side pages are above this line")
  }
}

/// The hairline's row while a page is dragged: "Drop above to lock" at the line's end, under the drop area
/// (`LockDropAreaView`), in the accent while the page is on either (it lands at the Locked section's end, locked).
private struct LockDropHint: View {
  let isTargeted: Bool
  @Environment(Palette.self) private var palette

  var body: some View {
    let ink = isTargeted ? palette.accent : Color.primary.opacity(0.5)
    HStack(spacing: 8) {
      Rectangle().fill(isTargeted ? palette.accent.opacity(0.6) : Color.primary.opacity(0.14)).frame(height: isTargeted ? 1.5 : 0.5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      HStack(spacing: 4) {
        Image(systemName: "lock.fill").font(.system(size: 11, weight: .medium))
        Text("Drop above to lock").font(.system(size: 12, weight: .medium)).lineLimit(1)
      }
      .foregroundColor(ink)
      .fixedSize()
    }
    .padding(.leading, Metrics.tabContentInset)
    .padding(.trailing, Metrics.tabContentInset - 3)
    .frame(height: WorkspaceActionsRow.height)
    .animationWrapper(.easeInOut(duration: 0.12), value: isTargeted)
    .accessibilityHidden(true)
    .e2eFrame("sidebar.lockDrop")
  }
}

/// The hairline, and while Tidy works an oscilloscope's sine on it: one height from the line's start to its end,
/// written in from the start like a scope's beam over 0.7 s, travelling right while Dew Agent thinks; when the plan lands
/// it rings down to the flat line in about a second while the pages glide to their places. In the accent, with a soft
/// glow.
struct TidyWaveLine: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.sidebarShown) private var sidebarShown
  @State private var startedAt: Date?
  @State private var settledAt: Date?

  /// The beam's way across the line, and the ring-down once the plan lands.
  private static let drawIn = 0.7, ringDown = 1.0
  private static let restInk = 0.14

  var body: some View {
    let busy = AppExtras.sidebar?.isTidying(workspace, app: app) ?? false
    GeometryReader { g in
      if g.size.width >= 24 {
        if let startedAt {
          TimelineView(.animation(paused: !sidebarShown)) { context in
            Canvas { gc, size in draw(in: &gc, size: size, now: context.date, started: startedAt) }
          }
        } else {
          Rectangle().fill(Color.primary.opacity(Self.restInk)).frame(height: 0.5).frame(maxHeight: .infinity)
        }
      }
    }
    .frame(minWidth: 0, maxWidth: .infinity)
    .accessibilityHidden(true)
    .onAppear { if busy { startedAt = Date() } }
    .onChange(of: workspace.id) { _, _ in
      startedAt = busy ? Date() : nil
      settledAt = nil
    }
    .onChange(of: busy) { _, now in
      if now {
        startedAt = Date()
        settledAt = nil
      } else if startedAt != nil {
        let settled = Date()
        settledAt = settled
        Task { @MainActor in
          try? await Task.sleep(for: .seconds(Self.ringDown + 0.1))
          if settledAt == settled {
            startedAt = nil
            settledAt = nil
          }
        }
      }
    }
  }

  private func draw(in gc: inout GraphicsContext, size: CGSize, now: Date, started: Date) {
    let t = now.timeIntervalSince(started)
    // 1 while it runs; after the plan lands, a damped ring-down to 0.
    var level = 1.0
    if let settledAt {
      let d = now.timeIntervalSince(settledAt) / Self.ringDown
      level = d >= 1 ? 0 : exp(-4.2 * d) * (1 - d)
    }
    let mid = size.height / 2, w = size.width
    let amplitude = 3.6 * level
    // The beam's front; the plain hairline stays ahead of it. Reduced motion: drawn at once, and still.
    let front = reduceMotion ? w : w * min(1, t / Self.drawIn)
    let phase = reduceMotion ? 0 : 1.15 * t
    var path = Path()
    let steps = max(Int(front / 1.5), 2)
    for i in 0...steps {
      let x = front * Double(i) / Double(steps)
      // The last 10 pt behind the front lean in from the flat line while it's being written.
      let envelope = front >= w ? 1 : min(1, max(0, (front - x) / 10))
      let point = CGPoint(x: x, y: mid - amplitude * envelope * sin(2 * .pi * (x / 22 - phase)))
      if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    // The flat line under the trace comes back as it rings down.
    gc.fill(Path(CGRect(x: 0, y: mid - 0.25, width: w, height: 0.5)), with: .color(Color.primary.opacity(Self.restInk * (1 - level))))
    if front < w {
      gc.fill(Path(CGRect(x: front, y: mid - 0.25, width: w - front, height: 0.5)), with: .color(Color.primary.opacity(Self.restInk)))
    }
    let round = StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round)
    gc.stroke(path, with: .color(palette.accent.opacity(0.22 * level)), style: round)
    gc.stroke(path, with: .color(palette.accent.opacity(0.9 * level)),
              style: StrokeStyle(lineWidth: 0.5 + 0.6 * level, lineCap: .round, lineJoin: .round))
  }
}

/// Tidy (Arc Max's Tidy Tabs), as Arc's broom: the glyph alone, its name in the tooltip (2026-11-07). Dew Agent's
/// plan puts the workspace's loose pages in order (`SidebarExtras.tidy`); dimmed while there are too few. Not there with Tidy
/// pages off in Settings › AI, nor in an incognito or special workspace, which Tidy never sorts. While Dew Agent thinks the broom sweeps: its tip runs up the swoosh's curve and back, leaning
/// as it climbs, and the swoosh stays put (2026-11-08/09). At rest the broom stands alone, no swoosh (2026-11-25).
struct TidyBroomButton: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.sidebarShown) private var sidebarShown
  @State private var hovering = false

  /// The glyph's box: its 24 pt drawing at 15 pt.
  private static let glyph: CGFloat = 15
  private var underRow: Bool { app.workspaceRow.coversActionsRow }

  var body: some View {
    // Quick's broom is Organize (2026-11-16); Shared with me has none.
    if let tidy = AppExtras.sidebar?.tidy(workspace, app: app), !workspace.isPrivate, !workspace.isSharedWithMe {
      let busy = tidy.tidying
      let enabled = busy || tidy.canTidy
      Button { app.tidyWorkspace(workspace.id) } label: {
        Group {
          if busy && !reduceMotion {
            TimelineView(.animation(paused: !sidebarShown)) { context in
              sweeping(phase: sin(context.date.timeIntervalSinceReferenceDate * 2 * .pi / 1.1))
            }
          } else {
            DewImage.symbol(.tidyBroom)
              .resizable()
              .renderingMode(.template)
              .foregroundStyle(Color.primary.opacity(hovering || busy ? 0.9 : 0.65))
              .frame(width: Self.glyph, height: Self.glyph)
          }
        }
        .frame(width: 26, height: WorkspaceActionsRow.height)
        .background(Color.primary.opacity(hovering && !busy ? 0.08 : 0))
        .smoothCornerRadius(7)
        .contentShape(Rectangle())
      }
      .buttonStyle(.dewPlain)
      .disabled(!enabled)
      .allowsHitTesting(!busy)
      .opacity(enabled ? 1 : 0.45)
      .dewToolTip(underRow ? [] : [DewToolTip(busy ? (workspace.isQuick ? "Organizing…" : "Tidying…")
                                                   : workspace.isQuick ? "Organize: find these pages a home" : "Tidy: put related pages together")],
                  side: .trailing)
      // Pointer action: none — the hover look
      .onHover { hovering = $0 && enabled && !app.sidebar.isDragging && !underRow }
      .onChange(of: underRow) { _, covered in if covered { hovering = false } }
      // Pressed, it takes no more pointer events while Tidy runs: the exit may never come.
      .onChange(of: busy) { _, _ in hovering = false }
      .animationWrapper(.easeInOut(duration: 0.15), value: hovering)
      .accessibilityLabel(workspace.isQuick ? (busy ? "Organizing" : "Organize") : (busy ? "Tidying" : "Tidy"))
      .accessibilityHint(workspace.isQuick
        ? "Proposes which pages are done, which go in a folder or another workspace, and which start a new one. You pick, and can undo it."
        : "Puts this workspace's related pages together, and a big group in a folder. You can undo it.")
      .accessibilityIdentifier("sidebar.tidy")
      .uiAnchor("sidebar.tidy")
      .hintAnchor(.tidyBroom)
    }
  }

  /// The broom over its still swoosh, `phase` -1…1 along its sweep.
  private func sweeping(phase: Double) -> some View {
    let ink = Color.primary.opacity(0.9)
    let unit = Self.glyph / 24
    // At rest the right-hand bristles' tip (14.99, 22.68 in the 24 pt drawing) sits just left of the swoosh's lower end.
    // It runs 85% of the way up the swoosh's curve and back, the broom leaning up to 17° about it.
    let along = 0.85 * (0.5 - 0.5 * phase)
    let at = Self.swoosh(1 - along), rest = Self.swoosh(1)
    return ZStack {
      DewImage.symbol(.tidyBroomSwoosh).resizable().renderingMode(.template).foregroundStyle(ink)
      DewImage.symbol(.tidyBroomBody).resizable().renderingMode(.template).foregroundStyle(ink)
        .rotationEffect(.degrees(-17 * along / 0.85), anchor: UnitPoint(x: 14.99 / 24, y: 22.68 / 24))
        .offset(x: (at.x - rest.x) * unit, y: (at.y - rest.y) * unit)
    }
    .frame(width: Self.glyph, height: Self.glyph)
  }

  /// A point on the swoosh's curve (its cubic in the 24 pt drawing), `u` 0 at its upper end, 1 at its lower end.
  private static func swoosh(_ u: Double) -> CGPoint {
    let p: [(x: Double, y: Double)] = [(21.61, 19.79), (21.05, 21.31), (19.6, 22.41), (17.98, 22.72)]
    let v = 1 - u
    let k = [v * v * v, 3 * v * v * u, 3 * v * u * u, u * u * u]
    return CGPoint(x: zip(k, p).reduce(0) { $0 + $1.0 * $1.1.x }, y: zip(k, p).reduce(0) { $0 + $1.0 * $1.1.y })
  }
}

/// Clean up as Arc's word, "Clear" (2026-11-07): quiet at rest; hovered it turns raspberry and strikes through
/// the pages it would close (`SidebarState.hoveringCleanUp`); clicked, it asks before closing them
/// (`confirmClearWorkspace`): the unlocked pages under the hairline, the split screen's too (`LockedSection.clearTargets`).
/// Dimmed while there are none.
struct ClearWorkspaceButton: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(\.sidebarShown) private var sidebarShown
  @State private var hovering = false

  var body: some View {
    let enabled = workspace.tabs.contains(where: LockedSection.isClearTarget)
    Button { app.actions.confirmClearWorkspace(workspace) } label: {
      Text("Clear")
        .font(.system(size: 12, weight: .medium))
        .foregroundColor(hovering ? .mildDanger : Color.primary.opacity(0.65))
        .padding(.horizontal, 7)
        .frame(height: WorkspaceActionsRow.height)
        .background(Color.mildDanger.opacity(hovering ? 0.12 : 0))
        .smoothCornerRadius(7)
        .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .hintAnchor(.clearButton)
    .disabled(!enabled)
    .opacity(enabled ? 1 : 0.45)
    .dewToolTip(underRow ? [] : [DewToolTip("Close the unlocked pages under this line")], side: .trailing)
    // Pointer action: clear-hover
    .onHover { inside in setHovering(inside && enabled && !app.sidebar.isDragging && !underRow) }
    .onChange(of: underRow) { _, covered in if covered { setHovering(false) } }
    .animationWrapper(.easeInOut(duration: 0.15), value: hovering)
    // No exit comes when the button goes from under a still pointer (the last unlocked page closed, the panel hidden) or
    // a drag starts: the preview would strike through every new page, and the hover greet the next reveal.
    .onChange(of: enabled) { _, now in if !now { setHovering(false) } }
    .onChange(of: sidebarShown) { _, shown in if !shown { setHovering(false) } }
    .onChange(of: app.sidebar.isDragging) { _, dragging in if dragging { setHovering(false) } }
    .onDisappear { setHovering(false) }
    .accessibilityLabel("Clear")
    .accessibilityHint(app.preferences.lockedSectionEnabled ? "Closes this workspace's unlocked pages. Locked pages, above the line, stay."
                                                            : "Closes this workspace's unlocked pages.")
    .accessibilityIdentifier("sidebar.cleanUp")
    .uiAnchor("sidebar.cleanUp")
  }

  private var underRow: Bool { app.workspaceRow.coversActionsRow }

  private func setHovering(_ on: Bool) {
    hovering = on
    if app.sidebar.hoveringCleanUp != on { app.sidebar.hoveringCleanUp = on }
  }
}
