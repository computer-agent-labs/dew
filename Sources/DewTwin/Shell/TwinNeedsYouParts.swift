import AppKit
import DewCore

// The parts a card at a window's top right is made of (Content/Feedback/NeedsYouCornerLayer.swift's small views, in
// AppKit): a column of parts each laid out at the card's
// width, words, a carved well, the button row (design rule K3), the reply field, the chips row and the toast's text action. Each part
// says its height at a width (`TwinCornerPart`), so a card is measured before it's placed, as SwiftUI measures it.

/// A part of a corner card: its height at a width, laid out at its bounds' width.
@MainActor
protocol TwinCornerPart: NSView {
  func height(width: CGFloat) -> CGFloat
}

/// Parts one under another (`VStack(alignment: .leading, spacing:)`), `top` above the first; a hidden part takes no room.
@MainActor
final class TwinCornerStack: NSView, TwinCornerPart {
  private(set) var parts: [any TwinCornerPart]
  var spacing: CGFloat
  var top: CGFloat
  /// Gaps of their own above some parts (a padding on that part in SwiftUI: by its index, added to `spacing`).
  var extraAbove: [Int: CGFloat] = [:]

  init(_ parts: [any TwinCornerPart], spacing: CGFloat, top: CGFloat = 0) {
    self.parts = parts
    self.spacing = spacing
    self.top = top
    super.init(frame: .zero)
    for part in parts { addSubview(part) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var shown: [(index: Int, part: any TwinCornerPart)] {
    parts.enumerated().filter { !$0.element.isHidden }.map { ($0.offset, $0.element) }
  }

  func height(width: CGFloat) -> CGFloat {
    let shown = self.shown
    guard !shown.isEmpty else { return 0 }
    var h = top
    for (k, item) in shown.enumerated() {
      if k > 0 { h += spacing }
      h += extraAbove[item.index] ?? 0
      h += item.part.height(width: width)
    }
    return h
  }

  override func layout() {
    super.layout()
    var y = top
    for (k, item) in shown.enumerated() {
      if k > 0 { y += spacing }
      y += extraAbove[item.index] ?? 0
      let h = item.part.height(width: bounds.width)
      item.part.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
      y += h
    }
  }
}

/// Words at the card's width (`Text` with `.fixedSize(horizontal: false, vertical: true)`): wrapped, or cut after
/// `lines` lines; selectable where today's are (`.textSelection(.enabled)`).
@MainActor
final class TwinCornerText: NSView, TwinCornerPart {
  let label = TwinWrapLabel(wrappingLabelWithString: "")
  /// At most this wide (`.frame(maxWidth:)`), from the leading edge.
  var maxWidth: CGFloat = .greatestFiniteMagnitude

  init(_ text: NSAttributedString, lines: Int = 0, selectable: Bool = false, middle: Bool = false) {
    super.init(frame: .zero)
    label.attributedStringValue = text
    label.maximumNumberOfLines = lines
    if lines > 0 {
      label.lineBreakMode = middle ? .byTruncatingMiddle : .byTruncatingTail
      label.cell?.truncatesLastVisibleLine = true
    }
    label.selectsText = selectable
    label.drawsBackground = false
    addSubview(label)
  }

  convenience init(_ text: String, font: NSFont, color: NSColor, lines: Int = 0, lineSpacing: CGFloat = 0, selectable: Bool = false,
                   middle: Bool = false) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = lineSpacing
    paragraph.lineBreakMode = lines == 1 ? (middle ? .byTruncatingMiddle : .byTruncatingTail) : .byWordWrapping
    self.init(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]),
              lines: lines, selectable: selectable, middle: middle)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat {
    let w = min(width, maxWidth)
    return ceil(label.sizeThatFits(NSSize(width: w + 4, height: .greatestFiniteMagnitude)).height)
  }

  override func layout() {
    super.layout()
    let w = min(bounds.width, maxWidth)
    label.frame = CGRect(x: -2, y: 0, width: w + 4, height: bounds.height)
  }
}

/// A fixed-height part (a gap, a row of its own drawn by its owner).
@MainActor
final class TwinCornerBox: NSView, TwinCornerPart {
  let content: NSView
  let fixedHeight: (CGFloat) -> CGFloat

