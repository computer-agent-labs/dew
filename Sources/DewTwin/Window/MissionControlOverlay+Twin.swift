import AppKit
import DewCore

/// The overlay over a window's content while Mission Control shows (Window/MissionControlOverlay+SwiftUI.swift's
/// `MissionControlOverlayView` and `MissionControlOverlayContent`, in AppKit; the shared `MissionControlOverlays` puts it on
/// the window's frame view, over the content view). Never hit by the pointer, never first responder, so the window's focus
/// and pages stay as they are (nothing is resized or reloaded under it).
///
/// What it draws (`MissionControlOverlayContent`): a faint wash of the window's frame colour over the whole window, and in
/// the middle a see-through card in that colour with Dew's icon (the one picked for the Dock), "Dew is here", and with
/// more than one Dew window shown, the window's workspace (its icon and title); sized for a thumbnail
/// (`MissionControlOverlayMetrics`), in the window's light or dark.
@MainActor
final class MissionControlOverlayView: NSView {
  private var info: MissionControlOverlayInfo
  private var fadingOut = false
  /// The window's blur goes on and off with this view (`MissionControlOverlayInfo.setBlur`).
  private let setBlur: (Bool) -> Void
  /// What it says now (E2E).
  private(set) var lines = MissionControlOverlayLines(workspaceTitle: nil)

  /// What `layout` draws, read outside it (port rule 1): the palette's colours and scheme, the workspace's icon.
  private struct Look: Equatable {
    var background: NSColor
    var dark: Bool
    var icon: WorkspaceIcon?
    /// Dew's own workspaces' tile glyph, drawn in the icon's place (`SpecialWorkspaceGlyph`).
    var glyph: SpecialWorkspaceGlyph?
    var loaded: NSImage?
  }
  private var look: Look
  private var observation: TwinObservation?

  private let wash = CALayer()
  private let cardShadow = CAShapeLayer()
  private let card = CALayer()
  private let cardEdge = CAShapeLayer()
  private let appIcon = CALayer()
  private let title = TwinLabel(labelWithString: MissionControlOverlayLines.title)
  private let workspaceIcon = CALayer()
  private let workspaceTitle = TwinLabel(labelWithString: "")
  /// The Dock icon as last drawn, by its side in pixels.
  private var appIconDrawn: (pixels: Int, image: CGImage)?

