import AppKit
import DewCore
import Observation
import QuartzCore

extension ImportSystem {
  /// Key colour of the browser's icon (Import/ImportSystem+SwiftUI.swift's `accent(for:)`, on NSColor; old
  /// `browserIconColor`), for the "Import from" button.
  func twinAccent(for browser: ImportBrowser) -> NSColor? {
    guard case .image(let url, _) = icon(for: browser) else { return nil }
    return commands.imageCache.accentColor(for: url)
  }
}

/// `.syncBrowserView` (Import/Views/SyncBrowserViews.swift's `SyncBrowserModalView`, in AppKit):
/// the import flow (`TwinMigrateBrowserView`) in the 548 pt panel, 20 pt in, on the Lazy Search glass from macOS 26 (r18,
/// its rim 1 pt in; the theme's background before), with the panel's 1 pt primary 5 % outline and its resting shadow.
/// Closing it tells the importer (`importViewDidClose`). As tall as what it shows: the modal layer reads `fittingSize`
/// and is told to lay out again when that changes.
@MainActor
final class TwinSyncBrowserModalView: NSView {
  /// The 18 pt of the app's other sheets (Settings, the dialogs).
  static let cornerRadius: CGFloat = 18
  static let width: CGFloat = 548

  private let app: AppState
  let importer: ImportSystem
  let flow: ImportFlow
  private var glass: TwinPanelGlass?
  private let solid = TwinSetupLayers.quiet(TwinStillLayer())
  private let outline = TwinSetupLayers.quiet(TwinStillShapeLayer())
  private let content: TwinMigrateBrowserView
  private var closed = false
  /// The height today's modal layer offers the panel (the window under its top), set by the modal layer before it asks
  /// for `fittingSize`; nil: as much as it likes.
  var offeredHeight: CGFloat? {
    // `.padding(.bottom, 24)` outside the panel (main's 58797ebce): in a short window the card stops 24 pt above the
    // window's bottom, the browser grid giving way (`TwinImportChooser`).
    didSet { content.offeredHeight = offeredHeight.map { $0 - 40 - 24 } }
  }
  /// The theme's colours (the port rule: read by `paletteObservation`, not in `layout()`).
  private var colors: TwinPaletteColors
  private var paletteObservation: TwinObservation?

  init(app: AppState, importer: ImportSystem, flow: ImportFlow) {
    self.app = app
    self.importer = importer
    self.flow = flow
    content = TwinMigrateBrowserView(app: app, importer: importer, flow: flow)
    colors = TwinPaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    // `panelOverlay`'s resting shadow: grey 3 % (r3, 1 pt down).
    layer?.shadowColor = NSColor(white: 0.1, alpha: 1).cgColor
    layer?.shadowOpacity = 0.03
    layer?.shadowRadius = 3
    layer?.shadowOffset = TwinShadow.offset(down: 1, for: layer)
    if LiquidGlass.isAvailable {
      let glass = TwinPanelGlass(app: app)
      glass.cornerRadius = Self.cornerRadius
      glass.rimInset = 1
      addSubview(glass)
      self.glass = glass
    } else {
      solid.cornerRadius = Self.cornerRadius
      solid.cornerCurve = .continuous
      layer?.addSublayer(solid)
    }
    content.heightChanged = { [weak self] in self?.relayOut() }
    addSubview(content)
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.zPosition = 5
    layer?.addSublayer(outline)
    setAccessibilityIdentifier("import.modal")
    E2EViewFramesTwin.tag(self, "import.sheet")
    paletteObservation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.needsLayout = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// `.onDisappear`.
  override func removeFromSuperview() {
    if !closed {
      closed = true
      content.dismantle()
      importer.importViewDidClose(flow)
    }
    super.removeFromSuperview()
  }


  /// As wide as what it shows and 20 pt each side, as today's panel hugs `MigrateBrowserView` (`.frame(maxWidth: 385)` on
  /// Import from {Browser}, its progress and its end; the grid and the extensions' list at 548). The modal layer sizes
  /// it by this width. Import from Safari's panel was 548 pt wide here, today's 425.
  private var targetWidth: CGFloat {
    switch flow.stage {
    case .confirm, .importing, .finished: return 385 + 40
    default: return Self.width
    }
  }

  override var fittingSize: NSSize {
    NSSize(width: targetWidth, height: ceil(content.height(width: targetWidth - 40) + 40))
  }

  private func relayOut() {
    needsLayout = true
    superview?.needsLayout = true
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let panel = bounds
    glass?.frame = panel
    solid.frame = panel
    solid.backgroundColor = colors.background.cgColor(in: appearance)
    // `.smoothCornerRadius(18, insetBy: 1)` with the outline `RoundedRectangle(18).inset(by: 0.5).stroke(primary 5 %)`.
    outline.frame = bounds
    outline.path = TwinShapes.continuous(panel.insetBy(dx: 0.5, dy: 0.5), radius: Self.cornerRadius - 0.5)
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
    layer?.shadowPath = TwinShapes.continuous(panel, radius: Self.cornerRadius)
    content.frame = panel.insetBy(dx: 20, dy: 20)
  }
}

/// The import flow (SyncBrowserViews.swift's `MigrateBrowserView`, in AppKit): the browser grid,
/// then "Import from {Browser}" (with its options popover), then the extensions' offer. Also the setup's "Magic import"
/// page (`onSkip` shows "Maybe later"). Says what macOS will ask before it asks, shows the progress, and when something
/// was declined or stopped, says so with a way to retry or go on without it. The confirm stage is at most 385 pt wide,
/// centred; a change of stage cross-fades (ease in-out, 0.2 s). The progress bar is in the accent (`.tint`, drawn by the
/// twin: `TwinAccentProgressBar`).
@MainActor
final class TwinMigrateBrowserView: NSView, TwinListRow {
  enum Shown: Equatable { case chooser, confirm, extensions }

  /// The height the panel's inside is offered (`TwinSyncBrowserModalView.offeredHeight`, its 20 pt padding off).
  var offeredHeight: CGFloat? {
    didSet { if offeredHeight != oldValue { (stage as? TwinImportChooser)?.offeredHeight = offeredHeight } }
  }

  private let app: AppState
  let importer: ImportSystem
  let flow: ImportFlow
  /// Setup: "Maybe later" / "Later" skip the step. Nil in the modal ("Later" closes it).
  let onSkip: (() -> Void)?
  /// What it shows got taller or shorter.
  var heightChanged: (() -> Void)?
  private var shown: Shown?
  private var stage: TwinImportStage?
  /// The stage last shown (`.animationWrapper(…, value: flow.stage)`'s value).
  private var lastStage: ImportFlow.Stage?
  private var observation: TwinObservation?

  init(app: AppState, importer: ImportSystem, flow: ImportFlow, onSkip: (() -> Void)? = nil) {
    self.app = app
    self.importer = importer
    self.flow = flow
    self.onSkip = onSkip
    super.init(frame: .zero)
    wantsLayer = true
    observation = TwinObservation(read: { [weak self] in self?.readState() }, changed: { [weak self] in self?.update(motion: $0) })
    update(motion: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func dismantle() {
    observation?.cancel()
    stage?.dismantle()
  }

  /// What the body reads.
  private func readState() {
    _ = flow.stage
    _ = flow.browsers
    _ = flow.browser
    // The browser's key colour, which the image cache works out after a moment (the start button's tint, as today's
    // `accent(for:)` read in the body): an early Import from Safari stayed in the theme's orange, today's turned blue.
    if let browser = flow.browser { _ = importer.twinAccent(for: browser) }
    _ = flow.presetTypes
    _ = flow.access
    _ = flow.problem
    _ = flow.progress
    _ = flow.scan
    _ = flow.kinds
    _ = flow.selectedTypes
    _ = flow.excludedProfiles // Import waits for a ticked profile (`nothingSelected`)
    _ = flow.twinShowsOptions
    _ = flow.mayNeedRelaunch
    _ = flow.keychainAllowed
    _ = flow.extensions
    _ = flow.profiles
    _ = flow.profile
    // The extensions' list follows their installs, and its folders' row their count.
    _ = flow.folderCount
    _ = flow.installer?.shown
    _ = flow.installer?.isFinished
    _ = app.palette.accent
    _ = app.palette.background
  }

  private var wanted: Shown {
    switch flow.stage {
    case .chooseBrowser: return .chooser
    // Main's redesign (d9b2829ed) added a Profiles step and dropped the extensions list: until the twin's sheet is
    // ported, Profiles shows the confirm step, whose profile list it already has.
    case .profiles, .confirm, .importing, .finished: return .confirm
    }
  }

  /// `motion`: the change's own animation (the transaction's). `.animationWrapper(.easeInOut(duration: 0.2), value:
  /// flow.stage)` takes over for every change made with a change of stage (the stage's own parts too: its new title,
  /// what's in the middle coming and going, the buttons going while it imports); other changes keep the change's own.
  private func update(motion changeMotion: Animation?) {
    let stageChanged = lastStage != nil && lastStage != flow.stage
    lastStage = flow.stage
    let motion = stageChanged ? AnimationPolicy.app(.easeInOut(duration: 0.2)) : changeMotion
    let want = wanted
    if want != shown {
      let old = stage
      shown = want
      let view: TwinImportStage
      switch want {
      case .chooser:
        let chooser = TwinImportChooser(app: app, importer: importer, flow: flow, onSkip: onSkip)
        chooser.offeredHeight = offeredHeight
        view = chooser
      case .confirm: view = TwinImportConfirm(app: app, importer: importer, flow: flow, onSkip: onSkip)
      case .extensions: view = TwinImportExtensionsListView(app: app, importer: importer, flow: flow)
      }
      addSubview(view)
      stage = view
      // The default transition, a cross-fade, on the stage's animation.
      if let layer = view.layer, motion != nil {
        layer.opacity = 0
        TwinLayerMotion.set(layer, "opacity", to: 1, animation: motion)
      }
      if let old {
        // The panel's own size eases to the new stage's in the modal layer.
        old.dismantle()
        if let motion, let layer = old.layer {
          TwinLayerMotion.set(layer, "opacity", to: 0, animation: motion)
          DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration) { old.removeFromSuperview() }
        } else {
          old.removeFromSuperview()
        }
      }
    } else {
      stage?.update(motion)
    }
    needsLayout = true
    heightChanged?()
  }

  private func stageWidth(_ width: CGFloat) -> CGFloat {
    shown == .confirm ? min(width, 385) : width
  }

  func height(width: CGFloat) -> CGFloat {
    stage?.height(width: stageWidth(width)) ?? 0
  }

  override func layout() {
    super.layout()
    guard let stage else { return }
    let w = stageWidth(bounds.width)
    stage.frame = CGRect(x: (bounds.width - w) / 2, y: 0, width: w, height: stage.height(width: w))
  }
}

/// One stage of the flow: built once, then updated.
@MainActor
class TwinImportStage: NSView, TwinListRow {
  /// Shows the flow's state now; `motion` is the change's animation (nil: at once).
  func update(_ motion: Animation? = nil) {}
  func dismantle() {}
  func height(width: CGFloat) -> CGFloat { 0 }
  override var isFlipped: Bool { true }
}

// MARK: - The browser grid

/// "Choose a browser to import from:" (16 pt medium, secondary, centred in a row of up to 35 pt; "Maybe later" at the
/// right in the setup), 20 pt over the grid: three columns at least 150 pt wide (8 pt apart, rows 10 pt apart, top-aligned, 1 pt in), a tile per
/// browser found on this Mac (else every one) and SigmaOS's data when there is some (its installed app's icon, else
/// Dew's copy: `legacySigmaOSIcon`). The grid scrolls under the title past 330 pt (two rows and most of a third, as the
/// report's lists; main's 58797ebce): in a short window it gives way first, down to one row (125 pt), the title staying.
@MainActor
final class TwinImportChooser: TwinImportStage {
  private let app: AppState
  private let importer: ImportSystem
  private let flow: ImportFlow
  private let header = TwinLabel(labelWithString: "Choose a browser to import from:")
  private let skip: TwinSimpleButton?
  private var tiles: [TwinPrefGridTile] = []
  private var builtKey = ""
  /// The grid's `ScrollView` and the tiles' flipped document.
  private let scroll = NSScrollView()
  private let grid = TwinFlippedView()

