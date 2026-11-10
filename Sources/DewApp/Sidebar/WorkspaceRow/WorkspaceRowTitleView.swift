import AppKit
import DewCore
import SwiftUI

/// The workspace's title with the workspace row on (`WorkspaceRowController`): two controls where there was one, so a
/// click to edit never opens the row by mistake.
/// - The **name** opens the workspace's settings popover at once (rename, icon, the rest), as the whole title did.
/// - The **icon**, with a faint ⌄ beside it, is the workspaces button: it opens the row and pins it (a click again closes
///   it). Its chip lifts with the sidebar's emboss as the pointer comes onto the title ("the icon bubbles up"), and the
///   row's drop falls from it. A dot on it when another workspace has something unread (the column showed it on its tile).
/// The pinned extensions keep their place at the row's right end and don't open the row.
struct WorkspaceRowTitleView: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.sidebarShown) private var sidebarShown
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  @State private var width: CGFloat = 250
  @State private var nameHovered = false
  @State private var iconHovered = false
  @State private var namePressed = false
  @State private var titleHovered = false
  /// A click on the name while the popover is open closes it (the popover's own outside-click close comes first).
  @State private var closedAt: Date?
  @State private var titleFrame: CGRect = .zero
  @State private var identityFrame: CGRect = .zero
  @State private var nameFrame: CGRect = .zero
  @State private var iconFrame: CGRect = .zero

  private var row: WorkspaceRowController { app.workspaceRow }
  private var editing: WorkspaceLiveState.EditingAttribute? { workspace.liveState.editingAttribute }

  /// The circle the icon lifts on: 6 pt round an 18 pt glyph, 3 pt inside the 36 pt title.
  static let bubble: CGFloat = 30
  /// From the glyph to the ⌄: the circle's 6 pt, then 5 pt clear.
  static let chevronGap: CGFloat = 11

  private var titleFill: Color {
    if namePressed { return palette.frameHighlight.opacity(0.6) }
    return editing != nil || titleHovered && !app.sidebar.isDragging ? palette.frameHighlight : .clear
  }

  /// Another visible workspace has something unread (its tile's dot is hidden in the closed row).
  private var othersUnread: Bool {
    app.library.visibleWorkspaces.contains { $0 !== workspace && $0.showBadge }
  }

  var body: some View {
    HStack(spacing: 0) {
      HStack(spacing: 1) {
        if workspace.isPrivate {
          DewImage.symbol(.incognito)
            .font(.system(size: 14))
            .foregroundColor(Color.primary.opacity(0.8))
            .frame(height: Metrics.workspaceTitleIconSize)
            .padding(.leading, Metrics.tabContentInset - 1)
            .accessibilityLabel("Incognito")
        }
        nameButton
        iconButton
      }
      .onGeometryChange(for: CGRect.self, of: { $0.frame(in: WorkspaceRowSpace.space) }) { identityFrame = $0; report() }
      Spacer(minLength: 0)
      ExtensionsTitleRowCluster(workspace: workspace, rowWidth: width, rowHovered: titleHovered || editing != nil)
        .padding(.trailing, Metrics.tabPadding)
    }
    .frame(height: Metrics.tabPillHeight)
    // One hover for the whole title, as before the row (two hovers, name and icon, didn't look polished).
    .background(RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous).fill(titleFill))
    .onHover { titleHovered = $0 }
    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: WorkspaceRowSpace.space) }) { titleFrame = $0; report() }
    .popover(isPresented: Binding(get: { editing != nil && sidebarShown }, set: { shown in
      guard !shown, editing != nil else { return }
      closedAt = Date()
      workspace.liveState.editingAttribute = nil
    }), arrowEdge: .trailing) {
      WorkspaceSettingsPopover(workspace: workspace)
        .popoverFill(palette.background)
        .onAppear { app.layout.showingLeftPanelPopover = true }
        .onDisappear { app.layout.showingLeftPanelPopover = false }
    }
    .e2eFrame("sidebar.workspaceTitle")
    .onChange(of: workspace.id) { old, _ in
      app.library.workspace(withID: old)?.liveState.editingAttribute = nil
      closedAt = nil
    }
  }

  // MARK: Name

  private var nameButton: some View {
    Button {
      if let closedAt, Date().timeIntervalSince(closedAt) < 0.3 { return }
      workspace.liveState.editingAttribute = editing == nil ? .settings : nil
    } label: {
      Text(workspace.displayTitle)
        .font(.system(size: 15, weight: .semibold))
        .kerning(0.1)
        .foregroundColor(Color.primary.opacity(0.9))
        .lineLimit(1)
        .truncationMode(.tail)
        // The first letter on the page favicons' edge, as today's title (`WorkspaceTitleView`).
        .padding(.leading, workspace.isPrivate ? 4 : Metrics.tabContentInset - 1)
        .padding(.trailing, 2)
        .frame(height: Metrics.tabPillHeight)
        .contentShape(Rectangle())
    }
    .buttonStyle(TitlePressStyle(pressed: $namePressed))
    .dewPointerStyle(.link)
    .onHover { nameHovered = $0 }
    .topBarToolTip(nameHovered && editing == nil ? [TopBarToolTip("Workspace settings")] : [], placement: .below)
    .contextMenu { WorkspaceContextMenuContent(workspace: workspace) }
    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: WorkspaceRowSpace.space) }) { nameFrame = $0; report() }
    .layoutPriority(1)
    .accessibilityLabel("\(workspace.displayTitle), workspace settings")
    .accessibilityIdentifier("workspaceTitle.settings")
    .e2eFrame("workspaceRow.name")
  }

  // MARK: Icon

  private var iconButton: some View {
    // Down while the name is pressed and its settings are open (the circle stayed up behind the
    // popover; the pointer's moves go to the popover then, so the row never hears it leave the title).
    let raised = (row.bubbleRaised || row.isPinned) && editing == nil && !namePressed
    let open = row.isVisible
    return Button {
      row.iconClicked()
    } label: {
      // The ⌄ clear of the raised circle (6 pt past the glyph each side), with room to spare (2026-11-10).
      HStack(spacing: Self.chevronGap) {
        Group {
          if workspace.isPrivate && workspace.icon == Workspace.incognitoIcon {
            // The hat and glasses already lead the title: the row's control still needs a glyph.
            Image(systemName: "square.grid.2x2").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
          } else {
            SidebarIconView(icon: workspace.workspaceIcon, font: .system(size: 14), size: Metrics.workspaceTitleIconSize,
                            ignoreSizeForIcons: true, imageCornerRadius: 4, maxGlyphWidth: Metrics.workspaceTitleIconSize + 6)
          }
        }
        .frame(height: Metrics.workspaceTitleIconSize)
        // The icon "bubbles up": a circle centred on the glyph itself, with room round it (the circle
        // sat tight and off-centre), the row's own material and the sidebar's emboss; the row drips from it.
        .background {
          WorkspaceTitleBubble(controller: row, raised: raised && !app.sidebar.isDragging,
                               fill: palette.background,
                               glassOpacity: palette.glassFrame ? palette.frameGlassFillOpacity(dark: colorScheme == .dark) : nil,
                               reduceMotion: reduceMotion)
            .frame(width: Self.bubble, height: Self.bubble)
        }
        // Gone while the row is out (2026-11-08); its room stays, so nothing moves. The page rows' action size
        // and ink (done, lock, ⋯: bold 13, primary 60 % at 85 % until hovered; 2026-11-10), fading with the circle.
        Image(systemName: "chevron.down")
          .font(.system(size: 13, weight: .bold))
          .foregroundStyle(Color.primary.opacity(open ? 0 : raised ? 0.6 : 0.5))
          .animationWrapper(.easeOut(duration: 0.09), value: open)
          .animationWrapper(.easeOut(duration: 0.09), value: raised)
      }
      .padding(.leading, 8)
      .padding(.trailing, 4)
      .frame(height: Metrics.tabPillHeight)
      .overlay(alignment: .topTrailing) {
        if othersUnread && !open {
          Circle().fill(palette.accent).frame(width: 5, height: 5).offset(x: -2, y: 3)
            .allowsHitTesting(false)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .dewPointerStyle(.link)
    .onHover { iconHovered = $0 }
    .topBarToolTip(iconHovered && !open ? [TopBarToolTip("Workspaces", shortcut: [])] : [], placement: .below)
    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: WorkspaceRowSpace.space) }) { iconFrame = $0; report() }
    .accessibilityLabel(open ? "Hide workspaces" : "Show workspaces")
    .accessibilityHint(othersUnread ? "Another workspace has something new." : "")
    .accessibilityIdentifier("workspaceRow.toggle")
    .e2eFrame("workspaceRow.toggle")
  }

  private func report() {
    row.titleLaidOut(title: titleFrame, identity: identityFrame, name: nameFrame, icon: iconFrame)
  }
}

