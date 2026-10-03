import AppKit
import DewCore
import SwiftUI

/// Pop-out "mini-windows": 600×600 default (persisted size, min 400×400), borderless with a
/// header over a frosted background (35 pt with the window controls; 40 pt with "Open in <workspace>" for links from
/// other apps; Liquid Glass from macOS 26, `MiniWindowBackground`), page card inset 8 (r8), whole window masked to r10
/// continuous, cascaded from the centre by (+20, −44)·index. The tab's browser view moves into the window (no reload).
@MainActor
final class MiniWindowRegistry {
  private var controllers: [UUID: MiniWindowController] = [:]
  static let sizeKey = "popoutInitialFrameSize"

  var tabs: [BrowserTab] { controllers.values.compactMap(\.tab) }

  func open(tab: BrowserTab, app: AppState, index: Int, external: Bool = false) {
    guard !app.requiresSignIn else { return }
    if let existing = controllers[tab.id] {
      existing.window?.makeKeyAndOrderFront(nil)
      return
    }
    // Mark the tab popped out BEFORE the mini-window renders: the main pane then never re-claims its page view
    // (BrowserHostView only takes a popped-out page when it is the mini-window's).
    let id = UUID()
    tab.liveState.miniWindowID = id
    let controller = MiniWindowController(id: id, tab: tab, app: app, index: index, external: external) { [weak self, weak app] in
      guard let self else { return }
      self.controllers[tab.id] = nil
      tab.liveState.miniWindowID = nil
      app?.refreshDisplayedTabs(immediately: true)
    }
    controllers[tab.id] = controller
    controller.showWindow(nil)
  }

  func close(tabID: UUID) {
    controllers[tabID]?.close()
  }

  func isOpen(_ tab: BrowserTab) -> Bool { controllers[tab.id] != nil }

  /// Tab shown by `window` when it is a pop-out mini-window.
  func tabID(for window: NSWindow) -> UUID? {
    controllers.first { $0.value.window === window }?.key
  }

  func window(for tabID: UUID) -> NSWindow? { controllers[tabID]?.window }

  /// The question shown over the page of `tabID`'s mini-window, if it is open.
  func prompt(for tabID: UUID) -> MiniWindowPrompt? { controllers[tabID]?.prompt }

  /// A mini-window is asking something (keyboard commands stand down, like for the main window's modals).
  var isPrompting: Bool { controllers.values.contains { $0.prompt.request != nil } }
}

/// A confirmation shown inside a mini-window, over its page (the key mini-window shows the
/// alerts whose `canShowInMiniWindow` holds — "Open subpage?" among them — over a 10% black scrim; a click on the
/// scrim dismisses). Answered exactly once: a button, Esc / Return, a click on the scrim, a newer question, or the
/// window closing (no).
@MainActor
@Observable
final class MiniWindowPrompt {
  private(set) var request: ConfirmationRequest?
  @ObservationIgnored private var onAnswer: (@MainActor (Bool) -> Void)?

  func ask(_ request: ConfirmationRequest, onAnswer: @escaping @MainActor (Bool) -> Void) {
    answer(false)
    self.request = request
    self.onAnswer = onAnswer
  }

  func answer(_ yes: Bool) {
    guard let onAnswer else { return }
    self.onAnswer = nil
    request = nil
    onAnswer(yes)
  }
}

/// What the mini-window's chrome follows about its window.
@MainActor
@Observable
final class MiniWindowState {
  /// A link from another app: "Open in <workspace>" instead of the
  /// window controls.
  let external: Bool
  var isKey = false
  /// macOS full screen: the native traffic lights show instead of the header's own.
  var isFullScreen = false

  init(external: Bool) { self.external = external }
}

@MainActor
final class MiniWindowController: NSWindowController, NSWindowDelegate {
  let id: UUID
  weak var tab: BrowserTab?
  let prompt = MiniWindowPrompt()
  let state: MiniWindowState
  private let onClose: () -> Void
  private unowned let app: AppState

