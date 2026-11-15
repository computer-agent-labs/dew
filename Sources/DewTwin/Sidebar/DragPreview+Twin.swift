import AppKit
import DewCore

// The twin's side of DragController+SwiftUI.swift: the drag previews and the panel that carries them, in AppKit. The
// drag logic is today's (DragController.swift).

extension DragController {
  func showPanel(for subject: PreviewSubject, in window: NSWindow) {
    let panel = reusablePanel ?? DragPreviewPanel()
    reusablePanel = panel
    let scheme = app.palette.resolvedColorScheme
    panel.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    let rowWidth = TabDragPreviewLayout.rowWidth(sidebarWidth: app.layout.savedLeftPanelWidth)
    switch subject {
    case .tab(let session):
      let tab = session.draggingTab
      panel.show(TwinTabDragPreview(app: app, session: session, title: tab.titleForTabRow, tab: tab, rowWidth: rowWidth),
                 size: TabDragPreviewLayout.panelSize(rowWidth: rowWidth), cursorOffsetFromTop: TabDragPreviewLayout.cursorOffsetFromTop)
    case .folder(let session, let title, let icon, let fallback, let open):
      // `FolderDragPreviewView`: the folder's or divider's icon in its row's place (a folder's in the accent).
      panel.show(TwinTabDragPreview(app: app, session: session, title: title, tab: nil, rowWidth: rowWidth, folderIcon: (icon, fallback, open)),
                 size: TabDragPreviewLayout.panelSize(rowWidth: rowWidth), cursorOffsetFromTop: TabDragPreviewLayout.cursorOffsetFromTop)
    case .workspace(let workspace):
      let preview = TwinGroup2DragPreviews.workspace(workspace, app: app)
      panel.show(preview.view, size: preview.size, cursorOffsetFromTop: preview.cursorOffsetFromTop)
    case .applet(let tab):
      let preview = TwinGroup2DragPreviews.applet(tab, app: app)
      panel.show(preview.view, size: preview.size, cursorOffsetFromTop: preview.cursorOffsetFromTop)
    }
    panel.orderFront(nil)
    self.panel = panel
  }
}

/// Borderless, non-activating floating panel that follows the cursor (DragController+SwiftUI.swift's): one for the app's
/// lifetime, in the window's appearance, its preview hanging from the cursor; a closed folder swallows it (`gulp`).
final class DragPreviewPanel: NSPanel {
  private let host = FlippedHost()
  private var generation = 0
  private var gulpTask: Task<Void, Never>?
  private var cursorOffsetFromTop: CGFloat = 18

  final class FlippedHost: NSView {
    override var isFlipped: Bool { true }
  }

