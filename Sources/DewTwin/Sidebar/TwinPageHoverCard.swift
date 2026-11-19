import AppKit
import DewCore

// The twin's side of PageHoverCardController+SwiftUI.swift: a page's preview card (`PageHoverCardBubble`,
// `PageHoverCardBody` and `measure`, in AppKit). The controller (when it shows, where, the glide and the window's fade) is
// today's (PageHoverCardController.swift).
//
// The bubble fills the card's window 8 pt in (`PageHoverCardMetrics.pad`), at a floating card's corner (11 pt on macOS
// 26's 16 pt window): the tooltips' background (`DewToolTipBackground`, as `TwinToolTipBubble` draws it): on the glass
// frame, Apple's glass with the frame colour at the glass fill (the Ink fill in a private window); else the frame
// colour with a 0.5 pt primary 30 % hairline; the page rows' emboss on both. The body, clipped to the card's shape, 240
// pt wide: the picture from the page's top, 6 pt in, 228 pt wide, at most 142 pt tall, its corners concentric with the
// card's (the card's less 6, at least 2), the page's background (else primary 6 %) until it's decoded, then the picture
// filling it from its top, a 0.5 pt primary 10 % line inside its edge; then 10 pt in (8 under a picture), 2 pt apart:
// the title (13 pt, primary, up to 3 lines, cut at the end), "site · when" (11 pt, secondary, the dot primary 35 %, one
// line cut in the middle), and the state's symbol (12 pt) 5 pt before its word (11 pt), secondary, 2 pt further down.
// The next row's content fades in (ease-out 0.12 s) as the card moves over and the last row's goes at once; the picture
// fades in once decoded.

extension PageHoverCardController {
  /// The card's view for its window; `resized` hears its content's size as it changes.
  func makeCardContent(resized: @escaping @MainActor (CGSize) -> Void) -> NSView {
    TwinPageHoverCardView(controller: self, resized: resized)
  }

  /// A change to the card's content that fades in (the next row's content as the card moves over, the picture once it's
  /// decoded): made under the fade's animation, the twin's transaction (`TwinMotion`), which the card's observation hands
  /// its next update (SwiftUI's `withAnimation`).
  func fadeCardContent(_ change: () -> Void) {
    TwinMotion.with(Animation.easeOut(duration: PageHoverCardTiming.fadeIn)) { change() }
  }

  /// The card's size for `info`, as it's drawn (the picture's slot is the same with or without the picture decoded).
  func measureCard(_ info: PageHoverCardInfo, cornerRadius: CGFloat) -> CGSize {
    TwinPageHoverCardBody.measure(info, cornerRadius: cornerRadius)
  }
}

/// The card in its window (`PageHoverCardBubble`): the background filling the window less the shadow's room, the body on
/// it from its top, clipped to the card's shape. Hidden from accessibility: it's information, not a control.
@MainActor
final class TwinPageHoverCardView: NSView {
  private typealias M = PageHoverCardMetrics
  private weak var controller: PageHoverCardController?
  private let resized: @MainActor (CGSize) -> Void
  private let background = TwinPageHoverCardBackground()
  private let clip = Flipped()
  private var shownBody: TwinPageHoverCardBody?
  /// The body's size as last reported (`onGeometryChange`).
  private var reported: CGSize?
  private var radius = M.cornerRadius(windowCornerRadius: ShellGeometry.defaultWindowCornerRadius)
  private var look = NSAppearance(named: .aqua)!
  /// The palette's part of the background, kept by `update` (from the observation): `layout()` reads only this.
  private var ground = TwinPageHoverCardBackground.Look()
  private var observation: TwinObservation?

