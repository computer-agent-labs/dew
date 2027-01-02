import AppKit
import DewCore

// `dew://unpacked-extensions` in AppKit (Extensions/UnpackedExtensionsPage.swift's `UnpackedExtensionsPageView`): the
// other browsers' extensions from folders (developer mode's "Load unpacked"), to add one by one. It lists the import's
// record (`ExtensionsSystem.unpackedOfferForPage`, `unpackedRecord`) and never opens a folder: only Add reads it. The
// page card draws it over New Page's backdrop (`PageCard`).

/// "From folders on your Mac" (`UnpackedExtensionsPageView`): in a scroll view, a column up to 640 pt wide, 32 pt in at the
/// sides, 64 pt down and 40 pt over the bottom, centered: the header (26 pt bold; 10 pt; which browsers and why nothing is
/// added until picked, 14 pt gray), 18 pt, then the list on a card (Background 2, r14, a 0.5 pt `line` inside its
/// edge) with a row per extension, 18 pt, and two lines under it (12.5 pt gray, 4 pt apart); with
/// none, one line saying where they come from (13.5 pt gray).
@MainActor
final class UnpackedExtensionsPage: NSView {
  private let app: AppState
  private let system: ExtensionsSystem
  private let scroll = NSScrollView()
  private let document = UnpackedFlipped()
  private let title = UnpackedText.wrapping("From folders on your Mac", size: 26, weight: .bold)
  private let intro = UnpackedText.wrapping("", size: 14, color: .textSecondary)
  /// "Adds to <profile>" under the intro, 10 pt below it, when every row lands in the same profiles (none with one
  /// profile).
  private let profile: UnpackedProfileMenu
  private let empty = UnpackedText.wrapping(
    "No extensions from folders on this Mac. When you import from another browser, the ones you loaded there with developer mode show up here.",
    size: 13.5, color: .textSecondary)
  private let card = UnpackedCard()
  private let note1 = UnpackedText.wrapping("Nothing is copied: each stays in its folder, and your changes there show up after Dew restarts.",
                                                size: 12.5, color: .textSecondary)
  private let note2 = UnpackedText.wrapping("Back here any time from the Extensions manager.", size: 12.5,
                                                color: .textSecondary)
  private var rows: [UnpackedRow] = []
  /// The Add button under the pointer, by its extension's id (`ScrollHover`): AppKit sends no entry or exit to a button
  /// the page scrolled under or out from under a still pointer (one kept "Remove", or the one under it stayed plain), so
  /// a scroll and a button's entry or exit read it from the pointer. Only in the key window, as the buttons' own
  /// tracking was.
  private lazy var hover: ScrollHover<String> = ScrollHover(scroll, pointer: .frontmost, row: { [weak self] sample in
    guard let self, self.window?.isKeyWindow == true else { return nil }
    return sample.row(in: self.rows.map(\.addButton))?.itemID
  }, changed: { [weak self] old, new in
    for row in self?.rows ?? [] where row.id == old || row.id == new { row.addButton.setHover(row.id == new) }
  })
  private var builtIDs: [String] = []
  /// The rows opened to Chrome's lines (`expanded`).
  private var expanded: Set<String> = []
  private var observation: StateObservation?
  /// Under the page card's band (`.padding(.top, topInset)`).
  private(set) var topInset: CGFloat = 0

  /// The band's height, the page moving down or up with it on the card's `animation`.
  func setTopInset(_ inset: CGFloat, animation: Animation?) {
    guard inset != topInset else { return }
    topInset = inset
    let frame = CGRect(x: 0, y: inset, width: bounds.width, height: max(0, bounds.height - inset))
    if animation == nil || scroll.frame == .zero { scroll.frame = frame } else { LayerMotion.set(scroll, frame: frame, animation: animation) }
    needsLayout = true
  }
  /// `peekCutBack`: clipped to its bounds inset by a Peek's inset, rounded; the page keeps its size.
  private let cutMask = StillShapeLayer()

