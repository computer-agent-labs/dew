import AppKit
import DewCore
import SwiftUI

/// The sidebar's "+" in its bottom-right corner, with the workspace row on (Classic sidebar off; 2026-11-14, after
/// Arc's): a click opens the create menu above it (new workspaces, a folder, a page, an applet) and the "+" tilts into
/// a "×" while it's open; a click on the "×", Esc or a click elsewhere closes it. A page dragged onto it starts a new
/// workspace with that page, as the row's "+" did (`TabDropResolver.dropOnNewWorkspaceButton`). The column (Classic
/// sidebar on) keeps its own "+" and has no corner button: that sidebar stays as it was.
///
/// Shown in every row-mode window with a workspace, a window on a fresh quick workspace too (the column's "+" hides
/// there, as that workspace is drawn as the "+"; the menu holds more than a new workspace).
struct SidebarCreateButton: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.sidebarShown) private var sidebarShown
  @State private var menu = SidebarCreateMenuModel()
  @State private var hovering = false

  var body: some View {
    let open = menu.isOpen
    let targeted = app.sidebar.tabDrag?.hoveredTarget == .newWorkspaceButton
    let lit = open || targeted || (hovering && !app.sidebar.isDragging)
    Button { toggle() } label: {
      ZStack {
        RoundedRectangle(cornerRadius: WorkspaceRowSlots.cellRadius, style: .continuous)
          .foregroundColor(palette.frameHighlight)
          .opacity(lit ? 1 : 0)
        Image(systemName: "plus")
          .font(.system(size: 14, weight: open || targeted ? .semibold : .medium))
          .foregroundStyle(targeted ? palette.accentComplement : open ? Color.primary : Color.secondary)
          .opacity(lit ? 1 : 0.5)
          // A quarter of a quarter turn: "+" to "×".
          .rotationEffect(.degrees(open ? 45 : 0))
      }
      .frame(width: WorkspaceRowSlots.cell, height: WorkspaceRowSlots.cell)
      // The whole cell takes the click (its chip is clear at rest), as the All workspaces tile beside it does.
      .contentShape(Rectangle())
    }
    .buttonStyle(BouncyButtonStyle.workspace)
    .dewPointerStyle(.link)
    .onHover { hovering = $0 }
    .animationWrapper(.spring(response: 0.3, dampingFraction: 0.72), value: open)
    .animationWrapper(.easeOut(duration: 0.12), value: lit)
    .accessibilityLabel(open ? "Close create menu" : "Create")
    .accessibilityValue(open ? "Expanded" : "Collapsed")
    .accessibilityHint("New workspace, folder, page or applet")
    .e2eFrame("sidebar.create")
    .popover(isPresented: Binding(get: { open && sidebarShown }, set: { shown in
      // Closed by AppKit (a click outside, maybe on this "×"; the sidebar going): that click doesn't open it again.
      guard !shown, menu.isOpen else { return }
      menu.closedAt = Date()
      close()
    }), arrowEdge: .top) {
      SidebarCreateMenu(pick: pick, dismiss: close)
        .popoverFill(palette.background)
        // Gone: whatever was picked from it runs now, with the popover's window out of the way.
        .onDisappear { runPicked(nil) }
    }
    .onChange(of: sidebarShown) { _, shown in if !shown { close() } }
    // Another browser window brought forward: the menu is this window's, it goes (the popover's own window taking the
    // keyboard doesn't count: it's no browser window).
    .onChange(of: app.isActiveWindow) { _, active in if !active { close() } }
    .onDisappear {
      close()
      unregisterDropFrame()
    }
    // Registered as it appears and whenever it moves (`onGeometryChange` alone isn't told the first frame).
    .background(GeometryReader { g in
      Color.clear
        .onAppear { registerDropFrame(g.frame(in: .global)) }
        .onChange(of: g.frame(in: .global)) { _, frame in registerDropFrame(frame) }
    })
  }

  // MARK: Open, close, pick

  private func toggle() {
    if menu.isOpen {
      close()
      return
    }
    // The click that just closed it from outside (on this "×"): its own close comes first.
    if let closedAt = menu.closedAt, Date().timeIntervalSince(closedAt) < 0.3 { return }
    guard sidebarShown else { return }
    // One thing out at a time: the workspace row closes under the menu.
    if app.workspaceRow.isVisible { app.workspaceRow.dismiss() }
    DewToolTipCenter.shared.dismissAll()
    app.layout.showingSidebarCreateMenu = true
    menu.isOpen = true
  }

  private func close() {
    menu.isOpen = false
    app.layout.showingSidebarCreateMenu = false
  }

  /// Closes the menu, then runs the item once the popover has gone (its `onDisappear`), so a new workspace's title, a
  /// folder's name or Lazy Search take the keyboard in the window, not in the closing popover. A popover can go without
  /// its content hearing it (`WorkspaceRowTitleView`): a moment later its own fallback runs it (`DeferredPicks`).
  private func pick(_ item: SidebarCreateMenu.Item) {
    // One pick per opening: a second click or Return while the popover fades out (a double-click on a row) is ignored,
    // or it would make a second workspace or folder.
    guard menu.isOpen else { return }
    let (number, earlier) = menu.picks.pick(item)
    if let earlier { Self.run(earlier, in: app) }
    close()
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(350))
      runPicked(number)
    }
  }

  /// Runs what waits (only pick `number`, when given), on the next turn, with the popover's window gone.
  private func runPicked(_ number: Int?) {
    guard let item = menu.picks.take(number) else { return }
    Task { @MainActor [app] in Self.run(item, in: app) }
  }

  /// Runs `item` in the window the menu was opened in (`app`): only while it's still the active one (the command system
  /// acts on the active window; another window brought forward meanwhile never gets it), and only if it can run there.
  static func run(_ item: SidebarCreateMenu.Item, in app: AppState) {
    guard !app.isClosed, app.isActiveWindow, item.isEnabled(in: app) else { return }
    app.commandSystem?.env.run(item.command)
  }

  // MARK: Drop target

  /// The "+" drop target is the one "+" on screen: pinned (it never scrolls away). Gone, it clears the frame only while
  /// it's still its own (`SidebarDropFrames.unregisterNewWorkspaceButton`).
  private func registerDropFrame(_ frame: CGRect) {
    app.sidebar.dropFrames.registerNewWorkspaceButton(frame, pinned: true, owner: menu.id)
  }

  private func unregisterDropFrame() {
    app.sidebar.dropFrames.unregisterNewWorkspaceButton(owner: menu.id)
  }
}

