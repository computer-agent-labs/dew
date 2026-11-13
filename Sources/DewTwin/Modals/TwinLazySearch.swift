import AppKit
import DewCore

/// The command bar card (CommandBar/LazySearchView.swift's `LazySearchView` and LazySearchRowViews.swift's rows, in
/// AppKit): a 60 pt header with the icon, the 18 pt field with its ghost completion and the modifier chips, then the
/// sectioned list as tall as its rows up to 430 pt, on the panel glass (r14, rim 1 pt in), clipped 1 pt in, with its
/// faint outline. The same model (`LazySearchModel`) drives it: typing, ↑ ↓ ⇥ ⏎ ⎋, hover and click.
///
/// Incognito's banner on top; ⌥⌘N's bar has an × at its end.
///
/// The filter and an omnibox extension lead the field.
///
/// Not built yet: the history slides (`TwinStub`).
@MainActor
final class TwinLazySearch: NSView {
  static let maxContentHeight: CGFloat = 430
  static let headerHeight: CGFloat = 60

  private let system: CommandSystem
  private let app: AppState
  let model: LazySearchModel
  private let sessionID: UUID?
  private let clip = TwinSettingsPage.Flipped()  // top-down: its children are framed from the top
  private let glass: TwinPanelGlass
  private let outline = TwinStillShapeLayer()
  private let headerIcon = TwinStillLayer()
  private let field: TwinNavigableField
  private let ghost = TwinLabel(labelWithString: "")
  private var chips: [ModifierChipView] = []
  /// History: the pick bar in place of the chips, and the footer under the list.
  private let pickCount = TwinLabel(labelWithString: "")
  private let removePicked = TextButton(title: "Remove ⌘⌫")
  private let cancelPicks = TextButton(title: "Cancel")
  private let viewMore = TextButton(title: "View more…")
  private let removeResults = TextButton(title: "")
  private var footerHeight: CGFloat = 0
  private let scroll = NSScrollView()
  private let list = ListView()
  private var rows: [String: Row] = [:]
  private var historyRows: [String: HistoryRow] = [:]
  private var passageRows: [String: PassageRow] = [:]
  private var lastHistoryEdits = 0
  private var lastLeavesFinished = 0
  private var headers: [String: NSTextField] = [:]
  private var observation: TwinObservation?
  private var listHeight: CGFloat = 0
  private var contentHeight: CGFloat = 0
  private var lastHighlight = 0
  private var lastLockGestures: Int
  private var lastOpenInSide: Bool
  private var lastOpenHere: Bool
  /// HighlightState: the highlight moved by the pointer (don't scroll to it), and hover held off briefly after keys.
  private var highlightByMouse = false
  private var blockHoverUntil = Date.distantPast

