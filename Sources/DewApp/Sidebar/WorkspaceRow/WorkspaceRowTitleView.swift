import AppKit
import DewCore
import SwiftUI

/// The workspace's title with the workspace row on (`WorkspaceRowController`), laid out as a page row
/// (2026-11-10): the workspace's icon where a page's favicon is, then its name and a ⋯ (the pinned extensions are in the
/// top bar's title pill since 2026-11-26).
/// - The **icon and name** (and the room after them) are the workspaces button: hovering swaps the workspace icon
///   in-place with a downward chevron without auto-opening the row (so nothing shifts horizontally); clicking opens and
///   pins the row and switches the chevron back to the workspace icon (a click again closes it). A dot on the icon when
///   another workspace has something unread (the column showed it on its tile).
/// - The **⋯**, shown while the title is hovered, opens the workspace's settings popover (rename, icon, the rest, its
///   extensions).
struct WorkspaceRowTitleView: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.sidebarShown) private var sidebarShown
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var titleHovered = false
  @State private var settingsHovered = false
  /// A click on the ⋯ while the popover is open closes it (the popover's own outside-click close comes first).
  @State private var closedAt: Date?
  /// Reported to `WorkspaceRowController`; never read by `body`, so kept out of `@State` to avoid extra body passes.
  @State private var frames = ReportedFrames()

  @MainActor
  private final class ReportedFrames {
    var title: CGRect = .zero
    var switcher: CGRect = .zero
  }

  private var row: WorkspaceRowController { app.workspaceRow }
  private var editing: WorkspaceLiveState.EditingAttribute? { workspace.liveState.editingAttribute }

  /// The circle the icon lifts on: 6 pt round an 18 pt glyph, 3 pt inside the 36 pt title.
  static let bubble: CGFloat = 30
  /// From the icon's column (a page row's favicon column) to the name: the circle's overhang, then 5 pt clear.
  static let nameGap: CGFloat = 8
  /// The ⋯ (a page row's action).
  static let moreWidth: CGFloat = Metrics.leftIconWidth

  private var titleFill: Color {
    editing != nil || (titleHovered || tourTitleHovered) && !app.sidebar.isDragging ? palette.frameHighlight : .clear
  }

  /// Another visible workspace has an agent waiting on the person (its tile's ✋ is hidden in the closed row).
  private var othersAgentsNeedYou: Bool {
    app.library.visibleWorkspaces.contains { $0 !== workspace && $0.agentsNeedYou }
  }

  /// Another visible workspace has something unread (its tile's dot is hidden in the closed row).
  private var othersUnread: Bool {
    app.library.visibleWorkspaces.contains { $0 !== workspace && $0.showBadge }
  }

  /// Visual hover-chevron → click-press cue while the Workspaces tour step opens (or invites clicking) the closed title.
  private var tourTitleCue: HintSystem.WorkspaceTitleCue? {
    guard !row.isVisible, !app.sidebar.isDragging, editing == nil else { return nil }
    return app.hints?.tourWorkspaceTitleCue(inWindow: app.window?.windowNumber)
  }
  private var tourTitleHovered: Bool { tourTitleCue == .hoverChevron || tourTitleCue == .clickPress }
  private var tourTitlePressed: Bool { tourTitleCue == .clickPress }

  /// Hovering the closed workspace title (or the Workspaces tour cue) swaps the workspace icon in-place with a downward
  /// chevron; once clicked open (`row.isVisible`), it switches back to the workspace icon.
  private var showsChevron: Bool { (titleHovered || tourTitleCue != nil) && !row.isVisible && !app.sidebar.isDragging && editing == nil }

  /// The ⋯ shows while the title is hovered or its settings are open (not an empty place kept for it).
  /// Never on Agents (Dew's own: its name, icon and profile aren't the person's to change, `editWorkspace` refuses them).
  private var settingsShown: Bool { (titleHovered || editing != nil || tourPointsAtSettings) && !workspace.isAgents }
  /// The tour's Workspaces card names the ⋯: it shows without the pointer, lit (`HintSystem.tourShowsWorkspaceMenu`).
  private var tourPointsAtSettings: Bool { app.hints?.tourShowsWorkspaceMenu(inWindow: app.window?.windowNumber) == true }

  var body: some View {
    HStack(alignment: .center, spacing: 0) {
      switcherButton
      if settingsShown {
        settingsButton
          .transition(.opacity.combined(with: .offset(x: 6)))
      }
    }
    .animationWrapper(.easeInOut(duration: 0.12), value: settingsShown)
    .animationWrapper(.easeInOut(duration: 0.12), value: showsChevron)
    .animationWrapper(.easeInOut(duration: 0.12), value: tourTitleHovered)
    .animationWrapper(.easeOut(duration: 0.08), value: tourTitlePressed)
    .padding(.horizontal, Metrics.tabPadding)
    .frame(height: Metrics.tabPillHeight)
    // One hover for the whole title (two hovers, name and icon, didn't look polished).
    .background(
      RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
        .fill(titleFill)
        .scaleEffect(x: tourTitlePressed ? 0.985 : 1, y: tourTitlePressed ? 0.96 : 1)
    )
    // Pointer action: none — the hover look
    .onHover { titleHovered = $0 }
    // A row, as the column's title is: its tooltips go out past the whole title.
    .dewToolTipLane()
    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: WorkspaceRowSpace.space) }) { frames.title = $0; report() }
    .dewPopover(isPresented: Binding(get: { editing != nil && sidebarShown }, set: { shown in
      guard !shown, editing != nil else { return }
      workspaceRowLog.info("settings popover closed by AppKit")
      closedAt = Date()
      WorkspaceSettingsPopover.closedByClickOutside(workspace, app: app)
    }), arrowEdge: .trailing, anchorClickPassesThrough: true) {   // the whole title: its extensions' clicks go through
      WorkspaceSettingsPopover(workspace: workspace)
        .environment(\.dewToolTipInLane, false)
        .popoverFill(palette.background)
        .onAppear { app.layout.showingLeftPanelPopover = true; workspaceRowLog.info("settings popover shown") }
        .onDisappear { app.layout.showingLeftPanelPopover = false }
    }
    // Closed by its attribute (an extension opened from its tiles), it can go without its content hearing onDisappear:
    // it stayed counted as open, and the sidebar's swipes stopped (E2E, 2026-11-10).
    .onChange(of: editing == nil) { _, closed in if closed { app.layout.showingLeftPanelPopover = false } }
    .uiAnchor("sidebar.workspaceTitle")
    // Another workspace shown here: its settings' close isn't this one's, unless the click that closed them cancelled
    // the workspace (`closedByClickOutside`): its release on the ⋯ would open the previous workspace's settings.
    .onChange(of: workspace.id) { old, _ in
      guard let old = app.library.workspace(withID: old) else { return }
      old.liveState.editingAttribute = nil
      closedAt = nil
    }
  }

  // MARK: Icon and name: the workspaces button

  private var switcherButton: some View {
    // Down while the settings are open (the circle stayed up behind the popover; the pointer's moves
    // go to the popover then, so the row never hears it leave the title).
    let raised = (row.bubbleRaised || row.isPinned) && editing == nil
    let open = row.isVisible
    return Button {
      row.iconClicked()
    } label: {
      HStack(alignment: .center, spacing: 0) {
        icon(raised: raised, open: open, showsChevron: showsChevron)
          .padding(.trailing, Self.nameGap)
        if workspace.isPrivate && workspace.icon != Workspace.incognitoIcon {
          // A private workspace with an icon of its own still says so.
          DewImage.symbol(.incognito)
            .font(.system(size: 14))
            .foregroundColor(Color.primary.opacity(0.8))
            .frame(height: Metrics.tabPillHeight, alignment: .center)
            .padding(.trailing, Self.nameGap - 3)
            .accessibilityLabel("Incognito")
        }
        Text(workspace.displayTitle)
          .font(.system(size: 15, weight: .semibold))
          .kerning(0.1)
          .foregroundColor(Color.primary.opacity(0.9))
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(height: Metrics.tabPillHeight, alignment: .center)
          .e2eFrame("workspaceRow.titleText")
        Spacer(minLength: 0)
      }
      .frame(height: Metrics.tabPillHeight)
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .dewPointerStyle(.link)
    // Pointer action: workspace-menu
    .contextMenu { WorkspaceContextMenuContent(workspace: workspace) }
    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: WorkspaceRowSpace.space) }) { frames.switcher = $0; report() }
    .layoutPriority(1)
    .accessibilityLabel(open ? "Hide workspaces" : "\(workspace.displayTitle), show workspaces")
    // The ⋯ shows only on hover: VoiceOver and the keyboard reach the settings from here too.
    .accessibilityAction(named: "Workspace settings") { if !workspace.isAgents { workspace.liveState.editingAttribute = .settings } }
    .accessibilityHint(othersAgentsNeedYou ? "An agent needs you in another workspace." : othersUnread ? "Another workspace has something new." : "")
    .accessibilityIdentifier("workspaceRow.toggle")
    .uiAnchor("workspaceRow.toggle")
  }

  /// In a page row's favicon column: the workspace's icon (or downward chevron on hover while closed), its circle centred on the glyph.
  private func icon(raised: Bool, open: Bool, showsChevron: Bool) -> some View {
    ZStack {
      Group {
        if SpecialWorkspaceGlyph.glyph(for: workspace) != nil {
          WorkspaceSpecialTitleGlyph(workspace: workspace)
        } else {
          SidebarIconView(icon: workspace.workspaceIcon, font: .system(size: 14), size: Metrics.workspaceTitleIconSize,
                          ignoreSizeForIcons: true, imageCornerRadius: 4, maxGlyphWidth: Metrics.workspaceTitleIconSize + 6)
        }
      }
        .opacity(showsChevron ? 0 : 1)
        .scaleEffect(showsChevron ? 0.8 : 1)
      if showsChevron {
        Image(systemName: "chevron.down")
          .font(.system(size: 12, weight: .semibold))
          .foregroundColor(Color.primary.opacity(0.75))
          .scaleEffect(tourTitlePressed ? 0.88 : 1)
          .e2eFrame("workspaceRow.chevron")
          .transition(.opacity.combined(with: .scale(scale: 0.8)))
      }
    }
    .frame(height: Metrics.workspaceTitleIconSize)
    // The icon "bubbles up": a circle centred on the glyph itself, with room round it (the circle
    // sat tight and off-centre), the row's own material and the sidebar's emboss; the row drips from it.
    .background {
      WorkspaceTitleBubble(controller: row, raised: raised && !app.sidebar.isDragging, reduceMotion: reduceMotion)
        .frame(width: Self.bubble, height: Self.bubble)
    }
    .overlay(alignment: .topTrailing) {
      if !open {
        if othersAgentsNeedYou {
          AgentsNeedYouBadge(size: 11, ring: palette.background)
            .offset(x: 4, y: -3)
            .allowsHitTesting(false)
        } else if othersUnread {
          Circle().fill(palette.accent).frame(width: 5, height: 5).offset(x: 4, y: -3)
            .allowsHitTesting(false)
        }
      }
    }
    .frame(width: Metrics.leftIconWidth, height: Metrics.tabPillHeight, alignment: .center)
    .hintAnchor(.quickButton, when: workspace.isQuick && !open)
    .hintAnchor(.agentsHubButton, when: workspace.isAgents && !open)
    .hintAnchor(.sharedWithMeButton, when: workspace.isSharedWithMe && !open)
    .e2eFrame("workspaceRow.icon")
  }

  // MARK: ⋯: the workspace's settings

  private var settingsButton: some View {
    Button {
      // Logged (a click on the ⋯ opened nothing on their Mac; the E2E's clicks open it).
      workspaceRowLog.info("⋯ clicked: editing=\(String(describing: editing), privacy: .public) closedAt=\(closedAt.map { Date().timeIntervalSince($0) } ?? -1, privacy: .public) sidebarShown=\(sidebarShown, privacy: .public) rowVisible=\(row.isVisible, privacy: .public)")
      if let closedAt, Date().timeIntervalSince(closedAt) < 0.3 { return }
      workspace.liveState.editingAttribute = editing == nil ? .settings : nil
    } label: {
      // A page row's ⋯ (bold 13, upright dots), its whole box the button (only the dots took the
      // click).
      Image(systemName: "ellipsis").rotationEffect(.degrees(-90))
    }
    .buttonStyle(.tabIcon)
    .frame(width: Self.moreWidth)
    .padding(.vertical, Metrics.tabPadding)
    // Lit in the accent while the tour's card names it.
    .background {
      if tourPointsAtSettings {
        RoundedRectangle(cornerRadius: Metrics.tabActionCornerRadius, style: .continuous)
          .fill(palette.accent.opacity(0.22))
          .overlay(RoundedRectangle(cornerRadius: Metrics.tabActionCornerRadius, style: .continuous).strokeBorder(palette.accent, lineWidth: 1))
          .padding(.vertical, 5)
      }
    }
    // It toggles the settings: a click on it that cancels a new workspace goes through.
    .background(NewWorkspaceClickCancel.SettingsToggleArea())
    // Pointer action: none — the hover look
    .onHover { settingsHovered = $0 }
    // Gone from under the pointer (the settings closed with the title unhovered): no exit comes.
    .onDisappear { settingsHovered = false }
    // Beside it, not below it over Tidy and Clear.
    .dewToolTip(settingsHovered && editing == nil ? [DewToolTip("Workspace settings")] : [], side: .trailing)
    .accessibilityLabel("Workspace settings")
    .accessibilityIdentifier("workspaceTitle.settings")
    .uiAnchor("workspaceRow.settings")
  }

  private func report() {
    // The whole workspaces button is the hover's area and the icon's: on it the row drops 120 ms after the circle is up.
    // No part of the title edits any more (the ⋯ does), so no name area.
    row.titleLaidOut(title: frames.title, identity: frames.switcher, name: .zero, icon: frames.switcher)
  }
}