/// Draws nothing and doesn't scale: the name's chip shows the press.
private struct TitlePressStyle: ButtonStyle {
  @Binding var pressed: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .onChange(of: configuration.isPressed) { _, isPressed in pressed = isPressed }
  }
}

/// SwiftUI draws the shared emboss once; AppKit owns the cap's opacity and scale. Its native bounds also give the
/// drip a live anchor, independent of dropped/coalesced SwiftUI onGeometryChange reports during a swipe.
private struct WorkspaceTitleBubble: NSViewRepresentable {
  let controller: WorkspaceRowController
  let raised: Bool
  /// The row's own look: the sidebar's colour (which follows Magic and the theme by itself), as the frame's glass on a
  /// glass frame (`glassOpacity`).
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

private final class WorkspaceTitleBubbleView: NSView {
  private let artwork = NSHostingView(rootView: AnyView(EmptyView()))
  private let motion = FlippedView()
  private var raised: Bool?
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
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    motion.frame = bounds
    motion.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
    motion.layer?.position = CGPoint(x: bounds.midX, y: bounds.midY)
    artwork.frame = bounds.insetBy(dx: -8, dy: -8)
    CATransaction.commit()
  }

  func update(fill: Color, glassOpacity: Double?, environment: EnvironmentValues, raised: Bool, animated: Bool, reduceMotion: Bool) {
    let circle = Group {
      if let glassOpacity {
        FrameGlass(fill: fill, shape: Circle(), fillOpacity: glassOpacity)
      } else {
        Circle().fill(fill)
      }
    }
    artwork.rootView = AnyView(circle
      .frame(width: WorkspaceRowTitleView.bubble, height: WorkspaceRowTitleView.bubble)
      .embossed(cornerRadius: WorkspaceRowTitleView.bubble / 2).padding(8).environment(\.self, environment))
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
      fade.duration = 0.09
      layer.add(fade, forKey: "bubble.opacity")
      if !reduceMotion {
        let zoom = CABasicAnimation(keyPath: "transform.scale")
        zoom.fromValue = oldScale
        zoom.toValue = scale
        zoom.duration = 0.09
        zoom.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(zoom, forKey: "bubble.scale")
      }
    }
    CATransaction.commit()
  }
}
