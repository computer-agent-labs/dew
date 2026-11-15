import AppKit
import DewCore

/// The workspace's title above its pages (Rows/WorkspaceViews.swift's `WorkspaceTitleView`, in AppKit): its name at 15 pt
/// semibold, kerned 0.1, primary at 90 % (a quick workspace's italic at 70 %), its first letter on the page favicons'
/// edge, its icon 5 pt after; a 36 pt pill that fills with the frame's highlight while hovered (60 % while held), and the
/// workspace settings' ⋯ at its end while hovered (0.12 s ease). A click opens the workspace's settings.
///
/// The settings open in a popover beside it (`TwinWorkspaceSettings`).
///
/// Incognito: the hat and glasses lead the name.
///
/// The ⋯ says "Workspace settings" in a tooltip while its settings aren't open.
///
/// It names the workspace the column lists.
@MainActor
final class TwinWorkspaceTitle: NSView {
  private let app: AppState
  private let fill = TwinStillShapeLayer()
  private let title = TwinLabel(labelWithString: "")
  private let icon = TwinStillLayer()
  /// Incognito's hat and glasses before the name (14 pt, primary at 80 %).
  private let hat = TwinStillLayer()
  private var iconSize = CGSize.zero
  private let more = TwinStillLayer()
  /// The ⋯'s box, for its tooltip; clicks go to the title.
  private let moreHost = TwinClickThroughView()
  private var moreTip: TwinToolTip?
  private var hovering = false
  private var tracking: NSTrackingArea?
  private var observation: TwinObservation?
  private let settings: TwinWorkspaceSettingsPresenter
  private var shownWorkspaceID: UUID?
  /// The workspace's pinned extensions after the title (group 3's cluster; `ExtensionsTitleRowCluster`), no ⋮ menu.
  private var cluster: TwinExtensionTitleCluster?
  /// Closed by a click on this title (the popover's own outside click): that click doesn't open it again.
  private var closedAt: Date?

