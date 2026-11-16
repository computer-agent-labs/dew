import AppKit
import DewCore
import SwiftUI

/// Holding ⌘ alone for 0.8 s shows workspace number badges (`TimestampedModifierFlags`); when the sidebar is hidden the
/// floating workspace switcher HUD appears instead. A workspace switch while the sidebar is hidden flashes the HUD
/// (0.1 s → hidden after 0.6 s).
/// Holding ⌥ alone for 0.8 s shows number badges on the applets that ⌥ + their number opens
/// (`CommandEnvironment.appletShortcutPlaces`, kept in `KeyboardModeState.appletBadgePlaces`, which also lets ⌥ + a
/// shown number through from a page's text field). Badges stay through key presses while their modifier is still held
/// alone (⌘1, ⌘2… or ⌥1, ⌥2… with the numbers on screen), and go when the app stops being active (a release it
/// can't see).
///
/// With the workspace row on (Settings › Advanced › Experimental), the ⌘ hold opens the row instead (sliding a hidden
/// sidebar in, not the HUD: `WorkspaceRowController.commandHoldBegan`), and a click or drag with ⌘ down is a ⌘-click,
/// not a hold: it cancels the hold, and the row's numbers, until ⌘ is let go.
@MainActor
final class CommandHoldMonitor {
  unowned let app: AppState
  private var monitor: Any?
  private var resignObserver: Any?
  private var holdTask: Task<Void, Never>?
  /// The modifier `holdTask` is timing, and its hold (a task cancelled after its sleep ended still resumes: only the
  /// current hold shows badges or clears `holdTask`).
  private var holdFlags: NSEvent.ModifierFlags = []
  private var holdGeneration = 0
  /// The modifiers of the last key or mouse event seen (posted E2E keys never reach the hardware's state).
  private(set) var lastFlags: NSEvent.ModifierFlags = []
  /// Workspace row: a ⌘-click or ⌘-drag happened during this ⌘ press; no hold until it's let go.
  private var commandBlockedUntilRelease = false
  private var rowMode: Bool { app.workspaceRow.isOn }

  init(app: AppState) { self.app = app }

  private var appletBadges: Set<Int> {
    get { app.commandSystem?.env.keyboard.appletBadgePlaces ?? [] }
    set { if appletBadges != newValue { app.commandSystem?.env.keyboard.appletBadgePlaces = newValue } }
  }

