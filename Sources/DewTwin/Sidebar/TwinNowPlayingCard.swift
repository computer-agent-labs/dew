import AppKit
import DewCore

/// The player card, last in the sidebar (Sidebar/NowPlaying/NowPlayingCard.swift's `NowPlayingCard`, in AppKit): what a
/// page this window isn't showing is playing, on the sidebar cards' embossed glass (r10).
///
/// - At rest, one 26 pt row 6 pt in from the top and bottom, 7 pt from the sides: the page's icon (16 pt, to that page),
///   previous, play / pause, next and the page's speaker, five 24 pt places spread edge to edge (12 pt bold glyphs in
///   the rows' icon-button look; previous and next dimmed to 35 % where the page takes neither).
/// - With the pointer on it, it grows upward over 0.16 s (easing in and out, the list above it giving it room): who
///   plays it (11 pt, primary 55 %; the artist, else the site), then the icon, the title (12 pt medium, 85 %) and ✕ on
///   one 20 pt line, a button to the page; in the row, the icon's place takes Picture in Picture for a page's video,
///   else a button to the page. ✕ stops the page's media and the card goes.
///
/// While the page plays music, notes lift from its icon (`NowPlayingNotesView`, today's). A title too long for its line
/// runs once (30 pt a second, after 0.35 s) while the card is grown, and is back at once when it shrinks.
@MainActor
final class TwinNowPlayingCard: NSView {
  private let app: AppState
  let tab: BrowserTab
  let cardID: UUID
  private let glassFill = TwinGlassFillView()
  private var glass: NSView?
  #if DEW_MAX_GLASS
  /// Our glass's lift round the card (`EmbossedCardBackground`'s `maxGlassContactRim`): its soft drop shadow and contact
  /// line, outside it.
  private var rim: MaxGlassContactRimView?
  #endif
  private let chip = TwinStillShapeLayer()
  private let emboss = TwinEmboss()
  private let restIcon: IconButton
  private let firstControl = TwinTabActionButton(symbol: "arrow.uturn.left")
  private let previous = TwinTabActionButton(symbol: "backward.fill")
  private let play = TwinTabActionButton(symbol: "play.fill")
  private let next = TwinTabActionButton(symbol: "forward.fill")
  private let mute = TwinTabActionButton(symbol: "speaker.wave.2.fill")
  private let titleButton: TitleButton
  private let close = TwinTabActionButton(symbol: "xmark")
  private let notes = NowPlayingNotesView()
  private var tips: [TwinToolTip] = []
  private var labels: [ObjectIdentifier: String] = [:]
  private var observation: TwinObservation?
  private var tracking: NSTrackingArea?
  /// The pointer on it: grown.
  private(set) var hovering = false
  /// One of its controls has keyboard focus (Full Keyboard Access): grown too (`focus != nil`).
  private var focused = false
  /// `hovering || focus != nil`.
  private var grown: Bool { hovering || focused }
  private var lastGrown = false
  /// The first place's E2E id while grown ("pip", "pipExit" or "page").
  private var taggedFirst: String?
  /// The sidebar lays the column out again on `motion` (the card and the list above it, together).
  var onHeightChange: ((Animation?) -> Void)?
  /// The curve the next layout's moves run on (the card growing or shrinking), nil otherwise: its row stays put on the
  /// screen while its top edge moves.
  var layoutMotion: Animation?
  private var wasGrown: Bool?

  static let captionHeight: CGFloat = 14
  static let titleRowHeight: CGFloat = 20
  static let controlsRowHeight: CGFloat = 26
  static let iconSize: CGFloat = 16
  static let controlWidth: CGFloat = 24
  static let sideInset: CGFloat = 7
  static let restHeight: CGFloat = 38
  /// Grown, with its caption: 6 + 14 + 20 + 26 + 6 (today's `NowPlayingCard.height`).
  static let height: CGFloat = 6 + captionHeight + titleRowHeight + controlsRowHeight + 6

