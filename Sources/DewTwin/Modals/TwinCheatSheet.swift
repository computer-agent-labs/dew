import AppKit
import DewCore

/// The shortcuts cheat sheet in the side panel (Modals/Screens/CommandCheatSheetView.swift, in AppKit): two switches
/// (Expert Mode in the accent, Split Screen in fig), a search field on the background's highlight, then each section's
/// title (13 pt medium, 16 pt above, 4 below) and its rows: the command's name in secondary, a 1 pt line at 10 %, the key
/// caps (20 pt) in a 92 pt column (110 with split screen). The same commands, filter and order as today's
/// (`CommandEnvironment.paletteCommands`, `CommandCategory.sections`).
///
/// The switches take their tint (`TwinAccent`); Esc in the search field leaves it (`.onExitCommand`), as today's.
///
/// From macOS 26 the list fades out under the search field once it's scrolled (`.softTopScrollEdge()`, today's
/// `SoftTopScrollEdge`, our own fade in place of Apple's scroll edge effect since main's d37e276d6): a plain gradient mask
/// on the scroll, its top `softEdgeHeight` from clear to opaque, eased in over the first `softEdgeHeight` of scroll and
/// set only while it's scrolled (no blur, no filter).
///
/// Its search and Side Page switch are a `CheatSheetModel`: a kept sheet's (`KeptCheatSheet`), put back as a new
/// one starts each time it leaves the panel, or its own.
@MainActor
final class TwinCheatSheet: NSView {
  private let env: CommandEnvironment
  private let palette: Palette
  /// A kept cheat sheet's choices (`KeptCheatSheet`); nil: its own, new with the view (`model`).
  private let kept: CheatSheetModel?
  private let model: CheatSheetModel
  /// The Side Page switch as `takeState()` last read it (layout reads only this).
  private var includeSplitScreen = false
  /// The model's resets this view has acted on (a new one scrolls the list back to its top).
  private var seenResets = 0
  private let expert = NSSwitch()
  private let split = NSSwitch()
  private let expertLabel = TwinLabel(labelWithString: "Expert Mode")
  private let splitLabel = TwinLabel(labelWithString: "Side Page")
  private let searchBox = NSView()
  private let searchIcon = NSImageView()
  private let search = NSTextField()
  private let scroll = NSScrollView()
  private let list = FlippedList()
  /// The soft top edge (`SoftTopScrollEdge`), as a mask.
  private let topEdge = TwinStillGradientLayer()
  /// `SoftTopScrollEdge.height`.
  static let softEdgeHeight: CGFloat = 16
  /// How far the fade has come in, as last set on `topEdge` (`SoftTopScrollEdge.fade(scrolled:)`).
  private var shownFade: CGFloat = 0
  private var observation: TwinObservation?
  /// What `layout()` shows, as `takeState()` last read it: the palette's colours, Expert Mode, the sections;
  /// and the width the list was last laid out at (it's laid out again only when they or the width change).
  private var colors: TwinPaletteColors
  private var expertOn = false
  private var shownSections: [(title: String, entries: [Entry])] = []
  private var listWidth: CGFloat = -1
  /// The backing scale the list was last laid out at (a kept sheet can come back in another window's).
  private var listScale: CGFloat = 0

  private struct Entry: Equatable { var id: String; var title: String; var keycaps: [String] }

