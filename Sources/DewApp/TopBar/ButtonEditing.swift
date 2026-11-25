import AppKit
import DewCore
import SwiftUI

/// "Your buttons", edited in the bars themselves:
/// "Customize Buttons…" (a right-click on either bar, the command bar, Settings › General) turns the top bar, the title
/// bar and the sidebar's row editable. Every button wears a − and can be dragged along its place, into another, or off
/// them (a built-in is hidden, anything else removed); a panel under the top bar holds the hidden built-ins, a space (to drag between two buttons) and
/// a search for any command, to drag in or click in; Done (⏎ / Esc) or Reset to default (Esc never resets). Outside it, a right-click on a button offers Remove Button. While editing, every place
/// keeps the layout it has at rest: the −s and outlines are drawn inside the buttons' own frames, the
/// glyphs a little smaller (`glyphScale`), what folds is in the place's "…", to drag out or remove there, and the ones
/// their rule hides now are listed in the panel (Shown when needed, `WhenNeededButton`). The top
/// bar stays shown, the keyboard leaves the page, and the pages (dimmed) don't take clicks.
///
/// The drag is the window's own (AppKit's mouse events on a surface over each button, not drag and drop): a drop off the
/// bars is always seen, so it removes the button. Where it lands comes from the bars' and buttons' frames, which they register here as laid out.
@MainActor
@Observable
final class ButtonEditing {
  /// The bars are being customized.
  var isEditing = false { didSet { if isEditing != oldValue { editingChanged() } } }
  /// A button being dragged, from a bar (`source`) or from the panel (nil), and where the pointer is (window points,
  /// from the top left).
  var drag: Drag?

  struct Drag: Equatable {
    var item: ButtonLayout.Item
    var source: ButtonLayout.Place?
    var location: CGPoint
    /// From the panel: a chip of Shown when needed (its place is `source`) let go off the bars changes nothing.
    var fromPanel = false
  }


  /// Where a drop lands.
  enum Target: Equatable {
    /// In a bar, before that button (nil: at its end).
    case bar(ButtonLayout.Place, before: ButtonLayout.Item?)
    /// Off the bars: a bar's button is removed (a built-in hidden).
    case remove
    /// Over the panel: a panel button's click (it's added); a bar's button is removed (a built-in hidden).
    case panel
    /// Nowhere (a panel button let go off the bars and the panel).
    case nothing
  }

  // Where the bars, their buttons, the panel and its buttons are: a view in each, registered as its probe
  // (`setBarProbe`), read when needed as the mouse's own points (window content, from the top left). Reported frames
  // can drift from what's drawn in the title bar after a move.
  @ObservationIgnored private var barProbes: [ButtonLayout.Place: WeakView] = [:]
  @ObservationIgnored private var itemProbes: [ButtonLayout.Place: [ButtonLayout.Item: WeakView]] = [:]
  @ObservationIgnored private var panelProbe: WeakView?
  @ObservationIgnored private var panelItemProbes: [ButtonLayout.Item: WeakView] = [:]
  @ObservationIgnored private var keyMonitor: Any?
  @ObservationIgnored private var closeObserver: NSObjectProtocol?
  /// The window's state (`AppState`): its window, its layout, its modals.
  @ObservationIgnored weak var owner: AppState?
  /// The panel's search has the keyboard (its Esc ends customizing; another field's is that field's).
  @ObservationIgnored var searchHasKeyboard = false
  @ObservationIgnored private var mouseMonitor: Any?
  @ObservationIgnored private var panelPress: (item: ButtonLayout.Item, source: ButtonLayout.Place?, start: CGPoint)?
  /// The panel's Shown when needed chips: where each is, and its place.
  @ObservationIgnored private var whenNeededProbes: [ButtonLayout.Item: WeakView] = [:]
  @ObservationIgnored private var whenNeededPlaces: [ButtonLayout.Item: ButtonLayout.Place] = [:]
  /// The panel's Hidden section: a bar's button held over it lights it up (a drop anywhere on the panel hides it).
  @ObservationIgnored private var hiddenSectionProbe: WeakView?

  final class WeakView {
    weak var view: NSView?
    init(_ view: NSView) { self.view = view }
  }

  /// A probe arrived in a window (`present`) or left it; a probe that left only unregisters itself (a new one may already
  /// stand for the same thing).
  private static func update<Key: Hashable>(_ probes: inout [Key: WeakView], _ key: Key, _ view: NSView, present: Bool) {
    if present { probes[key] = WeakView(view) } else if probes[key]?.view === view || probes[key]?.view == nil { probes[key] = nil }
  }

  func setBarProbe(_ view: NSView, present: Bool, for place: ButtonLayout.Place) { Self.update(&barProbes, place, view, present: present) }

  func setItemProbe(_ view: NSView, present: Bool, for item: ButtonLayout.Item, in place: ButtonLayout.Place) {
    Self.update(&itemProbes[place, default: [:]], item, view, present: present)
  }

  func setPanelProbe(_ view: NSView, present: Bool) {
    if present { panelProbe = WeakView(view) } else if panelProbe?.view === view || panelProbe?.view == nil { panelProbe = nil }
  }

  func setPanelItemProbe(_ view: NSView, present: Bool, for item: ButtonLayout.Item) {
    Self.update(&panelItemProbes, item, view, present: present)
  }

  func setWhenNeededProbe(_ view: NSView, present: Bool, for item: ButtonLayout.Item, in place: ButtonLayout.Place) {
    Self.update(&whenNeededProbes, item, view, present: present)
    if present { whenNeededPlaces[item] = place }
  }

  func setHiddenSectionProbe(_ view: NSView, present: Bool) {
    if present { hiddenSectionProbe = WeakView(view) } else if hiddenSectionProbe?.view === view || hiddenSectionProbe?.view == nil { hiddenSectionProbe = nil }
  }

  /// A bar's built-in is being dragged over the panel's Hidden section: let go, it's hidden. Not a command or a space: let
  /// go there, it's removed (only built-ins wait in Hidden), so the section doesn't offer to keep it.
  var isOverHiddenSection: Bool {
    guard let drag, drag.source != nil, !drag.fromPanel, case .builtIn = drag.item, let frame = Self.frame(hiddenSectionProbe) else { return false }
    return frame.insetBy(dx: -4, dy: -4).contains(drag.location)
  }

