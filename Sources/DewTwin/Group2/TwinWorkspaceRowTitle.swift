import AppKit
import DewCore

/// The workspace's title with the workspace row on (Sidebar/WorkspaceRow/WorkspaceRowTitleView.swift's
/// `WorkspaceRowTitleView` and `WorkspaceTitleBubble`, in AppKit), laid out as a page row: the workspace's icon where a
/// page's favicon is, then its name, then the pinned extensions and a ⋯.
/// - The **icon and name** (and the room after them) are the workspaces button: resting on them drops the row, a click
///   pins it (a click again closes it). The icon "bubbles up" with the sidebar's emboss as the pointer comes on, and the
///   row's drop falls from it. A dot on it when another workspace has something unread.
/// - The **⋯**, shown while the title is hovered, opens the workspace's settings popover (`TwinWorkspaceSettingsPresenter`).
///
/// It reports its places to `WorkspaceRowController` (`titleLaidOut`) in the column's coordinates (the swipe view's, as
/// today's named space), and its bubble is the controller's `glyphAnchor`.
///
/// The pinned extensions sit between the name and the ⋯ (group 3's cluster, `ExtensionsTitleRowCluster` without its ⋮).
@MainActor
final class TwinWorkspaceRowTitle: NSView {
  private let app: AppState
  private let fill = TwinStillShapeLayer()
  private let name = TwinLabel(labelWithString: "")
  private let icon = TwinStillLayer()
  private let hat = TwinStillLayer()
  private let dot = TwinStillLayer()
  private let bubble = Bubble()
  private let more = MoreButton()
  /// The workspaces button's frame for the E2E suites (`workspaceRow.toggle`): drawn nothing, never hit.
  private let switcherMark = Mark()
  private var hovering = false
  private var tracking: NSTrackingArea?
  private var observation: TwinObservation?
  private let settings: TwinWorkspaceSettingsPresenter
  private var shownWorkspaceID: UUID?
  /// A click on the ⋯ while the popover is open closes it (the popover's own outside-click close comes first).
  private var closedAt: Date?
  private var shownSettings: Bool?
  private var shownFill: Bool?
  private var mouseDownInSwitcher = false
  /// The workspace's pinned extensions (group 3's), at most three beside the whole name.
  private var cluster: TwinExtensionTitleCluster?
  private var clusterMoved: Bool?
  /// The workspaces button: the icon, the name and the room after them (the title less the ⋯ and the extensions).
  private var switcherFrame: CGRect = .zero

  private var row: WorkspaceRowController { app.workspaceRow }

  /// The circle the icon lifts on: 6 pt round an 18 pt glyph, 3 pt inside the 36 pt title.
  static let bubble: CGFloat = 30
  /// From the icon's column (a page row's favicon column) to the name: the circle's overhang, then 5 pt clear.
  static let nameGap: CGFloat = 8
  static let moreWidth: CGFloat = Metrics.leftIconWidth

