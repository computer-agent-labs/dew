import AppKit
import DewCore
import SwiftUI

/// Workspace tile (`WorkspaceRow.swift`): 38×38 r10 continuous tile (selected / drop target →
/// accentComplement@0.25, white@0.12 in incognito; else background.highlighted(.low)
/// shown on hover only; not animated), 24 pt icon (18 pt glyph), bolt badge for auto-closing workspaces, unread dot, ⌘
/// number hint. An incognito workspace's tile shows its own icon with the hat and glasses in the bolt's corner, styled
/// and hovering like the bolt, which it never shows (2026-10-12), nor the "+" while it holds only a new page.
struct WorkspaceTileView: View {
  let workspace: Workspace
  let isSelected: Bool
  let isDropTarget: Bool
  let isDragPlaceholder: Bool
  /// ⌘-hold number hint (1…9) or nil.
  let number: Int?
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var isHovered = false

  private var hovered: Bool { isHovered && !app.sidebar.isDragging }
  /// Another window shows it (and this one doesn't).
  private var shownElsewhere: Bool { !isSelected && app.isShownInAnotherWindow(workspace) }
  /// The top-right corner's badge: an incognito workspace's hat and glasses. None when the icon already is the hat and
  /// glasses (incognito workspaces made before they had names, 10-12). (Quick workspaces' bolt went with them: Quick is
  /// one inbox, its icon the bolt.)
  private var cornerBadge: CornerBadge? {
    workspace.isPrivate && workspace.icon != Workspace.incognitoIcon ? .incognito : nil
  }

  private enum CornerBadge {
    case incognito

    var glows: Bool { false }

    @ViewBuilder var image: some View {
      DewImage.symbol(.incognito).font(.system(size: 9))
    }
  }

  private var backgroundColor: Color {
    if isSelected || isDropTarget || isDragPlaceholder {
      // Magic's plain glass is the selected tile's only; a drop target or a drag's place keeps the accent.
      let neutral = isSelected || !palette.plainGlassSelection ? palette.neutralSelection?.tile : nil
      return neutral ?? palette.accentComplement.opacity(0.25)
    }
    return palette.frameHighlight
  }

  private var icon: WorkspaceIcon { workspace.workspaceIcon }

  /// Dew's own workspaces draw their glyph like the All workspaces box (`SpecialWorkspaceGlyph`, 2026-11-24): quiet
  /// at rest, and on hover its parts spring out; the person's workspaces show their emoji, symbol or picture.
  @ViewBuilder private var iconView: some View {
    if let glyph = SpecialWorkspaceGlyph.glyph(for: workspace) {
      SpringGlyph(design: glyph.design, open: hovered, size: 22)
        // A new design is a new glyph, not the old one's parts moving into it.
        .id(glyph)
        .specialWorkspaceGlyphLook(workspace, accent: palette.accent)
        .accessibilityLabel(workspace.displayTitle)
    } else {
      SidebarIconView(icon: icon, color: nil, font: .system(size: 18).weight(.medium),
                      size: 24, ignoreSizeForIcons: true, imageCornerRadius: 5, maxGlyphWidth: 38)
    }
  }