  /// A probe's frame now, in the window content's points from its top left (the mouse's); nil when it's not on screen.
  private static func frame(_ probe: WeakView?) -> CGRect? {
    guard let view = probe?.view, let content = view.window?.contentView, !view.isHiddenOrHasHiddenAncestor else { return nil }
    let r = view.convert(view.bounds, to: nil)
    guard r.width > 0, r.height > 0 else { return nil }
    return CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
  }

  var barFrames: [ButtonLayout.Place: CGRect] { barProbes.compactMapValues(Self.frame) }
  func itemFrames(_ place: ButtonLayout.Place) -> [ButtonLayout.Item: CGRect] { (itemProbes[place] ?? [:]).compactMapValues(Self.frame) }
  var panelFrame: CGRect? { Self.frame(panelProbe) }
  /// Where the panel's buttons are (the hidden built-ins, the Space, the search's results): a press on one that moves
  /// past 3 pt drags it. Watched from the window's mouse events, as no view over them gets the mouse there (over the
  /// page); the buttons themselves still take their clicks.
  var panelItemFrames: [ButtonLayout.Item: CGRect] { panelItemProbes.compactMapValues(Self.frame) }

  /// Where a button let go at `point` lands: the bar under it (a little beyond its edges too), before the first button
  /// whose middle is past the pointer; else off the bars.
  func target(at point: CGPoint, for drag: Drag) -> Target {
    for place in ButtonLayout.Place.allCases {
      guard let bar = barArea(place), bar.insetBy(dx: -8, dy: -10).contains(point) else { continue }
      let frames = itemFrames(place).filter { $0.key != drag.item }.sorted { $0.value.minX < $1.value.minX }
      return .bar(place, before: frames.first { $0.value.midX > point.x }?.key)
    }
    if let panelFrame, panelFrame.contains(point) { return drag.fromPanel ? (drag.source == nil ? .panel : .nothing) : .remove }
    return drag.fromPanel || drag.source == nil ? .nothing : .remove
  }

  /// A bar and its buttons together (a pill's buttons can run past its own frame).
  private func barArea(_ place: ButtonLayout.Place) -> CGRect? {
    guard let bar = barFrames[place] else { return nil }
    return itemFrames(place).values.reduce(bar) { $0.union($1) }
  }

  /// Where the insertion mark goes for `target`: a thin line before the button it lands before, or after the bar's last.
  func mark(for target: Target) -> CGRect? {
    guard case .bar(let place, let before) = target, let bar = barArea(place) else { return nil }
    let frames = itemFrames(place).filter { $0.key != drag?.item }
    let x = before.flatMap { frames[$0]?.minX } ?? (frames.values.map(\.maxX).max() ?? bar.minX + 4)
    return CGRect(x: x - 1.5, y: bar.minY + 4, width: 3, height: max(12, bar.height - 8))
  }

  /// A bar's dashed outline while customizing: drawn inside the buttons' own frame (an overlay), so the bar keeps its
  /// width and every button its place.
  static var outline: some View {
    RoundedRectangle(cornerRadius: 8, style: .continuous)
      .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
      .foregroundStyle(Color.primary.opacity(0.3))
      .allowsHitTesting(false)
  }

  /// While customizing, a button's glyph is drawn this much smaller, so its − (inside the button's corner) and the glyph
  /// share the button's own width.
  static let glyphScale: CGFloat = 0.86

  // MARK: Dragging

  /// A drag that ends changing nothing: let go over its own "…" list, or its button left the window mid-drag.
  func cancelDrag() { drag = nil }

  func dragChanged(_ item: ButtonLayout.Item, from source: ButtonLayout.Place?, at location: CGPoint, fromPanel: Bool = false) {
    if drag == nil {
      drag = Drag(item: item, source: source, location: location, fromPanel: fromPanel)
    } else {
      drag?.location = location
    }
  }

  func dragEnded(at location: CGPoint, app: AppState) {
    guard var drag else { return }
    drag.location = location
    let target = target(at: location, for: drag)
    self.drag = nil
    // Not in `withAnimation` (nor is any change of the layout here): it first draws what's pending (the drag's last moves,
    // the pointer's hovers), and a view drawn there sometimes never saw the change made inside it (a space dropped into
    // the docked row stayed undrawn, about 1 drop in 5). The bars animate a change of the layout themselves
    // (`.animation(_:value:)` on the layout).
    switch target {
    case .bar(let place, let before):
      // Back and forward dropped from the panel: put back at the title bar's left.
      if case .builtIn(.backForward) = drag.item {
        app.preferences.buttonLayout.restore(.backForward)
      } else if let refusal = app.preferences.buttonLayout.place(drag.item, in: place, before: before, from: drag.source,
                                                                counting: BarButtons.counting(app)) {
        Self.say(refusal, app: app)
      }
    case .remove:
      if let source = drag.source { Self.remove(drag.item, from: source, app: app) }
    case .panel:
      // Let go over the panel: what its click does (a built-in back in its place, a command at the top bar's end).
      switch drag.item {
      case .builtIn(let b): app.preferences.buttonLayout.restore(b)
      case .command(let id): add(id, app: app)
      case .space: addSpace(app: app)
      case .unknown: break
      }
    case .nothing:
      break
    }
  }


  /// Adds a command's button at the end of a bar (the panel's click: the top bar), or says why not.
  func add(_ command: CommandID, to place: ButtonLayout.Place = .topBar, app: AppState) {
    let item = ButtonLayout.Item.command(command)
    guard !app.preferences.buttonLayout.items(place).contains(item) else { return }
    if let refusal = app.preferences.buttonLayout.place(item, in: place, counting: BarButtons.counting(app)) { Self.say(refusal, app: app) }
  }