  init(app: AppState, tab: BrowserTab, cardID: UUID) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("nowPlaying.init", launchTally) }
    self.app = app
    self.tab = tab
    self.cardID = cardID
    restIcon = IconButton(app: app, tab: tab)
    titleButton = TitleButton(app: app, tab: tab)
    super.init(frame: .zero)
    wantsLayer = true
    glassFill.wantsLayer = true
    chip.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(emboss.shadow)
    layer?.addSublayer(chip)
    layer?.addSublayer(emboss.light)
    for control in [firstControl, previous, play, next, mute] { control.pointSize = 12 }
    close.pointSize = 9
    for view in [restIcon, firstControl, previous, play, next, mute, titleButton, close, notes] as [NSView] { addSubview(view) }
    let controller = app.nowPlaying!
    restIcon.action = { controller.open() }
    titleButton.action = { controller.open() }
    previous.action = { controller.previous() }
    play.action = { controller.togglePlay() }
    next.action = { controller.next() }
    mute.action = { controller.toggleMute() }
    close.action = { controller.dismiss() }
    firstControl.action = { [weak self] in
      guard let self else { return }
      if self.app.nowPlaying.card?.session.hasVideo == true { controller.togglePictureInPicture() } else { controller.open() }
    }
    restIcon.setAccessibilityLabel("Go to the page")
    titleButton.setAccessibilityLabel("Go to the page")
    titleButton.setAccessibilityIdentifier("sidebar.nowPlaying.open")
    close.setAccessibilityLabel("Stop and hide")
    close.setAccessibilityIdentifier("sidebar.nowPlaying.close")
    for (control, id) in [(previous, "previous"), (play, "play"), (next, "next"), (mute, "mute")] {
      control.setAccessibilityIdentifier("sidebar.nowPlaying.\(id)")
      E2EViewFramesTwin.tag(control, "sidebar.nowPlaying.\(id)")
    }
    // Full Keyboard Access stops (the rest icon isn't one: focus on it would grow the card, which takes it away); the card
    // stays grown while one of them has the focus.
    for control in [firstControl, previous, play, next, mute, close] {
      control.keyboardFocusable = true
      control.onKeyboardFocus = { [weak self] _ in self?.keyboardFocusMoved() }
    }
    titleButton.onKeyboardFocus = { [weak self] _ in self?.keyboardFocusMoved() }
    for control in [firstControl, previous, play, next, mute, close] {
      // Rows, as today's `dewToolTip(enabled ? [DewToolTip(label)] : [])`: no VoiceOver help.
      let tip = TwinToolTip(on: control, app: app, side: .above) { [weak self, weak control] in
        guard let self, let control, control.isEnabled, let label = self.labels[ObjectIdentifier(control)], !label.isEmpty else { return [] }
        return [DewToolTip(label)]
      }
      // `.dewToolTipLane()`: above the whole card, not over its own title row or ✕ (as the Update card's).
      tip.lane = self
      tips.append(tip)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("sidebar.nowPlaying")
    E2EViewFramesTwin.tag(self, "sidebar.nowPlaying")
    shown = readShown()
    // What the card shows, read here and kept: `layout()` and `height` (the sidebar's layout reads it) read only `shown`.
    observation = TwinObservation(value: { [weak self] in self?.readShown() ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = self.readShown()
      self.syncTags()
      self.needsLayout = true
    })
    // ✕ only shows on the grown card: VoiceOver always has it.
    setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Stop and hide") { [weak app] in
      app?.nowPlaying.dismiss()
      return true
    }])
    syncTags()
  }

  /// Today's E2E frames are only on what's there: the rest icon at rest; the title's button and its parts, ✕ and the first
  /// place's Picture in Picture or page button only on the grown card (a faded-out control's frame isn't reported).
  private func syncTags() {
    let grown = self.grown
    if grown {
      E2EViewFramesTwin.untag(restIcon)
      E2EViewFramesTwin.tag(titleButton, "sidebar.nowPlaying.open")
      E2EViewFramesTwin.tag(close, "sidebar.nowPlaying.close")
    } else {
      E2EViewFramesTwin.tag(restIcon, "sidebar.nowPlaying.restIcon")
      E2EViewFramesTwin.untag(titleButton)
      E2EViewFramesTwin.untag(close)
    }
    titleButton.setTagged(grown)
    let first = grown ? (shown.hasVideo ? (shown.inPictureInPicture ? "pipExit" : "pip") : "page") : nil
    if first != taggedFirst {
      taggedFirst = first
      E2EViewFramesTwin.untag(firstControl)
      if let first { E2EViewFramesTwin.tag(firstControl, "sidebar.nowPlaying.\(first)") }
    }
  }

  /// A control took or lost the keyboard focus: once the window's first responder has settled, the card is grown while
  /// it's one of its own.
  private func keyboardFocusMoved() {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      let responder = self.window?.firstResponder as? NSView
      let inside = responder.map { $0.isDescendant(of: self) } ?? false
      guard inside != self.focused else { return }
      self.focused = inside
      self.grownChanged()
    }
  }

  /// NowPlayingCard's inputs, worked out as it uses them.
  private struct Shown: Equatable {
    var hasSession = false
    var isPlaying = false
    var hasVideo = false
    var canGoNext = false
    var canGoPrevious = false
    var muted = false
    var inPictureInPicture = false
    var title = ""
    var subtitle = ""
    var glassFrame = false
    var background = NSColor.clear
    var incognito = false
  }

  private var shown = Shown()

  private func readShown() -> Shown {
    var shown = Shown()
    let palette = app.palette
    shown.glassFrame = palette.glassFrame
    shown.background = palette.background
    shown.incognito = palette.incognito
    shown.muted = tab.liveState.isMuted
    shown.inPictureInPicture = tab.liveState.isInPictureInPicture
    shown.title = title
    shown.subtitle = subtitle
    _ = app.layout.showLeftPanel
    guard let session else { return shown }
    shown.hasSession = true
    shown.isPlaying = session.isPlaying
    shown.hasVideo = session.hasVideo
    shown.canGoNext = session.canGoNext
    shown.canGoPrevious = session.canGoPrevious
    return shown
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var session: PageMediaSession? { app.nowPlaying.card?.id == cardID ? app.nowPlaying.card?.session : nil }
  private var title: String { (session?.title).flatMap { $0.isEmpty ? nil : $0 } ?? tab.titleForTabRow }
  /// Who plays it, else the site.
  private var subtitle: String {
    if let artist = session?.artist, !artist.isEmpty { return artist }
    guard let host = tab.url?.host() else { return "" }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }
  private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  private var sidebarShown: Bool { (superview as? TwinSidebar)?.isShownOnScreen ?? true }

  private func put(_ view: NSView, _ frame: CGRect) {
    TwinLayerMotion.set(view, frame: frame, animation: layoutMotion)
  }

  /// The grown lines and the row's first place swap by fading, on the growing's curve.
  private func fade(_ view: NSView, shown: Bool, motion: Animation?) {
    view.isHidden = false
    TwinLayerMotion.set(view.layer!, "opacity", to: shown ? 1 : 0, animation: motion)
  }

  /// Its height: at rest, 6 + 26 + 6; grown, with who plays it and the title's line.
  var height: CGFloat {
    grown ? 6 + (shown.subtitle.isEmpty ? 0 : Self.captionHeight) + Self.titleRowHeight + Self.controlsRowHeight + 6 : Self.restHeight
  }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("nowPlaying.layout", launchTally) }
    super.layout()
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let shown = self.shown
    let radius = Metrics.tabRowCornerRadius
    // `EmbossedCardBackground`: the frame's glass in the card's corners, else the applet tiles' light chip; embossed.
    if shown.glassFrame, #available(macOS 26, *) {
      let view = (glass as? TwinGlassView) ?? {
        let view = TwinGlassView()
        #if DEW_MAX_GLASS
        view.overDesktop = true   // on the frame: clear over wallpaper glass (EmbossedCardBackground)
        let rim = MaxGlassContactRimView()
        rim.shape = { TwinShapes.continuous($0, radius: Metrics.tabRowCornerRadius) }
        addSubview(rim, positioned: .below, relativeTo: nil)
        self.rim = rim
        #endif
        view.contentView = glassFill
        addSubview(view, positioned: .below, relativeTo: nil)
        glass = view
        return view
      }()
      put(view, bounds)
      #if DEW_MAX_GLASS
      if let rim { put(rim, MaxGlassContactRimView.frame(around: bounds)) }
      #endif
      view.cornerRadius = radius
      glassFill.frame = view.bounds
      glassFill.layer?.backgroundColor = shown.background.cgColor(in: appearance)
      glassFill.alphaValue = shown.incognito ? InkGlass.glassFillOpacity : Palette.glassFillOpacity(dark: dark)
      chip.isHidden = true
    } else {
      glass?.removeFromSuperview()
      glass = nil
      #if DEW_MAX_GLASS
      rim?.removeFromSuperview()
      rim = nil
      #endif
      chip.isHidden = false
      chip.frame = bounds
      TwinLayerMotion.set(chip, path: TwinShapes.continuous(bounds, radius: radius), animation: layoutMotion)
      chip.fillColor = NSColor.white.withAlphaComponent(dark ? 0.06 : 0.42).cgColor
    }
    emboss.update(rect: bounds, cornerRadius: radius, dark: dark, isOn: true)
    guard shown.hasSession else { return }
    let grown = self.grown
    let title = shown.title, subtitle = shown.subtitle
    let inner = bounds.insetBy(dx: Self.sideInset, dy: 0)
    // The row both sizes have, 6 pt over the card's bottom: five places, play / pause in the card's middle.
    let rowY = bounds.height - 6 - Self.controlsRowHeight
    let gap = max(0, (inner.width - 5 * Self.controlWidth) / 4)
    func place(_ k: Int) -> CGRect {
      CGRect(x: inner.minX + CGFloat(k) * (Self.controlWidth + gap), y: rowY + (Self.controlsRowHeight - 24) / 2, width: Self.controlWidth, height: 24)
    }
    put(restIcon, place(0))
    put(firstControl, place(0))
    let swap = wasGrown == nil || wasGrown == grown ? nil : layoutMotion
    wasGrown = grown
    fade(restIcon, shown: !grown, motion: swap)
    fade(firstControl, shown: grown, motion: swap)
    restIcon.isOff = grown
    firstControl.isEnabled = grown
    if shown.hasVideo {
      let pip = shown.inPictureInPicture
      firstControl.shownSymbol = pip ? "pip.exit" : "pip.enter"
      labels[ObjectIdentifier(firstControl)] = pip ? "Back from Picture in Picture" : "Picture in Picture"
      firstControl.setAccessibilityIdentifier("sidebar.nowPlaying.\(pip ? "pipExit" : "pip")")
    } else {
      firstControl.shownSymbol = "arrow.uturn.left"
      labels[ObjectIdentifier(firstControl)] = "Go to the page"
      firstControl.setAccessibilityIdentifier("sidebar.nowPlaying.page")
    }
    firstControl.setAccessibilityLabel(labels[ObjectIdentifier(firstControl)])
    let muted = shown.muted
    let controls: [(TwinTabActionButton, String, String, Bool)] = [
      (previous, "backward.fill", "Previous track", shown.canGoPrevious),
      (play, shown.isPlaying ? "pause.fill" : "play.fill", shown.isPlaying ? "Pause" : "Play", true),
      (next, "forward.fill", "Next track", shown.canGoNext),
      (mute, muted ? "speaker.slash.fill" : "speaker.wave.2.fill", muted ? "Unmute page" : "Mute page", true),
    ]
    for (k, (control, symbol, label, enabled)) in controls.enumerated() {
      put(control, place(k + 1))
      control.shownSymbol = symbol
      control.isEnabled = enabled
      control.alphaValue = enabled ? 1 : 0.35
      labels[ObjectIdentifier(control)] = label
      control.setAccessibilityLabel(label)
    }
    labels[ObjectIdentifier(close)] = "Stop and hide"
    // Grown: who plays it, then the icon, the title and ✕ on one line, above the row.
    fade(titleButton, shown: grown, motion: swap)
    fade(close, shown: grown, motion: swap)
    titleButton.isOff = !grown
    close.isEnabled = grown
    let titleHeight = (subtitle.isEmpty ? 0 : Self.captionHeight) + Self.titleRowHeight
    titleButton.frame = CGRect(x: inner.minX, y: 6, width: inner.width, height: titleHeight)
    titleButton.show(title: title, subtitle: subtitle, runs: grown && sidebarShown && !reduceMotion, appearance: appearance)
    close.frame = CGRect(x: inner.maxX - Self.controlWidth, y: 6 + titleHeight - Self.titleRowHeight, width: Self.controlWidth,
                         height: Self.titleRowHeight)
    // The notes, from the icon's top centre (in the row at rest; grown, on the title's line).
    let iconTop = grown ? 6 + (subtitle.isEmpty ? 0 : Self.captionHeight) + (Self.titleRowHeight - Self.iconSize) / 2
      : rowY + (Self.controlsRowHeight - Self.iconSize) / 2
    let size = NowPlayingNotesView.size
    notes.frame = CGRect(x: Self.sideInset + Self.controlWidth / 2 - NowPlayingNotesView.origin.x, y: iconTop - NowPlayingNotesView.origin.y,
                         width: size.width, height: size.height)
    let playsMusic = shown.isPlaying && !shown.hasVideo && !muted
    notes.update(rising: playsMusic && sidebarShown && AnimationPolicy.app.enabled && !reduceMotion,
                 ink: NSColor.labelColor.cgColor(in: appearance))
    setAccessibilityLabel(subtitle.isEmpty ? "Now playing, \(title)" : "Now playing, \(title), \(subtitle)")
  }

  // MARK: Hover

  /// One area for the card's life (`.inVisibleRect` follows its size by itself): growing changes its frame, and an area
  /// made again then was never entered (the pointer was already on it), so the pointer leaving sent no exit and the card
  /// stayed grown (`ui/now playing: … one row again with the pointer away`).
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard tracking == nil else { return }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { setHovering(true) }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { setHovering(false) }

  /// With the list above it, which gives the card its room: one animation for both.
  func setHovering(_ on: Bool) {
    guard on != hovering else { return }
    hovering = on
    grownChanged()
  }

  /// Grown or back at rest (the pointer, or the keyboard focus): with the list above it, one animation for both.
  private func grownChanged() {
    let now = grown
    guard now != lastGrown else { return }
    lastGrown = now
    syncTags()
    let motion = reduceMotion ? nil : AnimationPolicy.app(.easeInOut(duration: 0.16))
    layoutMotion = motion
    onHeightChange?(motion)
    needsLayout = true
    layoutSubtreeIfNeeded()
    layoutMotion = nil
  }

  /// The page's icon at rest, a button to the page.
  final class IconButton: NSView {
    var action: (() -> Void)?
    /// Faded out: no clicks.
    var isOff = false
    private let favicon: TwinFavicon

    init(app: AppState, tab: BrowserTab) {
      favicon = TwinFavicon(app: app)
      super.init(frame: .zero)
      wantsLayer = true
      favicon.tab = tab
      favicon.size = TwinNowPlayingCard.iconSize
      favicon.cornerRadius = 3.5
      addSubview(favicon)
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { isOff ? nil : super.hitTest(point) }
    /// Faded out (the card grown): out of the accessibility tree, as SwiftUI's removed view.
    override func isAccessibilityElement() -> Bool { !isOff && super.isAccessibilityElement() }
    override func accessibilityPerformPress() -> Bool {
      guard !isOff, let action else { return false }
      action()
      return true
    }

    override func layout() {
      super.layout()
      let side = TwinNowPlayingCard.iconSize
      favicon.frame = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
    }

    /// Today's is a SwiftUI `Button`, which since macOS 15 takes the click that makes its window key
    /// (`allowsWindowActivationEvents`).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }

    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(bounds, cursor: .pointingHand)
    }
  }

  /// The grown card's lines above the row: who plays it, then the icon and the title (its end clear of ✕), a button to
  /// the page.
  final class TitleButton: NSView {
    var action: (() -> Void)?
    /// Faded out: no clicks.
    var isOff = false
    private let favicon: TwinFavicon
    private let caption = TwinLabel(labelWithString: "")
    private let clip = NSView()
    private let title = TwinLabel(labelWithString: "")
    private var running: String?

    init(app: AppState, tab: BrowserTab) {
      favicon = TwinFavicon(app: app)
      super.init(frame: .zero)
      wantsLayer = true
      favicon.tab = tab
      favicon.size = TwinNowPlayingCard.iconSize
      favicon.cornerRadius = 3.5
      caption.font = .systemFont(ofSize: 11)
      caption.lineBreakMode = .byTruncatingTail
      caption.maximumNumberOfLines = 1
      title.font = .systemFont(ofSize: 12, weight: .medium)
      title.lineBreakMode = .byTruncatingTail
      title.maximumNumberOfLines = 1
      clip.wantsLayer = true
      clip.layer?.masksToBounds = true
      clip.addSubview(title)
      for view in [caption, favicon, clip] as [NSView] { addSubview(view) }
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
    }

    /// Its parts' E2E frames, only while the card is grown.
    func setTagged(_ on: Bool) {
      for (view, id) in [(caption as NSView, "subtitle"), (favicon, "icon"), (clip, "title")] {
        if on { E2EViewFramesTwin.tag(view, "sidebar.nowPlaying.\(id)") } else { E2EViewFramesTwin.untag(view) }
      }
    }

    /// It took or lost the keyboard focus (`.focused($focus, equals: "open")`).
    var onKeyboardFocus: ((Bool) -> Void)?
    override var acceptsFirstResponder: Bool { !isOff && NSApp.isFullKeyboardAccessEnabled && !TwinSidebar.isParked(self) }
    override var canBecomeKeyView: Bool { acceptsFirstResponder }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    override func becomeFirstResponder() -> Bool {
      let took = super.becomeFirstResponder()
      if took { onKeyboardFocus?(true) }
      return took
    }
    override func resignFirstResponder() -> Bool {
      let gave = super.resignFirstResponder()
      if gave { onKeyboardFocus?(false) }
      return gave
    }
    override func keyDown(with event: NSEvent) {
      guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty, event.charactersIgnoringModifiers == " " else {
        return super.keyDown(with: event)
      }
      action?()
    }
    /// Faded out (the card at rest): out of the accessibility tree.
    override func isAccessibilityElement() -> Bool { !isOff && super.isAccessibilityElement() }
    override func accessibilityPerformPress() -> Bool {
      guard !isOff, let action else { return false }
      action()
      return true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { isOff || super.hitTest(point) == nil ? nil : self }

    func show(title text: String, subtitle: String, runs: Bool, appearance: NSAppearance) {
      let w = TwinNowPlayingCard.controlWidth
      var y: CGFloat = 0
      caption.isHidden = subtitle.isEmpty
      if !subtitle.isEmpty {
        caption.stringValue = subtitle
        caption.textColor = NSColor.labelColor.opacity(0.55)
        let s = caption.intrinsicContentSize
        caption.frame = CGRect(x: w + 5 - 2, y: (TwinNowPlayingCard.captionHeight - s.height) / 2, width: max(0, bounds.width - w - 5 + 4),
                               height: s.height)
        y = TwinNowPlayingCard.captionHeight
      }
      let side = TwinNowPlayingCard.iconSize
      let row = TwinNowPlayingCard.titleRowHeight
      favicon.frame = CGRect(x: (w - side) / 2, y: y + (row - side) / 2, width: side, height: side)
      // The title: from 5 pt after the icon's column to ✕'s room.
      let box = CGRect(x: w + 5, y: y, width: max(0, bounds.width - w - 5 - w), height: row)
      clip.frame = box
      title.stringValue = text
      title.textColor = NSColor.labelColor.opacity(0.85)
      let full = title.intrinsicContentSize
      let overflow = max(0, full.width - 4 - box.width).rounded()
      let run = runs && overflow > 1
      title.lineBreakMode = run ? .byClipping : .byTruncatingTail
      title.frame = CGRect(x: -2, y: (row - full.height) / 2, width: run ? full.width : box.width + 4, height: full.height)
      // `MarqueeText`: a run for this text at this width, once; back at once when it stops.
      let key = run ? "\(text)\(overflow)" : nil
      guard key != running else { return }
      running = key
      guard let titleLayer = title.layer ?? { title.wantsLayer = true; return title.layer }() else { return }
      titleLayer.removeAnimation(forKey: "twin.marquee")
      titleLayer.setAffineTransform(.identity)
      if run {
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = 0
        slide.toValue = -overflow
        slide.duration = Double(overflow) / 30
        slide.beginTime = titleLayer.convertTime(CACurrentMediaTime(), from: nil) + 0.35
        slide.timingFunction = CAMediaTimingFunction(name: .linear)
        slide.fillMode = .both
        slide.isRemovedOnCompletion = false
        titleLayer.add(slide, forKey: "twin.marquee")
      }
    }

    /// Today's is a SwiftUI `Button`, which since macOS 15 takes the click that makes its window key
    /// (`allowsWindowActivationEvents`).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }

    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(bounds, cursor: .pointingHand)
    }
  }
}
