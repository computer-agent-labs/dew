import AppKit
import DewCore
import SwiftUI

// "Your buttons"' views (ButtonEditing.swift): kept apart so the AppKit twin shares the editor's
// state and edits.

extension ButtonEditing {
  /// A bar's dashed outline while customizing: drawn inside the buttons' own frame (an overlay), so the bar keeps its
  /// width and every button its place.
  static var outline: some View {
    RoundedRectangle(cornerRadius: 8, style: .continuous)
      .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
      .foregroundStyle(Color.primary.opacity(0.3))
      .allowsHitTesting(false)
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
/// lists these with when they show and where they are (2026-11-06).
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