/// SwiftUI draws the shared emboss once; AppKit owns the cap's opacity and scale. Its native bounds also give the
/// drip a live anchor, independent of dropped/coalesced SwiftUI onGeometryChange reports during a swipe.
/// Reads `Palette` and `colorScheme` inside this subview only when raised, so resting Magic tab switches never
/// invalidate `WorkspaceRowTitleView` or rebuild hidden glass artwork.
private struct WorkspaceTitleBubble: View {
  let controller: WorkspaceRowController
  let raised: Bool
  let reduceMotion: Bool
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let fill = raised ? palette.background : .clear
    let glassOpacity = raised && palette.glassFrame ? palette.frameGlassFillOpacity(dark: colorScheme == .dark) : nil
    WorkspaceTitleBubbleHost(controller: controller, raised: raised, fill: fill, glassOpacity: glassOpacity,
                             reduceMotion: reduceMotion)
  }
}

private struct WorkspaceTitleBubbleHost: NSViewRepresentable {
  let controller: WorkspaceRowController
  let raised: Bool
  let fill: Color
  let glassOpacity: Double?
  let reduceMotion: Bool

  func makeNSView(context: Context) -> WorkspaceTitleBubbleView { WorkspaceTitleBubbleView() }

  func updateNSView(_ view: WorkspaceTitleBubbleView, context: Context) {
    controller.glyphAnchor = view
    view.update(fill: fill, glassOpacity: glassOpacity, environment: context.environment, raised: raised,
                animated: AnimationPolicy.app.enabled, reduceMotion: reduceMotion)
  }
}

