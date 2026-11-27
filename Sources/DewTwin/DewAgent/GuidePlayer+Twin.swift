import AppKit
import DewCore

// The guide's box and card in AppKit and Core Animation (GuidePlayer+SwiftUI.swift's `GuideMarkView`, `GuideCardView`,
// `GuideCardGlass` and `GuideCardShape`'s path): the twin shares the player and its windows (GuidePlayer.swift) and gives
// them these views.

extension GuideMarkWindow {
  static func makeContent(_ model: GuideMarkModel) -> NSView { TwinGuideMarkView(model: model) }
}

extension GuideCardPanel {
  static func makeContent(_ model: GuideCardModel, palette: Palette) -> NSView { TwinGuideCardView(model: model, palette: palette) }
}

/// The box (`GuideMarkView`): the corner brackets (2.5 pt, round) in the model's colour (Dew Agent's for guides, an agent's
/// for its points, `UIPointPlayer`) on a fill of it (6 %, 18 % once the
/// step is done), r = min(8, half the box's height), with a glow of the colour at 35 % (4 pt) round both. The card points
/// at it with its notch (`TwinGuideCardGlass`); there's no arrow. Laid out top-down from the window's top left.
@MainActor
final class TwinGuideMarkView: NSView {
  private let model: GuideMarkModel
  private struct Shown: Equatable {
    var box: CGRect = .zero
    var done = false
    var colour: NSColor = GuideMarkModel.dewAgent
  }
  private var shown = Shown()
  private var observation: TwinObservation?
  /// What the paths (and their shadow paths) were last made for, so a layout that doesn't move the box keeps them.
  private var drawnBox: CGSize?
  /// The fill and brackets together. SwiftUI's glow falls round both, from their alpha: each part carries its own
  /// shadow with a `shadowPath` (the fill's at the fill's opacity, so the glow through its 6 % stays as faint), not the
  /// group's, so Core Animation doesn't read the shapes' pixels back for it. The bracket's glow lies over the fill, but
  /// both are Dew Agent's colour, so it looks the same.
  private let mark = TwinStillLayer()
  private let fill = TwinStillShapeLayer()
  private let brackets = TwinStillShapeLayer()

