import AppKit
import DewCore

// The title pill's project button and its card (LocalProjects/LocalProjectViews.swift's `LocalProjectChip` and
// `LocalProjectCard`, in AppKit). The button: a mark and the project's state, never its
// name (`LocalProjectButton`), 22 pt tall in a 30 pt slot, 7 pt corners, the primary at 5 % (8 % hovered, the accent at
// 14 % while its card shows), the icon's ink (the accent at 90 % hovered or open), pressed in to 0.96. Its card: a
// `DewPopover` 360 pt wide, 14 pt in.

/// The project button (`LocalProjectChip`).
@MainActor
final class TwinLocalProjectChip: NSView {
  private let app: AppState
  let side: Bool
  var tab: BrowserTab? { didSet { if tab !== oldValue { closeCard() } } }
  var ink: ToolbarInk? { didSet { if ink != oldValue { needsLayout = true } } }
  var accent: NSColor = .accentMain { didSet { if accent != oldValue { needsLayout = true } } }
  /// What it shows, as the pill last read it.
  var label: LocalProjectChipLabel? { didSet { if label != oldValue { applyLabel() } } }

  private let plate = CALayer()
  private let mark = NSImageView()
  private let words = TwinLabel(labelWithString: "")
  private let dot = CALayer()
  /// A server Dew runs for it (slice 2): green while it runs, red once it ended with an error, before the mark.
  private let serverDot = TwinChipServerDot()
  private var hovering = false
  private var pressed = false
  private var tracking: NSTrackingArea?
  private var tip: TwinToolTip?
  /// macOS's prompt for a guarded folder closed the card: it opens again once the folder's been read (or refused).
  private var reopenObservation: TwinObservation?
  private var popover: DewPopover?
  private var card: TwinLocalProjectCard?

  init(app: AppState, side: Bool) {
    self.app = app
    self.side = side
    super.init(frame: .zero)
    wantsLayer = true
    plate.cornerRadius = LocalProjectButtonMetrics.cornerRadius
    plate.cornerCurve = .continuous
    plate.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(plate)
    mark.imageScaling = .scaleNone
    words.font = LocalProjectButtonMetrics.font
    words.lineBreakMode = .byTruncatingMiddle
    words.maximumNumberOfLines = 1
    addSubview(mark)
    addSubview(words)
    dot.cornerRadius = 3
    dot.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(dot)
    serverDot.isHidden = true
    addSubview(serverDot)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityIdentifier("topbar.localProject")
    E2EViewFramesTwin.tag(self, side ? "topbar.side.localProject" : "topbar.localProject")
    TwinPointer.button(self)
    addGestureRecognizer(TwinTitlebarClickClaim(target: nil, action: nil))
    tip = TwinToolTip(on: self, app: app) { [weak self] in self?.label.map { [DewToolTip($0.help)] } ?? [] }
    reopenObservation = TwinObservation(value: { [weak app] in app?.localProjects.reopenCard }, changed: { [weak self] _ in
      self?.reopenIfAsked()
    })
  }