/// The corner button's state, by reference: the delayed run of a picked item reads what's current, not a copy of the view.
@MainActor @Observable
final class SidebarCreateMenuModel {
  var isOpen = false
  @ObservationIgnored var closedAt: Date?
  /// What was picked and waits for the popover to go.
  @ObservationIgnored var picks = DeferredPicks<SidebarCreateMenu.Item>()
  /// This button's own, as the "+" drop target's owner (`registerNewWorkspaceButton`).
  let id = UUID()
}

/// The create menu: rows of an icon, the name and the shortcut at the end, in groups split by hairlines, on the
/// popover's fill. The pointer or ↑ ↓ pick a row (on the sidebar's warm hover fill), a click or Return / Space run it,
/// Esc closes. Disabled rows (no folder in Shared with me, no applet place left) are skipped and never run.
struct SidebarCreateMenu: View {
  let pick: (Item) -> Void
  let dismiss: () -> Void
  @Environment(AppState.self) private var app
  @FocusState private var focused: Bool
  @State private var selected: Item?

  enum Item: CaseIterable, Hashable, Sendable {
    // No "New Quick Workspace": Quick is one inbox, Q or its tile.
    case workspace, incognitoWorkspace, folder, page, applet

    var command: CommandID {
      switch self {
      case .workspace: .createWorkspace
      case .incognitoWorkspace: .createPrivateWorkspace
      case .folder: .newFolder
      case .page: .newPage
      case .applet: .addApplet
      }
    }

    /// Where a hairline goes before it: workspaces, then the sidebar's own things, then pages.
    var startsGroup: Bool { self == .folder || self == .page }

    @MainActor func title(in app: AppState) -> String {
      switch self {
      case .workspace: "New Workspace"
      case .incognitoWorkspace: "New Incognito Workspace"
      // With pages selected, a new folder takes them (`AppState.newFolder`): it says so.
      case .folder: app.currentWorkspace?.isSelectMode == true ? "New Folder with Selected Pages" : "New Folder"
      case .page: "New Page"
      case .applet: "Add Applet…"
      }
    }

    /// The quiet line under a row's name, where the name alone doesn't say it.
    var subtitle: String? {
      switch self {
      case .incognitoWorkspace: "No history, its own cookies"
      default: nil
      }
    }

    /// Mirrors the commands' own checks (`CommandEnvironment.run` doesn't look at a row's disabled flag).
    @MainActor func isEnabled(in app: AppState) -> Bool {
      switch self {
      case .folder: app.currentWorkspace.map { !$0.isSharedWithMe } ?? false
      case .applet: app.editsApplets && app.appletPlacesLeft > 0
      default: true
      }
    }
  }

  /// Wide enough for "New Incognito Workspace" with its shortcut (264 cut it short, a development Mac capture 2026-11-14).
  static let width: CGFloat = 300
  static let rowHeight: CGFloat = 32
  /// The sidebar's pill corners, less the 6 pt the rows sit in from the popover's edge.
  static let rowRadius: CGFloat = Metrics.tabRowCornerRadius - 2

