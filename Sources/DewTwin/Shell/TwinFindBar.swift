import AppKit
import DewCore

/// The find-in-page bar (Content/Feedback/FindBarView.swift's `FindBarView`, in AppKit) over the top of a page, under its
/// band: at its right, the count (10 pt light, secondary, 20 pt before the field), the rounded field (up to 200 pt),
/// previous and next (25 × 30, a hairline between; always there, greyed until there's a match to step to: main
/// 1b0f1de59, so the field keeps its place when the search answers) and Done (60 pt, the content
/// button's cancel in a bar: on the band's colour a step lighter in Magic, else the background's; it presses in and
/// bounces back), 10 pt in; on the frame's glass in the bar's colour (the band's in
/// Magic, else the title bar's). Typing searches 0.2 s later from the top (the Find pasteboard gets the query, not from
/// a private page); Return steps forward (⇧Return back), Esc or Done ends the search.
///
/// In a mini-window and over a Peek it sits on the frame's colour. It slides in from the top and back everywhere (its
/// hosts move it, `FindBarView.slide`: 0.2 s easing in and out, as today's `.transition(.move(edge: .top))`); over a page
/// in a pane only as it opens or closes (`FindBarView.setShown`, main a9153621f), clipped below the band.
@MainActor
final class TwinFindBar: NSView, NSTextFieldDelegate {
  private let app: AppState
  /// The pane's page, or nil over a Peek (`FindBarView(peek:find:)`).
  let tab: BrowserTab?
  private let peek: (any BrowserHandle)?
  /// What it searches with: the page's live state, or the Peek's own find.
  private let find: any FindInPageState
  private let glass: NSView
  private let fill = TwinGlassFillView()
  private let count = TwinLabel(labelWithString: "")
  private let field = NSTextField()
  private let previous = TwinTopBarButton(symbol: "chevron.left", identifier: "findBar.previous")
  private let next = TwinTopBarButton(symbol: "chevron.right", identifier: "findBar.next")
  private let divider = TwinStillLayer()
  private let done: TwinContentNavigationButton
  private var pendingFind: DispatchWorkItem?
  private var observation: TwinObservation?
  private var lastFocusRequests: Int
  /// Done or Esc: the bar is going, its field has let the keys go and doesn't take them again (today's `closing`).
  private var closing = false
  private var tips: [TwinToolTip] = []
  /// Its tooltips are hidden while this holds (`dewToolTipsHidden`: a mini-window's question or command modal over the
  /// page); read under observation by each tip.
  var tipsHiddenWhen: (() -> Bool)? { didSet { for tip in tips { tip.hiddenWhen = tipsHiddenWhen } } }
  /// Its height (the 30 pt arrows' row).
  static let height: CGFloat = 50
  /// Today's bar is as tall as its row: 10 pt above and below the tallest of the field, Done and the 30 pt arrows, which
  /// are always there since main 1b0f1de59 (50 pt; it was 47 open and empty).
  var height: CGFloat {
    20 + max(30, field.intrinsicContentSize.height, done.fittingSize.height).rounded(.up)
  }
  /// Told when `height` changes (a result came or went): its host lays it out again.
  var onHeightChange: (() -> Void)?
  private var lastHeight: CGFloat?
  /// In a mini-window: on the frame's colour (`PaneToolbarTint.frame`), never the band's.
  private let onFrame: Bool
  /// What `layout` draws, read outside layout and compared as a whole (port rule 1): the band's tint followed the page's
  /// load progress (`PaneToolbarTint(tab:)` reads its load state), and every progress step laid the bar out again.
  private var shown: Shown