  init(app: AppState, importer: ImportSystem, flow: ImportFlow, onSkip: (() -> Void)?) {
    self.app = app
    self.importer = importer
    self.flow = flow
    skip = onSkip.map { TwinSimpleButton(title: "Maybe later", color: NSColor.secondaryLabelColor.opacity(0.7), action: $0) }
    super.init(frame: .zero)
    wantsLayer = true
    header.font = .systemFont(ofSize: 16, weight: .medium)
    header.textColor = .secondaryLabelColor
    addSubview(header)
    if let skip { addSubview(skip) }
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = grid
    addSubview(scroll)
    E2EViewFramesTwin.tag(header, "import.title")
    E2EViewFramesTwin.tag(scroll, "import.grid")
    E2EViewFramesTwin.tag(grid, "import.grid.tiles")
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// The browsers found on this Mac, else every one (nothing installed: the user may still have data elsewhere).
  private var options: [ImportBrowserOption] {
    flow.browsers.isEmpty
      ? importer.browsers(for: flow).map { ImportBrowserOption(browser: $0, isInstalled: false, hasData: false, isDefault: false) }
      : flow.browsers
  }

  private func tileText(_ option: ImportBrowserOption) -> String? {
    if let summary = option.summary, !summary.isEmpty { return summary }
    return option.permission == .fullDiskAccess ? "Needs your OK" : nil
  }

  override func update(_ motion: Animation? = nil) {
    let options = self.options
    let legacy = importer.importLegacySigmaOS != nil && flow.presetTypes == nil
    let key = options.map { "\($0.browser)|\(tileText($0) ?? "")|\(flow.browser == $0.browser)" }.joined(separator: ";")
      + "|\(legacy)|\(app.palette.accent.rgba(for: effectiveAppearance).hex)"
    guard key != builtKey else { return }
    builtKey = key
    for tile in tiles { tile.removeFromSuperview() }
    tiles = options.map { option in
      TwinPrefGridTile(app: app, icon: importer.icon(for: option.browser), title: option.browser.displayName, text: tileText(option),
                       textLines: 2, selected: flow.browser == option.browser, cache: importer.commands.imageCache) { [weak self] in
        guard let self else { return }
        self.importer.select(option.browser, in: self.flow)
      }
    }
    if legacy {
      tiles.append(TwinPrefGridTile(app: app, icon: importer.legacySigmaOSIcon(), title: "SigmaOS", text: nil, textLines: 2, selected: false,
                                    cache: importer.commands.imageCache) { [weak self] in self?.importer.importLegacy() })
    }
    for (tile, id) in zip(tiles, options.map { "import.tile.\($0.browser.rawValue)" } + ["import.tile.sigmaos"]) {
      E2EViewFramesTwin.tag(tile, id)
      grid.addSubview(tile)
    }
    needsLayout = true
  }

  /// The height the chooser is offered (the modal layer's room under the panel's top, the padding off); nil: all it likes.
  var offeredHeight: CGFloat? {
    didSet { if offeredHeight != oldValue { needsLayout = true } }
  }

  /// `.frame(maxHeight: 35)` on an HStack that starts with a `Color.clear` (it takes any height up to 35): 35 pt while the
  /// grid fits in what the modal offers, and giving way first when it doesn't, down to the title's own line (16 pt
  /// medium: 19 pt), the grid never shrinking (thirteen browsers in a 680 pt window, today's row 19 pt, the
  /// twin's 35 put the grid 16 pt lower; three browsers fit, and both rows were 35).
  private func headerHeight(width: CGFloat) -> CGFloat {
    guard let offered = offeredHeight else { return 35 }
    let line = TwinTextLine.height(header.font ?? .systemFont(ofSize: 16, weight: .medium))
    // The grid gives way first (`layoutPriority(-1)`), down to its least; then the title's row.
    return min(35, max(line, offered - 20 - gridRange.min))
  }

  /// The grid's tiles' height with every row showing, by today's count (tiles of 123 and 10 between, 1 above and below).
  private var gridHeight: CGFloat {
    let rows = (tiles.count + 2) / 3
    return CGFloat(rows) * 133 - 10 + 2
  }

  /// `.frame(minHeight: min(gridHeight, 125), maxHeight: min(gridHeight, 330))`.
  private var gridRange: (min: CGFloat, max: CGFloat) { (min(gridHeight, 125), min(gridHeight, 330)) }

  /// The grid's height: as much of its range as the offered height leaves under the title.
  private func viewportHeight(width: CGFloat) -> CGFloat {
    let range = gridRange
    guard let offered = offeredHeight else { return range.max }
    return min(range.max, max(range.min, offered - headerHeight(width: width) - 20))
  }

  /// The tiles' own height, all rows.
  private func contentHeight(_ width: CGFloat) -> CGFloat {
    let rows = rowHeights(width)
    return rows.reduce(0, +) + CGFloat(max(rows.count - 1, 0)) * 10 + 2
  }

  private func columnWidth(_ width: CGFloat) -> CGFloat { max(150, (width - 2 - 16) / 3) }

  private func rowHeights(_ width: CGFloat) -> [CGFloat] {
    let w = columnWidth(width)
    return stride(from: 0, to: tiles.count, by: 3).map { start in
      tiles[start..<min(start + 3, tiles.count)].map { $0.height(width: w) }.max() ?? 0
    }
  }

  override func height(width: CGFloat) -> CGFloat {
    headerHeight(width: width) + 20 + viewportHeight(width: width)
  }

  override func layout() {
    super.layout()
    let width = bounds.width
    let hh = headerHeight(width: width)
    let hs = header.intrinsicContentSize
    header.frame = CGRect(x: (width - hs.width) / 2, y: (hh - hs.height) / 2, width: hs.width, height: hs.height)
    if let skip {
      let s = skip.naturalSize
      skip.frame = CGRect(x: width - s.width, y: (hh - s.height) / 2, width: s.width, height: s.height)
    }
    let w = columnWidth(width)
    let rows = rowHeights(width)
    scroll.frame = CGRect(x: 0, y: hh + 20, width: width, height: viewportHeight(width: width))
    grid.frame = CGRect(x: 0, y: 0, width: width, height: max(contentHeight(width), scroll.frame.height))
    var y: CGFloat = 1
    for (r, rowHeight) in rows.enumerated() {
      for c in 0..<3 {
        let k = r * 3 + c
        guard k < tiles.count else { break }
        let tile = tiles[k]
        tile.frame = CGRect(x: 1 + CGFloat(c) * (w + 8), y: y, width: w, height: tile.height(width: w))
      }
      y += rowHeight + 10
    }
  }
}

/// A grid tile (DewCore/UI/Preferences/PreferenceComponents.swift's `PrefGridTile`, in AppKit):
/// its icon (28 pt, glyphs at their own size, images 28 × 28 r3; Safari's turned a quarter left), its title (14 pt medium)
/// and its text (light, secondary), centred, 8 pt apart, 10 pt in and 15 pt above and below, on the theme's background at
/// 70 % with the accent at 40 % when chosen (20 % while hovered), r10.
///
/// Not built yet: the "?" help icon's tooltip (no import tile has one) (`TwinStub`).
@MainActor
final class TwinPrefGridTile: NSView {
  private let app: AppState
  private let iconSpec: IconSpec
  private let selected: Bool
  private let cache: CommandImageCache?
  private let action: () -> Void
  private let tint = TwinStillLayer()
  private let icon = TwinStillLayer()
  private let title = NSTextField(wrappingLabelWithString: "")
  private let text = NSTextField(wrappingLabelWithString: "")
  private let hasText: Bool
  /// Set (the import picker's 2): every tile the same size whatever its text, as today's `PrefGridTile(textLines:)`: the
  /// title on one line, the text this many (kept free when there is none, longer text ending in "…").
  private let textLines: Int?
  private var hovering = false
  private var tracking: NSTrackingArea?
  /// Where the pointer was as the tile came into its window, until it moves: the enter AppKit sends a tracking area made
  /// under a still pointer isn't a hover. Today's `.cmdHover` lights a tile only once the pointer moves onto it (the picker's tiles are made under the pointer resting mid-window, and Chrome's came up lit).
  private var arrivedUnder: NSPoint?
  /// The theme's colours (the port rule: read by `paletteObservation`, not in `layout()`).
  private var colors: TwinPaletteColors
  private var paletteObservation: TwinObservation?

  init(app: AppState, icon: IconSpec, title: String, text: String?, textLines: Int? = nil, selected: Bool, cache: CommandImageCache?,
       action: @escaping () -> Void) {
    self.app = app
    iconSpec = icon
    self.selected = selected
    self.cache = cache
    self.action = action
    self.textLines = textLines
    hasText = textLines != nil || !(text ?? "").isEmpty
    colors = TwinPaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 10
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    tint.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
    layer?.addSublayer(tint)
    self.icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
    layer?.addSublayer(self.icon)
    self.title.stringValue = title
    self.title.font = .systemFont(ofSize: 14, weight: .medium)
    self.title.alignment = .center
    self.title.textColor = .labelColor
    self.title.isSelectable = false
    addSubview(self.title)
    self.text.stringValue = text ?? ""
    self.text.font = .systemFont(ofSize: 13, weight: .light)
    self.text.alignment = .center
    self.text.textColor = .secondaryLabelColor
    self.text.isSelectable = false
    self.text.isHidden = !hasText
    if let textLines {
      self.title.maximumNumberOfLines = 1
      self.title.lineBreakMode = .byTruncatingTail
      self.title.cell?.truncatesLastVisibleLine = true
      self.text.maximumNumberOfLines = textLines
      // Wrapped, "…" at the end of the last line (`lineLimit(textLines)`): `.byTruncatingTail` on a field keeps it to one
      // line, which cut "2 spaces · 7 pinned · 4 favorites" after its first line.
      self.text.lineBreakMode = .byWordWrapping
      self.text.cell?.truncatesLastVisibleLine = true
    }
    addSubview(self.text)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(title)
    if selected { setAccessibilitySelected(true) }
    TwinPointer.button(self)
    paletteObservation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.needsLayout = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat {
    let inner = width - 20
    return 15 + 28 + 8 + titleHeight(inner) + (hasText ? 8 + textHeight(inner) : 0) + 15
  }

  /// A line of `field`'s font (SwiftUI's `lineLimit(_, reservesSpace: true)` keeps whole lines).
  private static func lineHeight(_ field: NSTextField) -> CGFloat {
    ceil(NSLayoutManager().defaultLineHeight(for: field.font ?? .systemFont(ofSize: 13)))
  }

  private func titleHeight(_ inner: CGFloat) -> CGFloat {
    textLines == nil ? TwinPermissionGuideContent.height(title, width: inner) : Self.lineHeight(title)
  }

  private func textHeight(_ inner: CGFloat) -> CGFloat {
    textLines.map { CGFloat($0) * Self.lineHeight(text) } ?? TwinPermissionGuideContent.height(text, width: inner)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    layer?.backgroundColor = colors.background.opacity(0.7).cgColor(in: appearance)
    tint.frame = bounds
    tint.backgroundColor = colors.accent.opacity(selected ? 0.4 : hovering ? 0.2 : 0).cgColor(in: appearance)
    let box = CGRect(x: (bounds.width - 28) / 2, y: 15, width: 28, height: 28)
    icon.setAffineTransform(.identity)
    if let drawn = TwinIconGlyph.draw(iconSpec, .init(color: nil, fontSize: 28, size: 28, height: 28, imageCornerRadius: 3),
                                      cache: cache, offline: false, appearance: appearance, scale: scale) {
      drawn.apply(to: icon)
      icon.contentsScale = scale
      icon.frame = drawn.frame.offsetBy(dx: box.minX, dy: box.minY)
    }
    // `.rotationEffect(.degrees(-90))`: a quarter turn left (y grows downward here, so left is a negative angle).
    if iconSpec == .symbol("safari") { icon.setAffineTransform(CGAffineTransform(rotationAngle: -.pi / 2)) }
    let inner = bounds.width - 20
    var y = box.maxY + 8
    let th = titleHeight(inner)
    title.frame = CGRect(x: 10 - 2, y: y, width: inner + 4, height: th)
    y += th
    if hasText {
      y += 8
      let xh = textHeight(inner)
      text.frame = CGRect(x: 10 - 2, y: y, width: inner + 4, height: xh)
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // `.cmdHover`'s `.onDisappear { action(false) }`.
    if window == nil, hovering { hovering = false }
    arrivedUnder = window == nil ? nil : NSEvent.mouseLocation
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) {
    if let at = arrivedUnder, NSEvent.mouseLocation == at { return }
    arrivedUnder = nil
    hovering = true
    needsLayout = true
  }
  // Pointer action: none — the hover look (the pointer moving on a tile it rested on as the tile came)
  override func mouseMoved(with event: NSEvent) {
    guard !hovering, arrivedUnder.map({ NSEvent.mouseLocation != $0 }) ?? true else { return }
    arrivedUnder = nil
    hovering = true
    needsLayout = true
  }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { arrivedUnder = nil; hovering = false; needsLayout = true }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
  }
}

// MARK: - Import from {Browser}

/// "Import from {Browser}" (`MigrateBrowserView.confirm`), 10 pt between its parts: the big button (the browser's icon,
/// 28 pt in a 45 pt white 80 % tile (r10), 15 pt, its title (title 2 semibold) and what will come in, one line; on the
/// browser's icon colour, else the accent, as `.simple`; 8 pt in and 20 more at the right) with the options button at
/// its right (`slider.horizontal.3` turned a quarter, 20 pt semibold, 13 pt from the edge, 60 % while hovered or open;
/// its popover to the right), the two clipped to r10; then the progress, the problem and what to do, what Dew is
/// waiting for, or the heads-up of what macOS will ask; then "Other browsers" and "Later" side by side (not while it
/// imports).
@MainActor
final class TwinImportConfirm: TwinImportStage, NSPopoverDelegate {
  private let app: AppState
  private let importer: ImportSystem
  private let flow: ImportFlow
  private let onSkip: (() -> Void)?
  private let clip = NSView()
  private let start: TwinImportStartButton
  private let options = TwinImportOptionsButton()
  private var optionsTip: TwinToolTip?
  private var middle: NSView & TwinGuidePiece = TwinImportColumn([], spacing: 0)
  private var middleKey = "-"
  private var bottom: TwinImportButtonRow?
  private var popover: DewPopover?
  private var optionsView: TwinImportOptionsView?
  /// The change's animation while `update` lays its parts out (the stage's 0.2 s ease with a change of stage).
  private var layoutMotion: Animation?
  /// Parts just put in: they come in where they belong, fading in (not sliding from nowhere).
  private var inserted: Set<ObjectIdentifier> = []
  /// Parts fading out (`.transition(.opacity)` removals), which take no clicks while they go.
  private var goingOut = Set<ObjectIdentifier>()

  private var secondaryButtonColor: NSColor { NSColor.secondaryLabelColor.opacity(0.4) }