private struct WorkspaceTitleBubbleArtwork: View {
  let fill: Color
  let glassOpacity: Double?
  let environment: EnvironmentValues?

  var body: some View {
    if let environment {
      Group {
        if let glassOpacity {
          FrameGlass(fill: fill, shape: Circle(), fillOpacity: glassOpacity)
            .environment(\.maxGlassOverDesktop, true)   // on the frame: clear over wallpaper glass (MaxGlassWallpaper)
        } else {
          Circle().fill(fill)
        }
      }
      .frame(width: WorkspaceRowTitleView.bubble, height: WorkspaceRowTitleView.bubble)
      .embossed(cornerRadius: WorkspaceRowTitleView.bubble / 2)
      .padding(8)
      .environment(\.self, environment)
    }
  }
}

private final class WorkspaceTitleBubbleView: NSView {
  private struct ArtworkKey: Equatable {
    var fill: Color
    var glassOpacity: Double?
    var colorScheme: ColorScheme
    var contrast: ColorSchemeContrast
    var displayScale: CGFloat
    var wallpaperWindow: Bool
    var parked: Bool
  }

  private let artwork = NSHostingView(rootView: WorkspaceTitleBubbleArtwork(fill: .clear, glassOpacity: nil, environment: nil))
  private let motion = FlippedView()
  private var raised: Bool?
  private var lastArtworkKey: ArtworkKey?
  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    clipsToBounds = false
    artwork.sizingOptions = []
    motion.wantsLayer = true
    motion.clipsToBounds = false
    addSubview(motion)
    motion.addSubview(artwork)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    if motion.frame != bounds || artwork.frame != bounds.insetBy(dx: -8, dy: -8) {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      motion.frame = bounds
      motion.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
      motion.layer?.position = CGPoint(x: bounds.midX, y: bounds.midY)
      artwork.frame = bounds.insetBy(dx: -8, dy: -8)
      CATransaction.commit()
    }
  }

  func update(fill: Color, glassOpacity: Double?, environment: EnvironmentValues, raised: Bool, animated: Bool, reduceMotion: Bool) {
    if raised {
      let key = ArtworkKey(fill: fill, glassOpacity: glassOpacity, colorScheme: environment.colorScheme,
                           contrast: environment.colorSchemeContrast, displayScale: environment.displayScale,
                           wallpaperWindow: environment.maxGlassWallpaperWindow, parked: environment.maxGlassParked)
      if key != lastArtworkKey {
        lastArtworkKey = key
        artwork.rootView = WorkspaceTitleBubbleArtwork(fill: fill, glassOpacity: glassOpacity, environment: environment)
      }
    }
    guard self.raised != raised, let layer = motion.layer else { return }
    let first = self.raised == nil
    self.raised = raised
    let opacity: Float = raised ? 1 : 0
    let scale: CGFloat = raised || reduceMotion ? 1 : 0.85
    let oldOpacity = layer.presentation()?.opacity ?? layer.opacity
    let oldScale = layer.presentation()?.value(forKeyPath: "transform.scale") ?? 1
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAllAnimations()
    layer.opacity = opacity
    layer.transform = CATransform3DMakeScale(scale, scale, 1)
    if animated && !first {
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = oldOpacity
      fade.toValue = opacity
      fade.duration = Motion.duration(0.09)
      layer.add(fade, forKey: "bubble.opacity")
      if !reduceMotion {
        let zoom = CABasicAnimation(keyPath: "transform.scale")
        zoom.fromValue = oldScale
        zoom.toValue = scale
        zoom.duration = Motion.duration(0.09)
        zoom.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(zoom, forKey: "bubble.scale")
      }
    }
    CATransaction.commit()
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