  struct Shown: Equatable {
    var tint: PaneToolbarTint
    var followsBand: Bool
    var incognito: Bool
    var query: String
    var result: FindResult?
    var focusRequests: Int
  }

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
    shown = Shown(tint: PaneToolbarTint(color: .clear, colorScheme: nil), followsBand: false, incognito: false, query: "", result: nil,
                  focusRequests: 0)
    if #available(macOS 26, *) { glass = TwinGlassView() } else { glass = NSView() }
    done = TwinContentNavigationButton(app: app, title: "Done", style: .cancel, inModal: true)
    super.init(frame: .zero)
    wantsLayer = true
    fill.wantsLayer = true
    if #available(macOS 26, *), let g = glass as? TwinGlassView { g.contentView = fill } else { glass.addSubview(fill) }
    addSubview(glass)
    count.font = .systemFont(ofSize: 10, weight: .light)
    count.textColor = .secondaryLabelColor
    field.bezelStyle = .roundedBezel
    field.placeholderString = "Search"
    field.stringValue = find.findQuery
    field.delegate = self
    field.setAccessibilityIdentifier("findBar.field")
    // Typed in like its page's own field: ⌘W, ⌘T, ⌘L… run from it, on its page (`FindFieldRegistry`).
    FindFieldRegistry.register(field: field, tabID: tab?.id)
    previous.action = { [weak self] in self?.step(forward: false) }
    next.action = { [weak self] in self?.step(forward: true) }
    done.action = { [weak self] in self?.finish() }
    done.setAccessibilityIdentifier("findBar.done")
    E2EViewFramesTwin.tag(done, "findBar.done.\(tab?.id.uuidString ?? "peek")")
    // The field's frame for the one-movement E2E (today's `findBar.field.<tab>`, main 1b0f1de59).
    E2EViewFramesTwin.tag(field, "findBar.field.\(tab?.id.uuidString ?? "peek")")
    // The › button's frame for the stepping E2E (today's `findBar.next.<tab>`).
    E2EViewFramesTwin.tag(next, "findBar.next.\(tab?.id.uuidString ?? "peek")")
    for view in [count, field, previous, next, done] as [NSView] { addSubview(view) }
    layer?.addSublayer(divider)
    divider.zPosition = 10
    tips = [TwinToolTip(on: previous, app: app, text: { "Previous match" }), TwinToolTip(on: next, app: app, text: { "Next match" })]
    // FindBarView's `.accessibilityLabel`s (the buttons otherwise speak their chevrons' names).
    previous.setAccessibilityLabel("Previous match")
    next.setAccessibilityLabel("Next match")
    setAccessibilityIdentifier("findBar")
    E2EViewFramesTwin.tag(self, "findBar")
    observation = TwinObservation(value: { [weak self] in self?.readShown() }, changed: { [weak self] _ in self?.update() })
    shown = readShown()
    // No slide: today's `.transition(.move(edge: .top))` runs under no animation (⌘F sets isFinding outside one), so the
    // bar comes and goes at once there too.
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func isAccessibilityElement() -> Bool { super.isAccessibilityElement() && TwinAccessibility.isDrawn(self) }
  /// Out of the accessibility tree while it isn't drawn (hidden, or faded out), as today's.
  override func accessibilityChildren() -> [Any]? { TwinAccessibility.isDrawn(self) ? super.accessibilityChildren() : [] }

  private var browser: (any BrowserHandle)? { peek ?? tab.flatMap { app.runtime.browser(for: $0) } }
  private var isPrivate: Bool { tab.map { app.runtime.isPrivate($0) } ?? peek?.profile.isIncognito ?? false }
  private var hasQuery: Bool { !find.findQuery.isEmpty }

  private func readShown() -> Shown {
    Shown(tint: tint, followsBand: followsBand, incognito: app.palette.incognito, query: find.findQuery, result: find.findResult,
          focusRequests: find.findFocusRequests)
  }

  /// In Magic the bar is the page's (the band's look), never on the frame.
  private var followsBand: Bool { !onFrame && app.palette.setting == .magic && !app.palette.incognito }

  /// `FindBarView.tint`: on the frame, the frame's; in Magic the page's band look, else the title bar's.
  private var tint: PaneToolbarTint {
    let palette = app.palette
    if onFrame { return .frame(palette) }
    return followsBand && TwinMeasure.split != "band" ? PaneToolbarTint(tab: tab, palette: palette)
      : PaneToolbarTint(color: palette.titleBar, colorScheme: palette.titleBarColorScheme)
  }

  /// The page card that let go of a page's bar this turn. The bar it shows next is another page's in the same place: today's
  /// pane keeps one `FindBarView` and hands it the other page, so no `onAppear` runs and the keys stay where they are
  /// (switching between two pages with their bars open leaves them in the page). Cleared at the turn's end.
  private static weak var replacedIn: NSView?

  override func viewWillMove(toSuperview newSuperview: NSView?) {
    // Only a pane still on screen: one being freed takes its subviews off in its dealloc, and a weak reference to it then
    // aborts the app (objc_initWeak on a deallocating object; crashed the twin's ui run at be6e8bc21).
    if newSuperview == nil, tab != nil, let pane = superview, pane.window != nil {
      Self.replacedIn = pane
      DispatchQueue.main.async { [weak pane] in if Self.replacedIn === pane { Self.replacedIn = nil } }
    }
    super.viewWillMove(toSuperview: newSuperview)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else { pendingFind?.cancel(); return }
    closing = false
    // Another page's bar in the place this one's was: today's same view, given the page (no `onAppear`).
    if tab != nil, let pane = superview, Self.replacedIn === pane {
      Self.replacedIn = nil
      return
    }
    // `onAppear`: the field takes the keys; opened with a query, its matches at once.
    DispatchQueue.main.async { [weak self] in
      guard let self, let window = self.window, !self.closing else { return }
      window.makeFirstResponder(self.field)
      if self.hasQuery, self.find.findResult == nil { self.findNow(writesPasteboard: false) }
    }
  }