  /// Removes a button from its place (its −, Remove, dragged off; a built-in is hidden), with a toast ("Hid Side page",
  /// "Removed Rename page") whose Undo (⌘Z too) puts it back where
  /// it was: the − disc covers much of a title-bar button, so a click meant for the button can remove it.
  static func remove(_ item: ButtonLayout.Item, from place: ButtonLayout.Place, app: AppState) {
    let list = app.preferences.buttonLayout.items(place)
    guard let index = list.firstIndex(of: item) else { return }
    let next = list.indices.contains(index + 1) ? list[index + 1] : nil
    app.preferences.buttonLayout.remove(item, from: place)
    guard !app.preferences.buttonLayout.items(place).contains(item) else { return }
    // The panel's search let go of the keyboard: with its typing still undoable, Edit ▸ Undo (⌘Z) would take that back
    // (`EditUndo`) rather than the button just taken away.
    app.buttonEditing.searchLetsGoOfKeyboard()
    let name = BarButtons.title(item, app: app)
    // A built-in goes to the panel's Hidden; a command or a space is gone (the pick of "Hidden").
    let hidden: Bool = { if case .builtIn = item { return true } else { return false } }()
    let title = "\(hidden ? "Hid" : "Removed") \(name)"
    app.effects.registerUndo(title: title, menuName: hidden ? "Hide Button" : "Remove Button", stack: false, undo: { [weak app] in
      guard let app else { return }
      if case .builtIn(.backForward) = item {
        app.preferences.buttonLayout.restore(.backForward)
        return
      }
      // Before the one that followed it, while that's still there; else at the place's end.
      let layout = app.preferences.buttonLayout
      let before = next.flatMap { layout.items(place).contains($0) ? $0 : nil }
      if let refusal = app.preferences.buttonLayout.place(item.isSpace ? .newSpace : item, in: place, before: before,
                                                          counting: BarButtons.counting(app)) {
        Self.say(refusal, app: app)
      }
    }, cleanup: nil)
    app.effects.present(toast: ActionToast(title: title, icon: "minus.circle", showsUndo: true))
  }

  static func say(_ refusal: ButtonLayout.Refusal, app: AppState) {
    switch refusal {
    case .full(let place):
      let limit = place == .sidebar ? "The sidebar takes \(ButtonLayout.maxOwnSidebarButtons) of your own."
        : "Each bar takes \(ButtonLayout.maxOwnButtons) of your own."
      app.toasts.post(Toast(title: "The \(place.title.lowercased()) is full", text: limit, icon: "rectangle.badge.xmark", iconColorRole: .failure))
    case .fixed(.sidebarToggle):
      app.toasts.post(Toast(title: "The sidebar button stays at the left", icon: "sidebar.left", iconColorRole: .failure))
    case .fixed:
      app.toasts.post(Toast(title: "Back and forward stay at the left", icon: "chevron.left", iconColorRole: .failure))
    case .edge:
      sayWhereSpacesGo(app)
    case .already(let place):
      app.toasts.post(Toast(title: "Already in the \(place.title.lowercased())", text: "Drag it from there to move it.",
                            icon: "checkmark.circle", iconColorRole: .failure))
    }
  }

  /// The panel's Space clicked: one in the top bar's last free gap between two buttons, counting from its end (it sets
  /// the last button or buttons apart), or why not.
  func addSpace(app: AppState) {
    let items = app.preferences.buttonLayout.topBar
    for index in items.indices.reversed() where index > 0 && !items[index].isSpace && !items[index - 1].isSpace {
      var layout = app.preferences.buttonLayout
      if layout.place(.newSpace, in: .topBar, before: items[index]) == nil {
        app.preferences.buttonLayout = layout
        return
      }
    }
    Self.sayWhereSpacesGo(app)
  }

  /// A space just after `item` in `place` (VoiceOver's Add a space after), or why not.
  func addSpace(after item: ButtonLayout.Item, in place: ButtonLayout.Place, app: AppState) {
    let items = app.preferences.buttonLayout.items(place)
    guard let index = items.firstIndex(of: item) else { return }
    let next = items.indices.contains(index + 1) ? items[index + 1] : nil
    guard let next else { return Self.sayWhereSpacesGo(app) }
    if let refusal = app.preferences.buttonLayout.place(.newSpace, in: place, before: next) { Self.say(refusal, app: app) }
  }

  static func sayWhereSpacesGo(_ app: AppState) {
    app.toasts.post(Toast(title: "Drag a space between two buttons", icon: "square.dashed", iconColorRole: .failure))
  }

  // MARK: Editing

  /// While customizing, the panel's search gives the keyboard to the window (as when customizing began).
  func searchLetsGoOfKeyboard() {
    if isEditing, searchHasKeyboard { owner?.window?.makeFirstResponder(nil) }
  }

  /// Ends customizing; the page gets the keyboard back (not when the window is closing).
  func done(refocus: Bool = true) {
    let was = isEditing
    // The panel's search would keep the keyboard (its field editor), and the page never takes it from a text view.
    if was, searchHasKeyboard { owner?.window?.makeFirstResponder(nil) }
    withAppAnimation(.fastSnap) {
      drag = nil
      isEditing = false
    }
    if was, refocus { owner?.refocusDisplayedPage() }
  }

