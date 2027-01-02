import AppKit
import DewCore

/// A button with words in a page's or chat's header row, quiet with a hover plate: a way back ("‹ Pages"), or a name that
/// opens a list ("Paris trip ⌄"), cut with … in the width it's given. 28 pt tall as the row's own buttons. A list can
/// lead with a profile's badge (`profile`).
@MainActor
final class HeaderWordButton: StandardButton {
  static let height: CGFloat = 28
  private let label = Label(labelWithString: "")
  private let chevron = StillLayer()
  private let kind: Kind
  private static let pads: CGFloat = 7
  /// The theme's levels, for its hover (the caller's, as it lays the button out).
  var levels: ThemeLevels = .fixed { didSet { if levels != oldValue { needsLayout = true } } }
  var title: String {
    get { label.stringValue }
    set {
      guard label.stringValue != newValue else { return }
      label.stringValue = newValue
      setAccessibilityLabel(newValue)
      invalidateIntrinsicContentSize()
      needsLayout = true
    }
  }
  /// A list with nothing in it: only the name, no ⌄ and no click.
  var opensList = true {
    didSet {
      guard opensList != oldValue else { return }
      isEnabled = opensList
      chevron.isHidden = !opensList
      invalidateIntrinsicContentSize()
      needsLayout = true
    }
  }
  /// What chats in its list, out of sight, are doing: ✋ or the working dot after the ⌄, as on their rows.
  var mark: TopBarButton.AgentsMark? {
    didSet {
      guard mark != oldValue else { return }
      setAccessibilityValue(mark == .needsYou ? "Another chat needs you" : mark == .working ? "Another chat is working" : nil)
      invalidateIntrinsicContentSize()
      needsLayout = true
    }
  }
  /// The theme's accents, for the mark (the caller's, with `levels`).
  var accents = (dot: NSColor.clear, icon: NSColor.clear) { didSet { if accents != oldValue { needsLayout = true } } }
  private let markLayer = StillLayer()
  /// A profile's badge before the words (the Extensions panel's "Personal profile ⌄"), 5 pt from them; none by default.
  var profile: BrowserProfile? {
    didSet {
      guard profile != oldValue else { return }
      badge?.isHidden = profile == nil
      if profile != nil, badge == nil {
        let made = ProfileBadge()
        made.add(to: content, layer: content.layer)
        badge = made
      }
      invalidateIntrinsicContentSize()
      needsLayout = true
    }
  }
  private var badge: ProfileBadge?
  /// Its list is up: the hover plate stays.
  var listShown = false { didSet { if listShown != oldValue { needsLayout = true } } }

  enum Kind { case back, list }

  init(_ title: String, _ kind: Kind, identifier: String) {
    self.kind = kind
    super.init(frame: .zero)
    radius = Metrics.topBarButtonCornerRadius
    DewType.track(label, 13, weight: kind == .list ? .semibold : .medium)
    label.stringValue = title
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    content.addSubview(label)
    for sub in [chevron, markLayer] {
      sub.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
      content.layer?.addSublayer(sub)
    }
    // In the title bar's strip two quick presses are its own, not the window's zoom.
    addGestureRecognizer(TitlebarClickClaim(target: nil, action: nil))
    setAccessibilityLabel(title)
    setAccessibilityIdentifier(identifier)
    ViewAnchors.tag(self, identifier)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private var chevronRoom: CGFloat { chevron.isHidden ? 0 : kind == .back ? 13 : 15 }
  /// The badge's width and the gap after it.
  private var badgeRoom: CGFloat { profile == nil ? 0 : ProfileBadge.side + 5 }
  /// The mark's own width and the gap before it.
  private var markRoom: CGFloat {
    switch mark {
    case .working: 7 + 6
    case .needsYou: ceil(DewType.icon(12)) + 6
    case nil: 0
    }
  }
  override var intrinsicContentSize: NSSize {
    NSSize(width: ceil(label.intrinsicContentSize.width - 4 + 2 * Self.pads + badgeRoom + chevronRoom + markRoom), height: Self.height)
  }

  override func layout() {
    super.layout()
    let words = NSColor.textPrimary
    label.textColor = words
    let ls = label.intrinsicContentSize
    label.frame = CGRect(x: Self.pads + badgeRoom + (kind == .back ? chevronRoom : 0) - 2, y: (bounds.height - ls.height) / 2,
                         width: min(ls.width, max(0, bounds.width - 2 * Self.pads - badgeRoom - chevronRoom - markRoom + 4)), height: ls.height)
    let scale = window?.backingScaleFactor ?? 2
    if let profile, let badge {
      // Its left edge on the words' column (the padding's end), centered on the row as the words and ⌄ are.
      badge.show(profile, appearance: effectiveAppearance)
      badge.place(x: Self.pads, midY: bounds.midY)
    }
    if !chevron.isHidden {
      if let image = SymbolImages.image(kind == .back ? "chevron.left" : "chevron.down", pointSize: DewType.icon(kind == .back ? 11 : 9), weight: .semibold,
                                        color: kind == .back ? words : .textSecondary, appearance: effectiveAppearance, scale: scale) {
        image.apply(to: chevron)
        chevron.frame = Pixel.centered(image.size, on: CGPoint(x: kind == .back ? Self.pads + 4 : bounds.width - Self.pads - markRoom - 5, y: bounds.midY), scale: scale)
      }
    }
    markLayer.isHidden = mark == nil
    switch mark {
    case .working:
      markLayer.contents = nil
      markLayer.backgroundColor = accents.dot.cgColor(in: effectiveAppearance)
      markLayer.cornerRadius = 3.5
      markLayer.frame = Pixel.centered(CGSize(width: 7, height: 7), on: CGPoint(x: bounds.width - Self.pads - 3.5, y: bounds.midY), scale: scale)
    case .needsYou:
      markLayer.backgroundColor = nil
      markLayer.cornerRadius = 0
      if let image = SymbolImages.image("hand.raised.fill", pointSize: DewType.icon(12), weight: .semibold, color: accents.icon,
                                        appearance: effectiveAppearance, scale: scale) {
        image.apply(to: markLayer)
        markLayer.frame = Pixel.centered(image.size, on: CGPoint(x: bounds.width - Self.pads - image.size.width / 2, y: bounds.midY), scale: scale)
      }
    case nil: break
    }
    color = listShown ? levels.background3Glass : .clear
    hoveredColor = levels.background3Glass
    pressedColor = levels.background4Glass
  }
}

extension TabActionButton {
  /// An icon action in a header row (a chat's Open in Main and New chat): the header icons' 15 pt medium, 26 pt square.
  static let headerSide: CGFloat = 26
  /// Out of the side, into Main: a chat's and an agent page's.
  static let openInMainSymbol = "arrow.up.left.and.arrow.down.right"

  static func inHeader(symbol: String, label: String, identifier: String) -> TabActionButton {
    let button = TabActionButton(symbol: symbol)
    button.pointSize = 15
    button.weight = .medium
    button.setAccessibilityLabel(label)
    button.setAccessibilityIdentifier(identifier)
    ViewAnchors.tag(button, identifier)
    // In the title bar's strip two quick presses are its own, not the window's zoom.
    button.addGestureRecognizer(TitlebarClickClaim(target: nil, action: nil))
    return button
  }
}
