import AppKit
import DewCore

/// The native error page (Content/Feedback/ContentFeedbackViews.swift's `ErrorPageView`, in AppKit): the 50 pt bold
/// emoji in a 55 pt frame, 25 pt above the 28 pt bold title, 10 pt above the secondary title-3 light text (at most 600
/// wide), the one button 25 + 10 pt under it; on the palette's background below the band; it springs in from 1 % and
/// fades in (`.spring()`) when it appears.
@MainActor
final class TwinErrorPage: NSView {
  private let app: AppState
  let tab: BrowserTab
  private let error: LoadError
  private let seed = UInt64.random(in: .min ... .max)
  private let column = TwinSettingsPage.Flipped()  // top-down, as the layout below places it
  private let emoji = TwinLabel(labelWithString: "")
  private let title = TwinWrapLabel(wrappingLabelWithString: "")
  private let text = TwinWrapLabel(wrappingLabelWithString: "")
  private let button: TwinContentNavigationButton
  private var content: ErrorPageContent?
  /// The palette's background, read in its observation: `layout()` reads only this (port rule 1).
  private var background: NSColor
  private var observation: TwinObservation?
  var topInset: CGFloat = 0 { didSet { if topInset != oldValue { needsLayout = true } } }

  init(app: AppState, tab: BrowserTab, error: LoadError) {
    self.app = app
    self.tab = tab
    self.error = error
    content = ErrorPageContent.make(code: error.code, url: error.failedURL ?? tab.url, canGoBack: app.runtime.canGoBack(tab), seed: seed)
    button = TwinContentNavigationButton(app: app, title: content?.action.rawValue ?? "", style: tab.displayInSideView ? .mainAlt : .main)
    background = app.palette.background
    super.init(frame: .zero)
    wantsLayer = true
    observation = TwinObservation(value: { [weak app] in app?.palette.background }, changed: { [weak self] _ in
      guard let self else { return }
      self.background = self.app.palette.background
      self.needsLayout = true
    })
    column.wantsLayer = true
    addSubview(column)
    emoji.font = .systemFont(ofSize: 50, weight: .bold)
    emoji.alignment = .center
    title.font = .systemFont(ofSize: 28, weight: .bold)
    title.alignment = .center
    text.font = .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title3).pointSize, weight: .light)
    text.alignment = .center
    for view in [emoji, title, text, button] as [NSView] { column.addSubview(view) }
    button.action = { [weak self] in self?.perform() }
    setAccessibilityIdentifier("content.errorPage")
    E2EViewFramesTwin.tag(self, "content.errorPage.\(tab.id.uuidString)")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var appeared = false

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil, !appeared else { return }
    appeared = true
    layoutSubtreeIfNeeded()
    guard let layer = column.layer, let motion = AnimationPolicy.app(.spring) else { return }
    // Scaled about its middle from 1 %, faded in.
    let mid = CGPoint(x: column.bounds.midX, y: column.bounds.midY)
    let small = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-mid.x, -mid.y, 0), CATransform3DMakeScale(0.01, 0.01, 1)),
                                    CATransform3DMakeTranslation(mid.x, mid.y, 0))
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.transform = small
    layer.opacity = 0
    CATransaction.commit()
    TwinLayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: CATransform3DIdentity), animation: motion)
    TwinLayerMotion.set(layer, "opacity", to: 1, animation: motion)
  }

  private func perform() {
    guard let action = content?.action else { return }
    switch action {
    case .reload, .forceReload: app.runtime.reload(tab)
    case .editURL: app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id)))
    case .goBack: app.runtime.goBack(tab)
    }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    layer?.backgroundColor = background.cgColor(in: appearance)
    guard let content else { column.isHidden = true; return }
    column.isHidden = false
    emoji.stringValue = content.icon
    title.stringValue = content.title
    text.stringValue = content.text
    title.textColor = .labelColor
    text.textColor = .secondaryLabelColor
    // The area under the band, 10 pt in; the column centred in it.
    let area = CGRect(x: 10, y: topInset + 10, width: max(0, bounds.width - 20), height: max(0, bounds.height - topInset - 20))
    let titleWidth = area.width
    let textWidth = min(600, area.width)
    let th = ceil(title.sizeThatFits(NSSize(width: titleWidth, height: .greatestFiniteMagnitude)).height)
    let xh = ceil(text.sizeThatFits(NSSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
    let bs = button.fittingSize
    let total = 55 + 25 + th + 10 + xh + 25 + 10 + bs.height
    column.frame = CGRect(x: area.minX, y: area.minY + max(0, (area.height - total) / 2), width: area.width, height: total)
    var y: CGFloat = 0
    let es = emoji.intrinsicContentSize
    emoji.frame = CGRect(x: (area.width - es.width) / 2, y: (55 - es.height) / 2, width: es.width, height: es.height)
    y += 55 + 25
    title.frame = CGRect(x: 0, y: y, width: titleWidth, height: th)
    y += th + 10
    text.frame = CGRect(x: (area.width - textWidth) / 2, y: y, width: textWidth, height: xh)
    y += xh + 25 + 10
    button.frame = CGRect(x: (area.width - bs.width) / 2, y: y, width: bs.width, height: bs.height)
  }
}