  /// While customizing: the top bar stays shown (`LayoutState.customizingButtons`), the keyboard leaves the page (the
  /// window is first responder), Esc and ⏎ end it (Esc never resets), and closing the window ends it.
  private func editingChanged() {
    owner?.layout.customizingButtons = isEditing
    if isEditing {
      // The keyboard leaves the page (and the command bar's field): keys don't reach it while customizing.
      owner?.window?.makeFirstResponder(nil)
      if keyMonitor == nil {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
          self?.handle(event) ?? event
        }
      }
      if mouseMonitor == nil {
        // Pointer action: buttons-customize-drag
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
          self?.watchPanel(event)
          return event
        }
      }
      if closeObserver == nil, let window = owner?.window {
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) {
          [weak self] _ in MainActor.assumeIsolated { self?.done(refocus: false) }
        }
      }
    } else {
      if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
      keyMonitor = nil
      if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
      mouseMonitor = nil
      panelPress = nil
      if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
      closeObserver = nil
    }
  }

  /// A panel button pressed and moved past 3 pt is dragged (`panelItemFrames`); the events go on as they were.
  private func watchPanel(_ event: NSEvent) {
    guard let window = owner?.window, event.window === window, let content = window.contentView else { return }
    let p = CGPoint(x: event.locationInWindow.x, y: content.bounds.height - event.locationInWindow.y)
    switch event.type {
    case .leftMouseDown:
      // A Shown when needed chip moves from its place; the others come in from outside the bars.
      let hidden = whenNeededProbes.compactMapValues(Self.frame).first { $0.value.contains(p) }.map { ($0.key, whenNeededPlaces[$0.key], p) }
      panelPress = hidden ?? panelItemFrames.first { $0.value.contains(p) }.map { ($0.key, nil, p) }
    case .leftMouseDragged:
      guard let press = panelPress else { return }
      if drag == nil, hypot(p.x - press.start.x, p.y - press.start.y) < 3 { return }
      dragChanged(press.item, from: press.source, at: p, fromPanel: true)
    case .leftMouseUp:
      defer { panelPress = nil }
      guard panelPress != nil, drag != nil, let app = owner else { return }
      dragEnded(at: p, app: app)
    default:
      break
    }
  }

  /// Esc and ⏎ in this window only, and not while a modal shows over it (the command bar, Settings…) or a field is
  /// composing (an input method's marked text). ⏎ in the panel's search is the search's: it adds the top result.
  /// Returns the event to pass it on, nil when it ended customizing.
  func handle(_ event: NSEvent) -> NSEvent? {
    guard isEditing, let owner, let window = owner.window, event.window === window else { return event }
    guard owner.modals.current == nil, owner.commandSystem?.env.modals.modal == nil else { return event }
    let field = window.firstResponder as? NSTextView
    if field?.hasMarkedText() == true { return event }
    switch event.keyCode {
    case 53:
      // Another field's Esc is its own (the find bar, a sidebar rename, Dew Agent's field); the panel's search, or none, ends it.
      if field != nil, !searchHasKeyboard { return event }
      done()
      return nil
    case 36, 76:
      if field != nil { return event }
      done()
      return nil
    default:
      return event
    }
  }
}

// MARK: - A bar's button, editable

extension View {
  /// One of the bars' buttons, for "Your buttons": while customizing, its frame registered (where drops land), a − on it,
  /// dragged by itself (the button doesn't run), and VoiceOver's Move left / Move right / Move to / Remove; any time, a
  /// right-click's Remove Button. Not `enabled`: as it is (a copy of a place that isn't the one shown).
  func editableButton(_ item: ButtonLayout.Item, in place: ButtonLayout.Place, app: AppState, id: String, enabled: Bool = true) -> some View {
    modifier(EditableButton(item: item, place: place, app: app, id: id, enabled: enabled))
  }
}

private struct EditableButton: ViewModifier {
  let item: ButtonLayout.Item
  let place: ButtonLayout.Place
  let app: AppState
  /// Its frame's name, for the − (`buttonEditor.remove.<id>`).
  let id: String
  var enabled = true

  private var editing: ButtonEditing { app.buttonEditing }

  @ViewBuilder
  func body(content: Content) -> some View {
    if enabled { editable(content) } else { content }
  }

  private func editable(_ content: Content) -> some View {
    let isEditing = editing.isEditing
    let dragged = editing.drag?.item == item && editing.drag?.source == place
    return content
      // A little smaller while customizing, in its own place: the − and the glyph share the button's width.
      .scaleEffect(isEditing && !item.isSpace ? ButtonEditing.glyphScale : 1)
      .allowsHitTesting(!isEditing)
      // The drag, while customizing only: AppKit's, as the top bar is the window's drag area (a SwiftUI gesture there
      // moved the window).
      .overlay {
        if isEditing {
          ButtonDragSurface(onDrag: { editing.dragChanged(item, from: place, at: $0) },
                            onEnd: { editing.dragEnded(at: $0, app: app) },
                            onCancel: { editing.cancelDrag() })
        }
      }
      // The −: inside the button's own top-left corner, over its glyph's corner as Launchpad's and macOS's toolbar
      // customizing have it (never past the button: no room is added, so nothing moves while customizing), on a small
      // disc so it reads at 1×.
      .overlay(alignment: .topLeading) {
        if isEditing {
          Button { remove() } label: { RemoveBadge() }
          .buttonStyle(.plain)
          // Clear of the place's outline, which runs along the first button's edge and the buttons' tops.
          .offset(x: 1, y: 1)
          .accessibilityLabel("Remove")
          .accessibilityIdentifier("buttonEditor.remove.\(id)")
          .e2eFrame("buttonEditor.remove.\(id)")
          .transition(.scale.combined(with: .opacity))
        }
      }
      .opacity(dragged ? 0.3 : 1)
      // Where it is, for drops: only while customizing.
      .background {
        if isEditing { ButtonEditingProbe { editing.setItemProbe($0, present: $1, for: item, in: place) } }
      }
      // Pointer action: button-right-click
      .contextMenu {
        Button(item.isSpace ? "Remove Space" : "Remove Button") { remove() }
        Divider()
        Button("Customize Buttons…") { app.customizeButtons() }
      }
      .accessibilityActions {
        if isEditing {
          Button("Move left") { _ = app.preferences.buttonLayout.step(item, in: place, by: -1) }
          Button("Move right") { _ = app.preferences.buttonLayout.step(item, in: place, by: 1) }
          // A space goes between two buttons: moved by dragging, or along its place.
          if item != .builtIn(.backForward), !item.isSpace {
            ForEach(ButtonLayout.Place.allCases.filter { $0 != place }, id: \.self) { other in
              Button("Move to the \(other.title.lowercased())") { move(to: other) }
            }
          }
          if !item.isSpace {
            Button("Add a space after") { editing.addSpace(after: item, in: place, app: app) }
          }
          Button("Remove") { remove() }
        }
      }
  }

  private func remove() { ButtonEditing.remove(item, from: place, app: app) }

  /// To another place's end, without dragging (VoiceOver).
  private func move(to other: ButtonLayout.Place) {
    if let refusal = app.preferences.buttonLayout.place(item, in: other, from: place, counting: BarButtons.counting(app)) {
      ButtonEditing.say(refusal, app: app)
    }
  }
}

/// A space between two buttons ("Your buttons"): a gap about a button wide (the buttons' glyphs sit centred in theirs,
/// so the gap reads as one more button's); while customizing, a dashed slot, dragged and removed like a button.
struct ButtonSpaceSlot: View {
  @Environment(AppState.self) private var app
  let width: CGFloat
  var height: CGFloat = Metrics.topBarButtonHeight

