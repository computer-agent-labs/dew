import AppKit
import DewCore

/// The offer to make Dew the default browser, at the bottom of a New Page (`DefaultBrowserNudge` says when): one line
/// on the search's own glass and as tall as its bar, with Dew's icon, what it gives, the button and a ✕. Once macOS says
/// yes it says so for a moment, then goes.
@MainActor
final class NewPageDefaultBar: NSView {
  static let doneWords = "Dew is your default"

  let card: EmbossedCard
  private let app: AppState
  private let icon = StillLayer()
  private let check = StillLayer()
  private let label = Label(labelWithString: "")
  private let button = SettingsMainButton()
  private let buttonLabel = Label(labelWithString: "Set as default")
  private let close = DewCloseButton(identifier: "newPageDefault.close")
  private var phase = DefaultBrowserNudge.Phase.hidden
  private var showsIcon = true
  private let toastMark = UUID()
  private var marksToasts = false

  static let gap: CGFloat = 26
  private static let iconSide: CGFloat = 26
  private static let checkSide: CGFloat = 16
  private static let inset: CGFloat = 12
  private static let endInset: CGFloat = 10
  private static let spacing: CGFloat = 10
  private static let buttonGap: CGFloat = 16

  init(app: AppState) {
    self.app = app
    card = EmbossedCard(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    card.overPage = true
    addSubview(card)
    for mark in [icon, check] {
      mark.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
      mark.zPosition = 1
      layer?.addSublayer(mark)
    }
    icon.contentsGravity = .resizeAspect
    icon.minificationFilter = .trilinear
    label.textColor = .textPrimary
    label.lineBreakMode = .byTruncatingTail
    addSubview(label)
    button.radius = 8
    button.content.addSubview(buttonLabel)
    button.setAccessibilityLabel(buttonLabel.stringValue)
    button.setAccessibilityIdentifier("newPageDefault.set")
    ViewAnchors.tag(button, "newPageDefault.set")
    button.action = { [weak app] in
      guard let nudge = app?.services.defaultBrowserNudge else { return }
      Task { await nudge.accept() }
    }
    addSubview(button)
    close.action = { [weak app] in app?.services.defaultBrowserNudge.decline() }
    addSubview(close)
    setAccessibilityIdentifier("newPageDefault")
    ViewAnchors.tag(self, "newPageDefault")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  /// Gone from the page, it takes no clicks while it fades.
  override func hitTest(_ point: NSPoint) -> NSView? { phase == .hidden ? nil : super.hitTest(point) }
  /// A click on its glass is neither a click out of the search nor one on it.
  // Pointer action: none — the bar's own glass
  override func mouseDown(with event: NSEvent) {}

  /// What it says (tests read it).
  var said: String { label.stringValue }

  static var height: CGFloat { max(46, DewType.height(46)) }

  /// Takes up `phase` (`hidden`: it's leaving, and keeps what it said), naming `browser`, the default one now.
  func show(_ phase: DefaultBrowserNudge.Phase, browser: String? = nil) {
    self.phase = phase
    guard phase != .hidden else { return }
    let done = phase == .done
    DewType.track(label, 13, weight: .medium)
    label.stringValue = done ? Self.doneWords : DefaultBrowserNudgeWords.line(browser: browser)
    button.tint(accent: app.palette.accent, background: app.palette.background, onAccent: HintInk.onAccentFill(app.palette))
    button.isEnabled = phase == .offered
    button.alphaValue = phase == .asking ? 0.5 : 1
    button.isHidden = done
    close.isHidden = done
    check.isHidden = !done
    needsLayout = true
  }

  /// Its width in `room`: whole, without its icon where that's too wide, or nil where neither fits.
  func width(in room: CGFloat) -> CGFloat? {
    let words = ceil(label.intrinsicContentSize.width)
    guard phase != .done else {
      let whole = 2 * Self.inset + Self.checkSide + Self.spacing + words
      return whole <= room ? whole : nil
    }
    let bare = Self.inset + words + Self.buttonGap + buttonSize.width + Self.spacing + DewCloseButton.side + Self.endInset
    let whole = bare + Self.iconSide + Self.spacing
    showsIcon = whole <= room
    return showsIcon ? whole : bare <= room ? bare : nil
  }

  private var buttonSize: CGSize {
    CGSize(width: ceil(buttonLabel.intrinsicContentSize.width) + 24, height: max(28, DewType.height(28)))
  }

  override func layout() {
    super.layout()
    let scale = window?.backingScaleFactor ?? 2
    card.frame = bounds
    var x = Self.inset
    icon.isHidden = phase == .done || !showsIcon
    if !icon.isHidden {
      icon.frame = CGRect(x: x, y: (bounds.height - Self.iconSide) / 2, width: Self.iconSide, height: Self.iconSide)
      icon.contentsScale = scale
      icon.contents = NSApp.applicationIconImage.layerContents(forContentsScale: scale)
      x += Self.iconSide + Self.spacing
    }
    if !check.isHidden {
      if let drawn = IconGlyph.draw(.symbol("checkmark"), .init(color: .successMark, fontSize: 13, weight: .semibold, size: Self.checkSide,
                                                               height: Self.checkSide),
                                    cache: nil, offline: false, appearance: effectiveAppearance, scale: scale) {
        drawn.apply(to: check)
        check.frame = drawn.frame.offsetBy(dx: x, dy: ((bounds.height - Self.checkSide) / 2).rounded())
      }
      x += Self.checkSide + Self.spacing
    }
    let words = label.intrinsicContentSize
    label.frame = Pixel.origin(label.frame(forAlignmentRect: CGRect(x: x, y: (bounds.height - words.height) / 2, width: ceil(words.width),
                                                                    height: words.height)), scale: scale)
    let side = DewCloseButton.side, size = buttonSize
    close.frame = CGRect(x: bounds.width - Self.endInset - side, y: (bounds.height - side) / 2, width: side, height: side)
    // The key's side falls under its face (design rule G14): the face sits that much higher, so the two are centered.
    button.frame = CGRect(x: close.frame.minX - Self.spacing - size.width, y: (bounds.height - size.height) / 2 - 0.5, width: size.width,
                          height: size.height)
    let name = buttonLabel.intrinsicContentSize
    buttonLabel.frame = CGRect(x: (size.width - name.width) / 2, y: (size.height - name.height) / 2, width: name.width, height: name.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  // MARK: Toasts

  /// The window's toasts come up over it, never on it (`ToastPlacement`), on the next turn: never inside a layout pass.
  func markForToasts(_ on: Bool) {
    guard on || marksToasts else { return }
    marksToasts = on
    // The mark goes even when the bar is gone by then.
    DispatchQueue.main.async { [weak self, app, toastMark] in
      MainActor.assumeIsolated {
        guard let self, self.writeToastMark() else {
          if app.toastAvoids[toastMark] != nil { app.toastAvoids[toastMark] = nil }
          return
        }
      }
    }
  }

  /// Whether it's there to keep clear of.
  private func writeToastMark() -> Bool {
    guard marksToasts, let content = window?.contentView, !isHiddenOrHasHiddenAncestor else { return false }
    let r = convert(bounds, to: nil)
    let avoid = ToastPlacement.Avoid(frame: CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height))
    if app.toastAvoids[toastMark] != avoid { app.toastAvoids[toastMark] = avoid }
    return true
  }
}
