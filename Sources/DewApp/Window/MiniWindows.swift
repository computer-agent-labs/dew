import AppKit
import DewCore
import SwiftUI

/// Pop-out "mini-windows": 600×600 default (persisted size, min 400×400), borderless with a
/// 35 pt header over a frosted background, page card inset 8 (r8), whole window masked to r10 continuous,
/// cascaded from the centre by (+20, −44)·index. The tab's browser view moves into the window (no reload).
@MainActor
final class MiniWindowRegistry {
  private var controllers: [UUID: MiniWindowController] = [:]
  static let sizeKey = "popoutInitialFrameSize"

  var tabs: [BrowserTab] { controllers.values.compactMap(\.tab) }

  func open(tab: BrowserTab, app: AppState, index: Int) {
    if let existing = controllers[tab.id] {
      existing.window?.makeKeyAndOrderFront(nil)
      return
    }
    // Mark the tab popped out BEFORE the mini-window renders: the main pane then never re-claims its page view
    // (BrowserHostView only takes a popped-out page when it is the mini-window's).
    let id = UUID()
    tab.liveState.miniWindowID = id
    let controller = MiniWindowController(id: id, tab: tab, app: app, index: index) { [weak self, weak app] in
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
}

@MainActor
final class MiniWindowController: NSWindowController, NSWindowDelegate {
  let id: UUID
  weak var tab: BrowserTab?
  private let onClose: () -> Void
  private unowned let app: AppState

  init(id: UUID, tab: BrowserTab, app: AppState, index: Int, onClose: @escaping () -> Void) {
    self.id = id
    self.tab = tab
    self.app = app
    self.onClose = onClose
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
    window.keyEventFallback = { [weak app] event in app?.commandSystem?.monitor.handleWindowKeyEvent(event) ?? event }
    super.init(window: window)
    window.delegate = self
    let root = MiniWindowRootView(tab: tab, close: { [weak self] in self?.close() },
                                  setFullScreen: { [weak window] on in
                                    guard let window, window.styleMask.contains(.fullScreen) != on else { return }
                                    window.toggleFullScreen(nil)
                                  })
      .environment(app)
      .environment(app.palette)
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

  func windowWillClose(_ notification: Notification) { onClose() }

  /// Leaving window full screen also takes the page out of HTML fullscreen.
  func windowWillExitFullScreen(_ notification: Notification) {
    guard let tab, tab.liveState.isFullscreen else { return }
    app.runtime.browser(for: tab)?.exitFullscreen()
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
  let close: () -> Void
  /// HTML fullscreen in a pop-out: the mini-window goes full screen with the page edge to edge.
  var setFullScreen: (Bool) -> Void = { _ in }
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    GeometryReader { proxy in
      let fullscreen = tab.liveState.isFullscreen
      let cardFrame = fullscreen ? CGRect(origin: .zero, size: proxy.size)
        : CGRect(x: 8, y: 35, width: proxy.size.width - 16, height: proxy.size.height - 35 - 8)
      ZStack(alignment: .topLeading) {
        if fullscreen {
          Color.black
        } else {
          VisualEffectBackground(material: .fullScreenUI, blending: .behindWindow)
          Color.staticBackground.opacity(0.6)
          MiniWindowHeaderView(tab: tab, onClose: close)
            .frame(width: proxy.size.width, height: 35)
        }
        BrowserHostView(tab: tab, runtime: app.runtime, contentFrame: CGRect(origin: .zero, size: cardFrame.size),
                        cornerRadius: fullscreen ? 0 : 8, isMiniWindow: true)
          .frame(width: cardFrame.width, height: cardFrame.height)
          .clipShape(RoundedRectangle(cornerRadius: fullscreen ? 0 : 8, style: .circular))
          .withElevation(fullscreen ? .base : .low)
          .offset(x: cardFrame.minX, y: cardFrame.minY)
      }
      .clipShape(RoundedRectangle(cornerRadius: fullscreen ? 0 : 10, style: .continuous))
      .onChange(of: fullscreen) { _, on in setFullScreen(on) }
    }
    .ignoresSafeArea()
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
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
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