  /// In the top bar and the sidebar's row (35 pt buttons, none apart), and in the title pill (24 pt ones).
  static let barWidth: CGFloat = 24
  static let pillWidth: CGFloat = 16

  var body: some View {
    let editing = app.buttonEditing.isEditing
    ZStack {
      if editing {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
          .foregroundStyle(Color.primary.opacity(0.35))
          .padding(.vertical, 4)
      }
    }
    .frame(width: width, height: height)
    .contentShape(Rectangle())
    .accessibilityElement()
    .accessibilityLabel("Space")
    .accessibilityHidden(!editing)
  }
}

/// Over a bar's button while customizing (and only then): it takes the mouse (the button underneath doesn't run), and a
/// drag past 3 pt moves the button. It never moves the window (the top bar is the window's drag area elsewhere). Points
/// go out as SwiftUI's `.global` ones: from the window content's top left. Its top-left corner stays the − badge's.
private struct ButtonDragSurface: NSViewRepresentable {
  let onDrag: @MainActor (CGPoint) -> Void
  let onEnd: @MainActor (CGPoint) -> Void
  /// Its button left the bar mid-drag (a sync folded or took it away): its mouse-up won't come.
  let onCancel: @MainActor () -> Void

  func makeNSView(context: Context) -> SurfaceView { SurfaceView() }

  func updateNSView(_ view: SurfaceView, context: Context) {
    view.onDrag = onDrag
    view.onEnd = onEnd
    view.onCancel = onCancel
  }

  final class SurfaceView: NSView {
    var onDrag: (@MainActor (CGPoint) -> Void)?
    var onEnd: (@MainActor (CGPoint) -> Void)?
    var onCancel: (@MainActor () -> Void)?
    private var start: NSPoint?
    private var dragging = false

    override var mouseDownCanMoveWindow: Bool { false }
    override var isFlipped: Bool { true }

    /// Out of its window mid-drag, the mouse-up goes nowhere: the drag ends here, changing nothing.
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window == nil, dragging else { return }
      start = nil
      dragging = false
      onCancel?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let local = convert(point, from: superview)
      guard bounds.contains(local) else { return nil }
      // The − badge's disc (13 pt, centred at 8, 8: its 14 pt frame at 1, 1) clicks as the −, not a drag; a narrow button's
      // or a space's middle still drags.
      if hypot(local.x - 8, local.y - 8) < 6.5 { return nil }
      return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Pointer action: buttons-customize-drag
    override func mouseDown(with event: NSEvent) {
      start = event.locationInWindow
      dragging = false
    }

    // Pointer action: buttons-customize-drag
    override func mouseDragged(with event: NSEvent) {
      guard let start else { return }
      let p = event.locationInWindow
      if !dragging, hypot(p.x - start.x, p.y - start.y) < 3 { return }
      dragging = true
      onDrag?(global(p))
    }

    // Pointer action: buttons-customize-drag
    override func mouseUp(with event: NSEvent) {
      defer { start = nil; dragging = false }
      guard dragging else { return }
      onEnd?(global(event.locationInWindow))
    }

    /// Window points (bottom left) as the content's, from its top left.
    private func global(_ p: NSPoint) -> CGPoint {
      CGPoint(x: p.x, y: (window?.contentView?.bounds.height ?? 0) - p.y)
    }
  }
}

/// Where a bar, a button, the panel or a panel button is (`ButtonEditing`): a view of AppKit's that says when it arrives in
/// a window and leaves it, so its frame can be read as the mouse's points. It takes no clicks.
struct ButtonEditingProbe: NSViewRepresentable {
  let onMove: @MainActor (NSView, Bool) -> Void

  func makeNSView(context: Context) -> ProbeView { ProbeView() }

  func updateNSView(_ view: ProbeView, context: Context) {
    view.onMove = onMove
    if view.window != nil { onMove(view, true) }
  }

  final class ProbeView: NSView {
    var onMove: (@MainActor (NSView, Bool) -> Void)?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      onMove?(self, window != nil)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
}

/// The −: a minus on a small disc of the window's background, with a hairline shadow.
private struct RemoveBadge: View {
  var body: some View {
    ZStack {
      Circle().fill(Color(nsColor: .windowBackgroundColor)).frame(width: 13, height: 13)
        .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
      Image(systemName: "minus.circle.fill")
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color.secondary)
    }
    .frame(width: 14, height: 14)
    .contentShape(Circle())
  }
}

// MARK: - While dragging, and the pages' shield

/// Over the whole window while a button is dragged: the button under the pointer, and the accent's line where it would
/// land. While customizing, the pages under it don't take clicks (`ButtonEditingShield`).
struct ButtonDragPreview: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let editing = app.buttonEditing
    ZStack(alignment: .topLeading) {
      if let drag = editing.drag {
        if let mark = editing.mark(for: editing.target(at: drag.location, for: drag)) {
          Capsule().fill(palette.accent)
            .frame(width: mark.width, height: mark.height)
            .position(x: mark.midX, y: mark.midY)
        }
        let info = ButtonOverflowList.describe(drag.item, env: app.commandSystem?.env, library: app.library)
        IconGlyph(icon: info.icon, font: .system(size: Metrics.topBarSymbolSize), size: info.icon.isIconLike ? nil : 16, imageCornerRadius: 3)
          .frame(width: 30, height: 30)
          .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
          .position(drag.location)
          .e2eFrame("buttonEditor.dragging")
      }
    }
    .allowsHitTesting(false)
  }
}

/// While customizing, over a page: dimmed a little (it's a mode), and it doesn't take clicks.
struct ButtonEditingShield: View {
  var body: some View {
    Color.black.opacity(0.12).contentShape(Rectangle()).accessibilityHidden(true)
  }
}

// MARK: - The panel under the top bar

