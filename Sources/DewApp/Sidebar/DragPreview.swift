import AppKit
import DewCore

// The drag previews and the panel that carries them, in AppKit. The drag logic and the panel's gulp are in
// DragController.swift.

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
      panel.show(TabDragPreview(app: app, session: session, title: tab.titleForTabRow, tab: tab, rowWidth: rowWidth),
                 size: TabDragPreviewLayout.panelSize(rowWidth: rowWidth), cursorOffsetFromTop: TabDragPreviewLayout.cursorOffsetFromTop)
    case .folder(let session, let title, let icon, let fallback, let open):
      // `FolderDragPreviewView`: the folder's or divider's icon in its row's place (a folder's in the accent).
      panel.show(TabDragPreview(app: app, session: session, title: title, tab: nil, rowWidth: rowWidth, folderIcon: (icon, fallback, open)),
                 size: TabDragPreviewLayout.panelSize(rowWidth: rowWidth), cursorOffsetFromTop: TabDragPreviewLayout.cursorOffsetFromTop)
    case .workspace(let workspace):
      let preview = Group2DragPreviews.workspace(workspace, app: app)
      panel.show(preview.view, size: preview.size, cursorOffsetFromTop: preview.cursorOffsetFromTop)
    case .applet(let tab):
      let preview = Group2DragPreviews.applet(tab, app: app)
      panel.show(preview.view, size: preview.size, cursorOffsetFromTop: preview.cursorOffsetFromTop)
    }
    panel.orderFront(nil)
    self.panel = panel
  }
}

/// The drag preview panel: the preview in AppKit, in the shared panel (`DragPreviewPanelBase`, DragController.swift)
/// that follows the cursor, one for the app's lifetime, in the window's appearance, its preview hanging from the
/// cursor. A closed folder swallows it with the base's gulp: Core Animation moves, shrinks and fades the preview's
/// views on `FolderGulpPath`, heading for the icon's latest place (a display link only while it runs), landing on
/// timers; `DEW_GULP_SWIFTUI=1` (`SidebarDragFixes.gulpSwiftUI`) steps it from the main thread as before, the preview's
/// layer scaled at each step (`stepScaleChanged`).
final class DragPreviewPanel: DragPreviewPanelBase {
  private let host = FlippedHost()

  final class FlippedHost: NSView {
    override var isFlipped: Bool { true }
  }

  override init() {
    super.init()
    host.wantsLayer = true
    install(host)
  }

  func show(_ content: NSView, size: NSSize, cursorOffsetFromTop: CGFloat) {
    prepareShow(size: size, cursorOffsetFromTop: cursorOffsetFromTop)
    host.subviews.forEach { $0.removeFromSuperview() }
    content.frame = CGRect(origin: .zero, size: size)
    host.addSubview(content)
  }

  /// Drops the preview (and the drag session it references) once hidden.
  override func clear() { host.subviews.forEach { $0.removeFromSuperview() } }

  /// E2E: the page's drag preview it shows, if that's what it shows.
  var tabPreviewForTesting: TabDragPreview? { host.subviews.first as? TabDragPreview }

  /// The step arm's scale (`DEW_GULP_SWIFTUI=1`): the preview's layer (`gulpScaler`) scaled about the cursor point at
  /// once, as the Core Animation arm's shrink is (`FolderGulpPath.pivotTranslation`); whole again at 1.
  override func stepScaleChanged() {
    guard let scaler = gulpScaler else { return }
    var transform = CATransform3DIdentity
    if stepScale != 1 {
      let shift = FolderGulpPath.pivotTranslation(scale: stepScale, pivot: scaler.pivot, position: scaler.anchor)
      transform = CATransform3DMakeScale(stepScale, stepScale, 1)
      transform.m41 = shift.dx
      transform.m42 = shift.dy
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    scaler.layer.transform = transform
    CATransaction.commit()
  }
}

/// The floating tab-drag preview (DewCore's `TabDragPreview` and Rows' `TabDragPreviewView`, in AppKit): inside the
/// window, the row card (36 pt, the frame colour, r10, a soft primary 20 % shadow) with the favicon and the title, at
/// half its width about the pointer while the row under it is lit to pair with; a multi-drag adds a card behind,
/// sliding out 5 pt once shown, and the count badge on the card's right edge. Outside the window, the mini-window mock
/// (170 × 165, r5, its three lights, the favicon at 30 pt and the title), on a spring.
@MainActor
final class TabDragPreview: NSView {
  private let app: AppState
  private let session: TabDragSession
  private let rowWidth: CGFloat
  private let row = NSView()
  /// The row card and the card behind it, together: `maskedScaleY(anchor: .top)` with `.opacity` reveals and hides them
  /// as one.
  private let rowGroup = RowGroup()
  /// The group's mask while it squashes or opens (40 pt past it all round, `MaskedScaleY.bleed`), off at rest.
  private let rowMask = StillLayer()
  private var rowMaskOff: DispatchWorkItem?
  private let stackRow = StillLayer()
  /// The row's count badge, in the row's group, so it's masked and faded with the card.
  private let rowBadge = DragCountBadge()
  private let mini = NSView()
  private let stackMini = StillLayer()
  /// The mini-window's count badge, in the mini-window's group, so it's scaled and faded with the mock.
  private let miniBadge = DragCountBadge()
  /// The mini-window mock and the card behind it, together: `.scale(scale: 0.3, anchor: .top)` with `.opacity` grows
  /// and fades them as one.
  private let miniGroup = RowGroup()
  private let favicon: Favicon
  private let miniFavicon: Favicon
  private let title = Label(labelWithString: "")
  private let miniTitle = WrapLabel(wrappingLabelWithString: "")
  private var observation: StateObservation?
  private var outside: Bool?
  /// The card was last laid out half wide (`Shown.pairing`), nil before the first layout.
  private var laidOutPairing: Bool?
  /// The card growing back to its width: the title keeps the half card's room until it has (else it would run past the
  /// card's edge as it grows).
  private var titleHeld: DispatchWorkItem?

