import AppKit
import DewCore

/// The workspace's title above its pages (Rows/WorkspaceViews.swift's `WorkspaceTitleView`, in AppKit): its name at 15 pt
/// semibold, kerned 0.1, primary at 90 %, its first letter on the page favicons'
/// edge, its icon 5 pt after; a 36 pt pill that fills with the frame's highlight while hovered (an interactive spring; 60 % while held), and the
/// workspace settings' ⋯ at its end while hovered (0.12 s ease). A click opens the workspace's settings.
///
/// The settings open in a popover beside it (`TwinWorkspaceSettings`).
///
/// Incognito: the hat and glasses lead the name.
///
/// The ⋯ says "Workspace settings" in a tooltip while its settings aren't open; it slides in from 6 pt as it fades.
///
/// To accessibility, as today's: the title a button ("Incognito" before the name in an incognito workspace) that opens the
/// settings, the pinned extensions, then the ⋯ ("Workspace settings", `workspaceTitle.more`).
///
/// It names the workspace the column lists.
@MainActor
final class TwinWorkspaceTitle: NSView {
  private let app: AppState
  /// The pill's fill: a layer's own background in Core Animation's continuous corner, SwiftUI's
  /// `RoundedRectangle(style: .continuous).fill` byte for byte (`TwinWorkspaceRowTitle`'s fill).
  private let fill = TwinStillLayer()
  private let title = TwinLabel(labelWithString: "")
  private let icon = TwinStillLayer()
  /// Incognito's hat and glasses before the name (14 pt, primary at 80 %).
  private let hat = TwinStillLayer()
  private var hatSize = CGSize.zero
  /// The icon as last drawn (`redraw`), from the top left of its box.
  private var iconFrame: CGRect?
  private let more = TwinStillLayer()
  /// Holds the ⋯: its offset is the ⋯'s slide.
  private let moreSlide = TwinStillLayer()
  /// The ⋯'s box, for its tooltip, its frame and accessibility; clicks go to the title.
  private let moreHost = TwinTitleAXButton()
  /// The title's button to accessibility (today's `Button` around the hat, the name and the icon).
  private let titleButton = TwinTitleAXButton()
  private var moreTip: TwinToolTip?
  private var hovering = false
  /// Held (`PillPressButtonStyle`): the pill at 60 % of the highlight.
  private var pressed = false
  private var tracking: NSTrackingArea?
  private var observation: TwinObservation?
  private let settings: TwinWorkspaceSettingsPresenter
  private var shownWorkspaceID: UUID?
  /// The workspace's pinned extensions after the title (group 3's cluster; `ExtensionsTitleRowCluster`), no ⋮ menu.
  private var cluster: TwinExtensionTitleCluster?
  /// Closed by a click on this title (the popover's own outside click): that click doesn't open it again.
  private var closedAt: Date?
  /// The ⋯ shown at the last layout (its slide and fade run on a change).
  private var moreShown: Bool?
  /// The hover the pill's fill was last laid out for (its spring runs when it changes).
  private var fillHovering: Bool?

