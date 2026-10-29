import AppKit
import Carbon.HIToolbox
import DewCore
import SwiftUI

/// ⌥⌘N from any other app (2026-10-28; Arc's Little Arc): Lazy Search alone, floating over that app
/// (`QuickSearchPanel`). A system hot key, registered only while Dew isn't the active app: inside Dew
/// ⌥⌘N stays New Window, the command system's. Its keys are the "Search from any app" command's (remappable), and
/// Preferences › Shortcuts turns it off (2026-10-29; `ShortcutStore.searchFromAnyAppShortcut`), read each time
/// Dew leaves the front. Not in test runs: the test app would take the key from the Dew running next to it.
@MainActor
final class QuickSearchHotKey {
  nonisolated static let signature: OSType = 0x4477_5153  // "DwQS"
  static var isEnabled: Bool { !ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--e2e") || $0.hasPrefix("--ui-") } }

  private let shortcut: @MainActor () -> Shortcut?
  private let action: @MainActor () -> Void
  private var hotKey: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private var observers: [NSObjectProtocol] = []

  /// - Parameter shortcut: the keys now (nil: turned off or no keys).
  init(shortcut: @escaping @MainActor () -> Shortcut?, action: @escaping @MainActor () -> Void) {
    self.shortcut = shortcut
    self.action = action
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), quickSearchHotKeyHandler, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.register() }
    })
    observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.unregister() }
    })
    if !NSApp.isActive { register() }
  }

  /// Registered (Dew isn't the active app).
  var isRegistered: Bool { hotKey != nil }

  private func register() {
    guard hotKey == nil, let shortcut = shortcut(), let keys = Self.carbonKeys(shortcut) else { return }
    let id = EventHotKeyID(signature: Self.signature, id: 1)
    RegisterEventHotKey(keys.code, keys.modifiers, id, GetApplicationEventTarget(), 0, &hotKey)
  }

  /// The key's physical (US layout) key code, as the shortcut system matches keys, and Carbon's modifier flags. Nil for a
  /// shortcut without a modifier: a bare key can't be taken from every app.
  static func carbonKeys(_ shortcut: Shortcut) -> (code: UInt32, modifiers: UInt32)? {
    var modifiers: UInt32 = 0
    if shortcut.modifiers.contains(.command) { modifiers |= UInt32(cmdKey) }
    if shortcut.modifiers.contains(.option) { modifiers |= UInt32(optionKey) }
    if shortcut.modifiers.contains(.control) { modifiers |= UInt32(controlKey) }
    if shortcut.modifiers.contains(.shift) { modifiers |= UInt32(shiftKey) }
    guard modifiers & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
    let special: [ShortcutKey: Int] = [.upArrow: kVK_UpArrow, .downArrow: kVK_DownArrow, .leftArrow: kVK_LeftArrow, .rightArrow: kVK_RightArrow,
                                       .space: kVK_Space, .return: kVK_Return, .tab: kVK_Tab, .escape: kVK_Escape, .delete: kVK_Delete]
    if let code = special[shortcut.key] { return (UInt32(code), modifiers) }
    let character = Character(String(shortcut.key.character).lowercased())
    guard let code = USKeyLayout.keyCode(for: character) else { return nil }
    return (UInt32(code), modifiers)
  }

  private func unregister() {
    guard let hotKey else { return }
    UnregisterEventHotKey(hotKey)
    self.hotKey = nil
  }

  fileprivate func pressed() {
    // Pressed as Dew came to the front: the in-app ⌥⌘N is New Window.
    guard !NSApp.isActive else { return }
    action()
  }
}

/// Carbon delivers hot keys on the main thread.
private func quickSearchHotKeyHandler(_ call: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
  guard let event, let userData else { return OSStatus(eventNotHandledErr) }
  var id = EventHotKeyID()
  let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                 MemoryLayout<EventHotKeyID>.size, nil, &id)
  guard status == noErr, id.signature == QuickSearchHotKey.signature else { return OSStatus(eventNotHandledErr) }
  nonisolated(unsafe) let pointer = userData
  MainActor.assumeIsolated { Unmanaged<QuickSearchHotKey>.fromOpaque(pointer).takeUnretainedValue().pressed() }
  return noErr
}

/// ⌥⌘N's bar (as Arc's Little Arc search): Lazy Search alone in a floating panel at the screen's
/// top-right corner (where Arc shows it), over the app in front, Dew's windows left where they are (the panel takes the keyboard without activating the app). What's picked
/// opens in a mini-window, as a link from another app (`LazySearchRequest.opensInMiniWindow`); Esc, ⌘W or a click
/// elsewhere closes it with nothing opened.
@MainActor
final class QuickSearchPanel {
  /// Room for the bar's shadow on its left and below it.
  static let inset: CGFloat = 24
  /// The bar's width: Arc's Little Arc search is about this wide (2026-10-29), narrower than the main window's.
  static let barWidth: CGFloat = 560
  /// The bar's distance from the screen's top-right corner (below the menu bar), where Arc shows its search. The panel
  /// itself is at the corner: macOS keeps a window from going above the screen's top.
  static let cornerInset: CGFloat = 12
  static let size = CGSize(width: inset + barWidth + cornerInset, height: 520)