/// "Customize Buttons…"'s panel: what to drag in (Shown when needed, Hidden, a search for any command and the command bar's
/// own list and filter), Reset to default and Done.
struct ButtonEditorPanel: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var search = ""
  @FocusState private var searchFocused: Bool

  static let width: CGFloat = 580
  /// As wide as the window lets it be, up to `width` (`RootView`).
  var width: CGFloat = Self.width

  var body: some View {
    let theme = CommandTheme(palette)
    let layout = app.preferences.buttonLayout
    // Hanging from the top bar: square at the top, rounded below, in Dew's card look.
    let shape = UnevenRoundedRectangle(bottomLeadingRadius: 14, bottomTrailingRadius: 14, style: .continuous)
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        Text("Drag buttons into the bars and the sidebar, along them, or off them.")
          .font(.system(size: 13, weight: .medium))
        Spacer(minLength: 8)
        Button("Reset to default") { app.preferences.buttonLayout = .standard }
          .buttonStyle(ActionButtonStyle(.secondaryAction))
          .disabled(layout.isStandard)
          .accessibilityIdentifier("buttonEditor.reset")
          .e2eFrame("buttonEditor.reset")
        Button("Done") { app.buttonEditing.done() }
          .buttonStyle(ActionButtonStyle(.mainAction))
          .accessibilityIdentifier("buttonEditor.done")
          .e2eFrame("buttonEditor.done")
      }
      let whenNeeded = WhenNeededButton.all(app)
      if !whenNeeded.isEmpty {
        // In their places, but their rule hides them now: listed here rather than shown in the bars, so customizing
        // never moves or folds what's there.
        VStack(alignment: .leading, spacing: 6) {
          Text("Shown when needed").font(.system(size: 11)).foregroundStyle(.secondary)
          LazyVGrid(columns: Self.cardColumns, alignment: .leading, spacing: 8) {
            ForEach(whenNeeded) { WhenNeededChip(button: $0) }
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Shown when needed")
      }
      HiddenSection(hidden: layout.hiddenBuiltIns)
      VStack(alignment: .leading, spacing: 4) {
        let results = commands
        // ⏎ adds the top result to the top bar (Done and Esc end customizing).
        HStack(spacing: 8) {
          TextField("Add a command", text: $search)
            .textFieldStyle(.roundedBorder)
            .focused($searchFocused)
            .onChange(of: searchFocused) { _, focused in app.buttonEditing.searchHasKeyboard = focused }
            // Only for something typed: with nothing typed the list is suggestions, not a match.
            .onSubmit {
              if !search.trimmingCharacters(in: .whitespaces).isEmpty, let first = results.first { app.buttonEditing.add(first.commandID, app: app) }
            }
            .accessibilityIdentifier("buttonEditor.search")
            .e2eFrame("buttonEditor.search")
          // As many as wanted, between two buttons: dragged in, or a click puts one in the top bar's last free gap. Beside
          // the search, the other thing to add (the review: not in a row with what's hidden).
          SpaceChip { app.buttonEditing.addSpace(app: app) }
        }
        if !results.isEmpty {
          ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(results) { option in
                PanelRow(option: option, placed: ButtonLayout.Place.allCases.contains { layout.items($0).contains(.command(option.commandID)) })
              }
            }
          }
          .frame(height: min(CGFloat(results.count), 5) * PanelRow.height)
        }
      }
    }
    .padding(14)
    .frame(width: width)
    .background(theme.background, in: shape)
    .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5) }
    .shadow(color: .black.opacity(0.16), radius: 12, y: 6)
    .background(ButtonEditingProbe { app.buttonEditing.setPanelProbe($0, present: $1) })
    .onDisappear { app.buttonEditing.searchHasKeyboard = false }
    .accessibilityIdentifier("buttonEditor.panel")
    .e2eFrame("buttonEditor.panel")
  }

  /// Shown when needed's and Hidden's cards, two to a row in a wide panel.
  static let cardColumns = [GridItem(.adaptive(minimum: 250), spacing: 8, alignment: .leading)]

  /// A few of Dew's commands that make good buttons, offered with the person's own while nothing is typed.
  static let suggested: [CommandID] = [.newPage, .findText, .duplicateMainPage, .newFolder]

  /// A built-in's own command (Lazy Search, copy link, the side page…): its button is the built-in, not offered again as
  /// a command.
  static let builtInCommands = Set(ButtonLayout.BuiltIn.allCases.map(\.command))

  /// The command bar's rows (how-tos aside), filtered as the command bar filters them. With nothing typed: the person's
  /// own commands (`CommandEnvironment.userCommands`) and a few of Dew's (`suggested`), those not on a bar yet, so the
  /// field never opens on nothing.
  private var commands: [PanelCommand] {
    guard let env = app.commandSystem?.env else { return [] }
    if search.trimmingCharacters(in: .whitespaces).isEmpty {
      let layout = app.preferences.buttonLayout
      let placed = Set(ButtonLayout.Place.allCases.flatMap { layout.items($0) })
      let ids = env.userCommands().map(\.id) + Self.suggested
      return ids.filter { !placed.contains(.command($0)) && !Self.builtInCommands.contains($0) }.compactMap { id in
        guard let row = env.row(id), !row.disabled || UserCommands.tweakID(of: id) != nil else { return nil }
        return PanelCommand(commandID: id, title: row.title, icon: BarButtons.icon(id, row: row), shortcut: env.rowShortcutStrings(id, row: row))
      }
    }
    let rows = env.paletteCommands().filter { !$0.id.rawValue.hasPrefix("doc.") && $0.id != .editButtons && !Self.builtInCommands.contains($0.id) }
    var byOption: [UUID: PaletteCommand] = [:]
    let options = rows.map { command in
      let option = ModalOption(title: command.row.title, subtitle: command.row.subtitle, icon: command.row.icon,
                               shortcutLabels: command.shortcutStrings.isEmpty ? nil : command.shortcutStrings) {}
      byOption[option.id] = command
      return option
    }
    let matched = ModalSearchList<EmptyView>.filter(options, text: search, override: nil)
    return matched.prefix(30).compactMap { option in
      guard let command = byOption[option.id] else { return nil }
      return PanelCommand(commandID: command.id, title: command.row.title, icon: BarButtons.icon(command.id, row: command.row), shortcut: command.shortcutStrings)
    }
  }
}

struct PanelCommand: Identifiable {
  var commandID: CommandID
  var title: String
  var icon: IconSpec
  var shortcut: [String]
  var id: String { commandID.rawValue }
}

/// A search result: drag it into a bar, or click to add it at the top bar's end.
private struct PanelRow: View {
  @Environment(AppState.self) private var app
  let option: PanelCommand
  /// On a bar already (one button per command).
  let placed: Bool
  @State private var hovering = false

