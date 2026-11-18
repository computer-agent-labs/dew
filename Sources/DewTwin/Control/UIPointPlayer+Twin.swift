import AppKit
import DewCore

// The point's card in AppKit and Core Animation (UIPointPlayer+SwiftUI.swift's `UIPointCardView`): the twin shares the
// player, its box (`GuideMarkWindow`, drawn by `TwinGuideMarkView` in the agent's colour) and its panel
// (UIPointPlayer.swift), and gives the panel this view.

extension UIPointCardPanel {
  static func makeContent(_ model: UIPointCardModel, palette: Palette) -> NSView { TwinUIPointCardView(model: model, palette: palette) }
}

/// The card (`UIPointCardView`): the guide card's notched glass (`TwinGuideCardGlass`) in the agent's colour, its notch
/// towards the box, with `GuideCardPanel.inset` round it (room for the notch and the shadow).
///
/// - A label: one line, a 7 pt dot and "<agent> · <label>" (or the agent's name alone) at 12 pt semibold in the agent's
///   colour, 6 pt between them, 10 pt inside left and right and 6 pt above and below, as wide as its words.
/// - A note: 280 pt wide, 12 pt inside left and right and 10 pt above and below; the dot and the agent's name at 11 pt
///   semibold, then 4 pt under it the note (13 pt, wrapping).
///
/// It takes no clicks and VoiceOver doesn't read it (`.accessibilityHidden(true)`): the player announces the point.
@MainActor
final class TwinUIPointCardView: NSView {
  private let model: UIPointCardModel
  private struct Shown: Equatable {
    var agent = ""
    var text: String?
    var note = false
    var colour: NSColor = GuideMarkModel.dewAgent
    /// `UIPointCardModel.notch`, apart (a tuple isn't Equatable): the edge, nil without one, and how far along it.
    var notchEdge: GuideCardPlacement.Edge?
    var notchOffset: CGFloat = 0
  }
  private var shown = Shown()
  private var observation: TwinObservation?

  private let glass: TwinGuideCardGlass
  private let dot = TwinStillLayer()
  private let header = TwinLabel(labelWithString: "")
  private let body = TwinWrapLabel(wrappingLabelWithString: "")

  private static let outside: CGFloat = GuideCardPanel.inset
  private static let noteWidth: CGFloat = 280
  private static let dotSize: CGFloat = 7
  private static let dotGap: CGFloat = 6
  private static let spacing: CGFloat = 4