  init(app: AppState) {
    self.app = app
    settings = TwinWorkspaceSettingsPresenter(app: app)
    super.init(frame: .zero)
    TwinToolTipLane.mark(self)  // `WorkspaceTitleView`'s `.dewToolTipLane()`: its controls' tooltips keep clear of the whole row.
    wantsLayer = true
    fill.actions = ["backgroundColor": NSNull(), "cornerRadius": NSNull()]
    fill.cornerCurve = .continuous
    layer?.addSublayer(fill)
    title.lineBreakMode = .byTruncatingTail
    title.maximumNumberOfLines = 1
    // Read as the title's button, not as its own text.
    title.setAccessibilityElement(false)
    addSubview(title)
    icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(icon)
    hat.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "hidden": NSNull()]
    layer?.addSublayer(hat)
    more.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    more.opacity = 0
    moreSlide.actions = ["bounds": NSNull(), "position": NSNull()]
    moreSlide.addSublayer(more)
    layer?.addSublayer(moreSlide)
    titleButton.setAccessibilityIdentifier("workspaceTitle.settings")
    titleButton.press = { [weak self] in self?.toggleSettings() }
    titleButton.showMenu = { [weak self] in self.map { TwinAccessibility.showContextMenu(of: $0, at: $0.titleButton) } ?? false }
    addSubview(titleButton)
    moreHost.setAccessibilityLabel("Workspace settings")
    moreHost.press = { [weak self] in self?.toggleSettings() }
    moreHost.isHidden = true
    addSubview(moreHost)
    E2EViewFramesTwin.tag(moreHost, "workspaceTitle.more")
    // Both toggle the settings: a click on either that cancels a new workspace goes through (`NewWorkspaceClickCancel`).
    NewWorkspaceClickCancel.markToggle(titleButton)
    NewWorkspaceClickCancel.markToggle(moreHost)
    // Beside it, not below it over Tidy and Clear.
    moreTip = TwinToolTip(on: moreHost, app: app, side: .trailing) { [weak self] in
      guard let self, !self.shown.editing, !self.moreHost.isHidden else { return [] }
      return [DewToolTip("Workspace settings")]
    }
    E2EViewFramesTwin.tag(self, "workspaceTitle.settings")
    E2EViewFramesTwin.tag(self, "sidebar.workspaceTitle")
    settings.onClosedByClick = { [weak self] in self?.closedAt = Date() }
    shown = readShown()
    syncWorkspace()
    observation = TwinObservation(value: { [weak self] in self?.readShown() ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      let old = self.shown
      self.shown = self.readShown()
      self.syncWorkspace()
      if self.shown.icon != old.icon || self.shown.loadedIcon !== old.loadedIcon || self.shown.isPrivate != old.isPrivate
        || self.shown.incognitoIcon != old.incognitoIcon { self.redraw() }
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func isAccessibilityElement() -> Bool { false }

  /// The column's workspace: the current one (`TwinSidebar.columnWorkspace`).
  private var shownWorkspace: Workspace? { TwinSidebar.columnWorkspace(app) }

  /// What the title shows, read in its observation and kept: `layout()` reads only this.
  private struct Shown: Equatable {
    var workspace: UUID?
    var title = ""
    var isPrivate = false
    var icon: WorkspaceIcon?
    /// The icon is the incognito hat (not drawn a second time).
    var incognitoIcon = false
    /// Its image once loaded (`TwinWorkspaceIcon.loadedImage`): drawn again then, and handed to the drawing.
    var loadedIcon: NSImage?
    var editing = false
    /// The Agents workspace: its settings are Dew's (`editWorkspace` refuses them), so neither the ⋯ nor a click opens them.
    var isAgents = false
    /// What's edited: the icon picker grows the popover (`fittingSize`), which follows only when the presenter is asked
    /// again (the 🚀 cell sat below a popover still the settings' size, and a click there closed it).
    var editingAttribute: WorkspaceLiveState.EditingAttribute?
    var frameHighlight = NSColor.clear
    var dragging = false
    /// The sidebar on screen (`\.sidebarShown`): the settings open only then.
    var sidebarShown = true
    /// The extensions beside the title: the room a temporary or new one takes, and how many pinned ones show for each
    /// number that fit (`titleInlineLimit(fit:)` for 0…3; more fit counts as 3).
    var extraIconWidth: CGFloat = 0
    var inlineLimits: [Int] = []
  }

  private var shown = Shown()

  private func readShown() -> Shown {
    var shown = Shown()
    shown.frameHighlight = app.palette.frameHighlight
    shown.dragging = app.sidebar.isDragging
    shown.sidebarShown = app.layout.sidebarVisible
    guard let ws = shownWorkspace else { return shown }
    shown.workspace = ws.id
    shown.title = ws.displayTitle
    shown.isPrivate = ws.isPrivate
    shown.icon = ws.workspaceIcon
    shown.incognitoIcon = ws.icon == Workspace.incognitoIcon
    shown.loadedIcon = TwinWorkspaceIcon.loadedImage(ws.workspaceIcon)
    shown.editing = ws.liveState.editingAttribute != nil
    shown.editingAttribute = ws.liveState.editingAttribute
    shown.isAgents = ws.isAgents
    if let extensions = app.extensions {
      shown.extraIconWidth = extensions.titleExtraIconWidth(in: ws.id)
      shown.inlineLimits = (0...3).map { extensions.titleInlineLimit(fit: $0, in: ws.id) }
      _ = extensions.model.newlyInstalledID
    }
    return shown
  }

  /// Outside layout, after each change: the column shows another workspace (the popover closes, the one it was open for
  /// no longer edited; its extensions), and the settings popover opens or closes with the attribute.
  private func syncWorkspace() {
    if shownWorkspaceID != shown.workspace {
      // A click that closed the old one's settings doesn't swallow the next workspace's, unless that click cancelled it
      // (`closedByClickOutside`, the old one gone): its release on this title or ⋯ would open the previous workspace's
      // settings.
      if let old = shownWorkspaceID {
        if let old = app.library.workspace(withID: old) {
          old.liveState.editingAttribute = nil
          closedAt = nil
        }
      } else {
        closedAt = nil
      }
      shownWorkspaceID = shown.workspace
      cluster?.removeFromSuperview()
      cluster = nil
      if let ws = shownWorkspace {
        cluster = Group3Shell.titleCluster(app: app, workspace: ws, overflowMenu: false)
        if let cluster {
          // Today's ghost follows `\.sidebarShown`: the layout's observable sidebarVisible (what the shell's geometry reads), not
          // the sidebar's stored flag, which no observation sees change (the "New extension!" popover stayed up
          // beside a hidden floating sidebar, and one installed while hidden never showed).
          cluster.sidebarShown = { [weak app] in app?.layout.sidebarVisible ?? true }
          addSubview(cluster, positioned: .below, relativeTo: moreHost)
        }
      }
      redraw()
    }
    titleButton.setAccessibilityLabel((shown.isPrivate ? "Incognito, " : "") + shown.title)
    settings.update(anchor: self, workspace: shownWorkspace, sidebarShown: shown.sidebarShown)
  }

  /// Taken out of the window by the sidebar (the workspace row turned on or off): its settings close without cancelling
  /// a new workspace (`TwinWorkspaceSettingsPresenter.anchorWillLeave`).
  func settingsAnchorWillLeave() { settings.anchorWillLeave() }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    redraw()
    // The popover shows only beside a title in a window.
    if window != nil { settings.update(anchor: self, workspace: shownWorkspace, sidebarShown: shown.sidebarShown) }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    redraw()
    needsLayout = true
  }

  /// The hat and the icon drawn for the workspace, its appearance and the screen's scale (not in each layout).
  private func redraw() {
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    hat.isHidden = !shown.isPrivate
    hatSize = .zero
    if shown.isPrivate, let image = DewImage.nsImage(named: DewSymbol.incognito.rawValue) {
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
        hatSize = size
      }
    }
    // The icon (SidebarIconView: 14 pt, glyphs at their own size, wider than the box + 6 fitted, images r4), not the
    // incognito hat a second time.
    let box = Metrics.workspaceTitleIconSize
    let drawn = shown.icon.flatMap { icon in
      !(shown.isPrivate && shown.incognitoIcon)
        ? TwinWorkspaceIcon.draw(icon, loaded: shown.loadedIcon, color: nil, fontSize: 14, weight: .regular, box: box, imageCornerRadius: 4,
                                 maxGlyphWidth: box + 6, appearance: appearance, scale: scale) : nil
    }
    icon.isHidden = drawn == nil
    icon.contents = drawn?.image
    icon.contentsScale = scale
    iconFrame = drawn?.frame
    needsLayout = true
  }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("workspaceTitle.layout", launchTally) }
    super.layout()
    let shown = self.shown
    guard shown.workspace != nil else { return }
    let appearance = effectiveAppearance
    let editing = shown.editing
    fill.frame = bounds
    fill.cornerRadius = min(Metrics.tabRowCornerRadius, bounds.height / 2)
    let color: NSColor = pressed ? shown.frameHighlight.opacity(0.6)
      : editing || hovering && !shown.dragging ? shown.frameHighlight : .clear
    // `.animationWrapper(.interactiveSpring(), value: hovering)` over the pill's fill: a change in the layout the pointer
    // came or went in springs (whatever else changed with it); a press, the settings opening alone or a theme change is
    // at once, as today's.
    let hoverChanged = fillHovering != nil && fillHovering != hovering
    fillHovering = hovering
    TwinLayerMotion.replace(fill, "backgroundColor", to: color.cgColor(in: appearance), animation: hoverChanged ? AnimationPolicy.app(.interactiveSpring()) : nil)
    // Incognito: the hat and glasses first, 5 pt before the name.
    var hatWidth: CGFloat = 0
    if shown.isPrivate, hatSize != .zero {
      hat.frame = CGRect(x: Metrics.tabContentInset - 1, y: (bounds.height - hatSize.height) / 2, width: hatSize.width, height: hatSize.height)
      hatWidth = hatSize.width + 5
    }
    setTitle(shown.title)
    let box = Metrics.workspaceTitleIconSize
    let iconWidth: CGFloat = iconFrame == nil ? 0 : box
    let showsMore = (hovering || editing) && !shown.isAgents
    let moreWidth: CGFloat = showsMore ? Metrics.leftIconWidth : 0
    let leading = Metrics.tabContentInset - 1 + hatWidth
    let textSize = title.intrinsicContentSize
    // The pinned icons that fit beside the whole title, at most three (`inlineExtensions`); the ⋯'s room counts though it
    // only shows on hover.
    var clusterWidth: CGFloat = 0
    if let cluster, !shown.inlineLimits.isEmpty {
      let wholeTitle = hatWidth + ceil(textSize.width) + (iconWidth > 0 ? 5 + iconWidth : 0)
      let used = Metrics.tabContentInset - 1 + wholeTitle + 4 + Metrics.tabPadding + Metrics.leftIconWidth + shown.extraIconWidth
      let fit = Int(((bounds.width - used) / 29).rounded(.down))
      cluster.inlineLimit = shown.inlineLimits[min(max(fit, 0), shown.inlineLimits.count - 1)]
      cluster.rowWidth = bounds.width
      cluster.rowHovered = showsMore
      let size = cluster.fittingSize
      clusterWidth = size.width
      cluster.frame = CGRect(x: bounds.width - Metrics.tabPadding - moreWidth - size.width, y: (bounds.height - size.height) / 2,
                             width: size.width, height: size.height)
    }
    let available = bounds.width - leading - Metrics.tabPadding - moreWidth - clusterWidth - (iconWidth > 0 ? 5 + iconWidth : 0)
    let textWidth = min(ceil(textSize.width), max(0, available))
    // The label draws its text 2 pt in from its frame (`TwinLabel`): framed 2 pt early, the name starts where today's
    // does (it was 2 px right).
    title.frame = CGRect(x: leading - 2, y: (bounds.height - textSize.height) / 2, width: textWidth, height: ceil(textSize.height))
    if let iconFrame {
      // 5 pt after the name's own frame (the label's is 1 pt past where today's `Text` ends: measured), its
      // origin on whole pixels as SwiftUI places it (it was a pixel high).
      let scale = window?.backingScaleFactor ?? 2
      let origin = CGPoint(x: title.frame.maxX + 2 - 1 + 5, y: TwinPixel.round((bounds.height - box) / 2, scale: scale))
      icon.frame = TwinPixel.origin(iconFrame.offsetBy(dx: origin.x, dy: origin.y), scale: scale)
    }
    // The title's button: the hat, the name and the icon, up to the extensions.
    titleButton.frame = CGRect(x: 0, y: 0, width: max(0, bounds.width - Metrics.tabPadding - moreWidth - clusterWidth), height: bounds.height)
    // ⋯ turned upright, in the page rows' icon slot at the end; it slides in from 6 pt as it fades in (0.12 s ease).
    if let image = TwinSymbols.image("ellipsis", pointSize: 13, weight: .regular, color: .secondaryLabelColor, appearance: appearance,
                                     scale: window?.backingScaleFactor ?? 2) {
      image.apply(to: more)
      more.bounds = CGRect(origin: .zero, size: image.size)
      more.position = CGPoint(x: bounds.width - Metrics.tabPadding - Metrics.leftIconWidth / 2, y: bounds.midY)
      more.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2))
    }
    let motion = moreShown == nil ? nil : AnimationPolicy.app(.easeInOut(duration: 0.12))
    // Bounds and position, not `frame`: set while the slide's 6 pt translation is on, `frame` moves the layer's position
    // to make up for it, and the ⋯ ended 6 pt left once the slide came back to 0 (measured on a hovered title).
    moreSlide.bounds = CGRect(origin: .zero, size: bounds.size)
    moreSlide.position = CGPoint(x: bounds.midX, y: bounds.midY)
    // `.transition(.opacity.combined(with: .offset(x: 6)))`: in from 6 pt to the right, out to there.
    TwinLayerMotion.set(moreSlide, "transform.translation.x", to: showsMore ? 0 : 6, animation: motion)
    moreShown = showsMore
    TwinLayerMotion.set(more, "opacity", to: showsMore ? 1 : 0, animation: motion)
    moreHost.isHidden = !showsMore
    moreHost.frame = CGRect(x: bounds.width - Metrics.tabPadding - Metrics.leftIconWidth, y: 0, width: Metrics.leftIconWidth, height: bounds.height)
  }

  /// The name, its face and colour, set only when one of them changed.
  private func setTitle(_ text: String) {
    guard text != shownTitle else { return }
    shownTitle = text
    title.attributedStringValue = NSAttributedString(string: text, attributes: [
      .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
      .kern: 0.1,
      .foregroundColor: NSColor.labelColor.opacity(0.9),
    ])
  }

  private var shownTitle: String?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }

  // Held: the pill at 60 % while the pointer is down on it (`PillPressButtonStyle`).
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { setPressed(true) }
  // Pointer action: none — a button
  override func mouseDragged(with event: NSEvent) { setPressed(bounds.contains(convert(event.locationInWindow, from: nil))) }

  private func setPressed(_ on: Bool) {
    guard on != pressed else { return }
    pressed = on
    needsLayout = true
  }

  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    setPressed(false)
    guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    toggleSettings()
  }

  /// `toggleSettings`: a click that just closed the popover (outside it, on this title) doesn't open it again.
  private func toggleSettings() {
    guard let ws = shownWorkspace, !ws.isAgents else { return }
    if let closedAt, Date().timeIntervalSince(closedAt) < 0.3 { self.closedAt = nil; return }
    ws.liveState.editingAttribute = ws.liveState.editingAttribute == nil ? .settings : nil
  }

  // Pointer action: workspace-menu
  override func menu(for event: NSEvent) -> NSMenu? {
    guard let ws = shownWorkspace else { return nil }
    return TwinMenus.menu(TwinWorkspaceMenu.items(for: ws, app: app))
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .pointingHand)
  }
}

/// A button to accessibility over part of the title (its name, its ⋯): clicks go through to the title under it.
@MainActor
final class TwinTitleAXButton: NSView {
  var press: (() -> Void)?
  /// VoiceOver's "show menu" (the title's `.contextMenu`): nil, none.
  var showMenu: (() -> Bool)?
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .button }
  override func accessibilityPerformPress() -> Bool {
    press?()
    return press != nil
  }
  override func accessibilityPerformShowMenu() -> Bool { showMenu?() ?? false }
  override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
    selector == #selector(accessibilityPerformShowMenu) ? showMenu != nil : super.isAccessibilitySelectorAllowed(selector)
  }
}
