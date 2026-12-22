import AppKit
import DewCore

/// The Shortcut row's button in a workspace's settings (`WorkspaceSettings`): the keys that go to the workspace
/// (`WorkspaceCommands`), or "Add shortcut" with none. A click takes the next keys pressed ("Press keys", the modifiers
/// held shown as they go down); Esc, a second click or closing the settings leaves them as they were. Keys that can't be
/// one say why in its place (⌘Q quits Dew). With keys, a ✕ before them on hover takes them away.
@MainActor
final class WorkspaceShortcutButton: NSView {
  /// The first click into a window that isn't key (or with Dew behind) presses it.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  private let app: AppState
  private let command: CommandID
  private let words = Label(labelWithString: "")
  private let keys = BarKeys()
  private let remove = BasicButton(symbol: "multiply.circle.fill", color: .textSecondary)
  private var removeTip: ToolTip?
  private var tracking: NSTrackingArea?
  private var hovering = false { didSet { if hovering != oldValue { redraw() } } }
  private var observation: StateObservation?
  /// Its size changed with what it shows: the row lays out again.
  var resized: (() -> Void)?

  private struct Shown: Equatable {
    var shortcut: Shortcut?
    var keycaps: [String] = []
    var recording = false
    var held: [String] = []
    var refusal: String?
  }
  private var shown = Shown()

  init(app: AppState, workspace: Workspace) {
    self.app = app
    command = WorkspaceCommands.id(workspace.id)
    super.init(frame: .zero)
    wantsLayer = true
    DewType.track(words, 13)
    addSubview(words)
    layer?.addSublayer(keys.layer)
    remove.action = { [weak self] in
      guard let self, let env = self.app.commandSystem?.env else { return }
      // Saved as none, not forgotten: a Mac updating later would give Junk drawer's workspace its Q again.
      env.shortcuts.setShortcuts([], for: self.command)
    }
    remove.setAccessibilityLabel("Remove shortcut")
    removeTip = ToolTip(on: remove, app: app, text: { "Remove shortcut" })
    addSubview(remove)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    setAccessibilityIdentifier("workspaceSettings.shortcut")
    ViewAnchors.tag(self, "workspaceSettings.shortcut")
    Pointer.button(self)
    observation = StateObservation(value: { [weak self] in self?.read() ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = self.read()
      self.redraw()
      self.resized?()
    })
    shown = read()
    redraw()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func read() -> Shown {
    guard let env = app.commandSystem?.env else { return Shown() }
    var shown = Shown()
    shown.shortcut = env.shortcuts.shortcuts(for: command).first
    shown.keycaps = shown.shortcut.map { ShortcutModifiers.menuOrdered(env.shortcuts.keycaps(for: $0)) } ?? []
    shown.recording = env.keyboard.recording?.id == command
    if shown.recording {
      shown.held = ShortcutModifiers.menuOrdered(env.keyboard.currentModifiers.subtracting(env.overrideFlag).flagStrings)
      shown.refusal = env.keyboard.recordingRefused.flatMap { env.shortcuts.refusal($0, for: command) }
    }
    return shown
  }

  /// Another command its keys also run, for the row's "?": "Same keys as Close window."
  var clash: String? {
    guard let env = app.commandSystem?.env, let shortcut = shown.shortcut,
          let other = env.shortcuts.commands(sharing: shortcut, with: command).first, let title = env.commandTitle(for: other) else { return nil }
    return "Same keys as \(title)."
  }

  private var showsKeys: Bool { shown.recording ? !shown.held.isEmpty && shown.refusal == nil : !shown.keycaps.isEmpty }
  private var showsRemove: Bool { hovering && !shown.recording && !shown.keycaps.isEmpty }

  private func redraw() {
    words.stringValue = shown.recording ? shown.refusal ?? "Press keys" : "Add shortcut"
    words.isHidden = showsKeys
    words.textColor = shown.recording && shown.refusal == nil ? app.palette.accentIcon : hovering ? .textPrimary : .textSecondary
    keys.layer.isHidden = !showsKeys
    if showsKeys {
      keys.update(shown.recording ? shown.held : shown.keycaps, emphasized: true, pressed: shown.recording ? Set(shown.held) : [],
                  tint: shown.recording ? app.palette.accent : nil, appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2)
    }
    remove.isHidden = !showsRemove
    setAccessibilityLabel("Shortcut")
    setAccessibilityValue(shown.recording ? words.stringValue : shown.shortcut?.glyphDescription ?? "None")
    needsLayout = true
  }

  private static let removeRoom: CGFloat = 20

  override var fittingSize: NSSize {
    let content = showsKeys ? keys.size : words.intrinsicContentSize
    // The ✕'s room is always there with keys, so they stay put as it comes in.
    return NSSize(width: ceil(content.width) + (shown.recording || shown.keycaps.isEmpty ? 0 : Self.removeRoom), height: max(22, ceil(content.height)))
  }

  override func layout() {
    super.layout()
    let ws = words.intrinsicContentSize
    words.frame = CGRect(x: bounds.width - ws.width, y: (bounds.height - ws.height) / 2, width: ws.width, height: ws.height)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    keys.place(at: CGPoint(x: (bounds.width - keys.size.width).rounded(), y: ((bounds.height - keys.size.height) / 2).rounded()))
    CATransaction.commit()
    let rs = remove.fittingSize
    remove.frame = CGRect(x: bounds.width - keys.size.width - 4 - rs.width, y: (bounds.height - rs.height) / 2, width: rs.width, height: rs.height)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { stopRecording() } else { redraw() }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    redraw()
  }

  func stopRecording() {
    guard let env = app.commandSystem?.env, env.keyboard.recording?.id == command else { return }
    env.keyboard.recording = nil
  }

  private func activate() {
    guard let env = app.commandSystem?.env else { return }
    if shown.recording { env.keyboard.recording = nil } else { env.keyboard.recording = (command, shown.shortcut) }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovering = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { activate() }
  }

  override func accessibilityPerformPress() -> Bool {
    activate()
    return true
  }
}
