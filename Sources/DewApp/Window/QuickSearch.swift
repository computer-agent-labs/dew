import AppKit
import Carbon.HIToolbox
import DewCore
import Observation
import SwiftUI

/// ⌥⌘N from any other app: Lazy Search alone, floating over that app
/// (`QuickSearchPanel`). A system hot key, registered only while Dew isn't the active app: inside Dew
/// ⌥⌘N stays New Window, the command system's. Its keys are the "Search from any app" command's (remappable), and
/// Preferences › Shortcuts turns it off (`ShortcutStore.searchFromAnyAppShortcut`), read each time
/// Dew leaves the front, and again when they change meanwhile (live sync). Not in test runs: the test app would take the
/// key from the Dew running next to it.
@MainActor
final class QuickSearchHotKey {
  nonisolated static let signature: OSType = 0x4477_5153  // "DwQS"
  static var isEnabled: Bool { !ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--e2e") || $0.hasPrefix("--ui-") } }

  /// The open data's shortcuts (another after an account switch); its "Search from any app" keys, nil when off.
  private let store: @MainActor () -> ShortcutStore?
  private func shortcut() -> Shortcut? { store()?.searchFromAnyAppShortcut }
  private let action: @MainActor () -> Void
  private var hotKey: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private var observers: [NSObjectProtocol] = []
  /// The active keyboard layout: the hot key is the key printing the shortcut's character there, as inside Dew.
  private let translator = SystemKeyTranslator()
  private var layoutObserver: ImmediateDistributedObserver?

  /// - Parameter store: the open data's shortcuts, whose "Search from any app" keys the hot key is.
  init(store: @escaping @MainActor () -> ShortcutStore?, action: @escaping @MainActor () -> Void) {
    self.store = store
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
    // The input source changed while Dew is in the background (when the hot key is registered): the shortcut's
    // character may be on another key now. Delivered at once: NSApplication holds back an inactive app's distributed
    // notifications otherwise.
    layoutObserver = ImmediateDistributedObserver(NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)) { [weak self] in
      guard let self, self.isRegistered else { return }
      self.unregister()
      self.register()
    }
    if !NSApp.isActive { register() }
  }

  /// Registered (Dew isn't the active app).
  var isRegistered: Bool { hotKey != nil }

  /// A key another app holds already isn't Dew's: macOS refuses it, and nothing says so. It's tried again each time Dew
  /// leaves the front, and when its keys change.
  private func register() {
    follow()
    guard hotKey == nil, let shortcut = shortcut(), let keys = Self.carbonKeys(shortcut, keyCode: translator.keyCode(for:)) else { return }
    let id = EventHotKeyID(signature: Self.signature, id: 1)
    RegisterEventHotKey(keys.code, keys.modifiers, id, GetApplicationEventTarget(), 0, &hotKey)
  }

  /// The store being followed (one observation at a time).
  private weak var following: ShortcutStore?

  /// The switch or its keys changed while Dew is in the background (they came from another of the account's Macs, by
  /// live sync): registered again with them now, not the next time Dew leaves the front. Armed once per store, again
  /// after each change; `register` arms the open data's store after an account switch.
  private func follow() {
    guard let current = store(), following !== current else { return }
    following = current
    withObservationTracking({ _ = current.searchFromAnyAppShortcut }) { [weak self, weak current] in
      Task { @MainActor [weak self, weak current] in
        guard let self, let current, self.following === current else { return }
        self.following = nil
        self.follow()
        guard !NSApp.isActive else { return }
        self.unregister()
        self.register()
      }
    }
  }

