import AppKit
import DewCore

/// The find-in-page bar (Content/Feedback/FindBarView.swift's `FindBarView`, in AppKit) over the top of a page, under its
/// band: at its right, the count (10 pt light, secondary, 20 pt before the field), the rounded field (up to 200 pt),
/// previous and next (25 × 30, a hairline between, greyed when there's nothing to step to) and Done (60 pt, 12 pt
/// medium on the band's colour a step lighter, r7), 10 pt in; on the frame's glass in the bar's colour (the band's in
/// Magic, else the title bar's). Typing searches 0.2 s later from the top (the Find pasteboard gets the query, not from
/// a private page); Return steps forward (⇧Return back), Esc or Done ends the search.
///
/// In a mini-window it sits on the frame's colour.
///
/// Not built yet: Peek's bar, Done's bouncy press, the slide in from the top (`TwinStub`).
@MainActor
final class TwinFindBar: NSView, NSTextFieldDelegate {
  private let app: AppState
  /// The pane's page, or nil over a Peek (`FindBarView(peek:find:)`).
  let tab: BrowserTab?
  private let peek: (any BrowserHandle)?
  /// What it searches with: the page's live state, or the Peek's own find.
  private let find: any FindInPageState
  private let glass: NSView
  private let fill = NSView()
  private let count = TwinLabel(labelWithString: "")
  private let field = NSTextField()
  private let previous = TwinTopBarButton(symbol: "chevron.left", identifier: "findBar.previous")
  private let next = TwinTopBarButton(symbol: "chevron.right", identifier: "findBar.next")
  private let divider = TwinStillLayer()
  private let done = DoneButton()
  private var pendingFind: DispatchWorkItem?
  private var observation: TwinObservation?
  private var lastFocusRequests: Int
  private var tips: [TwinToolTip] = []
  static let height: CGFloat = 50
  /// In a mini-window: on the frame's colour (`PaneToolbarTint.frame`), never the band's.
  private let onFrame: Bool

  convenience init(app: AppState, tab: BrowserTab, inMiniWindow: Bool = false) {
    self.init(app: app, tab: tab, peek: nil, find: tab.liveState, onFrame: inMiniWindow)
  }

  /// Over a Peek: on the frame's colour, its own find.
  convenience init(app: AppState, peek: any BrowserHandle, find: PeekFindState) {
    self.init(app: app, tab: nil, peek: peek, find: find, onFrame: true)
  }

