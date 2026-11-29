import AppKit
import DewCore

/// A card's button as its card lays it out: `TwinPromptCard.ActionButton`, or `SplitButton` for one with more answers.
@MainActor
protocol TwinPromptCardButtonView: NSView {
  /// Its width at its ideal size (the row is picked only when every button's fits).
  var idealWidth: CGFloat { get }
  /// Its key caps (off where there's no room).
  var showsKeys: Bool { get set }
  /// Its width in a card's row of buttons (`TwinModalButtonRow`).
  var naturalWidth: CGFloat { get }
  /// Laid out in a card's row (its title 15 pt in), not full width.
  var inRow: Bool { get set }
}

extension TwinPromptCard.ActionButton: TwinPromptCardButtonView {}

extension TwinPromptCard {
  /// The button for `spec` (`ContentModalActionButton`): a split one when it has more answers. `splitPadding`: the split
  /// one's answer's inset (`ContentModalActionButton.splitPadding`; the chat's setup card's Open keeps 10 pt each side).
  static func makeButton(app: AppState, spec: Button, splitPadding: CGFloat = 15) -> any TwinPromptCardButtonView {
    spec.more.isEmpty ? ActionButton(app: app, spec: spec) : SplitButton(app: app, spec: spec, splitPadding: splitPadding)
  }

  /// `ContentModalActionButton`'s split button (2026-11-17): the answer and an arrow with the others in Dew's list,
  /// one rounded shape (r8) with no gap, two buttons. The answer takes the width (15 pt in, the title centred), the arrow
  /// 32 pt (chevron.down 11 pt bold), a thin white line between them (45 %, 8 pt short of each end); each part darkens
  /// alone under the pointer (7 %) and while pressed (14 %), the arrow too while its list is open; no press scale, which
  /// would pull the parts apart. The arrow opens its list (`TwinDewMenuList`) under it, or closes it when it's open; a
  /// click outside closes it too. Only the person opens a person-only list: another agent's click is refused, saying why.
  final class SplitButton: NSView, TwinPromptCardButtonView {
    private let app: AppState
    private let spec: Button
    private let answer: Part
    private let arrow: Part
    private let line = TwinStillLayer()
    private var list: TwinDewMenuList?
    /// When the list last closed, so the click on the arrow that closed it from outside doesn't open it again.
    private var closedAt: Date?
    var showsKeys = true
    /// The answer and the arrow lay out the same in a card's row.
    var inRow = false
    var naturalWidth: CGFloat { idealWidth }

    private var id: String { spec.testID ?? "promptModal.button.\(spec.title)" }

    var idealWidth: CGFloat { answer.idealWidth + 32 }
    /// Its ideal size: its parts' words 12 pt above and below, as `ActionButton`'s (`ContentModalSplitPartStyle`).
    override var fittingSize: NSSize { NSSize(width: ceil(idealWidth), height: ActionButton.height) }