  init() {
    super.init(contentRect: NSRect(origin: .zero, size: NSSize(width: 190, height: 175)),
               styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
    isFloatingPanel = true
    level = .floating
    collectionBehavior.insert(.fullScreenAuxiliary)
    hidesOnDeactivate = true
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    ignoresMouseEvents = true
    animationBehavior = .none
    host.wantsLayer = true
    contentView = host
  }

  func show(_ content: NSView, size: NSSize, cursorOffsetFromTop: CGFloat) {
    generation += 1
    gulpTask?.cancel()
    gulpTask = nil
    alphaValue = 1
    host.layer?.setAffineTransform(.identity)
    self.cursorOffsetFromTop = cursorOffsetFromTop
    if frame.size != size { setContentSize(size) }
    host.subviews.forEach { $0.removeFromSuperview() }
    content.frame = CGRect(origin: .zero, size: size)
    host.addSubview(content)
  }

  /// `gulp`: drawn into a closed folder's icon, faster as it goes, fading over the last 40 %; then hidden.
  func gulp(into target: @escaping @MainActor @Sendable () -> CGPoint?, duration: TimeInterval, landsAt: Double,
            landed: @escaping @MainActor @Sendable () -> Void) {
    generation += 1
    let current = generation
    let origin = frame.origin
    let cursor = CGPoint(x: frame.midX, y: frame.maxY - cursorOffsetFromTop)
    let anchor = CGPoint(x: frame.width / 2, y: cursorOffsetFromTop)
    gulpTask?.cancel()
    gulpTask = Task { @MainActor [weak self] in
      var end = target() ?? cursor
      var elapsed = 0.0
      var last: Double?
      var hasLanded = false
      defer { if !hasLanded { landed() } }
      while !Task.isCancelled {
        guard let panel = self, panel.generation == current else { return }
        let now = CACurrentMediaTime()
        elapsed += min(now - (last ?? now), 1.0 / 60)
        last = now
        let t = min(1, elapsed / duration)
        if let point = target() { end = point }
        let e = t * t
        panel.setFrameOrigin(NSPoint(x: origin.x + (end.x - cursor.x) * e, y: origin.y + (end.y - cursor.y) * e))
        let scale = 1 - 0.88 * e
        // Scaled about the cursor's point of the preview.
        panel.host.layer?.setAffineTransform(CGAffineTransform(translationX: anchor.x, y: anchor.y).scaledBy(x: scale, y: scale)
          .translatedBy(x: -anchor.x, y: -anchor.y))
        panel.alphaValue = t < 0.6 ? 1 : max(0, 1 - (t - 0.6) / 0.4)
        if t >= landsAt && !hasLanded {
          hasLanded = true
          landed()
        }
        if t >= 1 {
          panel.orderOut(nil)
          panel.clear()
          panel.alphaValue = 1
          panel.host.layer?.setAffineTransform(.identity)
          return
        }
        try? await Task.sleep(for: .milliseconds(8))
      }
    }
  }

  func clear() { host.subviews.forEach { $0.removeFromSuperview() } }
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  func follow(_ screenPoint: CGPoint) {
    setFrameOrigin(NSPoint(x: screenPoint.x - frame.width / 2, y: screenPoint.y - frame.height + cursorOffsetFromTop))
  }
}

/// The floating tab-drag preview (DewCore's `TabDragPreview` and Rows' `TabDragPreviewView`, in AppKit): inside the
/// window, the row card (36 pt, the frame colour, r10, a soft primary 20 % shadow) with the favicon and the title; a
/// multi-drag adds a card behind, sliding out 5 pt once shown, and the count badge on the card's right edge. Outside the
/// window, the mini-window mock (170 × 165, r5, its three lights, the favicon at 30 pt and the title), on a spring.
@MainActor
final class TwinTabDragPreview: NSView {
  private let app: AppState
  private let session: TabDragSession
  private let rowWidth: CGFloat
  private let row = NSView()
  /// The row card and the card behind it, together: `maskedScaleY(anchor: .top)` with `.opacity` reveals and hides them as
  /// one (today's `row` view holds both).
  private let rowGroup = TwinRowGroup()
  /// The group's mask while it squashes or opens (40 pt past it all round, `MaskedScaleY.bleed`), off at rest.
  private let rowMask = TwinStillLayer()
  private var rowMaskOff: DispatchWorkItem?
  private let stackRow = TwinStillLayer()
  /// The row's count badge, in the row's group (today's `row` ZStack holds it, so it's masked and faded with the card).
  private let rowBadge = TwinDragCountBadge()
  private let mini = NSView()
  private let stackMini = TwinStillLayer()
  /// The mini-window's count badge, in the mini-window's group (today's `miniWindowStack` holds it, so it's scaled and
  /// faded with the mock).
  private let miniBadge = TwinDragCountBadge()
  /// The mini-window mock and the card behind it, together: `.scale(scale: 0.3, anchor: .top)` with `.opacity` grows and
  /// fades them as one (today's `miniWindowStack` holds both).
  private let miniGroup = TwinRowGroup()
  private let favicon: TwinFavicon
  private let miniFavicon: TwinFavicon
  private let title = TwinLabel(labelWithString: "")
  private let miniTitle = TwinWrapLabel(wrappingLabelWithString: "")
  private var observation: TwinObservation?
  private var outside: Bool?

  /// What it shows of the drag and the palette: its observation stores it, `layout()` reads only this.
  private struct Shown: Equatable {
    var isOutside: Bool
    var count: Int
    var background: NSColor
    var accent: NSColor
  }
  private var shown: Shown

  private static func read(app: AppState, session: TabDragSession) -> Shown {
    Shown(isOutside: session.isOutsideWindow, count: session.selectedTabs.count, background: app.palette.background, accent: app.palette.accent)
  }

