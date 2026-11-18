import AppKit
import DewCore
import SwiftUI

/// Plays a Help guide (`Guide`): for each step, a box on the
/// control it names (in `dew point`'s style, in Dew Agent's colour) and a card beside it that says what to do, its notch
/// towards the box, and Dew moves on by itself once the step's condition holds. Only Dew Agent starts one (its Show me).
///
/// - The box is drawn by a click-through window over the window the control is in: the guide's window or one of its own
///   (a popover, a panel), never another browser window. The person clicks the real control: pointing never clicks.
/// - The card is a panel that never takes the keyboard, so typing goes on in Lazy Search; it sits clear of the control,
///   and of Lazy Search's results while they show. Next moves on (running the next step's `open`), End or Esc ends; Esc
///   only in the guide's window with nothing else to take it (a Dew panel, a field, the page).
/// - A step whose condition already holds when it starts is passed. A control that isn't on screen is brought out:
///   a hidden top bar or sidebar shows (as hovering their edge does) until the step moves on; still not there, the card
///   says so and offers Next.
/// - Only changes in the guide's own window count, and nothing moves on while Dew isn't in front. The guide ends with its
///   window.
@MainActor
final class GuidePlayer {
  static let shared = GuidePlayer()

  private(set) var guide: Guide?
  private(set) var stepIndex = 0
  /// The state when the current step started: its conditions compare against it.
  private var start = GuideState()
  private weak var app: AppState?
  private weak var env: CommandEnvironment?
  private var timer: Timer?
  private var keyMonitor: Any?
  private var markWindow: GuideMarkWindow?
  private var cardPanel: GuideCardPanel?
  private let card = GuideCardModel()
  /// When the step's control was last missing; the card says it can't find it after a moment.
  private var missingSince: Date?
  /// The step is done: ✓, then the next one.
  private var doneAt: Date?
  /// Lazy Search was open at some point during this step (`page.opened` counts only a page opened from it).
  private var sawCommandBar = false
  /// When the conditions were last read.
  private var lastConditions: Date?
  private struct Drawn: Equatable { var screen: NSRect?; var panel: NSRect?; var done: Bool; var index: Int; var missing: Bool }
  private var appActivity: [NSObjectProtocol] = []
  /// What was last drawn, to skip laying out again when nothing changed.
  private var lastDrawn: Drawn?
  private var windowClosing: NSObjectProtocol?
  /// Where the player drew last (read by the E2E tests): the control's frame on screen, and the card's.
  private(set) var pointedAt: (id: String, screen: NSRect)?
  var cardFrame: NSRect? { cardPanel?.isVisible == true ? cardPanel?.frame : nil }
  /// The edge of the card its notch is on (towards the box), nil without one.
  var cardNotchEdge: GuideCardPlacement.Edge? { cardFrame == nil ? nil : card.notch?.edge }
  var isPlaying: Bool { guide != nil }
  /// The last card says Done.
  var isFinishing: Bool { isPlaying && card.finished }
  /// What the card says now (read by the E2E tests).
  var cardNote: String { card.note }
  /// The step is being passed because it was already so ("This page is already locked"): if that stops being so before
  /// it moves on (a click on the lock unlocked the page), the step is back on.
  private var passingAsAlready = false
  /// The note the card shows, as written (with `{overrideKey}`): a step's, or its `already`.
  private var shownNote = ""

  /// The person's keys for a command, as notes show them ("⌥⌘S"); nil when it has none.
  static func keys(_ id: CommandID, env: CommandEnvironment?) -> String? { env?.shortcuts.glyphs(for: id) }

  /// A step's note as the card shows it: the person's keys, and the one override key set now (as the chat's card).
  private func noteText(_ note: String) -> String { Guide.shown(note, env: env) }

  // MARK: Playing