  init(app: AppState) {
    self.app = app
    settings = TwinWorkspaceSettingsPresenter(app: app)
    super.init(frame: .zero)
    TwinToolTipLane.mark(self)  // `WorkspaceRowTitleView`'s `.dewToolTipLane()`: its controls' tooltips keep clear of the whole row.
    wantsLayer = true
    fill.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(fill)
    addSubview(bubble)
    for l in [icon, hat, dot] {
      l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
      layer?.addSublayer(l)
    }
    icon.zPosition = 5
    hat.zPosition = 5
    dot.zPosition = 6
    dot.cornerRadius = 2.5
    name.lineBreakMode = .byTruncatingTail
    name.maximumNumberOfLines = 1
    name.isSelectable = false
    addSubview(name)
    more.app = app
    more.action = { [weak self] in self?.moreClicked() }
    more.wantsLayer = true
    more.layer?.opacity = 0
    addSubview(more)
    addSubview(switcherMark)
    E2EViewFramesTwin.tag(switcherMark, "workspaceRow.toggle")
    row.glyphAnchor = bubble
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityIdentifier("workspaceRow.toggle")
    E2EViewFramesTwin.tag(self, "sidebar.workspaceTitle")
    observation = TwinObservation(read: { [weak self] in
      guard let self, let ws = self.app.currentWorkspace else { return }
      _ = ws.displayTitle
      _ = ws.isPrivate
      _ = ws.workspaceIcon
      _ = TwinWorkspaceIcon.loadedImage(ws.workspaceIcon)
      _ = ws.liveState.editingAttribute
      _ = self.app.library.visibleWorkspaces.map(\.showBadge)
      _ = self.row.bubbleRaised
      _ = self.row.isPinned
      _ = self.row.isVisible
      _ = self.app.sidebar.isDragging
      _ = self.app.palette.frameHighlight
      _ = self.app.palette.background
      _ = self.app.palette.glassFrame
      _ = self.app.palette.accent
      _ = self.app.layout.sidebarVisible
      if let extensions = self.app.extensions {
        _ = extensions.model.pinnedExtensions(in: ws.id).count
        _ = extensions.model.newlyInstalledID
        _ = extensions.openExtensionID(in: ws.id)
      }
    }, changed: { [weak self] _ in self?.needsLayout = true })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var editing: WorkspaceLiveState.EditingAttribute? { app.currentWorkspace?.liveState.editingAttribute }
  /// The ⋯ shows while the title is hovered or its settings are open.
  private var settingsShown: Bool { hovering || editing != nil }

  /// Another visible workspace has something unread (its tile's dot is hidden in the closed row).
  private var othersUnread: Bool {
    guard let ws = app.currentWorkspace else { return false }
    return app.library.visibleWorkspaces.contains { $0 !== ws && $0.showBadge }
  }

  override func layout() {
    super.layout()
    guard let ws = app.currentWorkspace else { return }
    // Another workspace in the column: the one whose settings were open is no longer edited.
    if shownWorkspaceID != ws.id {
      if let old = shownWorkspaceID { app.library.workspace(withID: old)?.liveState.editingAttribute = nil }
      shownWorkspaceID = ws.id
      closedAt = nil
    }
    let wasOpen = app.layout.showingLeftPanelPopover
    settings.update(anchor: self, workspace: ws, sidebarShown: app.layout.sidebarVisible)
    if wasOpen, !app.layout.showingLeftPanelPopover { closedAt = Date() }
    if row.glyphAnchor !== bubble { row.glyphAnchor = bubble }
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let palette = app.palette
    let motion = AnimationPolicy.app(.easeInOut(duration: 0.12))
    // The title's fill: the frame's highlight while hovered (not during a drag) or while its settings are open.
    let filled = editing != nil || hovering && !app.sidebar.isDragging
    fill.frame = bounds
    fill.path = TwinShapes.continuous(bounds, radius: Metrics.tabRowCornerRadius)
    let fillColor = (filled ? palette.frameHighlight : .clear).cgColor(in: appearance)
    if shownFill == nil || shownFill == filled { TwinLayerMotion.replace(fill, "fillColor", to: fillColor, animation: nil) }
    else { TwinLayerMotion.replace(fill, "fillColor", to: fillColor, animation: motion) }
    shownFill = filled
    // The ⋯ (a page row's action: its whole box the button), the extensions moving over for it.
    let showsMore = settingsShown
    let moreFrame = CGRect(x: bounds.width - Metrics.tabPadding - Self.moreWidth, y: 0, width: Self.moreWidth, height: bounds.height)
    more.frame = moreFrame
    more.editing = editing != nil
    if shownSettings != showsMore {
      let animated = shownSettings != nil
      shownSettings = showsMore
      // `.transition(.opacity.combined(with: .offset(x: 6)))`.
      TwinLayerMotion.set(more.layer!, "opacity", to: showsMore ? 1 : 0, animation: animated ? motion : nil)
      TwinLayerMotion.replace(more.layer!, "transform", to: NSValue(caTransform3D: showsMore ? CATransform3DIdentity : CATransform3DMakeTranslation(6, 0, 0)),
                              animation: animated ? motion : nil)
      more.isEnabledButton = showsMore
    }
    // The pinned extensions before the ⋯ (moving over for it), as many as fit beside the whole name, at most three; the ⋯'s
    // room counts though it shows only on hover, so the pointer coming on never takes an icon away.
    if cluster?.workspaceID != ws.id {
      cluster?.removeFromSuperview()
      cluster = Group3Shell.titleCluster(app: app, workspace: ws, overflowMenu: false)
      // A new workspace's icons come in place, not sliding from the corner.
      clusterMoved = nil
      if let cluster { addSubview(cluster) }
    }
    let end = showsMore ? moreFrame.minX : bounds.width - Metrics.tabPadding
    var clusterWidth: CGFloat = 0
    if let cluster, let extensions = app.extensions {
      let hatRoom: CGFloat = ws.isPrivate && ws.icon != Workspace.incognitoIcon ? 17 + Self.nameGap - 3 : 0
      let nameWidth = ceil(NSAttributedString(string: ws.displayTitle, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .kern: 0.1])
        .size().width)
      let used = 2 * Metrics.tabPadding + Metrics.leftIconWidth + Self.nameGap + hatRoom + nameWidth + 4 + Self.moreWidth
        + extensions.titleExtraIconWidth(in: ws.id)
      cluster.inlineLimit = extensions.titleInlineLimit(fit: Int(((bounds.width - used) / 29).rounded(.down)), in: ws.id)
      cluster.rowWidth = bounds.width
      cluster.rowHovered = settingsShown
      cluster.sidebarShown = { [weak app] in app?.layout.sidebarVisible ?? true }
      let size = cluster.fittingSize
      clusterWidth = size.width
      let animated = clusterMoved != nil && clusterMoved != showsMore
      clusterMoved = showsMore
      TwinLayerMotion.set(cluster, frame: CGRect(x: end - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height),
                          animation: animated ? motion : nil)
    }
    // The workspaces button: the title less the ⋯ when it shows and the extensions.
    let trailing = end - clusterWidth
    switcherFrame = CGRect(x: Metrics.tabPadding, y: 0, width: max(0, trailing - Metrics.tabPadding), height: bounds.height)
    switcherMark.frame = switcherFrame
    // The icon in a page row's favicon column (14 pt, glyphs at their own size, wider than the box + 6 fitted, images r4).
    let box = Metrics.workspaceTitleIconSize
    _ = TwinWorkspaceIcon.loadedImage(ws.workspaceIcon)
    let drawn = TwinWorkspaceIcon.draw(ws.workspaceIcon, color: nil, fontSize: 14, weight: .regular, box: box, imageCornerRadius: 4,
                                       maxGlyphWidth: box + 6, appearance: appearance, scale: scale)
    let column = CGRect(x: Metrics.tabPadding, y: 0, width: Metrics.leftIconWidth, height: bounds.height)
    var glyph = CGRect(x: column.midX - box / 2, y: (bounds.height - box) / 2, width: box, height: box)
    if let drawn {
      icon.contents = drawn.image
      icon.contentsScale = scale
      // The glyph's box, centred in the column (a wider glyph takes its own width).
      let w = max(box, drawn.frame.width)
      glyph = CGRect(x: column.midX - w / 2, y: (bounds.height - box) / 2, width: w, height: box)
      icon.frame = drawn.frame.offsetBy(dx: glyph.minX + (w - box) / 2, dy: glyph.minY)
    }
    icon.isHidden = drawn == nil
    // The bubble: a 30 pt circle centred on the glyph itself.
    bubble.frame = CGRect(x: glyph.midX - Self.bubble / 2, y: glyph.midY - Self.bubble / 2, width: Self.bubble, height: Self.bubble)
    let raised = (row.bubbleRaised || row.isPinned) && editing == nil && !app.sidebar.isDragging
    bubble.update(fill: palette.background, glassOpacity: palette.glassFrame ? palette.frameGlassFillOpacity(dark: ColorMath.isDark(appearance)) : nil,
                  dark: ColorMath.isDark(appearance), raised: raised, animated: AnimationPolicy.app.enabled,
                  reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    // The dot when another workspace has something new and the row is closed: 5 pt, the accent, 4 right and 3 up from the
    // glyph's top-right corner.
    dot.isHidden = !(othersUnread && !row.isVisible)
    dot.backgroundColor = palette.accent.cgColor(in: appearance)
    dot.frame = CGRect(x: glyph.maxX - 5 + 4, y: glyph.minY - 3, width: 5, height: 5)
    // Incognito with an icon of its own: the hat and glasses after the icon (14 pt, primary at 80 %), 3 pt closer to the name.
    var x = column.maxX + Self.nameGap
    hat.isHidden = !(ws.isPrivate && ws.icon != Workspace.incognitoIcon)
    if !hat.isHidden, let image = DewImage.nsImage(named: DewSymbol.incognito.rawValue),
       let tinted = TwinWorkspaceRowTile.tint(image, NSColor.labelColor.opacity(0.8), pointSize: 14, appearance: appearance, scale: scale) {
      hat.contents = tinted.image
      hat.contentsScale = scale
      hat.frame = CGRect(x: x, y: (bounds.height - tinted.size.height) / 2, width: tinted.size.width, height: tinted.size.height)
      x += tinted.size.width - 3 + Self.nameGap
    }
    // The name: 15 pt semibold, kerned 0.1, primary at 90 % (a quick workspace's italic at 70 %).
    let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
    let italic = false
    name.attributedStringValue = NSAttributedString(string: ws.displayTitle, attributes: [
      .font: italic ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font,
      .kern: 0.1,
      .foregroundColor: NSColor.labelColor.opacity(0.9),
    ])
    name.alphaValue = italic ? 0.7 : 1
    let size = name.intrinsicContentSize
    // All the room to the button's end (left-aligned, cut with … only past it): a width measured to the glyph cut the last letter.
    name.frame = CGRect(x: x - 2, y: (bounds.height - ceil(size.height)) / 2, width: max(0, switcherFrame.maxX - x + 2),
                        height: ceil(size.height))
    setAccessibilityLabel(row.isVisible ? "Hide workspaces" : "\(ws.displayTitle), show workspaces")
    setAccessibilityHelp(othersUnread ? "Another workspace has something new." : "")
    report()
  }

  /// The whole workspaces button is the hover's area and the icon's: on it the row drops 120 ms after the circle is up.
  private func report() {
    let column: NSView? = (row.swipe.view as NSView?) ?? row.sidebarAnchor
    guard let column, column.window === window, window != nil else { return }
    let title = convert(bounds, to: column)
    let switcher = convert(switcherFrame, to: column)
    row.titleLaidOut(title: title, identity: switcher, name: .zero, icon: switcher)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    needsLayout = true
  }

  override func setFrameOrigin(_ newOrigin: NSPoint) {
    super.setFrameOrigin(newOrigin)
    // Moved without resizing (the applets above changed): the controller hears the new place.
    needsLayout = true
  }

  // MARK: Pointer

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // One hover for the whole title.
  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }

