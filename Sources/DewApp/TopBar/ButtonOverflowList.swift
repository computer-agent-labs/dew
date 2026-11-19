import DewCore
import SwiftUI

/// The "…" of a place whose buttons don't all fit (`ButtonFit`): the folded buttons one per row, each its icon, name
/// and shortcut, dimmed while its command can't run; a click runs it and closes the list. "Edit buttons…" at the
/// bottom. A popover, not a menu: a native menu takes the keyboard from the app in front even while Dew is behind it.
/// On the window's own surface, in its light or dark (`inWindowAppearance`).
/// While customizing (a place folds there as at rest), its rows are that place's buttons to edit: each wears a −, drags
/// out into a bar (or off them, removed; let go over the list, nothing changes), and offers VoiceOver's Move to and
/// Remove; a click runs nothing.
struct ButtonOverflowList: View {
  let app: AppState
  let items: [ButtonLayout.Item]
  /// The place whose "…" it is.
  let place: ButtonLayout.Place
  let close: () -> Void
  @Environment(\.colorScheme) private var colorScheme
  @Environment(Palette.self) private var palette: Palette?

  var body: some View {
    let env = app.commandSystem?.env
    let editing = app.buttonEditing.isEditing
    VStack(alignment: .leading, spacing: 2) {
      ForEach(items, id: \.self) { item in
        let info = Self.describe(item, env: env, library: app.library)
        if editing {
          EditableOverflowRow(app: app, item: item, place: place, title: info.title, icon: info.icon, close: close)
            .accessibilityIdentifier("buttonOverflow.\(item.token)")
            .e2eFrame("buttonOverflow.\(item.token)")
        } else {
          row(title: info.title, icon: info.icon, shortcut: info.shortcut, disabled: Self.isDisabled(item, env: env), id: item.token) {
            close()
            Self.giveKeyBack(app)
            BarButtons.run(item, app: app)
          }
        }
      }
      if !editing {
        Divider().padding(.vertical, 4)
        row(title: "Customize Buttons…", icon: .symbol("slider.horizontal.below.rectangle"), shortcut: [], disabled: false, id: "editButtons") {
          close()
          Self.giveKeyBack(app)
          app.customizeButtons()
        }
      }
    }
    .padding(6)
    .frame(width: 260)
    // Dew's own surface, as its modals and the command bar have, not the popover's see-through one.
    .background(CommandTheme(palette).background)
    .accessibilityIdentifier("buttonOverflow")
    .e2eFrame("buttonOverflow")
    .e2eFrame("buttonOverflow.\(colorScheme == .dark ? "dark" : "light")")
  }

  /// The clicked list is the key window: the command runs in the window it came from (its modals show only in the
  /// active window), so that one is key again first. Only when the list's own popover is key (not another Dew window).
  static func giveKeyBack(_ app: AppState) {
    guard let window = app.window, let key = NSApp.keyWindow, key.parent === window else { return }
    window.makeKey()
  }

  /// A button's name, glyph and shortcut. One of the person's own whose command can't run here is named from the library
  /// (`UserCommands.name`), never shown as its id. (A newer build's token has no button: it isn't drawn.)
  static func describe(_ item: ButtonLayout.Item, env: CommandEnvironment?,
                       library: BrowserLibrary? = nil) -> (title: String, icon: IconSpec, shortcut: [String]) {
    if case .builtIn(let b) = item {
      return (b.title, b.icon, env?.shortcuts.keycaps(for: b.command) ?? [])
    }
    if item.isSpace { return ("Space", .symbol("square.dashed"), []) }
    if case .command(let id) = item, let env, let row = env.row(id) {
      return (row.title, BarButtons.icon(id, row: row), env.rowShortcutStrings(id, row: row))
    }
    if case .command(let id) = item, let named = UserCommands.name(of: id, in: library) {
      return (named.title, .symbol(named.emoji), [])
    }
    if case .command = item { return ("A command", .symbol("command"), []) }
    return (item.token, .symbol("command"), [])
  }

  static func isDisabled(_ item: ButtonLayout.Item, env: CommandEnvironment?) -> Bool {
    guard case .command(let id) = item else { return false }
    return env?.row(id)?.disabled ?? true
  }

  private func row(title: String, icon: IconSpec, shortcut: [String], disabled: Bool, id: String,
                   action: @escaping () -> Void) -> some View {
    OverflowRow(title: title, icon: icon, shortcut: shortcut, disabled: disabled, action: action)
      .accessibilityIdentifier("buttonOverflow.\(id)")
      .e2eFrame("buttonOverflow.\(id)")
  }
}

private struct OverflowRow: View {
  let title: String
  let icon: IconSpec
  let shortcut: [String]
  let disabled: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        CommandRowIcon(icon: icon, color: .primary.opacity(0.8))
        Text(title).lineLimit(1)
        Spacer(minLength: 8)
        if !shortcut.isEmpty { KeycapRow(tokens: shortcut, size: 18) }
      }
      .padding(.horizontal, 8)
      .frame(height: 30)
      .contentShape(Rectangle())
      .background(Color.primary.opacity(hovering && !disabled ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .opacity(disabled ? 0.45 : 1)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
  }
}