  /// Today's `.onChange(of: app.localProjects.reopenCard)`: this page's card opens again unless it's open.
  private func reopenIfAsked() {
    guard let request = app.localProjects.reopenCard, let tab, app.localProjects.reopens(request, for: tab), window != nil else { return }
    app.localProjects.tookReopen()
    if !cardShown { toggleCard() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  /// A button, not the title bar under it (`TwinTopBarButton`'s): a press opens the card, it doesn't move the window.
  override var mouseDownCanMoveWindow: Bool { false }
  /// The whole button takes the press: its mark and words (which would move the window from the title bar) don't.
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  /// A click while Dew's window isn't key (Dew behind another app) opens the card too, as today's button does.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// Its card is up: from the click that opens it until its close begins (today's `shown`, which a click flips at once),
  /// so a click while it fades out opens it again rather than closing a card that's already going.
  private var cardShown: Bool { card != nil }

  private func applyLabel() {
    words.stringValue = label?.text ?? ""
    words.isHidden = label?.text == nil
    setAccessibilityLabel(label?.accessibility)
    if label == nil { closeCard() }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    // Its card points at all of it as it grows or shrinks (a count appearing), as today's popover follows its button:
    // a click anywhere on it is the button's, which closes the card.
    if let popover, popover.isShown, popover.positioningRect != bounds { popover.positioningRect = bounds }
    guard let label else { return }
    let appearance = effectiveAppearance
    let open = cardShown
    // The slot is the pill's (30 pt); the plate 22 pt, centred; its width the label's less the 4 pt the pill adds.
    let width = max(0, bounds.width - 4)
    let plateFrame = CGRect(x: (bounds.width - width) / 2, y: (bounds.height - LocalProjectButtonMetrics.height) / 2,
                            width: width, height: LocalProjectButtonMetrics.height)
    let fill = open ? accent.withAlphaComponent(0.14) : NSColor.labelColor.withAlphaComponent(hovering ? 0.08 : 0.05)
    plate.frame = plateFrame
    plate.backgroundColor = fill.cgColor(in: appearance)
    // The band's icon ink at rest, the accent at 90 % hovered or open (`ink?.accent(accent, opacity: 0.9)`).
    let inkColor: NSColor = (open || hovering) ? TwinInk.accent(accent, on: ink, appearance: appearance, opacity: 0.9)
      : (ink?.strong == true ? NSColor.labelColor : .secondaryLabelColor)
    let config = NSImage.SymbolConfiguration(pointSize: LocalProjectButtonMetrics.markSize(label.mark), weight: .semibold)
    // (`label.mark` is the button's mark; `label.server`'s dot is drawn by `serverDot`.)
    mark.image = NSImage(systemSymbolName: label.mark.rawValue, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    mark.contentTintColor = inkColor
    var x = plateFrame.minX + LocalProjectButtonMetrics.horizontalPadding
    serverDot.isHidden = label.server == nil
    if let server = label.server {
      serverDot.mark = server
      serverDot.frame = CGRect(x: x, y: plateFrame.midY - 3, width: 6, height: 6)
      x += LocalProjectButtonMetrics.dotRoom
    }
    mark.frame = CGRect(x: x, y: plateFrame.minY, width: LocalProjectButtonMetrics.markRoom, height: plateFrame.height)
    x += LocalProjectButtonMetrics.markRoom
    if label.text != nil {
      x += LocalProjectButtonMetrics.spacing
      words.textColor = inkColor
      let room = plateFrame.maxX - LocalProjectButtonMetrics.horizontalPadding - (label.dot ? LocalProjectButtonMetrics.dotRoom : 0) - x
      let size = words.intrinsicContentSize
      words.frame = CGRect(x: x - TwinTitlePill.textInset, y: plateFrame.midY - ceil(size.height) / 2,
                           width: max(0, min(room, ceil(size.width))) + 2 * TwinTitlePill.textInset, height: ceil(size.height))
      x += min(room, ceil(size.width) - 2 * TwinTitlePill.textInset)
    }
    dot.isHidden = !label.dot
    if label.dot {
      dot.frame = CGRect(x: x + LocalProjectButtonMetrics.spacing, y: plateFrame.midY - 3, width: 6, height: 6)
      dot.backgroundColor = accent.cgColor(in: appearance)
    }
    // Pressed in to 0.96 about its middle (`PressShrinkButtonStyle(scale: 0.96)`).
    let k: CGFloat = pressed ? 0.96 : 1
    let c = CGPoint(x: bounds.midX, y: bounds.midY)
    layer?.sublayerTransform = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-c.x, -c.y, 0), CATransform3DMakeScale(k, k, 1)),
                                                   CATransform3DMakeTranslation(c.x, c.y, 0))
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { pressed = true; needsLayout = true }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    pressed = false
    needsLayout = true
    if bounds.contains(convert(event.locationInWindow, from: nil)) { toggleCard() }
  }

  override func accessibilityPerformPress() -> Bool {
    toggleCard()
    return true
  }

  /// A click: the card opens under the button (and looks again), or closes.
  func toggleCard() {
    if cardShown { closeCard(); return }
    guard let tab, let (address, _) = app.localProjects.state(for: tab.url) else { return }
    let card = TwinLocalProjectCard(app: app, tab: tab, address: address) { [weak self] in self?.closeCard() }
    self.card = card
    let popover = card.present(from: self) { [weak self, weak card] in
      // An earlier card's close doesn't take the one open now.
      guard let self, self.card === card else { return }
      self.card = nil
      self.needsLayout = true
    }
    self.popover = popover
    app.localProjects.cardOpened(for: tab.url, tab: tab.id)
    needsLayout = true
  }

  func closeCard() {
    popover?.close()
    popover = nil
    card = nil
    needsLayout = true
  }
}

/// The server dot before the chip's mark (`LocalProjectChip`'s `Circle`), its own view for its E2E frame
/// (`topbar.localProject.running` / `.failed`).
@MainActor
final class TwinChipServerDot: NSView {
  var mark: LocalProjectChipLabel.ServerMark = .running {
    didSet {
      guard mark != oldValue || !tagged else { return }
      tagged = true
      let id = mark == .running ? "topbar.localProject.running" : "topbar.localProject.failed"
      E2EViewFramesTwin.untag(self)
      E2EViewFramesTwin.tag(self, id)
      setAccessibilityIdentifier(id)
      needsLayout = true
    }
  }
  private var tagged = false
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 3
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
  override func layout() {
    super.layout()
    layer?.backgroundColor = (mark == .running ? NSColor.systemGreen : NSColor.systemRed).cgColor(in: effectiveAppearance)
  }
}