  init(app: AppState, importer: ImportSystem, flow: ImportFlow, onSkip: (() -> Void)?) {
    self.app = app
    self.importer = importer
    self.flow = flow
    self.onSkip = onSkip
    start = TwinImportStartButton(app: app, cache: importer.commands.imageCache)
    super.init(frame: .zero)
    wantsLayer = true
    clip.wantsLayer = true
    clip.layer?.cornerRadius = 10
    clip.layer?.cornerCurve = .continuous
    clip.layer?.masksToBounds = true
    addSubview(clip)
    start.action = { [weak self] in
      guard let self else { return }
      self.importer.startImport(self.flow)
    }
    start.setAccessibilityIdentifier("import.start")
    clip.addSubview(start)
    options.action = { [weak self] in self?.flow.twinShowsOptions = true }
    options.setAccessibilityLabel("Import options")
    clip.addSubview(options)
    optionsTip = TwinToolTip(on: options, app: app) { [DewToolTip("Import options")] }
    addSubview(middle)
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func dismantle() { closePopover() }

  private var importing: Bool { flow.stage == .importing }
  private var busy: Bool { importing || flow.access == .checking || flow.access == .authorizingFolder }

  override func update(_ motion: Animation? = nil) {
    let browser = flow.browser ?? .chrome
    let hasData = importer.hasData(browser)
    start.show(icon: importer.icon(for: browser),
               title: importing ? "Importing from \(browser.displayName)…" : "Import from \(browser.displayName)",
               subtitle: hasData ? subtitle(browser) : "No \(browser.displayName) data found on this Mac",
               color: importer.twinAccent(for: browser) ?? app.palette.accent, motion: motion)
    start.setEnabled(!(busy || !hasData || flow.nothingSelected), motion: motion)
    options.setEnabled(!busy, motion: motion)
    options.open = flow.twinShowsOptions
    // The part in the middle, built again when what it says changes (each `if` branch is its own view: on the change's
    // animation the old one fades out and the new one in, SwiftUI's default `.opacity` transition).
    let key = middleSignature(browser, hasData: hasData)
    if key != middleKey {
      middleKey = key
      fadeOut(middle, motion: motion)
      middle = makeMiddle(browser, hasData: hasData)
      addSubview(middle)
      fadeIn(middle, motion: motion)
    }
    if importing {
      if let bottom { fadeOut(bottom, motion: motion) }
      bottom = nil
    } else if bottom == nil {
      let other = TwinSimpleButton(title: "Other browsers", color: secondaryButtonColor, ink: .secondaryLabelColor, fills: true) { [weak self] in
        guard let self else { return }
        self.importer.chooseOtherBrowser(self.flow)
      }
      let later = TwinSimpleButton(title: "Later", color: secondaryButtonColor, ink: .secondaryLabelColor, fills: true) { [weak self] in
        guard let self else { return }
        // Main's flow (a50b60fbc..) keeps the sheet up once the import is over, for its "All moved in" Done: here that
        // button ends it the same way (the result toast, extensions still adding), until the sheet's port.
        if self.flow.stage == .finished, self.onSkip == nil { self.importer.finishImport(self.flow); return }
        if let onSkip = self.onSkip { onSkip() } else { self.importer.dismiss() }
      }
      let row = TwinImportButtonRow([other, later], spacing: 10, equal: true)
      addSubview(row)
      bottom = row
      fadeIn(row, motion: motion)
    }
    syncPopover()
    // What stays moves to its new place on the change's animation.
    layoutMotion = motion
    needsLayout = true
    layoutSubtreeIfNeeded()
    layoutMotion = nil
  }

  /// A part coming in (`.transition(.opacity)`): at its place at once, fading in on `motion`.
  private func fadeIn(_ view: NSView, motion: Animation?) {
    inserted.insert(ObjectIdentifier(view))
    guard let motion, AnimationPolicy.app.enabled else { return }
    view.wantsLayer = true
    guard let layer = view.layer else { return }
    layer.opacity = 0
    TwinLayerMotion.set(layer, "opacity", to: 1, animation: motion)
  }

  /// A part going (`.transition(.opacity)`): it stays where it was, fading out on `motion`, then goes.
  private func fadeOut(_ view: NSView, motion: Animation?) {
    inserted.remove(ObjectIdentifier(view))
    guard let motion, AnimationPolicy.app.enabled, let layer = view.layer else {
      view.removeFromSuperview()
      return
    }
    let id = ObjectIdentifier(view)
    goingOut.insert(id)
    TwinLayerMotion.set(layer, "opacity", to: 0, animation: motion)
    DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration) { [weak self, weak view] in
      self?.goingOut.remove(id)
      view?.removeFromSuperview()
    }
  }

  /// SwiftUI takes no clicks on a part on its way out: a click there lands on what's under it (a part laid out in its
  /// place, or the panel).
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    guard let hit, let part = twinChild(holding: hit), goingOut.contains(ObjectIdentifier(part)) else { return hit }
    return twinHitSubviews(point, skipping: { self.goingOut.contains(ObjectIdentifier($0)) }) ?? self
  }

  /// Puts a part at its place: a part just put in at once, the others on the change's animation.
  private func place(_ view: NSView, _ frame: CGRect) {
    if inserted.remove(ObjectIdentifier(view)) != nil {
      view.frame = frame
    } else {
      TwinLayerMotion.set(view, frame: frame, animation: layoutMotion)
    }
  }

  /// What will come in: Arc "2 spaces · 7 pinned · 6 favorites", else the kinds picked ("Logins, passwords and history").
  private func subtitle(_ browser: ImportBrowser) -> String {
    if flow.problem == nil, let summary = flow.scan?.summary, browser.importsSpaces, !summary.isEmpty { return summary }
    let names = flow.kinds.filter { flow.selectedTypes.contains($0.type) && $0.count != 0 }.map { $0.title.lowercased() }
    guard let first = names.first else { return "Nothing selected" }
    return ListFormatter.localizedString(byJoining: [first.prefix(1).uppercased() + first.dropFirst()] + names.dropFirst())
  }

  private func middleSignature(_ browser: ImportBrowser, hasData: Bool) -> String {
    [String(describing: flow.stage), String(describing: flow.progress), String(describing: flow.problem), String(describing: flow.access),
     "\(hasData)", "\(flow.mayNeedRelaunch)", "\(flow.upcomingPrompts)", "\(browser)", app.palette.accent.rgba(for: effectiveAppearance).hex]
      .joined(separator: "|")
  }

  private func makeMiddle(_ browser: ImportBrowser, hasData: Bool) -> NSView & TwinGuidePiece {
    if importing { return progress() }
    if let problem = flow.problem { return problemView(problem) }
    switch flow.access {
    case .waitingForFullDiskAccess: return waitingForFullDiskAccess()
    case .waitingForBrowserData: return waitingForBrowserData(browser)
    case .authorizingFolder: return note("Choose **Authorize** in the window that opened.")
    case .checking: return note("Checking that macOS lets Dew see \(browser.appName)'s data…")
    default: return hasData ? headsUp(browser) : TwinImportColumn([], spacing: 0)
    }
  }

  // MARK: The parts in the middle

  private func text(_ markdown: String, alignment: NSTextAlignment) -> TwinGuideNote {
    TwinGuideNote(TwinPermissionGuideContent.markdown(markdown, size: 13, color: .secondaryLabelColor, alignment: alignment))
  }

  /// `note(_:)`: secondary, centred, 5 pt under it.
  private func note(_ markdown: String) -> TwinImportColumn {
    TwinImportColumn([text(markdown, alignment: .center)], spacing: 0, bottom: 5)
  }

  private func simple(_ title: String, primary: Bool, action: @escaping () -> Void) -> TwinSimpleButton {
    TwinSimpleButton(title: title, color: primary ? app.palette.accent : secondaryButtonColor, slim: true, action: action)
  }

  /// Before the import: what macOS will ask, so its prompts aren't a surprise.
  private func headsUp(_ browser: ImportBrowser) -> NSView & TwinGuidePiece {
    let prompts = flow.upcomingPrompts
    guard !prompts.isEmpty else { return TwinImportColumn([], spacing: 0) }
    var lines: [TwinGuidePiece] = prompts.enumerated().map { index, prompt in
      text(headsUpText(prompt, browser: browser, first: index == 0), alignment: .left)
    }
    lines.append(text("Everything stays on your Mac.", alignment: .left))
    return TwinImportColumn(lines, spacing: 5, alignment: .leading, bottom: 5)
  }

  private func headsUpText(_ prompt: ImportPermission, browser: ImportBrowser, first: Bool) -> String {
    switch prompt {
    case .fullDiskAccess:
      return "Choose **Authorize** in the window that opens, so Dew can read Safari."
    case .browserData:
      return "macOS keeps \(browser.appName)'s data from other apps. Choose **Authorize** in the window that opens, so Dew can read it."
    case .keychain:
      return "\(first ? "macOS" : "Then macOS") will ask for your Mac password to unlock \(browser.displayName)'s saved logins: enter it and choose **Allow**."
    }
  }

  private func progress() -> NSView & TwinGuidePiece {
    let bar = TwinImportProgressBar(fraction: flow.progress?.fraction ?? 0, accent: app.palette.accent)
    let stopping = flow.progress?.cancelling == true
    let stop = TwinSimpleButton(title: stopping ? "Stopping…" : "Stop import", color: secondaryButtonColor) { [weak self] in
      guard let self else { return }
      self.importer.cancelImport(self.flow)
    }
    stop.isEnabledButton = !stopping
    return TwinImportColumn([bar, text(progressText, alignment: .left), TwinImportButtonRow([stop], spacing: 0)], spacing: 8, alignment: .leading, bottom: 5)
  }

  private var progressText: String {
    let browser = flow.browser?.displayName ?? "your browser"
    guard let progress = flow.progress else { return "" }
    switch progress.phase {
    case .waitingForKeychain:
      return "Enter your Mac password in the Keychain prompt to bring \(browser)'s logins, then choose **Allow**."
    case .saving:
      return "Saving to Dew…"
    case .reading:
      guard let current = progress.current else { return "Starting…" }
      return "Importing your \(current.title(for: flow.browser ?? .chrome).lowercased())…"
    }
  }

  private func waitingForFullDiskAccess() -> NSView & TwinGuidePiece {
    var buttons = [simple("Open System Settings", primary: true) { [weak self] in self?.importer.openSettings(for: .fullDiskAccess) }]
    if flow.mayNeedRelaunch {
      buttons.append(simple("Turned it on? Quit & Reopen", primary: false) { [weak self] in
        guard let self else { return }
        self.importer.relaunchToContinue(self.flow)
      })
    }
    return TwinImportColumn([
      note("Waiting for Full Disk Access: turn on **Dew** in the list System Settings opened. The import goes on by itself."),
      // macOS doesn't add an app to that list by itself: dragging the app in adds it (then its switch is turned on).
      TwinImportDragRow(app: app),
      TwinImportButtonRow(buttons, spacing: 8),
    ], spacing: 8, bottom: 5)
  }

  /// Waiting for the Files & Folders switch (`MigrateBrowserView.waitingTray`): the browser card's lower part, a lighter
  /// tint of its colour (13 %), with the step's own buttons (Open System Settings in the browser's tint). The guide strip
  /// over System Settings says which switch.
  private func waitingForBrowserData(_ browser: ImportBrowser) -> NSView & TwinGuidePiece {
    let tint = importer.twinAccent(for: browser) ?? app.palette.accent
    var buttons = [
      TwinSimpleButton(title: "Open System Settings", color: tint, slim: true) { [weak self] in self?.importer.openSettings(for: .browserData) },
      simple("Try again", primary: false) { [weak self] in
        guard let self else { return }
        let importer = self.importer, flow = self.flow
        importer.allowAccess(flow) { importer.startImport(flow) }
      },
    ]
    if flow.mayNeedRelaunch {
      buttons.append(simple("Turned it on? Quit & Reopen", primary: false) { [weak self] in
        guard let self else { return }
        self.importer.relaunchToContinue(self.flow)
      })
    }
    return TwinImportWaitingTray(text: "Dew needs access to **\(browser.appName)**'s data. Turn it on in System Settings.",
                                 row: TwinImportButtonRow(buttons, spacing: 8), tint: tint)
  }

  private func retryButton(_ problem: ImportProblem, primary: Bool) -> TwinSimpleButton? {
    guard problem.canRetry else { return nil }
    let button = simple("Try again", primary: primary) { [weak self] in
      guard let self else { return }
      self.importer.retryDeclined(self.flow)
    }
    button.setAccessibilityIdentifier("import.retry")
    return button
  }

  private func problemView(_ problem: ImportProblem) -> NSView & TwinGuidePiece {
    // Safari's folder panel closed: picking it again comes first, Full Disk Access is the way around it.
    let retryFirst = problem.kind == .folderNotAuthorized
    var buttons: [TwinSimpleButton] = []
    if retryFirst, let retry = retryButton(problem, primary: true) { buttons.append(retry) }
    if let permission = problem.settingsPermission {
      buttons.append(TwinSimpleButton(title: "Open System Settings", color: retryFirst ? secondaryButtonColor : app.palette.accent, slim: true) { [weak self] in
        guard let self else { return }
        if permission == .keychain { self.importer.openSettings(for: permission) } else { self.importer.allowInSettings(self.flow) }
      })
    }
    if !retryFirst, let retry = retryButton(problem, primary: problem.settingsPermission == nil) { buttons.append(retry) }
    if problem.canContinueWithout {
      let button = simple("Continue without", primary: false) { [weak self] in
        guard let self else { return }
        self.importer.finishWithoutDeclined(self.flow)
      }
      button.setAccessibilityIdentifier("import.continueWithout")
      buttons.append(button)
    }
    return TwinImportColumn([note(problem.message), TwinImportButtonRow(buttons, spacing: 8)], spacing: 8, bottom: 5)
  }

  // MARK: The options popover (`.popover(isPresented: $flow.twinShowsOptions, arrowEdge: .trailing)`)