  override func mouseDown(with event: NSEvent) {
    mouseDownInSwitcher = switcherFrame.contains(convert(event.locationInWindow, from: nil))
  }

  override func mouseUp(with event: NSEvent) {
    defer { mouseDownInSwitcher = false }
    guard mouseDownInSwitcher, switcherFrame.contains(convert(event.locationInWindow, from: nil)) else { return }
    row.iconClicked()
  }

  override func accessibilityPerformPress() -> Bool {
    row.iconClicked()
    return true
  }

  /// The ⋯ shows only on hover: VoiceOver and the keyboard reach the settings from here too.
  override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
    [NSAccessibilityCustomAction(name: "Workspace settings") { [weak self] in
      self?.app.currentWorkspace?.liveState.editingAttribute = .settings
      return true
    }]
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let ws = app.currentWorkspace, switcherFrame.contains(convert(event.locationInWindow, from: nil)) else { return nil }
    return TwinMenus.menu(TwinWorkspaceMenu.items(for: ws, app: app))
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(switcherFrame, cursor: .pointingHand)
  }

  private func moreClicked() {
    guard let ws = app.currentWorkspace else { return }
    if let closedAt, Date().timeIntervalSince(closedAt) < 0.3 { return }
    ws.liveState.editingAttribute = ws.liveState.editingAttribute == nil ? .settings : nil
  }

  // MARK: Pieces

  final class Mark: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
  }

  /// The ⋯ (`.buttonStyle(.tabIcon)`: a page row's ⋯, bold 13, upright dots), its tooltip "Workspace settings" while
  /// hovered and the settings closed.
  final class MoreButton: NSView {
    weak var app: AppState?
    var action: (() -> Void)?
    var isEnabledButton = false { didSet { if isEnabledButton != oldValue { TwinPointer.refresh(self) } } }
    var editing = false { didSet { if editing != oldValue { tooltip?.dismiss() } } }
    private let dots = TwinStillLayer()
    private var tracking: NSTrackingArea?
    private(set) var hovering = false
    private var tooltip: TwinToolTip?

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      dots.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(dots)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel("Workspace settings")
      setAccessibilityIdentifier("workspaceTitle.settings")
      E2EViewFramesTwin.tag(self, "workspaceRow.settings")
      TwinPointer.button(self) { [weak self] in self?.isEnabledButton ?? false }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if tooltip == nil, window != nil {
        // Beside it, not below it over Tidy and Clear.
        tooltip = TwinToolTip(on: self, app: app, side: .trailing) { [weak self] in
          guard let self, self.hovering, !self.editing else { return [] }
          return [DewToolTip("Workspace settings")]
        }
      }
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      if let image = TwinSymbols.image("ellipsis", pointSize: 13, weight: .bold, color: hovering ? .labelColor : .secondaryLabelColor,
                                       appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
        dots.contents = image.image
        dots.contentsScale = image.scale
        dots.bounds = CGRect(origin: .zero, size: image.size)
        dots.position = CGPoint(x: bounds.midX, y: bounds.midY)
        dots.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2))
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { isEnabledButton ? super.hitTest(point) : nil }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      // Gone from under the pointer (the settings closed with the title unhovered): no exit comes.
      if newWindow == nil { hovering = false }
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      guard isEnabledButton, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      action?()
    }
    override func accessibilityPerformPress() -> Bool { action?(); return true }
  }

  /// `WorkspaceTitleBubbleView`: the circle the icon lifts on, the row's own material (the sidebar's colour, the frame's
  /// glass on a glass frame) with the sidebar's emboss; its opacity (0.09 s) and its scale (0.85 → 1, ease out, 0.09 s;
  /// none with Reduce Motion) on Core Animation. Its native bounds are the drip's live anchor. Never takes the pointer.
  final class Bubble: NSView {
    private let motion = NSView()
    private let circle = TwinStillShapeLayer()
    private let emboss = TwinEmboss()
    private var glass: NSView?
    private let glassFill = NSView()
    private var raised: Bool?
    private var dark = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      clipsToBounds = false
      motion.wantsLayer = true
      motion.clipsToBounds = false
      addSubview(motion)
      circle.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
      motion.layer?.addSublayer(emboss.shadow)
      motion.layer?.addSublayer(circle)
      motion.layer?.addSublayer(emboss.light)
      emboss.light.zPosition = 10
      glassFill.wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
      super.layout()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      motion.frame = bounds
      // Scaled about its centre.
      motion.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
      motion.layer?.position = CGPoint(x: bounds.midX, y: bounds.midY)
      circle.frame = motion.bounds
      circle.path = CGPath(ellipseIn: motion.bounds, transform: nil)
      glass?.frame = motion.bounds
      glassFill.frame = glass?.bounds ?? .zero
      emboss.update(rect: motion.bounds, cornerRadius: bounds.width / 2, dark: dark, isOn: true)
      CATransaction.commit()
    }

    func update(fill: NSColor, glassOpacity: Double?, dark: Bool, raised: Bool, animated: Bool, reduceMotion: Bool) {
      let appearance = effectiveAppearance
      if self.dark != dark { self.dark = dark; needsLayout = true }
      if let glassOpacity, #available(macOS 26, *) {
        let view = (glass as? NSGlassEffectView) ?? {
          let view = NSGlassEffectView()
          view.contentView = glassFill
          motion.addSubview(view)
          glass = view
          needsLayout = true
          return view
        }()
        view.cornerRadius = TwinWorkspaceRowTitle.bubble / 2
        glassFill.layer?.backgroundColor = fill.cgColor(in: appearance)
        glassFill.alphaValue = glassOpacity
        circle.isHidden = true
      } else {
        glass?.removeFromSuperview()
        glass = nil
        circle.isHidden = false
        circle.fillColor = fill.cgColor(in: appearance)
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
        ShellPerfCounters.motion(0.09)
      }
      CATransaction.commit()
    }
  }
}