  init(_ content: NSView, height: @escaping (CGFloat) -> CGFloat) {
    self.content = content
    fixedHeight = height
    super.init(frame: .zero)
    addSubview(content)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  func height(width: CGFloat) -> CGFloat { fixedHeight(width) }

  override func layout() {
    super.layout()
    content.frame = bounds
  }
}

/// A card's carved well (design rule G5, `AgentInsetCardWell`) holding words to read whole before deciding (an exact call, an
/// outgoing message, a restore's files): 12 pt (monospaced for code), selectable, 9 pt in, scrolling inside past 160 pt.
@MainActor
final class TwinCornerWell: NSView, TwinCornerPart {
  static let maxHeight: CGFloat = 160
  private let well: TwinAgentInsetCardWell
  private let scroll = NSScrollView()
  private let document = Flipped()
  private let text: TwinWrapLabel

  init(app: AppState, text words: String, code: Bool = false, id: String) {
    well = TwinAgentInsetCardWell(app: app)
    text = TwinWrapLabel(wrappingLabelWithString: words)
    super.init(frame: .zero)
    addSubview(well)
    text.font = code ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12)
    text.textColor = .labelColor
    text.selectsText = true
    text.drawsBackground = false
    text.setAccessibilityElement(false)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.verticalScrollElasticity = .none
    scroll.horizontalScrollElasticity = .none
    scroll.documentView = document
    document.addSubview(text)
    addSubview(scroll)
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel(words)
    setAccessibilityIdentifier(id)
    E2EViewFramesTwin.tag(self, id)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func wordsHeight(inner: CGFloat) -> CGFloat {
    ceil(text.sizeThatFits(NSSize(width: max(0, inner) + 4, height: .greatestFiniteMagnitude)).height)
  }

  /// The words' width at the well's `width`: 9 in each side, less a legacy scroll bar's width when the words scroll
  /// (laid out at the well's width they ran under the bar, their right edge clipped).
  private func inner(_ width: CGFloat) -> CGFloat {
    let full = max(0, width - 18)
    guard NSScroller.preferredScrollerStyle == .legacy, wordsHeight(inner: full) + 18 > Self.maxHeight else { return full }
    return max(0, full - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
  }

  func height(width: CGFloat) -> CGFloat { min(Self.maxHeight, wordsHeight(inner: inner(width)) + 18) }

  override func layout() {
    super.layout()
    well.frame = bounds
    scroll.frame = bounds
    let inner = inner(bounds.width)
    let wh = wordsHeight(inner: inner)
    document.frame = CGRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(bounds.height, wh + 18))
    text.frame = CGRect(x: 9 - 2, y: 9, width: inner + 4, height: wh)
  }

  final class Flipped: NSView {
    override var isFlipped: Bool { true }
  }
}

/// Buttons that sit together (design rule K3, `NeedsYouButtonRow`): side by side, one width, at least 128 each, 8 apart, trailing,
/// the way out first and the one main action last and filled, a dialog button's height (40); no keys (nothing
/// approves by default). More than fit in one row: none (a needs-you card's Go to it is its way to them), or, for a page
/// card (`sharesRow`), the row shared equally, their words cut short, never stacked.
@MainActor
final class TwinCornerButtonRow: NSView, TwinCornerPart {
  static let minWidth: CGFloat = 128
  static let spacing: CGFloat = 8
  static let rowHeight: CGFloat = TwinPromptCard.ActionButton.height

  private let sharesRow: Bool
  private(set) var views: [NSView] = []
  private var tips: [TwinToolTip] = []

