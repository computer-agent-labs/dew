import AppKit
import CoreText
import DewCore

/// Ctrl-Tab's recent pages (Modals/RecentPagesSwitcherView.swift's `RecentPagesSwitcherView`, and how
/// CommandModalLayer.swift shows it, in AppKit): over the window while `recentPages.isVisible`, in the main window only.
/// A click outside the card cancels. The card: min(620, window − 32) wide, centred, its top
/// max(16, (window − min(pages × 45 + 44, window − 32)) / 2) down; 8 pt in; "Recent pages" (12 pt medium, secondary, 12 × 8
/// pt in), then the pages, 45 pt each, scrolling past the window (the highlighted one kept in view): the page's icon (20
/// pt, a light plate behind a near-black favicon in dark mode), 12 pt, its title (13 pt, one line), "– <workspace icon>
/// <workspace>" (secondary) when it's in another workspace, then the camera and microphone glyphs while it uses them; 12 pt
/// in; the highlighted one on the hovered fill (white 9 % dark, black 7 % light, r8). On the command bar's glass (r14, rim 1
/// pt in), with a near-opaque light fill under it in light mode, the panel's outline and the glass panel's shadow. It
/// comes and goes at once, as today's (no transition).
@MainActor
final class TwinRecentPagesSwitcher: NSView {
  private let app: AppState
  private let env: CommandEnvironment
  private let cardShadow = TwinCardShadow(style: .glassPanel)
  private let card = Card()
  private let clip = Flipped()
  private let lightFill = TwinStillLayer()
  private let glass: TwinPanelGlass
  private let outline = TwinStillShapeLayer()
  private let header = TwinLabel(labelWithString: "Recent pages")
  private let scroll = NSScrollView()
  private let list = Flipped()
  private var rows: [Row] = []
  private var shownHighlight: Int?
  private var observation: TwinObservation?

  static let rowHeight: CGFloat = 45