  var body: some View {
    ZStack {
      ZStack(alignment: .topTrailing) {
        ZStack(alignment: .center) {
          let showsChip = isSelected || isDropTarget || hovered
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(showsChip ? backgroundColor : .clear)
            .transaction { $0.animation = nil }
            .frame(width: 38, height: 38)
            .shadow(color: workspace.showBadge ? palette.accent.opacity(0.5) : .clear, radius: workspace.showBadge ? 4 : 0)
          // Open in another window (more windows, 2026-10-23): pressed in; a click brings that window forward.
          if shownElsewhere {
            PressedInGlass(cornerRadius: 10)
              .frame(width: 38, height: 38)
              .allowsHitTesting(false)
          }
          ZStack(alignment: .bottomTrailing) {
            iconView
              .grayedOutWorkspaceIcon(workspace.isGrayedOut && !workspace.agentsNeedYou, emphasized: isSelected || hovered)
              // Sunk with its pressed-in tile.
              .scaleEffect(shownElsewhere ? 0.92 : 1)
              .offset(y: shownElsewhere ? 0.5 : 0)
              .frame(width: 38, height: 38)
              .scaleEffect(cornerBadge != nil && hovered ? 0.8 : 1, anchor: .bottomLeading)
              .overlay(alignment: .topTrailing) {
                if let cornerBadge {
                  cornerBadge.image
                    .frame(width: 12, height: 12)
                    .padding(2)
                    .foregroundColor(hovered && !isSelected ? palette.accent : .primary.opacity(isSelected ? 1 : 0.5))
                    .shadow(color: palette.background, radius: 1)
                    // The bolt glows in the accent when picked or hovered; the hat and glasses don't (2026-11-10).
                    .shadow(color: cornerBadge.glows ? palette.accent.opacity(isSelected ? 0.8 : hovered ? 0.4 : 0) : .clear,
                            radius: cornerBadge.glows && (isSelected || hovered) ? 2 : 0)
                    .shadow(color: cornerBadge.glows && (hovered || isSelected) ? palette.accent.opacity(0.3) : .clear,
                            radius: cornerBadge.glows && (hovered || isSelected) ? 5 : 0)
                    .opacity(isSelected || hovered ? 1 : 0.5)
                    .scaleEffect(hovered ? 1.25 : 1, anchor: .topTrailing)
                }
              }
              .animationWrapper(.slowSmooth, value: hovered || isSelected)
            if let number, number <= 9 {
              ShortcutNumberBadge(number: number)
                .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
          }
        }
        if workspace.agentsNeedYou {
          // An agent waits on the person, drawn apart from the gray: full strength on a grayed tile too. The hand
          // symbol in the accent, ringed in the bar's colour.
          AgentsNeedYouBadge(size: 11, ring: palette.background)
            .padding([.top, .trailing], -4)
        } else if workspace.showBadge && !isSelected {
          Circle()
            .fill(palette.accent)
            .frame(width: 8, height: 8)
            .padding([.top, .trailing], -2)
            .shadow(color: Color.secondary.opacity(0.5), radius: 2, x: -1, y: 1)
        }
      }
      .opacity(isDragPlaceholder ? 0 : 1)
      if isDragPlaceholder {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(backgroundColor.opacity(0.4))
          .allowsHitTesting(false)
      }
    }
    // Pointer action: none — the hover look
    .onHover { isHovered = $0 }
  }
}

/// The number a tile's shortcut takes, shown while its modifier is held (⌘ for workspaces, ⌥ for applets): a numbered
/// circle on a light disc, 1 pt in from the tile's bottom-right corner.
struct ShortcutNumberBadge: View {
  let number: Int

  var body: some View {
    ZStack {
      Image(systemName: "circle.fill").font(.system(size: 15)).foregroundColor(Color.staticBackground.highlighted(.low))
      Image(systemName: "\(number).circle.fill").font(.system(size: 14)).foregroundColor(.primary)
    }
    .padding(.bottom, 1)
    .padding(.trailing, 1)
  }
}

/// "+" create-workspace button (`WorkspaceListCreateButton` + `WorkspaceListButton`): 38 pt r10 background.low
/// (opacity 1 on hover / tab-drop hover, 0.5 when there are no workspaces, else 0), `plus` .title small
/// (semibold + accentComplement when highlighted), pulsing when there are no workspaces.
struct WorkspaceCreateButtonView: View {
  let isHighlighted: Bool
  let hasWorkspaces: Bool
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  /// Its pulse (an endless spring) rests while the sidebar is hidden past the window's edge.
  @Environment(\.sidebarShown) private var sidebarShown
  @State private var hovering = false