  /// The key code of the key printing the shortcut's character on the active layout (`keyCode`, as the shortcut system
  /// matches keys: ⌥⌘N is the key labelled N on Dvorak), and Carbon's modifier flags. Nil for a shortcut without a
  /// modifier (a bare key can't be taken from every app), or one no key types.
  static func carbonKeys(_ shortcut: Shortcut, keyCode: (Shortcut) -> UInt16?) -> (code: UInt32, modifiers: UInt32)? {
    var modifiers: UInt32 = 0
    if shortcut.modifiers.contains(.command) { modifiers |= UInt32(cmdKey) }
    if shortcut.modifiers.contains(.option) { modifiers |= UInt32(optionKey) }
    if shortcut.modifiers.contains(.control) { modifiers |= UInt32(controlKey) }
    if shortcut.modifiers.contains(.shift) { modifiers |= UInt32(shiftKey) }
    guard modifiers & UInt32(cmdKey | optionKey | controlKey) != 0 else { return nil }
    let special: [ShortcutKey: Int] = [.upArrow: kVK_UpArrow, .downArrow: kVK_DownArrow, .leftArrow: kVK_LeftArrow, .rightArrow: kVK_RightArrow,
                                       .space: kVK_Space, .return: kVK_Return, .tab: kVK_Tab, .escape: kVK_Escape, .delete: kVK_Delete]
    if let code = special[shortcut.key] { return (UInt32(code), modifiers) }
    guard let code = keyCode(shortcut) else { return nil }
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

/// A distributed notification observer delivered while Dew is in the background (`.deliverImmediately`; the block-based
/// API's observers are held back while the app isn't active), on the main thread.
@MainActor
final class ImmediateDistributedObserver: NSObject {
  private let action: @MainActor () -> Void

  init(_ name: Notification.Name, _ action: @escaping @MainActor () -> Void) {
    self.action = action
    super.init()
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(fire), name: name, object: nil,
                                                        suspensionBehavior: .deliverImmediately)
  }

  /// Distributed notifications come on the thread that registered: the main one.
  @objc private func fire() { action() }

  deinit { DistributedNotificationCenter.default().removeObserver(self) }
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

/// ⌥⌘N's bar: Lazy Search alone in a floating panel at the screen's top-right corner, over the
/// app in front, Dew's windows left where they are (the panel takes the keyboard without activating the app). What's
/// picked opens in a mini-window, as a link from another app (`LazySearchRequest.opensInMiniWindow`); Esc, ⌘W or a
/// click elsewhere closes it with nothing opened.
///
/// The panel is the bar's size and its shadow's (`glassPanelShadow`, the one for glass panels), following the bar as
/// its rows change: a panel of a fixed size cuts the shadow off in a straight line, too small for a long list, bigger
/// than the bar otherwise.
@MainActor
final class QuickSearchPanel {
  /// The bar's width, narrower than the main window's.
  static let barWidth: CGFloat = 560
  /// The bar's distance from the screen's top-right corner (below the menu bar).
  static let cornerInset: CGFloat = 12
  /// The bar's field row: the least it is.
  static let fieldHeight: CGFloat = 60
  /// Room for the bar's shadow on its left and below it (above and right, it's at the screen's corner).
  static var shadowRoom: CGFloat { GlassPanelShadow<Rectangle>.reach }

  private var panel: QuickSearchNSPanel?
  private var hosting: NSView?
  private weak var system: CommandSystem?
  private var observers: [NSObjectProtocol] = []
  /// Each showing of the bar: a late size or resign-key callback from an earlier one is ignored.
  private var session = 0
  /// The bar's size as it last reported it (this showing's).
  private(set) var barSize: CGSize?

  var isShown: Bool { panel?.isVisible == true }
  var window: NSWindow? { panel }
  /// The display the bar was last shown on, while it's still connected: what's picked in it opens there, though the
  /// panel is gone by then.
  var screen: NSScreen? {
    guard let shownOn else { return nil }
    return NSScreen.screens.first { MiniWindowRegistry.isOn(shownOn, $0) }
  }
  private var shownOn: NSScreen?

  /// Shows the panel on the screen with the pointer, with a fresh bar. Keys typed right after ⌥⌘N go to its field: the
  /// bar is presented, laid out and focused before the panel shows, not on a later pass (the "ttp://" loss).
  func show(app: AppState, system: CommandSystem) {
    self.system = system
    session += 1
    barSize = nil
    let current = session
    let panel = self.panel ?? makePanel()
    self.panel = panel
    system.env.presentQuickSearch()
    let mouse = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    shownOn = screen
    let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let root = QuickSearchPanelView(system: system, maxHeight: visible.height - 2 * Self.cornerInset,
                                    resized: { [weak self] size in
                                      // Also before the panel shows: the bar's first size can come in its first layout.
                                      guard let self, self.session == current else { return }
                                      self.barSize = size
                                      self.fit(size, in: visible)
                                    },
                                    closed: { [weak self] in
                                      guard let self, self.session == current else { return }
                                      self.hide()
                                    })
      .environment(app)
      .environment(app.palette)
      .modifier(QuickSearchColorScheme(palette: app.palette))
      .sidebarAnimationPolicy(app)
    let hosting = NSHostingView(rootView: root)
    hosting.sizingOptions = []
    self.hosting = hosting
    panel.contentView = hosting
    // Laid out before it shows, the bar reports its size (`resized`): the panel opens at it, at the corner. Not reported
    // yet, the panel opens at the corner with the bar's field row and follows the bar from there.
    hosting.frame = NSRect(origin: .zero, size: panel.frame.size)
    hosting.layoutSubtreeIfNeeded()
    fit(barSize ?? CGSize(width: Self.barWidth, height: Self.fieldHeight), in: visible)
    hosting.layoutSubtreeIfNeeded()
    panel.orderFrontRegardless()
    panel.makeKey()
    if let field = CommandBarFieldRegistry.field, field.window === panel { field.takeKeyboardFocus() }
  }

  /// The panel takes the bar's size and its shadow's, the bar `cornerInset` in from the screen's top-right corner (below
  /// the menu bar), no taller than the screen.
  private func fit(_ bar: CGSize, in visible: NSRect) {
    guard let panel, let hosting, bar.width > 0, bar.height > 0 else { return }
    let width = min(bar.width + Self.cornerInset + Self.shadowRoom, visible.width)
    let height = min(bar.height + Self.cornerInset + Self.shadowRoom, visible.height)
    let frame = NSRect(x: visible.maxX - width, y: visible.maxY - height, width: width, height: height)
    // A new bar's view takes the panel's size even when the panel keeps the last one's.
    hosting.frame = NSRect(origin: .zero, size: frame.size)
    guard abs(panel.frame.width - frame.width) > 0.5 || abs(panel.frame.height - frame.height) > 0.5
            || abs(panel.frame.maxX - frame.maxX) > 0.5 || abs(panel.frame.maxY - frame.maxY) > 0.5 else { return }
    panel.setFrame(frame, display: true)
  }

  /// Another account's data opens in this process: the bar and what it showed go (the panel stays for the next one).
  func forgetContent() {
    hide()
    session += 1
    panel?.contentView = nil
    hosting = nil
    system = nil
  }

  /// Closes the panel; its bar goes with it.
  func hide() {
    guard let panel, panel.isVisible else { return }
    panel.handedOff = NSApp.keyWindow as? MiniWindow
    panel.orderOut(nil)
    if let modals = system?.env.modals, modals.modal?.isQuickSearch == true { modals.dismiss() }
  }

  private func makePanel() -> QuickSearchNSPanel {
    let panel = QuickSearchNSPanel(contentRect: NSRect(origin: .zero, size: CGSize(width: Self.barWidth, height: Self.fieldHeight)),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isFloatingPanel = true
    panel.level = .modalPanel
    panel.hidesOnDeactivate = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    // The bar draws its own (`glassPanelShadow`).
    panel.hasShadow = false
    panel.isReleasedWhenClosed = false
    panel.onClose = { [weak self] in self?.hide() }
    // Over the app in front on whichever Space is shown, full-screen ones too — except in background test runs.
    panel.collectionBehavior = E2EBackground.enabled ? [.fullScreenAuxiliary, .transient] : [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    // A click elsewhere (another app, a Dew window) or ⌘W: closed with nothing opened.
    observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let current = self.session
        // On the next turn: the key can move while the bar is opening what was picked (its view is still at work). Not
        // if the bar was shown again meanwhile.
        Task { @MainActor [weak self] in
          guard let self, self.session == current else { return }
          self.hide()
        }
      }
    })
    return panel
  }
}

/// Borderless panels can't take the keyboard by default. ⌘W (`performClose`, refused for a window without a close
/// button) and `close` go through `QuickSearchPanel.hide`, which closes the bar too.
final class QuickSearchNSPanel: NSPanel {
  var onClose: (@MainActor () -> Void)?
  /// The mini-window that had the keyboard as the bar went (what was picked opened there): keys typed for the bar right
  /// behind the pick go to it (`KeyboardMonitor.readdressed`), and to no other window.
  weak var handedOff: MiniWindow?
  override var canBecomeKey: Bool { true }
  override func performClose(_ sender: Any?) { close() }
  override func close() {
    if let onClose { onClose() } else { orderOut(nil) }
  }
}

/// The panel's appearance, read in a body so it follows the palette while the bar stays open (a page's colours arriving,
/// the Mac's appearance flipping): read once in `show`, it stayed what it was then while the bar's glass took the new
/// frame colour.
private struct QuickSearchColorScheme: ViewModifier {
  let palette: Palette

