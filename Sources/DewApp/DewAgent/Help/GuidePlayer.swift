import AppKit
import DewCore
import SwiftUI

/// Plays a Help guide (`Guide`): for each step, a box on the
/// control it names (in `dew point`'s style, in Dew Agent's colour) with an arrow from a card that says what to do, and Dew
/// moves on by itself once the step's condition holds. Only Dew Agent starts one (its Show me).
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
  var isPlaying: Bool { guide != nil }
  /// The last card says Done.
  var isFinishing: Bool { isPlaying && card.finished }
  /// What the card says now (read by the E2E tests).
  var cardNote: String { card.note }
  /// The step is being passed because it was already so ("This page is already locked"): if that stops being so before
  /// it moves on (a click on the lock unlocked the page), the step is back on.
  private var passingAsAlready = false

  /// The person's keys for a command, as notes show them ("⌥⌘S"); nil when it has none.
  static func keys(_ id: CommandID, env: CommandEnvironment?) -> String? { env?.shortcuts.glyphs(for: id) }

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
    card.note = Guide.note(step.note) { Self.keys(CommandID($0), env: env) }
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
      if let already = step.already { card.note = Guide.note(already) { Self.keys(CommandID($0), env: env) } }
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
    card.note = guide.done ?? ""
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
      card.note = Guide.note(step.note) { Self.keys(CommandID($0), env: env) }
      start = state()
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
      card.missing = false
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
      card.missing = Date().timeIntervalSince(missingSince ?? Date()) > 1.2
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
    let cardRect = cardPanel?.isVisible == true ? cardPanel?.frame : nil
    mark.show(box: box, card: cardRect, done: card.done)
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
    if let target { avoid.append(target.insetBy(dx: -10, dy: -10)) }
    // Lazy Search's panel, its field and the results under it, as tall as they are now.
    if let panel = locate("commandBar.panel")?.screen { avoid.append(panel.insetBy(dx: -8, dy: -8)) }
    let frame = GuideCardPlacement.place(size: size, near: target, in: window.frame, screen: bounds, avoid: avoid)
    panel.level = NSWindow.Level(rawValue: (markWindow?.level.rawValue ?? NSWindow.Level.normal.rawValue + 1) + 1)
    if panel.frame != frame { panel.setFrame(frame, display: true) }
    if !panel.isVisible { panel.orderFront(nil) }
  }
}

// MARK: - Windows

/// The box and arrow: a see-through window over the window the control is in, clicks going through.
final class GuideMarkWindow: NSPanel {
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

  /// `box` and `card` in screen coordinates.
  func show(box: NSRect, card: NSRect?, done: Bool) {
    func local(_ r: NSRect) -> CGRect {
      CGRect(x: r.minX - frame.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height)
    }
    let newBox = local(box.insetBy(dx: -4, dy: -4))
    let newCard = card.map(local)
    if model.box != newBox { model.box = newBox }
    if model.card != newCard { model.card = newCard }
    if model.done != done { model.done = done }
  }
}

/// The card: a panel that never becomes key (typing stays in Lazy Search or the page), its buttons clickable at once.
final class GuideCardPanel: NSPanel {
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
  var card: CGRect?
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
      if let card = model.card, !card.intersects(box) {
        GuideArrow(from: card, to: box)
          .stroke(colour, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
          .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
  }
}

/// A soft curve from the card's nearest edge to the box's, with an open head on the box.
private struct GuideArrow: Shape {
  let from: CGRect
  let to: CGRect

  func path(in rect: CGRect) -> Path {
    let start = CGPoint(x: min(max(to.midX, from.minX + 12), from.maxX - 12),
                        y: to.midY < from.minY ? from.minY : (to.midY > from.maxY ? from.maxY : from.midY))
    let end = CGPoint(x: min(max(start.x, to.minX + 6), to.maxX - 6), y: start.y < to.minY ? to.minY - 3 : to.maxY + 3)
    var path = Path()
    path.move(to: start)
    let control = CGPoint(x: (start.x + end.x) / 2 + (end.y - start.y) * 0.25, y: (start.y + end.y) / 2)
    path.addQuadCurve(to: end, control: control)
    // The head, along the curve's last direction.
    let angle = atan2(end.y - control.y, end.x - control.x)
    for side in [-1.0, 1.0] {
      let a = angle + .pi - side * 0.45
      path.move(to: end)
      path.addLine(to: CGPoint(x: end.x + cos(a) * 10, y: end.y + sin(a) * 10))
    }
    return path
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
    .background(AgentPointGlass(colour: colour))
    .padding(6)
    .e2eFrame("guide.card")
  }
}