  private var panel: QuickSearchNSPanel?
  private weak var system: CommandSystem?
  private var observers: [NSObjectProtocol] = []

  var isShown: Bool { panel?.isVisible == true }
  var window: NSWindow? { panel }

  /// Shows the panel on the screen with the pointer, with a fresh bar. Keys typed right after ⌥⌘N go to its field: the
  /// bar is presented, laid out and focused before the panel shows, not on a later pass (the "ttp://" loss).
  func show(app: AppState, system: CommandSystem) {
    self.system = system
    let panel = self.panel ?? makePanel()
    self.panel = panel
    system.env.presentQuickSearch()
    let root = QuickSearchPanelView(system: system, size: Self.size) { [weak self] in self?.hide() }
      .environment(app)
      .environment(app.palette)
      .preferredColorScheme(app.palette.resolvedColorScheme)
      .sidebarAnimationPolicy(app)
    let hosting = NSHostingView(rootView: root)
    hosting.sizingOptions = []
    hosting.frame = NSRect(origin: .zero, size: Self.size)
    panel.contentView = hosting
    let mouse = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    if let frame = screen?.visibleFrame {
      // At the top-right corner, as Arc's (the bar `cornerInset` in from both edges, `QuickSearchPanelView`).
      panel.setFrame(NSRect(x: frame.maxX - Self.size.width, y: frame.maxY - Self.size.height, width: Self.size.width, height: Self.size.height),
                     display: false)
    }
    hosting.layoutSubtreeIfNeeded()
    panel.orderFrontRegardless()
    panel.makeKey()
    if let field = CommandBarFieldRegistry.field, field.window === panel { field.takeKeyboardFocus() }
  }

  /// Closes the panel; its bar goes with it.
  func hide() {
    guard let panel, panel.isVisible else { return }
    panel.orderOut(nil)
    if let modals = system?.env.modals, modals.modal?.isQuickSearch == true { modals.dismiss() }
  }

  private func makePanel() -> QuickSearchNSPanel {
    let panel = QuickSearchNSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
    panel.isFloatingPanel = true
    panel.level = .modalPanel
    panel.hidesOnDeactivate = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.isReleasedWhenClosed = false
    panel.onClose = { [weak self] in self?.hide() }
    // Over the app in front on whichever Space is shown, full-screen ones too — except in background test runs.
    panel.collectionBehavior = E2EBackground.enabled ? [.fullScreenAuxiliary, .transient] : [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    // A click elsewhere (another app, a Dew window) or ⌘W: closed with nothing opened.
    observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
      // On the next turn: the key can move while the bar is opening what was picked (its view is still at work).
      Task { @MainActor in self?.hide() }
    })
    return panel
  }
}

/// Borderless panels can't take the keyboard by default. ⌘W (`performClose`, refused for a window without a close
/// button) and `close` go through `QuickSearchPanel.hide`, which closes the bar too.
final class QuickSearchNSPanel: NSPanel {
  var onClose: (@MainActor () -> Void)?
  override var canBecomeKey: Bool { true }
  override func performClose(_ sender: Any?) { close() }
  override func close() {
    if let onClose { onClose() } else { orderOut(nil) }
  }
}

/// The bar alone, at the panel's top; the panel closes once the bar goes (Esc, a pick).
private struct QuickSearchPanelView: View {
  let system: CommandSystem
  let size: CGSize
  let closed: @MainActor () -> Void

  var body: some View {
    let modals = system.env.modals
    ZStack(alignment: .topTrailing) {
      if let modal = modals.modal, modal.isQuickSearch {
        let dimensions = ModalLayout.dimensions(for: modal)
        CommandModalContent(system: system, modal: modal, modalID: modals.modalID, windowSize: size)
          .id(modals.modalID)
          .frame(width: dimensions.width.map { min($0, QuickSearchPanel.barWidth) }, height: dimensions.height)
          .compositingGroup()
          .withElevation(.high)
          .padding(.top, QuickSearchPanel.cornerInset)
          .padding(.trailing, QuickSearchPanel.cornerInset)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topTrailing)
    .environment(\.commandEnvironment, system.env)
    .environment(\.commandImageCache, system.imageCache)
    .ignoresSafeArea()
    .onChange(of: modals.modal?.isQuickSearch == true) { _, shown in if !shown { Task { @MainActor in closed() } } }
  }
}