  private func syncPopover() {
    if flow.twinShowsOptions {
      guard popover == nil, options.window != nil else {
        popover?.contentSize = optionsView?.fittingSize ?? .zero
        return
      }
      let view = TwinImportOptionsView(app: app, importer: importer, flow: flow)
      view.sizeChanged = { [weak self, weak view] in
        guard let view else { return }
        self?.popover?.contentSize = view.fittingSize
      }
      let controller = NSViewController()
      controller.view = view
      view.frame = CGRect(origin: .zero, size: view.fittingSize)
      let popover = DewPopover()
      popover.contentViewController = controller
      popover.contentSize = view.fittingSize
      popover.behavior = .transient
      popover.animates = app.preferences.enableAnimations
      popover.delegate = self
      self.popover = popover
      optionsView = view
      popover.show(relativeTo: options.bounds, of: options, preferredEdge: .maxX)
      // `popoverFill`: the theme's background past the popover's edges (unclipped, so the arrow is painted too).
      if let frameView = controller.view.superview {
        frameView.wantsLayer = true
        frameView.layer?.masksToBounds = false
      }
    } else {
      closePopover()
    }
  }

  private func closePopover() {
    guard let popover else { return }
    self.popover = nil
    optionsView?.dismantle()
    optionsView = nil
    popover.delegate = nil
    popover.performClose(nil)
  }

  func popoverDidClose(_ notification: Notification) {
    guard popover != nil else { return }
    popover = nil
    optionsView?.dismantle()
    optionsView = nil
    if flow.twinShowsOptions { flow.twinShowsOptions = false }
  }

  // MARK: Layout

  private var startHeight: CGFloat { start.naturalHeight }

  override func height(width: CGFloat) -> CGFloat {
    var h = startHeight
    let mh = middle.height(width: width)
    if mh > 0 { h += (middle is TwinImportWaitingTray ? 0 : 10) + mh }
    if let bottom { h += 10 + bottom.height(width: width - 3) }
    return h
  }

  override func layout() {
    super.layout()
    let width = bounds.width
    let sh = startHeight
    clip.frame = CGRect(x: 0, y: 0, width: width, height: sh)
    start.frame = clip.bounds
    // The options button: a 50 pt box at the right, its glyph 13 pt from the edge.
    options.frame = CGRect(x: width - 50, y: 0, width: 50 - 13, height: sh)
    var y = sh
    let mh = middle.height(width: width)
    // Waiting for the Files & Folders switch: the step is the card's lower part, right under it, the card's own bottom
    // corners square.
    let tray = middle is TwinImportWaitingTray
    clip.layer?.maskedCorners = tray ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
      : [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    if mh > 0 {
      if !tray { y += 10 }
      place(middle, CGRect(x: 0, y: y, width: width, height: mh))
      y += mh
    } else {
      place(middle, .zero)
    }
    if let bottom {
      y += 10
      // `.padding(.horizontal, 1.5)`.
      place(bottom, CGRect(x: 1.5, y: y, width: width - 3, height: bottom.height(width: width - 3)))
    }
  }
}

/// The big "Import from {Browser}" button's look (`.simple(color)` with its label).
@MainActor
final class TwinImportStartButton: TwinStandardButton {
  private let app: AppState
  private let cache: CommandImageCache?
  private let tile = TwinStillLayer()
  private let icon = TwinStillLayer()
  private let title = TwinLabel(labelWithString: "")
  private let subtitle = TwinLabel(labelWithString: "")
  private var iconSpec: IconSpec?
  private var tint: NSColor = .accentMain
  var isEnabledButton = true { didSet { applyEnabled() } }
  /// The change's animation while `setEnabled` runs.
  private var enabledMotion: Animation?

  /// `.disabled(_:)` on the change's animation: the half opacity eases (SwiftUI animates the style's opacity).
  func setEnabled(_ enabled: Bool, motion: Animation?) {
    guard enabled != isEnabledButton else { return }
    enabledMotion = motion
    isEnabledButton = enabled
    enabledMotion = nil
  }

  init(app: AppState, cache: CommandImageCache?) {
    self.app = app
    self.cache = cache
    super.init(frame: .zero)
    scaleAmount = 0.97
    tile.cornerRadius = 10
    tile.cornerCurve = .continuous
    tile.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
    icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    content.layer?.addSublayer(tile)
    content.layer?.addSublayer(icon)
    title.font = .systemFont(ofSize: 17, weight: .semibold)
    title.textColor = .labelColor
    title.lineBreakMode = .byTruncatingTail
    subtitle.font = .systemFont(ofSize: 13, weight: .medium)
    subtitle.textColor = .secondaryLabelColor
    subtitle.lineBreakMode = .byTruncatingTail
    subtitle.maximumNumberOfLines = 1
    content.addSubview(title)
    content.addSubview(subtitle)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func show(icon: IconSpec, title: String, subtitle: String, color: NSColor, motion: Animation? = nil) {
    iconSpec = icon
    // A text changed on an animation cross-fades (SwiftUI's default content transition for `Text`).
    if self.title.stringValue != title { TwinImportMotion.fadeText(self.title, motion: motion) }
    if self.subtitle.stringValue != subtitle { TwinImportMotion.fadeText(self.subtitle, motion: motion) }
    self.title.stringValue = title
    self.subtitle.stringValue = subtitle
    tint = color
    setAccessibilityLabel(title)
    applyEnabled()
    needsLayout = true
  }

  private func applyEnabled() {
    // `.simple(color)`: the colour at 30 %, 20 % hovered; disabled, at half opacity with no hover.
    color = tint.opacity(0.3)
    hoveredColor = isEnabledButton ? tint.opacity(0.2) : tint.opacity(0.3)
    isEnabled = isEnabledButton
    TwinImportMotion.setAlpha(self, isEnabledButton ? 1 : StandardButtonStyleOpacity.disabled, motion: enabledMotion)
  }

  override func hitTest(_ point: NSPoint) -> NSView? { isEnabledButton ? super.hitTest(point) : nil }

  /// 8 pt inside the style's 10 × 8: the 45 pt tile, 8 above and below.
  var naturalHeight: CGFloat { 8 + 8 + 45 + 8 + 8 }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let x: CGFloat = 10 + 8
    let tileFrame = CGRect(x: x, y: (bounds.height - 45) / 2, width: 45, height: 45)
    tile.frame = tileFrame
    tile.backgroundColor = NSColor.white.withAlphaComponent(0.8).cgColor
    if let iconSpec, let drawn = TwinIconGlyph.draw(iconSpec, .init(color: .labelColor, fontSize: 28, size: 32, height: 32), cache: cache,
                                                    offline: false, appearance: appearance, scale: scale) {
      drawn.apply(to: icon)
      icon.contentsScale = scale
      icon.frame = drawn.frame.offsetBy(dx: tileFrame.midX - 16, dy: tileFrame.midY - 16)
    }
    let textX = tileFrame.maxX + 15
    let textWidth = max(0, bounds.width - 10 - 8 - 20 - textX)
    let ts = title.intrinsicContentSize
    let ss = subtitle.intrinsicContentSize
    // SwiftUI's VStack puts 2 pt between the title and the subtitle (the twin's pair was 2 pt tighter, each line 1 pt off).
    let spacing: CGFloat = 2
    let top = (bounds.height - ts.height - spacing - ss.height) / 2
    // `content` (TwinStandardButton's) isn't flipped: y from the bottom, so the title stays over the subtitle (once,
    // "Nothing selected" drew above "Import from Safari").
    let h = content.bounds.height
    title.frame = CGRect(x: textX - 2, y: h - top - ts.height, width: min(ts.width, textWidth + 4), height: ts.height)
    subtitle.frame = CGRect(x: textX - 2, y: h - (top + ts.height + spacing) - ss.height, width: min(ss.width, textWidth + 4), height: ss.height)
  }
}

/// `StandardButtonStyle.disabledOpacity` (DesignSystem/ButtonStyles.swift).
enum StandardButtonStyleOpacity {
  static let disabled: CGFloat = 0.5
}

/// The import's small motions.
@MainActor
enum TwinImportMotion {
  /// A text about to change on `motion` cross-fades from what it showed (`ContentTransition.opacity`, Text's default).
  static func fadeText(_ view: NSView, motion: Animation?) {
    guard let motion, AnimationPolicy.app.enabled, let layer = view.layer else { return }
    let fade = CATransition()
    fade.type = .fade
    fade.duration = motion.duration  // motion: gated — `motion` came through the policy (`withAppAnimation`), so it's at the app's length
    if case let .bezier(_, x1, y1, x2, y2) = motion.curve {
      fade.timingFunction = CAMediaTimingFunction(controlPoints: Float(x1), Float(y1), Float(x2), Float(y2))
    }
    layer.add(fade, forKey: "twin.text")
  }

  /// A view's opacity on `motion` (at once without one): AppKit's `alphaValue` and its layer both end at `alpha`.
  static func setAlpha(_ view: NSView, _ alpha: CGFloat, motion: Animation?) {
    guard let layer = view.layer, motion != nil, AnimationPolicy.app.enabled else {
      view.alphaValue = alpha
      return
    }
    let old = layer.opacity
    view.alphaValue = alpha
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = old
    CATransaction.commit()
    TwinLayerMotion.set(layer, "opacity", to: alpha, animation: motion)
  }
}

/// The options button (`slider.horizontal.3`, 20 pt semibold, primary, turned a quarter; 60 % while hovered or while its
/// popover is open, easing over 0.1 s); disabled while the import runs. Its glyph sits at its right edge.
@MainActor
final class TwinImportOptionsButton: NSView {
  var action: (() -> Void)?
  private(set) var isEnabled = true
  var open = false { didSet { if open != oldValue { refresh() } } }
  private let glyph = TwinStillLayer()
  private var hovering = false
  private var tracking: NSTrackingArea?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull(), "opacity": NSNull()]
    layer?.addSublayer(glyph)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    TwinPointer.button(self) { [weak self] in self?.isEnabled ?? false }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// `.disabled(busy)` on the change's animation (the stage's 0.2 s ease when the import starts or ends).
  func setEnabled(_ enabled: Bool, motion: Animation?) {
    guard enabled != isEnabled else { return }
    isEnabled = enabled
    TwinLayerMotion.set(glyph, "opacity", to: target, animation: motion)
    TwinPointer.refresh(self)
  }

  private var target: CGFloat { (hovering || open ? 0.6 : 1) * (isEnabled ? 1 : StandardButtonStyleOpacity.disabled) }

  /// The hover / open dimming: `.animationWrapper(.easeInOut(duration: 0.1), value: hoveredOptions || flow.twinShowsOptions)`.
  private func refresh() {
    TwinLayerMotion.set(glyph, "opacity", to: target, animation: AnimationPolicy.app(.easeInOut(duration: 0.1)))
  }

  override func layout() {
    super.layout()
    guard let image = TwinSymbols.image("slider.horizontal.3", pointSize: 20, weight: .semibold, color: .labelColor, appearance: effectiveAppearance,
                                        scale: window?.backingScaleFactor ?? 2) else { return }
    image.apply(to: glyph)
    glyph.bounds = CGRect(origin: .zero, size: image.size)
    // Laid out unturned (`.rotationEffect` doesn't change the frame), turned about its centre.
    glyph.position = CGPoint(x: bounds.width - image.size.width / 2, y: bounds.midY)
    glyph.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2))
    if glyph.animation(forKey: "twin.opacity") == nil, (glyph.animationKeys() ?? []).isEmpty {
      glyph.opacity = Float((hovering || open ? 0.6 : 1) * (isEnabled ? 1 : StandardButtonStyleOpacity.disabled))
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? { isEnabled ? super.hitTest(point) : nil }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovering = true; refresh() }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; refresh() }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }
}

/// The waiting line's drag (`waitingForFullDiskAccess`): Dew's icon (36 pt; dragged, Dew's bundle, as `.onDrag`'s file
/// item), 10 pt, "Not in the list? Drag this icon into it." (secondary), centred. Tooltip "Drag into the Full Disk Access
/// list".
@MainActor
final class TwinImportDragRow: NSView, TwinGuidePiece {
  private let icon = TwinImportIconDrag()
  private let label = TwinLabel(labelWithString: "Not in the list? Drag this icon into it.")
  private var tip: TwinToolTip?

  init(app: AppState) {
    super.init(frame: .zero)
    label.font = .systemFont(ofSize: 13)
    label.textColor = .secondaryLabelColor
    addSubview(icon)
    addSubview(label)
    tip = TwinToolTip(on: icon, app: app, text: { "Drag into the Full Disk Access list" })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat { max(36, ceil(label.intrinsicContentSize.height)) }

  override func layout() {
    super.layout()
    let ls = label.intrinsicContentSize
    let total = 36 + 10 + ls.width - 4
    let x = (bounds.width - total) / 2
    icon.frame = CGRect(x: x, y: (bounds.height - 36) / 2, width: 36, height: 36)
    label.frame = CGRect(x: x + 46 - 2, y: (bounds.height - ls.height) / 2, width: min(ls.width, bounds.width - x - 46 + 4), height: ls.height)
  }
}

/// Dew's icon, dragged as its bundle's file (`.onDrag { NSItemProvider(contentsOf: Bundle.main.bundleURL) }`).
@MainActor
final class TwinImportIconDrag: NSView, NSDraggingSource {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.contentsGravity = .resizeAspect
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    let scale = window?.backingScaleFactor ?? 2
    layer?.contents = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath).layerContents(forContentsScale: scale)
    layer?.contentsScale = scale
  }

  override var mouseDownCanMoveWindow: Bool { false }
  // Pointer action: permission-drag
  override func mouseDown(with event: NSEvent) {}

  // Pointer action: permission-drag
  override func mouseDragged(with event: NSEvent) {
    let url = Bundle.main.bundleURL
    let item = NSDraggingItem(pasteboardWriter: url as NSURL)
    item.setDraggingFrame(bounds, contents: NSWorkspace.shared.icon(forFile: url.path))
    // Pointer action: permission-drag
    beginDraggingSession(with: [item], event: event, source: self)
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .outsideApplication ? [.copy, .link, .generic] : []
  }
}