  init(model: UIPointCardModel, palette: Palette) {
    self.model = model
    glass = TwinGuideCardGlass(palette: palette)
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(glass)
    dot.cornerRadius = Self.dotSize / 2
    dot.zPosition = 6
    layer?.addSublayer(dot)
    header.lineBreakMode = .byTruncatingTail
    header.maximumNumberOfLines = 1
    body.textColor = .labelColor
    for view in [header, body] as [NSView] { addSubview(view) }
    for label in [header, body] as [NSTextField] { label.setAccessibilityElement(false) }
    setAccessibilityElement(false)
    E2EViewFramesTwin.tag(self, "uiPoint.card")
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
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  // `.accessibilityHidden(true)`: nothing of it is read out.
  override func accessibilityChildren() -> [Any]? { [] }

  private func read() -> Shown {
    Shown(agent: model.agent, text: model.text, note: model.note, colour: model.colour, notchEdge: model.notch?.edge,
          notchOffset: model.notch?.offset ?? 0)
  }

  /// The words and their colour, from `shown`.
  private func apply() {
    let tag = shown.note || shown.text == nil ? shown.agent : "\(shown.agent) · \(shown.text ?? "")"
    header.setIfChanged(NSAttributedString(string: tag, attributes: [
      .font: NSFont.systemFont(ofSize: shown.note ? 11 : 12, weight: .semibold), .foregroundColor: shown.colour]))
    let showsBody = shown.note && shown.text != nil
    body.isHidden = !showsBody
    if showsBody {
      body.setIfChanged(NSAttributedString(string: shown.text ?? "", attributes: [
        .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
    }
    glass.colour = shown.colour
    glass.notch = shown.notchEdge.map { ($0, shown.notchOffset) }
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  /// Each part's place, top-down from the card's top left (outside margin included).
  private struct Places {
    var cardWidth: CGFloat = 0
    var headerHeight: CGFloat = 0
    var body: CGFloat = 0, bodyHeight: CGFloat = 0
    var height: CGFloat = 0
  }

  /// What the places depend on: the words shown (not the notch, which moves only the glass's outline) and the
  /// appearance they're measured in. The player asks for the card's size each time its box moves; it's measured again
  /// only when one of these changes.
  private struct PlacesKey: Equatable {
    var agent: String
    var text: String?
    var note: Bool
    var appearance: NSAppearance.Name
  }
  private var measured: (key: PlacesKey, places: Places)?

  private var hPad: CGFloat { shown.note ? 12 : 10 }
  private var vPad: CGFloat { shown.note ? 10 : 6 }

  private func places() -> Places {
    let key = PlacesKey(agent: shown.agent, text: shown.text, note: shown.note, appearance: effectiveAppearance.name)
    if let measured, measured.key == key { return measured.places }
    let p = measure()
    measured = (key, p)
    return p
  }

  private func measure() -> Places {
    var p = Places()
    // A label's natural width is its text and 2 pt either side (`TwinLabel`).
    let headerSize = header.intrinsicContentSize
    p.headerHeight = max(Self.dotSize, ceil(headerSize.height))
    // A note's card is 280 pt wide; a label's is as wide as its words (`.fixedSize(horizontal: true)`).
    p.cardWidth = shown.note ? Self.noteWidth : 2 * hPad + Self.dotSize + Self.dotGap + max(0, ceil(headerSize.width) - 4)
    var y = vPad + p.headerHeight
    if !body.isHidden {
      y += Self.spacing
      p.body = y
      let width = p.cardWidth - 2 * hPad
      p.bodyHeight = ceil(body.sizeThatFits(NSSize(width: width + 4, height: .greatestFiniteMagnitude)).height)
      y += p.bodyHeight
    }
    p.height = y + vPad
    return p
  }

  /// What the player sizes its panel to (`UIPointCardPanel.fittingSize`): the card as the model is now (read here, not
  /// in `layout()`), as the hosting view measures today's.
  override var fittingSize: NSSize {
    let now = read()
    if now != shown {
      shown = now
      apply()
      observation?.resync()
    }
    let p = places()
    return NSSize(width: p.cardWidth + 2 * Self.outside, height: p.height + 2 * Self.outside)
  }

  override func layout() {
    super.layout()
    let p = places()
    let o = Self.outside
    // The glass's outline with `GuideCardShape.depth` of room round the card for its notch (`.padding(-depth)`).
    let depth = GuideCardShape.depth
    glass.frame = CGRect(x: o - depth, y: o - depth, width: p.cardWidth + 2 * depth, height: p.height + 2 * depth)
    let x = o + hPad
    let top = o + vPad
    // The dot and the name, centred on each other.
    dot.frame = CGRect(x: x, y: top + (p.headerHeight - Self.dotSize) / 2, width: Self.dotSize, height: Self.dotSize)
    dot.backgroundColor = shown.colour.cgColor(in: effectiveAppearance)
    let headerSize = header.intrinsicContentSize
    let textX = x + Self.dotSize + Self.dotGap
    header.frame = CGRect(x: textX - 2, y: top + (p.headerHeight - headerSize.height) / 2,
                          width: min(headerSize.width, o + p.cardWidth - hPad - textX + 4), height: headerSize.height)
    if !body.isHidden {
      body.frame = CGRect(x: x - 2, y: o + p.body, width: p.cardWidth - 2 * hPad + 4, height: p.bodyHeight)
    }
  }
}