  var body: some View {
    let showHover = (hovering && !app.sidebar.isDragging) || isHighlighted
    let pulse = !hasWorkspaces
    ZStack {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .foregroundColor(showHover || pulse ? palette.frameHighlight : .clear)
        .frame(width: 38, height: 38)
        .opacity(showHover ? 1 : (pulse ? 0.5 : 0))
      Image(systemName: "plus")
        .font(.title.weight(pulse ? .semibold : .medium))
        .foregroundColor(pulse ? palette.accentComplement : .secondary)
        .opacity(showHover || pulse ? 1 : 0.5)
        .imageScale(.small)
        .padding(12)
    }
    .smoothCornerRadius(10)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .pulsing(pulse && sidebarShown)
    .accessibilityIdentifier("workspace.create")
  }
}

/// Workspace title section (`TabList/WorkspaceTitle/WorkspaceTitleView.swift`): above the first page,
/// below the applets, at a page row's size (2026-10-01; it was in the sidebar footer from 09-29): a page's 36 pt
/// pill, as wide as theirs, the title where their favicons start, the workspace's pinned extensions at its
/// right end; Tidy and Clear are on the row under it (`WorkspaceActionsRow`). The title + icon is one
/// button → Workspace Settings popover, where the name and icon are edited. ⌥W / "Rename" open the
/// popover on the name, "Change Icon" on the icon picker. The pill lights while the row is hovered or the popover is open,
/// in the frame's hover chip (`Palette.frameHighlight`, like the workspace tiles).
struct WorkspaceTitleView: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.sidebarShown) private var sidebarShown
  @State private var hovering = false
  @State private var pressed = false
  @State private var width: CGFloat = 250
  /// A click on the title while the popover is open closes it (the popover's own outside-click close comes first).
  @State private var closedAt: Date?
  /// The title's whole width, unshortened (hat, name and icon): the pinned icons give way to it.
  @State private var titleWidth: CGFloat = 0
  @State private var moreHovered = false

  private var editing: WorkspaceLiveState.EditingAttribute? { workspace.liveState.editingAttribute }

  /// The ⋯ shows while the title is hovered or its settings are open; the extensions move over for it
  /// (with the workspace row on or off).
  /// Never on Agents: its settings are Dew's (`editWorkspace` refuses them), so neither the ⋯ nor a click opens them.
  private var moreShown: Bool { (hovering || editing != nil) && !workspace.isAgents }

  /// The pinned icons that fit beside the whole title, at most three: as the sidebar narrows they go one at a time
  /// (3, 2, 1) before the name shortens (2026-11-10). The ⋯'s room counts though it only shows on hover.
  private var inlineExtensions: Int {
    let used = Metrics.tabContentInset - 1 + titleWidth + 4 + Metrics.tabPadding + Metrics.leftIconWidth
      + (app.extensions?.titleExtraIconWidth(in: workspace.id) ?? 0)
    let fit = Int(((width - used) / 29).rounded(.down))
    return app.extensions?.titleInlineLimit(fit: fit, in: workspace.id) ?? 0
  }

  private func toggleSettings() {
    guard !workspace.isAgents else { return }
    if let closedAt, Date().timeIntervalSince(closedAt) < 0.3 { return }
    workspace.liveState.editingAttribute = editing == nil ? .settings : nil
  }

  private var fill: Color {
    if pressed { return palette.frameHighlight.opacity(0.6) }
    return editing != nil || hovering && !app.sidebar.isDragging ? palette.frameHighlight : .clear
  }

  var body: some View {
    HStack(spacing: 0) {
      Button {
        toggleSettings()
      } label: {
        HStack(spacing: 5) {
          // Incognito: the hat and glasses first, then the name and icon in plain text (easy
          // to read, like the top bar's tag), not italic and faded like a quick workspace's.
          if workspace.isPrivate {
            DewImage.symbol(.incognito)
              .font(.system(size: 14))
              .foregroundColor(Color.primary.opacity(0.8))
              .frame(height: Metrics.workspaceTitleIconSize)
              .accessibilityLabel("Incognito")
          }
          Text(workspace.displayTitle)
            // The sidebar's top text style, over the 13 pt pages and the 12 pt labels (sidebar polish, 2026-10-30).
            .font(.system(size: 15, weight: .semibold))
            .kerning(0.1)
            .foregroundColor(Color.primary.opacity(0.9))
            .lineLimit(1)
            .truncationMode(.tail)
          // Glyphs keep their natural 14 pt width (symbols wider than 24 pt are fitted to 18); images are 18 pt. (Not the
          // hat and glasses a second time.)
          if !(workspace.isPrivate && workspace.icon == Workspace.incognitoIcon) {
            SidebarIconView(icon: workspace.workspaceIcon, font: .system(size: 14), size: Metrics.workspaceTitleIconSize,
                            ignoreSizeForIcons: true, imageCornerRadius: 4, maxGlyphWidth: Metrics.workspaceTitleIconSize + 6)
              .frame(height: Metrics.workspaceTitleIconSize)
          }
        }
        .background {
          // The whole title, unshortened, measured: the pinned icons give way to it.
          HStack(spacing: 5) {
            if workspace.isPrivate { Color.clear.frame(width: 14, height: 1) }
            Text(workspace.displayTitle).font(.system(size: 15, weight: .semibold)).kerning(0.1)
            if !(workspace.isPrivate && workspace.icon == Workspace.incognitoIcon) { Color.clear.frame(width: 18, height: 1) }
          }
          .fixedSize()
          .hidden()
          .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { titleWidth = $0 }
        }
        // The first letter on the page favicons' edge (2026-10-01): the text's 1 pt side bearing short of
        // `tabContentInset`.
        .padding(.leading, Metrics.tabContentInset - 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(PillPressButtonStyle(pressed: $pressed))
      .dewPointerStyle(.link)
      // Pointer action: workspace-menu
      .contextMenu { WorkspaceContextMenuContent(workspace: workspace) }
      .accessibilityIdentifier("workspaceTitle.settings")
      // It toggles the settings, as the ⋯ does: a click on either that cancels a new workspace goes through.
      .background(NewWorkspaceClickCancel.SettingsToggleArea())
      // ≤ 3 pinned icons, as many as fit beside the whole title; the rest are in the settings' extensions (no ⋮ menu).
      ExtensionsTitleRowCluster(workspace: workspace, rowWidth: width, rowHovered: hovering || editing != nil,
                                overflowMenu: false, inlineLimit: inlineExtensions)
      if moreShown {
        // The workspace's settings, as the title's click (the ⋯ is how the workspace row's title
        // edits; here both do). A page row's ⋯, its whole box the button.
        Button { toggleSettings() } label: { Image(systemName: "ellipsis").rotationEffect(.degrees(-90)) }
          .buttonStyle(.tabIcon)
          .frame(width: Metrics.leftIconWidth)
          .padding(.vertical, Metrics.tabPadding)
          // Pointer action: none — the hover look
          .onHover { moreHovered = $0 }
          .onDisappear { moreHovered = false }
          // Beside it, not below it over Tidy and Clear.
          .dewToolTip(moreHovered && editing == nil ? [DewToolTip("Workspace settings")] : [], side: .trailing)
          .accessibilityLabel("Workspace settings")
          .background(NewWorkspaceClickCancel.SettingsToggleArea())
          .uiAnchor("workspaceTitle.more")
          .transition(.opacity.combined(with: .offset(x: 6)))
      }
    }
    .padding(.trailing, Metrics.tabPadding)
    .animationWrapper(.easeInOut(duration: 0.12), value: moreShown)
    .frame(height: Metrics.tabPillHeight)
    .background(RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous).fill(fill))
    .dewToolTipLane()
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .animationWrapper(.interactiveSpring(), value: hovering)
    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
    // Beside the title, arrow pointing at its pill. In the footer it opened above
    // (`.top`): beside the window's bottom edge AppKit pushed it up and the arrow slid into its rounded corner.
    // Only on screen: asked for while the sidebar is hidden (a workspace created from the command bar), it opens once the
    // sidebar shows rather than beside a title past the window's edge.
    .dewPopover(isPresented: Binding(get: { editing != nil && sidebarShown }, set: { shown in
      // Still editing: closed by a click outside, maybe on this title (Return / Esc / Delete clear the attribute first).
      guard !shown, editing != nil else { return }
      closedAt = Date()
      WorkspaceSettingsPopover.closedByClickOutside(workspace, app: app)
    }), arrowEdge: .trailing, anchorClickPassesThrough: true) {   // the whole title: its extensions' clicks go through
      WorkspaceSettingsPopover(workspace: workspace)
        .environment(\.dewToolTipInLane, false)
        .popoverFill(palette.background)
        .onAppear { app.layout.showingLeftPanelPopover = true }
        .onDisappear { app.layout.showingLeftPanelPopover = false }
    }
    // Closed by its attribute (an extension opened from its tiles), it can go without its content hearing onDisappear:
    // it stayed counted as open, and the sidebar's swipes stopped (E2E, 2026-11-10).
    .onChange(of: editing == nil) { _, closed in if closed { app.layout.showingLeftPanelPopover = false } }
    .uiAnchor("sidebar.workspaceTitle")
    // The column shows another workspace in this view (a switch): the popover closes without its
    // binding being told, so the workspace it was open for is cleared, and a click that closed it doesn't swallow the
    // next workspace's. Unless that click cancelled it (`closedByClickOutside`): its release on this title or ⋯ would
    // open the previous workspace's settings.
    .onChange(of: workspace.id) { old, _ in
      guard let old = app.library.workspace(withID: old) else { return }
      old.liveState.editingAttribute = nil
      closedAt = nil
    }
  }
}