/// The project's card (`LocalProjectCard`): where it's served from, the folder in the person's editor, Finder or
/// terminal, its other local pages, its repository and site, the command that starts it, and Open on your phone; while
/// it isn't running, the project remembered for the address; for a page Dew can't place, why.
@MainActor
final class TwinLocalProjectCard: NSView, NSPopoverDelegate {
  private let app: AppState
  private let tab: BrowserTab
  private let address: LocalAddress
  /// The address it opened for.
  private let openedURL: URL?
  private let close: () -> Void
  private var observation: TwinObservation?
  private weak var popover: DewPopover?
  private var onClose: (() -> Void)?
  private var showsQR = false

  static let width: CGFloat = 360
  static let inset: CGFloat = 14

  init(app: AppState, tab: BrowserTab, address: LocalAddress, close: @escaping () -> Void) {
    self.app = app
    self.tab = tab
    self.address = address
    openedURL = tab.url
    self.close = close
    super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: 60))
    setAccessibilityIdentifier("localProject.card")
    observation = TwinObservation(value: { [weak self] in self?.read() }, changed: { [weak self] _ in self?.rebuild() })
    rebuild()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// What it's built from (read under its observation).
  private struct Read: Equatable {
    /// The tab's address: another one closes the card (today's `.onChange(of: tab.url) { showing = false }`).
    var url: URL?
    var state: LocalProjectState?
    var others: [LocalProjects.OtherPage]
    /// What Start runs while it isn't running, and the server Dew runs for it (slice 2).
    var plan: DevServerPlan?
    var runID: UUID?
    var phase: DevServers.Phase?
    /// macOS is likely asking about its guarded folder (`LocalProjects.askingShown`): the card says so.
    var asking = false
  }

  private func read() -> Read {
    let state = app.localProjects.state(for: tab.url)?.state
    var others: [LocalProjects.OtherPage] = []
    if case .found(let found)? = state { others = app.localProjects.otherPages[found.project.folder.path] ?? [] }
    let run = app.localProjects.servers.run(for: state)
    var asking = false
    if case .found(let found)? = state { asking = app.localProjects.askingShown.contains(found.project.folder.path) }
    return Read(url: tab.url, state: state, others: others, plan: app.localProjects.startPlan(for: tab.url), runID: run?.id,
                phase: run?.phase, asking: asking)
  }

  /// Start's agreement shows (the first Start of something not agreed to).
  private var asking = false

  func present(from anchor: NSView, closed: @escaping () -> Void) -> DewPopover {
    let controller = NSViewController()
    controller.view = self
    let popover = DewPopover()
    popover.behavior = staysWhileDewIsBehind ? .semitransient : .transient
    popover.contentViewController = controller
    popover.delegate = self
    self.popover = popover
    onClose = closed
    let dark = app.palette.resolvedColorScheme == .dark
    popover.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    appearance = popover.appearance
    popover.contentSize = frame.size
    popover.show(relativeTo: anchor.bounds, of: anchor, side: .bottom)
    return popover
  }

  /// Closing (its fade has begun): the button's card is gone from here.
  nonisolated func popoverWillClose(_ notification: Notification) {
    MainActor.assumeIsolated {
      onClose?()
      onClose = nil
    }
  }

  nonisolated func popoverDidClose(_ notification: Notification) {
    MainActor.assumeIsolated {
      onClose?()
      onClose = nil
    }
  }

  // MARK: Building

  private var y: CGFloat = 0

  private func rebuild() {
    // The tab went to another address: the card goes, rather than showing the new page's state under the old one.
    if tab.url != openedURL {
      close()
      return
    }
    subviews.forEach { $0.removeFromSuperview() }
    y = Self.inset
    let read = read()
    // A guarded folder not read yet: opening the card reads it and macOS asks; the card stays beside its prompt (today's
    // `staysWhileDewIsBehind`), and goes back to closing with Dew once it's read or refused.
    let behavior: NSPopover.Behavior = staysWhileDewIsBehind ? .semitransient : .transient
    if let popover, popover.behavior != behavior { popover.behavior = behavior }
    switch read.state {
    case .found(let found)?: foundBody(found, others: read.others)
    case .cantTell(let reason)?: cantTellBody(reason)
    case .notRunning(let remembered)?: notRunningBody(remembered)
    case .nothing?: notRunningBody(nil)
    case .looking?, nil:
      let label = text("Looking…", size: 13, color: .secondaryLabelColor)
      place(label, top: 6)
    }
    y += Self.inset
    frame.size = CGSize(width: Self.width, height: ceil(y))
    popover?.contentSize = frame.size
    // Tagged after the clear above, which takes its E2E probe (a subview) with the old rows.
    E2EViewFramesTwin.tag(self, "localProject.card")
  }

  private var contentWidth: CGFloat { Self.width - 2 * Self.inset }

  private var staysWhileDewIsBehind: Bool {
    if case .found(let found)? = app.localProjects.state(for: tab.url)?.state { return found.guardedPlace != nil }
    return false
  }

  private func place(_ view: NSView, top: CGFloat, x: CGFloat = TwinLocalProjectCard.inset, width: CGFloat? = nil) {
    y += top
    let w = width ?? contentWidth
    let h: CGFloat
    if let label = view as? NSTextField {
      h = ceil(label.sizeThatFits(NSSize(width: w, height: .greatestFiniteMagnitude)).height)
    } else {
      h = view.fittingSize.height
    }
    view.frame = CGRect(x: x, y: y, width: w, height: h)
    addSubview(view)
    y += h
  }

  private func text(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor,
                    lines: Int = 0, mono: Bool = false) -> TwinWrapLabel {
    let label = TwinWrapLabel(wrappingLabelWithString: string)
    label.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    label.maximumNumberOfLines = lines
    if lines > 0 { label.cell?.truncatesLastVisibleLine = true }
    return label
  }

  /// The glyph and a title, the card's header.
  private func header(_ title: String, size: CGFloat, weight: NSFont.Weight, lines: Int, trailing: NSView? = nil) {
    let row = TwinFlippedView()
    let glyph = TwinProjectGlyph(size: 18)
    glyph.frame = CGRect(x: 0, y: 0, width: 18, height: 18)
    row.addSubview(glyph)
    let words = text(title, size: size, weight: weight, lines: lines)
    let trailingWidth = trailing.map { min(contentWidth / 2, ceil($0.fittingSize.width)) } ?? 0
    let wordsWidth = min(ceil(words.intrinsicContentSize.width) + 2, contentWidth - 26 - (trailing == nil ? 0 : trailingWidth + 8))
    let wordsHeight = ceil(words.sizeThatFits(NSSize(width: wordsWidth, height: .greatestFiniteMagnitude)).height)
    let height = max(18, wordsHeight)
    glyph.frame.origin.y = (min(height, 22) - 18) / 2
    words.frame = CGRect(x: 26, y: (height - wordsHeight) / 2, width: wordsWidth, height: wordsHeight)
    row.addSubview(words)
    if let trailing {
      let size = trailing.fittingSize
      trailing.frame = CGRect(x: 26 + wordsWidth + 8, y: (height - size.height) / 2, width: trailingWidth, height: size.height)
      row.addSubview(trailing)
    }
    row.frame = CGRect(x: Self.inset, y: y, width: contentWidth, height: height)
    addSubview(row)
    y += height
  }

  private func buttons(_ items: [NSView], top: CGFloat) {
    let row = TwinFlippedView()
    var x: CGFloat = 0
    var height: CGFloat = 0
    for item in items {
      let size = item.fittingSize
      item.frame = CGRect(x: x, y: 0, width: ceil(size.width), height: ceil(size.height))
      row.addSubview(item)
      x += ceil(size.width) + 6
      height = max(height, ceil(size.height))
    }
    y += top
    row.frame = CGRect(x: Self.inset, y: y, width: contentWidth, height: height)
    addSubview(row)
    y += height
  }

  private func section(_ title: String) {
    let label = text(title, size: 11, weight: .semibold, color: .tertiaryLabelColor)
    place(label, top: 12)
    y += 2
  }

  private func divider(top: CGFloat) {
    let line = TwinHairline()
    y += top
    line.frame = CGRect(x: Self.inset, y: y, width: contentWidth, height: 1)
    addSubview(line)
    y += 1
  }

  // MARK: Found

  private func foundBody(_ found: LocalProjectFound, others: [LocalProjects.OtherPage]) {
    let project = found.project
    var branchChip: NSView?
    if let branch = project.branch {
      let chip = TwinBranchChip(text: found.changed.map { $0 > 0 ? "\(branch) · \($0) changed" : branch } ?? branch)
      chip.setAccessibilityIdentifier("localProject.branch")
      branchChip = chip
    }
    header(project.name, size: 15, weight: .semibold, lines: 1, trailing: branchChip)
    let served = TwinWrapLabel(wrappingLabelWithString: "")
    let words = NSMutableAttributedString(string: "Served by ", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor])
    words.append(NSAttributedString(string: found.tool, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]))
    words.append(NSAttributedString(string: " from ", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
    words.append(NSAttributedString(string: project.shortPath, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
                                                                          .foregroundColor: NSColor.secondaryLabelColor]))
    served.attributedStringValue = words
    served.maximumNumberOfLines = 2
    served.cell?.truncatesLastVisibleLine = true
    served.setAccessibilityIdentifier("localProject.servedBy")
    place(served, top: 6)
    if found.manual {
      let linked = text("Linked by you", size: 11.5, color: .secondaryLabelColor)
      let unlink = TwinCardLinkButton(title: "Unlink") { [weak self] in
        guard let self else { return }
        self.app.localProjects.unlink(self.tab.url)
      }
      buttons([linked, unlink], top: 3)
    }
    if let place = found.guardedPlace, app.localProjects.askingShown.contains(project.folder.path) {
      // Opening the card reads the folder, and it's taking a moment: macOS's prompt for it is up now.
      let asking = text("macOS is asking before Dew reads \(place).", size: 12, color: .secondaryLabelColor)
      asking.setAccessibilityIdentifier("localProject.asking")
      self.place(asking, top: 10)
    } else if let place = found.refusedPlace {
      let refused = text("macOS didn't let Dew read \(place). To allow it: System Settings › Privacy & Security › Files and Folders.",
                         size: 12, color: .secondaryLabelColor)
      refused.setAccessibilityIdentifier("localProject.refused")
      self.place(refused, top: 10)
      buttons([TwinProjectCardButton(title: "Open Privacy Settings", id: "localProject.privacySettings") {
        if let url = LocalProjectCardContent.filesAndFoldersSettings { NSWorkspace.shared.open(url) }
      }], top: 6)
    }
    actions(project.folder)
    if let run = app.localProjects.servers.run(for: project.folder) {
      let controls = TwinDevServerControls(app: app, run: run, tab: tab, starting: false, close: close)
      y += 10
      controls.fit(width: contentWidth)
      controls.frame.origin = CGPoint(x: Self.inset, y: y)
      addSubview(controls)
      y += controls.height
    }
    if !others.isEmpty {
      section("Pages from this project")
      for page in others {
        let row = TwinProjectCardRow(title: page.label, detail: page.tool, glyph: TwinProjectGlyph(size: 16)) { [weak self] in self?.open(page.url) }
        row.setAccessibilityIdentifier("localProject.page.\(page.label)")
        place(row, top: 0)
      }
    }
    let links = LocalProjectCardContent.links(project)
    if !links.isEmpty {
      section("Links")
      for link in links {
        let icon = NSImageView(image: NSImage(systemSymbolName: link.icon, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .labelColor
        place(TwinProjectCardRow(title: link.title, detail: link.detail, glyph: icon) { [weak self] in self?.open(link.url) }, top: 0)
      }
    }
    if let command = found.command {
      divider(top: 12)
      let row = TwinFlippedView()
      let lead = text("Starts with", size: 12, color: .secondaryLabelColor, lines: 1)
      let words = text(command, size: 11.5, color: .labelColor, lines: 1, mono: true)
      words.lineBreakMode = .byTruncatingMiddle
      words.isSelectable = true
      words.setAccessibilityIdentifier("localProject.command")
      let copy = TwinCardIconButton(symbol: "doc.on.doc", label: "Copy command") { [weak self] in self?.copy(command) }
      let leadWidth = ceil(lead.intrinsicContentSize.width)
      lead.frame = CGRect(x: 0, y: 0, width: leadWidth, height: 18)
      copy.frame = CGRect(x: contentWidth - 20, y: -1, width: 20, height: 20)
      words.frame = CGRect(x: leadWidth + 8, y: 1, width: max(0, contentWidth - leadWidth - 8 - 24), height: 16)
      for view in [lead, words, copy] as [NSView] { row.addSubview(view) }
      row.frame = CGRect(x: Self.inset, y: y + 10, width: contentWidth, height: 18)
      addSubview(row)
      y += 28
    }
    if found.allInterfaces, let ip = ProjectApps.networkAddress() {
      let phoneURL = LocalProjectCardContent.phoneURL(tab.url, host: ip)
      divider(top: 10)
      let icon = NSImageView(image: NSImage(systemSymbolName: "qrcode", accessibilityDescription: nil) ?? NSImage())
      icon.contentTintColor = .labelColor
      let row = TwinProjectCardRow(title: "Open on your phone", detail: "\(ip):\(address.port)", glyph: icon, mono: true) { [weak self] in
        guard let self else { return }
        self.showsQR.toggle()
        self.rebuild()
      }
      row.setAccessibilityIdentifier("localProject.phone")
      E2EViewFramesTwin.tag(row, "localProject.phone")
      place(row, top: 10)
      if showsQR, let image = ProjectApps.qrCode(phoneURL, size: 140) {
        let qr = NSImageView(image: image)
        qr.imageScaling = .scaleAxesIndependently
        y += 8
        qr.frame = CGRect(x: (Self.width - 140) / 2, y: y, width: 140, height: 140)
        addSubview(qr)
        y += 140
      }
    }
  }

  private var defaults: UserDefaults { app.services.machineDefaults }

  /// Open in the editor (the others in a menu), Finder, the terminal.
  private func actions(_ folder: URL) {
    let editors = ProjectApps.editors
    let terminals = ProjectApps.terminals
    var items: [NSView] = []
    if let editor = ProjectApps.preferred(editors, key: ProjectApps.editorKey, defaults: defaults) {
      items.append(TwinProjectCardButton(title: "Open in \(editor.name)", id: "localProject.openEditor", icon: editor.url) { [weak self] in
        guard let self else { return }
        ProjectApps.open(folder, with: editor, key: ProjectApps.editorKey, defaults: self.defaults)
        self.close()
      })
      if editors.count > 1 {
        items.append(TwinCardMenuButton(label: "Open in another editor", items: editors.map { other in
          .button(other.name) { [weak self] in
            guard let self else { return }
            ProjectApps.open(folder, with: other, key: ProjectApps.editorKey, defaults: self.defaults)
            self.close()
          }
        }))
      }
    }
    items.append(TwinProjectCardButton(title: "Finder", id: "localProject.finder") { [weak self] in
      NSWorkspace.shared.activateFileViewerSelecting([folder])
      self?.close()
    })
    if let terminal = ProjectApps.preferred(terminals, key: ProjectApps.terminalKey, defaults: defaults) {
      items.append(TwinProjectCardButton(title: terminal.name, id: "localProject.terminal") { [weak self] in
        guard let self else { return }
        ProjectApps.open(folder, with: terminal, key: ProjectApps.terminalKey, defaults: self.defaults)
        self.close()
      })
    }
    buttons(items, top: 12)
  }

  // MARK: Not running

  /// Nothing listens: the project Dew remembers for the address (its folder in the terminal, its command), or just that.
  private func notRunningBody(_ remembered: RememberedProject?) {
    let words = LocalProjectCopy.refused(address, remembered: remembered)
    header(words.title, size: 14, weight: .semibold, lines: 2)
    let body = text(words.text, size: 12, color: .secondaryLabelColor)
    body.setAccessibilityIdentifier("localProject.notRunning")
    place(body, top: 6)
    if let run = app.localProjects.servers.run(for: remembered?.folderURL) {
      // Dew started it and it isn't listening yet, or it ended.
      let controls = TwinDevServerControls(app: app, run: run, tab: tab, starting: true, close: close)
      y += 12
      controls.fit(width: contentWidth)
      controls.frame.origin = CGPoint(x: Self.inset, y: y)
      addSubview(controls)
      y += controls.height
      return
    }
    if let plan = app.localProjects.startPlan(for: tab.url) {
      // Its own script, in its folder (never the remembered command): Start in place of Open in Terminal.
      var items: [NSView] = [TwinProjectCardButton(title: "Start", id: "localProject.notRunning.start") { [weak self] in self?.start(plan) }]
      if let command = words.command {
        items.append(TwinProjectCardButton(title: "Copy command", id: "localProject.notRunning.copy") { [weak self] in self?.copy(command) })
      }
      buttons(items, top: 12)
      if asking {
        let agreement = TwinDevServerAgreement(app: app, plan: plan, keeps: app.localProjects.servers.keepsOnQuit,
                                               run: { [weak self] in self?.run(plan) }, cancel: { [weak self] in
          self?.asking = false
          self?.rebuild()
        })
        y += 8
        agreement.fit(width: contentWidth)
        agreement.frame.origin = CGPoint(x: Self.inset, y: y)
        addSubview(agreement)
        y += agreement.height
      }
      return
    }
    guard let folder = words.folder else { return }
    var items: [NSView] = []
    if let terminal = ProjectApps.preferred(ProjectApps.terminals, key: ProjectApps.terminalKey, defaults: defaults) {
      items.append(TwinProjectCardButton(title: "Open in \(terminal.name)", id: "localProject.notRunning.terminal") { [weak self] in
        guard let self else { return }
        ProjectApps.open(folder, with: terminal, key: ProjectApps.terminalKey, defaults: self.defaults)
        self.close()
      })
    }
    if let command = words.command {
      items.append(TwinProjectCardButton(title: "Copy command", id: "localProject.notRunning.copy") { [weak self] in self?.copy(command) })
    }
    buttons(items, top: 12)
  }

  /// Start: runs at once what the person agreed to before, else shows what runs and asks (`DevServerStartButton`).
  private func start(_ plan: DevServerPlan) {
    if app.localProjects.servers.memory.hasAgreed(plan.agreement, in: plan.folder.path) {
      run(plan)
    } else {
      asking = true
      rebuild()
    }
  }

  private func run(_ plan: DevServerPlan) {
    asking = false
    app.localProjects.start(plan, from: tab, toasts: app.toasts)
    rebuild()
  }

  // MARK: Can't tell

  private func cantTellBody(_ reason: CantTell) {
    let words = LocalProjectCopy.cantTell(reason, address: address)
    header(words.title, size: 14, weight: .semibold, lines: 2)
    place(text(words.text, size: 12, color: .secondaryLabelColor), top: 6)
    if reason == .airPlay {
      buttons([TwinProjectCardButton(title: "Open AirDrop & Handoff Settings", id: "localProject.airPlaySettings") { [weak self] in
        if let url = LocalProjectCardContent.airPlaySettings { NSWorkspace.shared.open(url) }
        self?.close()
      }], top: 12)
    } else {
      buttons([TwinProjectCardButton(title: "Choose Folder…", id: "localProject.chooseFolder") { [weak self] in self?.chooseFolder() }], top: 12)
    }
  }

  private func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Link"
    panel.message = "Choose the project folder that serves \(address.label)"
    close()
    guard panel.runModal() == .OK, let folder = panel.url else { return }
    app.localProjects.link(tab.url, to: folder)
  }

  // MARK: Pieces

  private func open(_ url: URL) {
    close()
    app.createTab(url: url, options: TabOpenOptions(parentID: tab.id))
  }

  private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    app.toasts.post(Toast(title: "Copied command", text: text, icon: "doc.on.doc", iconColorRole: .accent))
  }
}