  init(model: GuideMarkModel) {
    self.model = model
    super.init(frame: .zero)
    wantsLayer = true
    for l in [fill, brackets] {
      l.shadowRadius = 4
      l.shadowOffset = .zero
    }
    brackets.shadowOpacity = 1
    mark.addSublayer(fill)
    mark.addSublayer(brackets)
    layer?.addSublayer(mark)
    brackets.fillColor = nil
    brackets.lineCap = .round
    brackets.lineJoin = .round
    brackets.lineWidth = 2.5
    shown = read()
    observation = TwinObservation(value: { [weak self] in self?.read() ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = self.read()
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private func read() -> Shown { Shown(box: model.box, done: model.done, colour: model.colour) }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let colour = shown.colour.cgColor(in: effectiveAppearance)
    let box = shown.box
    let radius = min(8, box.height / 2)
    let local = CGRect(origin: .zero, size: box.size)
    let glow = shown.colour.withAlphaComponent(0.35).cgColor(in: effectiveAppearance)
    let fillOpacity: CGFloat = shown.done ? 0.18 : 0.06
    mark.frame = box
    fill.frame = local
    brackets.frame = local
    if drawnBox != box.size {
      drawnBox = box.size
      let rounded = TwinShapes.continuous(local, radius: radius)
      fill.path = rounded
      fill.shadowPath = rounded
      let corners = TwinAgentShapes.brackets(in: local, radius: radius)
      brackets.path = corners
      brackets.shadowPath = corners.copy(strokingWithWidth: brackets.lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)
        .normalized()
    }
    fill.fillColor = shown.colour.withAlphaComponent(fillOpacity).cgColor(in: effectiveAppearance)
    fill.shadowColor = glow
    fill.shadowOpacity = Float(fillOpacity)
    brackets.shadowColor = glow
    brackets.strokeColor = colour
  }
}

/// The card (`GuideCardView`): on the agent's glass in Dew Agent's colour in the card's notched shape (`TwinGuideCardGlass`,
/// its notch towards the control), 300 pt wide with 12 pt inside and `GuideCardPanel.inset` round it (room for the notch
/// and the shadow); a dot and "Help · <title>" (11 pt semibold, Dew Agent's colour, one line), 8 pt under it the step's
/// words (13 pt semibold) or "Can't find that here. Next goes on without it.", and a row: ✓ once done, "Step n of m"
/// (11 pt, grey, even digits), then the small Next (Done on the last step) and "End  esc" buttons. Once the guide is
/// done: ✓ Done (13 pt semibold) and the guide's closing words (13 pt). Its buttons take the first click.
@MainActor
final class TwinGuideCardView: NSView {
  private let model: GuideCardModel
  private struct Shown: Equatable {
    var title = ""
    var note = ""
    var index = 0
    var total = 1
    var done = false
    var missing = false
    var finished = false
    /// `GuideCardModel.notch`, apart (a tuple isn't Equatable): the edge, nil without one, and how far along it.
    var notchEdge: GuideCardPlacement.Edge?
    var notchOffset: CGFloat = 0
  }
  private var shown = Shown()
  private var observation: TwinObservation?

  private let glass: TwinGuideCardGlass
  private let dot = TwinStillLayer()
  private let header = TwinLabel(labelWithString: "")
  private let note = TwinWrapLabel(wrappingLabelWithString: "")
  private let doneLabel = TwinLabel(labelWithString: "Done")
  private let step = TwinLabel(labelWithString: "")
  private let check = TwinStillLayer()
  private let nextButton: FirstClickButton
  private let endButton: FirstClickButton
  private var targets: [Target] = []

  private static let width: CGFloat = 300
  private static let inset: CGFloat = 12
  private static let outside: CGFloat = GuideCardPanel.inset
  private static let spacing: CGFloat = 8
  private static let rowSpacing: CGFloat = 6

  init(model: GuideCardModel, palette: Palette) {
    self.model = model
    glass = TwinGuideCardGlass(palette: palette)
    nextButton = FirstClickButton(title: "Next", target: nil, action: nil)
    endButton = FirstClickButton(title: "End", target: nil, action: nil)
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(glass)
    dot.cornerRadius = 3.5
    layer?.addSublayer(dot)
    dot.zPosition = 6
    header.font = .systemFont(ofSize: 11, weight: .semibold)
    header.textColor = .dewAgent
    header.lineBreakMode = .byTruncatingTail
    header.maximumNumberOfLines = 1
    note.textColor = .labelColor
    doneLabel.font = .systemFont(ofSize: 13, weight: .semibold)
    doneLabel.textColor = .labelColor
    step.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    step.textColor = .secondaryLabelColor
    check.zPosition = 6
    layer?.addSublayer(check)
    let actions: [(NSButton, @MainActor () -> Void)] = [(nextButton, { [weak model] in model?.next() }), (endButton, { [weak model] in model?.end() })]
    for (button, run) in actions {
      let target = Target(run)
      targets.append(target)
      button.target = target
      button.action = #selector(Target.fire)
      button.bezelStyle = .push
      button.controlSize = .small
      button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
    }
    // "End" and a grey "  esc".
    let small = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .small))
    let end = NSMutableAttributedString(string: "End", attributes: [.font: small, .foregroundColor: NSColor.labelColor])
    end.append(NSAttributedString(string: "  esc", attributes: [.font: small, .foregroundColor: NSColor.secondaryLabelColor]))
    endButton.attributedTitle = end
    endButton.setAccessibilityLabel("End  esc")
    for view in [header, note, doneLabel, step, nextButton, endButton] as [NSView] { addSubview(view) }
    E2EViewFramesTwin.tag(nextButton, "guide.next")
    E2EViewFramesTwin.tag(endButton, "guide.end")
    E2EViewFramesTwin.tag(self, "guide.card")
    shown = read()
    apply()
    observation = TwinObservation(value: { [weak self] in self?.read() ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = self.read()
      self.apply()
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  @MainActor
  private final class Target: NSObject {
    let run: @MainActor () -> Void
    init(_ run: @escaping @MainActor () -> Void) { self.run = run }
    @objc func fire() { run() }
  }

  private final class FirstClickButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  }

  private func read() -> Shown {
    Shown(title: model.title, note: model.note, index: model.index, total: model.total, done: model.done,
          missing: model.missing, finished: model.finished, notchEdge: model.notch?.edge, notchOffset: model.notch?.offset ?? 0)
  }

  /// The words and which parts show, from `shown`.
  private func apply() {
    header.setIfChanged(NSAttributedString(string: "Help · \(shown.title)", attributes: [
      .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.dewAgent]))
    let words = shown.finished ? shown.note : (shown.missing ? "Can't find that here. Next goes on without it." : shown.note)
    note.setIfChanged(NSAttributedString(string: words, attributes: [
      .font: NSFont.systemFont(ofSize: 13, weight: shown.finished ? .regular : .semibold), .foregroundColor: NSColor.labelColor]))
    note.isHidden = shown.finished && shown.note.isEmpty
    doneLabel.isHidden = !shown.finished
    for view in [step, nextButton, endButton] as [NSView] { view.isHidden = shown.finished }
    step.setIfChanged(NSAttributedString(string: shown.total > 1 ? "Step \(shown.index + 1) of \(shown.total)" : "", attributes: [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]))
    let nextTitle = shown.index + 1 < shown.total ? "Next" : "Done"
    if nextButton.title != nextTitle { nextButton.title = nextTitle }
    glass.notch = shown.notchEdge.map { ($0, shown.notchOffset) }
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  private var contentWidth: CGFloat { Self.width - 2 * Self.inset }

  private func wrapHeight(_ label: NSTextField) -> CGFloat {
    ceil(label.sizeThatFits(NSSize(width: contentWidth + 4, height: .greatestFiniteMagnitude)).height)
  }

  /// The ✓ at 13 pt (the card's body size) in Dew Agent's colour.
  private func checkImage() -> TwinSymbols.Rendered? {
    TwinSymbols.image("checkmark.circle.fill", pointSize: 13, color: .dewAgent, appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2)
  }

  /// Each part's place, top-down from the card's top left (outside margin included).
  private struct Places {
    var header: CGFloat = 0, headerHeight: CGFloat = 0
    var note: CGFloat = 0, noteHeight: CGFloat = 0
    var row: CGFloat = 0, rowHeight: CGFloat = 0
    var height: CGFloat = 0
  }

  /// What the card's places depend on: the words and parts shown, and the appearance and scale they're measured in (the
  /// width is fixed). The player asks for the card's size every 0.15 s while a guide plays; it's measured again (text
  /// layout, the buttons' sizes) only when one of these changes.
  private struct PlacesKey: Equatable {
    var shown: Shown
    var appearance: NSAppearance.Name
    var scale: CGFloat
  }
  private var measured: (key: PlacesKey, places: Places)?

  private func places() -> Places {
    // The notch moves the glass's outline only, not the words: a card that slides along its control isn't measured again.
    var words = shown
    words.notchEdge = nil
    words.notchOffset = 0
    let key = PlacesKey(shown: words, appearance: effectiveAppearance.name, scale: window?.backingScaleFactor ?? 2)
    if let measured, measured.key == key { return measured.places }
    let p = measure()
    measured = (key, p)
    return p
  }

  private func measure() -> Places {
    var p = Places()
    var y = Self.outside + Self.inset
    p.header = y
    p.headerHeight = max(7, ceil(header.intrinsicContentSize.height))
    y += p.headerHeight + Self.spacing
    if shown.finished {
      // ✓ Done, then the closing words.
      p.row = y
      p.rowHeight = max(ceil(doneLabel.intrinsicContentSize.height), checkImage()?.size.height ?? 0)
      y += p.rowHeight
      if !note.isHidden {
        y += Self.spacing
        p.note = y
        p.noteHeight = wrapHeight(note)
        y += p.noteHeight
      }
    } else {
      p.note = y
      p.noteHeight = wrapHeight(note)
      y += p.noteHeight + Self.spacing
      p.row = y
      p.rowHeight = max(nextButton.fittingSize.height, endButton.fittingSize.height, ceil(step.intrinsicContentSize.height),
                        shown.done ? checkImage()?.size.height ?? 0 : 0)
      y += p.rowHeight
    }
    p.height = y + Self.inset + Self.outside
    return p
  }

  /// What the player sizes its panel to (`GuideCardPanel.fittingSize`): the card as the model is now (read here, not in
  /// `layout()`), as the hosting view measures today's.
  override var fittingSize: NSSize {
    let now = read()
    if now != shown {
      shown = now
      apply()
      observation?.resync()
    }
    return NSSize(width: Self.width + 2 * Self.outside, height: places().height)
  }

  override func layout() {
    super.layout()
    let p = places()
    let x = Self.outside + Self.inset
    // The glass's outline with `GuideCardShape.depth` of room round the card for its notch (`.padding(-depth)`).
    let depth = GuideCardShape.depth
    glass.frame = CGRect(x: Self.outside - depth, y: Self.outside - depth, width: Self.width + 2 * depth,
                         height: max(0, bounds.height - 2 * Self.outside) + 2 * depth)
    // The dot and the title, centred on each other.
    dot.frame = CGRect(x: x, y: p.header + (p.headerHeight - 7) / 2, width: 7, height: 7)
    dot.backgroundColor = NSColor.dewAgent.cgColor(in: effectiveAppearance)
    let headerSize = header.intrinsicContentSize
    header.frame = CGRect(x: x + 7 + 6 - 2, y: p.header + (p.headerHeight - headerSize.height) / 2,
                          width: min(headerSize.width, contentWidth - 7 - 6 + 4), height: headerSize.height)
    if !note.isHidden { note.frame = CGRect(x: x - 2, y: p.note, width: contentWidth + 4, height: p.noteHeight) }
    let showsCheck = shown.finished || shown.done
    var cx = x
    if showsCheck, let g = checkImage() {
      check.isHidden = false
      check.contents = g.image
      check.contentsScale = g.scale
      check.frame = CGRect(x: x, y: p.row + (p.rowHeight - g.size.height) / 2, width: g.size.width, height: g.size.height)
      cx = x + g.size.width + Self.rowSpacing
    } else {
      check.isHidden = true
    }
    if shown.finished {
      let s = doneLabel.intrinsicContentSize
      doneLabel.frame = CGRect(x: cx - 2, y: p.row + (p.rowHeight - s.height) / 2, width: s.width, height: s.height)
      return
    }
    let stepSize = step.intrinsicContentSize
    step.frame = CGRect(x: cx - 2, y: p.row + (p.rowHeight - stepSize.height) / 2, width: stepSize.width, height: stepSize.height)
    let endSize = endButton.fittingSize
    let nextSize = nextButton.fittingSize
    let right = x + contentWidth
    endButton.frame = CGRect(x: right - endSize.width, y: p.row + (p.rowHeight - endSize.height) / 2, width: endSize.width, height: endSize.height)
    nextButton.frame = CGRect(x: endButton.frame.minX - Self.rowSpacing - nextSize.width, y: p.row + (p.rowHeight - nextSize.height) / 2,
                              width: nextSize.width, height: nextSize.height)
  }
}

/// `GuideCardGlass` in AppKit and Core Animation (`TwinAgentGlass` in the card's notched shape): Liquid Glass cut to the
/// shape through a mask over Apple's glass view (SwiftUI's `liquidGlass(in:)` takes the shape itself; solid before macOS
/// 26), the frame's background over it at the glass fill (all of it when solid), Dew Agent's colour at 25 %, a 0.75 pt
/// hairline of Dew Agent's colour (50 % dark, 35 % light) so the notch reads as the card's, and a soft shadow (black, 45 %
/// dark / 14 % light, blur 3, 1.5 pt down) outside the shape only, reaching 4 pt past its frame. No emboss: today's
/// `GuideCardGlass` has none. Its bounds are the card with `GuideCardShape.depth` of room round it; the path is
/// `GuideCardShape`'s (`Self.path`), made again only when its size or notch changes. The palette's background is read
/// in its observation (a value compared), never in `layout()`.
@MainActor
final class TwinGuideCardGlass: NSView {
  private let palette: Palette
  /// Where the notch is (`GuideCardModel.notch`), set by the card from its own observation.
  var notch: (edge: GuideCardPlacement.Edge, offset: CGFloat)? {
    didSet { if notch?.edge != oldValue?.edge || notch?.offset != oldValue?.offset { needsLayout = true } }
  }
  /// The tint's and hairline's colour: Dew Agent's for guides, the agent's on its point's card (`TwinUIPointCardView`).
  var colour: NSColor = GuideMarkModel.dewAgent {
    didSet { if colour != oldValue { needsLayout = true } }
  }
  private let outerShadow = TwinStillLayer()
  private let shadowMask = TwinStillShapeLayer()
  /// Flipped as the card is: its mask and fill take the card's top-down path. A plain (unflipped) host laid them out
  /// bottom-up, so the glass and fill had the notch on the far edge while the tint and edge had it on the near one.
  private let glassHost = TwinFlippedView()
  private let glassMask = TwinStillShapeLayer()
  private var glass: NSView?
  private let fill = TwinStillShapeLayer()
  private let tint = TwinStillShapeLayer()
  private let edge = TwinStillShapeLayer()
  private var background: NSColor
  private var observation: TwinObservation?
  /// What the paths were last made for.
  private var drawn: (size: CGSize, edge: GuideCardPlacement.Edge?, offset: CGFloat)?

  /// How far the shadow reaches past the glass's frame (`maskedOutside(reach: 4)`).
  private static let reach: CGFloat = 4

  init(palette: Palette) {
    self.palette = palette
    background = palette.background
    super.init(frame: .zero)
    wantsLayer = true
    for l in [outerShadow, shadowMask, glassMask, fill, tint, edge] as [CALayer] {
      l.actions = ["path": NSNull(), "shadowPath": NSNull(), "bounds": NSNull(), "position": NSNull(), "fillColor": NSNull(),
                   "strokeColor": NSNull(), "shadowColor": NSNull(), "shadowOpacity": NSNull()]
    }
    // The shadow: its shape's shadow alone (no contents), cut out where the shape is, so it never shows through the glass.
    outerShadow.shadowColor = NSColor.black.cgColor
    outerShadow.shadowRadius = 3
    shadowMask.fillRule = .evenOdd
    outerShadow.mask = shadowMask
    layer?.addSublayer(outerShadow)
    outerShadow.shadowOffset = TwinShadow.offset(down: 1.5, for: outerShadow)
    glassHost.wantsLayer = true
    glassHost.layer?.mask = glassMask
    if #available(macOS 26, *), LiquidGlass.isAvailable {
      let view = TwinGlassView()
      glassHost.addSubview(view)
      glass = view
    }
    glassHost.layer?.addSublayer(fill)
    fill.zPosition = 1
    addSubview(glassHost)
    tint.zPosition = 4
    layer?.addSublayer(tint)
    edge.fillColor = nil
    edge.lineWidth = 0.75
    edge.zPosition = 5
    layer?.addSublayer(edge)
    observation = TwinObservation(value: { [weak self] in self?.palette.background }, changed: { [weak self] _ in
      guard let self else { return }
      self.background = self.palette.background
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  /// `GuideCardShape.path(in:)` as a `CGPath` (y down): the card, `depth` inside `rect`, a continuous rounded rectangle,
  /// and the notch's triangle on `edge`, `offset` along it from the card's left or top, its base a point inside the edge
  /// and its tip rounded 2.5 pt, as one outline.
  static func path(in rect: CGRect, notch: (edge: GuideCardPlacement.Edge, offset: CGFloat)?,
                   radius: CGFloat = GuideCardShape().radius) -> CGPath {
    let r = rect.insetBy(dx: GuideCardShape.depth, dy: GuideCardShape.depth)
    let body = TwinShapes.continuous(r, radius: radius)
    guard let notch, r.width > 0, r.height > 0 else { return body }
    let (d, w, o) = (GuideCardShape.depth, GuideCardShape.halfBase, notch.offset)
    let (a, tip, b): (CGPoint, CGPoint, CGPoint)
    switch notch.edge {
    case .top: (a, tip, b) = (CGPoint(x: r.minX + o - w, y: r.minY + 1), CGPoint(x: r.minX + o, y: r.minY - d), CGPoint(x: r.minX + o + w, y: r.minY + 1))
    case .bottom: (a, tip, b) = (CGPoint(x: r.minX + o + w, y: r.maxY - 1), CGPoint(x: r.minX + o, y: r.maxY + d), CGPoint(x: r.minX + o - w, y: r.maxY - 1))
    case .leading: (a, tip, b) = (CGPoint(x: r.minX + 1, y: r.minY + o + w), CGPoint(x: r.minX - d, y: r.minY + o), CGPoint(x: r.minX + 1, y: r.minY + o - w))
    case .trailing: (a, tip, b) = (CGPoint(x: r.maxX - 1, y: r.minY + o - w), CGPoint(x: r.maxX + d, y: r.minY + o), CGPoint(x: r.maxX - 1, y: r.minY + o + w))
    }
    let triangle = CGMutablePath()
    triangle.move(to: a)
    triangle.addArc(tangent1End: tip, tangent2End: b, radius: 2.5)
    triangle.addLine(to: b)
    triangle.closeSubpath()
    return body.union(triangle)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    for l in [outerShadow, shadowMask, glassMask, fill, tint, edge] as [CALayer] { l.frame = bounds }
    glassHost.frame = bounds
    if drawn?.size != bounds.size || drawn?.edge != notch?.edge || drawn?.offset != notch?.offset {
      drawn = (bounds.size, notch?.edge, notch?.offset ?? 0)
      let path = Self.path(in: bounds, notch: notch)
      glassMask.path = path
      fill.path = path
      tint.path = path
      edge.path = path
      outerShadow.shadowPath = path
      let cut = CGMutablePath()
      cut.addRect(bounds.insetBy(dx: -Self.reach, dy: -Self.reach))
      cut.addPath(path)
      shadowMask.path = cut
    }
    let background = background.cgColor(in: appearance)
    if let glass {
      glass.frame = bounds
      if #available(macOS 26, *) { (glass as? TwinGlassView)?.cornerRadius = Metrics.tabRowCornerRadius }
      fill.fillColor = background.copy(alpha: background.alpha * Palette.glassFillOpacity(dark: dark))
    } else {
      fill.fillColor = background
    }
    // `AgentPointGlass.tint` (a selected page row's tint).
    tint.fillColor = colour.withAlphaComponent(0.25).cgColor(in: appearance)
    edge.strokeColor = colour.withAlphaComponent(dark ? 0.5 : 0.35).cgColor(in: appearance)
    outerShadow.shadowOpacity = dark ? 0.45 : 0.14
  }
}