/// Draws nothing and doesn't scale: the title row's pill shows the press.
private struct PillPressButtonStyle: ButtonStyle {
  @Binding var pressed: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .onChange(of: configuration.isPressed) { _, isPressed in pressed = isPressed }
      .dewButtonPointer()
  }
}

/// Workspace settings popover (`WorkspaceSettingsPopover.swift`, 310 wide): icon + name (edited here, see
/// `WorkspaceTitleView`), then its profile (the Separate Profiles toggle; 2026-10-23) and the Incognito toggle
/// (edits THIS workspace — fixes the old bug that edited `currentWorkspace`) and the extensions slot. While the icon is
/// being changed the icon picker takes that section's place (2026-09-29).
struct WorkspaceSettingsPopover: View {
  let workspace: Workspace
  /// The name being typed, kept on the workspace (`WorkspaceLiveState.typedTitle`): a click outside reads it.
  private var newTitle: String {
    get { workspace.liveState.typedTitle }
    nonmutating set { workspace.liveState.typedTitle = newValue }
  }
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  private var editing: WorkspaceLiveState.EditingAttribute? { workspace.liveState.editingAttribute }
  private var showsIconPicker: Bool { editing == .icon }
  /// The icon picker's room: its tabs, search and 3½ rows of icons.
  static let pickerHeight: CGFloat = 220

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        iconButton
        nameField
      }
      // The picker is laid over the (hidden) settings section, so the popover keeps its size and the swap is a
      // crossfade. Growing the popover animated its window (AppKit) and its content (SwiftUI) out of step. As tall as
      // the settings (a fixed 220 pt left the popover's bottom empty once its extensions became one row of
      // tiles); taller while the icon picker is laid over them, for 3½ rows of icons. The height snaps: a growing
      // popover animated its window and its content out of step.
      settingsSection
        .frame(minHeight: showsIconPicker ? Self.pickerHeight : nil, alignment: .top)
        .transaction { $0.animation = nil }
        .opacity(showsIconPicker ? 0 : 1)
        .allowsHitTesting(!showsIconPicker)
        .accessibilityHidden(showsIconPicker)
        .overlay {
          if showsIconPicker { WorkspaceIconEditor(workspace: workspace) }
        }
    }
    .padding(15)
    .frame(width: 310)
    .animationWrapper(.easeInOut(duration: 0.15), value: showsIconPicker)
    .onAppear { newTitle = workspace.title ?? "" }
    // Closing the popover keeps a typed name (Esc reverts it first).
    .onDisappear {
      let title = newTitle.trimmingCharacters(in: .whitespaces)
      if !title.isEmpty, title != workspace.title { app.actions.editWorkspace(workspace, title: title, icon: workspace.icon ?? "") }
    }
  }

  private var settingsSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Preferences").font(.subheadline.weight(.medium)).foregroundColor(.secondary)
      // The workspace's profile (the "Separate Profiles" toggle): a change applies at once, its open pages move to the
      // new profile (`BrowserActions.setProfile`). Disabled while Incognito is on (every private page is separate); the
      // workspace goes back to it when Incognito is turned off.
      profileRow
      // (The tour's Playground is never incognito and stays on Personal: `BrowserActions.editWorkspace`.)
      toggle("Incognito", help: WorkspaceProfileTexts.incognitoHint, disabled: workspace.isPlayground,
             isOn: Binding(get: { workspace.isPrivate }, set: { on in
               app.actions.editWorkspace(workspace, isPrivate: on, userInitiated: false)
             }))
      ExtensionsSettingsSlot(workspace: workspace)
    }
  }

  private var iconButton: some View {
    Button { workspace.liveState.editingAttribute = editing == .icon ? .settings : .icon } label: {
      // Clipping the glyph (r5 on its own layout box, then the button's r10) would round off square symbols' and
      // emoji's corners and cut badges and symbols wider than the button (`person.3.fill`). So only images are
      // rounded, the button rounds its background only, and symbols wider than 33 pt are scaled down to fit.
      SidebarIconView(icon: workspace.workspaceIcon, font: .system(size: 20), size: Metrics.workspaceTitleHeight - 10,
                      ignoreSizeForIcons: true, imageCornerRadius: 5, maxGlyphWidth: Metrics.workspaceTitleHeight - 2)
        .frame(width: Metrics.workspaceTitleHeight, height: Metrics.workspaceTitleHeight)
    }
    .buttonStyle(.standard(color: .primary.opacity(editing == .icon ? 0.08 : 0), hoveredColor: .primary.opacity(0.08),
                           pressedColor: .primary.opacity(0.05), radius: 10, horizontalPadding: 0, verticalPadding: 0, clipsLabel: false))
    .dewToolTip([DewToolTip("Change icon")])
    .accessibilityIdentifier("workspaceTitle.icon")
    .uiAnchor("workspaceSettings.icon")
  }

  private var showCancel: Bool { newTitle.trimmingCharacters(in: .whitespaces).isEmpty }
  private var showSurpriseMe: Bool { showCancel && workspace.title?.trimmingCharacters(in: .whitespaces).isEmpty != false }
  private var showDelete: Bool { showCancel && !showSurpriseMe && workspace.tabs.isEmpty }
  /// Save / Cancel / Surprise me / Delete, once there is something to do.
  private var showsAction: Bool { newTitle != (workspace.title ?? "") || showSurpriseMe }

  /// Inline rename: Return saves (or runs the button's action) and closes, Esc reverts and closes —
  /// deleting a workspace that was never named, as when a new one is cancelled.
  private var nameField: some View {
    HStack(spacing: 5) {
      SidebarTextField(placeholder: "Enter title…", text: Bindable(workspace.liveState).typedTitle,
                       font: .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title3).pointSize, weight: .medium), kerning: 0.1,
                       accent: NSColor(palette.accent), autoFocus: editing == .title, focusOnDemand: true, onSubmit: mainAction,
                       onCancel: exitAction)
        // Re-created (and focused) when ⌥W / "Rename" asks for the name while the popover is already open.
        .id(editing == .title)
      if showsAction {
        SaveFromTextFieldButton(showCancelButton: showCancel, surpriseMe: showSurpriseMe, allowDelete: showDelete, action: mainAction)
      }
    }
    .padding(.leading, 10)
    .padding(.trailing, 5)
    .frame(height: Metrics.workspaceTitleHeight)
    .background(palette.background.highlighted(.low))
    .smoothCornerRadius(10)
    .accessibilityIdentifier("workspaceTitle.rename")
    .uiAnchor("workspaceSettings.name")
  }

  private func mainAction() {
    if showDelete {
      workspace.liveState.editingAttribute = nil
      app.actions.deleteWorkspace(workspace)
      return
    }
    var icon: String?
    if showSurpriseMe {
      let pick = RandomWorkspaceNames.all.randomElement() ?? ("…", "circle.fill")
      newTitle = pick.title
      icon = pick.icon
    } else if showCancel {
      newTitle = workspace.title ?? ""
      return
    }
    app.actions.editWorkspace(workspace, title: newTitle, icon: icon ?? workspace.icon ?? "")
    workspace.liveState.editingAttribute = nil
  }

  private func exitAction() {
    newTitle = workspace.title ?? ""
    app.actions.cancelNaming(workspace)
  }

  /// A click outside the settings cancels the workspace: they're still open since it was created to be named, and nothing
  /// was put in it (never named, no name typed, icon, Incognito and profile as created, nothing in it but a fresh New
  /// Page). An unnamed workspace's settings opened later never do. Beyond Esc's rule (`exitAction`): a click can land
  /// anywhere, so it never deletes a workspace in use (nor does Esc, `BrowserActions.cancelNaming`).
  static func cancelsOnClickOutside(_ workspace: Workspace) -> Bool {
    let live = workspace.liveState
    guard live.editingAttribute != nil, let created = live.untouchedSinceCreated else { return false }
    return created == .init(workspace) && workspace.title?.isEmpty != false
      && live.typedTitle.trimmingCharacters(in: .whitespaces).isEmpty && workspace.onlyContainsFreshNewPage
  }

  /// The popover closed for a click outside it: a new workspace nothing was put in (`cancelsOnClickOutside`) is cancelled
  /// as Esc cancels it, deleted, and the previous workspace comes back (click-out kept it); the click
  /// does nothing else (`NewWorkspaceClickCancel`). Anything else just closes; a typed name is kept by `onDisappear`.
  /// Called for a press in its browser window before AppKit's close (`NewWorkspaceClickCancel`), else by that close (the
  /// popover binding's setter). True: cancelled.
  @discardableResult
  static func closedByClickOutside(_ workspace: Workspace, app: AppState) -> Bool {
    let cancels = cancelsOnClickOutside(workspace)
    // A typed name is kept, here first (`onDisappear` keeps it too): settings closed by their attribute can go without
    // their content hearing onDisappear. Kept, it's the new workspace's first name, and Lazy Search opens in it.
    let typed = workspace.liveState.typedTitle.trimmingCharacters(in: .whitespaces)
    if !cancels, !typed.isEmpty, typed != workspace.title {
      app.actions.editWorkspace(workspace, title: typed, icon: workspace.icon ?? "")
    }
    workspace.liveState.editingAttribute = nil
    guard cancels else { return false }
    app.actions.deleteWorkspace(workspace, undoable: false)
    return true
  }

  private var profileRow: some View {
    HStack {
      Text("Profile").fontWeight(.medium).foregroundColor(.primary).opacity(workspace.isPrivate ? 0.5 : 1)
      Image(systemName: "questionmark.circle.fill").foregroundColor(.secondary.opacity(0.5))
        .dewToolTip(workspace.isPrivate ? WorkspaceProfileTexts.profileWhileIncognitoHint : WorkspaceProfileTexts.profileHint,
                    kind: .info)
      Spacer()
      ProfilePickerMenu(app: app, workspace: workspace, manageProfiles: {
        workspace.liveState.editingAttribute = nil
        app.commandSystem?.env.modals.present(.accountPreferences(.profiles))
      })
      .disabled(workspace.isPrivate || workspace.isPlayground)
      .opacity(workspace.isPrivate || workspace.isPlayground ? 0.5 : 1)
    }
    .uiAnchor("workspaceSettings.profile")
  }

  private func toggle(_ title: String, help: String, disabled: Bool = false, isOn: Binding<Bool>) -> some View {
    HStack {
      Text(title).fontWeight(.medium).foregroundColor(isOn.wrappedValue ? .primary : .secondary).opacity(disabled ? 0.5 : 1)
      Image(systemName: "questionmark.circle.fill").foregroundColor(.secondary.opacity(0.5)).dewToolTip(help, kind: .info)
      Spacer()
      Toggle("", isOn: isOn).toggleStyle(.switch).tint(palette.accent).scaleEffect(0.8, anchor: .trailing).labelsHidden()
        .disabled(disabled)
    }
  }
}