  init(controller: PageHoverCardController, resized: @escaping @MainActor (CGSize) -> Void) {
    self.controller = controller
    self.resized = resized
    super.init(frame: .zero)
    wantsLayer = true
    layerUsesCoreImageFilters = true
    addSubview(background)
    clip.wantsLayer = true
    clip.clipsToBounds = true
    clip.layer?.masksToBounds = true
    clip.layer?.cornerCurve = .continuous
    addSubview(clip)
    setAccessibilityElement(false)
    observation = TwinObservation(read: { [weak self] in self?.readState() }, changed: { [weak self] motion in self?.update(motion: motion) })
    update(motion: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  // `.accessibilityHidden(true)`.
  override func isAccessibilityElement() -> Bool { false }
  override func accessibilityChildren() -> [Any]? { [] }

  /// What the card shows: the model's page and picture, the page's own state (its title, address, sound…), the palette
  /// and the window's corner.
  private func readState() {
    guard let controller else { return }
    let app = controller.app
    let palette = app.palette
    _ = palette.resolvedColorScheme
    _ = palette.glassFrame
    _ = palette.background
    _ = palette.incognito
    _ = app.layout.windowCornerRadius
    _ = controller.model.image
    if let tab = controller.model.tab {
      _ = PageHoverCardInfo(tab: tab, app: app, picture: PageHoverCardController.picture(of: tab, app: app))
    }
  }

  /// `motion`: the animation the change was made under (`fadeCardContent`'s fade), nil for none.
  private func update(motion: Animation?) {
    guard let controller else { return }
    let app = controller.app
    let dark = app.palette.resolvedColorScheme == .dark
    look = NSAppearance(named: dark ? .darkAqua : .aqua)!
    if appearance?.name != look.name { appearance = look }
    ground = TwinPageHoverCardBackground.Look(app.palette)
    radius = M.cornerRadius(windowCornerRadius: app.layout.windowCornerRadius)
    layOutCard()
    guard let tab = controller.model.tab else {
      // The view goes at once (`removal: .identity`).
      shownBody?.removeFromSuperview()
      shownBody = nil
      reported = nil
      return
    }
    let info = PageHoverCardInfo(tab: tab, app: app, picture: PageHoverCardController.picture(of: tab, app: app))
    let scale = window?.backingScaleFactor ?? 2
    let body: TwinPageHoverCardBody
    if let shown = shownBody, shown.tabID == tab.id {
      body = shown
      body.show(info, image: controller.model.image, cornerRadius: radius, appearance: look, scale: scale, fade: motion)
    } else {
      // `.id(tab.id)`: another page's content is a new view; the last one's goes at once, this one fades in under the
      // change's animation (`insertion: .opacity`), its picture with it.
      shownBody?.removeFromSuperview()
      body = TwinPageHoverCardBody(tabID: tab.id)
      body.show(info, image: controller.model.image, cornerRadius: radius, appearance: look, scale: scale, fade: nil)
      clip.addSubview(body)
      shownBody = body
      reported = nil
      if let motion, let layer = body.layer {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 0
        CATransaction.commit()
        TwinLayerMotion.set(layer, "opacity", to: 1, animation: motion, gated: false)
      }
    }
    body.frame.origin = .zero
    let size = CGSize(width: M.width, height: body.height)
    if size != reported {
      reported = size
      resized(size)
    }
  }

  override func layout() {
    super.layout()
    layOutCard()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    // The state's symbol at this screen's scale.
    update(motion: nil)
  }

  /// The card in the window, the room for the emboss's shadow around it.
  private func layOutCard() {
    let card = CGRect(x: M.pad, y: M.pad, width: max(0, bounds.width - 2 * M.pad), height: max(0, bounds.height - 2 * M.pad))
    background.frame = bounds
    background.show(card: card, radius: radius, look: ground, appearance: look)
    clip.frame = card
    clip.layer?.cornerRadius = radius
  }

  private final class Flipped: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}

/// The bubble's background (`DewToolTipBackground(cornerRadius:)`, as `TwinToolTipBubble` draws it): on the glass frame,
/// the frame's glass with the frame colour at the glass fill (the Ink fill in a private window); else the frame colour
/// with a 0.5 pt primary 30 % hairline inside its edge; the page rows' emboss on both.
@MainActor
final class TwinPageHoverCardBackground: NSView {
  private var glass: NSView?
  /// Apple's thin edge line over the glass's fill (`maxGlassRim`, the small glass); the max glass twin only.
  private var rim: MaxGlassRimView?
  private let fill = TwinStillLayer()
  private let hairline = TwinStillShapeLayer()
  private let emboss = TwinEmboss()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layerUsesCoreImageFilters = true
    hairline.fillColor = nil
    hairline.lineWidth = 0.5
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// The palette's part of it: kept by its card from the card's observation, so a layout reads no app state.
  struct Look: Equatable {
    var glassFrame = false
    var background = NSColor.clear
    var incognito = false
    init() {}
    @MainActor init(_ palette: Palette) {
      glassFrame = palette.glassFrame
      background = palette.background
      incognito = palette.incognito
    }
  }

  /// The background on `card` (in this view's top-down coordinates).
  func show(card: CGRect, radius: CGFloat, look palette: Look, appearance: NSAppearance) {
    let empty = card.width <= 0 || card.height <= 0
    isHidden = empty
    guard !empty else { return }
    let dark = ColorMath.isDark(appearance)
    let color = palette.background
    if palette.glassFrame, #available(macOS 26, *) {
      let glassView = (glass as? TwinGlassView) ?? {
        let view = TwinGlassView()
        let fillView = TwinGlassFillView()
        fillView.wantsLayer = true
        fillView.autoresizingMask = [.width, .height]
        view.contentView = fillView
        addSubview(view, positioned: .below, relativeTo: nil)
        glass = view
        return view
      }()
      glassView.frame = card
      glassView.cornerRadius = radius
      if let fillView = glassView.contentView {
        fillView.frame = glassView.bounds
        // The opacity in the colour, as today's `FrameGlass` fill.
        let fillOpacity = palette.incognito ? InkGlass.glassFillOpacity : Palette.glassFillOpacity(dark: dark)
        fillView.layer?.backgroundColor = color.opacity(fillOpacity).cgColor(in: appearance)
        fillView.alphaValue = 1
      }
      fill.removeFromSuperlayer()
      hairline.removeFromSuperlayer()
      let rimView = rim ?? MaxGlassRimView()
      if rim == nil { addSubview(rimView, positioned: .above, relativeTo: glassView); rim = rimView }
      rimView.frame = card
      rimView.shape = { TwinShapes.continuous($0, radius: radius) }
    } else {
      glass?.removeFromSuperview()
      glass = nil
      rim?.removeFromSuperview()
      rim = nil
      fill.frame = card
      fill.cornerRadius = radius
      fill.cornerCurve = .continuous
      fill.backgroundColor = color.cgColor(in: appearance)
      hairline.frame = bounds
      hairline.path = TwinShapes.continuous(card.insetBy(dx: 0.25, dy: 0.25), radius: radius - 0.25)
      hairline.strokeColor = NSColor.labelColor.opacity(0.3).cgColor(in: appearance)
      if fill.superlayer == nil { layer?.insertSublayer(fill, at: 0) }
      if hairline.superlayer == nil { layer?.addSublayer(hairline) }
    }
    if emboss.shadow.superlayer == nil { layer?.insertSublayer(emboss.shadow, at: 0) }
    if emboss.light.superlayer == nil { layer?.addSublayer(emboss.light) }
    // Over the glass's own layer (still under the body, a view after this one).
    emboss.light.zPosition = 5
    emboss.update(rect: card, cornerRadius: radius, dark: dark, isOn: true)
  }
}

/// The card's content (`PageHoverCardBody`): the picture, then the title, "site · when" and the state's word, at the
/// card's width; its height is what it lays out (`height`), the same as `measure` gives.
@MainActor
final class TwinPageHoverCardBody: NSView {
  private typealias M = PageHoverCardMetrics
  /// The page it shows (`.id(tab.id)`).
  let tabID: UUID
  private(set) var height: CGFloat = 0
  /// The picture's slot (clipped to its shape), the picture in it, and the line inside its edge.
  private let slot = TwinStillLayer()
  private let picture = TwinStillLayer()
  private let edge = TwinStillShapeLayer()
  private let title = TwinWrapLabel(wrappingLabelWithString: "")
  private let subtitle = TwinLabel(labelWithString: "")
  private let stateIcon = TwinStillLayer()
  private let stateText = TwinLabel(labelWithString: "")
  private var shownImage: CGImage?