  init(app: AppState) {
    self.app = app
    settings = TwinWorkspaceSettingsPresenter(app: app)
    super.init(frame: .zero)
    TwinToolTipLane.mark(self)  // `WorkspaceTitleView`'s `.dewToolTipLane()`: its controls' tooltips keep clear of the whole row.
    wantsLayer = true
    fill.actions = ["path": NSNull(), "fillColor": NSNull()]
    layer?.addSublayer(fill)
    title.lineBreakMode = .byTruncatingTail
    title.maximumNumberOfLines = 1
    addSubview(title)
    icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(icon)
    hat.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "hidden": NSNull()]
    layer?.addSublayer(hat)
    more.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    more.opacity = 0
    layer?.addSublayer(more)
    addSubview(moreHost)
    // Beside it, not below it over Tidy and Clear.
    moreTip = TwinToolTip(on: moreHost, app: app, side: .trailing) { [weak self] in
      guard let self, let ws = self.shownWorkspace, ws.liveState.editingAttribute == nil, !self.moreHost.isHidden else { return [] }
      return [DewToolTip("Workspace settings")]
    }
    setAccessibilityIdentifier("workspaceTitle.settings")
    E2EViewFramesTwin.tag(self, "workspaceTitle.settings")
    E2EViewFramesTwin.tag(self, "sidebar.workspaceTitle")
    observation = TwinObservation(read: { [weak self] in
      guard let self, let ws = self.shownWorkspace else { return }
      _ = ws.displayTitle
      _ = ws.isPrivate
      _ = ws.workspaceIcon
      _ = ws.liveState.editingAttribute
      _ = self.app.palette.frameHighlight
      _ = self.app.layout.showLeftPanel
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

  /// The column's workspace: the current one (`TwinSidebar.columnWorkspace`).
  private var shownWorkspace: Workspace? { TwinSidebar.columnWorkspace(app) }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("workspaceTitle.layout", launchTally) }
    super.layout()
    // The column shows another workspace: the popover closes, the one it was open for no longer edited.
    if shownWorkspaceID != shownWorkspace?.id {
      if let old = shownWorkspaceID { app.library.workspace(withID: old)?.liveState.editingAttribute = nil }
      shownWorkspaceID = shownWorkspace?.id
      closedAt = nil
    }
    let wasOpen = app.layout.showingLeftPanelPopover
    settings.update(anchor: self, workspace: shownWorkspace, sidebarShown: (superview as? TwinSidebar)?.isShownOnScreen ?? true)
    if wasOpen, !app.layout.showingLeftPanelPopover { closedAt = Date() }
    guard let ws = shownWorkspace else { return }
    let appearance = effectiveAppearance
    let editing = ws.liveState.editingAttribute != nil
    fill.frame = bounds
    fill.path = TwinShapes.continuous(bounds, radius: Metrics.tabRowCornerRadius)
    fill.fillColor = (editing || hovering && !app.sidebar.isDragging ? app.palette.frameHighlight : .clear).cgColor(in: appearance)
    // Incognito: the hat and glasses first, 5 pt before the name.
    var hatWidth: CGFloat = 0
    hat.isHidden = !ws.isPrivate
    if ws.isPrivate, let image = DewImage.nsImage(named: DewSymbol.incognito.rawValue) {
      let scale = window?.backingScaleFactor ?? 2
      let aspect = image.size.width / max(1, image.size.height)
      let size = CGSize(width: 14 * aspect, height: 14)
      if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        appearance.performAsCurrentDrawingAppearance {
          TwinTint.draw(image, in: NSRect(origin: .zero, size: size), color: NSColor.labelColor.opacity(0.8))
        }
        NSGraphicsContext.restoreGraphicsState()
        hat.contents = rep.cgImage
        hat.contentsScale = scale
        hat.frame = CGRect(x: Metrics.tabContentInset - 1, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        hatWidth = size.width + 5
      }
    }
    let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
    let italic = false
    title.attributedStringValue = NSAttributedString(string: ws.displayTitle, attributes: [
      .font: italic ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font,
      .kern: 0.1,
      .foregroundColor: NSColor.labelColor.opacity(0.9),
    ])
    let alpha: CGFloat = italic ? 0.7 : 1
    title.alphaValue = alpha
    icon.opacity = Float(alpha)
    // The icon (SidebarIconView: 14 pt, glyphs at their own size, wider than the box + 6 fitted, images r4), not the
    // incognito hat a second time.
    let box = Metrics.workspaceTitleIconSize
    let showsIcon = !(ws.isPrivate && ws.icon == Workspace.incognitoIcon)
    _ = TwinWorkspaceIcon.loadedImage(ws.workspaceIcon)
    let drawn = showsIcon ? TwinWorkspaceIcon.draw(ws.workspaceIcon, color: nil, fontSize: 14, weight: .regular, box: box, imageCornerRadius: 4,
                                                   maxGlyphWidth: box + 6, appearance: appearance, scale: window?.backingScaleFactor ?? 2) : nil
    icon.isHidden = drawn == nil
    icon.contents = drawn?.image
    icon.contentsScale = window?.backingScaleFactor ?? 2
    iconSize = drawn == nil ? .zero : CGSize(width: box, height: box)
    let moreWidth: CGFloat = hovering || editing ? Metrics.leftIconWidth : 0
    let leading = Metrics.tabContentInset - 1 + hatWidth
    let textSize = title.intrinsicContentSize
    // The pinned icons that fit beside the whole title, at most three (`inlineExtensions`); the ⋯'s room counts though it
    // only shows on hover.
    if cluster?.workspaceID != ws.id {
      cluster?.removeFromSuperview()
      cluster = Group3Shell.titleCluster(app: app, workspace: ws, overflowMenu: false)
      if let cluster { addSubview(cluster) }
    }
    var clusterWidth: CGFloat = 0
    if let cluster, let extensions = app.extensions {
      let wholeTitle = hatWidth + ceil(textSize.width) + (iconSize.width > 0 ? 5 + iconSize.width : 0)
      let used = Metrics.tabContentInset - 1 + wholeTitle + 4 + Metrics.tabPadding + Metrics.leftIconWidth
        + extensions.titleExtraIconWidth(in: ws.id)
      cluster.inlineLimit = extensions.titleInlineLimit(fit: Int(((bounds.width - used) / 29).rounded(.down)), in: ws.id)
      cluster.rowWidth = bounds.width
      cluster.rowHovered = hovering || editing
      // Today's ghost follows `\.sidebarShown`: the layout's observable sidebarVisible (what the shell's geometry reads), not
      // the sidebar's stored flag, which no observation sees change (the "New extension!" popover stayed up
      // beside a hidden floating sidebar, and one installed while hidden never showed).
      cluster.sidebarShown = { [weak app] in app?.layout.sidebarVisible ?? true }
      let size = cluster.fittingSize
      clusterWidth = size.width
      cluster.frame = CGRect(x: bounds.width - Metrics.tabPadding - moreWidth - size.width, y: (bounds.height - size.height) / 2,
                             width: size.width, height: size.height)
    }
    let available = bounds.width - leading - Metrics.tabPadding - moreWidth - clusterWidth - (iconSize.width > 0 ? 5 + iconSize.width : 0)
    let textWidth = min(ceil(textSize.width), max(0, available))
    title.frame = CGRect(x: leading, y: (bounds.height - textSize.height) / 2, width: textWidth, height: ceil(textSize.height))
    if let drawn {
      let origin = CGPoint(x: title.frame.maxX + 5, y: (bounds.height - box) / 2)
      icon.frame = drawn.frame.offsetBy(dx: origin.x, dy: origin.y)
    }
    // ⋯ turned upright, in the page rows' icon slot at the end.
    if let image = TwinSymbols.image("ellipsis", pointSize: 13, weight: .regular, color: .secondaryLabelColor, appearance: appearance,
                                     scale: window?.backingScaleFactor ?? 2) {
      more.contents = image.image
      more.contentsScale = image.scale
      more.bounds = CGRect(origin: .zero, size: image.size)
      more.position = CGPoint(x: bounds.width - Metrics.tabPadding - Metrics.leftIconWidth / 2, y: bounds.midY)
      more.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2))
    }
    TwinLayerMotion.set(more, "opacity", to: hovering || editing ? 1 : 0, animation: AnimationPolicy.app(.easeInOut(duration: 0.12)))
    moreHost.isHidden = !(hovering || editing)
    moreHost.frame = CGRect(x: bounds.width - Metrics.tabPadding - Metrics.leftIconWidth, y: 0, width: Metrics.leftIconWidth, height: bounds.height)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
  override func mouseDown(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) {
    guard bounds.contains(convert(event.locationInWindow, from: nil)), let ws = shownWorkspace else { return }
    // A click that just closed the popover (outside it, on this title) doesn't open it again.
    if let closedAt, Date().timeIntervalSince(closedAt) < 0.3 { self.closedAt = nil; return }
    ws.liveState.editingAttribute = ws.liveState.editingAttribute == nil ? .settings : nil
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let ws = shownWorkspace else { return nil }
    return TwinMenus.menu(TwinWorkspaceMenu.items(for: ws, app: app))
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .pointingHand)
  }
}