/// The project mark (`ProjectGlyph`): `</>` in white, bold at half the tile, on a dark tile with quarter-size corners.
@MainActor
final class TwinProjectGlyph: NSView {
  private let size: CGFloat
  init(size: CGFloat) {
    self.size = size
    super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
    wantsLayer = true
    layer?.backgroundColor = NSColor(white: 0.17, alpha: 1).cgColor
    layer?.cornerRadius = size * 0.25
    layer?.cornerCurve = .continuous
    let mark = NSImageView()
    let config = NSImage.SymbolConfiguration(pointSize: size * 0.5, weight: .bold)
    mark.image = NSImage(systemSymbolName: "chevron.left.forwardslash.chevron.right", accessibilityDescription: nil)?.withSymbolConfiguration(config)
    mark.contentTintColor = .white
    mark.frame = bounds
    mark.autoresizingMask = [.width, .height]
    addSubview(mark)
    setAccessibilityElement(false)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
  override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }
  override var fittingSize: NSSize { NSSize(width: size, height: size) }
}

/// The card's buttons (`ProjectCardButton`: `StandardButtonStyle`, the primary at 6 %, 11 % hovered, 7 pt corners,
/// 12.5 pt medium, 10 pt across and 6 pt down), an app's icon before the words when it has one.
@MainActor
final class TwinProjectCardButton: TwinStandardButton {
  private let words = TwinLabel(labelWithString: "")
  private var icon: NSImageView?