  init(app: AppState, buttons: [TwinPromptCard.Button], sharesRow: Bool = false) {
    self.sharesRow = sharesRow
    super.init(frame: .zero)
    // macOS's order in a row: the way out first, the main one last, the others between in their own order.
    func rank(_ button: TwinPromptCard.Button) -> Int { button.role == .mainAction ? 2 : button.role == .cancelAction ? 0 : 1 }
    let ordered = buttons.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    for spec in ordered {
      var spec = spec
      spec.shortcutEnabled = false
      let view: NSView
      if spec.role == .mainAction {
        let button = TwinPromptCard.makeButton(app: app, spec: spec)
        button.showsKeys = false
        view = button
      } else {
        view = TwinAgentDialogDecline(app: app, spec: spec)
      }
      addSubview(view)
      views.append(view)
      if let text = spec.toolTip {
        let host = (view as? TwinPromptCard.SplitButton)?.answerView ?? view
        if spec.more.isEmpty { host.setAccessibilityHelp(spec.hint ?? text) }
        tips.append(TwinToolTip(on: host, app: app, text: { text }, side: .above))
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Every button's width side by side: the widest one's words, at least 128.
  private var eachWidth: CGFloat {
    let widest = views.map { ($0 as? (any TwinPromptCardButtonView))?.idealWidth ?? $0.fittingSize.width }.max() ?? 0
    return max(Self.minWidth, ceil(widest))
  }

  private func fits(_ width: CGFloat) -> Bool {
    let n = CGFloat(views.count)
    return n * eachWidth + max(0, n - 1) * Self.spacing <= width + 0.5
  }

  func height(width: CGFloat) -> CGFloat {
    guard !views.isEmpty else { return 0 }
    return fits(width) || sharesRow ? Self.rowHeight : 0
  }

  override func layout() {
    super.layout()
    let n = CGFloat(views.count)
    guard n > 0 else { return }
    let fits = fits(bounds.width)
    let w = fits ? eachWidth : max(0, (bounds.width - (n - 1) * Self.spacing) / n)
    var x = fits ? bounds.width - n * w - (n - 1) * Self.spacing : 0
    for view in views {
      view.isHidden = !fits && !sharesRow
      view.frame = CGRect(x: x, y: 0, width: w, height: Self.rowHeight)
      x += w + Self.spacing
    }
  }
}

/// A checkbox (`Toggle(...).toggleStyle(.checkbox)` at 12 pt): another agent's click is refused, saying `personOnly`.
@MainActor
final class TwinCornerCheck: NSView, TwinCornerPart {
  let button: NSButton
  private let personOnly: String

  var isOn: Bool { button.state == .on }

  init(title: String, size: CGFloat = 12, id: String, personOnly: String) {
    button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
    self.personOnly = personOnly
    super.init(frame: .zero)
    button.font = .systemFont(ofSize: size)
    button.target = self
    button.action = #selector(clicked)
    button.setAccessibilityIdentifier(id)
    E2EViewFramesTwin.tag(button, id)
    addSubview(button)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  @objc private func clicked() {
    if AgentInput.refuse(personOnly) { button.state = button.state == .on ? .off : .on }
  }

  func height(width: CGFloat) -> CGFloat { ceil(button.intrinsicContentSize.height) }

  override func layout() {
    super.layout()
    let s = button.intrinsicContentSize
    button.frame = CGRect(x: 0, y: 0, width: min(s.width, bounds.width), height: bounds.height)
  }
}

/// The toast's text action (`ToastActionPill`): "Go to it" in 12 pt semibold rounded and its arrow, 4 apart, in the
/// card's deeper accent (design rule C10), leading. Only the person's press goes.
@MainActor
final class TwinCornerTextAction: NSView, TwinCornerPart {
  private let pill = TwinToasts.PillButton()
  private let title: String

  init(title: String, id: String, perform: @escaping () -> Void) {
    self.title = title
    super.init(frame: .zero)
    pill.action = perform
    pill.setAccessibilityIdentifier(id)
    E2EViewFramesTwin.tag(pill, id)
    TwinPointer.button(pill)
    addSubview(pill)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func restyle(ink: NSColor) {
    pill.style(symbol: "arrow.right", title: title, color: ink, appearance: effectiveAppearance)
    pill.showKeys([], colors: TwinPaletteColors(), appearance: effectiveAppearance)
    needsLayout = true
  }

  func height(width: CGFloat) -> CGFloat { ceil(pill.fittingSize.height) }

  override func layout() {
    super.layout()
    let s = pill.fittingSize
    pill.frame = CGRect(x: 0, y: 0, width: ceil(s.width), height: bounds.height)
  }
}

/// A card's reply field (`NeedsYouReplyField`): the chat's own field (`DewAgentFieldTextView`), plain, the
/// caret only, in a carved well 9 pt in, with "Reply (optional)" (no ellipsis) while empty; one line, growing to three
/// while what's typed needs them, then scrolling. It never takes the keyboard by itself; in a mini-window a click makes it
/// key only by `PanelKeyboard`'s rule. Return sends (never while an input method composes); Esc leaves it and answers
/// nothing; the page gets the keyboard back after either, when it gives the keyboard up, and when the card goes while it
/// has it. The words are kept by the card's entry (`NeedsYou.drafts`); another agent's typing into it is refused.
@MainActor
final class TwinCornerReplyField: NSView, TwinCornerPart {
  private let app: AppState
  private let entryID: String
  private let host: NeedsYou.Host
  private let send: () -> Void
  private let well: TwinAgentInsetCardWell
  private let scroll = NSScrollView()
  let field = ReplyTextView()
  private let placeholder = TwinLabel(labelWithString: "")
  private var lastHeight: CGFloat = 0

  private var needsYou: NeedsYou { app.services.needsYou }

  init(app: AppState, entry: NeedsYou.Entry, host: NeedsYou.Host, placeholder words: String = "Reply (optional)", send: @escaping () -> Void) {
    self.app = app
    entryID = entry.id
    self.host = host
    self.send = send
    well = TwinAgentInsetCardWell(app: app)
    super.init(frame: .zero)
    addSubview(well)
    field.configure()
    let id = NeedsYou.replyFieldID + entry.id
    field.setAccessibilityIdentifier(id)
    field.focusRingType = .none
    field.string = needsYou.drafts[entry.id] ?? ""
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.verticalScrollElasticity = .none
    scroll.horizontalScrollElasticity = .none
    scroll.documentView = field
    addSubview(scroll)
    placeholder.stringValue = words
    placeholder.font = DewAgentFieldTextView.font
    placeholder.textColor = .secondaryLabelColor
    placeholder.maximumNumberOfLines = 1
    placeholder.setAccessibilityElement(false)
    addSubview(placeholder)
    E2EViewFramesTwin.tag(self, id)
    field.onSubmit = { [weak self] in self?.send() }
    field.onEscape = { [weak self] in
      guard let self else { return false }
      self.needsYou.keysBack(from: self.host, now: true)
      return true
    }
    field.onFocus = { [weak self] focused in
      guard let self, !focused else { return }
      self.needsYou.keysBack(from: self.host)
    }
    field.onEdit = { [weak self] byAgent in self?.edited(byAgent: byAgent) }
    field.panelKeyboardRule = true
    // A click outside the well (a page, a view that takes no keyboard) gives the keyboard up, as Esc does, so Return
    // never stays wired to Send.
    field.clickRegion = self
    updatePlaceholder()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func edited(byAgent: Bool) {
    let words = field.string
    // Another agent's typing into it is refused: the person's words stay.
    if AgentInput.refuse(AgentPresence.onlyYouAnswer) {
      field.string = needsYou.drafts[entryID] ?? ""
      return
    }
    if needsYou.drafts[entryID] != words { needsYou.problems[entryID] = nil }
    needsYou.drafts[entryID] = words
    updatePlaceholder()
    // A line more or less: the card lays itself out again.
    if fieldHeight(bounds.width) != lastHeight { cornerCardResized() }
  }

  private func updatePlaceholder() { placeholder.isHidden = !field.string.isEmpty }

  /// One line, up to three while what's typed needs them.
  private func fieldHeight(_ width: CGFloat) -> CGFloat {
    let line = DewAgentFieldTextView.lineHeight
    let most = 3 * line + 2 * DewAgentFieldTextView.lineSpacing
    guard let layout = field.layoutManager, let container = field.textContainer else { return line }
    container.containerSize = NSSize(width: max(1, width - 18), height: .greatestFiniteMagnitude)
    layout.ensureLayout(for: container)
    let used = ceil(layout.usedRect(for: container).height)
    return min(max(used, line), most)
  }

  func height(width: CGFloat) -> CGFloat { fieldHeight(width) + 18 }

  override func layout() {
    super.layout()
    well.frame = bounds
    let fh = fieldHeight(bounds.width)
    lastHeight = fh
    scroll.frame = CGRect(x: 9, y: 9, width: max(0, bounds.width - 18), height: fh)
    field.frame = CGRect(x: 0, y: 0, width: scroll.frame.width, height: max(fh, field.frame.height))
    field.minSize = NSSize(width: scroll.frame.width, height: fh)
    let ps = placeholder.intrinsicContentSize
    placeholder.frame = CGRect(x: 9 - 2, y: 9, width: min(ps.width, bounds.width - 18 + 4), height: ps.height)
  }

  /// Leaving its window with the keyboard (its card settled or moved): the page takes it back (design rule M12).
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil, let window, window.firstResponder === field {
      let host = self.host
      let needsYou = self.needsYou
      DispatchQueue.main.async { needsYou.keysBack(from: host) }
    }
    super.viewWillMove(toWindow: newWindow)
  }

  /// The chat's field, with `DewAgentChatTextView.panelKeyboardRule`: in a non-activating panel (a mini-window) a click
  /// makes the panel key only by `PanelKeyboard`'s rule (design rule M9), so it never takes the Mac's keyboard over another app.
  final class ReplyTextView: DewAgentFieldTextView {
    var panelKeyboardRule = false

    override var needsPanelToBecomeKey: Bool {
      guard panelKeyboardRule, let window, window.styleMask.contains(.nonactivatingPanel) else { return super.needsPanelToBecomeKey }
      return PanelKeyboard.decide(opener: window, personAsked: false) == .take
    }
  }
}