  /// What it shows of the drag and the palette: its observation stores it, `layout()` reads only this.
  private struct Shown: Equatable {
    var isOutside: Bool
    var count: Int
    /// A row under the pointer is lit to pair with the page (`TabDragSession.attachTarget`).
    var pairing: Bool
    var background: NSColor
    var accent: NSColor
  }
  private var shown: Shown

  private static func read(app: AppState, session: TabDragSession) -> Shown {
    Shown(isOutside: session.isOutsideWindow, count: session.selectedTabs.count, pairing: session.attachTarget != nil, background: app.palette.background, accent: app.palette.accent)
  }

  /// A dragged folder's or divider's icon (`FolderItemIcon`) instead of a page's favicon, in the row and the mini-window.
  private let folderIcon: (icon: String?, fallback: String, open: Bool)?
  private let rowFolderIcon = FolderIcon()
  private let miniFolderIcon = FolderIcon()

  init(app: AppState, session: TabDragSession, title: String, tab: BrowserTab?, rowWidth: CGFloat,
       folderIcon: (icon: String?, fallback: String, open: Bool)? = nil) {
    self.app = app
    self.session = session
    self.rowWidth = rowWidth
    self.folderIcon = folderIcon
    favicon = Favicon(app: app)
    miniFavicon = Favicon(app: app)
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
    observation = StateObservation(value: { [weak self] in self.map { Self.read(app: $0.app, session: $0.session) } }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = Self.read(app: self.app, session: self.session)
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The card's change of shape over a target (the row card, the half card), one curve for all: snappier than the
  /// inside / outside switch's 0.5, as targets change often in a drag (drag-targets design, 2026-11-30).
  static let shapeSpring = Animation.spring(response: 0.3, dampingFraction: 0.9)
  /// Under Reduce Motion the shape changes in a crossfade instead (design rule M7).
  static let reduceMotionFade = Animation.easeInOut(duration: 0.15)

  /// E2E: the row card's width as laid out (its motion's end).
  var rowCardWidthForTesting: CGFloat { row.frame.width }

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
    // The row card: half as wide about its middle, the pointer, while it would pair (its favicon and its title's start
    // kept), on the card's shape spring (`shapeSpring`); a crossfade under Reduce Motion (design rule M7).
    let fullCard = TabDragPreviewLayout.rowCardFrame(rowWidth: rowWidth)
    let halfCard = fullCard.insetBy(dx: fullCard.width / 4, dy: 0)
    let card = shown.pairing ? halfCard : fullCard
    if let was = laidOutPairing, was != shown.pairing {
      let motion = Motion.reduceMotion ? nil : AnimationPolicy.app(Self.shapeSpring)
      if Motion.reduceMotion {
        LayerMotion.crossfadeContents(rowGroup, animation: AnimationPolicy.app(Self.reduceMotionFade)) { row.frame = card }
      } else {
        LayerMotion.set(row, frame: card, animation: motion)
      }
      titleHeld?.cancel()
      titleHeld = nil
      if !shown.pairing, let motion {
        let release = DispatchWorkItem { [weak self] in
          self?.titleHeld = nil
          self?.needsLayout = true
        }
        titleHeld = release
        DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration, execute: release)
      }
    } else if row.frame != card {
      row.frame = card
    }
    laidOutPairing = shown.pairing
    let titleRoom = titleHeld == nil ? card.width : halfCard.width
    row.layer?.backgroundColor = background.cgColor(in: appearance)
    row.layer?.cornerRadius = TabDragPreviewLayout.rowCornerRadius
    row.layer?.cornerCurve = .continuous
    // Unclipped, here, once they're in the window: a view that clips to its bounds (AppKit's default) masks its layer
    // once it has a corner radius, which cut the card's and the mock's shadows away; and AppKit sets clipsToBounds back
    // to true when a view is added, so setting it before never held (a capture and an experiment, 20 Nov 2026).
    row.clipsToBounds = false
    mini.clipsToBounds = false
    shadow(row.layer!, appearance: appearance, opacity: 0.2)
    favicon.frame = CGRect(x: 5 + (Metrics.leftIconWidth - 15) / 2, y: (card.height - 15) / 2, width: 15, height: 15)
    let folderTint: NSColor? = folderIcon?.fallback == PageFolder.defaultSymbol ? accent : nil
    if let folderIcon {
      rowFolderIcon.frame = favicon.frame
      rowFolderIcon.show(icon: folderIcon.icon, fallback: folderIcon.fallback, tint: folderTint, open: folderIcon.open)
    }
    let ts = title.intrinsicContentSize
    let tx = 5 + Metrics.leftIconWidth + 5 - 2
    title.frame = CGRect(x: tx, y: (card.height - ts.height) / 2, width: max(0, titleRoom - tx - 10), height: ts.height)
    stackRow.frame = fullCard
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
      for (index, color) in [NSColor.accentComplement, Swatch.mandarin, .accentSide].enumerated() {
        let light = StillLayer()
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
      LayerMotion.set(rowMask, frame: isOutside ? none : full, animation: spring)
      // Settled: open, or squashed with the group faded out (nothing of it draws).
      let off = DispatchWorkItem { [weak self] in self?.rowGroup.layer?.mask = nil }
      rowMaskOff = off
      DispatchQueue.main.asyncAfter(deadline: .now() + spring.duration, execute: off)
    }
    LayerMotion.set(rowGroup.layer!, "opacity", to: isOutside ? 0 : 1, animation: spring)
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
      LayerMotion.set(group, "opacity", to: isOutside ? 1 : 0, animation: spring)
      LayerMotion.replace(group, "transform", to: NSValue(caTransform3D: small), animation: spring)
    }
    // (Outside, the group's opacity hides the card behind as it fades with the row.)
    stackRow.isHidden = !multi
    // (Inside, the mini group's opacity hides the card behind as it fades with the mock.)
    stackMini.isHidden = !multi
    rowBadge.isHidden = !multi
    miniBadge.isHidden = !multi
    if multi, first {
      // The stack slides out a frame after the preview shows (`interactiveSpring`), the badges fade in (`showsStack`
      // drives both; the one in the hidden group fades unseen, so it's shown when that group comes in).
      let offset = TabDragPreviewLayout.rowStackOffset
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        let motion = AnimationPolicy.app(.interactiveSpring())
        LayerMotion.set(self.stackRow, frame: fullCard.offsetBy(dx: offset, dy: offset), animation: motion)
        LayerMotion.set(self.stackMini, frame: miniFrame.offsetBy(dx: TabDragPreviewLayout.miniWindowStackOffset,
                                                                      dy: TabDragPreviewLayout.miniWindowStackOffset), animation: motion)
        let fade = AnimationPolicy.app(.spring(response: 0.1, dampingFraction: 0.825, blendDuration: 0.2))
        for badge in [self.rowBadge, self.miniBadge] {
          LayerMotion.set(badge.layer!, "opacity", to: 1, animation: fade)
        }
      }
      rowBadge.layer?.opacity = 0
      miniBadge.layer?.opacity = 0
    } else if multi {
      stackRow.frame = fullCard.offsetBy(dx: TabDragPreviewLayout.rowStackOffset, dy: TabDragPreviewLayout.rowStackOffset)
      stackMini.frame = miniFrame.offsetBy(dx: TabDragPreviewLayout.miniWindowStackOffset, dy: TabDragPreviewLayout.miniWindowStackOffset)
    }
  }
}

/// `TabDragPreview`'s groups (the row's, the mini-window's): flipped like the panel, so a card and its stack keep the
/// panel's coordinates.
@MainActor
private final class RowGroup: NSView {
  override var isFlipped: Bool { true }
}

/// `DragCountBadge` in AppKit: a 20 pt accent circle with the number in 14 pt background colour.
@MainActor
private final class DragCountBadge: NSView {
  private let label = Label(labelWithString: "")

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