  init(title: String, id: String, icon: URL? = nil, action: @escaping () -> Void) {
    super.init(frame: .zero)
    color = NSColor.labelColor.withAlphaComponent(0.06)
    hoveredColor = NSColor.labelColor.withAlphaComponent(0.11)
    radius = 7
    words.stringValue = title
    words.font = .systemFont(ofSize: 12.5, weight: .medium)
    words.lineBreakMode = .byTruncatingTail
    content.addSubview(words)
    if let icon {
      let view = NSImageView(image: NSWorkspace.shared.icon(forFile: icon.path))
      view.imageScaling = .scaleProportionallyUpOrDown
      content.addSubview(view)
      self.icon = view
    }
    self.action = action
    setAccessibilityLabel(title)
    setAccessibilityIdentifier(id)
    E2EViewFramesTwin.tag(self, id)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var fittingSize: NSSize {
    let text = words.intrinsicContentSize
    let iconWidth: CGFloat = icon == nil ? 0 : 15 + 5
    return NSSize(width: ceil(text.width) - 2 * TwinTitlePill.textInset + iconWidth + 20, height: max(15, ceil(text.height)) + 12)
  }

  override func layout() {
    super.layout()
    content.frame = bounds
    let text = words.intrinsicContentSize
    var x: CGFloat = 10
    if let icon {
      icon.frame = CGRect(x: x, y: (bounds.height - 15) / 2, width: 15, height: 15)
      x += 20
    }
    words.frame = CGRect(x: x - TwinTitlePill.textInset, y: (bounds.height - ceil(text.height)) / 2,
                         width: max(0, bounds.width - x - 10 + 2 * TwinTitlePill.textInset), height: ceil(text.height))
  }
}

/// A row of the card's lists (`ProjectCardRow`): a glyph, the title (12.5 pt), the detail on the right (11.5 pt,
/// secondary), 28 pt tall, the primary at 6 % while hovered, 7 pt corners; the pointing hand.
@MainActor
final class TwinProjectCardRow: NSView {
  private let action: () -> Void
  private let glyph: NSView
  private let titleLabel = TwinLabel(labelWithString: "")
  private let detailLabel = TwinLabel(labelWithString: "")
  private var hovering = false
  private var tracking: NSTrackingArea?