  init(id: UUID, tab: BrowserTab, app: AppState, index: Int, external: Bool, onClose: @escaping () -> Void) {
    self.id = id
    self.tab = tab
    self.app = app
    self.onClose = onClose
    self.state = MiniWindowState(external: external)
    let saved = app.defaults.string(forKey: MiniWindowRegistry.sizeKey).map(NSSizeFromString) ?? Metrics.miniWindowDefault
    let size = NSSize(width: max(saved.width, Metrics.miniWindowMin.width), height: max(saved.height, Metrics.miniWindowMin.height))
    let window = MiniWindow(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    window.isMovableByWindowBackground = true
    window.contentMinSize = Metrics.miniWindowMin
    window.tabbingMode = .disallowed
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(kind)?.isHidden = true }
    // Unwrap first: `…?.handleWindowKeyEvent(event) ?? event` would turn a consumed key (nil) back into the event.
    window.keyEventFallback = { [weak app] event in
      guard let monitor = app?.commandSystem?.monitor else { return event }
      return monitor.handleWindowKeyEvent(event)
    }
    super.init(window: window)
    window.delegate = self
    let root = MiniWindowRootView(tab: tab, prompt: prompt, window: state,
                                  setFullScreen: { [weak window] on in
                                    guard let window, window.styleMask.contains(.fullScreen) != on else { return }
                                    window.toggleFullScreen(nil)
                                  })
      .environment(app)
      .environment(app.palette)
      .sidebarAnimationPolicy(app)
    let hosting = NSHostingView(rootView: root)
    hosting.sizingOptions = []
    window.contentView = hosting
    window.center()
    var origin = window.frame.origin
    origin.x += CGFloat(20 * index)
    origin.y -= CGFloat(44 * index)
    window.setFrameOrigin(origin)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func windowWillClose(_ notification: Notification) {
    prompt.answer(false)
    onClose()
  }

  func windowDidBecomeKey(_ notification: Notification) { state.isKey = true }
  func windowDidResignKey(_ notification: Notification) { state.isKey = false }

  func windowWillEnterFullScreen(_ notification: Notification) {
    state.isFullScreen = true
    setStandardButtonsHidden(false)
  }

  /// Leaving window full screen also takes the page out of HTML fullscreen.
  func windowWillExitFullScreen(_ notification: Notification) {
    state.isFullScreen = false
    setStandardButtonsHidden(true)
    guard let tab, tab.liveState.isFullscreen else { return }
    app.runtime.browser(for: tab)?.exitFullscreen()
  }

  private func setStandardButtonsHidden(_ hidden: Bool) {
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window?.standardWindowButton(kind)?.isHidden = hidden }
  }

  func windowDidResize(_ notification: Notification) {
    guard let window else { return }
    app.defaults.set(NSStringFromSize(window.frame.size), forKey: MiniWindowRegistry.sizeKey)
  }
}

final class MiniWindow: NSWindow {
  override var canBecomeKey: Bool { true }

  /// See `MainWindow.keyEventFallback` (a pop-out leaves full screen after HTML fullscreen too).
  var keyEventFallback: (@MainActor (NSEvent) -> NSEvent?)?

  override func sendEvent(_ event: NSEvent) {
    guard event.type == .keyDown || event.type == .keyUp, let fallback = keyEventFallback else { return super.sendEvent(event) }
    if let event = fallback(event) { super.sendEvent(event) }
  }
}