  /// - Parameter kept: a kept cheat sheet's choices (`KeptCheatSheet`); nil: a new sheet's own.
  init(env: CommandEnvironment, palette: Palette, kept: CheatSheetModel? = nil) {
    self.env = env
    self.palette = palette
    self.kept = kept
    let model = kept ?? CheatSheetModel()
    self.model = model
    seenResets = model.resets
    colors = TwinPaletteColors(palette)
    super.init(frame: .zero)
    wantsLayer = true
    for label in [expertLabel, splitLabel] { label.font = .systemFont(ofSize: 13, weight: .medium) }
    // `Toggle(title, isOn:).labelsHidden()`: VoiceOver still names each switch by its title.
    expert.setAccessibilityLabel("Expert Mode")
    E2EViewFramesTwin.anchor(expert, "settings.expert-mode")  // today's uiAnchor settings.expert-mode on its toggle
    split.setAccessibilityLabel("Side Page")
    expert.target = self
    expert.action = #selector(toggleExpert)
    split.target = self
    split.action = #selector(toggleSplit)
    searchBox.wantsLayer = true
    searchBox.layer?.cornerRadius = 7
    searchBox.layer?.cornerCurve = .continuous
    searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    searchIcon.contentTintColor = .labelColor
    search.placeholderString = "Search Commands"
    search.isBordered = false
    search.drawsBackground = false
    search.focusRingType = .none
    search.font = .systemFont(ofSize: 13)
    search.target = self
    search.action = #selector(searchChanged)
    search.delegate = self
    NotificationCenter.default.addObserver(self, selector: #selector(searchChanged), name: NSControl.textDidChangeNotification, object: search)
    searchBox.addSubview(searchIcon)
    searchBox.addSubview(search)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.documentView = list
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    // (Top-down, as the reports sheet's edges: `TwinReportSheet.SentScroll`.)
    topEdge.startPoint = CGPoint(x: 0.5, y: 0)
    topEdge.endPoint = CGPoint(x: 0.5, y: 1)
    topEdge.colors = [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.cgColor]
    for view in [expert, expertLabel, split, splitLabel, searchBox, scroll] as [NSView] { addSubview(view) }
    observation = TwinObservation(value: { [weak self] () -> TwinReads in
      var r = TwinReads()
      guard let self else { return r }
      r.add(self.env.shortcuts.revision)
      r.add(self.env.settings.settings.expertMode)
      r.add(TwinPaletteColors(self.palette))
      // The search and the switch (typed here, or set on the model: a kept sheet's reset, a test), and a kept sheet's
      // resets and showings (its rows are worked out again at each showing, as a new sheet's were: some of what
      // they read isn't observed, the active window's context, the account, time).
      r.add(self.model.searchText)
      r.add(self.model.includeSplitScreen)
      r.add(self.model.resets)
      r.add(self.model.showings)
      return r
    }, changed: { [weak self] _ in self?.takeState() })
    takeState()
  }

  /// The sheet shows again (`TwinSideViews.prepare`): its rows worked out again now, as a new sheet's were, and redrawn
  /// only if they changed (a kept sheet's are kept built).
  func shown() {
    model.shown()
    takeState()
    observation?.resync()
  }

  /// Reads what the sheet shows (outside layout): the colours, Expert Mode, the sections for what's typed and the switches.
  /// The rows are laid out again only when what they draw changed (a kept sheet shown again with the same rows keeps
  /// them).
  private func takeState() {
    let newColors = TwinPaletteColors(palette)
    let newSplit = model.includeSplitScreen
    let newSections = sections
    expertOn = env.settings.settings.expertMode
    // A search set on the model (a reset, a test) shows in the field, as today's field bound to it.
    if search.stringValue != model.searchText { search.stringValue = model.searchText }
    // A reset (the sheet left the panel): the list back at its top, as a new sheet starts.
    if model.resets != seenResets {
      seenResets = model.resets
      scroll.contentView.scroll(to: .zero)
      scroll.reflectScrolledClipView(scroll.contentView)
    }
    let rowsChanged = newColors != colors || newSplit != includeSplitScreen || !Self.same(newSections, shownSections)
    colors = newColors
    includeSplitScreen = newSplit
    shownSections = newSections
    if rowsChanged { listWidth = -1 }
    needsLayout = true
  }

  private static func same(_ a: [(title: String, entries: [Entry])], _ b: [(title: String, entries: [Entry])]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { $0.title == $1.title && $0.entries == $1.entries }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    listWidth = -1
    needsLayout = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  @objc private func toggleExpert() { env.settings.settings.expertMode = expert.state == .on }
  @objc private func toggleSplit() {
    let on = split.state == .on
    guard model.includeSplitScreen != on else { return }
    model.includeSplitScreen = on
    takeState()
    observation?.resync()
  }
  @objc private func searchChanged() {
    guard model.searchText != search.stringValue else { return }
    model.searchText = search.stringValue
    takeState()
    observation?.resync()
  }
  @objc private func scrolled() { updateTopEdge() }

  /// The soft top edge while the list is scrolled (macOS 26, as today's); none at its top.
  private func updateTopEdge() {
    guard #available(macOS 26, *), let layer = scroll.layer else { return }
    // `SoftTopScrollEdge.fade(scrolled:)`: 0 at rest, `softEdgeHeight` from `softEdgeHeight` of scroll on; the top's
    // alpha 1 − fade / height (none at rest, as Apple's soft edge).
    let fade = min(max(scroll.contentView.bounds.minY, 0), Self.softEdgeHeight)
    let scrolled = fade > 0.01 && scroll.bounds.height > 0
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if scrolled {
      if topEdge.frame != scroll.bounds {
        topEdge.frame = scroll.bounds
        topEdge.locations = [0, NSNumber(value: Double(min(1, Self.softEdgeHeight / scroll.bounds.height)))]
      }
      if fade != shownFade {
        shownFade = fade
        topEdge.colors = [NSColor.black.withAlphaComponent(1 - fade / Self.softEdgeHeight).cgColor, NSColor.black.cgColor]
      }
      if layer.mask !== topEdge { layer.mask = topEdge }
    } else if layer.mask != nil {
      layer.mask = nil
    }
    CATransaction.commit()
  }

  /// Today's sections, filtered and ordered the same way; a kept sheet notes the keycaps it draws (`drawnKeycaps`).
  private var sections: [(title: String, entries: [Entry])] {
    let expertMode = env.settings.settings.expertMode
    let includeSplitScreen = model.includeSplitScreen
    let terms = model.searchText.lowercased().split(separator: " ", omittingEmptySubsequences: true)
    let commands = env.paletteCommands().filter { command in
      let haystack = (command.row.title.lowercased() + " " + (command.row.keywords ?? "")).split(separator: " ", omittingEmptySubsequences: true)
      guard let last = terms.last else { return true }
      return terms.dropLast().allSatisfy { haystack.contains($0) } && haystack.contains { $0.hasPrefix(last) }
    }.filter { command in
      let keys = command.shortcutStrings
      guard !keys.isEmpty else { return false }
      guard expertMode || (!keys.contains("option") && !keys.contains("control")) || keys == ["option", "o"] else { return false }
      // The side page's own commands only with Side Page on; other ⇧ shortcuts (⇧⌘W, ⇧⌘T, ⇧W) always.
      return includeSplitScreen || !command.row.shiftOption
    }
    let sections = CommandCategory.sections(commands, by: \.row.category).map { category, commands in
      (category, commands.map { Entry(id: $0.id.rawValue, title: $0.row.title, keycaps: $0.shortcutStrings) })
    }
    let byCategory = Dictionary(uniqueKeysWithValues: sections)
    let keyActions: [Entry] = [
      Entry(id: "showAllCommands", title: "Search all Dew Commands", keycaps: env.shortcuts.keycaps(for: .lazySearchCommands)),
      byCategory[.lazySearch]?.first { $0.title.contains("Lazy") },
      byCategory[.navigation]?.first { $0.title.contains("Undo") },
      byCategory[.help]?.first { $0.title.contains("cheat") },
    ].compactMap { $0 }
    let shown: [(title: String, entries: [Entry])] = [("Key Actions", keyActions)]
      + sections.filter { $0.0 != .help }.map { ($0.0.sectionTitle, $0.1) }
    // What a kept sheet last drew, for its test (`right-panel-open`): its rows follow a shortcut change.
    if let kept {
      kept.drawnKeycaps = Dictionary(shown.flatMap(\.entries).map { ($0.id, $0.keycaps) }, uniquingKeysWith: { first, _ in first })
    }
    return shown
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let inset: CGFloat = 10
    let width = bounds.width - 2 * inset
    expert.state = expertOn ? .on : .off
    split.state = includeSplitScreen ? .on : .off
    // `CheatSheetToggle(tint:)`: Expert Mode in the theme's accent, Split Screen in the side accent.
    TwinAccent.apply(colors.accent, to: expert)
    TwinAccent.apply(.accentSide, to: split)
    // Two toggles side by side, each half the width (5 pt apart): a regular switch drawn at 80 % in its full-size
    // slot (`scaleEffect` keeps the layout size), the title 10 pt after it, tops aligned.
    var y: CGFloat = 5
    let half = (width - 5) / 2
    for (index, (toggle, label)) in [(expert, expertLabel), (split, splitLabel)].enumerated() {
      let x = inset + CGFloat(index) * (half + 5)
      let t = toggle.intrinsicContentSize
      toggle.frame = CGRect(x: x + t.width * 0.1, y: y + t.height * 0.1, width: t.width * 0.8, height: t.height * 0.8)
      toggle.bounds = CGRect(origin: .zero, size: t)
      let l = label.intrinsicContentSize
      label.frame = CGRect(x: x + t.width + 10, y: y, width: min(l.width, max(0, half - t.width - 10)), height: l.height)
    }
    y += max(expert.intrinsicContentSize.height, expertLabel.intrinsicContentSize.height) + 10
    // The search field: on the panel colour's highlight, 5 pt in (8 at its leading edge, 8 above and below), the glass
    // 8 pt before the text.
    searchBox.layer?.backgroundColor = colors.background.highlighted(.low).cgColor(in: appearance)
    let fieldHeight = ceil(search.intrinsicContentSize.height)
    let iconSize = searchIcon.image?.size ?? CGSize(width: 15, height: 15)
    let contentHeight = max(fieldHeight, iconSize.height)
    searchBox.frame = CGRect(x: inset, y: y, width: width, height: contentHeight + 16)
    searchIcon.frame = CGRect(x: 8, y: 8 + (contentHeight - iconSize.height) / 2, width: iconSize.width, height: iconSize.height)
    let textX = searchIcon.frame.maxX + 8
    search.frame = CGRect(x: textX, y: 8 + (contentHeight - fieldHeight) / 2, width: max(0, width - textX - 5), height: fieldHeight)
    y = searchBox.frame.maxY
    scroll.frame = CGRect(x: inset + 10, y: y, width: width - 10, height: max(0, bounds.height - y))
    // The rows again only when what they show, their width or the screen's scale changed (today's list isn't rebuilt per
    // layout pass).
    let scale = window?.backingScaleFactor ?? 2
    if scroll.bounds.width != listWidth || scale != listScale {
      listWidth = scroll.bounds.width
      listScale = scale
      list.layout(sections: shownSections.map { ($0.title, $0.entries.map { ($0.title, $0.keycaps) }) }, includeSplit: includeSplitScreen,
                  width: scroll.bounds.width, colors: colors, appearance: appearance, scale: scale)
    }
    updateTopEdge()
  }

  /// The scrolling list: titles and rows, laid out by hand.
  final class FlippedList: NSView {
    override var isFlipped: Bool { true }
    private var labels: [NSTextField] = []
    private var lines: [CALayer] = []
    private var caps: [CALayer] = []

    func layout(sections: [(String, [(String, [String])])], includeSplit: Bool, width: CGFloat, colors: TwinPaletteColors, appearance: NSAppearance,
                scale: CGFloat) {
      labels.forEach { $0.removeFromSuperview() }
      lines.forEach { $0.removeFromSuperlayer() }
      caps.forEach { $0.removeFromSuperlayer() }
      labels = []; lines = []; caps = []
      wantsLayer = true
      let keycapWidth: CGFloat = includeSplit ? 110 : 92
      var y: CGFloat = 0
      // Today's `LazyVStack(spacing: 2)`: 2 pt between any two of its items, a section's title and its first row too, and
      // none after the last (parity check, 27 Nov: each section came out 2 pt shorter here, the list 2 pt longer).
      var items = 0
      func gap() { if items > 0 { y += 2 }; items += 1 }
      var rows = sections
      if includeSplit { rows.insert(("Side Page Shortcuts", [("Side Page Action", ["shift"])]), at: 0) }
      for (title, entries) in rows where !entries.isEmpty {
        let header = TwinLabel(labelWithString: title)
        header.font = .systemFont(ofSize: 13, weight: .medium)
        header.textColor = .labelColor
        // Today's section title is a heading named by its words (`AXHeading desc="Key Actions"`), not a plain text.
        header.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
        header.setAccessibilityLabel(title)
        gap()
        y += 16
        let hs = header.intrinsicContentSize
        header.frame = CGRect(x: 0, y: y, width: width, height: hs.height)
        addSubview(header)
        labels.append(header)
        y += hs.height + 4
        for (name, keys) in entries {
          let label = TwinLabel(labelWithString: name)
          label.font = .systemFont(ofSize: 13)
          label.textColor = .secondaryLabelColor
          let ls = label.intrinsicContentSize
          gap()
          label.frame = CGRect(x: 0, y: y, width: ls.width, height: ls.height)
          addSubview(label)
          labels.append(label)
          // The key caps in their column at the trailing edge, popped out (`KeycapView(poppedOut: true, size: 20)`).
          // In macOS's order (⌥⌘←).
          var drawn: [TwinKeycap.Drawn] = ShortcutModifiers.menuOrdered(keys).compactMap { key in
            TwinKeycap.image(key, poppedOut: true, size: 20, style: key == "shift" ? .secondary : .plain, filled: true,
                             colors: colors, appearance: appearance, scale: scale)
          }
          // "Side Page Action": ⇧ then " + key" (body, secondary).
          var plusKey: TwinLabel?
          if name == "Side Page Action" {
            drawn = Array(drawn.prefix(1))
            let text = TwinLabel(labelWithString: " + key")
            text.font = .systemFont(ofSize: 13)
            text.textColor = .secondaryLabelColor
            plusKey = text
          }
          let plusWidth = plusKey.map { $0.intrinsicContentSize.width - 4 } ?? 0
          let capsWidth = drawn.reduce(0) { $0 + $1.layout.width } + plusWidth
          let capsHeight = max(drawn.map(\.layout.height).max() ?? 0, plusKey.map { $0.intrinsicContentSize.height } ?? 0)
          let rowHeight = max(capsHeight, ls.height)
          label.frame.origin.y = y + (rowHeight - ls.height) / 2
          let cx = width - max(keycapWidth, capsWidth)
          let line = TwinStillLayer()
          line.backgroundColor = NSColor.secondaryLabelColor.opacity(0.1).cgColor(in: appearance)
          line.cornerRadius = 1
          // On a whole pixel, as SwiftUI places the 1 pt rule in the row: at a half point it blurred over two pixel rows at
          // half the ink (parity check, 27 Nov: 242 against today's 235 on white, and no line to see at 1x).
          line.frame = CGRect(x: label.frame.maxX + 8 + 5, y: TwinPixel.round(y + rowHeight / 2 - 0.5, scale: scale),
                              width: max(0, cx - 8 - 5 - (label.frame.maxX + 8 + 5)), height: 1)
          layer?.addSublayer(line)
          lines.append(line)
          if let host = layer { TwinKeycap.place(drawn, in: &caps, parent: host, x: cx, midY: y + rowHeight / 2, scale: scale) }
          if let plusKey {
            let ps = plusKey.intrinsicContentSize
            plusKey.frame = CGRect(x: cx + drawn.reduce(0) { $0 + $1.layout.width } - 2, y: y + (rowHeight - ps.height) / 2, width: ps.width, height: ps.height)
            addSubview(plusKey)
            labels.append(plusKey)
          }
          y += rowHeight
        }
      }
      frame = CGRect(x: 0, y: 0, width: width, height: y + 20)
    }
  }
}

// `.onExitCommand { NSApp.keyWindow?.makeFirstResponder(NSApp.keyWindow) }`: Esc in the search field leaves it.
extension TwinCheatSheet: NSTextFieldDelegate {
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard selector == #selector(NSResponder.cancelOperation(_:)), let window else { return false }
    window.makeFirstResponder(window)
    return true
  }
}