/// A folded button while customizing (`ButtonOverflowList`): its −, its glyph and name; dragged out of the list it's the
/// bars' drag (`ButtonEditing`), the list staying open under it until it's let go.
private struct EditableOverflowRow: View {
  let app: AppState
  let item: ButtonLayout.Item
  let place: ButtonLayout.Place
  let title: String
  let icon: IconSpec
  let close: () -> Void

  var body: some View {
    let editing = app.buttonEditing
    let dragged = editing.drag?.item == item && editing.drag?.source == place
    HStack(spacing: 8) {
      CommandRowIcon(icon: icon, color: .primary.opacity(0.8))
      Text(title).lineLimit(1)
      Spacer(minLength: 8)
      Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
    }
    .padding(.leading, 26)
    .padding(.trailing, 8)
    .frame(height: 30)
    .contentShape(Rectangle())
    .overlay {
      OverflowDragSurface(owner: app.window,
                          onDrag: { editing.dragChanged(item, from: place, at: $0) },
                          onEnd: { point, overList in
                            if overList {
                              editing.cancelDrag()
                            } else {
                              close()
                              editing.dragEnded(at: point, app: app)
                            }
                          },
                          onCancel: { editing.cancelDrag() })
    }
    // The −, over the drag surface at the row's start.
    .overlay(alignment: .leading) {
      Button { remove() } label: {
        Image(systemName: "minus.circle.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
          .frame(width: 22, height: 30)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .padding(.leading, 2)
      .accessibilityLabel("Remove")
      .accessibilityIdentifier("buttonOverflow.remove.\(item.token)")
      .e2eFrame("buttonOverflow.remove.\(item.token)")
    }
    .opacity(dragged ? 0.3 : 1)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityActions {
      if !item.isSpace {
        ForEach(ButtonLayout.Place.allCases.filter { $0 != place }, id: \.self) { other in
          Button("Move to the \(other.title.lowercased())") { move(to: other) }
        }
      }
      Button("Remove") { remove() }
    }
  }

  private func remove() { ButtonEditing.remove(item, from: place, app: app) }

  private func move(to other: ButtonLayout.Place) {
    if let refusal = app.preferences.buttonLayout.place(item, in: other, from: place, counting: BarButtons.counting(app)) {
      ButtonEditing.say(refusal, app: app)
    }
  }
}

/// Over a folded button's row while customizing: a drag past 3 pt moves it as the bars' buttons move (`ButtonEditing`),
/// its points given in the owner window's content, from the top left, as theirs are. `onEnd`'s flag: let go over the
/// list itself.
private struct OverflowDragSurface: NSViewRepresentable {
  weak var owner: NSWindow?
  let onDrag: @MainActor (CGPoint) -> Void
  let onEnd: @MainActor (CGPoint, Bool) -> Void
  /// Its row left the list mid-drag (a sync changed what folds, or the "…" went): its mouse-up won't come.
  let onCancel: @MainActor () -> Void

  func makeNSView(context: Context) -> SurfaceView { SurfaceView() }

  func updateNSView(_ view: SurfaceView, context: Context) {
    view.owner = owner
    view.onDrag = onDrag
    view.onEnd = onEnd
    view.onCancel = onCancel
  }

  final class SurfaceView: NSView {
    weak var owner: NSWindow?
    var onDrag: (@MainActor (CGPoint) -> Void)?
    var onEnd: (@MainActor (CGPoint, Bool) -> Void)?
    var onCancel: (@MainActor () -> Void)?
    private var start: NSPoint?
    private var dragging = false

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Out of its window mid-drag, the mouse-up goes nowhere: the drag ends here, changing nothing (its preview would hang
    /// until Done).
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window == nil, dragging else { return }
      start = nil
      dragging = false
      onCancel?()
    }

    /// The row's first 26 pt are its −'s (it clicks; the rest drags).
    override func hitTest(_ point: NSPoint) -> NSView? {
      let local = convert(point, from: superview)
      guard bounds.contains(local), local.x >= 26 else { return nil }
      return self
    }

    // Pointer action: button-overflow-drag
    override func mouseDown(with event: NSEvent) {
      start = event.locationInWindow
      dragging = false
    }

    // Pointer action: button-overflow-drag
    override func mouseDragged(with event: NSEvent) {
      guard let start, let p = ownerPoint(event) else { return }
      if !dragging, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) < 3 { return }
      dragging = true
      onDrag?(p)
    }

    // Pointer action: button-overflow-drag
    override func mouseUp(with event: NSEvent) {
      defer { start = nil; dragging = false }
      guard dragging, let p = ownerPoint(event), let window else { return }
      let overList = window.frame.contains(window.convertPoint(toScreen: event.locationInWindow))
      onEnd?(p, overList)
    }

    /// The event's point in the owner window's content, from its top left.
    private func ownerPoint(_ event: NSEvent) -> CGPoint? {
      guard let window, let owner, let content = owner.contentView else { return nil }
      let p = owner.convertPoint(fromScreen: window.convertPoint(toScreen: event.locationInWindow))
      return CGPoint(x: p.x, y: content.bounds.height - p.y)
    }
  }
}