  func install() {
    // Pointer action: none — a ⌘-click cancels holding ⌘
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
      nonisolated(unsafe) let e = event
      MainActor.assumeIsolated { self?.handle(e) }
      return event
    }
    resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                                            queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.endHolds() }
    }
  }

  /// The window closed: its monitors go.
  func uninstall() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    monitor = nil
    resignObserver = nil
    endHolds()
  }

  /// Badges and holds end (the app or this window stopped being the active one).
  func endHolds() {
    holdTask?.cancel()
    holdTask = nil
    holdGeneration += 1
    commandBlockedUntilRelease = false
    // Not a key-up (the window or the setting changed): no hand-over to the pointer.
    hideWorkspaceNumbers(released: false)
    appletBadges = []
  }

  /// Workspace row: a modal or the editor came up: the ⌘ down now (pending or shown) holds nothing until it's let go.
  func blockCommandUntilRelease() {
    guard rowMode, NSEvent.modifierFlags.contains(.command) || lastFlags.contains(.command) else { return }
    disarmCommand()
  }

  private func hideWorkspaceNumbers(released: Bool = true) {
    if app.sidebar.showWorkspaceNumbers { app.sidebar.showWorkspaceNumbers = false }
    if rowMode { app.workspaceRow.commandHoldEnded(released: released) }
  }

  /// Workspace row: ⌘ is being used for something else (another ⌘ key, a ⌘-click): no hold, nor numbers, until it's let
  /// go.
  private func disarmCommand() {
    commandBlockedUntilRelease = true
    holdTask?.cancel()
    holdTask = nil
    holdGeneration += 1
    if app.sidebar.showWorkspaceNumbers { hideWorkspaceNumbers(released: false) } else { app.workspaceRow.commandHoldEnded(released: false) }
  }

  /// ⌘1…⌘9 (by the key's character: the row's numbers stay for them).
  private static func isWorkspaceNumber(_ event: NSEvent) -> Bool {
    guard let c = event.charactersIgnoringModifiers, c.count == 1, let d = Int(c) else { return false }
    return (1...9).contains(d)
  }

  private func handle(_ event: NSEvent) {
    // More windows: the active one shows the badges (the applet badges are the command system's, shared).
    guard app.isActiveWindow else { return }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function, .numericPad])
    lastFlags = flags
    // A key without ⌘ (typing) while nothing is timed, blocked or shown: what the steps below do for it comes down to
    // ending a hold that isn't there. `DEW_KEY_PATH_FULL=1`: every step, as before.
    if !KeyPathSwitch.full, event.type == .keyDown, !flags.contains(.command), holdTask == nil, !commandBlockedUntilRelease,
       !app.sidebar.showWorkspaceNumbers, appletBadges.isEmpty {
      holdGeneration += 1
      return
    }
    let isMouse = event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown
    if isMouse {
      // Only the workspace row cares (the column's badges never did): a ⌘-click is no hold.
      guard rowMode, flags.contains(.command) else { return }
      disarmCommand()
      return
    }
    // Workspace row: a ⌘ key that isn't a workspace's number (⌘L, ⌘F…) ends the hold too.
    if rowMode, event.type == .keyDown, flags == .command, !Self.isWorkspaceNumber(event) {
      disarmCommand()
      return
    }
    if !flags.contains(.command) { commandBlockedUntilRelease = false }
    if app.sidebar.showWorkspaceNumbers && flags != .command { hideWorkspaceNumbers(released: !flags.contains(.command)) }
    if flags != .option { appletBadges = [] }
    if event.type == .keyDown || (flags != .command && flags != .option) || (holdTask != nil && holdFlags != flags) {
      holdTask?.cancel()
      holdTask = nil
      holdGeneration += 1
      if event.type == .keyDown || (flags != .command && flags != .option) { return }
    }
    let shown = flags == .command ? app.sidebar.showWorkspaceNumbers : !appletBadges.isEmpty
    guard holdTask == nil, !shown, !(flags == .command && commandBlockedUntilRelease) else { return }
    // Workspace row: not with a mouse button down (a drag, a click being made).
    if rowMode, flags == .command, NSEvent.pressedMouseButtons != 0 || app.sidebar.isDragging { return }
    holdFlags = flags
    holdGeneration += 1
    let generation = holdGeneration
    holdTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
      guard let self, !Task.isCancelled, self.holdGeneration == generation else { return }
      self.holdTask = nil
      if flags == .command {
        self.app.sidebar.showWorkspaceNumbers = true
        if self.rowMode { self.app.workspaceRow.commandHoldBegan() }
      } else {
        self.appletBadges = self.app.commandSystem?.env.appletShortcutPlaces() ?? []
      }
    }
  }
}

/// Vertical list of workspace tiles at the left-centre (≤ 370 pt, the page cards' radius, triple shadow), sliding in from −50 pt.
struct WorkspaceSwitcherHUD: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  /// It floats 8 pt in from the window's edge: rounded like the page cards (11 pt in macOS 26's 16 pt window).
  private var cornerRadius: CGFloat { ShellGeometry.cardCornerRadius(windowCornerRadius: app.layout.windowCornerRadius) }

  var body: some View {
    // The workspace row shows workspaces itself (the real sidebar slides in instead).
    let visible = !app.workspaceRow.isOn && !app.layout.showLeftPanel
      && (app.sidebar.showWorkspaceNumbers || app.sidebar.flashWorkspaceSwitcher)
    ZStack(alignment: .leading) {
      if visible {
        ScrollView(.vertical, showsIndicators: false) {
          VStack(spacing: 5) {
            ForEach(Array(app.drawnWorkspaces.enumerated()), id: \.element.id) { index, ws in
              Button { app.actions.goToWorkspace(ws) } label: {
                WorkspaceTileView(workspace: ws, isSelected: ws === app.currentWorkspace, isDropTarget: false,
                                  isDragPlaceholder: false, number: app.sidebar.showWorkspaceNumbers && index < 9 ? index + 1 : nil)
                  .frame(width: Metrics.workspaceTileSize, height: Metrics.workspaceTileSize)
              }
              .buttonStyle(BouncyButtonStyle.workspace)
              .dewPointerStyle(.link)
              .dewToolTip(ws.displayTitle, shortcut: index < 9 ? app.keycaps(.goToWorkspace(index)) : [], side: .trailing)
            }
          }
          .padding(8)
        }
        .frame(maxHeight: 370)
        .fixedSize(horizontal: true, vertical: true)
        .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(palette.background))
        .shadow(color: .black.opacity(0.05), radius: 48, y: 15)
        .shadow(color: .black.opacity(0.06), radius: 15, y: 10)
        .shadow(color: .black.opacity(0.32), radius: 3, y: 3)
        .padding(.leading, 8)
        .transition(.offset(x: -50).combined(with: .opacity))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .animationWrapper(.interactiveSpring(response: 0.2), value: visible)
  }
}
