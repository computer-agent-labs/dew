import AppKit
import DewCore

/// The hovered link's address over the page's bottom-left corner (PaneCards.swift's `PageLinkPreview` and
/// LinkPreview+SwiftUI.swift's `LinkPreviewBubble`, in AppKit; Settings › Pages & Links › "Show a link's address on hover").
/// The words are `LinkPreview.segments` (shared): 12 pt, the site's origin medium at 70 %, the rest
/// secondary; the directory shrinks from its middle and the query from its end, the query first (SwiftUI's layout
/// priorities: −2, then −1; each keeps 20 pt when longer than 4 letters). The site's icon (14 pt tall) 5 pt before them
/// once loaded, not on a private page (Google's favicon service would get the link's site); ⌘ / ⇧ name where it opens.
/// The pill is 8 pt in on the panel glass (r6) with the floating glass panel's shadow, 6 pt from the page's edges, at
/// most 350 wide with them; while the pointer is in the page's bottom 40 pt left half it sits in the 350 pt slot at the
/// page's right edge (`movesRight`). It comes and goes at once with the hover (the engine's hover isn't animated) and
/// never takes clicks.
///
/// The host frames it at the page's content frame (`PageLinkPreview`'s GeometryReader is that frame). Today's body runs
/// again when the link, the modifiers, the icon or the frame changes, and only then reads where the pointer is: the twin
/// does the same (`refresh`, `layout`).
///
/// Not built, by decision (as the Magic Preview card's): the bubble's own colour and three shadows before macOS 26
/// (`TwinStub`), not reachable on any Mac we run (all on macOS 27).
@MainActor
final class TwinPageLinkPreview: NSView {
  private let app: AppState
  let tab: BrowserTab
  /// The pill and its 6 pt margin (`.padding(6).e2eFrame("page.linkPreview")`).
  private let slot = NSView()
  private let pillShadow = TwinCardShadow(style: .glassPanel)
  private let glass: TwinPanelGlass
  private let content = FlippedContent()
  private let icon = NSImageView()
  private var labels: [TwinLabel] = []
  private var observation: TwinObservation?

  /// What it shows, read in `refresh` (layout reads only this).
  struct Shown: Equatable {
    var link: URL
    var page: URL?
    var modifiers: ShortcutModifiers
    var icon: NSImage?
  }
  private var shown: Shown?
  private var segments: [LinkPreview.Segment] = []

  static let font = NSFont.systemFont(ofSize: 12)
  static let mediumFont = NSFont.systemFont(ofSize: 12, weight: .medium)