  init(info: MissionControlOverlayInfo, lines: MissionControlOverlayLines, cornerRadius: CGFloat) {
    self.info = info
    self.lines = lines
    setBlur = info.setBlur
    look = Self.look(info)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = cornerRadius
    layer?.cornerCurve = WindowCorners.layerCurve
    layer?.masksToBounds = true
    // `alphaValue = 0` until `fadeIn` (the layer's opacity, faded in Core Animation).
    layer?.opacity = 0
    for l in [wash, cardShadow, card, cardEdge, appIcon, workspaceIcon] as [CALayer] {
      l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "path": NSNull(), "shadowPath": NSNull(),
                   "fillColor": NSNull(), "strokeColor": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
      layer?.addSublayer(l)
    }
    // The wash and the card under the labels' layers.
    for l in [wash, cardShadow, card, cardEdge] as [CALayer] { l.zPosition = -1 }
    cardShadow.fillColor = nil
    cardShadow.shadowColor = NSColor.black.cgColor
    cardShadow.shadowOpacity = 0.2
    cardEdge.fillColor = nil
    cardEdge.lineWidth = 1
    appIcon.contentsGravity = .resizeAspect
    appIcon.minificationFilter = .trilinear   // `.interpolation(.high)`
    for text in [title, workspaceTitle] {
      text.lineBreakMode = .byTruncatingTail
      text.maximumNumberOfLines = 1
      text.cell?.usesSingleLineMode = true
      text.setAccessibilityElement(false)
      addSubview(text)
    }
    title.alignment = .center
    setAccessibilityElement(false)
    setAccessibilityHidden(true)
    observe()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func update(info: MissionControlOverlayInfo, lines: MissionControlOverlayLines) {
    self.info = info
    self.lines = lines
    observe()
    needsLayout = true
  }

  /// The palette and the workspace's icon followed while it shows (the window's light and dark change under it).
  private func observe() {
    look = Self.look(info)
    applyAppearance()
    observation = TwinObservation(value: { [weak self] in self.map { Self.look($0.info) } }, changed: { [weak self] _ in
      guard let self else { return }
      self.look = Self.look(self.info)
      self.applyAppearance()
      self.needsLayout = true
    })
  }

  private static func look(_ info: MissionControlOverlayInfo) -> Look {
    let icon = info.workspace?.workspaceIcon
    return Look(background: info.palette.background, dark: info.palette.resolvedColorScheme == .dark, icon: icon,
                glyph: info.workspace.flatMap { SpecialWorkspaceGlyph.glyph(for: $0) }, loaded: icon.flatMap(TwinWorkspaceIcon.loadedImage))
  }

  /// `.environment(\.colorScheme, info.palette.resolvedColorScheme)`.
  private func applyAppearance() {
    let named: NSAppearance.Name = look.dark ? .darkAqua : .aqua
    if appearance?.name != named { appearance = NSAppearance(named: named) }
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override var acceptsFirstResponder: Bool { false }

  // MARK: Layout

  override func layout() {
    super.layout()
    let look = self.look
    let appearance = NSAppearance(named: look.dark ? .darkAqua : .aqua) ?? effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let m = MissionControlOverlayMetrics(windowSize: bounds.size)
    let primary = NSColor.labelColor
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    wash.frame = bounds
    wash.backgroundColor = look.background.withAlphaComponent(MissionControlOverlayMetrics.washOpacity).cgColor(in: appearance)

    // The column: the icon, the title, the workspace (if any), `spacing` apart, centred.
    let maxText = max(0, bounds.width - 2 * m.spacing - 2 * m.cardPaddingH)
    let titleText = MissionControlOverlayLines.title
    let titleFont = Self.fitted(titleText, size: m.titleSize, weight: .semibold, width: maxText)
    let titleSize = Self.measure(titleText, font: titleFont)
    let titleWidth = min(maxText, titleSize.width)
    let titleHeight = Self.lineHeight(NSFont.systemFont(ofSize: m.titleSize, weight: .semibold))
    var row: (text: String, iconSide: CGFloat, gap: CGFloat, textWidth: CGFloat, height: CGFloat, font: NSFont)?
    if let text = lines.workspaceTitle, info.workspace != nil {
      let font = NSFont.systemFont(ofSize: m.workspaceSize, weight: .medium)
      let gap = m.workspaceSize * 0.3
      let textWidth = min(max(0, maxText - m.workspaceSize - gap), Self.measure(text, font: font).width)
      row = (text, m.workspaceSize, gap, textWidth, max(m.workspaceSize, Self.lineHeight(font)), font)
    }
    let rowWidth = row.map { $0.iconSide + $0.gap + $0.textWidth } ?? 0
    let columnWidth = max(m.iconSide, titleWidth, rowWidth)
    let columnHeight = m.iconSide + m.spacing + titleHeight + (row.map { m.spacing + $0.height } ?? 0)
    let cardSize = CGSize(width: columnWidth + 2 * m.cardPaddingH, height: columnHeight + 2 * m.cardPaddingV)
    let cardFrame = CGRect(x: ((bounds.width - cardSize.width) / 2).rounded(), y: ((bounds.height - cardSize.height) / 2).rounded(),
                           width: cardSize.width, height: cardSize.height)

    // The card: the frame colour at 72 %, a primary 10 % line inside its edge, a soft shadow.
    let shape = TwinShapes.continuous(cardFrame, radius: m.cardRadius)
    cardShadow.frame = bounds
    cardShadow.shadowPath = shape
    cardShadow.shadowRadius = m.iconSide * 0.12
    cardShadow.shadowOffset = TwinShadow.offset(down: m.iconSide * 0.03, for: cardShadow)
    // Its fill: the layer's own background in Core Animation's continuous corner (TwinShapes.fill).
    TwinShapes.fill(card, cardFrame, radius: m.cardRadius)
    card.backgroundColor = look.background.withAlphaComponent(MissionControlOverlayMetrics.cardOpacity).cgColor(in: appearance)
    cardEdge.frame = bounds
    cardEdge.path = TwinShapes.continuous(cardFrame.insetBy(dx: 0.5, dy: 0.5), radius: max(0, m.cardRadius - 0.5))
    cardEdge.strokeColor = primary.withAlphaComponent(0.1).cgColor(in: appearance)

    var y = cardFrame.minY + m.cardPaddingV
    let midX = cardFrame.midX
    appIcon.frame = CGRect(x: midX - m.iconSide / 2, y: y, width: m.iconSide, height: m.iconSide)
    let pixels = Int((m.iconSide * scale).rounded())
    if appIconDrawn?.pixels != pixels {
      var rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
      if let image = NSApp.applicationIconImage?.cgImage(forProposedRect: &rect, context: nil, hints: [.interpolation: NSImageInterpolation.high.rawValue]) {
        appIconDrawn = (pixels, image)
      }
    }
    appIcon.contents = appIconDrawn?.image
    y += m.iconSide + m.spacing

    title.font = titleFont
    title.textColor = primary
    let titleFrameHeight = ceil(Self.lineHeight(titleFont))
    // A label's text sits 2 pt in from its frame on each side.
    title.frame = CGRect(x: (midX - titleWidth / 2).rounded() - 2, y: (y + (titleHeight - titleFrameHeight) / 2).rounded(),
                         width: ceil(titleWidth) + 4, height: titleFrameHeight)
    y += titleHeight

    workspaceIcon.isHidden = row == nil
    workspaceTitle.isHidden = row == nil
    workspaceTitle.stringValue = row?.text ?? ""
    if let row, let icon = look.icon {
      y += m.spacing
      let x = (midX - rowWidth / 2).rounded()
      let ink = primary.withAlphaComponent(0.8)
      let box = CGRect(x: x, y: y + (row.height - row.iconSide) / 2, width: row.iconSide, height: row.iconSide)
      if let drawn = TwinWorkspaceIcon.draw(icon, glyph: look.glyph, loaded: look.loaded, color: ink, fontSize: m.workspaceSize * 0.85, weight: .regular,
                                            box: row.iconSide, imageCornerRadius: m.workspaceSize * 0.2, maxGlyphWidth: nil,
                                            appearance: appearance, scale: scale) {
        drawn.apply(to: workspaceIcon)
        workspaceIcon.contentsScale = scale
        workspaceIcon.frame = drawn.frame.offsetBy(dx: box.minX, dy: box.minY)
      } else {
        TwinSymbols.clear(workspaceIcon); workspaceIcon.contents = nil
      }
      workspaceTitle.font = row.font
      workspaceTitle.textColor = ink
      let textHeight = ceil(Self.lineHeight(row.font))
      workspaceTitle.frame = CGRect(x: box.maxX + row.gap - 2, y: (y + (row.height - textHeight) / 2).rounded(), width: ceil(row.textWidth) + 4,
                                    height: textHeight)
    }
  }

  /// SwiftUI's Text line: ascender, descender and leading.
  private static func lineHeight(_ font: NSFont) -> CGFloat { font.ascender - font.descender + font.leading }

  private static func measure(_ text: String, font: NSFont) -> CGSize {
    let s = (text as NSString).size(withAttributes: [.font: font])
    return CGSize(width: ceil(s.width), height: ceil(s.height))
  }

  /// `.lineLimit(1).minimumScaleFactor(0.5)`: the font shrunk to fit `width`, to half its size at most.
  private static func fitted(_ text: String, size: CGFloat, weight: NSFont.Weight, width: CGFloat) -> NSFont {
    let font = NSFont.systemFont(ofSize: size, weight: weight)
    let natural = measure(text, font: font).width
    guard natural > width, natural > 0 else { return font }
    return NSFont.systemFont(ofSize: max(size * 0.5, (size * width / natural).rounded(.down)), weight: weight)
  }

  // MARK: Fading

  private static var animates: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  func fadeIn() {
    fadingOut = false
    setBlur(true)
    fade(to: 1, duration: Motion.duration(0.15))  // today's: at the app's length
  }

  func fadeOutAndRemove(animated: Bool) {
    fadingOut = true
    setBlur(false)
    guard animated, Self.animates else { removeFromSuperview(); return }
    fade(to: 0, duration: Motion.duration(0.12))
    DispatchQueue.main.asyncAfter(deadline: .now() + Motion.duration(0.12)) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.fadingOut else { return }
        self.removeFromSuperview()
      }
    }
  }