  func play(_ guide: Guide, app: AppState, env: CommandEnvironment) {
    end()
    self.guide = guide
    self.app = app
    self.env = env
    card.title = guide.title
    card.total = guide.steps.count
    card.next = { [weak self] in self?.next() }
    card.end = { [weak self] in self?.end() }
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, event.keyCode == 53, self.isPlaying, self.escapeEndsGuide(event) else { return event }
      self.end()
      return nil
    }
    windowClosing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: app.window, queue: .main) {
      [weak self] _ in MainActor.assumeIsolated { self?.end() }
    }
    // Nothing runs while Dew is in the back: the timer stops, and starts again when it's in front.
    appActivity = [
      NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.pause() }
      },
      NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.resume() }
      },
    ]
    begin(0)
    if NSApp.isActive { resume() } else { pause() }
  }

  /// 6 times a second: the conditions, finding the control, drawing. While a mouse button is down it runs 30 times a
  /// second, so the box follows a dragged control (it trailed a dragged row at 6), then slows down again.
  private func resume() {
    guard isPlaying, timer == nil else { return }
    schedule(fast: NSEvent.pressedMouseButtons != 0)
    tickNow()
  }

  /// Whether the timer runs 30 times a second (a mouse button was down at the last tick), and how many ticks ran: the
  /// cost test reads both.
  private(set) var fast = false
  private(set) var ticks = 0

  private func schedule(fast: Bool) {
    timer?.invalidate()
    self.fast = fast
    timer = Timer.scheduledTimer(withTimeInterval: fast ? 1.0 / 30 : 0.15, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
  }

  /// A tick that does the full work now (a step starting, Dew back in front), not waiting for its turn.
  private func tickNow() {
    lastConditions = nil
    tick()
  }

  private func pause() {
    timer?.invalidate()
    timer = nil
    markWindow?.orderOut(nil)
    cardPanel?.orderOut(nil)
    pointedAt = nil
    lastDrawn = nil
  }

  /// Next: the step is left as it is and the next one starts (its `open` runs); after the last, the guide is done.
  func next() {
    guard let guide else { return }
    if stepIndex + 1 < guide.steps.count { begin(stepIndex + 1) } else { finish() }
  }

  func end() {
    timer?.invalidate()
    timer = nil
    appActivity.forEach { NotificationCenter.default.removeObserver($0) }
    appActivity = []
    if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    keyMonitor = nil
    if let windowClosing { NotificationCenter.default.removeObserver(windowClosing) }
    windowClosing = nil
    release()
    markWindow?.orderOut(nil)
    cardPanel?.orderOut(nil)
    lastDrawn = nil
    guide = nil
    pointedAt = nil
    doneAt = nil
    missingSince = nil
  }

  /// Esc ends the guide only when nothing else would take it: in the guide's window while it's key, with no Dew panel
  /// open (Lazy Search, Settings, a sheet close first), no field with the keyboard (a rename, Find, a popover's name) and
  /// not the page (its own Esc, a video). Otherwise it goes on as if there were no guide.
  private func escapeEndsGuide(_ event: NSEvent) -> Bool {
    guard let app, let env, let window = app.window, event.window === window, window.isKeyWindow, env.modals.modal == nil else { return false }
    let responder = window.firstResponder
    if responder is NSText { return false }
    if let view = responder as? NSView {
      let pages = [app.mainPaneTab, app.currentWorkspace?.secondaryTab].compactMap { $0 }.compactMap { app.runtime.browser(for: $0)?.view }
      if pages.contains(where: { view === $0 || view.isDescendant(of: $0) }) { return false }
    }
    return true
  }

  private func begin(_ index: Int) {
    guard let guide, let env, index < guide.steps.count else { return }
    release()
    stepIndex = index
    doneAt = nil
    missingSince = nil
    sawCommandBar = false
    passingAsAlready = false
    let step = guide.steps[index]
    card.index = index
    card.finished = false
    card.missing = false
    shownNote = step.note
    card.note = noteText(step.note)
    card.done = false
    // Already true as it starts (Lazy Search is open, the side page shows a page): passed, with its ✓, and its `open`
    // isn't run (it would leave Lazy Search open for nothing).
    let condition = try? GuideCondition.parse(step.until).get()
    let before = state()
    // A page already locked: Keep a page's lock step says so instead of asking for the click that would unlock it.
    let alreadyLocked = condition == .pageLocked && before.frontPageLocked
    if let condition, alreadyLocked || before.alreadyDone(condition, isShown: { self.locate($0) != nil }) {
      start = before
      passingAsAlready = alreadyLocked
      if let already = step.already { shownNote = already; card.note = noteText(already) }
      card.done = true
      // Long enough to read a note that says it's already so.
      doneAt = Date().addingTimeInterval(step.already == nil ? 0 : 2.2)
      tickNow()
      return
    }
    if let open = step.open { env.run(CommandID(open)) }
    start = state()
    tickNow()
  }

  private func finish() {
    guard let guide else { return }
    release()
    card.finished = true
    card.done = true
    card.note = noteText(guide.done ?? "")
    pointedAt = nil
    markWindow?.orderOut(nil)
    layoutCard(near: nil)
    let shownFor: TimeInterval = guide.done == nil ? 1.6 : 3.5
    DispatchQueue.main.asyncAfter(deadline: .now() + shownFor) { [weak self] in
      guard let self, self.card.finished, self.guide?.id == guide.id else { return }
      self.end()
    }
  }

  // MARK: Each moment

  private func tick() {
    ticks += 1
    guard let guide, let app, let window = app.window else {
      // The window (or its app) is gone: so is the guide.
      if isPlaying { end() }
      return
    }
    guard !card.finished, stepIndex < guide.steps.count else { return }
    // Paused while Dew isn't in front (or the window is minimized): nothing moves on, nothing is drawn.
    guard NSApp.isActive, window.isVisible, !window.isMiniaturized else {
      markWindow?.orderOut(nil)
      cardPanel?.orderOut(nil)
      pointedAt = nil
      lastDrawn = nil
      return
    }
    let step = guide.steps[stepIndex]
    // The page was unlocked while the card said it was already locked: the lock step is back, waiting for a lock.
    if passingAsAlready, let env, !(app.mainPaneTab?.locked ?? false) {
      passingAsAlready = false
      doneAt = nil
      card.done = false
      shownNote = step.note
      card.note = noteText(step.note)
      start = state()
    }
    // The override key switched while its note shows (the step's, or its `already`): the note names the one set now.
    if shownNote.contains(Guide.overrideKeyToken) {
      let note = noteText(shownNote)
      if card.note != note { card.note = note; lastDrawn = nil }
    }
    // Faster while a mouse button is down (a drag), back to 6 times a second after.
    let held = NSEvent.pressedMouseButtons != 0
    if held != fast, timer != nil { schedule(fast: held) }
    // The conditions 6 times a second whatever the rate.
    let now = Date()
    let readConditions = lastConditions.map { now.timeIntervalSince($0) >= 0.14 } ?? true
    if readConditions { lastConditions = now }
    if let doneAt {
      if Date().timeIntervalSince(doneAt) > 0.6 { next() }
      else { draw(step) }
      return
    }
    if readConditions, case .success(let condition) = GuideCondition.parse(step.until),
       state().holds(condition, since: start, isShown: { self.locate($0) != nil }) {
      card.done = true
      doneAt = Date()
    }
    draw(step)
  }

  private func draw(_ step: Guide.Step) {
    guard let app else { return }
    let id = Guide.anchor(step.point, front: app.mainPaneTab?.id.uuidString)
    if let id {
      // A hidden top bar or sidebar shows as hovering its edge would show it, until the step moves on. Hidden, they stay
      // laid out (their controls have frames), so it's whether they show, not whether the control is found.
      if id.hasPrefix("topbar."), !app.layout.currentShowTopBar { app.layout.guideHoldsTopBar = true }
      let inSidebar = id.hasPrefix("sidebar.") || id.hasPrefix("tabRow.") || id.hasPrefix("applets") || id.hasPrefix("workspaceRow.")
        || id.hasPrefix("workspaceTitle.")
      if inSidebar, !app.layout.sidebarVisible { app.layout.guideHoldsSidebar = true }
    }
    let found = id.flatMap(locate)
    // Lazy Search's panel, while it's open, is part of where the card may go.
    let panel = app.commandSystem?.currentLazySearchModel != nil ? locate("commandBar.panel")?.screen : nil
    if let found {
      missingSince = nil
      // The card is observed: write only a change, or its view runs again on every timer tick.
      if card.missing { card.missing = false }
      // Nothing moved and the card says the same: nothing to lay out again.
      let drawn = Drawn(screen: found.screen, panel: panel, done: card.done, index: stepIndex, missing: false)
      if drawn == lastDrawn, cardPanel?.isVisible == true, markWindow?.isVisible == true {
        pointedAt = (found.id, found.screen)
        return
      }
      lastDrawn = drawn
      pointedAt = (found.id, found.screen)
      // The card first: the arrow starts from where it is now.
      layoutCard(near: found.screen)
      showMark(over: found.window, box: found.screen)
    } else {
      pointedAt = nil
      markWindow?.orderOut(nil)
      if missingSince == nil { missingSince = Date() }
      let missing = Date().timeIntervalSince(missingSince ?? Date()) > 1.2
      if card.missing != missing { card.missing = missing }
      // The card where it was and saying the same: not measured again.
      let drawn = Drawn(screen: nil, panel: panel, done: card.done, index: stepIndex, missing: card.missing)
      guard drawn != lastDrawn || cardPanel?.isVisible != true else { return }
      lastDrawn = drawn
      layoutCard(near: nil)
    }
  }

  /// Puts back what the step brought out.
  private func release() {
    app?.layout.guideHoldsTopBar = false
    app?.layout.guideHoldsSidebar = false
  }

  // MARK: Where things are

  /// The anchor (`{front}` filled in) on screen, in the guide's window or one of its own: a popover or panel (searched
  /// first: they're over it), never another browser window, a mini-window or a page in full screen, whose controls have
  /// the same ids.
  private func locate(_ anchor: String) -> (id: String, window: NSWindow, screen: NSRect)? {
    guard let app, let main = app.window, let id = Guide.anchor(anchor, front: app.mainPaneTab?.id.uuidString) else { return nil }
    // A window with no parent counts too: SwiftUI's popovers (the workspace's settings) and Dew's panels have none. Other
    // browser windows, mini-windows and full-screen pages are left out by their class below.
    func ownedByMain(_ window: NSWindow) -> Bool {
      var parent = window.parent
      while let p = parent { if p === main { return true }; parent = p.parent }
      return window.parent == nil
    }
    let own = NSApp.windows.filter { window in
      window !== main && window.isVisible && !(window is MainWindow) && !(window is MiniWindow) && !(window is HTMLFullscreenWindow)
        && !(window is GuideMarkWindow) && !(window is GuideCardPanel) && ownedByMain(window)
    }
    for window in own + [main] {
      guard let rect = UIAnchors.visibleFrame(id, in: window) else { continue }
      return (id, window, window.convertToScreen(rect))
    }
    return nil
  }

  /// What the conditions read, in the guide's window (a setting only when the step's condition is about it).
  private func state() -> GuideState {
    var state = GuideState()
    guard let app, let env else { return state }
    state.commandBarOpen = app.commandSystem?.currentLazySearchModel != nil
    if state.commandBarOpen { sawCommandBar = true }
    state.commandBarSeenOpen = sawCommandBar
    state.commandBarChoices = env.lazySearchChoices
    let front = app.mainPaneTab
    state.frontPage = front?.id.uuidString
    state.frontPageAddress = front?.url?.absoluteString
    state.frontPageLocked = front?.locked ?? false
    // The right panel shows a page (Dew Agent's chat, the cheat sheet and extensions use it too).
    state.sidePageOpen = app.rightPanel.showing && app.rightPanel.sideViewType == .sideWebView
    state.sidePageFilled = app.splitScreenShowsSideTab
    state.workspaceCount = app.library.workspaces.count
    state.workspaceIDs = Set(app.library.workspaces.map(\.id.uuidString))
    state.workspace = app.currentWorkspace?.id.uuidString
    state.workspaceName = app.currentWorkspace?.title
    state.workspaceProfile = app.currentWorkspace?.profileID?.uuidString ?? "default"
    if let guide, stepIndex < guide.steps.count, case .settingChanged(let key)? = try? GuideCondition.parse(guide.steps[stepIndex].until).get(),
       let setting = DewSettings.setting(key) {
      state.settings[key] = setting.get(env)
    }
    state.shortcutsRevision = env.shortcuts.revision
    return state
  }

  // MARK: Drawing

  private func showMark(over window: NSWindow, box: NSRect) {
    let mark = markWindow ?? GuideMarkWindow()
    markWindow = mark
    mark.level = NSWindow.Level(rawValue: max(window.level.rawValue, NSWindow.Level.normal.rawValue) + 1)
    if mark.frame != window.frame { mark.setFrame(window.frame, display: false) }
    mark.show(box: box, done: card.done)
    if !mark.isVisible { mark.orderFront(nil) }
  }

  /// The card beside `target` (screen), clear of it and of Lazy Search's results; centred near the window's top when
  /// there's nothing to point at.
  private func layoutCard(near target: NSRect?) {
    guard let app, let window = app.window else { return }
    let panel = cardPanel ?? GuideCardPanel(model: card, palette: app.palette)
    cardPanel = panel
    let size = panel.fittingSize
    let bounds = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
    var avoid: [NSRect] = []
    // Close to the box, the card's notch a few points off it.
    if let target { avoid.append(target.insetBy(dx: -GuideMarkWindow.outset, dy: -GuideMarkWindow.outset)) }
    // Lazy Search's panel, its field and the results under it, as tall as they are now.
    if let panel = locate("commandBar.panel")?.screen { avoid.append(panel.insetBy(dx: -8, dy: -8)) }
    let frame = GuideCardPlacement.place(size: size, near: target, in: window.frame, screen: bounds, avoid: avoid, gap: 1)
    let glass = frame.insetBy(dx: GuideCardPanel.inset, dy: GuideCardPanel.inset)
    let notch = target.flatMap {
      GuideCardPlacement.notch(card: glass, control: $0.insetBy(dx: -GuideMarkWindow.outset, dy: -GuideMarkWindow.outset),
                               margin: GuideCardShape.halfBase + Metrics.tabRowCornerRadius)
    }
    if card.notch?.edge != notch?.edge || card.notch?.offset != notch?.offset { card.notch = notch }
    panel.level = NSWindow.Level(rawValue: (markWindow?.level.rawValue ?? NSWindow.Level.normal.rawValue + 1) + 1)
    if panel.frame != frame { panel.setFrame(frame, display: true) }
    if !panel.isVisible { panel.orderFront(nil) }
  }
}