  init(title: String, detail: String, glyph: NSView, mono: Bool = false, action: @escaping () -> Void) {
    self.action = action
    self.glyph = glyph
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 7
    layer?.cornerCurve = .continuous
    titleLabel.stringValue = title
    titleLabel.font = .systemFont(ofSize: 12.5)
    titleLabel.lineBreakMode = .byTruncatingMiddle
    detailLabel.stringValue = detail
    detailLabel.font = mono ? .monospacedSystemFont(ofSize: 11.5, weight: .regular) : .systemFont(ofSize: 11.5)
    detailLabel.textColor = .secondaryLabelColor
    for view in [glyph, titleLabel, detailLabel] { addSubview(view) }
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(title)
    TwinPointer.button(self)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var fittingSize: NSSize { NSSize(width: 0, height: 28) }

  override func layout() {
    super.layout()
    layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovering ? 0.06 : 0).cgColor(in: effectiveAppearance)
    glyph.frame = CGRect(x: 6, y: (bounds.height - 16) / 2, width: 16, height: 16)
    let detail = detailLabel.intrinsicContentSize
    let detailWidth = min(ceil(detail.width), bounds.width / 2)
    detailLabel.frame = CGRect(x: bounds.width - 6 - detailWidth, y: (bounds.height - ceil(detail.height)) / 2, width: detailWidth, height: ceil(detail.height))
    let title = titleLabel.intrinsicContentSize
    titleLabel.frame = CGRect(x: 6 + 16 + 9 - TwinTitlePill.textInset, y: (bounds.height - ceil(title.height)) / 2,
                              width: max(0, detailLabel.frame.minX - 6 - 31), height: ceil(title.height))
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }
  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
  }
  override func accessibilityPerformPress() -> Bool { action(); return true }
}

