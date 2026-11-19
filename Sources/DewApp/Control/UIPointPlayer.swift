import AppKit
import DewCore
import SwiftUI

/// What agents point out in Dew's own UI (`dew point --ui`, Dew Agent's `point` with `ui`): the guide player's box on the
/// control, in the agent's colour, with its name and a label or a note on the guide's notched card, and no buttons. It
/// changes nothing and takes no clicks.
///
/// - Up for its time (30 s by default), until the person clicks the control or presses Esc in its window, or the agent
///   points again, clears it, stops or ends its session. One per agent, three in a window (`UIPointBook`).
/// - Drawn only while Dew is in front, and never while the person is answering a question in that window: a page's
///   permission, an agent's, Dew Agent's card, Setup's preview. Held hidden then, back after.
/// - A hidden top bar or sidebar it points into shows while it's up, as for guides.
/// - Followed 6 times a second, 30 while a mouse button is down; nothing runs while none is up.
@MainActor
final class UIPointPlayer {
  static let shared = UIPointPlayer()

  typealias Book = UIPointBook<AgentCallerKey, ObjectIdentifier>

  private(set) var book = Book()
  private struct Look { var agent: String; var colour: Color }
  private var looks: [AgentCallerKey: Look] = [:]
  private final class WeakApp { weak var app: AppState?; init(_ app: AppState) { self.app = app } }
  private var apps: [ObjectIdentifier: WeakApp] = [:]
  /// What each point's card was placed clear of: placed again when that changes.
  private var avoided: [AgentCallerKey: [NSRect]] = [:]
  private struct Drawing { let mark: GuideMarkWindow; let card: UIPointCardPanel; let model: UIPointCardModel }
  private var drawings: [AgentCallerKey: Drawing] = [:]
  /// The hidden chrome each point holds out, kept until it goes (once shown, it no longer reads as hidden).
  private var holds: [AgentCallerKey: (topBar: Bool, sidebar: Bool)] = [:]
  private var timer: Timer?
  private var fast = false
  private var monitors: [Any] = []
  private var activity: [NSObjectProtocol] = []

  /// Where each point's control is on screen now (the E2E tests read it), and the ones held hidden by a question.
  private(set) var shown: [AgentCallerKey: NSRect] = [:]
  private(set) var held: Set<AgentCallerKey> = []
  /// Timer ticks so far (the cost test reads it).
  private(set) var ticks = 0

  func cardFrame(of key: AgentCallerKey) -> NSRect? {
    drawings[key].flatMap { $0.card.isVisible ? $0.card.frame : nil }
  }

  // MARK: Up and down