  /// Cut back by `inset` with `radius` corners, moved on `animation` (the Peek's spring).
  func cut(inset: CGFloat, radius: CGFloat, animation: Animation?) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    cutMask.frame = bounds
    cutMask.fillColor = NSColor.black.cgColor
    if layer?.mask !== cutMask { layer?.mask = cutMask }
    CATransaction.commit()
    let rect = bounds.insetBy(dx: inset, dy: inset)
    // `PeekCutBack`: a rounded rect in the window's corner style.
    let path = Shapes.roundedRect(rect, radius: min(radius, rect.width / 2, rect.height / 2))
    LayerMotion.set(cutMask, path: path, animation: animation)
  }

  init(app: AppState, system: ExtensionsSystem) {
    self.app = app
    self.system = system
    profile = UnpackedProfileMenu(app: app, system: system)
    super.init(frame: .zero)
    card.app = app
    wantsLayer = true
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = false
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    scroll.documentView = document
    addSubview(scroll)
    _ = hover
    for view in [title, intro, profile, empty, card, note1, note2] as [NSView] { document.addSubview(view) }
    ViewAnchors.tag(scroll, "unpacked.page")
    ViewAnchors.tag(profile, "unpacked.profile")
    ViewAnchors.tag(card, "unpacked.list")
    observation = StateObservation(read: { [weak self] in
      guard let self else { return }
      let offer = self.system.unpackedOfferForPage()
      _ = offer.items
      _ = self.system.unpackedRecord.entries
      _ = self.system.profiles
      _ = self.app.palette.accent
      _ = self.app.palette.levels
    }, changed: { [weak self] motion in self?.refresh(motion) })
    refresh(nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func removeFromSuperview() {
    observation?.cancel()
    super.removeFromSuperview()
  }

  /// "Extensions you loaded in Chrome or Arc with developer mode…" (the browsers they came from, or "another browser").
  private var introText: String {
    let browsers = Array(Set(system.unpackedRecord.entries.map(\.browser))).sorted()
    let named = browsers.isEmpty ? "another browser" : browsers.formatted(.list(type: .or))
    return "Extensions you loaded in \(named) with developer mode. Each runs code from its folder, with everything it asks for, so nothing is added until you pick it."
  }

  private func refresh(_ motion: Animation?) {
    let offer = system.unpackedOfferForPage()
    intro.stringValue = introText
    let items = offer.items
    let ids = items.map(\.id)
    // Rows by id (`ForEach` by id): kept and updated in place, so a row's button keeps its hover and its spinner.
    if ids != builtIDs {
      let kept = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      var next: [UnpackedRow] = []
      for item in items {
        if let row = kept[item.id] {
          next.append(row)
        } else {
          let row = UnpackedRow(app: app, id: item.id) { [weak self] id in self?.toggleExpanded(id) }
          row.addButton.pointerCrossed = { [weak self] in self?.hover.sync() }
          card.addSubview(row)
          next.append(row)
        }
      }
      let live = Set(next.map { ObjectIdentifier($0) })
      for row in rows where !live.contains(ObjectIdentifier(row)) {
        if hover.current == row.id { hover.forget() }
        row.removeFromSuperview()
      }
      rows = next
      builtIDs = ids
    }
    // With Personal alone, no chip and no row's target: everything lands there.
    let names = system.namesProfiles
    let profileIDs = system.profiles.map(\.id)
    let shared = UnpackedProfileMenu.sharedTarget(offer, profiles: profileIDs)
    profile.isHidden = items.isEmpty || shared == nil || !names
    if let shared, names { profile.update(target: shared, ids: Set(ids), prefix: "Adds to") }
    for (k, item) in items.enumerated() {
      let browser = system.unpackedRecord.entries.first { $0.id == item.id }?.browser
      rows[k].update(item: item, offer: offer, browser: browser, open: expanded.contains(item.id), last: k == items.count - 1,
                     profile: shared == nil && names ? UnpackedProfileMenu.target(item.ext.landing(among: profileIDs).profiles, profiles: profileIDs) : nil)
    }
    let none = items.isEmpty
    empty.isHidden = !none
    card.isHidden = none
    note1.isHidden = none
    note2.isHidden = none
    needsLayout = true
  }

  /// The chevron: Chrome's lines open or close on a 0.18 s ease-in-out at the app's length (`Motion.scaled`), not the
  /// app's policy, so it runs with animations off too; the motions below aren't gated either.
  private func toggleExpanded(_ id: String) {
    if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    let motion: Animation? = Motion.scaled(.easeInOut(duration: 0.18))
    for row in rows where row.id == id { row.setOpen(expanded.contains(id), animation: motion) }
    place(animation: motion)
  }

  override func layout() {
    super.layout()
    // Set here only when not moving with the band (`setTopInset`).
    let frame = CGRect(x: 0, y: topInset, width: bounds.width, height: max(0, bounds.height - topInset))
    if scroll.layer?.animationKeys()?.isEmpty ?? true, scroll.frame != frame { scroll.frame = frame }
    place(animation: nil)
  }

  /// The column's parts, top down; with `animation`, the rows and what's under them move on it.
  private func place(animation: Animation?) {
    let full = scroll.contentSize.width
    let width = max(0, min(640, full - 64))
    let x = (full - width) / 2
    var y: CGFloat = 64
    title.textColor = .textPrimary
    let th = UnpackedText.height(title, width: width)
    UnpackedText.place(title, x: x, y: y, width: width, height: th)
    y += th + 10
    let ih = UnpackedText.height(intro, width: width)
    UnpackedText.place(intro, x: x, y: y, width: width, height: ih)
    y += ih
    if !profile.isHidden {
      let ps = profile.size
      profile.frame = CGRect(x: x, y: y + 10, width: ps.width, height: ps.height)
      y += 10 + ps.height
    }
    y += 18
    if !empty.isHidden {
      let eh = UnpackedText.height(empty, width: width)
      UnpackedText.place(empty, x: x, y: y, width: width, height: eh)
      y += eh
    } else {
      var ry: CGFloat = 0
      var frames: [CGRect] = []
      for row in rows {
        let h = row.height(width: width)
        frames.append(CGRect(x: 0, y: ry, width: width, height: h))
        ry += h
      }
      let cardFrame = CGRect(x: x, y: y, width: width, height: ry)
      move(card, to: cardFrame, animation: animation)
      for (row, frame) in zip(rows, frames) { move(row, to: frame, animation: animation) }
      y += ry + 18
      let n1 = UnpackedText.height(note1, width: width), n2 = UnpackedText.height(note2, width: width)
      move(note1, to: CGRect(x: x - 2, y: y, width: width + 4, height: n1), animation: animation)
      y += n1 + 4
      move(note2, to: CGRect(x: x - 2, y: y, width: width + 4, height: n2), animation: animation)
      y += n2
    }
    y += 40
    let docFrame = CGRect(x: 0, y: 0, width: full, height: max(y, scroll.contentSize.height))
    if document.frame != docFrame { document.frame = docFrame }
  }

  private func move(_ view: NSView, to frame: CGRect, animation: Animation?) {
    if view.frame == .zero || animation == nil { view.frame = frame } else { LayerMotion.set(view, frame: frame, animation: animation, gated: false) }
  }
}

/// A flipped plain view (the document, the card's rows' parent).
final class UnpackedFlipped: NSView {
  override var isFlipped: Bool { true }
}

/// The list's card: Background 2, r14, a 0.5 pt `line` inside its edge (`strokeBorder`).
/// Drawn by its own layer, so its edge follows its frame as the rows open and close.
@MainActor
final class UnpackedCard: NSView {
  weak var app: AppState?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 14
    layer?.cornerCurve = .continuous
    layer?.borderWidth = 0.5
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.backgroundColor = (app?.palette.levels.background2 ?? .clear).cgColor(in: appearance)
    layer?.borderColor = NSColor.line.cgColor(in: appearance)
    CATransaction.commit()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// An extension's row (`row`): 16 pt in, 12 down; its icon (32 pt, r8), 12 pt, its name (14.5 pt semibold, one line) and,
/// when it was off there, "off in <browser>" (12 pt tertiary, 6 pt after), with under it (2 pt) why it failed (12.5 pt
/// orange, two lines) or what it can reach in a few words (12.5 pt gray, one line); then the chevron (22 pt; it turns
/// over when open) and Add (92 × 28), 12 apart. Open, Chrome's lines under it, 8 pt down and 44 pt in. A hairline (primary
/// 6 %, 60 pt in) under every row but the last.
@MainActor
final class UnpackedRow: NSView {
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  let id: String
  private let app: AppState
  private let icon = StillLayer()
  private let name = UnpackedText.line("", size: 14.5, weight: .semibold)
  private let off = UnpackedText.line("", size: 12, color: .textTertiary)
  /// "to <profile>" after the name, when the rows land in different profiles.
  private let profile: UnpackedProfileMenu
  private let summary = UnpackedText.line("", size: 12.5, color: .textSecondary)
  private let failed = UnpackedText.wrapping("", size: 12.5, color: .warningInk)
  private let chevron: UnpackedChevron
  private let add: UnpackedAddButton
  /// Add, whose hover the page keeps (`ScrollHover`).
  var addButton: UnpackedAddButton { add }
  private let details = UnpackedDetails()
  /// Pinned to the row's bottom (it rides along as the row opens).
  private let divider = UnpackedFlipped()
  private var item: ImportFolderExtensions.Item?
  private var last = true
  /// The icon as last drawn: redrawn only for another file, appearance or scale (not read from disk every layout).
  private var iconKey = ""
  private(set) var isOpen = false

  init(app: AppState, id: String, toggle: @escaping (String) -> Void) {
    self.id = id
    self.app = app
    chevron = UnpackedChevron { toggle(id) }
    add = UnpackedAddButton(app: app)
    profile = UnpackedProfileMenu(app: app, system: app.extensions)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(icon)
    failed.maximumNumberOfLines = 2
    failed.lineBreakMode = .byTruncatingTail
    failed.cell?.truncatesLastVisibleLine = true
    for view in [name, off, profile, summary, failed, chevron, add, details] as [NSView] { addSubview(view) }
    profile.isHidden = true
    details.isHidden = true
    divider.wantsLayer = true
    divider.autoresizingMask = [.width, .minYMargin]
    addSubview(divider)
    ViewAnchors.tag(self, "unpacked.row.\(id)")
    ViewAnchors.tag(chevron, "unpacked.expand.\(id)")
    ViewAnchors.tag(add, "unpacked.add.\(id)")
    ViewAnchors.tag(details, "unpacked.details.\(id)")
    ViewAnchors.tag(failed, "unpacked.failed.\(id)")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// `profile`: the profiles it lands in, when the rows don't all land in the same ones (nil: the page's header says it).
  func update(item: ImportFolderExtensions.Item, offer: ImportFolderExtensions, browser: String?, open: Bool, last: Bool,
              profile target: Set<UUID>? = nil) {
    self.item = item
    self.last = last
    profile.isHidden = target == nil
    if let target { profile.update(target: target, ids: [item.id], prefix: "to") }
    name.stringValue = item.ext.name
    off.isHidden = item.ext.isEnabled
    off.stringValue = "off in \(browser ?? "the other browser")"
    if case .failed(let reason) = item.state {
      failed.stringValue = reason
      failed.isHidden = false
      summary.isHidden = true
    } else {
      summary.stringValue = ExtensionPermissionMessages.summary(item.lines)
      summary.isHidden = false
      failed.isHidden = true
    }
    let accent = app.palette.accent
    add.update(item: item, offer: offer, accent: accent)
    details.update(item: item, accent: accent, levels: app.palette.levels)
    if open != isOpen { setOpen(open, animation: nil) }
    needsLayout = true
  }

  /// Chrome's lines shown or not (`if open { details(item) }`: faded in and out on the change's animation).
  func setOpen(_ open: Bool, animation: Animation?) {
    isOpen = open
    chevron.setOpen(open, animation: animation)
    if open {
      details.isHidden = false
      if let animation, let layer = details.layer {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 0
        CATransaction.commit()
        LayerMotion.set(layer, "opacity", to: 1, animation: animation, gated: false)
      }
    } else if let animation, let layer = details.layer {
      LayerMotion.set(layer, "opacity", to: 0, animation: animation, gated: false)
      DispatchQueue.main.asyncAfter(deadline: .now() + animation.duration) { [weak self] in
        guard let self, !self.isOpen else { return }
        self.details.isHidden = true
        self.details.layer?.opacity = 1
      }
    } else {
      details.isHidden = true
    }
    needsLayout = true
  }

  private var headerHeight: CGFloat {
    let nameH = UnpackedText.size(name).height
    let second = failed.isHidden ? UnpackedText.size(summary).height : UnpackedText.height(failed, width: textWidth(lastWidth))
    return max(32, max(28, nameH + 2 + second))
  }

  private var lastWidth: CGFloat = 0

  /// The text column: what's left between the icon (32 + 12) and the chevron and Add (12 + 22 + 12 + 92), 16 in each side.
  private func textWidth(_ width: CGFloat) -> CGFloat { max(0, width - 32 - 16 - 12 - 12 - 22 - 12 - 92 - 16) }

  func height(width: CGFloat) -> CGFloat {
    lastWidth = width
    var h = 12 + headerHeight + 12
    if isOpen { h += 8 + details.height(width: max(0, width - 32 - 44)) }
    return h
  }

  override func layout() {
    super.layout()
    lastWidth = bounds.width
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let header = headerHeight
    let midY = 12 + header / 2
    // The icon: its own image fitted in 32 pt and cut to r8, or the puzzle piece on Background 3.
    let box = CGRect(x: 16, y: midY - 16, width: 32, height: 32)
    icon.frame = box
    icon.cornerRadius = 8
    icon.cornerCurve = .continuous
    icon.masksToBounds = true
    let key = "\(item?.ext.iconFile?.path ?? "-")|\(appearance.name.rawValue)|\(scale)"
    if key == iconKey {
      // Drawn already.
    } else if let file = item?.ext.iconFile, let image = NSImage(contentsOf: file) {
      iconKey = key
      icon.contents = Raster.draw(size: box.size, scale: scale, appearance: appearance) {
        NSGraphicsContext.current?.imageInterpolation = .high
        let fit = image.size.width > 0 && image.size.height > 0 ? min(32 / image.size.width, 32 / image.size.height) : 1
        let s = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        image.draw(in: CGRect(x: (32 - s.width) / 2, y: (32 - s.height) / 2, width: s.width, height: s.height))
      }
      icon.backgroundColor = nil
    } else {
      iconKey = key
      icon.backgroundColor = app.palette.levels.background3.cgColor(in: appearance)
      if let g = SymbolImages.image("puzzlepiece.extension.fill", pointSize: 17, color: .textSecondary, appearance: appearance, scale: scale) {
        icon.contents = Raster.draw(size: box.size, scale: scale, appearance: appearance) {
          NSImage(cgImage: g.image, size: g.size).draw(in: CGRect(x: (32 - g.size.width) / 2, y: (32 - g.size.height) / 2,
                                                                  width: g.size.width, height: g.size.height))
        }
      }
    }
    icon.contentsScale = scale
    // From the right: Add (92 × 28), 12 pt, the chevron (22 pt).
    add.frame = CGRect(x: bounds.width - 16 - 92, y: midY - 14, width: 92, height: 28)
    chevron.frame = CGRect(x: add.frame.minX - 12 - 22, y: midY - 11, width: 22, height: 22)
    let tx = box.maxX + 12
    let tw = max(0, chevron.frame.minX - 12 - tx)
    let nameH = UnpackedText.size(name).height
    let second = failed.isHidden ? UnpackedText.size(summary).height : UnpackedText.height(failed, width: tw)
    let top = midY - (nameH + 2 + second) / 2
    let ns = UnpackedText.size(name)
    let offW = off.isHidden ? 0 : UnpackedText.size(off).width + 6
    let menuW = profile.isHidden ? 0 : profile.size.width + 6
    let nameW = min(ns.width, max(0, tw - offW - menuW))
    name.textColor = .textPrimary
    UnpackedText.place(name, x: tx, y: top, width: nameW)
    if !off.isHidden {
      let os = UnpackedText.size(off)
      UnpackedText.place(off, x: tx + nameW + 6, y: top + (nameH - os.height) / 2, width: min(os.width, max(0, tw - nameW - 6)))
    }
    if !profile.isHidden {
      let ps = profile.size
      profile.frame = CGRect(x: tx + nameW + offW + 6, y: top + (nameH - ps.height) / 2, width: ps.width, height: ps.height)
    }
    if failed.isHidden {
      summary.textColor = .textSecondary
      UnpackedText.place(summary, x: tx, y: top + nameH + 2, width: tw)
    } else {
      failed.textColor = app.palette.levels.ink(.warning)
      UnpackedText.place(failed, x: tx, y: top + nameH + 2, width: tw, height: second)
    }
    if isOpen {
      let dx: CGFloat = 16 + 44
      let dw = max(0, bounds.width - 16 - dx)
      details.frame = CGRect(x: dx, y: 12 + header + 8, width: dw, height: details.height(width: dw))
    }
    divider.isHidden = last
    divider.frame = CGRect(x: 60, y: bounds.height - 0.5, width: max(0, bounds.width - 60), height: 0.5)
    divider.layer?.backgroundColor = NSColor.line.cgColor(in: appearance)
  }
}

/// The chevron (`chevron.down`, 11 pt semibold, gray) in 22 pt, turned over when open on the change's animation; a
/// `.dewPlain` button (the pointing hand), "Show details" / "Hide details" to VoiceOver.
@MainActor
final class UnpackedChevron: NSView {
  /// Takes the first click into a window that isn't key (`StandardButton`'s note).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  private let glyph = StillLayer()
  private let action: () -> Void
  private var open = false

  init(action: @escaping () -> Void) {
    self.action = action
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(glyph)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel("Show details")
    Pointer.button(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func accessibilityChildren() -> [Any]? { [] }
  override func accessibilityPerformPress() -> Bool { action(); return true }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { action() } }

  func setOpen(_ open: Bool, animation: Animation?) {
    guard open != self.open else { return }
    self.open = open
    setAccessibilityLabel(open ? "Hide details" : "Show details")
    LayerMotion.replace(glyph, "transform.rotation.z", to: open ? CGFloat.pi : 0, animation: animation, gated: false)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    guard let g = SymbolImages.image("chevron.down", pointSize: 11, weight: .semibold, color: .textSecondary, appearance: appearance, scale: scale)
    else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    g.apply(to: glyph)
    glyph.bounds = CGRect(origin: .zero, size: g.size)
    glyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
    CATransaction.commit()
  }
}

/// Add (the accent capsule, "Add" 13 pt semibold white), a small spinner while it adds or takes it out, then "✓ Added" /
/// "✓ Added, off" in green on green at 12 % (hovered, for one Dew added from here: "Remove" in red on red at 12 %, which
/// takes it out of Dew; one Dew didn't add can't be turned off here), 92 × 28. A `.dewPlain` button: the pointing hand
/// while it takes clicks (Add, and an added one Dew can take out), the arrow while busy or added by someone else; the
/// added one says in Dew's tooltip what a click does.
@MainActor
final class UnpackedAddButton: NSView {
  /// Takes the first click into a window that isn't key (`StandardButton`'s note).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  private let app: AppState
  private let capsule = StillLayer()
  private let label = UnpackedText.line("", size: 13, weight: .semibold)
  private let spinner = NSProgressIndicator()
  private var item: ImportFolderExtensions.Item?
  private weak var offer: ImportFolderExtensions?
  private var hovering = false
  /// The pointer came onto or left the button: the page reads the hover again from where it is (`ScrollHover`). Unset,
  /// its own entry and exit set it.
  var pointerCrossed: (() -> Void)?
  /// The extension shown, the button's key in the page's hover.
  var itemID: String? { item?.id }
  private var removable = false
  /// Add's capsule (`theme.accent`), read by the page's observation (`update`), not in `layout()`.
  private var accent: NSColor = .accentMain
  private var tip: ToolTip?
  private var tracking: NSTrackingArea?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(capsule)
    addSubview(label)
    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isIndeterminate = true
    spinner.isHidden = true
    addSubview(spinner)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    tip = ToolTip(on: self, app: app, text: { [weak self] in
      guard let self, self.item?.state == .added else { return "" }
      return self.removable ? "Remove it from Dew" : "It's already in Dew"
    })
    Pointer.button(self) { [weak self] in self?.takesClicks ?? false }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func accessibilityChildren() -> [Any]? { [] }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if tracking == nil {
      // Pointer action: none — the hover look
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }
  }

  /// Hovered or not: an added one Dew can take out reads "Remove" in red.
  func setHover(_ on: Bool) {
    guard on != hovering else { return }
    hovering = on
    needsLayout = true
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { if let pointerCrossed { pointerCrossed() } else { setHover(true) } }
  // Pointer action: none — the hover look
  override func mouseMoved(with event: NSEvent) {
    guard !hovering, item?.state == .added else { return }
    hovering = true
    needsLayout = true
  }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { if let pointerCrossed { pointerCrossed() } else { setHover(false) } }

  func update(item: ImportFolderExtensions.Item, offer: ImportFolderExtensions, accent: NSColor) {
    // An added item's button starts unhovered: no "Remove" until the pointer moves on it.
    if item.state == .added, self.item?.state != .added { hovering = false }
    let took = takesClicks
    self.item = item
    self.offer = offer
    self.accent = accent
    removable = item.state == .added && offer.canTurnOff(item.id)
    // The hand comes and goes under a still pointer as it turns busy, added or removable (a cursor update comes only on
    // entry).
    if takesClicks != took { Pointer.refresh(self) }
    needsLayout = true
  }

  /// Takes clicks unless busy, or added by someone else (`.disabled(!removable)`).
  private var takesClicks: Bool {
    guard let item else { return false }
    if item.state.isBusy { return false }
    return item.state != .added || removable
  }

  override func hitTest(_ point: NSPoint) -> NSView? { isHidden || !frame.contains(point) ? nil : self }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}

  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    press()
  }

  override func accessibilityPerformPress() -> Bool { press(); return true }

  private func press() {
    guard takesClicks, let item, let offer else { return }
    Task { await offer.toggle(item.id) }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    guard let item else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // A capsule: the layer's own background in Core Animation's continuous corner (Shapes.fill; a circular corner was
    // 44-168 px off the reference capture).
    Shapes.fill(capsule, bounds, radius: bounds.height / 2)
    if item.state.isBusy {
      capsule.isHidden = true
      label.isHidden = true
      spinner.isHidden = false
      spinner.startAnimation(nil)
      let s = spinner.fittingSize
      spinner.frame = CGRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
    } else {
      spinner.stopAnimation(nil)
      spinner.isHidden = true
      capsule.isHidden = false
      label.isHidden = false
      if item.state == .added {
        let removing = removable && hovering
        let color: NSColor = removing ? app.palette.levels.ink(.error) : app.palette.levels.ink(.success)
        label.stringValue = removing ? "Remove" : item.landsOn ? "✓ Added" : "✓ Added, off"
        label.textColor = color
        capsule.backgroundColor = (removing ? NSColor.failure : .success).tint(.faint).cgColor(in: appearance)
      } else {
        label.stringValue = "Add"
        label.textColor = .white // color: words on the accent
        capsule.backgroundColor = accent.cgColor(in: appearance)
      }
      let s = UnpackedText.size(label)
      UnpackedText.place(label, x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width)
    }
    setAccessibilityLabel(item.state.isBusy ? "" : label.stringValue)
    setAccessibilityEnabled(takesClicks)
    CATransaction.commit()
  }
}

/// Chrome's lines (`details`): each "•  <line>" (12.5 pt, wrapping), or "It asks for no special access."; then the folder
/// (12 pt gray, one line, cut in the middle) and "Show in Finder" (12 pt medium, the accent, a `.dewPlain` button), 8 apart,
/// 2 pt further down; 5 pt between them all, 10 pt in, on Background 3, r8.
@MainActor
final class UnpackedDetails: NSView {
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  private let fill = StillLayer()
  private var lines: [NSTextField] = []
  private let path = UnpackedText.line("", size: 12, color: .textSecondary)
  private let finder = UnpackedLink(title: "Show in Finder")
  private var folder: URL?
  private var shownLines: [String]?
  /// The theme's levels, from the page that shows it.
  private var levels: ThemeLevels = .fixed

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.addSublayer(fill)
    path.lineBreakMode = .byTruncatingMiddle
    addSubview(path)
    addSubview(finder)
    finder.action = { [weak self] in
      guard let folder = self?.folder else { return }
      NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func update(item: ImportFolderExtensions.Item, accent: NSColor, levels: ThemeLevels) {
    self.levels = levels
    let texts = item.lines.isEmpty ? ["It asks for no special access."] : item.lines.map { "•  \($0)" }
    if texts != shownLines {
      shownLines = texts
      for line in lines { line.removeFromSuperview() }
      lines = texts.map { UnpackedText.wrapping($0, size: 12.5) }
      for line in lines { addSubview(line) }
    }
    folder = item.ext.folder
    path.stringValue = folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? ""
    path.isHidden = folder == nil
    finder.isHidden = folder == nil
    finder.color = accent
    needsLayout = true
  }

  func height(width: CGFloat) -> CGFloat {
    let inner = max(0, width - 20)
    var h: CGFloat = 0
    for (k, line) in lines.enumerated() { h += (k > 0 ? 5 : 0) + UnpackedText.height(line, width: inner) }
    if folder != nil { h += 5 + 2 + max(UnpackedText.size(path).height, finder.intrinsicContentSize.height) }
    return h + 20
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    Shapes.fill(fill, bounds, radius: 8)
    fill.backgroundColor = levels.background3.cgColor(in: appearance)
    CATransaction.commit()
    let inner = max(0, bounds.width - 20)
    var y: CGFloat = 10
    for (k, line) in lines.enumerated() {
      if k > 0 { y += 5 }
      line.textColor = .textPrimary
      let h = UnpackedText.height(line, width: inner)
      UnpackedText.place(line, x: 10, y: y, width: inner, height: h)
      y += h
    }
    if folder != nil {
      y += 5 + 2
      let fs = finder.intrinsicContentSize
      let ps = UnpackedText.size(path)
      let rowH = max(ps.height, fs.height)
      let pathW = min(ps.width, max(0, inner - 8 - fs.width))
      path.textColor = .textSecondary
      UnpackedText.place(path, x: 10, y: y + (rowH - ps.height) / 2, width: pathW)
      finder.frame = CGRect(x: 10 + pathW + 8, y: y + (rowH - fs.height) / 2, width: fs.width, height: fs.height)
    }
  }
}

/// A text button (`Button(title).buttonStyle(.dewPlain)` in a color): no press look, the pointing hand.
@MainActor
final class UnpackedLink: NSView {
  /// Takes the first click into a window that isn't key (`StandardButton`'s note).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  private let label: NSTextField
  var action: (() -> Void)?
  var color: NSColor = .accentMain { didSet { label.textColor = color } }

  init(title: String) {
    label = UnpackedText.line(title, size: 12, weight: .medium)
    super.init(frame: .zero)
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(title)
    Pointer.button(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize { UnpackedText.size(label) }
  override func accessibilityChildren() -> [Any]? { [] }
  override func accessibilityPerformPress() -> Bool { action?(); return true }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() } }

  override func layout() {
    super.layout()
    label.textColor = color
    UnpackedText.place(label, x: 0, y: 0, width: bounds.width)
  }
}

/// "Adds to all profiles ⌄" (`UnpackedExtensionsPageView.profileMenu`): where Add lands each extension, as a header
/// row's list button (`HeaderWordButton`, design rule K1). With several profiles its ⌄ opens the profiles menu
/// (`ExtensionsSystem.profilesMenu`): "All profiles", or one or several ticked, never none (`setUnpackedProfiles`). With
/// one profile the page shows none.
@MainActor
final class UnpackedProfileMenu: NSView {
  private weak var app: AppState?
  private weak var system: ExtensionsSystem?
  private let button = HeaderWordButton("", .list, identifier: "unpackedExtensions.profile")
  private var target: Set<UUID> = []
  private var ids: Set<String> = []

  init(app: AppState?, system: ExtensionsSystem?) {
    self.app = app
    self.system = system
    super.init(frame: .zero)
    addSubview(button)
    button.action = { [weak self] in self?.openMenu() }
    button.opensMenu { [weak self] in self?.menuItems ?? [] }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }


  /// Where every row lands, when they all land in the same profiles (else each row says its own); empty: all of them.
  static func sharedTarget(_ offer: ImportFolderExtensions, profiles: [UUID]) -> Set<UUID>? {
    let targets = Set(offer.items.map { target($0.ext.landing(among: profiles).profiles, profiles: profiles) })
    return targets.count == 1 ? targets.first : nil
  }

  /// The profiles a row lands in (`ImportedExtension.landing(among:)`, as Add lands it), or every profile (empty) when
  /// that's all of them.
  static func target(_ landsIn: Set<UUID>, profiles: [UUID]) -> Set<UUID> {
    let named = landsIn.intersection(profiles)
    return named.isEmpty || named.count == profiles.count ? [] : named
  }

  /// Where a row lands, in words: "all profiles" or the profiles' names.
  private func targetName(_ profiles: Set<UUID>) -> String {
    let all = system?.profiles ?? []
    if profiles.isEmpty { return "all profiles" }
    return all.filter { profiles.contains($0.id) }.map(\.name).formatted(.list(type: .and))
  }

  func update(target: Set<UUID>, ids: Set<String>, prefix text: String) {
    self.target = target
    self.ids = ids
    button.title = "\(text) \(targetName(target))"
    button.opensList = system?.namesProfiles ?? false
    needsLayout = true
  }

  var size: CGSize { CGSize(width: button.intrinsicContentSize.width, height: HeaderWordButton.height) }

  override func layout() {
    super.layout()
    if let app { button.levels = app.palette.levels }
    button.frame = bounds
  }

  private var menuItems: [DewMenuItem] {
    guard let system, system.namesProfiles else { return [] }
    let all = system.profiles.map(\.id)
    let ticked = target.isEmpty ? Set(all) : target
    let ids = ids
    return ExtensionsSystem.profilesMenu(system.profiles, ticked: ticked, keepsOne: true,
                                         all: { [weak system] in system?.setUnpackedProfiles([], for: ids) },
                                         pick: { [weak system] profile, on in
                                           let next = on ? ticked.subtracting([profile]) : ticked.union([profile])
                                           system?.setUnpackedProfiles(Self.target(next, profiles: all), for: ids)
                                         })
  }

  private func openMenu() {
    let items = menuItems
    guard !items.isEmpty else { return }
    button.listShown = true
    Menus.menu(items).popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.maxY + 2), in: button)
    button.listShown = false
  }
}


/// Labels placed by where their text goes: a label's text sits 2 pt in from its frame on each side (its cell's
/// padding).
@MainActor
enum UnpackedText {
  /// One line at `size(base)`, following Text size.
  static func line(_ text: String, size base: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .textPrimary) -> NSTextField {
    let label = line(text, font: DewType.font(base, weight: weight), color: color)
    DewType.track(label, base, weight: weight)
    return label
  }

  /// Wrapping text at `size(base)`, following Text size.
  static func wrapping(_ text: String, size base: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .textPrimary) -> NSTextField {
    let label = wrapping(text, font: DewType.font(base, weight: weight), color: color)
    DewType.track(label, base, weight: weight)
    return label
  }

  static func line(_ text: String, font: NSFont, color: NSColor = .textPrimary) -> NSTextField {
    let label = Label(labelWithString: text)
    label.font = font
    label.textColor = color
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    return label
  }

  static func wrapping(_ text: String, font: NSFont, color: NSColor = .textPrimary) -> NSTextField {
    // The standard line breaking (`lineBreakStrategy = .standard`).
    let label = WrapLabel(wrappingLabelWithString: text)
    label.font = font
    label.textColor = color
    label.isSelectable = false
    return label
  }

  /// The text's own size on one line.
  static func size(_ label: NSTextField) -> CGSize {
    let s = label.intrinsicContentSize
    return CGSize(width: max(0, s.width - 4), height: s.height)
  }

  /// The text's height wrapped at `width`.
  static func height(_ label: NSTextField, width: CGFloat) -> CGFloat {
    ceil(label.sizeThatFits(NSSize(width: width + 4, height: .greatestFiniteMagnitude)).height)
  }

  static func place(_ label: NSTextField, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat? = nil) {
    label.frame = CGRect(x: x - 2, y: y, width: width + 4, height: height ?? size(label).height)
  }
}