  /// The layer's opacity on NSAnimationContext's default curve (today's `animator().alphaValue`).
  private func fade(to value: Float, duration: CFTimeInterval) {
    guard let layer else { return }
    let from = (layer.animation(forKey: "fade") != nil ? layer.presentation()?.opacity : nil) ?? layer.opacity
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = value
    if Self.animates, from != value {
      let animation = CABasicAnimation(keyPath: "opacity")
      animation.fromValue = from
      animation.toValue = value
      animation.duration = duration  // motion: the callers pass Motion.duration
      animation.timingFunction = CAMediaTimingFunction(name: .default)
      layer.add(animation, forKey: "fade")
    } else {
      layer.removeAnimation(forKey: "fade")
    }
    CATransaction.commit()
  }
}

/// The light blur over a window's content while Mission Control shows its overlay (`MissionControlBlurLayer`): Liquid
/// Glass at `MissionControlOverlayMetrics.blurStrength` over the pages, from macOS 26 (before 26 there's none, only the
/// card and its wash), fading in and out over 0.15 s. Part of the window's own views, so the thumbnail shows it. Takes no
/// clicks. The glass is made as it comes on and goes once it has faded out: nothing at rest.
@MainActor
final class TwinMissionControlBlur: NSView {
  private let read: @MainActor () -> Bool
  /// Kept over its siblings each time it comes on (the mini-window's: over everything in it, as today's `.overlay`).
  private let staysOnTop: Bool
  private var glass: NSView?
  private var observation: TwinObservation?
  private var on = false
  private var generation = 0