    init(app: AppState, spec: Button, splitPadding: CGFloat = 15) {
      self.app = app
      self.spec = spec
      answer = Part(app: app, role: spec.role, title: spec.title, symbol: nil, horizontalPadding: splitPadding)
      arrow = Part(app: app, role: spec.role, title: nil, symbol: "chevron.down", horizontalPadding: 0)
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 8
      layer?.cornerCurve = .continuous
      layer?.masksToBounds = true
      addSubview(answer)
      addSubview(arrow)
      line.zPosition = 5
      layer?.addSublayer(line)
      let id = self.id
      answer.action = spec.action
      answer.setAccessibilityLabel(spec.title)
      answer.setAccessibilityIdentifier(id)
      if let help = spec.hint ?? spec.toolTip { answer.setAccessibilityHelp(help) }
      E2EViewFramesTwin.tag(answer, id)
      arrow.action = { [weak self] in self?.openMore() }
      arrow.setAccessibilityLabel(spec.moreLabel)
      arrow.setAccessibilityIdentifier("\(id).more")
      E2EViewFramesTwin.tag(arrow, "\(id).more")
      // Dew's list, not AppKit's menu: with Dew in the background, `dew ui click` here is refused, not listed.
      arrow.opensMenu()
      E2EViewFramesTwin.tag(self, "\(id).split")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// The answer part, for its tooltip.
    var answerView: NSView { answer }

    override func layout() {
      super.layout()
      let w = bounds.width
      answer.frame = CGRect(x: 0, y: 0, width: max(0, w - 32), height: bounds.height)
      arrow.frame = CGRect(x: w - 32, y: 0, width: 32, height: bounds.height)
      line.frame = CGRect(x: w - 32, y: 8, width: 1, height: max(0, bounds.height - 16))
      // White on the main button's fill; the label's colour, faint, on a quiet one, where white vanishes (main d232ae139).
      line.backgroundColor = spec.role == .mainAction ? NSColor.white.withAlphaComponent(0.45).cgColor
        : NSColor.labelColor.opacity(0.16).cgColor(in: effectiveAppearance)
    }

    /// The arrow: opens its list, or closes it when it's open.
    private func openMore() {
      if let list, list.isShown {
        list.close()
        return
      }
      // The press on the arrow closed the open list (a click outside it): it stays closed.
      if let closedAt, Date().timeIntervalSince(closedAt) < 0.3 { return }
      if let refusal = spec.morePersonOnly, AgentInput.refuse(refusal) { return }
      DewToolTipCenter.shared.dismissAll()
      let list = TwinDewMenuList(app: app, items: spec.more, id: "\(id).list", label: spec.moreLabel,
                                 hiddenFromAgents: spec.morePersonOnly != nil, wholeRows: spec.moreWholeRows)
      self.list = list
      arrow.held = true
      list.present(from: arrow) { [weak self, weak list] in
        guard let self, self.list === list else { return }
        self.closedAt = Date()
        self.arrow.held = false
        self.list = nil
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil { list?.close() }
    }

    /// One part (`ContentModalSplitPartStyle`): the role's fill and type as a plain rectangle, darker hovered and darker
    /// still pressed or held, in both appearances.
    private final class Part: NSView {
      private let role: ActionButtonRole
      private let symbol: String?
      private let horizontalPadding: CGFloat
      private let label = TwinLabel(labelWithString: "")
      private let glyph = TwinStillLayer()
      private var hovering = false
      private var pressed = false
      var held = false { didSet { if held != oldValue { needsLayout = true } } }
      private var shownHovering: Bool?
      private var tracking: NSTrackingArea?
      private var palette: TwinPaletteColors
      private var paletteObservation: TwinObservation?
      var action: (() -> Void)?

      init(app: AppState, role: ActionButtonRole, title: String?, symbol: String?, horizontalPadding: CGFloat) {
        self.role = role
        self.symbol = symbol
        self.horizontalPadding = horizontalPadding
        palette = TwinPaletteColors(app.palette)
        super.init(frame: .zero)
        wantsLayer = true
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        label.stringValue = title ?? ""
        label.isHidden = title == nil
        addSubview(label)
        layer?.addSublayer(glyph)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        TwinPointer.button(self)
        paletteObservation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
          self?.palette = colors
          self?.needsLayout = true
        }
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError() }

      override var isFlipped: Bool { true }

      var idealWidth: CGFloat { label.intrinsicContentSize.width - 4 + 2 * horizontalPadding }

      override func accessibilityPerformPress() -> Bool {
        action?()
        return true
      }

      override func layout() {
        super.layout()
        let appearance = effectiveAppearance
        let c = TwinActionColors.colors(for: role, background: palette.background, accent: palette.accent)
        // The quiet role draws as the agents' way out (`AgentDialogDecline`): its words in the label's colour on a light
        // fill, never looking switched off (main d232ae139).
        let quiet = role == .cancelAction
        let dark = ColorMath.isDark(appearance)
        let quietFill = NSColor.labelColor.opacity((dark ? 0.11 : 0.07) + (pressed || held ? 0.08 : hovering ? 0.04 : 0))
        let fill = quiet ? quietFill : pressed || held ? c.fill.darken(by: 14, invertInDarkMode: false)
          : hovering ? c.fill.darken(by: 7, invertInDarkMode: false) : c.fill
        // `.animation(.interactiveSpring(), value: hovered)`: only a change of the hover eases; the press and the rest at once.
        let hoverChanged = shownHovering.map { $0 != hovering } ?? false
        shownHovering = hovering
        TwinLayerMotion.replace(layer!, "backgroundColor", to: fill.cgColor(in: appearance),
                                animation: hoverChanged ? AnimationPolicy.app(.interactiveSpring()) : nil)
        let ink = quiet ? NSColor.labelColor : hovering ? c.hoveredInk : c.ink
        label.textColor = ink
        let s = label.intrinsicContentSize
        let room = bounds.width - 2 * horizontalPadding
        label.frame = CGRect(x: max(horizontalPadding, (bounds.width - s.width + 4) / 2) - 2, y: (bounds.height - s.height) / 2,
                             width: min(s.width, room + 4), height: s.height)
        if let symbol, let g = TwinSymbols.image(symbol, pointSize: 11, weight: .bold, color: ink, appearance: appearance,
                                                 scale: window?.backingScaleFactor ?? 2) {
          g.apply(to: glyph)
          glyph.frame = CGRect(x: (bounds.width - g.size.width) / 2, y: (bounds.height - g.size.height) / 2,
                               width: g.size.width, height: g.size.height)
        }
      }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
      }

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
      // The first click in a window that isn't key presses it, as on today's card (an NSHostingView's button).
      override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
      // Pointer action: none — a button
      override func mouseDown(with event: NSEvent) { pressed = true; needsLayout = true }
      // Pointer action: none — a button
      override func mouseUp(with event: NSEvent) {
        pressed = false
        needsLayout = true
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
      }
    }
  }
}
