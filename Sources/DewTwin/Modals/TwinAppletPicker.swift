import AppKit
import DewCore

/// "Add an applet" (Modals/Screens/AppletPickerModalView.swift's `AppletPickerModalView`, in AppKit), 740 pt on the panel
/// glass (r18, the outline): the title ("Add an applet", title bold, the grid glyph in the accent), how many places are
/// left, the search field (38 pt, r10, primary 3.5 % / 5 % with a 0.5 pt edge), then the user's most-visited sites and
/// the web apps by category as tiles (six across, 84 pt, 10 apart; the favicon 28 pt over the name, 12 pt), or "Pin
/// <address>" for a typed address. Typing filters; ↑/↓ move by row, ⇥ by tile, ⏎ or a click pins, ⎋ closes. A pinned app
/// is dimmed with a check and can't be picked; the highlight is the accent at 25 %.
@MainActor
final class TwinAppletPicker: NSView {
  private let env: CommandEnvironment
  private let app: AppState
  private var text = ""
  private var highlight = 0
  private var highlightByMouse = false
  private var restingPointer: CGPoint?
  private let visited: [AppletChoice]
  private let glass: TwinPanelGlass
  private let outline = TwinStillShapeLayer()
  private let titleIcon = TwinStillLayer()
  private let title = TwinLabel(labelWithString: "Add an applet")
  private let subtitle = TwinLabel(labelWithString: "")
  private let fieldBox = TwinStillShapeLayer()
  private let glassGlyph = TwinStillLayer()
  private var navigable: TwinNavigableField!
  private let scroll = NSScrollView()
  private let content = FlippedContent()
  private var tiles: [Tile] = []
  private var headers: [NSTextField] = []
  private let empty = TwinLabel(labelWithString: "")
  private var observation: TwinObservation?

  static let width: CGFloat = 740
  static let columns = 6
  static let tileHeight: CGFloat = 84
  static let gridSpacing: CGFloat = 10
  static let bodyHeight: CGFloat = AppletPicker.modalHeight - 170