/// `ProgressView(value:).progressViewStyle(.linear).tint(theme.accent)`.
@MainActor
final class TwinImportProgressBar: NSView, TwinGuidePiece {
  private let bar: TwinAccentProgressBar

  init(fraction: Double, accent: NSColor) {
    bar = TwinAccentProgressBar(fraction: fraction, accent: accent)
    super.init(frame: .zero)
    addSubview(bar)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat { TwinAccentProgressBar.height }

  override func layout() {
    super.layout()
    bar.frame = bounds
  }
}

// MARK: - The import's own kit

/// The import window's wait for the Files & Folders switch (`MigrateBrowserView.waitingTray`): a lock (11 pt semibold)
/// and the line, secondary, 7 pt apart on their first baseline; 10 pt under them the buttons, 18 pt in; 14 pt in at the
/// sides, 11 pt at the top, 12 pt at the bottom, on the browser's tint at 13 % with its bottom corners round (r10).
@MainActor
final class TwinImportWaitingTray: NSView, TwinGuidePiece {
  private let lock = NSImageView()
  private let note: NSTextField
  private let row: TwinImportButtonRow
  private let fill = CAShapeLayer()
  private let tint: NSColor

  init(text: String, row: TwinImportButtonRow, tint: NSColor) {
    note = TwinPermissionGuideContent.wrapping(TwinPermissionGuideContent.markdown(text, size: 13, color: .secondaryLabelColor))
    self.row = row
    self.tint = tint
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(fill)
    lock.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
    lock.contentTintColor = .secondaryLabelColor
    for view in [lock, note, row] as [NSView] { addSubview(view) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var lockWidth: CGFloat { lock.image?.size.width ?? 11 }
  private func noteWidth(_ width: CGFloat) -> CGFloat { max(0, width - 28 - lockWidth - 7) }
  private func noteHeight(_ width: CGFloat) -> CGFloat {
    note.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: noteWidth(width), height: .greatestFiniteMagnitude)).height ?? 16
  }

  func height(width: CGFloat) -> CGFloat {
    11 + noteHeight(width) + 10 + row.height(width: width - 28 - 18) + 12
  }

  override func layout() {
    super.layout()
    let width = bounds.width
    let nh = noteHeight(width)
    let ls = lock.image?.size ?? CGSize(width: 11, height: 11)
    note.frame = CGRect(x: 14 + ls.width + 7, y: 11, width: noteWidth(width), height: nh)
    // On the line's first baseline.
    let baseline = note.font.map { 11 + $0.ascender } ?? 23
    lock.frame = CGRect(x: 14, y: (baseline - ls.height + 1).rounded(), width: ls.width, height: ls.height)
    let rowWidth = width - 28 - 18
    row.frame = CGRect(x: 14 + 18, y: 11 + nh + 10, width: rowWidth, height: row.height(width: rowWidth))
    let r: CGFloat = 10, h = bounds.height
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 0, y: 0))
    path.addLine(to: CGPoint(x: width, y: 0))
    path.addLine(to: CGPoint(x: width, y: h - r))
    path.addArc(tangent1End: CGPoint(x: width, y: h), tangent2End: CGPoint(x: width - r, y: h), radius: r)
    path.addLine(to: CGPoint(x: r, y: h))
    path.addArc(tangent1End: CGPoint(x: 0, y: h), tangent2End: CGPoint(x: 0, y: h - r), radius: r)
    path.closeSubpath()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fill.frame = bounds
    fill.path = path
    fill.fillColor = tint.withAlphaComponent(tint.alphaComponent * 0.13).cgColor(in: effectiveAppearance)
    CATransaction.commit()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// A `VStack(spacing:)` of pieces, centred (or leading), with padding under it (`.padding(.bottom, 5)`).
@MainActor
final class TwinImportColumn: NSView, TwinGuidePiece {
  enum Alignment { case center, leading }
  private let pieces: [TwinGuidePiece]
  private let spacing: CGFloat
  private let alignment: Alignment
  private let bottom: CGFloat