/// A new page (or an empty workspace) in incognito (Content/NewPage/NewPageBackgroundView.swift's `IncognitoNewPageView`,
/// in AppKit): the incognito ink, as glass filled like the incognito frame from macOS 26; the hat and glasses at 194 pt,
/// the text colour at 7 %, 24 pt above the middle; one line, 12.5 pt in the muted colour, centred at most 380 wide with
/// 3 pt between lines, 70 pt off the bottom; below the band.
@MainActor
final class TwinIncognitoNewPage: NSView {
  private let fill = TwinGlassFillView()
  private var glass: NSView?
  private let hat = TwinStillLayer()
  private let line = TwinWrapLabel(wrappingLabelWithString: "")
  var topInset: CGFloat = 0 { didSet { if topInset != oldValue { needsLayout = true } } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
    fill.wantsLayer = true
    if #available(macOS 26, *), LiquidGlass.isAvailable {
      let view = TwinGlassView()
      view.overDesktop = true   // the page card's glass shows the desktop (IncognitoNewPageView)
      view.contentView = fill
      addSubview(view)
      glass = view
    } else {
      addSubview(fill)
    }
    hat.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    // Over the glass's view: a raw sublayer of this view's layer would sit under its subviews' layers,
    // and the glass hid the hat.
    hat.zPosition = 1
    layer?.addSublayer(hat)
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    style.lineSpacing = 3
    line.attributedStringValue = NSAttributedString(string: "Nothing here is saved. Websites and your network can still see what you visit.",
                                                    attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: InkGlass.mutedText,
                                                                 .paragraphStyle: style])
    addSubview(line)
    setAccessibilityIdentifier("content.incognitoNewPage")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    let area = CGRect(x: 0, y: topInset, width: bounds.width, height: max(0, bounds.height - topInset))
    if let glass {
      glass.frame = area
      // The opacity in the colour, as today's `FrameGlass`.
      fill.layer?.backgroundColor = InkGlass.newPage.cgColor.copy(alpha: InkGlass.newPage.cgColor.alpha * InkGlass.glassFillOpacity)
      fill.alphaValue = 1
    } else {
      fill.frame = area
      fill.layer?.backgroundColor = InkGlass.newPage.cgColor
    }
    let scale = window?.backingScaleFactor ?? 2
    if let base = DewImage.nsImage(named: DewSymbol.incognito.rawValue),
       let image = base.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 194, weight: .regular)) ?? Optional(base) {
      let size = image.size
      if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        TwinTint.draw(image, in: NSRect(origin: .zero, size: size), color: InkGlass.text.withAlphaComponent(0.07))
        NSGraphicsContext.restoreGraphicsState()
        hat.contents = rep.cgImage
        hat.contentsScale = scale
        hat.frame = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2 - 24, width: size.width, height: size.height)
      }
    }
    // Today's `Text` sits in a `.frame(maxWidth: 380)` that is 380 wide, centred in it at its own width: its longest line
    // counted up to the next whole point, on whole pixels; its lines are centred in that width. A
    // wrapping label keeps 4 pt either side of its words. Centred in 380 its words drew 0.54 px right.
    let width = min(380, area.width)
    let longest = line.attributedStringValue.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                          options: [.usesLineFragmentOrigin, .usesFontLeading]).width
    let textWidth = min(width, ceil(longest))
    // The field wraps a line that runs within ~0.2 pt of its room: a hair more then, so it keeps today's lines.
    let room = textWidth - longest < 0.25 ? 0.5 : 0
    let h = ceil(line.sizeThatFits(NSSize(width: textWidth + 8 + room, height: .greatestFiniteMagnitude)).height)
    line.frame = CGRect(x: area.midX - width / 2 + (width - textWidth) / 2 - 4 - room / 2, y: area.maxY - 70 - h,
                        width: textWidth + 8 + room, height: h)
  }
}