  init(env: CommandEnvironment, app: AppState) {
    self.env = env
    self.app = app
    visited = AppletPickerSites.ranked(history: env.context.appletPickerHistory, pinnedURLs: env.context.appletURLs)
    glass = TwinPanelGlass(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    glass.cornerRadius = 18
    glass.rimInset = 1
    addSubview(glass)
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.zPosition = 5
    layer?.addSublayer(outline)
    for l in [titleIcon, glassGlyph] { l.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull()] }
    layer?.addSublayer(titleIcon)
    titleIcon.zPosition = 10
    title.font = .boldSystemFont(ofSize: 22)
    subtitle.font = .systemFont(ofSize: 13)
    subtitle.textColor = .secondaryLabelColor
    addSubview(title)
    addSubview(subtitle)
    fieldBox.lineWidth = 0.5
    fieldBox.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull()]
    layer?.addSublayer(fieldBox)
    fieldBox.zPosition = 10
    layer?.addSublayer(glassGlyph)
    glassGlyph.zPosition = 10
    navigable = TwinNavigableField(config())
    addSubview(navigable.field)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.documentView = content
    addSubview(scroll)
    empty.textColor = .secondaryLabelColor
    content.addSubview(empty)
    setAccessibilityIdentifier("appletPicker")
    restingPointer = NSEvent.mouseLocation
    highlight = firstPickable(sections.flatMap(\.choices))
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.env.context.appletPlacesLeft
      _ = self.env.context.appletURLs
      _ = self.app.palette.accent
    }, changed: { [weak self] _ in self?.rebuild() })
    rebuild()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var fittingSize: NSSize { NSSize(width: Self.width, height: headerHeight + Self.bodyHeight) }

  private var sections: [AppletPickerSection] {
    AppletPicker.sections(query: text, visited: visited, pinnedURLs: env.context.appletURLs)
  }

  private func config() -> TwinNavigableField.Config {
    let flatCount = sections.flatMap(\.choices).count
    return TwinNavigableField.Config(placeholder: "Search apps, or type an address", text: { [weak self] in self?.text ?? "" }, setText: { [weak self] value in
      guard let self, value != self.text else { return }
      self.text = value
      self.restingPointer = NSEvent.mouseLocation
      self.highlight = self.firstPickable(self.sections.flatMap(\.choices))
      self.rebuild()
    }, fontSize: 15, insertionColor: app.palette.accent, numberOfOptions: flatCount, wrapAround: false,
    highlightedIndex: { [weak self] in self?.highlight ?? 0 }, setHighlightedIndex: { [weak self] index in self?.setHighlight(index, byMouse: false) },
    allowComplete: false, choose: { [weak self] index in self?.choose(index) },
    verticalMove: { [weak self] index, down in
      guard let self else { return index }
      return Self.verticalMove(from: index, down: down, sections: self.sections)
    }, cancel: { [weak self] in self?.env.modals.dismiss() })
  }

  private func firstPickable(_ flat: [AppletChoice]) -> Int { flat.firstIndex { !$0.isPinned } ?? 0 }

  private func choose(_ index: Int) {
    let flat = sections.flatMap(\.choices)
    guard flat.indices.contains(index) else { return }
    let choice = flat[index]
    guard !choice.isPinned, env.context.appletPlacesLeft > 0 else { return }
    env.modals.dismiss()
    env.context.addApplet(choice)
  }

  private func hover(_ index: Int) {
    let pointer = NSEvent.mouseLocation
    if let resting = restingPointer, abs(pointer.x - resting.x) < 1, abs(pointer.y - resting.y) < 1 { return }
    restingPointer = nil
    guard highlight != index else { return }
    setHighlight(index, byMouse: true)
  }

  private func setHighlight(_ index: Int, byMouse: Bool) {
    highlight = index
    for (k, tile) in tiles.enumerated() { tile.setHighlighted(k == index) }
    guard !byMouse, tiles.indices.contains(index) else { return }
    restingPointer = NSEvent.mouseLocation
    // Scrolled to it (0.12 s, easing out).
    let frame = tiles[index].frame
    let visible = scroll.contentView.bounds
    var y = visible.minY
    if frame.minY < visible.minY { y = frame.minY - 20 } else if frame.maxY > visible.maxY { y = frame.maxY - visible.height + 22 }
    guard y != visible.minY else { return }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = AnimationPolicy.app.enabled ? 0.12 : 0
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      scroll.contentView.animator().setBoundsOrigin(CGPoint(x: 0, y: max(0, y)))
    }
  }

  /// The tile above / below `index` (same column, clamped to the neighbouring section's last row).
  static func verticalMove(from index: Int, down: Bool, sections: [AppletPickerSection]) -> Int {
    var rows: [[Int]] = []
    var offset = 0
    for section in sections {
      let width = section.kind == .address ? 1 : columns
      var i = 0
      while i < section.choices.count {
        rows.append(Array(offset + i ..< offset + min(i + width, section.choices.count)))
        i += width
      }
      offset += section.choices.count
    }
    guard let row = rows.firstIndex(where: { $0.contains(index) }) else { return index }
    let column = rows[row].firstIndex(of: index) ?? 0
    let target = down ? row + 1 : row - 1
    guard rows.indices.contains(target) else { return index }
    return rows[target][min(column, rows[target].count - 1)]
  }

  private func rebuild() {
    let sections = self.sections
    let flat = sections.flatMap(\.choices)
    for tile in tiles { tile.removeFromSuperview() }
    tiles = []
    for header in headers { header.removeFromSuperview() }
    headers = []
    var k = 0
    for section in sections {
      let header = TwinLabel(labelWithString: section.title)
      header.font = .systemFont(ofSize: 12.5, weight: .semibold)
      header.textColor = .secondaryLabelColor
      content.addSubview(header)
      headers.append(header)
      for choice in section.choices {
        let index = k
        let tile = Tile(app: app, choice: choice, address: section.kind == .address)
        tile.onHover = { [weak self] in self?.hover(index) }
        tile.onClick = { [weak self] in self?.choose(index) }
        tile.setHighlighted(index == highlight)
        content.addSubview(tile)
        tiles.append(tile)
        k += 1
      }
    }
    empty.isHidden = !flat.isEmpty
    empty.stringValue = "No app matches “\(text)”. Type a web address to pin any site."
    navigable?.update(config())
    needsLayout = true
  }

  private var headerHeight: CGFloat {
    24 + ceil(title.intrinsicContentSize.height) + 4 + ceil(subtitle.intrinsicContentSize.height) + 10 + 4 + 38 + 6
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    glass.frame = bounds
    outline.frame = bounds
    outline.path = TwinShapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 17.5)
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
    // The title row, centred: the glyph 9 pt before the words.
    var y: CGFloat = 24
    let ts = title.intrinsicContentSize
    var iconWidth: CGFloat = 0
    if let image = TwinSymbols.image("square.grid.3x2.fill", pointSize: 22, weight: .bold, color: app.palette.accent, appearance: appearance, scale: scale) {
      titleIcon.contents = image.image
      titleIcon.contentsScale = image.scale
      iconWidth = image.size.width
      let x = (bounds.width - (iconWidth + 9 + ts.width - 4)) / 2
      titleIcon.frame = CGRect(x: x, y: y + (ts.height - image.size.height) / 2, width: image.size.width, height: image.size.height)
      title.frame = CGRect(x: x + iconWidth + 9 - 2, y: y, width: ts.width, height: ts.height)
    }
    y += ceil(ts.height) + 4
    let left = env.context.appletPlacesLeft
    subtitle.stringValue = "\(left) \(left == 1 ? "place" : "places") left. Pick an app, or type any address."
    let ss = subtitle.intrinsicContentSize
    subtitle.frame = CGRect(x: (bounds.width - ss.width) / 2, y: y, width: ss.width, height: ss.height)
    y += ceil(ss.height) + 10 + 4
    // The field.
    let box = CGRect(x: 28, y: y, width: bounds.width - 56, height: 38)
    fieldBox.frame = bounds
    fieldBox.path = TwinShapes.continuous(box.insetBy(dx: 0.25, dy: 0.25), radius: 10)
    fieldBox.fillColor = NSColor.labelColor.opacity(ColorMath.isDark(appearance) ? 0.05 : 0.035).cgColor(in: appearance)
    fieldBox.strokeColor = NSColor.labelColor.opacity(0.06).cgColor(in: appearance)
    if let image = TwinSymbols.image("magnifyingglass", pointSize: 14, weight: .medium, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
      glassGlyph.contents = image.image
      glassGlyph.contentsScale = image.scale
      glassGlyph.frame = CGRect(x: box.minX + 12, y: box.midY - image.size.height / 2, width: image.size.width, height: image.size.height)
    }
    let fx = glassGlyph.frame.maxX + 9
    let fh = navigable.field.intrinsicContentSize.height
    // By its alignment rect, as SwiftUI places a TextField: its cell's own inset falls outside it.
    navigable.field.frame = navigable.field.frame(forAlignmentRect: CGRect(x: fx, y: box.midY - fh / 2, width: box.maxX - 12 - fx, height: fh))
    y = box.maxY + 6
    // The tiles.
    scroll.frame = CGRect(x: 0, y: y, width: bounds.width, height: Self.bodyHeight)
    let inner = bounds.width - 56
    let tileWidth = (inner - CGFloat(Self.columns - 1) * Self.gridSpacing) / CGFloat(Self.columns)
    var cy: CGFloat = 0
    var k = 0
    let sections = self.sections
    if sections.flatMap(\.choices).isEmpty {
      let es = empty.intrinsicContentSize
      empty.frame = CGRect(x: (bounds.width - es.width) / 2, y: 40, width: es.width, height: es.height)
      cy = 40 + es.height
    }
    for (s, section) in sections.enumerated() where s < headers.count {
      let header = headers[s]
      cy += 12
      let hs = header.intrinsicContentSize
      header.frame = CGRect(x: 28 - 2, y: cy, width: hs.width, height: hs.height)
      cy += hs.height + 8
      if section.kind == .address {
        if k < tiles.count { tiles[k].frame = CGRect(x: 28, y: cy, width: inner, height: 52) }
        cy += 52
        k += section.choices.count
      } else {
        for (i, _) in section.choices.enumerated() where k < tiles.count {
          let col = i % Self.columns, row = i / Self.columns
          tiles[k].frame = CGRect(x: 28 + CGFloat(col) * (tileWidth + Self.gridSpacing), y: cy + CGFloat(row) * (Self.tileHeight + Self.gridSpacing),
                                  width: tileWidth, height: Self.tileHeight)
          k += 1
        }
        let rows = (section.choices.count + Self.columns - 1) / Self.columns
        cy += CGFloat(rows) * Self.tileHeight + CGFloat(max(0, rows - 1)) * Self.gridSpacing
      }
    }
    content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(cy + 22, Self.bodyHeight))
  }

  final class FlippedContent: NSView { override var isFlipped: Bool { true } }

  /// A tile (favicon over the name), or the typed address's row ("Pin <address>", "Pin ↩").
  final class Tile: NSView {
    var onHover: (() -> Void)?
    var onClick: (() -> Void)?
    private let app: AppState
    let choice: AppletChoice
    private let address: Bool
    private let shape = TwinStillShapeLayer()
    private let favicon = TwinStillLayer()
    private let name = TwinLabel(labelWithString: "")
    private let pin = TwinLabel(labelWithString: "")
    private let pinBox = TwinStillShapeLayer()
    private let check = TwinStillLayer()
    private var highlighted = false
    private var tracking: NSTrackingArea?
    private var observation: TwinObservation?
    private var tip: TwinToolTip?

    init(app: AppState, choice: AppletChoice, address: Bool) {
      self.app = app
      self.choice = choice
      self.address = address
      super.init(frame: .zero)
      wantsLayer = true
      for l in [shape, pinBox] as [CAShapeLayer] { l.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull()]; layer?.addSublayer(l) }
      for l in [favicon, check] { l.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull()]; layer?.addSublayer(l) }
      name.lineBreakMode = address ? .byTruncatingMiddle : .byTruncatingTail
      name.maximumNumberOfLines = 1
      addSubview(name)
      pin.font = .systemFont(ofSize: address && choice.isPinned ? 12.5 : 11.5)
      pin.textColor = .secondaryLabelColor
      if address { addSubview(pin) }
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
      setAccessibilityLabel(choice.name)
      E2EViewFramesTwin.tag(self, "appletPicker.\(choice.id)")
      if !address {
        tip = TwinToolTip(on: self, app: app, text: { [choice] in choice.isPinned ? "\(choice.name) is already an applet" : choice.url.host() ?? choice.name })
      }
      observation = TwinObservation(read: { [weak self] in
        guard let self else { return }
        _ = FaviconLoader.shared.rowImage(engineImage: nil, faviconURL: self.choice.faviconURL, pageURL: self.choice.url, isPrivate: false)
      }, changed: { [weak self] _ in self?.needsLayout = true })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func setHighlighted(_ on: Bool) {
      guard on != highlighted else { return }
      highlighted = on
      needsLayout = true
    }

    private func drawFavicon(size: CGFloat, at origin: CGPoint, appearance: NSAppearance, scale: CGFloat) {
      if let image = FaviconLoader.shared.rowImage(engineImage: nil, faviconURL: choice.faviconURL, pageURL: choice.url, isPrivate: false),
         let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
        favicon.contents = cg
        favicon.contentsGravity = .resizeAspect
        favicon.frame = CGRect(origin: origin, size: CGSize(width: size, height: size))
        favicon.cornerRadius = size * 0.21
        favicon.cornerCurve = .continuous
        favicon.masksToBounds = true
      } else if let globe = TwinSymbols.image("globe", pointSize: size * 0.8, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
        favicon.contents = globe.image
        favicon.contentsGravity = .resizeAspect
        favicon.masksToBounds = false
        favicon.cornerRadius = 0
        favicon.frame = CGRect(x: origin.x + size * 0.1, y: origin.y + size * 0.1, width: size * 0.8, height: size * 0.8)
      }
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      let dark = ColorMath.isDark(appearance)
      let accent = app.palette.accent
      let lit = highlighted && !choice.isPinned
      shape.frame = bounds
      shape.path = TwinShapes.continuous(bounds.insetBy(dx: 0.25, dy: 0.25), radius: 12)
      if address {
        shape.fillColor = (lit ? accent.opacity(0.25) : .clear).cgColor(in: appearance)
        shape.strokeColor = nil
        drawFavicon(size: 24, at: CGPoint(x: 14, y: (bounds.height - 24) / 2), appearance: appearance, scale: scale)
        let text = NSMutableAttributedString(string: "Pin ", attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor])
        text.append(NSAttributedString(string: choice.name, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.labelColor]))
        name.attributedStringValue = text
        pin.stringValue = choice.isPinned ? "Already an applet" : "Pin ↩"
        let ps = pin.intrinsicContentSize
        let pinFrame = CGRect(x: bounds.width - 14 - (ps.width - 4) - (choice.isPinned ? 0 : 12), y: (bounds.height - ps.height - 4) / 2,
                              width: ps.width - 4 + (choice.isPinned ? 0 : 12), height: ps.height + 4)
        pin.frame = CGRect(x: pinFrame.minX + (choice.isPinned ? 0 : 6) - 2, y: pinFrame.minY + 2, width: ps.width, height: ps.height)
        pinBox.isHidden = choice.isPinned
        pinBox.frame = bounds
        pinBox.path = TwinShapes.continuous(pinFrame.insetBy(dx: 0.25, dy: 0.25), radius: 5)
        pinBox.fillColor = nil
        pinBox.strokeColor = NSColor.secondaryLabelColor.opacity(0.5).cgColor(in: appearance)
        pinBox.lineWidth = 0.5
        let ns = name.intrinsicContentSize
        name.frame = CGRect(x: 14 + 24 + 12 - 2, y: (bounds.height - ns.height) / 2, width: max(0, min(ns.width, pinFrame.minX - 8 - 50 + 4)), height: ns.height)
        check.isHidden = true
        return
      }
      shape.fillColor = (lit ? accent.opacity(0.25) : NSColor.labelColor.opacity(dark ? 0.05 : 0.04)).cgColor(in: appearance)
      shape.strokeColor = lit ? nil : NSColor.labelColor.opacity(dark ? 0.06 : 0.05).cgColor(in: appearance)
      shape.lineWidth = 0.5
      name.attributedStringValue = NSAttributedString(string: choice.name, attributes: [
        .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor.opacity(lit ? 1 : 0.72),
      ])
      let ns = name.intrinsicContentSize
      let stack = 28 + 9 + ns.height
      let top = (bounds.height - stack) / 2
      drawFavicon(size: 28, at: CGPoint(x: (bounds.width - 28) / 2, y: top), appearance: appearance, scale: scale)
      let nameWidth = min(ns.width, bounds.width - 12 + 4)
      name.frame = CGRect(x: (bounds.width - nameWidth) / 2, y: top + 28 + 9, width: nameWidth, height: ns.height)
      for view in [name] as [NSView] { view.alphaValue = choice.isPinned ? 0.45 : 1 }
      favicon.opacity = choice.isPinned ? 0.45 : 1
      // A pinned app's check: 7.5 pt heavy, readable on the accent circle (14 pt), 7 pt in.
      check.isHidden = !choice.isPinned
      if choice.isPinned {
        let size: CGFloat = 14
        let renderer = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
          accent.setFill()
          NSBezierPath(ovalIn: rect).fill()
          if let mark = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
              .withSymbolConfiguration(.init(pointSize: 7.5, weight: .heavy).applying(.init(paletteColors: [NSColor.white.readable(on: accent, minimum: Contrast.icon)]))) {
            mark.draw(in: CGRect(x: (size - mark.size.width) / 2, y: (size - mark.size.height) / 2, width: mark.size.width, height: mark.size.height))
          }
          return true
        }
        check.contents = renderer.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: AffineTransform(scale: scale)])
        check.frame = CGRect(x: bounds.width - 7 - size, y: 7, width: size, height: size)
      }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { onHover?() }
    override func mouseMoved(with event: NSEvent) { onHover?() }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
  }
}