  init(staysOnTop: Bool = false, shown: @escaping @MainActor () -> Bool) {
    read = shown
    self.staysOnTop = staysOnTop
    super.init(frame: .zero)
    wantsLayer = true
    autoresizingMask = [.width, .height]
    setAccessibilityElement(false)
    observation = TwinObservation(value: { [weak self] in self?.wanted() ?? false }, changed: { [weak self] _ in
      guard let self else { return }
      self.set(self.wanted(), animated: true)
    })
    set(wanted(), animated: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private func wanted() -> Bool { read() && LiquidGlass.isAvailable }

  override func layout() {
    super.layout()
    glass?.frame = bounds
  }

  private func set(_ shown: Bool, animated: Bool) {
    guard shown != on else { return }
    on = shown
    generation += 1
    let motion = animated ? AnimationPolicy.app(.easeInOut(duration: 0.15)) : nil
    if shown {
      guard #available(macOS 26, *) else { return }
      if staysOnTop, let superview, superview.subviews.last !== self { superview.addSubview(self, positioned: .above, relativeTo: nil) }
      let view: NSView = glass ?? {
        let view = TwinGlassView()
        view.wantsLayer = true
        view.layer?.opacity = 0
        addSubview(view)
        glass = view
        return view
      }()
      view.frame = bounds
      if let layer = view.layer {
        TwinLayerMotion.set(layer, "opacity", to: MissionControlOverlayMetrics.blurStrength, animation: motion)
      }
    } else if let view = glass, let layer = view.layer {
      TwinLayerMotion.set(layer, "opacity", to: 0, animation: motion)
      let generation = self.generation
      DispatchQueue.main.asyncAfter(deadline: .now() + (motion?.duration ?? 0)) { [weak self] in
        MainActor.assumeIsolated { self?.dropGlass(after: generation) }
      }
    }
  }

  /// The glass goes once it has faded out, unless it came on again since.
  private func dropGlass(after generation: Int) {
    guard self.generation == generation, !on else { return }
    glass?.removeFromSuperview()
    glass = nil
  }
}