  static let height: CGFloat = 30

  var body: some View {
    let item = ButtonLayout.Item.command(option.commandID)
    // A drag let go over the panel counts as this click (`ButtonEditing.dragEnded`); adding twice is adding once.
    Button { app.buttonEditing.add(option.commandID, app: app) } label: {
      HStack(spacing: 8) {
        CommandRowIcon(icon: option.icon, color: .primary.opacity(0.8))
        Text(option.title).lineLimit(1)
        Spacer(minLength: 8)
        if !option.shortcut.isEmpty { KeycapRow(tokens: option.shortcut, size: 18) }
        Image(systemName: placed ? "checkmark" : "plus").foregroundStyle(.secondary)
      }
      .padding(.horizontal, 8)
      .frame(height: Self.height)
      .contentShape(Rectangle())
      .background(Color.primary.opacity(hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .buttonStyle(.plain)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    // Dragged into a bar: the window's mouse watch (`ButtonEditing.panelItemFrames`).
    .background(ButtonEditingProbe { app.buttonEditing.setPanelItemProbe($0, present: $1, for: item) })
    // Pointer action: button-right-click
    .contextMenu {
      Button("Add to the Top Bar") { app.buttonEditing.add(option.commandID, to: .topBar, app: app) }
      Button("Add to the Title Bar") { app.buttonEditing.add(option.commandID, to: .titleBar, app: app) }
      Button("Add to the Sidebar") { app.buttonEditing.add(option.commandID, to: .sidebar, app: app) }
    }
    .accessibilityLabel(option.title)
    .accessibilityAction(named: "Add to the title bar") { app.buttonEditing.add(option.commandID, to: .titleBar, app: app) }
    .accessibilityAction(named: "Add to the sidebar") { app.buttonEditing.add(option.commandID, to: .sidebar, app: app) }
    .accessibilityIdentifier("buttonEditor.result.\(option.commandID.rawValue)")
    .e2eFrame("buttonEditor.result.\(option.commandID.rawValue)")
  }
}

/// The panel's Space: drag it between two buttons, or click to put one in the top bar's last free gap.
private struct SpaceChip: View {
  @Environment(AppState.self) private var app
  let click: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: click) {
      HStack(spacing: 5) {
        Image(systemName: "square.dashed").font(.system(size: 12))
        Text("Space").font(.system(size: 12))
      }
      .foregroundStyle(.primary.opacity(0.8))
      .padding(.horizontal, 9)
      .frame(height: 22)
      .background(Color.primary.opacity(hovering ? 0.09 : 0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .fixedSize()
    .background(ButtonEditingProbe { app.buttonEditing.setPanelItemProbe($0, present: $1, for: .newSpace) })
    .dewToolTip("Drag between two buttons to group them")
    .accessibilityLabel("Add a space")
    .accessibilityIdentifier("buttonEditor.space")
    .e2eFrame("buttonEditor.space")
  }
}

// MARK: - Hidden

/// The built-ins taken out of every place, as Shown when needed's cards: each one dragged into a bar or the row shows it
/// there, a click puts it back where it was by default. With none, it says what it's for. A bar's button let go over it
/// is hidden (any drop on the panel is: `ButtonEditing.target`); it lights up while a built-in is held over it (a command
/// or a space let go there is removed, not kept here, so it doesn't light for those).
private struct HiddenSection: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  let hidden: [ButtonLayout.BuiltIn]

  var body: some View {
    let over = app.buttonEditing.isOverHiddenSection
    VStack(alignment: .leading, spacing: 6) {
      Text("Hidden").font(.system(size: 11)).foregroundStyle(.secondary)
      if hidden.isEmpty {
        Text("Drag a button here to hide it")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity)
          .frame(height: 44)
          .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .strokeBorder(over ? palette.accent : Color.primary.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
          }
          .accessibilityIdentifier("buttonEditor.hidden.empty")
          .e2eFrame("buttonEditor.hidden.empty")
      } else {
        LazyVGrid(columns: ButtonEditorPanel.cardColumns, alignment: .leading, spacing: 8) {
          ForEach(hidden, id: \.self) { HiddenCard(builtIn: $0) }
        }
        .padding(over ? 3 : 0)
        .background {
          if over { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.accent, lineWidth: 1) }
        }
      }
    }
    .background(ButtonEditingProbe { app.buttonEditing.setHiddenSectionProbe($0, present: $1) })
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Hidden")
    .accessibilityIdentifier("buttonEditor.hidden")
    .e2eFrame("buttonEditor.hidden")
  }
}

/// A hidden built-in, as a Shown when needed card: drag it into a bar or the row, or click to put it back in its default
/// place. VoiceOver: Put back, or Add to each place.
private struct HiddenCard: View {
  @Environment(AppState.self) private var app
  let builtIn: ButtonLayout.BuiltIn
  @State private var hovering = false