  init(tabID: UUID) {
    self.tabID = tabID
    super.init(frame: CGRect(x: 0, y: 0, width: M.width, height: 0))
    wantsLayer = true
    slot.masksToBounds = true
    slot.cornerCurve = .continuous
    slot.addSublayer(picture)
    picture.contentsGravity = .resize
    picture.minificationFilter = .trilinear
    picture.magnificationFilter = .linear
    picture.isHidden = true
    edge.fillColor = nil
    edge.lineWidth = 0.5
    layer?.addSublayer(slot)
    layer?.addSublayer(edge)
    layer?.addSublayer(stateIcon)
    title.font = .systemFont(ofSize: 13)
    title.textColor = .labelColor
    title.isSelectable = false
    title.maximumNumberOfLines = M.titleLines
    title.lineBreakMode = .byWordWrapping
    title.cell?.truncatesLastVisibleLine = true
    title.preferredMaxLayoutWidth = M.width - 2 * M.textInset
    subtitle.font = .systemFont(ofSize: 11)
    subtitle.maximumNumberOfLines = 1
    subtitle.lineBreakMode = .byTruncatingMiddle
    stateText.font = .systemFont(ofSize: 11)
    stateText.textColor = .secondaryLabelColor
    stateText.maximumNumberOfLines = 1
    stateText.lineBreakMode = .byTruncatingTail
    for label in [title, subtitle, stateText] as [NSTextField] { addSubview(label) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// The card's size for `info`, as it's drawn (`PageHoverCardBody.measure`): its laid-out height, rounded up.
  static func measure(_ info: PageHoverCardInfo, cornerRadius: CGFloat) -> CGSize {
    let body = TwinPageHoverCardBody(tabID: UUID())
    body.show(info, image: nil, cornerRadius: cornerRadius, appearance: NSAppearance(named: .aqua)!, scale: 2, fade: nil)
    return CGSize(width: M.width, height: body.height.rounded(.up))
  }

  /// Lays out `info` (and `image` in the picture's slot once decoded); `fade`: a picture that comes now fades in on it.
  func show(_ info: PageHoverCardInfo, image: CGImage?, cornerRadius: CGFloat, appearance: NSAppearance, scale: CGFloat, fade: Animation?) {
    let textWidth = M.width - 2 * M.textInset
    var y: CGFloat
    // The picture first, then the title under it.
    if let pictureHeight = info.pictureHeight {
      let rect = CGRect(x: M.pictureInset, y: M.pictureInset, width: M.pictureWidth, height: pictureHeight)
      let pictureRadius = M.pictureCornerRadius(cardCornerRadius: cornerRadius)
      slot.isHidden = false
      edge.isHidden = false
      slot.frame = rect
      slot.cornerRadius = pictureRadius
      let backdrop = info.pictureBackground.map { NSColor(red: $0.r, green: $0.g, blue: $0.b, alpha: $0.a) } ?? NSColor.labelColor.opacity(0.06)
      slot.backgroundColor = backdrop.cgColor(in: appearance)
      edge.frame = rect
      edge.path = TwinShapes.continuous(CGRect(origin: .zero, size: rect.size).insetBy(dx: 0.25, dy: 0.25), radius: pictureRadius - 0.25)
      edge.strokeColor = NSColor.labelColor.opacity(0.1).cgColor(in: appearance)
      show(image, in: rect.size, fade: fade)
      y = rect.maxY + M.textInset - 2
    } else {
      slot.isHidden = true
      edge.isHidden = true
      show(nil, in: .zero, fade: nil)
      y = M.textInset
    }
    // The title: up to three lines, cut at the end of the last.
    title.stringValue = info.title
    let titleHeight = ceil(title.sizeThatFits(NSSize(width: textWidth + 4, height: .greatestFiniteMagnitude)).height)
    title.frame = CGRect(x: M.textInset - 2, y: y, width: textWidth + 4, height: titleHeight)
    y += titleHeight
    // "site · when": one line, cut in the middle.
    if let text = Self.subtitle(info) {
      subtitle.isHidden = false
      subtitle.attributedStringValue = text
      let subtitleHeight = ceil(subtitle.intrinsicContentSize.height)
      y += 2
      subtitle.frame = CGRect(x: M.textInset - 2, y: y, width: textWidth + 4, height: subtitleHeight)
      y += subtitleHeight
    } else {
      subtitle.isHidden = true
    }
    // The state's symbol and word, 2 pt further down (`HStack(spacing: 5)`, centred on each other).
    if let state = info.state {
      stateText.isHidden = false
      stateText.stringValue = state.text
      let icon = TwinSymbols.image(state.symbol, pointSize: 12, color: .secondaryLabelColor, appearance: appearance, scale: scale)
      let iconSize = icon?.size ?? .zero
      let textSize = stateText.intrinsicContentSize
      let rowHeight = max(ceil(textSize.height), iconSize.height)
      y += 2 + 2
      stateIcon.isHidden = icon == nil
      stateIcon.contents = icon?.image
      stateIcon.contentsScale = icon?.scale ?? scale
      stateIcon.frame = CGRect(x: M.textInset, y: y + (rowHeight - iconSize.height) / 2, width: iconSize.width, height: iconSize.height)
      let textX = M.textInset + iconSize.width + (icon == nil ? 0 : 5)
      stateText.frame = CGRect(x: textX - 2, y: y + (rowHeight - textSize.height) / 2,
                               width: max(0, min(textSize.width, M.width - M.textInset - textX + 4)), height: textSize.height)
      y += rowHeight
    } else {
      stateText.isHidden = true
      stateIcon.isHidden = true
      stateIcon.contents = nil
    }
    y += M.textInset
    height = y
    setFrameSize(CGSize(width: M.width, height: y))
  }

  /// The decoded picture filling its slot from its top (`.aspectRatio(contentMode: .fill)`, `alignment: .top`): as wide
  /// as the slot or as tall, whichever covers it, centred across. One that comes under `fade` fades in on it.
  private func show(_ image: CGImage?, in size: CGSize, fade: Animation?) {
    if let image, image.width > 0, image.height > 0 {
      let iw = CGFloat(image.width), ih = CGFloat(image.height)
      let s = max(size.width / iw, size.height / ih)
      let w = iw * s, h = ih * s
      picture.frame = CGRect(x: (size.width - w) / 2, y: 0, width: w, height: h)
    }
    guard image !== shownImage else { return }
    let appearing = shownImage == nil && image != nil
    shownImage = image
    picture.contents = image
    picture.isHidden = image == nil
    if appearing, let fade {
      picture.opacity = 0
      TwinLayerMotion.set(picture, "opacity", to: 1, animation: fade, gated: false)
    } else {
      TwinLayerMotion.stop(picture, "opacity")
      picture.opacity = 1
    }
  }

  /// "site · when", the dot quieter than the two facts it splits (the folder peek's); nil without either.
  private static func subtitle(_ info: PageHoverCardInfo) -> NSAttributedString? {
    guard info.site != nil || info.when != nil else { return nil }
    let font = NSFont.systemFont(ofSize: 11)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingMiddle
    let fact: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph]
    let dot: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor.opacity(0.35), .paragraphStyle: paragraph]
    let text = NSMutableAttributedString()
    if let site = info.site { text.append(NSAttributedString(string: site, attributes: fact)) }
    if info.site != nil, info.when != nil { text.append(NSAttributedString(string: " · ", attributes: dot)) }
    if let when = info.when { text.append(NSAttributedString(string: when, attributes: fact)) }
    return text
  }
}