  /// Puts `key`'s point up in `app`'s window, in place of its last.
  func put(_ key: AgentCallerKey, in app: AppState, anchor: String, text: String?, note: Bool, agent: String, colour: Color,
           life: TimeInterval) -> Book.Put {
    let window = ObjectIdentifier(app)
    let result = book.put(Book.Entry(key: key, window: window, anchor: anchor, text: text, note: note, until: Date().addingTimeInterval(life)))
    guard case .placed = result else { return result }
    apps[window] = WeakApp(app)
    looks[key] = Look(agent: agent, colour: colour)
    holds[key] = nil
    drawings[key]?.model.update(agent: agent, text: text, note: note, colour: colour)
    // VoiceOver hears it: the box isn't read out.
    let name = UIAnchors.name(anchor) ?? anchor
    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                         userInfo: [.announcement: "\(agent) points at \(name)\(text.map { ": \($0)" } ?? "")", .priority: NSAccessibilityPriorityLevel.high.rawValue])
    start()
    tick()
    return result
  }

  /// Takes down what `keys` put up; answers how many.
  @discardableResult
  func clear(_ keys: Set<AgentCallerKey>) -> Int {
    let cleared = book.clear(keys)
    if cleared > 0 { settle() }
    return cleared
  }

  /// Dew Agent's, when the person asks it something else or its chat closes.
  func clearDewAgent() {
    let keys = Set(book.entries.map(\.key).filter(DewCaller.isDewAgent))
    if !keys.isEmpty { clear(keys) }
  }

  /// Whether the person is answering a question in `app`'s window that only they answer: no agent points there then.
  /// The name on `key`'s card, for E2E.
  func agentName(of key: AgentCallerKey) -> String? { looks[key]?.agent }

  static func isAsking(_ app: AppState) -> Bool {
    let personOnly = app.modals.stack.contains { modal in
      if modal.isAgentQuestion || modal.isPermissionPrompt { return true }
      if case .setupPreview = modal { return true }
      return false
    }
    // An agent's question on a page (`dew ask-human`; a notice has nothing to press) and a sheet on the window (a file
    // picker, an alert) are the person's to answer too.
    let pageAsks = AgentPresence.shared.questions.values.contains { !$0.isNotice }
    return personOnly || pageAsks || app.window?.attachedSheet != nil || AgentPresence.shared.dewAgentIsAsking?() == true
  }

  // MARK: Running

  private func start() {
    guard timer == nil else { return }
    schedule(fast: NSEvent.pressedMouseButtons != 0)
    // A click on the control: it's done what it was for. Passed on as it was.
    // Pointer action: none — plumbing: the click goes on to the control
    if let click = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
      self?.clicked(at: event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation)
      return event
    }) { monitors.append(click) }
    // Esc in a point's window takes that window's down, and goes on to whatever else takes it.
    if let esc = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
      if event.keyCode == 53, let window = event.window { self?.escape(in: window) }
      return event
    }) { monitors.append(esc) }
    activity = [NSApplication.didResignActiveNotification, NSApplication.didBecomeActiveNotification].map { name in
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.tick() }
      }
    }
  }

  private func schedule(fast: Bool) {
    timer?.invalidate()
    self.fast = fast
    timer = Timer.scheduledTimer(withTimeInterval: fast ? 1.0 / 30 : 0.15, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
  }

  private func stop() {
    timer?.invalidate()
    timer = nil
    for monitor in monitors { NSEvent.removeMonitor(monitor) }
    monitors = []
    for observer in activity { NotificationCenter.default.removeObserver(observer) }
    activity = []
  }

  private func clicked(at point: NSPoint) {
    let hit = shown.filter { $0.value.insetBy(dx: -GuideMarkWindow.outset, dy: -GuideMarkWindow.outset).contains(point) }.keys
    if !hit.isEmpty { clear(Set(hit)) }
  }

  private func escape(in window: NSWindow) {
    let keys = book.entries.filter { apps[$0.window]?.app?.window === window }.map(\.key)
    if !keys.isEmpty { clear(Set(keys)) }
  }

  /// After points went: their windows hidden, the chrome they held let go, and nothing running once none is up.
  private func settle() {
    for key in drawings.keys where book.entry(of: key) == nil {
      drawings[key]?.mark.orderOut(nil)
      drawings[key]?.card.orderOut(nil)
      drawings[key] = nil
      shown[key] = nil
      avoided[key] = nil
      held.remove(key)
      holds[key] = nil
      looks[key] = nil
    }
    for key in holds.keys where book.entry(of: key) == nil { holds[key] = nil }
    for key in looks.keys where book.entry(of: key) == nil { looks[key] = nil }
    applyHolds()
    if book.entries.isEmpty { stop() }
  }

  /// Each window's top bar and sidebar shown while a point there holds them.
  private func applyHolds() {
    var wanted: [ObjectIdentifier: (topBar: Bool, sidebar: Bool)] = [:]
    for entry in book.entries {
      guard let hold = holds[entry.key] else { continue }
      let was = wanted[entry.window] ?? (false, false)
      wanted[entry.window] = (was.topBar || hold.topBar, was.sidebar || hold.sidebar)
    }
    for (id, weak) in apps {
      guard let app = weak.app else { apps[id] = nil; continue }
      let want = wanted[id] ?? (false, false)
      if app.layout.pointHoldsTopBar != want.topBar { app.layout.pointHoldsTopBar = want.topBar }
      if app.layout.pointHoldsSidebar != want.sidebar { app.layout.pointHoldsSidebar = want.sidebar }
      if wanted[id] == nil, !book.entries.contains(where: { $0.window == id }) { apps[id] = nil }
    }
  }

  private func hide(_ key: AgentCallerKey) {
    drawings[key]?.mark.orderOut(nil)
    drawings[key]?.card.orderOut(nil)
    shown[key] = nil
  }

  private func tick() {
    ticks += 1
    // Gone with their time, or with their window.
    book.expire()
    book.remove { entry in apps[entry.window]?.app.map { $0.isClosed || $0.window == nil } ?? true }
    settle()
    guard !book.entries.isEmpty else { return }
    let held = NSEvent.pressedMouseButtons != 0
    if held != fast { schedule(fast: held) }
    for entry in book.entries {
      guard let app = apps[entry.window]?.app, let window = app.window, NSApp.isActive, window.isVisible, !window.isMiniaturized else {
        hide(entry.key)
        continue
      }
      if Self.isAsking(app) {
        self.held.insert(entry.key)
        hide(entry.key)
        continue
      }
      self.held.remove(entry.key)
      let hidden = DewUIPointer.hiddenChrome(entry.anchor, layout: app.layout)
      if hidden.topBar || hidden.sidebar {
        let was = holds[entry.key] ?? (false, false)
        holds[entry.key] = (was.topBar || hidden.topBar, was.sidebar || hidden.sidebar)
        applyHolds()
      }
      guard let found = DewUIPointer.locate(entry.anchor, main: window) else {
        hide(entry.key)
        continue
      }
      draw(entry, at: found.screen, over: found.window, in: window)
    }
  }

  private func draw(_ entry: Book.Entry, at box: NSRect, over window: NSWindow, in main: NSWindow) {
    let look = looks[entry.key] ?? Look(agent: "An agent", colour: Color(nsColor: UIPointing.colour(nil).color))
    guard let app = apps[entry.window]?.app else { return }
    let drawing: Drawing
    if let existing = drawings[entry.key] {
      drawing = existing
    } else {
      let model = UIPointCardModel()
      model.update(agent: look.agent, text: entry.text, note: entry.note, colour: look.colour)
      drawing = Drawing(mark: GuideMarkWindow(), card: UIPointCardPanel(model: model, palette: app.palette), model: model)
      drawings[entry.key] = drawing
    }
    // Clear of the other points' boxes and cards in that window, a playing guide's box and card, and Lazy Search's
    // panel with its results.
    var avoid = book.entries.filter { $0.window == entry.window && $0.key != entry.key }.flatMap { other -> [NSRect] in
      [shown[other.key], cardFrame(of: other.key)].compactMap { $0 }
    }
    avoid += GuidePlayer.shared.drawn
    if let panel = DewUIPointer.locate("commandBar.panel", main: main)?.screen { avoid.append(panel.insetBy(dx: -8, dy: -8)) }
    let moved = shown[entry.key] != box || !drawing.card.isVisible || avoided[entry.key] != avoid
    shown[entry.key] = box
    avoided[entry.key] = avoid
    DewUIPointer.showMark(drawing.mark, over: window, box: box, done: false, colour: look.colour)
    guard moved else { return }
    let (frame, notch) = DewUIPointer.card(size: drawing.card.fittingSize, near: box, in: main, avoid: avoid)
    if drawing.model.notch?.edge != notch?.edge || drawing.model.notch?.offset != notch?.offset { drawing.model.notch = notch }
    drawing.card.level = NSWindow.Level(rawValue: drawing.mark.level.rawValue + 1)
    if drawing.card.frame != frame { drawing.card.setFrame(frame, display: true) }
    if !drawing.card.isVisible { drawing.card.orderFront(nil) }
  }
}