struct MiniWindowRootView: View {
  let tab: BrowserTab
  let prompt: MiniWindowPrompt
  let window: MiniWindowState
  /// HTML fullscreen in a pop-out: the mini-window goes full screen with the page edge to edge.
  var setFullScreen: (Bool) -> Void = { _ in }
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    GeometryReader { proxy in
      let fullscreen = tab.liveState.isFullscreen
      // The page card is inset 8 below a 35 pt header (40 pt, no gap, for links from other apps).
      let header: CGFloat = window.external ? 40 : 35 + 8
      let cardFrame = fullscreen ? CGRect(origin: .zero, size: proxy.size)
        : CGRect(x: 8, y: header, width: proxy.size.width - 16, height: proxy.size.height - header - 8)
      ZStack(alignment: .topLeading) {
        if fullscreen {
          Color.black
        } else {
          MiniWindowBackground(cornerRadius: 10)
          Group {
            if window.external {
              ExternalMiniWindowHeaderView(tab: tab)
            } else {
              MiniWindowHeaderView(tab: tab, window: window)
            }
          }
          .frame(width: proxy.size.width, height: header)
        }
        BrowserHostView(tab: tab, runtime: app.runtime, contentFrame: CGRect(origin: .zero, size: cardFrame.size),
                        cornerRadius: fullscreen ? 0 : 8, isMiniWindow: true, browserGeneration: tab.liveState.browserGeneration)
          .frame(width: cardFrame.width, height: cardFrame.height)
          .clipShape(RoundedRectangle(cornerRadius: fullscreen ? 0 : 8, style: .circular))
          .withElevation(fullscreen ? .base : .low)
          .offset(x: cardFrame.minX, y: cardFrame.minY)
        // Persistent container: it takes clicks only while a question shows (SwiftUI hit-tests views in their removal
        // transition — the first click after answering would otherwise hit the fading scrim, see r6 notes).
        ZStack {
          if let request = prompt.request {
            ZStack {
              Color.black.opacity(0.1)
                .contentShape(Rectangle())
                .onTapGesture { prompt.answer(false) }
              ConfirmationModalView(request: request)
                .withElevation(.high)
            }
            .transition(.opacity)
          }
        }
        .frame(width: cardFrame.width, height: cardFrame.height)
        .clipShape(RoundedRectangle(cornerRadius: fullscreen ? 0 : 8, style: .circular))
        .offset(x: cardFrame.minX, y: cardFrame.minY)
        .allowsHitTesting(prompt.request != nil)
        .animationWrapper(.easeInOut(duration: 0.2), value: prompt.request == nil)
        // Old `ExternalTabWindowView`: toasts over the page while this is the key window (the main window hides its
        // own then), so "Copied link" and co. show where the click was.
        ToastStackView()
          .frame(width: cardFrame.width, height: cardFrame.height, alignment: .bottom)
          .offset(x: cardFrame.minX, y: cardFrame.minY)
          .opacity(window.isKey ? 1 : 0)
          .allowsHitTesting(window.isKey)
          .animationWrapper(.easeInOut(duration: 0.2), value: window.isKey)
      }
      .clipShape(RoundedRectangle(cornerRadius: fullscreen ? 0 : 10, style: .continuous))
      .onChange(of: fullscreen) { _, on in setFullScreen(on) }
    }
    .ignoresSafeArea()
    // The chrome, toasts and lists follow the
    // theme like the main window (a dark theme under a light system drew dark text on the dark toast cards).
    .preferredColorScheme(palette.preferredColorScheme)
    .onAppear { app.refreshDisplayedTabs(immediately: true) }
  }
}

/// Floating window for Document Picture-in-Picture (`documentPictureInPicture.requestWindow()`).
@MainActor
enum PictureInPictureWindowController {
  private static var panels: [BrowserID: NSPanel] = [:]

  static func show(_ browser: any BrowserHandle) {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isFloatingPanel = true
    panel.level = .floating
    // Follows the user across Spaces — except in background test runs, where it stays on the app's own desktop.
    panel.collectionBehavior = E2EBackground.enabled ? [.fullScreenAuxiliary] : [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.title = browser.state.title.isEmpty ? "Picture in Picture" : browser.state.title
    let container = BrowserContainerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    container.autoresizingMask = [.width, .height]
    browser.view.autoresizingMask = [.width, .height]
    panel.contentView = container
    container.show(browser.view, frame: container.bounds)
    browser.setVisible(true)
    if let screen = NSScreen.main {
      panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - 420, y: screen.visibleFrame.minY + 20))
    }
    panel.orderFrontRegardless()
    panels[browser.id] = panel
  }
}