  init(app: AppState, env: CommandEnvironment) {
    self.app = app
    self.env = env
    glass = TwinPanelGlass(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    isHidden = true
    addSubview(cardShadow)
    card.wantsLayer = true
    addSubview(card)
    clip.wantsLayer = true
    clip.layer?.masksToBounds = true
    clip.layer?.cornerCurve = .continuous
    card.addSubview(clip)
    clip.layer?.addSublayer(lightFill)
    glass.cornerRadius = 14
    glass.rimInset = 1
    clip.addSubview(glass)
    header.font = .systemFont(ofSize: 12, weight: .medium)
    header.textColor = .secondaryLabelColor
    clip.addSubview(header)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = list
    clip.addSubview(scroll)
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.zPosition = 5
    card.layer?.addSublayer(outline)
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      let recent = self.env.recentPages
      _ = recent.isVisible
      _ = recent.highlightedIndex
      for page in recent.pages {
        let shown = self.env.context.tab(page.id) ?? page
        _ = shown.rowTitle
        _ = shown.rowIcon
        _ = shown.workspaceID
        _ = shown.isCapturingCamera
        _ = shown.isCapturingMicrophone
        // The icons as they load (`CommandImageCache` entries are observable), and in dark mode the accent that decides the
        // plate (`DarkFaviconPlate` asks for it only then: asking starts its extraction).
        guard recent.isVisible, let cache = self.app.commandSystem?.imageCache else { continue }
        if let url = shown.rowIcon.imageURL {
          _ = cache.image(for: url, offline: shown.isPrivate)
          if self.app.palette.resolvedColorScheme == .dark { _ = cache.accentColor(for: url, offline: true) }
        }
        // The workspace icon of a row that shows one, offline as its page is.
        if shown.workspaceID != self.env.context.currentWorkspaceID,
           let url = self.env.context.workspaces.first(where: { $0.id == shown.workspaceID })?.iconSpec.imageURL {
          _ = cache.image(for: url, offline: shown.isPrivate)
        }
      }
      _ = self.env.context.currentWorkspaceID
      _ = self.env.context.workspaces.map(\.title)
      _ = self.env.context.workspaces.map(\.iconSpec)
      _ = self.app.palette.resolvedColorScheme
    }, changed: { [weak self] _ in self?.sync() })
    sync()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Clicks only while it shows: on the card, a page; elsewhere, cancel.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isHidden, env.recentPages.isVisible else { return nil }
    return super.hitTest(point) ?? self
  }

  override func mouseDown(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) { env.recentPages.cancel() }

  private func sync() {
    let recent = env.recentPages
    isHidden = !recent.isVisible
    guard recent.isVisible else { return }
    while rows.count < recent.pages.count {
      let index = rows.count
      let row = Row(app: app)
      row.tap = { [weak self] in self?.env.commitRecentPage(index: index) }
      list.addSubview(row)
      rows.append(row)
    }
    while rows.count > recent.pages.count { rows.removeLast().removeFromSuperview() }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let recent = env.recentPages
    guard recent.isVisible else { return }
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let size = bounds.size
    let count = CGFloat(recent.pages.count)
    // `RecentPagesSwitcherView(maxHeight: window − 32)` framed min(620, window − 32) wide.
    let width = min(620, size.width - 32)
    let h = ceil(header.intrinsicContentSize.height)
    let headerHeight = h + 16
    let listHeight = min(count * Self.rowHeight, max(Self.rowHeight, size.height - 32 - 44))
    let cardHeight = 8 + headerHeight + listHeight + 8
    let top = max(16, (size.height - min(count * Self.rowHeight + 44, size.height - 32)) / 2)
    let frame = CGRect(x: ((size.width - width) / 2).rounded(), y: top, width: width, height: cardHeight)
    card.frame = frame
    // `.clipShape(r14)` then `panelOverlay(cornerRadius: 14)`: clipped 1 pt in (r13), its 1 pt outline 0.5 pt in.
    clip.frame = card.bounds.insetBy(dx: 1, dy: 1)
    clip.layer?.cornerRadius = 13
    lightFill.frame = CGRect(x: -1, y: -1, width: frame.width, height: frame.height)
    lightFill.backgroundColor = ColorMath.isDark(appearance) ? nil : NSColor(white: 0.957, alpha: 0.94).cgColor
    glass.frame = CGRect(x: -1, y: -1, width: frame.width, height: frame.height)
    outline.frame = card.bounds
    outline.path = TwinShapes.continuous(card.bounds.insetBy(dx: 0.5, dy: 0.5), radius: 13.5)
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
    // `glassPanelShadow()`.
    cardShadow.frame = bounds
    if LiquidGlass.isAvailable {
      cardShadow.isHidden = false
      cardShadow.show([TwinCardShadow.Card(rect: frame.insetBy(dx: 1, dy: 1), cornerRadius: 13, coverRadius: 13)], animation: nil)
    } else {
      // Before macOS 26: `withElevation(.high)`.
      TwinStub.notBuilt("the recent pages' elevation before macOS 26")
      cardShadow.isHidden = true
    }
    // In the clip's coordinates (1 pt in).
    let s = header.intrinsicContentSize
    header.frame = CGRect(x: 8 + 12 - 2 - 1, y: 8 + 8 - 1, width: min(s.width, width - 40), height: h)
    scroll.frame = CGRect(x: 8 - 1, y: 8 + headerHeight - 1, width: width - 16, height: listHeight)
    list.frame = CGRect(x: 0, y: 0, width: width - 16, height: count * Self.rowHeight)
    let context = env.context
    for (index, snapshot) in recent.pages.enumerated() where index < rows.count {
      let page = context.tab(snapshot.id) ?? snapshot
      let workspace = page.workspaceID != context.currentWorkspaceID ? context.workspaces.first { $0.id == page.workspaceID } : nil
      rows[index].frame = CGRect(x: 0, y: CGFloat(index) * Self.rowHeight, width: width - 16, height: Self.rowHeight)
      rows[index].show(page, workspace: workspace, highlighted: recent.highlightedIndex == index, cache: app.commandSystem?.imageCache,
                       appearance: appearance, scale: scale)
    }
    // `.onAppear` / `.onChange(of: highlightedIndex) { proxy.scrollTo(index) }`: the highlighted page into view.
    if shownHighlight != recent.highlightedIndex, recent.highlightedIndex < rows.count {
      shownHighlight = recent.highlightedIndex
      list.scrollToVisible(rows[recent.highlightedIndex].frame)
    }
  }

  override func viewDidHide() {
    super.viewDidHide()
    shownHighlight = nil
    // Today's ScrollView is made anew each time: it opens at the top.
    scroll.contentView.scroll(to: .zero)
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  /// The card takes its own clicks (today's sits in front of the tap that cancels): only a page does something.
  final class Card: NSView {
    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
  }

  final class Flipped: NSView {
    override var isFlipped: Bool { true }
  }

  /// One page.
  final class Row: NSView {
    private let app: AppState
    var tap: (() -> Void)?
    private let highlight = TwinStillShapeLayer()
    private let plate = TwinStillShapeLayer()
    private let icon = TwinStillLayer()
    private let title = TwinLabel(labelWithString: "")
    private let dash = TwinLabel(labelWithString: "–")
    private let workspaceIcon = TwinStillLayer()
    private let workspaceTitle = TwinLabel(labelWithString: "")
    private let camera = TwinStillLayer()
    private let microphone = TwinStillLayer()

    init(app: AppState) {
      self.app = app
      super.init(frame: .zero)
      wantsLayer = true
      layer?.addSublayer(highlight)
      layer?.addSublayer(plate)
      for l in [icon, workspaceIcon, camera, microphone] { layer?.addSublayer(l) }
      for label in [title, dash, workspaceTitle] {
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        addSubview(label)
      }
      dash.textColor = .secondaryLabelColor
      workspaceTitle.textColor = .secondaryLabelColor
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      // `.buttonStyle(.dewPlain)`: the pointing hand.
      TwinPointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// `DarkFaviconPlate`: in dark mode, a near-black favicon (its accent's luminance under 0.08) on a light 20 pt plate.
    static func wantsPlate(_ icon: IconSpec, cache: CommandImageCache?, appearance: NSAppearance) -> Bool {
      guard ColorMath.isDark(appearance), let url = icon.imageURL, let accent = cache?.accentColor(for: url, offline: true),
            let rgb = accent.usingColorSpace(.sRGB) else { return false }
      func linear(_ c: CGFloat) -> Double { let c = Double(c); return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
      return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent) < 0.08
    }

    func show(_ page: TabSummary, workspace: WorkspaceSummary?, highlighted: Bool, cache: CommandImageCache?, appearance: NSAppearance,
              scale: CGFloat) {
      let height = bounds.height, width = bounds.width
      setAccessibilityLabel(page.rowTitle)
      setAccessibilitySelected(highlighted)
      // `LazySearchHighlight(tint: nil)` behind the whole row.
      highlight.isHidden = !highlighted
      highlight.frame = bounds
      highlight.path = TwinShapes.continuous(bounds, radius: 8)
      highlight.fillColor = (ColorMath.isDark(appearance) ? NSColor.white.withAlphaComponent(0.09) : NSColor.black.withAlphaComponent(0.07)).cgColor
      var x: CGFloat = 12
      // `CommandRowIcon`: 16 pt in a 20 pt box (17 pt high for a glyph), turned for Safari's compass.
      let rowIcon = page.rowIcon
      let boxHeight: CGFloat = rowIcon.isIconLike ? 17 : 20
      let box = CGRect(x: x, y: (height - boxHeight) / 2, width: 20, height: boxHeight)
      if let drawn = TwinIconGlyph.draw(rowIcon, .init(color: nil, fontSize: 16, size: 20, height: boxHeight, imageCornerRadius: 3, templateRendering: true),
                                        cache: cache, offline: page.isPrivate, appearance: appearance, scale: scale) {
        icon.isHidden = false
        icon.contents = drawn.image
        icon.contentsScale = scale
        icon.setAffineTransform(.identity)
        icon.frame = drawn.frame.offsetBy(dx: box.minX, dy: box.minY)
        if rowIcon == .symbol("safari") { icon.setAffineTransform(CGAffineTransform(rotationAngle: -.pi / 2)) }
      } else {
        icon.isHidden = true
      }
      let plateRect = CGRect(x: box.midX - 10, y: box.midY - 10, width: 20, height: 20)
      plate.isHidden = !Self.wantsPlate(rowIcon, cache: cache, appearance: appearance)
      plate.frame = bounds
      plate.path = TwinShapes.continuous(plateRect, radius: 5)
      plate.fillColor = NSColor.white.withAlphaComponent(0.85).cgColor
      x += 20 + 12
      // The trailing glyphs, from the end.
      var end = width - 12
      for (layer, symbol, on) in [(microphone, "mic.fill", page.isCapturingMicrophone), (camera, "video.fill", page.isCapturingCamera)] {
        layer.isHidden = !on
        guard on, let g = TwinSymbols.image(symbol, pointSize: 13, color: .labelColor, appearance: appearance, scale: scale) else { continue }
        layer.contents = g.image
        layer.contentsScale = g.scale
        end -= g.size.width
        layer.frame = CGRect(x: end, y: (height - g.size.height) / 2, width: g.size.width, height: g.size.height)
        end -= 12
      }
      // `Spacer(minLength: 0)` keeps the stack's 12 pt on its leading side too.
      end -= 12
      // The title, then "– <icon> <workspace>" 12 pt after it, 4 pt apart.
      title.stringValue = page.rowTitle
      let t = title.intrinsicContentSize
      dash.isHidden = workspace == nil
      workspaceTitle.isHidden = workspace == nil
      workspaceIcon.isHidden = workspace == nil
      let titleIdeal = ceil(t.width) - 4
      var titleWidth = max(0, min(titleIdeal, end - x))
      var workspaceWidth: CGFloat = 0
      var workspaceIdeal: CGFloat = 0
      var titleFirst = true
      var suffix: CGFloat = 0
      var fixed: CGFloat = 0
      if let workspace {
        workspaceTitle.stringValue = workspace.title
        fixed = (ceil(dash.intrinsicContentSize.width) - 4) + 4 + 16 + 4
        workspaceIdeal = ceil(workspaceTitle.intrinsicContentSize.width) - 4
        let suffixIdeal = fixed + workspaceIdeal
        let room = max(0, end - x - 12)
        suffix = suffixIdeal
        if titleIdeal + suffixIdeal > room {
          // The HStack's share: the less flexible of the two is offered half first and takes what it needs of it; the
          // other gets the rest. Both truncate once both overflow.
          let half = room / 2
          if titleIdeal <= workspaceIdeal {
            titleWidth = min(titleIdeal, half)
            suffix = room - titleWidth
          } else {
            titleFirst = false
            suffix = min(suffixIdeal, max(fixed, half))
            titleWidth = max(0, room - suffix)
          }
        }
        workspaceWidth = max(0, min(workspaceIdeal, suffix - fixed))
      }
      title.frame = CGRect(x: x - 2, y: (height - t.height) / 2, width: titleWidth + 4, height: t.height)
      if let workspace {
        // A truncated Text is as wide as its cut line ("Long ti…"), which can be less than it was offered: the suffix
        // follows that line, and when the title was sized first it has the room that frees (sized first itself, it keeps
        // its width and the Spacer takes it).
        let shownTitle = titleWidth < titleIdeal ? Self.truncatedWidth(page.rowTitle, font: title.font ?? .systemFont(ofSize: 13), in: titleWidth) : titleWidth
        if titleFirst { workspaceWidth = max(0, min(workspaceIdeal, suffix + titleWidth - shownTitle - fixed)) }
        var sx = x + shownTitle + 12
        let d = dash.intrinsicContentSize
        dash.frame = CGRect(x: sx - 2, y: (height - d.height) / 2, width: d.width, height: d.height)
        sx += d.width - 4 + 4
        if let drawn = TwinIconGlyph.draw(workspace.iconSpec, .init(color: .secondaryLabelColor, fontSize: 12, size: 16, height: 16),
                                          cache: cache, offline: page.isPrivate, appearance: appearance, scale: scale) {
          workspaceIcon.contents = drawn.image
          workspaceIcon.contentsScale = scale
          workspaceIcon.frame = drawn.frame.offsetBy(dx: sx, dy: (height - 16) / 2)
        } else {
          // Nothing to draw (not loaded yet, an empty symbol): its 16 pt slot stays empty.
          workspaceIcon.contents = nil
        }
        sx += 16 + 4
        let ws = workspaceTitle.intrinsicContentSize
        workspaceTitle.frame = CGRect(x: sx - 2, y: (height - ws.height) / 2, width: workspaceWidth + 4, height: ws.height)
      }
    }

    /// The width of `text` cut with "…" to fit `width`, as a one-line truncated Text draws it.
    static func truncatedWidth(_ text: String, font: NSFont, in width: CGFloat) -> CGFloat {
      guard width > 0 else { return 0 }
      let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
      let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [.font: font]))
      guard let cut = CTLineCreateTruncatedLine(line, Double(width), .end, ellipsis) else { return 0 }
      return min(width, ceil(CGFloat(CTLineGetTypographicBounds(cut, nil, nil, nil))))
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { tap?() }
    }
    override func accessibilityPerformPress() -> Bool { tap?(); return true }
  }
}