  func body(content: Content) -> some View {
    content.preferredColorScheme(palette.resolvedColorScheme)
  }
}

/// The bar alone, filling the panel; the panel closes once the bar goes (Esc, a pick). Laid out at its own height
/// whatever the panel's (so the size it reports doesn't follow the panel's), which the panel then takes.
private struct QuickSearchPanelView: View {
  let system: CommandSystem
  /// The screen's room: on a short screen the bar is cut at the bottom rather than taller than the screen.
  let maxHeight: CGFloat
  let resized: @MainActor (CGSize) -> Void
  let closed: @MainActor () -> Void

  var body: some View {
    let modals = system.env.modals
    ZStack(alignment: .topTrailing) {
      if let modal = modals.modal, modal.isQuickSearch {
        let dimensions = ModalLayout.dimensions(for: modal)
        CommandModalContent(system: system, modal: modal, modalID: modals.modalID,
                            windowSize: CGSize(width: QuickSearchPanel.barWidth, height: maxHeight))
          .id(modals.modalID)
          .frame(width: dimensions.width.map { min($0, QuickSearchPanel.barWidth) }, height: dimensions.height)
          .fixedSize(horizontal: false, vertical: true)
          // Its size from its first layout on (`onGeometryChange` reported none for the glass bar).
          .background {
            GeometryReader { proxy in
              Color.clear
                .onAppear { resized(proxy.size) }
                .onChange(of: proxy.size) { _, size in resized(size) }
            }
          }
          .compositingGroup()
          .glassPanelShadow()
          .padding(.top, QuickSearchPanel.cornerInset)
          .padding(.trailing, QuickSearchPanel.cornerInset)
          .padding(.leading, QuickSearchPanel.shadowRoom)
          .padding(.bottom, QuickSearchPanel.shadowRoom)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    .environment(\.commandEnvironment, system.env)
    .environment(\.commandImageCache, system.imageCache)
    .ignoresSafeArea()
    .onChange(of: modals.modal?.isQuickSearch == true) { _, shown in if !shown { Task { @MainActor in closed() } } }
  }
}