  private func update() {
    shown = readShown()
    // Find Previous opened it: one back from where its search lands.
    if find.findOpensBackward, let result = find.findResult, result.isFinal {
      find.findOpensBackward = false
      if FindInPageCopy.canStep(result) { step(forward: false) }
    }
    // ⌘F with the bar open: back to the field.
    if find.findFocusRequests != lastFocusRequests {
      lastFocusRequests = find.findFocusRequests
      // Not while it's going: the field taking the keys back would bring its glow over the band.
      if !closing { window?.makeFirstResponder(field) }
    }
    if field.stringValue != find.findQuery, field.currentEditor() == nil { field.stringValue = find.findQuery }
    needsLayout = true
    let now = height
    if lastHeight != now {
      lastHeight = now
      // Its top stays where it is (the hosts are flipped); the host places it again too.
      if superview?.isFlipped == true, frame.height != now { frame.size.height = now }
      onHeightChange?()
    }
  }

  override func layout() {
    super.layout()
    // Stored state only (`shown`).
    let tint = shown.tint
    let appearance = tint.colorScheme?.appearance ?? effectiveAppearance
    self.appearance = tint.colorScheme?.appearance
    glass.frame = bounds
    fill.frame = glass.bounds
    // On glass, the opacity in the colour, as today's `FrameGlass`.
    var fillOpacity: Double = 1
    if #available(macOS 26, *), glass is TwinGlassView {
      fillOpacity = shown.incognito ? InkGlass.glassFillOpacity : Palette.glassFillOpacity(dark: ColorMath.isDark(appearance))
    }
    fill.layer?.backgroundColor = tint.color.opacity(fillOpacity).cgColor(in: appearance)
    fill.alphaValue = 1
    var x = bounds.width - 10
    // Done.
    done.style = shown.followsBand ? .cancelOn(tint.color) : .cancel
    let doneHeight = done.fittingSize.height
    x -= 60
    // Today's row is a first-baseline HStack (centred by its 10 pt padding), not centred piece by piece: against its
    // pixels, Done sits 1 pt, the field 1 pt and the count 2 pt below their centred places.
    // The arrows are always in the row (main 1b0f1de59).
    let arrowRow = true
    let scale = window?.backingScaleFactor ?? 2
    done.frame = CGRect(x: x, y: TwinPixel.round((bounds.height - doneHeight) / 2, scale: scale) + (arrowRow ? 1 : 0), width: 60, height: doneHeight)
    x -= 5
    // Previous and next, always there, off until there's a match to step to (`FindBarView.canStep`).
    let canStep = !shown.query.isEmpty && FindInPageCopy.canStep(shown.result)
    previous.isEnabled = canStep
    next.isEnabled = canStep
    // Each arrow is today's `TopBarButtonStyle` round a 25 pt label: 5 pt of padding each side, 35 pt wide.
    x -= 35
    next.frame = CGRect(x: x, y: (bounds.height - 30) / 2, width: 35, height: 30)
    x -= 1
    divider.frame = CGRect(x: x, y: (bounds.height - 30) / 2 + 5, width: 1, height: 20)
    // Today's `Divider().opacity(0.5)`: the separator colour in the bar's appearance at half its own alpha.
    divider.backgroundColor = NSColor.separatorColor.opacity(0.5).cgColor(in: appearance)
    x -= 35
    previous.frame = CGRect(x: x, y: (bounds.height - 30) / 2, width: 35, height: 30)
    x -= 5
    // The field, then the count.
    let fieldHeight = field.intrinsicContentSize.height
    let fieldWidth = min(200, max(0, x - 10))
    x -= fieldWidth
    // With no result the bar is 47 pt and the field's centred place a half pixel at 1x: today's (an NSViewRepresentable
    // SwiftUI places) takes the pixel above it there, where SwiftUI's views take the one below (at 1x: the empty
    // bar's field a pixel low, its ring and placeholder; with a result both agree).
    let fieldY = arrowRow ? TwinPixel.round((bounds.height - fieldHeight) / 2, scale: scale) + 1
      : (((bounds.height - fieldHeight) / 2 * scale) - 0.5).rounded(.up) / scale
    field.frame = CGRect(x: x, y: fieldY, width: fieldWidth, height: fieldHeight)
    if !shown.query.isEmpty, let label = FindInPageCopy.matchLabel(for: shown.result) {
      count.isHidden = false
      if count.stringValue != label { count.stringValue = label }
      let s = count.intrinsicContentSize
      count.frame = CGRect(x: x - 5 - 20 - s.width + 2, y: (bounds.height - s.height) / 2 + 2, width: s.width, height: s.height)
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
      // Pointer action: find-shift-click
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

  /// Done, Esc: the search ends with the bar, its count goes. The field lets the keys go first and the bar slides out a
  /// turn later (`FindBarView.done`, main a9153621f): the field's focus glow is AppKit's, drawn outside the bar's clip, and
  /// sliding out with it went up over the band or a mini-window's header.
  private func finish() {
    pendingFind?.cancel()
    pendingFind = nil
    browser?.stopFinding(clearSelection: true)
    find.findResult = nil
    find.findOpensBackward = false
    closing = true
    if let window, field.currentEditor() != nil { window.makeFirstResponder(nil) }
    let find = find
    DispatchQueue.main.async { FindBarView.setShown(false, for: find) }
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
}