// MARK: - The card

/// The point's card: the guide card's notched glass, the agent's name and its label or note. It takes no clicks: the
/// person's click goes to what's under it.
final class UIPointCardPanel: NSPanel {
  init(model: UIPointCardModel, palette: Palette) {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    ignoresMouseEvents = true
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    animationBehavior = .none
    collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
    contentView = NSHostingView(rootView: AnyView(UIPointCardView(model: model).environment(palette)))
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  var fittingSize: NSSize { contentView?.fittingSize ?? NSSize(width: 200, height: 40) }
}

@MainActor @Observable
final class UIPointCardModel {
  var agent = ""
  var text: String?
  var note = false
  var colour: Color = Color(nsColor: UIPointing.colour(nil).color)
  var notch: (edge: GuideCardPlacement.Edge, offset: CGFloat)?

  func update(agent: String, text: String?, note: Bool, colour: Color) {
    if self.agent != agent { self.agent = agent }
    if self.text != text { self.text = text }
    if self.note != note { self.note = note }
    if self.colour != colour { self.colour = colour }
  }
}

private struct UIPointCardView: View {
  let model: UIPointCardModel

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Circle().fill(model.colour).frame(width: 7, height: 7)
        // A tag: "Dew Agent · Side page". A note: the name, then the note under it.
        Text(verbatim: model.note || model.text == nil ? model.agent : "\(model.agent) · \(model.text ?? "")")
          .font(.system(size: model.note ? 11 : 12, weight: .semibold))
          .foregroundStyle(model.colour)
          .lineLimit(1)
      }
      if model.note, let text = model.text {
        Text(verbatim: text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.horizontal, model.note ? 12 : 10)
    .padding(.vertical, model.note ? 10 : 6)
    .frame(width: model.note ? 280 : nil, alignment: .leading)
    .fixedSize(horizontal: !model.note, vertical: true)
    .background(GuideCardGlass(colour: model.colour, notch: model.notch).padding(-GuideCardShape.depth))
    .padding(GuideCardPanel.inset)
    .e2eFrame("uiPoint.card")
    .accessibilityHidden(true)
  }
}