  init(system: CommandSystem, app: AppState, model: LazySearchModel, sessionID: UUID?) {
    self.system = system
    self.app = app
    self.model = model
    self.sessionID = sessionID
    glass = TwinPanelGlass(app: app)
    lastLockGestures = model.env.keyboard.modifierLockGestureCount
    lastOpenInSide = model.openInSide
    lastOpenHere = model.openHere
    field = TwinNavigableField(Self.fieldConfig(model, sessionID: sessionID, insertion: nil, count: model.flatOptions.count))
    super.init(frame: .zero)
    wantsLayer = true
    clip.wantsLayer = true
    clip.layer?.masksToBounds = true
    clip.layer?.cornerCurve = .continuous
    addSubview(clip)
    glass.cornerRadius = 14
    glass.rimInset = 1
    clip.addSubview(glass)
    headerIcon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
    clip.layer?.addSublayer(headerIcon)
    ghost.font = .systemFont(ofSize: 18)
    ghost.lineBreakMode = .byClipping
    clip.addSubview(ghost)
    clip.addSubview(field.field)
    pickCount.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    for view in [pickCount, removePicked, cancelPicks, viewMore, removeResults] as [NSView] { clip.addSubview(view) }
    removePicked.action = { [weak model] in model?.removeHistoryPicks() }
    cancelPicks.action = { [weak model] in model?.cancelHistoryPicks() }
    viewMore.action = { [weak model] in model?.incrementHistoryOptions() }
    removeResults.action = { [weak model] in model?.removeAllHistoryResults() }
    removePicked.setAccessibilityIdentifier("lazySearch.historyRemovePicked")
    cancelPicks.setAccessibilityIdentifier("lazySearch.historyCancelPicks")
    removeResults.setAccessibilityIdentifier("lazySearch.historyRemoveResults")
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.hasHorizontalScroller = false
    scroll.verticalScrollElasticity = .allowed
    scroll.documentView = list
    scroll.contentView.postsBoundsChangedNotifications = false
    clip.addSubview(scroll)
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.actions = ["path": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(outline)
    // The overlay's faint resting shadow (white 0.1 at 3 %, r3, 1 down).
    layer?.shadowColor = NSColor(white: 0.1, alpha: 1).cgColor
    layer?.shadowOpacity = 0.03
    layer?.shadowRadius = 3
    layer?.shadowOffset = CGSize(width: 0, height: 1)
    if model.isPrivate {
      let view = IncognitoBanner()
      clip.addSubview(view)
      banner = view
    }
    if model.opensInMiniWindow {
      let button = CloseButton()
      button.action = { [weak self] in self?.model.env.modals.clickOut(keyboardShortcut: true) }
      clip.addSubview(button)
      closeButton = button
    }
    setAccessibilityIdentifier("lazySearch")
    observation = TwinObservation(read: { [weak self] in self?.readState() }, changed: { [weak self] _ in self?.update() })
    blockHoverBriefly()
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func dismantle() { field.dismantle() }

  private static func fieldConfig(_ model: LazySearchModel, sessionID: UUID?, insertion: NSColor?, count: Int) -> TwinNavigableField.Config {
    let ghost = model.ghostText
    return TwinNavigableField.Config(
      isCommandBar: true, commandBarSession: sessionID, placeholder: model.placeholder,
      text: { model.searchText }, setText: { model.searchText = $0 }, fontSize: 18, fontWeight: .regular, insertionColor: insertion,
      numberOfOptions: count, highlightedIndex: { model.highlightedIndex }, setHighlightedIndex: { model.highlightedIndex = $0 },
      allowComplete: model.isGoToHighlighted, autoCompleteSuggestions: model.autoCompleteSuggestions,
      choose: { model.choose(at: $0) },
      replaceSearchText: ghost.completion.isEmpty ? nil : { model.acceptGhostCompletion() },
      onSuggestionChange: { model.setAutocompleteSuggestion($0) },
      cancel: { model.env.modals.clickOut(keyboardShortcut: true) },
      onCommandDelete: { model.removeHighlightedHistory() },
      disabled: model.disabled, selectTextOnSubmit: true, autoFocus: true)
  }

  // MARK: State

  private var palette: Palette? { app.palette }

  private func readState() {
    _ = model.flatOptions
    _ = model.sections
    _ = model.highlightedIndex
    _ = model.searchText
    _ = model.activeModifiers
    _ = model.lockedModifiers
    _ = model.pressedModifiers
    _ = model.modifierChips
    _ = model.ghostText
    _ = model.placeholder
    _ = model.headerIcon
    _ = model.filter
    _ = model.disabled
    _ = model.useSecondaryAction
    _ = model.historyEdits
    _ = model.historyLeavesFinished
    _ = model.historyPicks
    _ = model.historyResultCount
    _ = model.allMatchingHistoryFound
    _ = model.slidOutHistoryURLs
    _ = model.gapClosedHistoryURLs
    _ = model.leavingHistoryURLs
    _ = model.env.keyboard.modifierLockGestureCount
    _ = model.openInSide
    _ = model.openHere
    _ = palette?.accent
    _ = palette?.background
    // The rows' icons, as they load (`CommandImageCache` entries are observable).
    for option in model.flatOptions { if let url = option.icon.imageURL { _ = system.imageCache.image(for: url, offline: model.isPrivate) } }
  }

  /// The changes LazySearchView reacts to with `onChange`.
  private func reactToChanges() {
    let gestures = model.env.keyboard.modifierLockGestureCount
    if gestures != lastLockGestures {
      lastLockGestures = gestures
      model.applyLockGesture(model.env.keyboard.lastLockGestureModifiers)
    }
    if model.openInSide != lastOpenInSide {
      lastOpenInSide = model.openInSide
      model.recompute()
    }
    if model.openHere != lastOpenHere {
      lastOpenHere = model.openHere
      model.env.modals.blurBackground = !model.openHere && model.env.context.primaryTab?.isNewPage == false
    }
  }

  /// LazySearchView's `highlightColor(for:)`.
  private func highlightColor(for option: LazySearchOption?) -> NSColor {
    let theme = (accent: palette?.accent ?? .accentMain, accentAlt: palette?.accentAlt ?? .accentSide,
                 here: palette?.accentHereModifier ?? Swatch.pink, isMagic: palette?.setting == .magic)
    let active = model.activeModifiers
    if active.contains(.side) { return theme.accentAlt }
    if active.contains(.here) { return theme.here }
    guard let option else { return .labelColor }
    guard option.colorOnHighlight else { return NSColor.secondaryLabelColor.opacity(0.5) }
    if option.shiftOption { return .accentSide }
    if theme.isMagic {
      return option.icon.imageURL.flatMap { system.imageCache.accentColor(for: $0, offline: model.isPrivate) }?.monoChromeSafe ?? .labelColor
    }
    return theme.accent
  }

  private func update() {
    reactToChanges()
    let options = model.flatOptions
    if model.highlightedIndex != lastHighlight {
      let previous = lastHighlight
      lastHighlight = model.highlightedIndex
      keyboardMoved(from: previous, to: model.highlightedIndex, options: options)
    }
    field.update(Self.fieldConfig(model, sessionID: sessionID, insertion: highlightColor(for: model.selectedOption), count: options.count))
    updatePrefixChips()
    layOutList()
    needsLayout = true
    superview?.needsLayout = true
  }

  /// `onChange(of: highlightedIndex)`: a key moved it, so the row past it scrolls into view and hover waits briefly.
  private func keyboardMoved(from previous: Int, to index: Int, options: [LazySearchOption]) {
    guard !highlightByMouse else { highlightByMouse = false; return }
    guard !options.isEmpty else { return }
    let target = index > previous ? min(index + 1, options.count - 1) : max(index - 1, 0)
    blockHoverBriefly()
    if let row: NSView = rows[options[target].id] ?? historyRows[options[target].id] { row.scrollToVisible(row.bounds) }
  }

  /// LazySearchView's `historySlides`: how far each row (by flat index, plus one past the end) sits up, 45 pt per row
  /// above it whose gap is closed.
  private func historySlides() -> [CGFloat] {
    guard !model.gapClosedHistoryURLs.isEmpty else { return [] }
    var slides: [CGFloat] = []
    var above: CGFloat = 0
    for option in model.flatOptions {
      slides.append(above)
      if model.isHistoryGapClosed(option) { above += 45 }
    }
    slides.append(above)
    return slides
  }

  private func blockHoverBriefly() { blockHoverUntil = Date().addingTimeInterval(0.2) }

  fileprivate func hovered(_ index: Int) {
    guard Date() >= blockHoverUntil, model.highlightedIndex != index else { return }
    highlightByMouse = true
    model.highlightedIndex = index
  }

  fileprivate func clicked(_ index: Int, option: LazySearchOption) {
    if !option.disabled && !model.pickOnClick(option) { model.choose(at: index) }
  }

  // MARK: Size and layout

  /// The card's height for its width: the header and the list (its rows up to 430 pt).
  var fittingHeight: CGFloat { bannerHeight + Self.headerHeight + listHeight + footerHeight }
  /// Incognito's banner over the header (`IncognitoSearchBanner`), and ⌥⌘N's ×.
  private var banner: IncognitoBanner?
  /// The prefix chips before the field: the filter, an omnibox extension.
  private var prefixChips: [NSView] = []
  private var prefixKey = ""

  private func updatePrefixChips() {
    let filter = model.filter
    let key = "\(filter.map { String(describing: $0) } ?? "")|\(model.omniboxExtension?.name ?? "")"
    guard key != prefixKey else { return }
    prefixKey = key
    for chip in prefixChips { chip.removeFromSuperview() }
    prefixChips = []
    if let filter, filter != .ai {
      let chip = FilterChip(name: filter.chipName) { [weak self] in self?.model.filter = nil }
      clip.addSubview(chip)
      prefixChips.append(chip)
    }
    if let ext = model.omniboxExtension {
      let chip = FilterChip(name: ext.name) { [weak self] in self?.model.setOmniboxExtension(nil) }
      clip.addSubview(chip)
      prefixChips.append(chip)
    }
  }
  private var closeButton: CloseButton?
  private var bannerHeight: CGFloat { banner?.fittingSize.height ?? 0 }

  private func layOutList() {
    let width = max(0, bounds.width > 0 ? bounds.width : 822)
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let sections = model.sections
    let actionText = model.activeModifiers.actionDescription(actionVerb: model.verb(for: model.selectedOption))
    let highlighted = model.leavingHistoryURLs.isEmpty ? model.highlightedIndex : model.highlightPastClosingRows
    var y: CGFloat = 0
    var seenRows = Set<String>(), seenHeaders = Set<String>()
    var offset = 0
    let slides = historySlides()
    // Only History's edits animate (`.smooth(duration: 0.3)` on `historyEdits`), and the gone rows leaving after them in a
    // plain stack; never typing. Off with Reduce Motion.
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let edited = model.historyEdits != lastHistoryEdits || model.historyLeavesFinished != lastLeavesFinished
    lastHistoryEdits = model.historyEdits
    lastLeavesFinished = model.historyLeavesFinished
    let historyMotion: Animation? = edited && !reduceMotion ? AnimationPolicy.app(.smooth(duration: 0.3)) : nil
    for section in sections {
      if !section.title.isEmpty {
        let header = headers[section.id] ?? {
          let label = TwinLabel(labelWithString: section.title)
          label.font = .systemFont(ofSize: NSFont.systemFontSize)
          label.textColor = NSColor.secondaryLabelColor.opacity(0.8)
          list.addSubview(label)
          headers[section.id] = label
          return label
        }()
        header.stringValue = section.title
        seenHeaders.insert(section.id)
        let h = header.intrinsicContentSize.height
        // h20 / top 12 / bottom 5, 20 pt in (the label's own 2 pt inset taken off).
        header.frame = CGRect(x: 20 - 2, y: y + 12, width: width - 40 + 4, height: h)
        y += 12 + h + 5
      }
      for (rowIndex, option) in section.options.enumerated() {
        let index = offset + rowIndex
        if option.style == .passage {
          let row = passageRows[option.id] ?? {
            let row = PassageRow(owner: self)
            list.addSubview(row)
            passageRows[option.id] = row
            return row
          }()
          seenRows.insert(option.id)
          let isHighlighted = index == highlighted
          row.frame = CGRect(x: 0, y: y, width: width, height: 56)
          row.show(option, index: index, highlighted: isHighlighted, highlightColor: isHighlighted ? highlightColor(for: option) : .clear,
                   actionText: isHighlighted ? actionText : "", model: model, palette: palette, cache: system.imageCache, appearance: appearance,
                   scale: scale)
          y += 56
          continue
        }
        if option.style == .history {
          let row = historyRows[option.id] ?? {
            let row = HistoryRow(owner: self)
            list.addSubview(row)
            historyRows[option.id] = row
            return row
          }()
          seenRows.insert(option.id)
          let isHighlighted = index == highlighted
          // A gone row's gap closes: the rows under it sit 45 pt up per closed row above them (`historySlides`).
          let target = CGRect(x: 0, y: y - (slides.isEmpty ? 0 : slides[index]), width: width, height: 45)
          TwinLayerMotion.set(row, frame: target, animation: historyMotion)
          row.show(option, index: index, highlighted: isHighlighted, highlightColor: isHighlighted ? highlightColor(for: option) : .clear,
                   actionText: isHighlighted ? actionText : "", model: model, palette: palette, cache: system.imageCache,
                   appearance: appearance, scale: scale, slideMotion: historyMotion)
          y += 45
          continue
        }
        let row = rows[option.id] ?? {
          let row = Row(owner: self)
          list.addSubview(row)
          rows[option.id] = row
          return row
        }()
        seenRows.insert(option.id)
        let isHighlighted = index == highlighted
        let height: CGFloat = option.style == .passage ? 56 : 45
        row.frame = CGRect(x: 0, y: y, width: width, height: height)
        row.show(option, index: index, highlighted: isHighlighted,
                 highlightColor: isHighlighted ? highlightColor(for: option) : .clear, actionText: isHighlighted ? actionText : "",
                 model: model, palette: palette, cache: system.imageCache, appearance: appearance, scale: scale)
        y += height
      }
      offset += section.options.count
    }
    y += sections.isEmpty ? 0 : 8
    for (id, row) in rows where !seenRows.contains(id) { row.removeFromSuperview(); rows[id] = nil }
    for (id, row) in historyRows where !seenRows.contains(id) { row.removeFromSuperview(); historyRows[id] = nil }
    for (id, row) in passageRows where !seenRows.contains(id) { row.removeFromSuperview(); passageRows[id] = nil }
    for (id, header) in headers where !seenHeaders.contains(id) { header.removeFromSuperview(); headers[id] = nil }
    contentHeight = y
    listHeight = min(y, Self.maxContentHeight)
    let footer = model.filter == .history && (!model.allMatchingHistoryFound || model.historyResultCount > 0)
    footerHeight = footer ? viewMore.fittingSize.height + 15 : 0
    list.frame = CGRect(x: 0, y: 0, width: width, height: y)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let size = bounds.size
    // `panelOverlay`: clipped 1 pt in (r13), the 1 pt outline on its edge 0.5 pt in.
    clip.frame = bounds.insetBy(dx: 1, dy: 1)
    clip.layer?.cornerRadius = 13
    glass.frame = CGRect(x: -1, y: -1, width: size.width, height: size.height)
    outline.frame = bounds
    outline.path = TwinShapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 13.5)
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
    layer?.shadowPath = TwinShapes.continuous(bounds.insetBy(dx: 1, dy: 1), radius: 13)
    // Incognito's banner on the card's top, then the header, in the clip's coordinates (1 pt in).
    if let banner {
      banner.frame = CGRect(x: -1, y: -1, width: size.width, height: bannerHeight)
    }
    let headerY: CGFloat = -1 + bannerHeight
    let iconX: CGFloat = 20.5 + 4 - 1
    if let drawn = model.headerIcon.flatMap({ icon in
      TwinIconGlyph.draw(icon, .init(color: nil, fontSize: 18, weight: .medium, size: 20, height: 20, imageCornerRadius: 3),
                         cache: system.imageCache, offline: model.isPrivate, appearance: appearance, scale: window?.backingScaleFactor ?? 2)
    }) ?? TwinIconGlyph.draw(.symbol("magnifyingglass"), .init(color: .labelColor, fontSize: 20, weight: .medium, size: 20, height: 20),
                             cache: nil, offline: false, appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
      headerIcon.contents = drawn.image
      headerIcon.contentsScale = window?.backingScaleFactor ?? 2
      // Leading in its 25 pt frame, centred on the 60 pt header.
      let box = CGRect(x: iconX, y: headerY + (Self.headerHeight - 20) / 2, width: 20, height: 20)
      headerIcon.setAffineTransform(.identity)
      headerIcon.frame = drawn.frame.offsetBy(dx: box.minX, dy: box.minY)
      if model.headerIcon == .symbol("safari") { headerIcon.setAffineTransform(CGAffineTransform(rotationAngle: -.pi / 2)) }
    }
    // The chips at the trailing end, 20 pt in, 8 apart.
    let chipModifiers = model.isPickingHistory ? [] : model.modifierChips
    let chipModifiersCount = chipModifiers.count
    while chips.count < chipModifiers.count { let chip = ModifierChipView(model: model); clip.addSubview(chip); chips.append(chip) }
    while chips.count > chipModifiers.count { chips.removeLast().removeFromSuperview() }
    var trailing = clip.bounds.width + 1 - 20 - 1
    // ⌥⌘N's bar floats alone over another app: an × at its end, 16 pt in.
    if let closeButton {
      let end = clip.bounds.width + 1 - 16 - 1
      closeButton.frame = CGRect(x: end - 24, y: headerY + (Self.headerHeight - 24) / 2, width: 24, height: 24)
      trailing = closeButton.frame.minX - (chipModifiersCount > 0 || model.isPickingHistory ? 20 : 0)
    }
    for (chip, modifier) in zip(chips, chipModifiers).reversed() {
      chip.show(modifier, locked: model.lockedModifiers.contains(modifier), pressed: model.pressedModifiers.contains(modifier),
                palette: palette, appearance: appearance)
      let s = chip.fittingSize
      trailing -= s.width
      chip.frame = CGRect(x: trailing, y: headerY + (Self.headerHeight - s.height) / 2, width: s.width, height: s.height)
      trailing -= 8
    }
    if !chipModifiers.isEmpty { trailing += 8 - 10 }
    // History's pick bar: "3 selected", Remove (⌘⌫) on the accent's tint, Cancel; 20 pt from the end, 8 apart.
    let picking = model.isPickingHistory
    for view in [pickCount, removePicked, cancelPicks] as [NSView] { view.isHidden = !picking }
    if picking {
      cancelPicks.restyle(tint: nil, appearance: appearance)
      removePicked.restyle(tint: palette?.accent ?? .accentMain, appearance: appearance)
      var x = clip.bounds.width - 20
      for button in [cancelPicks, removePicked] {
        let size = button.fittingSize
        x -= size.width
        button.frame = CGRect(x: x, y: headerY + (Self.headerHeight - size.height) / 2, width: size.width, height: size.height)
        x -= 8
      }
      pickCount.stringValue = "\(model.historyPicks.count) selected"
      let ps = pickCount.intrinsicContentSize
      x -= ps.width - 4
      pickCount.frame = CGRect(x: x - 2, y: headerY + (Self.headerHeight - ps.height) / 2, width: ps.width, height: ps.height)
      trailing = x - 10
    }
    // The prefix chips 12 pt after the icon's 29 pt (10 apart), then the field
    // 12 pt on, 5 pt back.
    var fieldX = 20.5 + 29 + 12 - 5 - 1
    if !prefixChips.isEmpty {
      // Where the field would start: the chips there, the field 12 pt after them.
      var x = fieldX
      for (k, chip) in prefixChips.enumerated() {
        let s = chip.fittingSize
        chip.frame = CGRect(x: x, y: headerY + (Self.headerHeight - s.height) / 2, width: s.width, height: s.height)
        x += s.width
        if k + 1 < prefixChips.count { x += 10 }
      }
      fieldX = x + 12
    }
    let fieldHeight = ceil(field.field.intrinsicContentSize.height)
    field.field.frame = CGRect(x: fieldX, y: headerY + (Self.headerHeight - fieldHeight) / 2, width: max(0, trailing - fieldX), height: fieldHeight)
    // The ghost completion behind the field: what was typed in clear, then the rest and the hint at secondary 50 %.
    let g = model.ghostText
    let hint = model.ghostHint(fullText: g.typed + g.completion)
    let ghostText = NSMutableAttributedString(string: g.typed, attributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.clear])
    ghostText.append(NSAttributedString(string: g.completion + (hint ?? ""),
                                        attributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.secondaryLabelColor.opacity(0.5)]))
    ghost.attributedStringValue = ghostText
    ghost.isHidden = ghostText.length == 0 || (g.completion.isEmpty && hint == nil)
    ghost.frame = field.field.frame
    // The list under the header.
    scroll.frame = CGRect(x: -1, y: headerY + Self.headerHeight, width: size.width, height: listHeight)
    // History's footer: View more… and Remove all N results, centred 12 apart, 15 pt above the card's bottom.
    let results = model.historyResultCount
    let showsMore = model.filter == .history && !model.allMatchingHistoryFound
    let showsRemove = model.filter == .history && results > 0
    viewMore.isHidden = !showsMore
    removeResults.isHidden = !showsRemove
    if showsMore || showsRemove {
      removeResults.title = results == 1 ? "Remove this result" : "Remove all \(results) results"
      viewMore.restyle(tint: nil, appearance: appearance)
      removeResults.restyle(tint: nil, appearance: appearance)
      let shown = [viewMore, removeResults].filter { !$0.isHidden }
      let total = shown.reduce(0) { $0 + $1.fittingSize.width } + CGFloat(max(0, shown.count - 1)) * 12
      var x = (clip.bounds.width - total) / 2
      for button in shown {
        let s = button.fittingSize
        button.frame = CGRect(x: x, y: scroll.frame.maxY, width: s.width, height: s.height)
        x += s.width + 12
      }
    }
    if list.frame.width != size.width { layOutList() }
  }

  // MARK: Views

  final class ListView: NSView {
    override var isFlipped: Bool { true }
  }

  /// A command bar row (`LazySearchRow`): 45 pt, the glyph in its 20 × 17 box, the 13 pt title and subtitle, the key caps,
  /// and while highlighted the action text and its chevron, on the hovered surface (r6, 8 pt in).
  final class Row: NSView {
    private weak var owner: TwinLazySearch?
    private var option: LazySearchOption?
    private var index = 0
    private let surface = TwinSurfaceLayer()
    private let icon = TwinStillLayer()
    private let title = TwinLabel(labelWithString: "")
    private let subtitle = TwinLabel(labelWithString: "")
    private let right = TwinLabel(labelWithString: "")
    private let action = TwinLabel(labelWithString: "")
    private let chevron = TwinStillLayer()
    private let subtitleIcon = TwinStillLayer()
    private var caps: [CALayer] = []
    private var tracking: NSTrackingArea?
    private var surfaceKey = ""
    private var pill: SecondaryPill?

    init(owner: TwinLazySearch) {
      self.owner = owner
      super.init(frame: .zero)
      wantsLayer = true
      surface.masksToBounds = true
      surface.cornerRadius = 6
      surface.cornerCurve = .continuous
      layer?.addSublayer(surface)
      for l in [icon, chevron, subtitleIcon] {
        l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(l)
      }
      for label in [title, subtitle, right, action] {
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        addSubview(label)
      }
      action.font = .systemFont(ofSize: 13, weight: .medium)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ option: LazySearchOption, index: Int, highlighted: Bool, highlightColor: NSColor, actionText: String,
              model: LazySearchModel, palette: Palette?, cache: CommandImageCache, appearance: NSAppearance, scale: CGFloat) {
      self.option = option
      self.index = index
      let width = bounds.width, height = bounds.height
      let secondarySelected = highlighted && option.secondaryAction != nil && model.useSecondaryAction
      // The surface, only on the highlighted row.
      surface.isHidden = !highlighted
      surface.frame = CGRect(x: 8, y: 0, width: width - 16, height: height)
      let key = "\(highlighted)|\(highlightColor.rgba(for: appearance))|\(appearance.name.rawValue)"
      if highlighted, key != surfaceKey {
        surfaceKey = key
        surface.show(TwinCommandSurfaces.hovered(tint: highlightColor, appearance: appearance))
      }
      // The glyph: the secondary action's while it's chosen.
      let glyph = secondarySelected ? option.secondaryAction.map { model.secondaryIcon($0) } ?? option.icon : option.icon
      let tint: NSColor? = switch option.iconTint {
      case .dewAgent: .accentSide
      case nil: nil
      }
      var x: CGFloat = 8 + 16
      let iconBox = CGRect(x: x, y: (height - (glyph.isIconLike ? 17 : 20)) / 2, width: 20, height: glyph.isIconLike ? 17 : 20)
      if let drawn = TwinIconGlyph.draw(glyph, .init(color: tint, fontSize: 16, size: 20, height: glyph.isIconLike ? 17 : 20,
                                                     imageCornerRadius: 3, templateRendering: true, wantsAccent: palette?.setting == .magic),
                                        cache: cache, offline: model.isPrivate, appearance: appearance, scale: scale) {
        icon.isHidden = false
        icon.contents = drawn.image
        icon.contentsScale = scale
        icon.setAffineTransform(.identity)
        icon.frame = drawn.frame.offsetBy(dx: iconBox.minX, dy: iconBox.minY)
        if glyph == .symbol("safari") { icon.setAffineTransform(CGAffineTransform(rotationAngle: -.pi / 2)) }
      } else {
        icon.isHidden = true
      }
      x += 20 + 12
      // The trailing group, laid out from the end: action text and chevron, the key caps, the right text.
      var end = width - 8 - 16
      for cap in caps { cap.removeFromSuperlayer() }
      caps = []
      let showsAction = option.style == .standard && !option.disabled && highlighted
      if showsAction {
        let ink = highlightColor.opacity(secondarySelected ? 0.3 : 1)
        if let symbol = TwinSymbols.image("chevron.right", pointSize: 13, weight: .semibold, color: ink, appearance: appearance, scale: scale) {
          chevron.isHidden = false
          chevron.contents = symbol.image
          chevron.contentsScale = symbol.scale
          end -= 16
          chevron.frame = CGRect(x: end + (16 - symbol.size.width) / 2, y: (height - symbol.size.height) / 2,
                                 width: symbol.size.width, height: symbol.size.height)
        }
        action.isHidden = false
        action.stringValue = actionText
        action.textColor = ink
        let s = action.intrinsicContentSize
        end -= 4 + s.width
        action.frame = CGRect(x: end, y: (height - s.height) / 2, width: s.width, height: s.height)
        end -= 15
        // The secondary action's pill before it ("Duplicate ⌘↩").
        if let secondary = option.secondaryAction {
          let pill = self.pill ?? {
            let pill = SecondaryPill(model: model, owner: owner)
            addSubview(pill)
            self.pill = pill
            return pill
          }()
          pill.isHidden = false
          pill.show(secondary, selected: secondarySelected, tint: highlightColor, appearance: appearance, scale: scale)
          let size = pill.fittingSize
          end -= size.width
          pill.frame = CGRect(x: end, y: (height - size.height) / 2, width: size.width, height: size.height)
          end -= 5
        } else {
          pill?.isHidden = true
        }
      } else {
        chevron.isHidden = true
        action.isHidden = true
        pill?.isHidden = true
      }
      if let keycaps = option.keycaps {
        let size = CGFloat(option.style.keycapSize)
        let drawn = keycaps.compactMap {
          TwinKeycap.image($0, highlighted: highlighted, size: size, style: option.shiftOption ? .secondary : .plain, filled: highlighted,
                           palette: palette, appearance: appearance, scale: scale)
        }
        let w = drawn.reduce(0) { $0 + $1.layout.width }
        end -= w
        if let host = layer {
          TwinKeycap.place(drawn, in: &caps, parent: host, x: end, midY: height / 2, scale: scale)
          for cap in caps { cap.opacity = highlighted ? 1 : 0.8 }
        }
        end -= 5
      }
      if let rightText = option.rightText {
        right.isHidden = false
        right.stringValue = rightText
        right.textColor = option.disabled ? NSColor.secondaryLabelColor.opacity(0.8) : .labelColor
        let s = right.intrinsicContentSize
        end -= s.width
        right.frame = CGRect(x: end, y: (height - s.height) / 2, width: s.width, height: s.height)
      } else {
        right.isHidden = true
      }
      end -= 12
      // The title and the subtitle in what's left (labels carry 2 pt of their own each side).
      title.stringValue = option.title
      title.textColor = option.disabled ? NSColor.secondaryLabelColor.opacity(0.4) : .labelColor
      let ts = title.intrinsicContentSize
      let available = max(0, end - x)
      let titleWidth = min(ts.width, available + 4)
      title.frame = CGRect(x: x - 2, y: (height - ts.height) / 2, width: titleWidth, height: ts.height)
      let sub: String? = {
        if secondarySelected, let secondary = option.secondaryAction { return "– \(model.secondaryShortDescription(secondary))" }
        guard let subtitle = option.subtitle else { return nil }
        return option.style == .command ? "– \(subtitle)" : subtitle
      }()
      if let sub, !sub.isEmpty {
        subtitle.isHidden = false
        subtitle.stringValue = sub
        subtitle.textColor = option.disabled ? NSColor.secondaryLabelColor.opacity(0.4) : .secondaryLabelColor
        let ss = subtitle.intrinsicContentSize
        let sx = title.frame.maxX - 2 + 5 - 2
        // Its icon 3 pt after it (`IconGlyph`, 12 pt in a 16 pt box, secondary): a workspace's, after its name.
        var iconRoom: CGFloat = 0
        subtitleIcon.isHidden = true
        if let spec = option.subtitleIcon,
           let drawn = TwinIconGlyph.draw(spec, .init(color: .secondaryLabelColor, fontSize: 12, size: 16, height: 16),
                                          cache: cache, offline: model.isPrivate, appearance: appearance, scale: scale) {
          iconRoom = 3 + 16
          subtitleIcon.isHidden = false
          subtitleIcon.contents = drawn.image
          subtitleIcon.contentsScale = scale
          let textWidth = max(0, min(ss.width - 4, end - sx - 2 - iconRoom))
          subtitleIcon.frame = drawn.frame.offsetBy(dx: sx + 2 + textWidth + 3, dy: (height - 16) / 2)
        }
        subtitle.frame = CGRect(x: sx, y: (height - ss.height) / 2, width: max(0, min(ss.width, end - sx + 2 - iconRoom)), height: ss.height)
      } else {
        subtitle.isHidden = true
        subtitleIcon.isHidden = true
      }
    }


    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { owner?.hovered(index) }
    override func mouseMoved(with event: NSEvent) { owner?.hovered(index) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      guard let option, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      owner?.clicked(index, option: option)
    }
  }

  /// A filter's chip (`FilterChip`): its name (20 pt light, secondary) and › (× hovered, 15 pt wide), 6 pt above and below,
  /// 30 pt; hovered, secondary at 80 % on secondary 10 % (r5, 8 pt out). A click takes the filter off.
  final class FilterChip: NSView {
    private let remove: () -> Void
    private let label = TwinLabel(labelWithString: "")
    private let glyph = TwinStillLayer()
    private let fill = TwinStillLayer()
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(name: String, remove: @escaping () -> Void) {
      self.remove = remove
      super.init(frame: .zero)
      wantsLayer = true
      fill.cornerRadius = 5
      fill.cornerCurve = .continuous
      layer?.addSublayer(fill)
      label.stringValue = "\(name) "
      label.font = .systemFont(ofSize: 20, weight: .light)
      addSubview(label)
      layer?.addSublayer(glyph)
      setAccessibilityRole(.button)
      setAccessibilityLabel(name)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var fittingSize: NSSize { NSSize(width: 1 + (label.intrinsicContentSize.width - 4) + 15, height: 30) }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let ink = NSColor.secondaryLabelColor.opacity(hovering ? 0.8 : 1)
      fill.frame = bounds.insetBy(dx: -8, dy: 0)
      fill.backgroundColor = NSColor.secondaryLabelColor.opacity(hovering ? 0.1 : 0).cgColor(in: appearance)
      label.textColor = ink
      let ls = label.intrinsicContentSize
      label.frame = CGRect(x: 1 - 2, y: (bounds.height - ls.height) / 2, width: ls.width, height: ls.height)
      if let image = TwinSymbols.image(hovering ? "xmark.circle.fill" : "chevron.right", pointSize: 13, color: ink, appearance: appearance,
                                       scale: window?.backingScaleFactor ?? 2) {
        glyph.contents = image.image
        glyph.contentsScale = image.scale
        glyph.frame = CGRect(x: bounds.width - image.size.width, y: (bounds.height - image.size.height) / 2, width: image.size.width,
                             height: image.size.height)
      }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { remove() }
    }
  }

  /// Incognito's banner (`IncognitoSearchBanner`): the hat and glasses (13 pt), "Incognito" (12 pt bold) and "Nothing you
  /// type or open here is saved." (12 pt, secondary), 8 pt apart, 16 pt in and 8 above and below, on the incognito
  /// frame's lavender at 14 % in the card's top corners.
  final class IncognitoBanner: NSView {
    private let fill = TwinStillLayer()
    private let hat = TwinStillLayer()
    private let name = TwinLabel(labelWithString: "Incognito")
    private let note = TwinLabel(labelWithString: "Nothing you type or open here is saved.")

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      fill.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
      fill.cornerRadius = 14
      fill.cornerCurve = .continuous
      layer?.addSublayer(fill)
      layer?.addSublayer(hat)
      name.font = .boldSystemFont(ofSize: 12)
      note.font = .systemFont(ofSize: 12)
      note.textColor = .secondaryLabelColor
      note.lineBreakMode = .byTruncatingTail
      addSubview(name)
      addSubview(note)
      setAccessibilityElement(true)
      setAccessibilityLabel("Incognito. Nothing you type or open here is saved.")
      setAccessibilityIdentifier("lazySearch.incognitoBanner")
      E2EViewFramesTwin.tag(self, "lazySearch.incognitoBanner")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var fittingSize: NSSize { NSSize(width: 0, height: ceil(max(name.intrinsicContentSize.height, 13)) + 16) }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      fill.frame = bounds
      fill.backgroundColor = InkGlass.searchBanner.cgColor(in: appearance)
      var x: CGFloat = 16
      if let image = DewImage.nsImage(named: DewSymbol.incognito.rawValue) {
        let scale = window?.backingScaleFactor ?? 2
        let aspect = image.size.width / max(1, image.size.height)
        let size = CGSize(width: 13 * aspect, height: 13)
        if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
          rep.size = size
          NSGraphicsContext.saveGraphicsState()
          NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
          appearance.performAsCurrentDrawingAppearance {
            TwinTint.draw(image, in: NSRect(origin: .zero, size: size), color: NSColor.labelColor)
          }
          NSGraphicsContext.restoreGraphicsState()
          hat.contents = rep.cgImage
          hat.contentsScale = scale
          hat.frame = CGRect(x: x, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
          x += size.width + 8
        }
      }
      let ns = name.intrinsicContentSize
      name.frame = CGRect(x: x - 2, y: (bounds.height - ns.height) / 2, width: ns.width, height: ns.height)
      x += ns.width - 4 + 8
      let ts = note.intrinsicContentSize
      note.frame = CGRect(x: x - 2, y: (bounds.height - ts.height) / 2, width: max(0, min(ts.width, bounds.width - 16 - x + 4)), height: ts.height)
    }
  }

  /// ⌥⌘N's ×: 11 pt bold, primary at 45 % (70 % hovered) on primary 7 % (12 %), 24 pt, r6; closes the bar as Esc does.
  final class CloseButton: NSView {
    var action: (() -> Void)?
    private let glyph = TwinStillLayer()
    private var hovering = false
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.cornerRadius = Metrics.tabActionCornerRadius
      layer?.cornerCurve = .continuous
      layer?.addSublayer(glyph)
      setAccessibilityRole(.button)
      setAccessibilityLabel("Close")
      setAccessibilityIdentifier("lazySearch.close")
      E2EViewFramesTwin.tag(self, "lazySearch.close")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      layer?.backgroundColor = NSColor.labelColor.opacity(hovering ? 0.12 : 0.07).cgColor(in: appearance)
      if let image = TwinSymbols.image("xmark", pointSize: 11, weight: .bold, color: NSColor.labelColor.opacity(hovering ? 0.7 : 0.45),
                                       appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
        glyph.contents = image.image
        glyph.contentsScale = image.scale
        glyph.frame = CGRect(x: (bounds.width - image.size.width) / 2, y: (bounds.height - image.size.height) / 2, width: image.size.width,
                             height: image.size.height)
      }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
  }

  /// "From pages you read" (`LazySearchPassageRow`): 56 pt, two lines. The title (13 pt) and "– site" (secondary), then
  /// the passage around the words (12 pt, secondary) with each typed word marked where it starts a word (primary on
  /// yellow at 28 %), and when it was read at the end (12 pt, secondary; the action and its chevron while highlighted).
  final class PassageRow: NSView {
    private weak var owner: TwinLazySearch?
    private var option: LazySearchOption?
    private var index = 0
    private let surface = TwinSurfaceLayer()
    private let icon = TwinStillLayer()
    private let title = TwinLabel(labelWithString: "")
    private let site = TwinLabel(labelWithString: "")
    private let passage = TwinLabel(labelWithString: "")
    private let right = TwinLabel(labelWithString: "")
    private let action = TwinLabel(labelWithString: "")
    private let chevron = TwinStillLayer()
    private var tracking: NSTrackingArea?
    private var surfaceKey = ""

    init(owner: TwinLazySearch) {
      self.owner = owner
      super.init(frame: .zero)
      wantsLayer = true
      surface.masksToBounds = true
      surface.cornerRadius = 6
      surface.cornerCurve = .continuous
      layer?.addSublayer(surface)
      for l in [icon, chevron] {
        l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(l)
      }
      for label in [title, site, passage, right, action] {
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        addSubview(label)
      }
      title.font = .systemFont(ofSize: 13)
      site.font = .systemFont(ofSize: 13)
      site.textColor = .secondaryLabelColor
      right.font = .systemFont(ofSize: 12)
      right.textColor = .secondaryLabelColor
      action.font = .systemFont(ofSize: 13, weight: .medium)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// The passage with each typed word marked where it starts a word (case and accents ignored, as Hindsight matches).
    private static func marked(_ text: String, query: String) -> NSAttributedString {
      let out = NSMutableAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor])
      let words = HindsightWords.query(query).allWords.filter { $0.count >= 2 }
      for word in words {
        var from = text.startIndex
        while let found = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
          let startsWord = found.lowerBound == text.startIndex || !text[text.index(before: found.lowerBound)].isLetter
          if startsWord {
            let range = NSRange(found, in: text)
            out.addAttributes([.foregroundColor: NSColor.labelColor, .backgroundColor: NSColor.systemYellow.withAlphaComponent(0.28)], range: range)
          }
          from = found.upperBound
        }
      }
      return out
    }

    func show(_ option: LazySearchOption, index: Int, highlighted: Bool, highlightColor: NSColor, actionText: String,
              model: LazySearchModel, palette: Palette?, cache: CommandImageCache, appearance: NSAppearance, scale: CGFloat) {
      self.option = option
      self.index = index
      let width = bounds.width, height = bounds.height
      surface.isHidden = !highlighted
      surface.frame = CGRect(x: 8, y: 0, width: width - 16, height: height)
      let key = "\(highlighted)|\(highlightColor.rgba(for: appearance))|\(appearance.name.rawValue)"
      if highlighted, key != surfaceKey {
        surfaceKey = key
        surface.show(TwinCommandSurfaces.hovered(tint: highlightColor, appearance: appearance))
      }
      var x: CGFloat = 8 + 16
      let glyph = option.icon
      let boxHeight: CGFloat = glyph.isIconLike ? 17 : 20
      if let drawn = TwinIconGlyph.draw(glyph, .init(color: nil, fontSize: 16, size: 20, height: boxHeight, imageCornerRadius: 3, templateRendering: true,
                                                     wantsAccent: palette?.setting == .magic),
                                        cache: cache, offline: model.isPrivate, appearance: appearance, scale: scale) {
        icon.isHidden = false
        icon.contents = drawn.image
        icon.contentsScale = scale
        icon.frame = drawn.frame.offsetBy(dx: x, dy: (height - boxHeight) / 2)
      } else {
        icon.isHidden = true
      }
      x += 20 + 12
      var end = width - 8 - 16
      chevron.isHidden = !highlighted
      action.isHidden = !highlighted
      right.isHidden = highlighted || option.rightText == nil
      if highlighted {
        if let symbol = TwinSymbols.image("chevron.right", pointSize: 13, weight: .semibold, color: highlightColor, appearance: appearance, scale: scale) {
          chevron.contents = symbol.image
          chevron.contentsScale = symbol.scale
          end -= 16
          chevron.frame = CGRect(x: end + (16 - symbol.size.width) / 2, y: (height - symbol.size.height) / 2, width: symbol.size.width,
                                 height: symbol.size.height)
        }
        action.stringValue = actionText
        action.textColor = highlightColor
        let s = action.intrinsicContentSize
        end -= 4 + s.width
        action.frame = CGRect(x: end, y: (height - s.height) / 2, width: s.width, height: s.height)
        end -= 15
      } else if let time = option.rightText {
        right.stringValue = time
        let s = right.intrinsicContentSize
        end -= s.width
        right.frame = CGRect(x: end, y: (height - s.height) / 2, width: s.width, height: s.height)
        end -= 12
      } else {
        end -= 12
      }
      // Two lines, 2 pt apart, centred.
      title.stringValue = option.title
      title.textColor = .labelColor
      let ts = title.intrinsicContentSize
      passage.attributedStringValue = Self.marked(option.passage ?? "", query: model.searchText)
      let ps = passage.intrinsicContentSize
      let block = ts.height + 2 + ps.height
      let top = (height - block) / 2
      let room = max(0, end - x)
      let titleWidth = min(ts.width, room + 4)
      title.frame = CGRect(x: x - 2, y: top, width: titleWidth, height: ts.height)
      if let s = option.subtitle, !s.isEmpty {
        site.isHidden = false
        site.stringValue = "– \(s)"
        let ss = site.intrinsicContentSize
        let sx = title.frame.maxX - 2 + 5 - 2
        site.frame = CGRect(x: sx, y: top, width: max(0, min(ss.width, end - sx + 2)), height: ss.height)
      } else {
        site.isHidden = true
      }
      passage.frame = CGRect(x: x - 2, y: top + ts.height + 2, width: min(ps.width, room + 4), height: ps.height)
      setAccessibilityElement(true)
      setAccessibilityLabel("\(option.title), \(option.passage ?? "")")
      E2EViewFramesTwin.tag(self, "lazySearch.passage.\(option.url?.absoluteString ?? option.id)")
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { owner?.hovered(index) }
    override func mouseMoved(with event: NSEvent) { owner?.hovered(index) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      guard let option, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      owner?.clicked(index, option: option)
    }
  }

  /// The highlighted row's secondary action (`LazySearchRow.secondaryPill`): its words (body medium) and ⌘↩ (body
  /// semibold, 1 pt apart, 16 pt tall), 4 pt apart, 10 pt in and 6 above and below, on the highlight colour at 10 %
  /// (50 % while it's the chosen action, its ink then primary, else secondary), r5. The pointer on it chooses it.
  final class SecondaryPill: NSView {
    private let model: LazySearchModel
    private weak var owner: TwinLazySearch?
    private let label = TwinLabel(labelWithString: "")
    private let command = TwinStillLayer()
    private let ret = TwinStillLayer()
    private var tracking: NSTrackingArea?

    init(model: LazySearchModel, owner: TwinLazySearch?) {
      self.model = model
      self.owner = owner
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 5
      layer?.cornerCurve = .continuous
      label.font = .systemFont(ofSize: 13, weight: .medium)
      addSubview(label)
      for l in [command, ret] {
        l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(l)
      }
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var symbolsWidth: CGFloat = 0

    override var fittingSize: NSSize {
      let s = label.intrinsicContentSize
      return NSSize(width: 10 + (s.width - 4) + 4 + symbolsWidth + 10, height: 16 + 12)
    }

    func show(_ secondary: LazySearchSecondaryAction, selected: Bool, tint: NSColor, appearance: NSAppearance, scale: CGFloat) {
      let text = model.secondaryText(secondary)
      label.stringValue = text
      let ink: NSColor = selected ? .labelColor : .secondaryLabelColor
      label.textColor = ink
      layer?.backgroundColor = tint.opacity(selected ? 0.5 : 0.1).cgColor(in: appearance)
      var width: CGFloat = 0
      for (l, name) in [(command, "command"), (ret, "return")] {
        guard let image = TwinSymbols.image(name, pointSize: 13, weight: .semibold, color: ink, appearance: appearance, scale: scale) else { continue }
        l.contents = image.image
        l.contentsScale = image.scale
        l.bounds = CGRect(origin: .zero, size: image.size)
        width += image.size.width + (width > 0 ? 1 : 0)
      }
      symbolsWidth = width
      setAccessibilityLabel("\(text), Command Return")
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let s = label.intrinsicContentSize
      label.frame = CGRect(x: 10 - 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
      var x = label.frame.maxX - 2 + 4
      for l in [command, ret] {
        l.position = CGPoint(x: x + l.bounds.width / 2, y: bounds.height / 2)
        x += l.bounds.width + 1
      }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { model.manualUseSecondaryAction = true }
    override func mouseExited(with event: NSEvent) { model.manualUseSecondaryAction = false }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil { model.manualUseSecondaryAction = false }
    }
    override var isHidden: Bool {
      didSet {
        if isHidden && !oldValue { model.manualUseSecondaryAction = false }
      }
    }
  }

  /// "⌥ Replace" / "⇧ Split Screen" (`ModifierChip`): body medium, kerned 0.3, 4 + 2 pt above and below and 6 + 2 pt each
  /// side, r6; its colour at 100 % locked and pressed, 80 % locked, 35 % pressed, 25 % hovered; the ink readable on it;
  /// 97 % while pressed; fastSnap between.
  final class ModifierChipView: NSView {
    private let model: LazySearchModel
    private var modifier: LazySearchModifiers = []
    private let label = TwinLabel(labelWithString: "")
    private var hovered = false
    private var tracking: NSTrackingArea?
    private var state: (locked: Bool, pressed: Bool) = (false, false)

    init(model: LazySearchModel) {
      self.model = model
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 6
      layer?.cornerCurve = .continuous
      label.font = .systemFont(ofSize: 13, weight: .medium)
      addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize {
      let s = label.intrinsicContentSize
      return NSSize(width: s.width - 4 + 16, height: s.height + 12)
    }

    func show(_ modifier: LazySearchModifiers, locked: Bool, pressed: Bool, palette: Palette?, appearance: NSAppearance) {
      let changed = modifier != self.modifier || locked != state.locked || pressed != state.pressed
      self.modifier = modifier
      state = (locked, pressed)
      let background = palette?.background ?? .staticBackground
      let color = modifier == .side ? (palette?.accentAlt ?? .accentSide) : (palette?.accentHereModifier ?? Swatch.pink)
      let opacity: CGFloat = locked && pressed ? 1 : locked ? 0.8 : pressed ? 0.35 : hovered ? 0.25 : 0
      let ink: NSColor
      if hovered || locked || pressed {
        let fill = color.opacity(opacity).flattened(over: background)
        ink = (locked ? background : color).readable(on: fill)
      } else {
        ink = .secondaryLabelColor
      }
      label.attributedStringValue = NSAttributedString(string: "\(modifier.symbol) \(modifier.shortText)", attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .medium), .kern: 0.3, .foregroundColor: ink,
      ])
      let animation = changed ? AnimationPolicy.app(.fastSnap) : nil
      TwinLayerMotion.replace(layer!, "backgroundColor", to: color.opacity(opacity).cgColor(in: appearance), animation: animation)
      TwinLayerMotion.replace(layer!, "transform.scale", to: pressed ? 0.97 : 0.9999, animation: animation)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let s = label.intrinsicContentSize
      label.frame = CGRect(x: 8 - 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; superview?.superview?.needsLayout = true }
    override func mouseExited(with event: NSEvent) { hovered = false; superview?.superview?.needsLayout = true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      model.toggleLock(modifier)
    }
  }
}

extension TwinLazySearch {
  fileprivate func clickedHistory(_ index: Int, option: LazySearchOption) { clicked(index, option: option) }

  /// A History (⌘Y) row (CommandBar/LazySearchHistoryViews.swift's `LazySearchHistoryRow`): 45 pt, the title, then the
  /// site (the full address, middle-cut, on the highlighted row), the time at the end in monospaced digits, or "Open ›"
  /// when highlighted. The highlighted row's icon is a box that picks the page; once one is picked every icon is (☐ / ☒).
  /// Highlighted on the hovered surface (r8), picked on the accent at 14 %. Removed, it slides out to the right its own
  /// width, fading to 30 % (Undo brings it back).
  final class HistoryRow: NSView {
    private weak var owner: TwinLazySearch?
    private var option: LazySearchOption?
    private var index = 0
    private let surface = TwinSurfaceLayer()
    private let picked = TwinStillLayer()
    private let content = NSView()
    private let icon = TwinStillLayer()
    private let box = TwinStillLayer()
    private let title = TwinLabel(labelWithString: "")
    private let site = TwinLabel(labelWithString: "")
    private let time = TwinLabel(labelWithString: "")
    private let action = TwinLabel(labelWithString: "")
    private let chevron = TwinStillLayer()
    private var surfaceKey = ""
    private var slidOut = false
    private var tracking: NSTrackingArea?

    init(owner: TwinLazySearch) {
      self.owner = owner
      super.init(frame: .zero)
      wantsLayer = true
      layerUsesCoreImageFilters = true
      content.wantsLayer = true
      addSubview(content)
      for l in [picked, surface] as [CALayer] { l.cornerRadius = 8; l.cornerCurve = .continuous; l.masksToBounds = true; content.layer?.addSublayer(l) }
      for l in [icon, box, chevron] { l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]; content.layer?.addSublayer(l) }
      for label in [title, site, time, action] {
        label.font = .systemFont(ofSize: 13)
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        content.addSubview(label)
      }
      time.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
      action.font = .systemFont(ofSize: 13, weight: .medium)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ option: LazySearchOption, index: Int, highlighted: Bool, highlightColor: NSColor, actionText: String, model: LazySearchModel,
              palette: Palette?, cache: CommandImageCache, appearance: NSAppearance, scale: CGFloat, slideMotion: Animation?) {
      self.option = option
      self.index = index
      let width = bounds.width, height = bounds.height
      content.frame = bounds
      let isPicked = model.isHistoryPicked(option)
      let picking = model.isPickingHistory
      let showsBox = picking || highlighted
      let pill = CGRect(x: 8, y: 0, width: width - 16, height: height)
      surface.frame = pill
      picked.frame = pill
      surface.isHidden = !highlighted
      picked.isHidden = highlighted || !isPicked
      picked.backgroundColor = (palette?.accent ?? .accentMain).opacity(0.14).cgColor(in: appearance)
      let key = "\(highlightColor.rgba(for: appearance))|\(appearance.name.rawValue)"
      if highlighted, key != surfaceKey {
        surfaceKey = key
        surface.show(TwinCommandSurfaces.hovered(tint: highlightColor, appearance: appearance))
      }
      // The icon, or the box in the favicon's 20 pt slot (the 25 pt box hangs over it).
      let slot = CGRect(x: 8 + 16, y: 0, width: 20, height: height)
      if showsBox, case .historyVisit = option.action,
         let image = TwinSymbols.image(isPicked ? "xmark.square.fill" : "square", pointSize: 13, weight: .bold,
                                       color: NSColor.labelColor.opacity(0.6), appearance: appearance, scale: scale) {
        icon.isHidden = true
        box.isHidden = false
        box.contents = image.image
        box.contentsScale = image.scale
        box.bounds = CGRect(origin: .zero, size: image.size)
        box.position = CGPoint(x: slot.midX, y: slot.midY)
        box.opacity = 0.85
      } else {
        box.isHidden = true
        let isIconLike = option.icon.isIconLike
        if let drawn = TwinIconGlyph.draw(option.icon, .init(color: nil, fontSize: 16, size: 20, height: isIconLike ? 17 : 20, imageCornerRadius: 3,
                                                             templateRendering: true, wantsAccent: palette?.setting == .magic),
                                          cache: cache, offline: model.isPrivate, appearance: appearance, scale: scale) {
          icon.isHidden = false
          icon.contents = drawn.image
          icon.contentsScale = scale
          icon.frame = drawn.frame.offsetBy(dx: slot.minX, dy: (height - (isIconLike ? 17 : 20)) / 2)
        } else {
          icon.isHidden = true
        }
      }
      var end = width - 8 - 16
      if highlighted && !picking {
        time.isHidden = true
        if let symbol = TwinSymbols.image("chevron.right", pointSize: 13, weight: .semibold, color: highlightColor, appearance: appearance, scale: scale) {
          chevron.isHidden = false
          chevron.contents = symbol.image
          chevron.contentsScale = symbol.scale
          end -= 16
          chevron.frame = CGRect(x: end + (16 - symbol.size.width) / 2, y: (height - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height)
        }
        action.isHidden = false
        action.stringValue = actionText
        action.textColor = highlightColor
        let s = action.intrinsicContentSize
        end -= 4 + s.width
        action.frame = CGRect(x: end, y: (height - s.height) / 2, width: s.width, height: s.height)
      } else {
        chevron.isHidden = true
        action.isHidden = true
        if let rightText = option.rightText {
          time.isHidden = false
          time.stringValue = rightText
          time.textColor = .secondaryLabelColor
          let s = time.intrinsicContentSize
          end -= s.width - 4
          time.frame = CGRect(x: end - 2, y: (height - s.height) / 2, width: s.width, height: s.height)
        } else {
          time.isHidden = true
        }
      }
      end -= 12
      // The title, then the site 6 pt after it (at least 140 pt highlighted, 70 otherwise).
      let x = slot.maxX + 12
      title.stringValue = option.title
      title.textColor = .labelColor
      let passage = option.id.hasPrefix(LazySearchModel.keptRowIDPrefix)
      let address: String = {
        guard let url = option.url else { return option.subtitle ?? "" }
        return url.absoluteString.strip(prefix: "http://").strip(prefix: "https://").strip(prefix: "www.")
      }()
      site.stringValue = highlighted && !passage ? address : option.subtitle ?? ""
      site.lineBreakMode = highlighted && !passage ? .byTruncatingMiddle : .byTruncatingTail
      site.textColor = .secondaryLabelColor
      let available = max(0, end - x)
      let siteMin: CGFloat = highlighted ? 140 : 70
      let ts = title.intrinsicContentSize, ss = site.intrinsicContentSize
      let titleWidth = min(ts.width - 4, max(0, available - siteMin - 6))
      title.frame = CGRect(x: x - 2, y: (height - ts.height) / 2, width: titleWidth + 4, height: ts.height)
      let siteX = x + titleWidth + 6
      let siteRoom = max(0, end - siteX)
      let siteWidth = max(min(siteMin, siteRoom), min(ss.width - 4, siteRoom))
      site.frame = CGRect(x: siteX - 2, y: (height - ss.height) / 2, width: siteWidth + 4, height: ss.height)
      // Slid out past the right edge (removed and going, or about to slide back in with Undo).
      let out = model.isHistorySlidOut(option)
      if out != slidOut {
        slidOut = out
        let shift: CGFloat = out ? width : 0
        TwinLayerMotion.replace(content.layer!, "transform.translation.x", to: shift, animation: slideMotion)
        TwinLayerMotion.replace(content.layer!, "opacity", to: out ? 0.3 : 1, animation: slideMotion)
      }
      setAccessibilityElement(true)
      setAccessibilityRole(.row)
      setAccessibilitySelected(isPicked)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { owner?.hovered(index) }
    override func mouseMoved(with event: NSEvent) { owner?.hovered(index) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      guard let option, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      // The box picks; anywhere else the row opens (or, once something is picked, picks: `pickOnClick`).
      let point = convert(event.locationInWindow, from: nil)
      if !box.isHidden, point.x < 8 + 16 + 25, case .historyVisit(let url) = option.action {
        owner?.model.toggleHistoryPick(url)
        return
      }
      owner?.clickedHistory(index, option: option)
    }
  }
}

extension TwinLazySearch {
  /// A text button (History's pick bar and footer): secondary, primary hovered, on a primary 8 % chip hovered (on `tint`
  /// at 12 %, 30 % hovered, when it has one), 5 pt corners.
  final class TextButton: NSView {
    var action: (() -> Void)?
    var title: String { didSet { label.stringValue = title } }
    private let label = TwinLabel(labelWithString: "")
    private var tint: NSColor?
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(title: String) {
      self.title = title
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 5
      layer?.cornerCurve = .continuous
      label.stringValue = title
      label.font = .systemFont(ofSize: 13, weight: .medium)
      addSubview(label)
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var fittingSize: NSSize {
      let s = label.intrinsicContentSize
      return NSSize(width: s.width - 4 + (tint != nil ? 20 : 12), height: s.height + (tint != nil ? 12 : 8))
    }

    func restyle(tint: NSColor?, appearance: NSAppearance) {
      self.tint = tint
      let fill = tint.map { $0.opacity(hovering ? 0.3 : 0.12) } ?? NSColor.labelColor.opacity(hovering ? 0.08 : 0)
      layer?.backgroundColor = fill.cgColor(in: appearance)
      label.textColor = hovering ? .labelColor : .secondaryLabelColor
      setAccessibilityLabel(title)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let s = label.intrinsicContentSize
      label.frame = CGRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; restyle(tint: tint, appearance: effectiveAppearance) }
    override func mouseExited(with event: NSEvent) { hovering = false; restyle(tint: tint, appearance: effectiveAppearance) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
  }
}