  private init(app: AppState, tab: BrowserTab?, peek: (any BrowserHandle)?, find: any FindInPageState, onFrame: Bool) {
    self.app = app
    self.tab = tab
    self.peek = peek
    self.find = find
    self.onFrame = onFrame
    lastFocusRequests = find.findFocusRequests
    if #available(macOS 26, *) { glass = NSGlassEffectView() } else { glass = NSView() }
    super.init(frame: .zero)
    wantsLayer = true
    fill.wantsLayer = true
    if #available(macOS 26, *), let g = glass as? NSGlassEffectView { g.contentView = fill } else { glass.addSubview(fill) }
    addSubview(glass)
    count.font = .systemFont(ofSize: 10, weight: .light)
    count.textColor = .secondaryLabelColor
    field.bezelStyle = .roundedBezel
    field.placeholderString = "Search"
    field.stringValue = find.findQuery
    field.delegate = self
    field.setAccessibilityIdentifier("findBar.field")
    previous.action = { [weak self] in self?.step(forward: false) }
    next.action = { [weak self] in self?.step(forward: true) }
    done.action = { [weak self] in self?.finish() }
    done.setAccessibilityIdentifier("findBar.done")
    E2EViewFramesTwin.tag(done, "findBar.done.\(tab?.id.uuidString ?? "peek")")
    for view in [count, field, previous, next, done] as [NSView] { addSubview(view) }
    layer?.addSublayer(divider)
    divider.zPosition = 10
    tips = [TwinToolTip(on: previous, app: app, text: { "Previous match" }), TwinToolTip(on: next, app: app, text: { "Next match" })]
    setAccessibilityIdentifier("findBar")
    E2EViewFramesTwin.tag(self, "findBar")
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.find.findResult
      _ = self.find.findQuery
      _ = self.find.findFocusRequests
      _ = self.tint.color
    }, changed: { [weak self] _ in self?.update() })
    // No slide: today's `.transition(.move(edge: .top))` runs under no animation (⌘F sets isFinding outside one), so the
    // bar comes and goes at once there too.
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var browser: (any BrowserHandle)? { peek ?? tab.flatMap { app.runtime.browser(for: $0) } }
  private var isPrivate: Bool { tab.map { app.runtime.isPrivate($0) } ?? peek?.profile.isIncognito ?? false }
  private var hasQuery: Bool { !find.findQuery.isEmpty }

  /// In Magic the bar is the page's (the band's look), never on the frame.
  private var followsBand: Bool { !onFrame && app.palette.setting == .magic && !app.palette.incognito }

  /// `FindBarView.tint`: on the frame, the frame's; in Magic the page's band look, else the title bar's.
  private var tint: PaneToolbarTint {
    let palette = app.palette
    if onFrame { return .frame(palette) }
    return followsBand ? PaneToolbarTint(tab: tab, palette: palette)
      : PaneToolbarTint(color: palette.titleBar, colorScheme: palette.titleBarColorScheme)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else { pendingFind?.cancel(); return }
    // `onAppear`: the field takes the keys; opened with a query, its matches at once.
    DispatchQueue.main.async { [weak self] in
      guard let self, let window = self.window else { return }
      window.makeFirstResponder(self.field)
      if self.hasQuery, self.find.findResult == nil { self.findNow(writesPasteboard: false) }
    }
  }

  private func update() {
    // Find Previous opened it: one back from where its search lands.
    if find.findOpensBackward, let result = find.findResult, result.isFinal {
      find.findOpensBackward = false
      if FindInPageCopy.canStep(result) { step(forward: false) }
    }
    // ⌘F with the bar open: back to the field.
    if find.findFocusRequests != lastFocusRequests {
      lastFocusRequests = find.findFocusRequests
      window?.makeFirstResponder(field)
    }
    if field.stringValue != find.findQuery, field.currentEditor() == nil { field.stringValue = find.findQuery }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let tint = self.tint
    let appearance = tint.colorScheme.map { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua)! } ?? effectiveAppearance
    self.appearance = tint.colorScheme.map { NSAppearance(named: $0 == .dark ? .darkAqua : .aqua)! }
    glass.frame = bounds
    fill.frame = glass.bounds
    fill.layer?.backgroundColor = tint.color.cgColor(in: appearance)
    if #available(macOS 26, *), glass is NSGlassEffectView {
      fill.alphaValue = app.palette.incognito ? InkGlass.glassFillOpacity : Palette.glassFillOpacity(dark: ColorMath.isDark(appearance))
    } else {
      fill.alphaValue = 1
    }
    var x = bounds.width - 10
    // Done.
    done.style(color: followsBand ? tint.color : app.palette.background.highlighted(.low),
               appearance: appearance)
    x -= 60
    done.frame = CGRect(x: x, y: (bounds.height - 26) / 2, width: 60, height: 26)
    x -= 5
    // Previous and next, while there's a result.
    let result = hasQuery ? find.findResult : nil
    previous.isHidden = result == nil
    next.isHidden = result == nil
    divider.isHidden = result == nil
    if let result {
      let canStep = FindInPageCopy.canStep(result)
      previous.isEnabled = canStep
      next.isEnabled = canStep
      x -= 25
      next.frame = CGRect(x: x, y: (bounds.height - 30) / 2, width: 25, height: 30)
      x -= 1
      divider.frame = CGRect(x: x, y: (bounds.height - 30) / 2 + 5, width: 1, height: 20)
      divider.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor
      x -= 25
      previous.frame = CGRect(x: x, y: (bounds.height - 30) / 2, width: 25, height: 30)
      x -= 5
    }
    // The field, then the count.
    let fieldHeight = field.intrinsicContentSize.height
    let fieldWidth = min(200, max(0, x - 10))
    x -= fieldWidth
    field.frame = CGRect(x: x, y: (bounds.height - fieldHeight) / 2, width: fieldWidth, height: fieldHeight)
    if hasQuery, let label = FindInPageCopy.matchLabel(for: find.findResult) {
      count.isHidden = false
      count.stringValue = label
      let s = count.intrinsicContentSize
      count.frame = CGRect(x: x - 5 - 20 - s.width + 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
    } else {
      count.isHidden = true
    }
  }

  // MARK: The search

  func controlTextDidChange(_ obj: Notification) {
    find.findQuery = field.stringValue
    scheduleFind()
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.insertNewline(_:)):
      guard hasQuery else { return true }
      if pendingFind != nil || find.findResult == nil { findNow(); return true }
      step(forward: NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
      return true
    case #selector(NSResponder.cancelOperation(_:)):
      finish()
      return true
    default:
      return false
    }
  }

  private func step(forward: Bool) {
    browser?.find(find.findQuery, forward: forward, matchCase: false, findNext: true)
  }

  /// Done, Esc: the search ends with the bar, its count goes.
  private func finish() {
    pendingFind?.cancel()
    pendingFind = nil
    browser?.stopFinding(clearSelection: true)
    find.findResult = nil
    find.findOpensBackward = false
    find.isFinding = false
  }

  private func scheduleFind() {
    pendingFind?.cancel()
    let query = find.findQuery
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.pendingFind = nil
      self.search(query, writesPasteboard: true)
    }
    pendingFind = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
  }

  private func findNow(writesPasteboard: Bool = true) {
    pendingFind?.cancel()
    pendingFind = nil
    search(find.findQuery, writesPasteboard: writesPasteboard)
  }

  private func search(_ query: String, writesPasteboard: Bool) {
    guard !query.isEmpty else {
      browser?.stopFinding(clearSelection: true)
      find.findResult = nil
      return
    }
    if writesPasteboard, !isPrivate {
      let pasteboard = NSPasteboard(name: .find)
      pasteboard.clearContents()
      pasteboard.setString(query, forType: .string)
    }
    browser?.find(query, forward: true, matchCase: false, findNext: false)
  }

  /// Done (`ContentNavigationButton(style: .cancel / .cancelOn, inModal: true)`).
  final class DoneButton: NSView {
    var action: (() -> Void)?
    private let label = TwinLabel(labelWithString: "Done")
    private var hovering = false
    private var base: NSColor = .clear
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.cornerRadius = 7
      layer?.cornerCurve = .continuous
      label.font = .systemFont(ofSize: 12, weight: .medium)
      label.textColor = .secondaryLabelColor
      addSubview(label)
      setAccessibilityRole(.button)
      setAccessibilityLabel("Done")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func style(color: NSColor, appearance: NSAppearance) {
      base = color
      layer?.backgroundColor = color.highlighted(.low).highlighted(hovering ? .low : nil).cgColor(in: appearance)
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

    override func mouseEntered(with event: NSEvent) { hovering = true; style(color: base, appearance: effectiveAppearance) }
    override func mouseExited(with event: NSEvent) { hovering = false; style(color: base, appearance: effectiveAppearance) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
  }
}
