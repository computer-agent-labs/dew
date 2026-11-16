import AppKit
import DewCore

// The guide's box and card in AppKit and Core Animation (GuidePlayer+SwiftUI.swift's `GuideMarkView`, `GuideArrow` and
// `GuideCardView`): the twin shares the player and its windows (GuidePlayer.swift) and gives them these views.

extension GuideMarkWindow {
  static func makeContent(_ model: GuideMarkModel) -> NSView { TwinGuideMarkView(model: model) }
}

extension GuideCardPanel {
  static func makeContent(_ model: GuideCardModel, palette: Palette) -> NSView { TwinGuideCardView(model: model, palette: palette) }
}

/// The box and arrow (`GuideMarkView`): the corner brackets (2.5 pt, round) in Dew Agent's colour on a fill of it (6 %, 18 %
/// once the step is done), r = min(8, half the box's height), with a glow of the colour at 35 % (4 pt) round both; and a
/// 3 pt round curve with an open head from the card's nearest edge to the box (`GuideArrow`'s maths), with a soft dark
/// shadow (15 %, 2 pt, 1 pt down), when the card isn't over the box. Laid out top-down from the window's top left.
@MainActor
final class TwinGuideMarkView: NSView {
  private let model: GuideMarkModel
  private struct Shown: Equatable {
    var box: CGRect = .zero
    var card: CGRect?
    var done = false
  }
  private var shown = Shown()
  private var observation: TwinObservation?
  /// What the paths (and their shadow paths) were last made for, so a layout that doesn't move the box keeps them.
  private var drawnBox: CGSize?
  private var drawnArrow: (card: CGRect, box: CGRect)?
  /// The fill and brackets together. SwiftUI's glow falls round both, from their alpha: each part carries its own
  /// shadow with a `shadowPath` (the fill's at the fill's opacity, so the glow through its 6 % stays as faint), not the
  /// group's, so Core Animation doesn't read the shapes' pixels back for it. The bracket's glow lies over the fill, but
  /// both are Dew Agent's colour, so it looks the same.
  private let mark = TwinStillLayer()
  private let fill = TwinStillShapeLayer()
  private let brackets = TwinStillShapeLayer()
  private let arrow = TwinStillShapeLayer()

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
    layer?.addSublayer(arrow)
    for l in [brackets, arrow] {
      l.fillColor = nil
      l.lineCap = .round
      l.lineJoin = .round
    }
    brackets.lineWidth = 2.5
    arrow.lineWidth = 3
    arrow.shadowColor = NSColor.black.cgColor
    arrow.shadowOpacity = 0.15
    arrow.shadowRadius = 2
    arrow.shadowOffset = CGSize(width: 0, height: -1)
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

  private func read() -> Shown { Shown(box: model.box, card: model.card, done: model.done) }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let colour = NSColor.dewAgent.cgColor(in: effectiveAppearance)
    let box = shown.box
    let radius = min(8, box.height / 2)
    let local = CGRect(origin: .zero, size: box.size)
    let glow = NSColor.dewAgent.withAlphaComponent(0.35).cgColor(in: effectiveAppearance)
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
    fill.fillColor = NSColor.dewAgent.withAlphaComponent(fillOpacity).cgColor(in: effectiveAppearance)
    fill.shadowColor = glow
    fill.shadowOpacity = Float(fillOpacity)
    brackets.shadowColor = glow
    brackets.strokeColor = colour
    if let card = shown.card, !card.intersects(box) {
      arrow.isHidden = false
      arrow.frame = bounds
      if drawnArrow?.card != card || drawnArrow?.box != box {
        drawnArrow = (card, box)
        let path = Self.arrowPath(from: card, to: box)
        arrow.path = path
        arrow.shadowPath = path.copy(strokingWithWidth: arrow.lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 10).normalized()
      }
      arrow.strokeColor = colour
    } else {
      arrow.isHidden = true
    }
  }

  /// `GuideArrow`: a soft curve from the card's nearest edge to the box's, with an open head on the box (y down).
  static func arrowPath(from: CGRect, to: CGRect) -> CGPath {
    let start = CGPoint(x: min(max(to.midX, from.minX + 12), from.maxX - 12),
                        y: to.midY < from.minY ? from.minY : (to.midY > from.maxY ? from.maxY : from.midY))
    let end = CGPoint(x: min(max(start.x, to.minX + 6), to.maxX - 6), y: start.y < to.minY ? to.minY - 3 : to.maxY + 3)
    let path = CGMutablePath()
    path.move(to: start)
    let control = CGPoint(x: (start.x + end.x) / 2 + (end.y - start.y) * 0.25, y: (start.y + end.y) / 2)
    path.addQuadCurve(to: end, control: control)
    // The head, along the curve's last direction.
    let angle = atan2(end.y - control.y, end.x - control.x)
    for side in [-1.0, 1.0] {
      let a = angle + .pi - side * 0.45
      path.move(to: end)
      path.addLine(to: CGPoint(x: end.x + cos(a) * 10, y: end.y + sin(a) * 10))
    }
    return path
  }
}

/// The card (`GuideCardView`): on the agent's glass in Dew Agent's colour (`TwinAgentGlass`), 300 pt wide with 12 pt inside
/// and 6 pt round it; a dot and "Help · <title>" (11 pt semibold, Dew Agent's colour, one line), 8 pt under it the step's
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
  }
  private var shown = Shown()
  private var observation: TwinObservation?

  private let glass: TwinAgentGlass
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
  private static let outside: CGFloat = 6
  private static let spacing: CGFloat = 8
  private static let rowSpacing: CGFloat = 6

  init(model: GuideCardModel, palette: Palette) {
    self.model = model
    glass = TwinAgentGlass(palette: palette)
    nextButton = FirstClickButton(title: "Next", target: nil, action: nil)
    endButton = FirstClickButton(title: "End", target: nil, action: nil)
    super.init(frame: .zero)
    wantsLayer = true
    glass.colour = .dewAgent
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
          missing: model.missing, finished: model.finished)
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
    let key = PlacesKey(shown: shown, appearance: effectiveAppearance.name, scale: window?.backingScaleFactor ?? 2)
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
    glass.frame = CGRect(x: Self.outside, y: Self.outside, width: Self.width, height: max(0, bounds.height - 2 * Self.outside))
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