/// Workspace icon editor (`WorkspaceIconEditor.swift` / `IconPicker.swift`, 280 wide, shown inside the Workspace Settings
/// popover): Emojis | Icons | Custom tabs, search field, 7-column grid (33 pt, cells 35×35 r8, hover accent@0.2,
/// selection accent@0.5); picking applies live.
struct WorkspaceIconEditor: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var tab = 0
  @State private var query = ""
  @State private var linkText = ""
  @Namespace private var ns

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 0) {
        ForEach(Array(["Emojis", "Icons", "Custom"].enumerated()), id: \.offset) { i, title in
          Button { tab = i } label: {
            Text(title)
              .font(.headline.weight(.medium))
              .foregroundColor(tab == i ? palette.accent : .secondary)
              .frame(maxWidth: .infinity, minHeight: 30)
              .background {
                if tab == i { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(palette.accent.opacity(0.1)).matchedGeometryEffect(id: "tab", in: ns) }
              }
              .contentShape(Rectangle())
          }
          .buttonStyle(.dewPlain)
        }
      }
      .animationWrapper(.interactiveSpring(), value: tab)
      if tab < 2 {
        HStack(spacing: 5) {
          Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundColor(.secondary)
          TextField(tab == 0 ? "Search emojis by keyword" : "Search icons", text: $query).textFieldStyle(.plain)
          if !query.isEmpty {
            Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }.buttonStyle(.dewPlain)
          }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(palette.background.highlighted(.low)))
        ScrollView {
          LazyVGrid(columns: Array(repeating: GridItem(.fixed(33), spacing: 1), count: 7), spacing: 1,
                    pinnedViews: LiquidGlass.isAvailable ? [] : [.sectionHeaders]) {
            if tab == 0 {
              ForEach(EmojiCatalog.sections(matching: query), id: \.title) { section in
                Section {
                  ForEach(section.items, id: \.self) { emoji in cell(emoji, isEmoji: true) }
                } header: { header(section.title) }
              }
            } else {
              Section {
                ForEach(SymbolCatalog.symbols(matching: query), id: \.self) { name in cell(name, isEmoji: false) }
              } header: { header("Icons") }
            }
          }
          .frame(width: 280)
        }
        .softTopScrollEdge()
      } else {
        customTab
      }
    }
    .e2eFrame("workspaceSettings.iconPicker")
  }

  /// No band on the frosted popover from macOS 26 (it showed up on the glass), so the titles scroll with the emojis there,
  /// which fade under the top edge (`softTopScrollEdge`); before, they're pinned on the popover's solid colour.
  private func header(_ title: String) -> some View {
    Text(title).font(.subheadline.weight(.medium)).foregroundColor(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
      .background { if !LiquidGlass.isAvailable { palette.background } }
  }

  private func cell(_ value: String, isEmoji: Bool) -> some View {
    IconCell(value: value, isEmoji: isEmoji, selected: workspace.icon == value) {
      app.actions.editWorkspace(workspace, icon: value, iconURL: .some(nil))
    }
  }

  private var customTab: some View {
    VStack(spacing: 10) {
      Button {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url { storeIcon(from: url) }
      } label: {
        VStack(spacing: 8) {
          Image(systemName: "photo.badge.plus.fill").font(.system(size: 55))
          Text("Drop an image here or click to upload from files").font(.callout).multilineTextAlignment(.center)
        }
        .foregroundColor(palette.accent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.accent.opacity(0.1)))
      }
      .buttonStyle(.dewPlain)
      // Pointer action: workspace-icon-drop
      .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
        for p in providers {
          _ = p.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in storeIcon(from: url) }
          }
        }
        return true
      }
      TextField("Paste link to a website or image…", text: $linkText)
        .textFieldStyle(.roundedBorder)
        .onSubmit {
          guard let url = URL(string: linkText), url.scheme?.hasPrefix("http") == true else { return }
          let isImage = ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "ico"].contains(url.pathExtension.lowercased())
          app.actions.editWorkspace(workspace, iconURL: .some(isImage ? url : FaviconLoader.faviconURL(forSite: url)))
        }
    }
  }

  private func storeIcon(from url: URL) { app.storeWorkspaceIcon(from: url, for: workspace) }
}