  var body: some View {
    let enabled = Item.allCases.filter { $0.isEnabled(in: app) }
    VStack(alignment: .leading, spacing: 2) {
      ForEach(Item.allCases, id: \.self) { item in
        if item.startsGroup {
          Divider()
            .opacity(0.6)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        row(item, enabled: enabled.contains(item))
      }
    }
    .padding(6)
    .frame(width: Self.width)
    // The keyboard: the popover's window takes it as it shows (on the next turn, as Folder Peek's does).
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onAppear { Task { @MainActor in focused = true } }
    .onKeyPress(.downArrow) { move(1, in: enabled); return .handled }
    .onKeyPress(.upArrow) { move(-1, in: enabled); return .handled }
    .onKeyPress(.return) { runSelected(enabled); return .handled }
    .onKeyPress(.space) { runSelected(enabled); return .handled }
    .onExitCommand { dismiss() }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Create")
    .accessibilityIdentifier("sidebar.createMenu")
    .e2eFrame("sidebar.createMenu")
  }

  private func row(_ item: Item, enabled: Bool) -> some View {
    let isSelected = enabled && selected == item
    let keys = app.commandSystem?.env.shortcuts.glyphs(for: item.command)
    return Button { if enabled { pick(item) } } label: {
      HStack(spacing: 10) {
        icon(item)
          .frame(width: 20, height: 20)
        VStack(alignment: .leading, spacing: 0) {
          Text(item.title(in: app))
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
          if let subtitle = item.subtitle {
            Text(subtitle)
              .font(.system(size: 11))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        Spacer(minLength: 8)
        if let keys {
          Text(keys)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      .padding(.horizontal, 8)
      .frame(height: item.subtitle == nil ? Self.rowHeight : Self.rowHeight + 8)
      .background(RoundedRectangle(cornerRadius: Self.rowRadius, style: .continuous)
        .fill(Color.primary.opacity(isSelected ? 0.08 : 0)))
      .contentShape(Rectangle())
      .opacity(enabled ? 1 : 0.4)
    }
    .buttonStyle(.dewPlain)
    .disabled(!enabled)
    .dewPointerStyle(enabled ? .link : nil)
    .onHover { inside in
      if inside, enabled { selected = item } else if selected == item { selected = nil }
    }
    .animationWrapper(.easeOut(duration: 0.1), value: isSelected)
    // One button to VoiceOver: its name (the icon and the shortcut are decoration).
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(item.title(in: app))
    .accessibilityHint(item.subtitle ?? "")
    .accessibilityAddTraits(.isButton)
    .accessibilityIdentifier("sidebar.createMenu.\(item)")
    .e2eFrame("sidebar.createMenu.\(item)")
  }

  @ViewBuilder
  private func icon(_ item: Item) -> some View {
    Group {
      switch item {
      case .incognitoWorkspace: DewImage.symbol(.incognito)
      case .workspace: Image(systemName: "plus.square.on.square")
      case .folder: Image(systemName: "folder.badge.plus")
      case .page: Image(systemName: "plus.square")
      case .applet: Image(systemName: "square.grid.3x2")
      }
    }
    .font(.system(size: 15, weight: .regular))
    .foregroundStyle(.primary)
  }

  /// ↑ ↓: the next enabled row, from the selected one (from the ends when none is).
  private func move(_ step: Int, in enabled: [Item]) {
    guard !enabled.isEmpty else { return }
    guard let current = selected.flatMap({ enabled.firstIndex(of: $0) }) else {
      selected = step > 0 ? enabled.first : enabled.last
      return
    }
    selected = enabled[min(max(0, current + step), enabled.count - 1)]
  }

  private func runSelected(_ enabled: [Item]) {
    guard let selected, enabled.contains(selected) else { return }
    pick(selected)
  }
}

extension SidebarDropFrames {
  /// The "+" on screen (the column's, or the sidebar's bottom-right corner's) owns the "+" drop target: `pinned` when it
  /// never scrolls (the corner's), not when it scrolls with the column's tiles.
  mutating func registerNewWorkspaceButton(_ frame: CGRect, pinned: Bool, owner: UUID) {
    newWorkspaceButton = frame
    newWorkspaceButtonPinned = pinned
    newWorkspaceButtonOwner = owner
  }

  /// A "+" going away clears the drop target only while it's still its own: the old sidebar's "+" going away late, after a
  /// switch of the setting (maybe from the very same place), never erases the new one's.
  mutating func unregisterNewWorkspaceButton(owner: UUID) {
    guard newWorkspaceButtonOwner == owner else { return }
    newWorkspaceButton = nil
    newWorkspaceButtonPinned = false
    newWorkspaceButtonOwner = nil
  }
}
