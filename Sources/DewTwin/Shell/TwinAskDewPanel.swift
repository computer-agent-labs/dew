import AppKit
import DewCore

/// What the person wrote in a window's Ask Dew (`AskDewPanel`), kept while the window is open: the panel closing and
/// opening again shows it as it was.
@MainActor
final class AskDewTranscript {
  var messages: [String] = []

  /// The window's (its `AppState`'s), made when first asked for.
  static func of(_ app: AppState) -> AskDewTranscript {
    if let kept = kept.object(forKey: app) { return kept }
    let made = AskDewTranscript()
    kept.setObject(made, forKey: app)
    return made
  }

  private static let kept = NSMapTable<AppState, AskDewTranscript>.weakToStrongObjects()
}

/// Ask Dew in a build without Dew Agent (`ShellExtras.askDewPanel` nil): the right panel's ‹ Back and title, the person's
/// messages and a field. Return puts what's written in the person's bubble; nothing is asked and no answer or error
/// comes. Built from AppKit's own controls: the chat's field box, header and bubbles come with the AppKit app's UI kit.
@MainActor
final class AskDewPanel: NSView {
  private let app: AppState
  private let transcript: AskDewTranscript
  private let back = NSButton(title: "‹ Back", target: nil, action: nil)
  private let title = NSTextField(labelWithString: "Ask Dew")
  private let scroll = NSScrollView()
  private let list = Column()
  private let field = NSTextField()
  private var bubbles: [Bubble] = []

  /// Over the first bubble; between them, a pause in the conversation.
  static let listTop: CGFloat = 10
  private static let sideInset: CGFloat = 15
  private static let spacing: CGFloat = 12

  init(app: AppState) {
    self.app = app
    transcript = AskDewTranscript.of(app)
    super.init(frame: .zero)
    wantsLayer = true
    back.isBordered = false
    back.target = self
    back.action = #selector(goBack)
    back.setAccessibilityIdentifier("askDew.back")
    title.font = .boldSystemFont(ofSize: 17)
    title.textColor = .labelColor
    title.lineBreakMode = .byTruncatingTail
    title.alignment = .center
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    scroll.documentView = list
    field.placeholderString = "Ask Dew anything"
    field.bezelStyle = .roundedBezel
    field.target = self
    field.action = #selector(submit)
    for view in [scroll, back, title, field] as [NSView] { addSubview(view) }
    for words in transcript.messages { bubbles.append(makeBubble(words)) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // Opened: the field takes the keyboard.
    if window != nil { DispatchQueue.main.async { [weak self] in self?.focusField() } }
  }

  private func focusField() {
    guard let window else { return }
    window.makeFirstResponder(field)
  }

  @objc private func goBack() {
    app.rightPanel.sideViewType = .home
  }

  /// Return: what's written goes into the person's bubble, and the field is empty again.
  @objc private func submit() {
    let words = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !words.isEmpty else { return }
    field.stringValue = ""
    add(words)
  }

  /// Words in the field as if typed, and with `send` sent (UI scenarios).
  func typeForSnapshot(_ words: String, send: Bool) {
    field.stringValue = words
    if send { submit() }
  }

  /// The person's message: kept for the window, shown as their bubble at the end of the list.
  private func add(_ words: String) {
    transcript.messages.append(words)
    bubbles.append(makeBubble(words))
    needsLayout = true
    layoutSubtreeIfNeeded()
    list.scroll(NSPoint(x: 0, y: max(0, list.frame.height - scroll.contentView.bounds.height)))
  }

  private func makeBubble(_ words: String) -> Bubble {
    let bubble = Bubble(text: words)
    bubble.setAccessibilityIdentifier("askDew.message.\(bubbles.count)")
    list.addSubview(bubble)
    return bubble
  }

  override func layout() {
    super.layout()
    let inner = bounds.insetBy(dx: 1, dy: 1)
    let bs = back.fittingSize
    back.frame = CGRect(x: inner.minX + 15, y: inner.minY + 15, width: bs.width, height: bs.height)
    let th = ceil(title.intrinsicContentSize.height)
    let tx = inner.minX + 15 + bs.width + 8
    title.frame = CGRect(x: tx, y: inner.minY + 15, width: max(0, inner.maxX - tx - 15 - bs.width - 8), height: th)
    let headHeight = 15 + max(th, bs.height) + 12
    // The field at the bottom, the list between it and the header.
    let fh = ceil(field.intrinsicContentSize.height)
    field.frame = CGRect(x: Self.sideInset, y: bounds.maxY - fh - Self.sideInset, width: max(0, bounds.width - 2 * Self.sideInset),
                         height: fh)
    let listTop = inner.minY + headHeight
    scroll.frame = CGRect(x: 0, y: listTop, width: bounds.width, height: max(0, field.frame.minY - Self.sideInset - listTop))
    let rowWidth = max(0, bounds.width - 2 * Self.sideInset)
    var y = Self.listTop
    for bubble in bubbles {
      let size = bubble.size(width: rowWidth)
      bubble.frame = CGRect(x: Self.sideInset + rowWidth - size.width, y: y, width: size.width, height: size.height)
      y += size.height + Self.spacing
    }
    list.frame = CGRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(y, scroll.contentSize.height))
  }

  /// The list's document view, top down.
  private final class Column: NSView { override var isFlipped: Bool { true } }

  /// The person's message: their words on a soft fill, on the right.
  private final class Bubble: NSView {
    private let label: NSTextField
    private static let padding = NSSize(width: 12, height: 8)

    init(text: String) {
      label = NSTextField(wrappingLabelWithString: text)
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 12
      layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
      label.isSelectable = true
      addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Hugs its words, at most `width` wide.
    func size(width: CGFloat) -> NSSize {
      let inner = max(0, width * 0.8 - 2 * Self.padding.width)
      label.preferredMaxLayoutWidth = inner
      let fit = label.sizeThatFits(NSSize(width: inner, height: .greatestFiniteMagnitude))
      return NSSize(width: min(width, ceil(fit.width) + 2 * Self.padding.width), height: ceil(fit.height) + 2 * Self.padding.height)
    }

    override func layout() {
      super.layout()
      label.frame = bounds.insetBy(dx: Self.padding.width, dy: Self.padding.height)
    }
  }
}