  var body: some View {
    let item = ButtonLayout.Item.builtIn(builtIn)
    let dragged = app.buttonEditing.drag?.item == item && app.buttonEditing.drag?.source == nil
    Button { app.preferences.buttonLayout.restore(builtIn) } label: {
      HStack(alignment: .top, spacing: 8) {
        CommandRowIcon(icon: builtIn.icon, color: .primary.opacity(0.8))
        VStack(alignment: .leading, spacing: 1) {
          Text(builtIn.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
          Text("Drag into a bar to show it").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.primary.opacity(hovering ? 0.08 : 0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .opacity(dragged ? 0.3 : 1)
    // Dragged into a bar: the window's mouse watch (`ButtonEditing.panelItemFrames`).
    .background(ButtonEditingProbe { app.buttonEditing.setPanelItemProbe($0, present: $1, for: item) })
    .dewToolTip("Click to put it back where it goes by default")
    .accessibilityLabel("Put back \(builtIn.title)")
    .accessibilityActions {
      // Back and forward only ever goes back to the title bar's start (it can't be placed elsewhere): Put back alone.
      if builtIn.movable {
        ForEach(ButtonLayout.Place.allCases, id: \.self) { place in
          Button("Add to the \(place.title.lowercased())") { add(to: place) }
        }
      }
    }
    .accessibilityIdentifier("buttonEditor.hidden.\(builtIn.rawValue)")
    .e2eFrame("buttonEditor.hidden.\(builtIn.rawValue)")
  }

  private func add(to place: ButtonLayout.Place) {
    if let refusal = app.preferences.buttonLayout.place(.builtIn(builtIn), in: place, from: nil, counting: BarButtons.counting(app)) {
      ButtonEditing.say(refusal, app: app)
    }
  }
}

// MARK: - Shown when needed

/// A button in its place that its rule hides now (`BarButtons.applies`, the title bar's reload and back / forward, one of
/// the person's own commands that can't run here): while customizing the bars show what they show at rest, and the panel
/// lists these with when they show and where they are.
struct WhenNeededButton: Identifiable, Hashable {
  let item: ButtonLayout.Item
  let place: ButtonLayout.Place
  /// When it shows ("while there are downloads").
  let note: String
  /// Where it is ("In the top bar, after Ask Dew").
  let position: String
  var id: String { "\(place.rawValue).\(item.token)" }

  /// This window's, in the places' order and each place's.
  @MainActor static func all(_ app: AppState) -> [WhenNeededButton] {
    let layout = app.preferences.buttonLayout
    let env = app.commandSystem?.env
    var out: [WhenNeededButton] = []
    for place in ButtonLayout.Place.allCases {
      for item in layout.items(place) {
        guard let note = note(item, in: place, app: app) else { continue }
        out.append(WhenNeededButton(item: item, place: place, note: note,
                                position: position(of: item, in: layout.items(place), place: place, env: env, library: app.library)))
      }
    }
    return out
  }

  /// Why `item` doesn't show in `place` now, or nil when it does (or never does: a space, a newer build's token).
  @MainActor private static func note(_ item: ButtonLayout.Item, in place: ButtonLayout.Place, app: AppState) -> String? {
    switch item {
    case .space, .unknown:
      return nil
    case .command(let id):
      guard !BarButtons.runs(id, app: app) else { return nil }
      return UserCommands.whyHidden(id, in: app.library, workspaceID: app.currentWorkspace?.id,
                                    askDewOn: app.backend?.ai.isOn(.chat) != false) ?? "when it can run here"
    case .builtIn(let b):
      switch (b, place) {
      case (.reload, .titleBar):
        return "while the pointer is on the title bar"
      case (.backForward, _):
        guard let tab = app.mainPaneTab else { return nil }
        return app.runtime.canGoBack(tab) || tab.liveState.canGoForward ? nil : "once the page has history"
      default:
        guard !BarButtons.applies(b, app: app) else { return nil }
        switch b {
        case .downloads: return "while there are downloads"
        case .dewAgent: return "while Ask Dew is on"
        // The other built-ins always apply.
        default: return nil
        }
      }
    }
  }

  @MainActor private static func position(of item: ButtonLayout.Item, in list: [ButtonLayout.Item], place: ButtonLayout.Place,
                                          env: CommandEnvironment?, library: BrowserLibrary?) -> String {
    let name = place == .sidebar ? "the sidebar's row" : "the \(place.title.lowercased())"
    guard let index = list.firstIndex(of: item),
          let previous = list[..<index].last(where: { item in
            if case .unknown = item { return false }
            return !item.isSpace
          }) else { return "At the start of \(name)" }
    let after = previous == .builtIn(.sidebarToggle) ? "the sidebar button" : ButtonOverflowList.describe(previous, env: env, library: library).title
    return "In \(name), after \(after)"
  }
}

/// A Shown when needed chip: its glyph, name, when it shows and where it is, with a − (removed, with Undo). Dragged
/// into a bar or the row, it moves there (the window's mouse watch, `ButtonEditing.watchPanel`); let go elsewhere,
/// nothing changes. VoiceOver: Move to the other places, and Remove.
private struct WhenNeededChip: View {
  @Environment(AppState.self) private var app
  let button: WhenNeededButton

  var body: some View {
    let info = ButtonOverflowList.describe(button.item, env: app.commandSystem?.env, library: app.library)
    let dragged = app.buttonEditing.drag?.item == button.item && app.buttonEditing.drag?.fromPanel == true
    HStack(alignment: .top, spacing: 8) {
      CommandRowIcon(icon: info.icon, color: .primary.opacity(0.8))
      VStack(alignment: .leading, spacing: 1) {
        Text(info.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
        Text(button.note.prefix(1).uppercased() + button.note.dropFirst()).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
        Text(button.position).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
      }
      Spacer(minLength: 0)
    }
    .padding(.leading, 10)
    .padding(.trailing, 8)
    .padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .contentShape(Rectangle())
    .opacity(dragged ? 0.3 : 1)
    .overlay(alignment: .topLeading) {
      Button { remove() } label: { RemoveBadge() }
        .buttonStyle(.plain)
        .offset(x: -4, y: -4)
        .accessibilityLabel("Remove \(info.title)")
        .accessibilityIdentifier("buttonEditor.whenNeeded.remove.\(button.item.token)")
        .e2eFrame("buttonEditor.whenNeeded.remove.\(button.item.token)")
    }
    .background(ButtonEditingProbe { app.buttonEditing.setWhenNeededProbe($0, present: $1, for: button.item, in: button.place) })
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(info.title), shown \(button.note). \(button.position)")
    .accessibilityActions {
      if button.item != .builtIn(.backForward) {
        ForEach(ButtonLayout.Place.allCases.filter { $0 != button.place }, id: \.self) { other in
          Button("Move to the \(other.title.lowercased())") { move(to: other) }
        }
      }
      Button("Remove") { remove() }
    }
    .accessibilityIdentifier("buttonEditor.whenNeeded.\(button.item.token)")
    .e2eFrame("buttonEditor.whenNeeded.\(button.item.token)")
    .dewToolTip("\(info.title) shows \(button.note). \(button.position).")
  }

  private func remove() { ButtonEditing.remove(button.item, from: button.place, app: app) }

  private func move(to other: ButtonLayout.Place) {
    if let refusal = app.preferences.buttonLayout.place(button.item, in: other, from: button.place, counting: BarButtons.counting(app)) {
      ButtonEditing.say(refusal, app: app)
    }
  }
}