// MARK: - Windows

/// The box: a see-through window over the window the control is in, clicks going through.
final class GuideMarkWindow: NSPanel {
  /// How far the box sits out from the control.
  static let outset: CGFloat = 4
  private let model = GuideMarkModel()

  init() {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    ignoresMouseEvents = true
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    animationBehavior = .none
    collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
    contentView = NSHostingView(rootView: GuideMarkView(model: model))
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  /// `box` in screen coordinates.
  func show(box: NSRect, done: Bool) {
    let r = box.insetBy(dx: -GuideMarkWindow.outset, dy: -GuideMarkWindow.outset)
    let newBox = CGRect(x: r.minX - frame.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    if model.box != newBox { model.box = newBox }
    if model.done != done { model.done = done }
  }
}

/// The card: a panel that never becomes key (typing stays in Lazy Search or the page), its buttons clickable at once.
final class GuideCardPanel: NSPanel {
  /// Room around the card's glass for its notch and shadow.
  static let inset: CGFloat = GuideCardShape.depth + 5

  init(model: GuideCardModel, palette: Palette) {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    animationBehavior = .none
    becomesKeyOnlyIfNeeded = true
    collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
    contentView = FirstClickHostingView(rootView: AnyView(GuideCardView(model: model).environment(palette)))
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  var fittingSize: NSSize { contentView?.fittingSize ?? NSSize(width: 300, height: 110) }
}

private final class FirstClickHostingView: NSHostingView<AnyView> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Views

@MainActor @Observable
final class GuideMarkModel {
  var box: CGRect = .zero
  var done = false
}

@MainActor @Observable
final class GuideCardModel {
  var title = ""
  var note = ""
  var index = 0
  var total = 1
  /// The step's condition holds: ✓.
  var done = false
  /// The step's control can't be found.
  var missing = false
  /// The last step is done: the card says Done (and the guide's closing line).
  var finished = false
  /// The notch on the edge towards the control, and how far along it (`GuideCardPlacement.notch`); nil with nothing
  /// to point at.
  var notch: (edge: GuideCardPlacement.Edge, offset: CGFloat)?
  @ObservationIgnored var next: () -> Void = {}
  @ObservationIgnored var end: () -> Void = {}
}

private struct GuideMarkView: View {
  let model: GuideMarkModel

  var body: some View {
    let colour = Color.dewAgent
    let box = model.box
    ZStack(alignment: .topLeading) {
      let radius = min(8, box.height / 2)
      AgentCornerBrackets(radius: radius)
        .stroke(colour, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(colour.opacity(model.done ? 0.18 : 0.06)))
        .shadow(color: colour.opacity(0.35), radius: 4)
        .frame(width: box.width, height: box.height)
        .position(x: box.midX, y: box.midY)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
  }
}

private struct GuideCardView: View {
  let model: GuideCardModel

  var body: some View {
    let colour = Color.dewAgent
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Circle().fill(colour).frame(width: 7, height: 7)
        Text("Help · \(model.title)").font(.system(size: 11, weight: .semibold)).foregroundStyle(colour).lineLimit(1)
      }
      if model.finished {
        HStack(spacing: 6) {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(colour)
          Text("Done").font(.system(size: 13, weight: .semibold))
        }
        if !model.note.isEmpty { Text(verbatim: model.note).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true) }
      } else {
        Text(verbatim: model.missing ? "Can't find that here. Next goes on without it." : model.note)
          .font(.system(size: 13, weight: .semibold))
          .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 6) {
          if model.done {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(colour)
          }
          Text(model.total > 1 ? "Step \(model.index + 1) of \(model.total)" : "")
            .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
          Spacer(minLength: 8)
          Button(model.index + 1 < model.total ? "Next" : "Done") { model.next() }
            .controlSize(.small)
            .e2eFrame("guide.next")
          Button { model.end() } label: { Text("End") + Text("  esc").foregroundColor(.secondary) }
            .controlSize(.small)
            .e2eFrame("guide.end")
        }
      }
    }
    .padding(12)
    .frame(width: 300, alignment: .leading)
    // The glass laid out with room for the notch: drawn outside its frame, the glass and tint were clipped off it.
    .background(GuideCardGlass(colour: colour, notch: model.notch).padding(-GuideCardShape.depth))
    .padding(GuideCardPanel.inset)
    .e2eFrame("guide.card")
  }
}