  init(_ pieces: [TwinGuidePiece], spacing: CGFloat, alignment: Alignment = .center, bottom: CGFloat = 0) {
    self.pieces = pieces
    self.spacing = spacing
    self.alignment = alignment
    self.bottom = bottom
    super.init(frame: .zero)
    for piece in pieces { addSubview(piece) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat {
    guard !pieces.isEmpty else { return 0 }
    return pieces.enumerated().reduce(CGFloat(0)) { $0 + ($1.offset > 0 ? spacing : 0) + $1.element.height(width: width) } + bottom
  }

  override func layout() {
    super.layout()
    var y: CGFloat = 0
    for (k, piece) in pieces.enumerated() {
      if k > 0 { y += spacing }
      let h = piece.height(width: bounds.width)
      let w = piece.width(in: bounds.width)
      piece.frame = CGRect(x: alignment == .center ? (bounds.width - w) / 2 : 0, y: y, width: w, height: h)
      y += h
    }
  }
}

/// An `HStack(spacing:)` of buttons, centred at their own sizes, or (`equal`) sharing the width alike.
@MainActor
final class TwinImportButtonRow: NSView, TwinGuidePiece {
  private let buttons: [TwinSimpleButton]
  private let spacing: CGFloat
  private let equal: Bool

  init(_ buttons: [TwinSimpleButton], spacing: CGFloat, equal: Bool = false) {
    self.buttons = buttons
    self.spacing = spacing
    self.equal = equal
    super.init(frame: .zero)
    for button in buttons { addSubview(button) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat { buttons.map(\.naturalSize.height).max() ?? 0 }

  override func layout() {
    super.layout()
    let h = bounds.height
    if equal {
      let w = (bounds.width - spacing * CGFloat(max(buttons.count - 1, 0))) / CGFloat(max(buttons.count, 1))
      for (k, button) in buttons.enumerated() {
        button.frame = CGRect(x: CGFloat(k) * (w + spacing), y: 0, width: w, height: h)
      }
      return
    }
    let sizes = buttons.map(\.naturalSize)
    let total = sizes.reduce(CGFloat(0)) { $0 + $1.width } + spacing * CGFloat(max(buttons.count - 1, 0))
    var x = (bounds.width - total) / 2
    for (button, size) in zip(buttons, sizes) {
      button.frame = CGRect(x: x, y: (h - size.height) / 2, width: size.width, height: size.height)
      x += size.width + spacing
    }
  }
}

/// `.simple(color, slim:)` (DesignSystem/ButtonStyles.swift's `StandardButtonStyle`): the colour at 30 %, 20 % hovered, a
/// step on held, r5, 10 × 8 pt in (10 × 2 slim), held at 97 %; its title 13 pt medium (`.headline.weight(.medium)`) in
/// primary or its own ink, one line. Disabled: half opacity, no hover, no clicks. `fills`: the title centred in the
/// width it's given (`.frame(maxWidth: .infinity)`).
@MainActor
final class TwinSimpleButton: TwinStandardButton, TwinGuidePiece {
  private let label = TwinLabel(labelWithString: "")
  private let slim: Bool
  private let fills: Bool
  private let tint: NSColor
  var isEnabledButton = true { didSet { applyEnabled() } }

  init(title: String, color: NSColor, slim: Bool = false, ink: NSColor = .labelColor, fills: Bool = false, action: @escaping () -> Void) {
    self.slim = slim
    self.fills = fills
    tint = color
    super.init(frame: .zero)
    self.action = action
    label.stringValue = title
    label.font = .systemFont(ofSize: 13, weight: .medium)
    label.textColor = ink
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    label.alignment = .center
    content.addSubview(label)
    setAccessibilityLabel(title)
    applyEnabled()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func applyEnabled() {
    color = tint.opacity(0.3)
    hoveredColor = isEnabledButton ? tint.opacity(0.2) : tint.opacity(0.3)
    isEnabled = isEnabledButton
    alphaValue = isEnabledButton ? 1 : StandardButtonStyleOpacity.disabled
  }

  override func hitTest(_ point: NSPoint) -> NSView? { isEnabledButton ? super.hitTest(point) : nil }

  var naturalSize: CGSize {
    let s = label.intrinsicContentSize
    return CGSize(width: ceil(s.width - 4) + 20, height: ceil(s.height) + (slim ? 4 : 16))
  }

  func height(width: CGFloat) -> CGFloat { naturalSize.height }
  func width(in available: CGFloat) -> CGFloat { fills ? available : min(available, naturalSize.width) }

  override func layout() {
    super.layout()
    let s = label.intrinsicContentSize
    let w = min(s.width, bounds.width - 20 + 4)
    label.frame = CGRect(x: (bounds.width - w) / 2, y: (bounds.height - s.height) / 2, width: w, height: s.height)
  }
}

// MARK: - The options popover

/// The options popover (SyncBrowserViews.swift's `ImportOptionsView`, in AppKit): with more than one profile, a Profiles
/// section (a switch per profile, all on, and where each ticked one's pages go) and a divider; then a switch per kind of
/// data; 320 pt wide, 16 pt in, 14 pt apart, on the theme's background (`popoverFill`, 60 pt past its edges). Each kind
/// shows how much there is ("None" greyed out) and what macOS asks for it. Esc closes it. The switches are in the accent
/// (`PrefToggleRow`'s `.tint(theme.accent)`, `TwinAccent`).
@MainActor
final class TwinImportOptionsView: NSView {
  private let app: AppState
  private let importer: ImportSystem
  private let flow: ImportFlow
  private let fill = TwinStillLayer()
  private var rows: [NSView] = []
  private var builtKey = ""
  private var observation: TwinObservation?
  /// The theme's colours as `rebuild` (from `observation`) last read them: layout draws these, never the palette.
  private var colors = TwinPaletteColors()
  var sizeChanged: (() -> Void)?

  init(app: AppState, importer: ImportSystem, flow: ImportFlow) {
    self.app = app
    self.importer = importer
    self.flow = flow
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = false
    fill.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
    layer?.addSublayer(fill)
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.flow.profiles
      _ = self.flow.profile
      _ = self.flow.excludedProfiles // the Profiles section's switches and notes
      // Where each profile's pages go (Personal's name, the Dew profiles there are).
      for profile in self.flow.profiles { _ = self.importer.destination(of: profile, in: self.flow) }
      _ = self.flow.kinds
      _ = self.flow.selectedTypes
      _ = self.flow.keychainAllowed
      _ = self.app.palette.background
      _ = self.app.palette.accent // the switches' colour
    }, changed: { [weak self] _ in self?.rebuild() })
    rebuild()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func dismantle() { observation?.cancel() }

  /// `.onExitCommand`.
  override func cancelOperation(_ sender: Any?) { flow.twinShowsOptions = false }

  private func countText(_ kind: ImportKindOption) -> String? {
    guard let count = kind.count else { return nil }
    return count == 0 ? "None" : count.formatted()
  }

  private func subtitle(_ kind: ImportKindOption) -> String? {
    let asks = kind.permissions.contains(.keychain) && !flow.keychainAllowed ? "Asks for your Mac password once." : nil
    let text = [kind.subtitle.isEmpty ? nil : kind.subtitle, asks].compactMap { $0 }.joined(separator: " ")
    return text.isEmpty ? nil : text
  }

  private func rebuild() {
    // The rows are built again when what they are changes; a switch turned only changes its state, and a count its note,
    // so the switch the user clicked keeps sliding (today's `Toggle` is the same switch from frame to frame). A profile
    // turned recounts the kinds (`ImportFlow.recount`): their counts change in place.
    colors = TwinPaletteColors(app.palette)
    let kinds = flow.kinds.map { "\($0.type)|\($0.title)|\($0.subtitle)|\($0.permissions)" }
    let key = "\(flow.profiles.map(\.id))|\(flow.showsProfiles)|\(kinds)|\(flow.keychainAllowed)"
    if key == builtKey {
      for case let row as TwinPrefToggleRow in rows {
        if let type = row.type {
          if let kind = flow.kinds.first(where: { $0.type == type }) {
            row.disabled = kind.count == 0
            row.setNote(countText(kind))
          }
          row.isOn = flow.selectedTypes.contains(type)
        }
        row.accent = app.palette.accent
      }
      for case let group as TwinImportProfilesGroup in rows { group.refresh() }
    } else {
      builtKey = key
      for row in rows { row.removeFromSuperview() }
      rows = []
      if flow.showsProfiles {
        // Every profile comes over by default; untick one to leave it. The first ticked goes into Personal, the others into
        // Dew profiles of their names. Then a divider.
        rows.append(TwinImportProfilesGroup(app: app, importer: importer, flow: flow))
        rows.append(TwinImportDivider())
      }
      for kind in flow.kinds {
        let type = kind.type
        let row = TwinPrefToggleRow(title: kind.title, subtitle: subtitle(kind), disabled: kind.count == 0, note: countText(kind),
                                    isOn: flow.selectedTypes.contains(type)) { [weak self] on in
          guard let self else { return }
          if on { self.flow.selectedTypes.insert(type) } else { self.flow.selectedTypes.remove(type) }
        }
        row.type = type
        row.accent = app.palette.accent
        rows.append(row)
      }
      for row in rows { addSubview(row) }
    }
    let size = fittingSize
    if frame.size != size { setFrameSize(size) }
    needsLayout = true
    sizeChanged?()
  }

  private func rowHeight(_ row: NSView, width: CGFloat) -> CGFloat {
    (row as? TwinPrefToggleRow)?.height(width: width) ?? (row as? TwinImportProfilesGroup)?.height(width: width)
      ?? (row as? TwinImportDivider).map { _ in TwinImportDivider.thickness } ?? 0
  }

  /// A row's height in SwiftUI's sizing pass (`TwinPrefToggleRow.sizingHeight`): what the popover's size comes from.
  private func sizingHeight(_ row: NSView, width: CGFloat) -> CGFloat {
    (row as? TwinPrefToggleRow)?.sizingHeight(width: width) ?? (row as? TwinImportProfilesGroup)?.sizingHeight(width: width)
      ?? (row as? TwinImportDivider).map { _ in TwinImportDivider.thickness } ?? 0
  }

  /// The rows, 14 pt apart, each `height` tall.
  private func stacked(_ height: (NSView) -> CGFloat) -> CGFloat {
    rows.enumerated().reduce(CGFloat(0)) { $0 + ($1.offset > 0 ? 14 : 0) + height($1.element) }
  }

  override var fittingSize: NSSize {
    let inner: CGFloat = 320 - 32
    return NSSize(width: 320, height: ceil(stacked { self.sizingHeight($0, width: inner) } + 32))
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true // the rows' place rounds to the screen's pixel
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    // `Color.clear.popoverFill(theme.background)`: 60 pt past the edges.
    fill.frame = bounds.insetBy(dx: -60, dy: -60)
    let opacity: Double
    if #available(macOS 26, *) { opacity = colors.frameGlassFillOpacity(dark: dark) } else { opacity = 1 }
    fill.backgroundColor = colors.background.opacity(opacity).cgColor(in: appearance)
    let inner = bounds.width - 32
    // The rows centred in the popover (taller than they are: see `fittingSize`), on the pixel grid. Shorter than them, they
    // keep to the top 16 pt and run off the bottom, as before (SwiftUI would spill both ends; the popover is never that short).
    let scale = window?.backingScaleFactor ?? 2
    let content = stacked { self.rowHeight($0, width: inner) }
    var y = max(16, ((bounds.height - content) / 2 * scale).rounded() / scale)
    for (k, row) in rows.enumerated() {
      if k > 0 { y += 14 }
      let h = rowHeight(row, width: inner)
      row.frame = CGRect(x: 16, y: y, width: inner, height: h)
      y += h
    }
  }
}

/// The options' Profiles section (`ImportOptionsView`, when the browser has more than one): "Profiles" (11 pt semibold,
/// secondary), then a row per profile 8 pt apart (`PrefToggleRow`: its name, where its pages go while it's ticked, its
/// switch), all ticked at first.
@MainActor
final class TwinImportProfilesGroup: NSView {
  private let app: AppState
  private let importer: ImportSystem
  private let flow: ImportFlow
  private let header = TwinLabel(labelWithString: "Profiles")
  private var rows: [TwinPrefToggleRow] = []

  init(app: AppState, importer: ImportSystem, flow: ImportFlow) {
    self.app = app
    self.importer = importer
    self.flow = flow
    super.init(frame: .zero)
    header.font = .systemFont(ofSize: 11, weight: .semibold)
    header.textColor = .secondaryLabelColor
    addSubview(header)
    for profile in flow.profiles {
      let row = TwinPrefToggleRow(title: profile.name, subtitle: nil, disabled: false, note: note(profile),
                                  isOn: flow.isIncluded(profile)) { [weak importer, weak flow] _ in
        guard let importer, let flow else { return }
        importer.toggleProfile(profile, in: flow)
      }
      row.profile = profile
      row.accent = app.palette.accent
      addSubview(row)
      rows.append(row)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Where a ticked profile's pages go (`importer.destination(of:in:)`, else "Its own profile"); none when unticked.
  private func note(_ profile: ImportProfile) -> String? {
    flow.isIncluded(profile) ? importer.destination(of: profile, in: flow) ?? "Its own profile" : nil
  }

  /// The switches and notes as the flow has them now, in place.
  func refresh() {
    for row in rows {
      guard let profile = row.profile else { continue }
      row.isOn = flow.isIncluded(profile)
      row.setNote(note(profile))
      row.accent = app.palette.accent
    }
    needsLayout = true
  }

  private var headerHeight: CGFloat { ceil(header.intrinsicContentSize.height) }

  func height(width: CGFloat) -> CGFloat {
    rows.reduce(headerHeight) { $0 + 8 + $1.height(width: width) }
  }

  func sizingHeight(width: CGFloat) -> CGFloat {
    rows.reduce(headerHeight) { $0 + 8 + $1.sizingHeight(width: width) }
  }

  override func layout() {
    super.layout()
    let hs = header.intrinsicContentSize
    header.frame = CGRect(x: -2, y: 0, width: hs.width, height: hs.height)
    var y = headerHeight
    for row in rows {
      y += 8
      let h = row.height(width: bounds.width)
      row.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
      y += h
    }
  }
}

/// SwiftUI's `Divider()` in the options' stack: a 1 pt line in the separator colour, the stack's width.
@MainActor
final class TwinImportDivider: NSView {
  static let thickness: CGFloat = 1

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  convenience init() { self.init(frame: .zero) }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() {
    layer?.backgroundColor = NSColor.separatorColor.cgColor(in: effectiveAppearance)
  }
}

/// A switch row (DewCore/UI/Preferences/PreferenceComponents.swift's `PrefToggleRow`, in AppKit): the
/// title (13 pt) and a grey note after it on its line (a count, "None"), a grey subtitle (11 pt) 3 pt under it, wrapping,
/// all the width left of a small switch, 12 pt apart, the switch on the title's line. Disabled, the switch shows off in
/// grey.
@MainActor
final class TwinPrefToggleRow: NSView {
  private let title = TwinLabel(labelWithString: "")
  private let note = TwinLabel(labelWithString: "")
  private let subtitle = NSTextField(wrappingLabelWithString: "")
  private let toggle = NSSwitch()
  private var hasNote: Bool
  private let hasSubtitle: Bool
  /// Nothing to bring (`disabled: kind.count == 0`): off, greyed. In place, as SwiftUI's row stays the same row when a
  /// profile turned takes a kind's count to or from 0 (set `isOn` after it).
  var disabled: Bool {
    didSet {
      guard disabled != oldValue else { return }
      toggle.isEnabled = !disabled
      TwinAccent.apply(disabled ? .secondaryLabelColor : accent, to: toggle)
      if disabled, toggle.state != .off { toggle.state = .off }
    }
  }
  private var target: TwinImportAction?
  /// The kind it turns on (the import's options).
  var type: ImportDataType?
  /// The grey words after the title (`note`), or none; in place, so a turned switch keeps sliding.
  func setNote(_ text: String?) {
    let next = text != nil
    guard next != hasNote || note.stringValue != (text ?? "") else { return }
    hasNote = next
    note.stringValue = text ?? ""
    note.isHidden = !next
    needsLayout = true
  }

  /// The profile it ticks (the options' Profiles section), if any.
  var profile: ImportProfile?

  /// The switch's colour when on (`.tint(disabled ? .secondary : theme.accent)`).
  var accent: NSColor = .accentMain {
    didSet { TwinAccent.apply(disabled ? .secondaryLabelColor : accent, to: toggle) }
  }
  /// On or off (set from the state: the switch already shows a click's).
  var isOn: Bool {
    get { toggle.state == .on }
    set {
      let state: NSControl.StateValue = (disabled ? false : newValue) ? .on : .off
      if toggle.state != state { toggle.state = state }
    }
  }

  init(title: String, subtitle: String?, disabled: Bool, note: String?, isOn: Bool, set: @escaping (Bool) -> Void) {
    self.disabled = disabled
    hasNote = note != nil
    hasSubtitle = !(subtitle ?? "").isEmpty
    super.init(frame: .zero)
    self.title.stringValue = title
    self.title.font = TwinSettings.titleFont
    self.title.textColor = .labelColor
    addSubview(self.title)
    self.note.stringValue = note ?? ""
    self.note.font = TwinSettings.titleFont
    self.note.textColor = TwinSettings.secondaryText
    self.note.isHidden = !hasNote
    addSubview(self.note)
    // (A profile's row says where its pages go while it's ticked; `setNote(_:)` changes it in place.)
    self.subtitle.stringValue = subtitle ?? ""
    self.subtitle.font = TwinSettings.subtitleFont
    self.subtitle.textColor = TwinSettings.secondaryText
    self.subtitle.isSelectable = false
    self.subtitle.isHidden = !hasSubtitle
    addSubview(self.subtitle)
    toggle.controlSize = .small
    toggle.state = (disabled ? false : isOn) ? .on : .off
    toggle.isEnabled = !disabled
    TwinAccent.apply(disabled ? .secondaryLabelColor : accent, to: toggle)
    let target = TwinImportAction { [weak toggle] in
      guard let toggle else { return }
      set(toggle.state == .on)
    }
    toggle.target = target
    toggle.action = #selector(TwinImportAction.run)
    self.target = target
    toggle.setAccessibilityLabel(title)
    toggle.setAccessibilityIdentifier("preferences.toggle.\(title)")
    addSubview(toggle)
    E2EViewFramesTwin.tag(toggle, "preferences.toggle.\(title)")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true // the count's place rounds to the screen's pixel
  }

  private var lineHeight: CGFloat { ceil(title.intrinsicContentSize.height) }

  /// The small switch as SwiftUI lays it out: 44 × 20, a small NSSwitch's fitting size in a window (it draws centred in
  /// its 54 × 24 intrinsic frame). Measured in the snapshot pairs on macOS 27, and on macOS 26 (a small
  /// NSSwitch and a SwiftUI `.small` switch are 44 × 20 in a window, 54 × 24 off screen); a switch off screen reports
  /// 54 × 24, so it's not read live.
  var switchLayoutSize: CGSize { CGSize(width: 44, height: 20) }

  private func textWidth(_ width: CGFloat, switchWidth: CGFloat? = nil) -> CGFloat {
    max(0, width - 12 - (switchWidth ?? switchLayoutSize.width))
  }

  /// Its height as laid out: the title line, the subtitle under it (3 pt), the switch on the title line's centre (it may
  /// reach past the text above or below).
  func height(width: CGFloat) -> CGFloat {
    height(width: width, switchSize: switchLayoutSize)
  }

  /// Its height in SwiftUI's sizing pass, which takes the switch at AppKit's intrinsic size (54 × 24): taller, and the
  /// subtitle measured in the narrower width. Today's popover is that tall, its rows laid out at `height(width:)` and
  /// centred in it (pairs on macOS 27: 28.5 pt over the first row, not 16).
  /// On macOS 26 today's popover is as tall as its rows (at 1x: Safari's four kinds 184 pt = 20 + 35 + 20 + 35 +
  /// 3 × 14 + 32; at 54 × 24 the twin's came out 196, Chrome's 447 for 423).
  func sizingHeight(width: CGFloat) -> CGFloat {
    if #available(macOS 27, *) { return height(width: width, switchSize: toggle.intrinsicContentSize) }
    return height(width: width)
  }

  private func height(width: CGFloat, switchSize: CGSize) -> CGFloat {
    let tw = textWidth(width, switchWidth: switchSize.width)
    let sub = hasSubtitle ? 3 + TwinPermissionGuideContent.height(subtitle, width: tw) : 0
    let switchHalf = switchSize.height / 2
    let top = max(0, switchHalf - lineHeight / 2)
    return top + max(lineHeight + sub, lineHeight / 2 + switchHalf)
  }

  override func layout() {
    super.layout()
    let lh = lineHeight
    let ts = toggle.intrinsicContentSize
    let top = max(0, switchLayoutSize.height / 2 - lh / 2)
    let tw = textWidth(bounds.width)
    let s = title.intrinsicContentSize
    title.frame = CGRect(x: -2, y: top, width: min(s.width, tw + 4), height: s.height)
    if hasNote {
      // `HStack(alignment: .firstTextBaseline)`'s spacing, 8 pt after the title's frame: its text's width rounded up to
      // the pixel, as SwiftUI's `Text` is (the label's own width rounds up to the point, which put the count 0.5 pt right).
      let scale = window?.backingScaleFactor ?? 2
      let titleWidth = min(ceil(title.attributedStringValue.size().width * scale) / scale, tw)
      let ns = note.intrinsicContentSize
      let noteX = titleWidth + 8 - 2
      note.frame = CGRect(x: noteX, y: top, width: min(ns.width, max(0, tw - noteX + 2)), height: ns.height)
    }
    if hasSubtitle {
      let sh = TwinPermissionGuideContent.height(subtitle, width: tw)
      subtitle.frame = CGRect(x: -2, y: top + lh + 3, width: tw + 4, height: sh)
    }
    toggle.frame = CGRect(x: bounds.width - ts.width, y: top + lh / 2 - ts.height / 2, width: ts.width, height: ts.height)
  }
}

/// A control's action as a closure.
@MainActor
final class TwinImportAction: NSObject {
  let perform: () -> Void
  init(_ perform: @escaping () -> Void) { self.perform = perform }
  @objc func run() { perform() }
}

// MARK: - The extensions' list

/// After an import with Web Store extensions (SyncBrowserViews.swift's `ImportExtensionsListView`, in AppKit): they install
/// by themselves (`ImportSystem.installExtensions`), and this lists them as they come in. The dialog's page (🧩, "Your
/// extensions", "Adding your <browser> extensions. They're on in every workspace" while some are still adding, else "Your
/// <browser> extensions are on in every workspace", ", except those you had turned off" when one was off), 18 pt, the
/// extensions (a row each, 38 pt tall: its icon, 18 pt in 24, in a 28 pt box, its name, 14 pt medium, one line, and where
/// it's at: "Waiting", a small spinner while adding or waiting on Dew's prompt, ✓ "Added" / "Added, off", nothing once
/// its prompt was answered no, "Not added", or "Open in Web Store"; 10 pt in, on the theme's background a step on, r8, 6
/// pt apart; five whole, then it scrolls; none, no list), 18 pt, the extensions from folders' row when the other browser
/// had some ("2 extensions from folders · Review"; the list then four whole), 18 pt, then "Done" (the main action, ⏎) at
/// the trailing end; 10 pt in at the sides, 5 under. "Done" closes it; the ones still adding go on behind.
@MainActor
final class TwinImportExtensionsListView: TwinImportStage {
  private let app: AppState
  private let importer: ImportSystem
  private let flow: ImportFlow
  private var page: TwinImportDialogPage
  private var pageKey = ""
  private let scroll = NSScrollView()
  private let list = TwinGuideFlipped()
  private var rows: [TwinImportExtensionRow] = []
  /// Each row's look by extension (`rowKey`): a row whose look is the same is kept (`ForEach` by id keeps its view, the
  /// spinner going on and the button keeping its hover).
  private var rowKeys: [String: String] = [:]
  /// How many extensions are listed and how many wait in folders, as `update` (its stage's observation) last read them:
  /// layout and measuring use these, never the flow (the port rule).
  private var shownItemCount = 0
  private var shownFolderCount = 0
  private let done: TwinGuideActionButton
  private var folders: TwinImportFoldersRow?
  private var monitor: Any?

  /// `flow.installer?.shown`, or every extension waiting before the installer starts.
  private var items: [ImportExtensionInstaller.Item] {
    flow.installer?.shown ?? flow.extensions.map { ImportExtensionInstaller.Item(ext: $0, state: .waiting) }
  }

  private func pageText(_ items: [ImportExtensionInstaller.Item]) -> String { Self.pageText(flow, items) }

  private static func pageText(_ flow: ImportFlow, _ items: [ImportExtensionInstaller.Item]) -> String {
    let browserName = flow.browser?.displayName ?? "your browser"
    let adding = flow.installer.map { !$0.isFinished && $0.handledCount < $0.total } ?? true
    let anyOff = items.contains { !$0.ext.isEnabled }
    return "\(adding ? "Adding your \(browserName) extensions. They're" : "Your \(browserName) extensions are") on in every workspace"
      + "\(anyOff ? ", except those you had turned off" : "")."
  }

  /// What a row shows: its state (adding and waiting on Dew's prompt are the one spinner), where it lands, the accent.
  private func rowKey(_ item: ImportExtensionInstaller.Item) -> String {
    let state: String
    switch item.state {
    case .adding, .needsApproval: state = "spinning"
    default: state = "\(item.state)"
    }
    return "\(state)|\(item.landsOn)|" + app.palette.accent.rgba(for: effectiveAppearance).hex
  }

  init(app: AppState, importer: ImportSystem, flow: ImportFlow) {
    self.app = app
    self.importer = importer
    self.flow = flow
    let items = flow.installer?.shown ?? flow.extensions.map { ImportExtensionInstaller.Item(ext: $0, state: .waiting) }
    let text = Self.pageText(flow, items)
    page = TwinImportDialogPage(app: app, icon: .symbol("🧩"), title: "Your extensions", text: text)
    pageKey = text
    done = TwinGuideActionButton(title: "Done", role: .mainAction, keys: ["return"], palette: app.palette) { [weak importer, weak flow] in
      guard let importer, let flow else { return }
      importer.finishImport(flow)
    }
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(page)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = list
    addSubview(scroll)
    E2EViewFramesTwin.tag(scroll, "import.extensions.list")
    addSubview(done)
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func dismantle() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }

  /// ⏎ is Done (`ModalActionButtonView.keyboardShortcut`), while it's in a window.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    dismantle()
    guard window != nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.window === self.window, self.superview != nil else { return event }
      if event.matches(keyCapTokens: ["return"]) { self.done.perform(); return nil }
      return event
    }
  }

  override func update(_ motion: Animation? = nil) {
    let items = self.items
    shownItemCount = items.count
    shownFolderCount = flow.folderCount
    // The page's text follows the run (adding, then added).
    let text = pageText(items)
    if text != pageKey {
      pageKey = text
      let next = TwinImportDialogPage(app: app, icon: .symbol("🧩"), title: "Your extensions", text: text)
      addSubview(next, positioned: .above, relativeTo: page)
      page.removeFromSuperview()
      page = next
    }
    // Rows by id: one whose look changed is made again, the others kept; one gone (not on the store) is dropped.
    let kept = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var next: [TwinImportExtensionRow] = []
    var keys: [String: String] = [:]
    for item in items {
      let key = rowKey(item)
      keys[item.id] = key
      if let row = kept[item.id], rowKeys[item.id] == key {
        next.append(row)
      } else {
        let row = TwinImportExtensionRow(app: app, item: item, cache: importer.commands.imageCache) { [weak importer] in
          importer?.context.openWebStorePage(item.id, switchToTab: true)
        }
        list.addSubview(row)
        next.append(row)
      }
    }
    let ids = Set(next.map { ObjectIdentifier($0) })
    for row in rows where !ids.contains(ObjectIdentifier(row)) { row.removeFromSuperview() }
    rows = next
    rowKeys = keys
    // The rows' fill is the frame's (`layout`): a palette change reaches the kept ones too.
    for row in rows { row.needsLayout = true }
    scroll.isHidden = items.isEmpty
    // The other browser's extensions from folders: their own page, which the row opens.
    let count = flow.folderCount
    if count > 0 {
      let row = folders ?? TwinImportFoldersRow(app: app) { [weak importer, weak flow] in
        guard let importer, let flow else { return }
        importer.finishImport(flow)
        importer.commands.extensions?.openUnpackedExtensionsPage()
      }
      if folders == nil {
        addSubview(row)
        folders = row
      }
      row.count = count
      row.needsLayout = true
    } else if let row = folders {
      row.removeFromSuperview()
      folders = nil
    }
    needsLayout = true
  }

  private var listContentHeight: CGFloat {
    rows.isEmpty ? 0 : CGFloat(rows.count) * TwinImportExtensionRow.height + CGFloat(rows.count - 1) * 6
  }

  /// `.frame(maxHeight: max(0, min(count × 44 − 6, folders ? 218 : 262)))`: rows of 38 and 6 between, five whole (four above
  /// the folders' row), then it scrolls.
  private var scrollHeight: CGFloat { max(0, min(CGFloat(shownItemCount) * 44 - 6, shownFolderCount > 0 ? 218 : 262)) }

  /// The VStack's parts after the page, each 18 pt after the one before: the list (if any), the folders' row (if any), Done.
  private var middleHeight: CGFloat {
    (shownItemCount == 0 ? 0 : scrollHeight + 18) + (folders == nil ? 0 : TwinImportFoldersRow.height + 18)
  }

  override func height(width: CGFloat) -> CGFloat {
    page.height + 18 + middleHeight + done.naturalSize.height + 5
  }

  override func layout() {
    super.layout()
    let inner = bounds.width - 20
    var y: CGFloat = 0
    page.frame = CGRect(x: (bounds.width - TwinImportDialogPage.width) / 2, y: y, width: TwinImportDialogPage.width, height: page.height)
    y += page.height + 18
    if shownItemCount > 0 {
      scroll.frame = CGRect(x: 10, y: y, width: inner, height: scrollHeight)
      list.frame = CGRect(x: 0, y: 0, width: inner, height: listContentHeight)
      var ry: CGFloat = 0
      for row in rows {
        // `.padding(.horizontal, 2)`.
        row.frame = CGRect(x: 2, y: ry, width: inner - 4, height: TwinImportExtensionRow.height)
        ry += TwinImportExtensionRow.height + 6
      }
      y += scrollHeight + 18
    }
    if let folders {
      // `.padding(.horizontal, 2)`, as the list's rows.
      folders.frame = CGRect(x: 12, y: y, width: inner - 4, height: TwinImportFoldersRow.height)
      y += TwinImportFoldersRow.height + 18
    }
    let d = done.naturalSize
    // `Spacer` then Done: at the trailing end.
    done.frame = CGRect(x: 10 + inner - d.width, y: y, width: d.width, height: d.height)
  }
}

/// "2 extensions from folders · Review" (`ImportExtensionsListView.foldersRow`): the other browser's extensions loaded
/// from folders wait on their own page (`dew://unpacked-extensions`), which a click opens (the import closes; the store's
/// go on adding behind). A plain button, 38 pt tall: the folder symbol (15 pt, grey) in a 28 pt box, 10 pt, the count
/// (14 pt medium) filling the line, 10 pt, "Review" (13 pt semibold) and a chevron (11 pt semibold), both in the accent,
/// 10 apart; 10 pt in, on the theme's background a step on, r8 (as the extensions' rows).
@MainActor
final class TwinImportFoldersRow: NSView {
  static let height: CGFloat = 38
  private let app: AppState
  private let action: () -> Void
  private let symbol = TwinSetupSymbol("folder.fill", pointSize: 15, color: .secondaryLabelColor)
  private let title = TwinLabel(labelWithString: "")
  private let review = TwinLabel(labelWithString: "Review")
  private let chevron: TwinSetupSymbol
  /// The theme's colours (the port rule: read by `paletteObservation`, not in `layout()`).
  private var colors: TwinPaletteColors
  private var paletteObservation: TwinObservation?
  var count = 0 {
    didSet {
      guard count != oldValue else { return }
      title.stringValue = "\(count) extension\(count == 1 ? "" : "s") from folders"
      // SwiftUI joins the label's words: "2 extensions from folders, Review".
      setAccessibilityLabel(title.stringValue + ", Review")
      needsLayout = true
    }
  }

  init(app: AppState, action: @escaping () -> Void) {
    self.app = app
    self.action = action
    chevron = TwinSetupSymbol("chevron.right", pointSize: 11, weight: .semibold, color: app.palette.accent)
    colors = TwinPaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.cornerCurve = .continuous
    title.font = .systemFont(ofSize: 14, weight: .medium)
    title.lineBreakMode = .byTruncatingTail
    title.maximumNumberOfLines = 1
    review.font = .systemFont(ofSize: 13, weight: .semibold)
    for view in [symbol, title, review, chevron] as [NSView] { addSubview(view) }
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    // `.buttonStyle(.dewPlain)`: the pointing hand.
    TwinPointer.button(self)
    E2EViewFramesTwin.tag(self, "import.extensions.folders")
    paletteObservation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.needsLayout = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func accessibilityChildren() -> [Any]? { [] }
  override func hitTest(_ point: NSPoint) -> NSView? { isHidden || !frame.contains(point) ? nil : self }

  override func accessibilityPerformPress() -> Bool {
    action()
    return true
  }

  // `.plain`: no press look; a click that ends on the row opens the page.
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}

  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    layer?.backgroundColor = colors.background.highlighted(.low).cgColor(in: appearance)
    let accent = colors.accent
    review.textColor = accent
    chevron.color = accent
    let h = bounds.height
    let ss = symbol.intrinsicContentSize
    symbol.frame = CGRect(x: 10 + (28 - ss.width) / 2, y: (h - ss.height) / 2, width: ss.width, height: ss.height)
    // From the right: the chevron 10 in, 10 pt, "Review", 10 pt, then the count up to it.
    let cs = chevron.intrinsicContentSize
    chevron.frame = CGRect(x: bounds.width - 10 - cs.width, y: (h - cs.height) / 2, width: cs.width, height: cs.height)
    // A label's text sits 2 pt in from its frame on each side (its cell's padding).
    let rs = review.intrinsicContentSize
    review.frame = CGRect(x: chevron.frame.minX - 10 - rs.width + 2, y: (h - rs.height) / 2, width: rs.width, height: rs.height)
    let ts = title.intrinsicContentSize
    let x: CGFloat = 10 + 28 + 10
    let titleRight = review.frame.minX + 2 - 10
    title.frame = CGRect(x: x - 2, y: (h - ts.height) / 2, width: max(0, titleRight - x + 4), height: ts.height)
  }
}

/// An extension's row in the list: 38 pt tall, its icon and name, and where its install is at (`status`).
@MainActor
final class TwinImportExtensionRow: NSView {
  static let height: CGFloat = 38
  private let app: AppState
  private let item: ImportExtensionInstaller.Item
  var id: String { item.id }
  private let cache: CommandImageCache?
  private let icon = TwinStillLayer()
  private let name = TwinLabel(labelWithString: "")
  private let statusGlyph = TwinStillLayer()
  private let statusLabel = TwinLabel(labelWithString: "")
  private var spinner: NSProgressIndicator?
  private var webStore: TwinSimpleButton?
  /// The theme's colours (the port rule: read by `paletteObservation`, not in `layout()`).
  private var colors: TwinPaletteColors
  private var paletteObservation: TwinObservation?

  init(app: AppState, item: ImportExtensionInstaller.Item, cache: CommandImageCache?, openWebStore: @escaping () -> Void) {
    self.app = app
    self.item = item
    self.cache = cache
    colors = TwinPaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.cornerCurve = .continuous
    icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(icon)
    name.stringValue = item.ext.name
    name.font = .systemFont(ofSize: 14, weight: .medium)
    name.lineBreakMode = .byTruncatingTail
    name.maximumNumberOfLines = 1
    addSubview(name)
    statusLabel.font = .systemFont(ofSize: 13)
    statusLabel.textColor = .secondaryLabelColor
    statusGlyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    switch item.state {
    case .waiting:
      statusLabel.stringValue = "Waiting"
      addSubview(statusLabel)
    case .adding, .needsApproval:
      // `ProgressView().controlSize(.small)`: one asking for more is pending until Dew's prompt for it is answered.
      let spin = NSProgressIndicator()
      spin.style = .spinning
      spin.controlSize = .small
      spin.isIndeterminate = true
      spin.startAnimation(nil)
      addSubview(spin)
      spinner = spin
    case .added:
      statusLabel.stringValue = item.landsOn ? "Added" : "Added, off"
      addSubview(statusLabel)
      layer?.addSublayer(statusGlyph)
    case .declined, .notOnStore:
      break // its prompt answered no: nothing to say (one not on the store has no row)
    case .stopped:
      statusLabel.stringValue = "Not added"
      addSubview(statusLabel)
    case .storePage:
      let button = TwinSimpleButton(title: "Open in Web Store", color: app.palette.accent, slim: true, action: openWebStore)
      addSubview(button)
      webStore = button
    }
    E2EViewFramesTwin.tag(self, "import.extensions.\(item.id)")
    paletteObservation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.needsLayout = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func removeFromSuperview() {
    spinner?.stopAnimation(nil)
    super.removeFromSuperview()
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    layer?.backgroundColor = colors.background.highlighted(.low).cgColor(in: appearance)
    let spec: IconSpec = item.ext.iconFile.map { .image($0, fallback: "puzzlepiece.extension.fill") } ?? .symbol("puzzlepiece.extension.fill")
    let box = CGRect(x: 10, y: (bounds.height - 28) / 2, width: 28, height: 28)
    if let drawn = TwinIconGlyph.draw(spec, .init(color: nil, fontSize: 18, size: 24, height: 24), cache: cache, offline: false,
                                      appearance: appearance, scale: scale) {
      drawn.apply(to: icon)
      icon.contentsScale = scale
      icon.frame = drawn.frame.offsetBy(dx: box.midX - 12, dy: box.midY - 12)
    }
    var right = bounds.width - 10
    if let webStore {
      let s = webStore.naturalSize
      webStore.frame = CGRect(x: right - s.width, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
      right = webStore.frame.minX - 10
    } else if let spinner {
      let s = spinner.fittingSize
      spinner.frame = CGRect(x: right - s.width, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
      right = spinner.frame.minX - 10
    } else if statusLabel.superview != nil {
      let ls = statusLabel.intrinsicContentSize
      statusLabel.frame = CGRect(x: right - ls.width + 2, y: (bounds.height - ls.height) / 2, width: ls.width, height: ls.height)
      right = statusLabel.frame.minX + 2
      // `Label(…, systemImage: "checkmark")`: the check 5 pt before the words.
      if statusGlyph.superlayer != nil,
         let g = TwinSymbols.image("checkmark", pointSize: 13, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
        g.apply(to: statusGlyph)
        statusGlyph.frame = CGRect(x: right - 5 - g.size.width, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
        right = statusGlyph.frame.minX
      }
      right -= 10
    }
    let ns = name.intrinsicContentSize
    let nameX = box.maxX + 10
    name.frame = CGRect(x: nameX - 2, y: (bounds.height - ns.height) / 2, width: max(0, right - nameX + 4), height: ns.height)
  }
}

/// The dialog's page (Modals/Design/ModalDialogView.swift's `ModalDialogPageContent`, skinny, in AppKit): the icon (30
/// pt, the accent for a symbol) 10 pt down, 12 pt, the title (title, bold, centred), the text (secondary, centred) 18 pt
/// above and below; 220 pt wide.
@MainActor
final class TwinImportDialogPage: NSView {
  static let width: CGFloat = 220
  private let app: AppState
  private let iconSpec: IconSpec
  private let icon = TwinStillLayer()
  private let title = NSTextField(wrappingLabelWithString: "")
  private let text = NSTextField(wrappingLabelWithString: "")
  /// The theme's colours (the port rule: read by `paletteObservation`, not in `layout()`).
  private var colors: TwinPaletteColors
  private var paletteObservation: TwinObservation?

  init(app: AppState, icon: IconSpec, title: String, text: String) {
    self.app = app
    iconSpec = icon
    colors = TwinPaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    self.icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(self.icon)
    self.title.stringValue = title
    self.title.font = .boldSystemFont(ofSize: 22)
    self.title.alignment = .center
    self.title.isSelectable = false
    addSubview(self.title)
    self.text.attributedStringValue = TwinPermissionGuideContent.markdown(text, size: 13, color: .secondaryLabelColor, alignment: .center)
    self.text.isSelectable = false
    addSubview(self.text)
    paletteObservation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.needsLayout = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var titleHeight: CGFloat { TwinPermissionGuideContent.height(title, width: Self.width) }
  private var textHeight: CGFloat { TwinPermissionGuideContent.height(text, width: Self.width) }

  var height: CGFloat { 10 + 30 + 12 + titleHeight + 18 + textHeight + 18 }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    if let drawn = TwinIconGlyph.draw(iconSpec, .init(color: colors.accent, fontSize: 30, weight: .semibold, size: 30, height: 30),
                                      cache: app.commandSystem?.imageCache, offline: false, appearance: appearance, scale: scale) {
      drawn.apply(to: icon)
      icon.contentsScale = scale
      icon.frame = drawn.frame.offsetBy(dx: (bounds.width - 30) / 2, dy: 10)
    }
    var y: CGFloat = 10 + 30 + 12
    title.frame = CGRect(x: -2, y: y, width: Self.width + 4, height: titleHeight)
    y += titleHeight + 18
    text.frame = CGRect(x: -2, y: y, width: Self.width + 4, height: textHeight)
  }
}

// MARK: - Safari's folder panel

/// The guide on Safari's folder panel (Import/ImportFolderGuide.swift's `ImportFolderGuide`, in AppKit; `ImportFolderPanel`):
/// the permission guide's strip (its card, accent arrow and "1 of 2" dots) in a window of its own, a child of the panel's,
/// under its Authorize button with the arrow at its right end, up at the button's centre. The panel is drawn by macOS's
/// panel service, but its window is Dew's, so the strip moves with it by itself; it's placed again when the panel resizes
/// or moves, and goes inside the panel's bottom edge, pointing down, when the screen has no room below. It follows the
/// panel's appearance and goes with the panel, however that closes.
@MainActor
final class TwinImportFolderGuide {
  private let strip = PermissionGuidePanel()
  private weak var panel: NSWindow?
  private var observers: [NSObjectProtocol] = []
  private let line: String
  private let step: (index: Int, count: Int)?
  private let palette: Palette?

  /// `line`: what Authorize does ("Click **Authorize** to import your bookmarks and history").
  init(line: String, step: (index: Int, count: Int)?, palette: Palette?) {
    self.line = line
    self.step = step
    self.palette = palette
  }

  /// Docks under `panel` (once it's up).
  func show(on panel: NSWindow) {
    self.panel = panel
    strip.appearance = panel.effectiveAppearance
    strip.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
    place()
    panel.addChildWindow(strip, ordered: .above)
    // A move takes the strip along by itself; placed again in case it now needs to go inside (or back below).
    for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: panel, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.place() }
      })
    }
  }

  /// Gone with the panel.
  func remove() {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
    panel?.removeChildWindow(strip)
    strip.orderOut(nil)
  }

  /// Gap between the panel and the strip below it; inset from the panel's edges.
  private static let gap: CGFloat = 10, inset: CGFloat = 8
  /// The panel's button row: a strip inside the panel sits just above it.
  private static let buttonRow: CGFloat = 56
  /// The Authorize button's centre, from the panel's right edge (macOS 26's open panel), and the arrow's, from the
  /// strip's (its padding and half its width): the arrow goes right under (or over) the button.
  private static let authorizeCentre: CGFloat = 65, arrowCentre: CGFloat = 14 + 11

  /// Under Authorize, a gap below the panel, the arrow under the button's centre; with no room on the screen below,
  /// inside the panel just above its buttons, pointing down at them. As wide as its line on one line, unless the panel
  /// is narrower.
  private func place() {
    guard let panel else { return }
    let maxWidth = panel.frame.width - 2 * Self.inset
    let visible = (panel.screen ?? NSScreen.main)?.visibleFrame
    let below = panel.frame.minY - Self.gap
    let down = visible.map { below - size(width: nil, pointsDown: false).height < $0.minY } ?? false
    var size = size(width: nil, pointsDown: down)
    if size.width > maxWidth { size = self.size(width: maxWidth, pointsDown: down) }
    let maxX = min(panel.frame.maxX - Self.authorizeCentre + Self.arrowCentre, panel.frame.maxX - Self.inset)
    let x = max(maxX - size.width, panel.frame.minX + Self.inset)
    let y = down ? panel.frame.minY + Self.buttonRow : below - size.height
    strip.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
  }

  /// The strip's size at `width` (nil: its line on one line), its view set up for it.
  private func size(width: CGFloat?, pointsDown: Bool) -> NSSize {
    let view: TwinImportFolderGuideView
    if let existing = strip.contentView as? TwinImportFolderGuideView {
      view = existing
    } else {
      view = TwinImportFolderGuideView(line: line, step: step, palette: palette)
      strip.contentView = view
    }
    view.width = width
    view.pointsDown = pointsDown
    return view.fittingSize
  }
}

/// The strip's look (ImportFolderGuide.swift's `ImportFolderGuideView`, in AppKit; `PermissionGuideView`'s card): one line
/// (13.5 pt, primary), the folder's step, and the accent arrow at Authorize on the right (`HStack(spacing: 9)`, at least
/// 6 pt between the line and what follows), 14 pt in at the sides and 12 above and below, on the window background (r16,
/// a primary 12 % edge inside it). `width` nil: as wide as the line on one line.
@MainActor
final class TwinImportFolderGuideView: NSView {
  private let line: String
  private let step: (index: Int, count: Int)?
  private let palette: Palette?
  private let label: NSTextField
  private let dots: TwinStepDots?
  private var arrow: TwinNudgingArrow?
  private let fill = TwinSetupLayers.quiet(TwinStillLayer())
  private let edge = TwinSetupLayers.quiet(TwinStillShapeLayer())
  var width: CGFloat? { didSet { if width != oldValue { needsLayout = true } } }
  var pointsDown = false { didSet { if pointsDown != oldValue || arrow == nil { makeArrow() } } }

  init(line: String, step: (index: Int, count: Int)?, palette: Palette?) {
    self.line = line
    self.step = step
    self.palette = palette
    label = TwinPermissionGuideContent.wrapping(TwinPermissionGuideContent.markdown(line, size: 13.5, color: .labelColor))
    dots = step.map { TwinStepDots(index: $0.index, count: $0.count, accent: palette?.accent ?? .accentMain) }
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerRadius = 16
    layer?.cornerCurve = .continuous
    edge.fillColor = nil
    edge.lineWidth = 1
    edge.zPosition = 10
    layer?.addSublayer(fill)
    layer?.addSublayer(edge)
    label.setAccessibilityIdentifier("importFolderGuide.line")
    addSubview(label)
    if let dots { addSubview(dots) }
    makeArrow()
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("importFolderGuide")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func makeArrow() {
    arrow?.removeFromSuperview()
    let arrow = TwinNudgingArrow(accent: palette?.accent ?? .accentMain, reduceMotion: TwinPermissionGuideContent.reduceMotion, pointsDown: pointsDown)
    addSubview(arrow)
    self.arrow = arrow
    needsLayout = true
  }

  /// After the line: 9, the spacer (6 at least), 9, the dots and 9, the arrow.
  private var trailing: CGFloat { 9 + 6 + 9 + (dots.map { $0.fittingSize.width + 9 } ?? 0) + TwinNudgingArrow.size.width }

  private func textWidth(_ total: CGFloat?) -> CGFloat {
    let natural = TwinPermissionGuideContent.naturalWidth(label)
    guard let total else { return natural }
    return max(0, min(natural, total - 28 - trailing))
  }

  override var fittingSize: NSSize {
    let tw = textWidth(width)
    let th = TwinPermissionGuideContent.height(label, width: tw)
    let h = max(th, TwinNudgingArrow.size.height, dots?.fittingSize.height ?? 0) + 24
    return NSSize(width: width ?? ceil(28 + tw + trailing), height: ceil(h))
  }

  override var intrinsicContentSize: NSSize { fittingSize }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    TwinShapes.fill(fill, bounds, radius: 16)
    fill.backgroundColor = NSColor.windowBackgroundColor.cgColor(in: appearance)
    edge.frame = bounds
    edge.path = TwinShapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 15.5)
    edge.strokeColor = NSColor.labelColor.opacity(0.12).cgColor(in: appearance)
    let tw = textWidth(width)
    let th = TwinPermissionGuideContent.height(label, width: tw)
    let mid = bounds.height / 2
    label.frame = CGRect(x: 14 - 2, y: mid - th / 2, width: tw + 4, height: th)
    var right = bounds.width - 14
    let a = TwinNudgingArrow.size
    arrow?.frame = CGRect(x: right - a.width, y: mid - a.height / 2, width: a.width, height: a.height)
    right -= a.width + 9
    if let dots {
      let ds = dots.fittingSize
      dots.frame = CGRect(x: right - ds.width, y: mid - ds.height / 2, width: ds.width, height: ds.height)
    }
  }
}

// MARK: - The options popover's state

/// Whether the twin's import sheet shows its options popover. Today's flow kept it (`ImportFlow.showOptions`) until main's
/// import redesign (a50b60fbc..73902434a) took the popover out; the twin's sheet isn't ported yet (ledger: pending), so it
/// keeps the state here, observed like the flow's own.
@MainActor @Observable
final class TwinImportOptionsState {
  static let shared = TwinImportOptionsState()
  var shown: Set<ObjectIdentifier> = []
}

extension ImportFlow {
  var twinShowsOptions: Bool {
    get { TwinImportOptionsState.shared.shown.contains(ObjectIdentifier(self)) }
    set {
      if newValue { TwinImportOptionsState.shared.shown.insert(ObjectIdentifier(self)) }
      else { TwinImportOptionsState.shared.shown.remove(ObjectIdentifier(self)) }
    }
  }
}