struct IconCell: View {
  let value: String
  let isEmoji: Bool
  let selected: Bool
  let action: () -> Void
  @Environment(Palette.self) private var palette
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      Group {
        if isEmoji { Text(value).font(.title) } else { Image(systemName: value).font(.title2) }
      }
      .frame(width: 35, height: 35)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? palette.accent.opacity(0.5) : hovering ? palette.accent.opacity(0.2) : .clear))
      // The whole cell takes the click, not only the glyph.
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .e2eFrame("workspaceSettings.iconCell.\(value)")
    // The hovered cell, for tests (nothing outside E2E runs).
    .background { if hovering { Color.clear.e2eFrame("iconCell.hovered.\(value)") } }
  }
}

/// Tile preview while dragging a workspace (selected look).
struct WorkspaceDragPreviewView: View {
  let workspace: Workspace
  var body: some View {
    WorkspaceTileView(workspace: workspace, isSelected: true, isDropTarget: false, isDragPlaceholder: false, number: nil)
      .frame(width: 38, height: 38)
  }
}

extension View {
  /// How lit a special workspace's glyph is: Agents in the accent while a chat works or waits on the person (under its
  /// ✋); Quick and Shared with me holding pages at full strength; empty Quick and idle Agents in the quiet colour,
  /// which their tile grays further (`grayedOutWorkspaceIcon`).
  func specialWorkspaceGlyphLook(_ workspace: Workspace, accent: Color) -> some View {
    let idle = workspace.isGrayedOut && !workspace.agentsNeedYou
    let ink: AnyShapeStyle = workspace.isAgents && !idle ? AnyShapeStyle(accent) : idle ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
    return foregroundStyle(ink)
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