/// The card's outline: a rounded rectangle with a notch on the edge towards the control, its tip slightly rounded, one
/// shape so the glass, outline and shadow follow it without a seam (in place of the drawn arrow, 2026-11-17).
struct GuideCardShape: Shape {
  static let depth: CGFloat = 9
  static let halfBase: CGFloat = 10
  var radius: CGFloat = Metrics.tabRowCornerRadius
  var notch: (edge: GuideCardPlacement.Edge, offset: CGFloat)?

  /// `rect` has `depth` of room all round: the card is inside it, the notch in that room.
  func path(in rect: CGRect) -> Path {
    let r = rect.insetBy(dx: Self.depth, dy: Self.depth)
    let body = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: r)
    guard let notch else { return body }
    let (d, w, o) = (Self.depth, Self.halfBase, notch.offset)
    // The base a point inside the edge, so the union has no hairline where they meet.
    let (a, tip, b): (CGPoint, CGPoint, CGPoint)
    switch notch.edge {
    case .top: (a, tip, b) = (CGPoint(x: r.minX + o - w, y: r.minY + 1), CGPoint(x: r.minX + o, y: r.minY - d), CGPoint(x: r.minX + o + w, y: r.minY + 1))
    case .bottom: (a, tip, b) = (CGPoint(x: r.minX + o + w, y: r.maxY - 1), CGPoint(x: r.minX + o, y: r.maxY + d), CGPoint(x: r.minX + o - w, y: r.maxY - 1))
    case .leading: (a, tip, b) = (CGPoint(x: r.minX + 1, y: r.minY + o + w), CGPoint(x: r.minX - d, y: r.minY + o), CGPoint(x: r.minX + 1, y: r.minY + o - w))
    case .trailing: (a, tip, b) = (CGPoint(x: r.maxX - 1, y: r.minY + o - w), CGPoint(x: r.maxX + d, y: r.minY + o), CGPoint(x: r.maxX - 1, y: r.minY + o + w))
    }
    var triangle = Path()
    triangle.move(to: a)
    triangle.addArc(tangent1End: tip, tangent2End: b, radius: 2.5)
    triangle.addLine(to: b)
    triangle.closeSubpath()
    return body.union(triangle)
  }
}

/// `AgentPointGlass` in the card's notched shape: the glass, the window's fill over it, Dew Agent's tint, a hairline in
/// Dew Agent's colour so the notch reads as the card's, and a soft shadow outside the shape only.
private struct GuideCardGlass: View {
  let colour: Color
  let notch: (edge: GuideCardPlacement.Edge, offset: CGFloat)?
  @Environment(Palette.self) private var palette
  @Environment(\.agentPointStill) private var still
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = GuideCardShape(notch: notch)
    let dark = colorScheme == .dark
    ZStack {
      if LiquidGlass.isAvailable && !still {
        shape.fill(Color.clear).liquidGlass(in: shape)
        shape.fill(palette.background.opacity(Palette.glassFillOpacity(dark: dark)))
      } else {
        shape.fill(palette.background)
      }
      shape.fill(colour.opacity(AgentPointGlass.tint))
      shape.stroke(colour.opacity(dark ? 0.5 : 0.35), lineWidth: 0.75)
    }
    .background {
      shape.fill(Color.black.opacity(dark ? 0.45 : 0.14))
        .blur(radius: 3)
        .offset(y: 1.5)
        .maskedOutside(reach: 4) { shape.fill(Color.black) }
        .allowsHitTesting(false)
    }
  }
}