  /// A dragged folder's or divider's icon (`FolderItemIcon`) instead of a page's favicon, in the row and the mini-window.
  private let folderIcon: (icon: String?, fallback: String, open: Bool)?
  private let rowFolderIcon = TwinFolderIcon()
  private let miniFolderIcon = TwinFolderIcon()

  init(app: AppState, session: TabDragSession, title: String, tab: BrowserTab?, rowWidth: CGFloat,
       folderIcon: (icon: String?, fallback: String, open: Bool)? = nil) {
    self.app = app
    self.session = session
    self.rowWidth = rowWidth
    self.folderIcon = folderIcon
    favicon = TwinFavicon(app: app)
    miniFavicon = TwinFavicon(app: app)
    shown = Self.read(app: app, session: session)
    super.init(frame: .zero)
    wantsLayer = true
    favicon.tab = tab
    miniFavicon.tab = tab
    miniFavicon.size = 30
    self.title.stringValue = title
    self.title.font = .systemFont(ofSize: 13)
    self.title.lineBreakMode = .byTruncatingTail
    miniTitle.stringValue = title
    miniTitle.font = .systemFont(ofSize: 10)
    miniTitle.alignment = .center
    miniTitle.maximumNumberOfLines = 2
    rowGroup.wantsLayer = true
    rowGroup.layer?.addSublayer(stackRow)
    miniGroup.wantsLayer = true
    miniGroup.layer?.addSublayer(stackMini)
    rowMask.backgroundColor = NSColor.black.cgColor
    row.wantsLayer = true
    mini.wantsLayer = true
    row.addSubview(favicon)
    if folderIcon != nil {
      favicon.isHidden = true
      miniFavicon.isHidden = true
      row.addSubview(rowFolderIcon)
      mini.addSubview(miniFolderIcon)
    }
    row.addSubview(self.title)
    mini.addSubview(miniFavicon)
    mini.addSubview(miniTitle)
    rowGroup.addSubview(row)
    rowGroup.addSubview(rowBadge)
    addSubview(rowGroup)
    miniGroup.addSubview(mini)
    miniGroup.addSubview(miniBadge)
    addSubview(miniGroup)
    observation = TwinObservation(value: { [weak self] in self.map { Self.read(app: $0.app, session: $0.session) } }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = Self.read(app: self.app, session: self.session)
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func shadow(_ layer: CALayer, appearance: NSAppearance, opacity: CGFloat) {
    layer.shadowColor = NSColor.labelColor.cgColor(in: appearance)
    layer.shadowOpacity = Float(opacity)
    layer.shadowRadius = 3
    layer.shadowOffset = .zero
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let background = shown.background
    let accent = shown.accent
    let count = shown.count
    let multi = count > 1
    let isOutside = shown.isOutside
    // The row card.
    let card = TabDragPreviewLayout.rowCardFrame(rowWidth: rowWidth)
    row.frame = card
    row.layer?.backgroundColor = background.cgColor(in: appearance)
    row.layer?.cornerRadius = TabDragPreviewLayout.rowCornerRadius
    row.layer?.cornerCurve = .continuous
    shadow(row.layer!, appearance: appearance, opacity: 0.2)
    favicon.frame = CGRect(x: 5 + (Metrics.leftIconWidth - 15) / 2, y: (card.height - 15) / 2, width: 15, height: 15)
    let folderTint: NSColor? = folderIcon?.fallback == PageFolder.defaultSymbol ? accent : nil
    if let folderIcon {
      rowFolderIcon.frame = favicon.frame
      rowFolderIcon.show(icon: folderIcon.icon, fallback: folderIcon.fallback, tint: folderTint, open: folderIcon.open)
    }
    let ts = title.intrinsicContentSize
    let tx = 5 + Metrics.leftIconWidth + 5 - 2
    title.frame = CGRect(x: tx, y: (card.height - ts.height) / 2, width: max(0, card.width - tx - 10), height: ts.height)
    stackRow.frame = card
    stackRow.backgroundColor = background.cgColor(in: appearance)
    stackRow.cornerRadius = TabDragPreviewLayout.rowCornerRadius
    stackRow.cornerCurve = .continuous
    shadow(stackRow, appearance: appearance, opacity: 0.2)
    // The mini-window mock.
    let miniFrame = TabDragPreviewLayout.miniWindowFrame(rowWidth: rowWidth)
    mini.frame = miniFrame
    mini.layer?.backgroundColor = NSColor.staticBackground.darken(by: 0.2).cgColor(in: appearance)
    mini.layer?.cornerRadius = TabDragPreviewLayout.miniWindowCornerRadius
    shadow(mini.layer!, appearance: appearance, opacity: 0.2)
    if mini.layer?.sublayers?.contains(where: { $0.name == "light" }) != true {
      for (index, color) in [NSColor.accentComplement, .accentMain, .accentSide].enumerated() {
        let light = TwinStillLayer()
        light.name = "light"
        light.backgroundColor = color.cgColor(in: appearance)
        light.cornerRadius = 3.5
        light.frame = CGRect(x: 8 + CGFloat(index) * 11, y: 8, width: 7, height: 7)
        mini.layer?.addSublayer(light)
      }
    }
    miniTitle.preferredMaxLayoutWidth = miniFrame.width - 20
    let ms = miniTitle.intrinsicContentSize
    let block = 30 + 10 + ms.height
    let top = 7 + 16 + (miniFrame.height - 23 - block) / 2
    miniFavicon.frame = CGRect(x: (miniFrame.width - 30) / 2, y: top, width: 30, height: 30)
    if let folderIcon {
      miniFolderIcon.frame = miniFavicon.frame
      miniFolderIcon.show(icon: folderIcon.icon, fallback: folderIcon.fallback, tint: folderTint, open: folderIcon.open)
    }
    miniTitle.frame = CGRect(x: 10 - 2, y: top + 40, width: miniFrame.width - 16, height: ms.height)
    stackMini.frame = miniFrame
    stackMini.backgroundColor = background.cgColor(in: appearance)
    stackMini.cornerRadius = TabDragPreviewLayout.miniWindowCornerRadius
    shadow(stackMini, appearance: appearance, opacity: 0.3)
    // The count badges: one on the row card's right edge, one inside the mock's top-right corner, each in its own group.
    let d = TabDragPreviewLayout.badgeDiameter
    rowBadge.frame = TabDragPreviewLayout.rowBadgeFrame(rowWidth: rowWidth)
    miniBadge.frame = CGRect(x: miniFrame.maxX - TabDragPreviewLayout.miniWindowBadgeInset - d,
                             y: miniFrame.minY + TabDragPreviewLayout.miniWindowBadgeInset, width: d, height: d)
    for badge in [rowBadge, miniBadge] {
      badge.show(count: count, background: background, accent: accent, appearance: appearance)
    }
    // Shown: inside or outside, the stack sliding out once it's on screen (`showsStack`), the switch on a spring.
    let first = outside == nil
    let changed = outside != nil && outside != isOutside
    outside = isOutside
    let spring = changed ? AnimationPolicy.app(.spring(response: 0.5, dampingFraction: 0.825)) : nil
    // The row's `.maskedScaleY(anchor: .top).combined(with: .opacity)`: a mask from 40 pt above the group, as wide as the
    // panel and 40 pt past it, scales its height from 0.0001 to 1 (in) or back (out) on the switch's spring, its top
    // fixed; the group fades with it. The mask is on only while it moves.
    rowGroup.frame = bounds
    if let spring, let group = rowGroup.layer {
      let height = TabDragPreviewLayout.rowTopInset + TabDragPreviewLayout.rowHeight
      let full = CGRect(x: -40, y: -40, width: bounds.width + 80, height: height + 80)
      let none = CGRect(x: full.minX, y: full.minY, width: full.width, height: full.height * 0.0001)
      rowMaskOff?.cancel()
      if group.mask !== rowMask {
        // From where it rests: open inside, squashed outside.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rowMask.frame = isOutside ? full : none
        group.mask = rowMask
        CATransaction.commit()
      }
      TwinLayerMotion.set(rowMask, frame: isOutside ? none : full, animation: spring)
      // Settled: open, or squashed with the group faded out (nothing of it draws).
      let off = DispatchWorkItem { [weak self] in self?.rowGroup.layer?.mask = nil }
      rowMaskOff = off
      DispatchQueue.main.asyncAfter(deadline: .now() + spring.duration, execute: off)
    }
    TwinLayerMotion.set(rowGroup.layer!, "opacity", to: isOutside ? 0 : 1, animation: spring)
    // The mini-window's `.scale(scale: 0.3, anchor: .top).combined(with: .opacity)`: its group (the mock and the card
    // behind it) grows from 30 % about the top middle of its padded stack (the panel's top, the mock's middle) and fades
    // in, or back, on the same spring.
    miniGroup.frame = bounds
    if let group = miniGroup.layer {
      var small = CATransform3DIdentity
      if !isOutside {
        let dx = miniFrame.midX - miniGroup.bounds.width * group.anchorPoint.x
        let dy = 0 - miniGroup.bounds.height * group.anchorPoint.y
        small = CATransform3DMakeTranslation(dx, dy, 0)
        small = CATransform3DScale(small, 0.3, 0.3, 1)
        small = CATransform3DTranslate(small, -dx, -dy, 0)
      }
      TwinLayerMotion.set(group, "opacity", to: isOutside ? 1 : 0, animation: spring)
      TwinLayerMotion.replace(group, "transform", to: NSValue(caTransform3D: small), animation: spring)
    }
    // (Outside, the group's opacity hides the card behind as it fades with the row.)
    stackRow.isHidden = !multi
    // (Inside, the mini group's opacity hides the card behind as it fades with the mock.)
    stackMini.isHidden = !multi
    rowBadge.isHidden = !multi
    miniBadge.isHidden = !multi
    if multi, first {
      // The stack slides out a frame after the preview shows (`interactiveSpring`), the badges fade in (`showsStack`
      // drives both; the one in the hidden group fades unseen, so it's shown when that group comes in, as today's is).
      let offset = TabDragPreviewLayout.rowStackOffset
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        let motion = AnimationPolicy.app(.interactiveSpring())
        TwinLayerMotion.set(self.stackRow, frame: card.offsetBy(dx: offset, dy: offset), animation: motion)
        TwinLayerMotion.set(self.stackMini, frame: miniFrame.offsetBy(dx: TabDragPreviewLayout.miniWindowStackOffset,
                                                                      dy: TabDragPreviewLayout.miniWindowStackOffset), animation: motion)
        let fade = AnimationPolicy.app(.spring(response: 0.1, dampingFraction: 0.825, blendDuration: 0.2))
        for badge in [self.rowBadge, self.miniBadge] {
          TwinLayerMotion.set(badge.layer!, "opacity", to: 1, animation: fade)
        }
      }
      rowBadge.layer?.opacity = 0
      miniBadge.layer?.opacity = 0
    } else if multi {
      stackRow.frame = card.offsetBy(dx: TabDragPreviewLayout.rowStackOffset, dy: TabDragPreviewLayout.rowStackOffset)
      stackMini.frame = miniFrame.offsetBy(dx: TabDragPreviewLayout.miniWindowStackOffset, dy: TabDragPreviewLayout.miniWindowStackOffset)
    }
  }
}

/// `TwinTabDragPreview`'s groups (the row's, the mini-window's): flipped like the panel, so a card and its stack keep the
/// panel's coordinates.
@MainActor
private final class TwinRowGroup: NSView {
  override var isFlipped: Bool { true }
}

/// `DragCountBadge` in AppKit: a 20 pt accent circle with the number in 14 pt background colour.
@MainActor
private final class TwinDragCountBadge: NSView {
  private let label = TwinLabel(labelWithString: "")

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    label.font = .systemFont(ofSize: 14)
    label.alignment = .center
    addSubview(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func show(count: Int, background: NSColor, accent: NSColor, appearance: NSAppearance) {
    label.stringValue = String(count)
    label.textColor = background
    layer?.backgroundColor = accent.cgColor(in: appearance)
    layer?.cornerRadius = bounds.width / 2
    let size = label.intrinsicContentSize
    label.frame = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
  }
}

/// The gulp E2E's sample (`DragPreviewPanelBase.e2eGulpSample`): the twin's panel doesn't play the gulp yet, so it has
/// none and the spec reading it waits.
extension DragPreviewPanel {
  typealias E2EGulpSample = DragPreviewPanelBase.E2EGulpSample
  func e2eGulpSample() -> E2EGulpSample? { nil }
}