/// The branch beside the card's title: a branch glyph and its name (11.5 pt, secondary), the primary at 6 %, 6 pt
/// corners, 7 pt across and 2 pt down.
@MainActor
final class TwinBranchChip: NSView {
  private let glyph = NSImageView()
  private let words = TwinLabel(labelWithString: "")
  init(text: String) {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 6
    layer?.cornerCurve = .continuous
    let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
    glyph.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)?.withSymbolConfiguration(config)
    glyph.contentTintColor = .secondaryLabelColor
    words.stringValue = text
    words.font = .systemFont(ofSize: 11.5)
    words.textColor = .secondaryLabelColor
    words.lineBreakMode = .byTruncatingTail
    addSubview(glyph)
    addSubview(words)
    setAccessibilityElement(true)
    setAccessibilityLabel(text)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
  override var isFlipped: Bool { true }
  override var fittingSize: NSSize {
    let size = words.intrinsicContentSize
    return NSSize(width: 7 + 11 + 3 + ceil(size.width) - 2 * TwinTitlePill.textInset + 7, height: ceil(size.height) + 4)
  }
  override func layout() {
    super.layout()
    layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor(in: effectiveAppearance)
    glyph.frame = CGRect(x: 7, y: (bounds.height - 11) / 2, width: 11, height: 11)
    let size = words.intrinsicContentSize
    words.frame = CGRect(x: 21 - TwinTitlePill.textInset, y: (bounds.height - ceil(size.height)) / 2,
                         width: max(0, bounds.width - 21 - 7 + 2 * TwinTitlePill.textInset), height: ceil(size.height))
  }
}