  init(app: AppState, tab: BrowserTab) {
    self.app = app
    self.tab = tab
    glass = TwinPanelGlass(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    glass.cornerRadius = 6
    addSubview(pillShadow)
    addSubview(glass)
    addSubview(content)
    addSubview(slot)
    icon.imageScaling = .scaleProportionallyUpOrDown
    icon.wantsLayer = true
    icon.layer?.masksToBounds = true
    content.addSubview(icon)
    setAccessibilityElement(false)
    for view in [pillShadow, glass, content, slot] as [NSView] { view.isHidden = true }
    observation = TwinObservation(value: { [weak self] () -> Shown? in self?.read() }, changed: { [weak self] _ in
      self?.refresh()
    })
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func removeFromSuperview() {
    observation?.cancel()
    super.removeFromSuperview()
  }

  /// PaneCards' `if app.preferences.showLinksOnHover, let link = tab.liveState.hoveredLinkURL` and `PageLinkPreview`'s inputs.
  private func read() -> Shown? {
    guard app.preferences.showLinksOnHover, let link = tab.liveState.hoveredLinkURL else { return nil }
    let image = app.runtime.isPrivate(tab) ? nil : FaviconURL.forPage(link).flatMap { app.commandSystem?.imageCache.image(for: $0) }
    return Shown(link: link, page: tab.url, modifiers: app.commandSystem?.env.keyboard.currentModifiers ?? [], icon: image)
  }

  private func refresh() {
    let now = read()
    defer { observation?.resync() }
    shown = now
    let visible = now != nil
    for view in [pillShadow, glass, content, slot] as [NSView] { view.isHidden = !visible }
    setAccessibilityIdentifier(visible ? "page.linkPreview" : nil)
    guard let now else {
      E2EViewFramesTwin.untag(slot)
      return
    }
    if !LiquidGlass.isAvailable {
      TwinStub.notBuilt("link address pill's colour and shadows before macOS 26 (not reachable on any Mac we run: all on macOS 27)")
    }
    let segments = LinkPreview.segments(link: now.link, page: now.page, modifiers: now.modifiers)
    if segments != self.segments {
      self.segments = segments
      while labels.count < segments.count {
        let label = TwinLabel(labelWithString: "")
        label.maximumNumberOfLines = 1
        label.cell?.truncatesLastVisibleLine = true
        content.addSubview(label)
        labels.append(label)
      }
      while labels.count > segments.count { labels.removeLast().removeFromSuperview() }
      for (label, segment) in zip(labels, segments) {
        label.stringValue = segment.text
        label.font = segment.style == .secondary ? Self.font : Self.mediumFont
        switch segment.style {
        case .secondary: label.textColor = NSColor.secondaryLabelColor
        case .emphasis: label.textColor = NSColor.labelColor.withAlphaComponent(0.7)
        case .strong: label.textColor = NSColor.labelColor
        }
        label.lineBreakMode = segment.truncation == .middle ? .byTruncatingMiddle : .byTruncatingTail
      }
    }
    icon.image = now.icon
    icon.isHidden = now.icon == nil
    E2EViewFramesTwin.tag(slot, "page.linkPreview")
    needsLayout = true
  }

  override func layout() {
    super.layout()
    guard let shown else { return }
    // Today's body reads the pointer when it runs (the hover, a modifier, the frame): so does this.
    let movesRight = LinkPreview.movesRight(pointer: pointer(), in: bounds.size)
    let slotWidth = min(350, max(0, bounds.width))
    // `.frame(maxWidth: 350, alignment: .leading)`: the pill at the slot's leading edge; the slot at the page's right
    // edge after a `Spacer` while it moves right.
    let slotX = movesRight ? max(0, bounds.width - slotWidth) : 0
    let iconWidth: CGFloat = shown.icon.map { image in
      image.size.height > 0 ? 14 * image.size.width / image.size.height : 14
    } ?? 0
    let iconPart = iconWidth > 0 ? iconWidth + 5 : 0
    let available = max(0, slotWidth - 12 - 16 - iconPart)
    let widths = Self.widths(segments, available: available)
    let textWidth = widths.reduce(0, +)
    let lineHeight = ceil(Self.font.ascender - Self.font.descender + Self.font.leading)
    let rowHeight = max(lineHeight, iconWidth > 0 ? 14 : 0)
    let pill = CGRect(x: slotX + 6, y: bounds.height - 6 - (rowHeight + 16),
                      width: 16 + iconPart + textWidth, height: rowHeight + 16)
    slot.frame = pill.insetBy(dx: -6, dy: -6)
    glass.frame = pill
    content.frame = pill
    pillShadow.frame = bounds
    pillShadow.show([TwinCardShadow.Card(rect: pill, cornerRadius: 6, coverRadius: 6)], animation: nil)
    icon.frame = CGRect(x: 8, y: 8 + (rowHeight - 14) / 2, width: iconWidth, height: 14)
    var x = 8 + iconPart
    for (label, width) in zip(labels, widths) {
      // TwinLabel: framed 2 pt either side of its glyphs.
      let height = label.intrinsicContentSize.height
      label.frame = CGRect(x: x - 2, y: 8 + (rowHeight - height) / 2, width: width + 4, height: height)
      x += width
    }
  }

  /// SwiftUI's HStack for the segments: higher layout priorities take their space first, after what the lower ones need
  /// at the least (a shrinking segment keeps 20 pt when longer than 4 letters); within one priority the narrower ones
  /// first, each up to an even share of what's left.
  static func widths(_ segments: [LinkPreview.Segment], available: CGFloat) -> [CGFloat] {
    let ideal = segments.map { segment in
      ceil(NSAttributedString(string: segment.text, attributes: [.font: segment.style == .secondary ? font : mediumFont]).size().width)
    }
    let minimum = segments.indices.map { i -> CGFloat in
      guard segments[i].truncation != nil else { return 0 }
      return segments[i].text.count > 4 ? min(20, ideal[i]) : ideal[i]
    }
    var widths = [CGFloat](repeating: 0, count: segments.count)
    var left = available
    let priorities = Set(segments.map(\.shrinkPriority)).sorted()  // shrinkPriority 0 = layoutPriority 0, first
    for priority in priorities {
      let group = segments.indices.filter { segments[$0].shrinkPriority == priority }.sorted { ideal[$0] < ideal[$1] }
      let reserved = segments.indices.filter { segments[$0].shrinkPriority > priority }.reduce(CGFloat(0)) { $0 + minimum[$1] }
      var pool = max(0, left - reserved)
      for (n, i) in group.enumerated() {
        let share = pool / CGFloat(group.count - n)
        let width = max(minimum[i], min(ideal[i], share))
        widths[i] = width
        pool = max(0, pool - width)
        left -= width
      }
    }
    return widths
  }

  /// `PageLinkPreview.pointer(in:)`: the pointer in the page's coordinates.
  private func pointer() -> CGPoint? {
    guard let window else { return nil }
    return convert(window.mouseLocationOutsideOfEventStream, from: nil)
  }

  private final class FlippedContent: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}