/// A link-styled button in the card ("Unlink").
@MainActor
final class TwinCardLinkButton: NSView {
  private let words = TwinLabel(labelWithString: "")
  private let action: () -> Void
  init(title: String, action: @escaping () -> Void) {
    self.action = action
    super.init(frame: .zero)
    words.stringValue = title
    words.font = .systemFont(ofSize: 11.5)
    words.textColor = .linkColor
    addSubview(words)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(title)
    TwinPointer.button(self)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
  override var fittingSize: NSSize { words.intrinsicContentSize }
  override func layout() { super.layout(); words.frame = bounds }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { action() } }
  override func accessibilityPerformPress() -> Bool { action(); return true }
}

/// An icon button in the card (Copy command): the secondary ink, pressed in.
@MainActor
final class TwinCardIconButton: TwinStandardButton {
  init(symbol: String, label: String, action: @escaping () -> Void) {
    super.init(frame: .zero)
    color = .clear
    hoveredColor = NSColor.labelColor.withAlphaComponent(0.06)
    radius = 5
    let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage())
    image.contentTintColor = .secondaryLabelColor
    image.frame = CGRect(x: 2, y: 2, width: 16, height: 16)
    content.addSubview(image)
    self.action = action
    setAccessibilityLabel(label)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
  override func layout() { super.layout(); content.frame = bounds }
}

/// The chevron that lists the other editors (`Menu` with `.borderlessButton`).
@MainActor
final class TwinCardMenuButton: TwinStandardButton {
  init(label: String, items: [DewMenuItem]) {
    super.init(frame: .zero)
    color = .clear
    hoveredColor = NSColor.labelColor.withAlphaComponent(0.06)
    radius = 5
    let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
    let image = NSImageView(image: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(config) ?? NSImage())
    image.contentTintColor = .secondaryLabelColor
    image.frame = CGRect(x: 4, y: 7, width: 12, height: 14)
    content.addSubview(image)
    setAccessibilityLabel(label)
    action = { [weak self] in
      guard let self else { return }
      TwinMenus.menu(items).popUp(positioning: nil, at: NSPoint(x: 0, y: self.bounds.maxY + 2), in: self)
    }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
  override var fittingSize: NSSize { NSSize(width: 20, height: 28) }
  override func layout() { super.layout(); content.frame = bounds }
}

/// The card's divider: a 1 pt line in the separator colour.
@MainActor
final class TwinHairline: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
  override func layout() {
    super.layout()
    layer?.backgroundColor = NSColor.separatorColor.cgColor(in: effectiveAppearance)
  }
}
