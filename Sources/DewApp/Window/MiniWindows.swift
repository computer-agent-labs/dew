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
    let controller = MiniWindowController(id: id, tab: tab, app: app, index: index, external: external) { [weak self] app in
      guard let self else { return }
      self.controllers[tab.id] = nil
      tab.liveState.miniWindowID = nil
      app.refreshDisplayedTabs(immediately: true)
    }
    controllers[tab.id] = controller
    // What the page was asking in the main window comes along (a page returned with an unanswered question, then
    // popped out again).
    for modal in app.modals.take(for: tab.id) { controller.modals.present(modal, for: tab.id) }
    controller.showWindow(nil)
  }

  /// - Parameter main: the page goes back to the main window: the questions it was asking here show there (else they
  ///   are answered no).
  func close(tabID: UUID, handingPromptsTo main: ModalPresenter? = nil) {
    guard let controller = controllers[tabID] else { return }
    controller.promptsHandOff = main
    controller.close()
  }

  func isOpen(_ tab: BrowserTab) -> Bool { controllers[tab.id] != nil }

  /// Tab shown by `window` when it is a pop-out mini-window.
  func tabID(for window: NSWindow) -> UUID? {
    controllers.first { $0.value.window === window }?.key
  }

  func window(for tabID: UUID) -> NSWindow? { controllers[tabID]?.window }

  /// The question shown over the page of `tabID`'s mini-window, if it is open.
  func prompt(for tabID: UUID) -> MiniWindowPrompt? { controllers[tabID]?.prompt }

  /// What the page of `tabID`'s mini-window asks there (open another app, JS dialogs, permissions, sign-in pop-ups…),
  /// if it is open.
  func modals(for tabID: UUID) -> ModalPresenter? { controllers[tabID]?.modals }

  /// `tabID`'s mini-window is asking something (its keyboard shortcuts stand down, like the main window's for its
  /// modals).
  func isPrompting(_ tabID: UUID) -> Bool { controllers[tabID]?.isPrompting ?? false }

  /// A popup's browser closed (window.close()).
  func dismissPopup(_ popup: any BrowserHandle) {
    for controller in controllers.values { controller.modals.dismissPopup(popup) }
  }

  /// The browser window `old` closed: the mini-windows opened from it belong to `new` now (their page returns there).
  func rehome(from old: AppState, to new: AppState) {
    for controller in controllers.values where controller.app === old { controller.rehome(to: new) }
  }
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
  /// The page's own questions (`AppEffects.modals(for:)`), shown over it like `prompt`.
  let modals = ModalPresenter()
  /// Where the page's unanswered questions go when the window closes (`MiniWindowRegistry.close(tabID:handingPromptsTo:)`).
  var promptsHandOff: ModalPresenter?
  let state: MiniWindowState
  private let onClose: (AppState) -> Void
  /// The browser window's state it was opened from (another one's once that window closed: `rehome`). Held: a closed
  /// window's state lives on while its mini-windows do.
  private(set) var app: AppState

  init(id: UUID, tab: BrowserTab, app: AppState, index: Int, external: Bool, onClose: @escaping (AppState) -> Void) {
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
    window.keyEventFallback = { [weak services = app.services] event in
      guard let monitor = services?.commandSystem?.monitor else { return event }
      return monitor.handleWindowKeyEvent(event)
    }
    super.init(window: window)
    window.delegate = self
    // Like the main window's: a question owns the keys until it is answered, even if Chromium refocuses the page.
    window.acceptsResponder = { [weak self] responder in
      guard let self, self.isPrompting, let view = responder as? NSView, let page = self.pageView else { return true }
      return !view.isDescendant(of: page)
    }
    window.contentView = makeRootView(tab: tab)
    window.center()
    var origin = window.frame.origin
    origin.x += CGFloat(20 * index)
    origin.y -= CGFloat(44 * index)
    window.setFrameOrigin(origin)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func makeRootView(tab: BrowserTab) -> NSView {
    let root = MiniWindowRootView(tab: tab, prompt: prompt, modals: modals, window: state,
                                  setFullScreen: { [weak self] on in
                                    guard let window = self?.window, window.styleMask.contains(.fullScreen) != on else { return }
                                    window.toggleFullScreen(nil)
                                  },
                                  questionDidChange: { [weak self] showing in self?.questionDidChange(showing: showing) })
      .environment(app)
      .environment(app.palette)
      .sidebarAnimationPolicy(app)
    let hosting = NSHostingView(rootView: root)
    hosting.sizingOptions = []
    return hosting
  }

  /// The browser window it was opened from closed: `app` is another window's now (its palette, its questions when the
  /// page returns).
  func rehome(to app: AppState) {
    self.app = app
    guard let tab, let window else { return }
    window.contentView = makeRootView(tab: tab)
  }

  /// "Open subpage?", a question of the page, or a command modal that shows here (`ModalCenter.showingInMiniWindowTabID`).
  var isPrompting: Bool {
    guard prompt.request == nil, modals.current == nil else { return true }
    guard let tab, let commands = app.commandSystem else { return false }
    return CommandModalLayer.showsContent(commands.env.modals, miniWindowTabID: tab.id)
  }

  private var pageView: NSView? { tab.flatMap { app.runtime.browser(for: $0)?.view } }

  /// While a question shows, the page under the scrim gets no hover effects and gives up the keyboard (the main
  /// window: `updateMouseShield`, `modalPresentationDidChange`); afterwards the page takes the keyboard back.
  private func questionDidChange(showing: Bool) {
    guard let tab, let browser = app.runtime.browser(for: tab), let window else { return }
    browser.setIgnoresMouseMoves(showing)
    if showing {
      if let responder = window.firstResponder as? NSView, responder.isDescendant(of: browser.view) { window.makeFirstResponder(nil) }
    } else if window.isKeyWindow, !(window.firstResponder is NSTextView) {
      browser.focusContent()
    }
  }

  /// The native close button (shown in full screen) is the close light: the page goes back to the main window with its
  /// questions (`AppEffects.returnFromMiniWindow`). Done, signing out and quitting close the window directly.
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard let tab else { return true }
    app.effects.returnFromMiniWindow(tab)
    return false
  }

  func windowWillClose(_ notification: Notification) {
    prompt.answer(false)
    settlePagePrompts()
    if let tab {
      app.commandSystem?.env.modals.miniWindowDidClose(tabID: tab.id, pageReturns: promptsHandOff != nil)
      app.runtime.browser(for: tab)?.setIgnoresMouseMoves(false)
    }
    onClose(app)
  }

  /// The page's unanswered questions follow it back to the main window; when it closes instead (Done, signing out,
  /// quitting) they are answered no and its pop-up closes. A "Close pop-up?" asked here is dropped (its buttons act on
  /// this window's questions); the pop-up itself follows the page.
  private func settlePagePrompts() {
    for modal in modals.take() {
      if let promptsHandOff {
        if case .confirmation = modal { continue }
        promptsHandOff.present(modal, for: tab?.id)
      } else if case .popup(let handle, _) = modal {
        app.runtime.closePopup(handle)
      } else {
        ModalPresenter.answerDefault(modal)
      }
    }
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

  var acceptsResponder: ((NSResponder?) -> Bool)?

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    guard acceptsResponder?(responder) != false else { return false }
    return super.makeFirstResponder(responder)
  }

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
  let modals: ModalPresenter
  let window: MiniWindowState
  /// HTML fullscreen in a pop-out: the mini-window goes full screen with the page edge to edge.
  var setFullScreen: (Bool) -> Void = { _ in }
  /// A question came up over the page (true) or the last one went away.
  var questionDidChange: (Bool) -> Void = { _ in }
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  /// "Open subpage?" or a question of the page.
  private var pageQuestionShowing: Bool { prompt.request != nil || modals.current != nil }

  private var commandModalShowing: Bool {
    app.commandSystem.map { CommandModalLayer.showsContent($0.env.modals, miniWindowTabID: tab.id) } ?? false
  }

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
          } else if let modal = modals.current {
            // What the page asks (open another app, JS dialogs, permissions, sign-in pop-ups…) shows here, where the
            // page is, not in the main window.
            ZStack {
              Color.black.opacity(0.1)
                .contentShape(Rectangle())
                .onTapGesture { ModalLayer.backdropTapped(modal, in: modals, app: app) }
              PresentedModalView(modal: modal, presenter: modals, popupSize: popupSize(in: cardFrame.size))
            }
            .transition(.opacity)
          }
        }
        .frame(width: cardFrame.width, height: cardFrame.height)
        .clipShape(RoundedRectangle(cornerRadius: fullscreen ? 0 : 8, style: .circular))
        .offset(x: cardFrame.minX, y: cardFrame.minY)
        .allowsHitTesting(pageQuestionShowing)
        .animationWrapper(.easeInOut(duration: 0.2), value: pageQuestionShowing)
        // Command modals presented while this was the key mini-window (Save password?, credentials, …).
        if let commands = app.commandSystem {
          CommandModalLayer(system: commands, windowSize: cardFrame.size, miniWindowTabID: tab.id)
            .frame(width: cardFrame.width, height: cardFrame.height)
            .clipShape(RoundedRectangle(cornerRadius: fullscreen ? 0 : 8, style: .circular))
            .offset(x: cardFrame.minX, y: cardFrame.minY)
            .allowsHitTesting(commandModalShowing)
        }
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
      .onChange(of: pageQuestionShowing || commandModalShowing) { _, showing in questionDidChange(showing) }
      .onAppear { if pageQuestionShowing || commandModalShowing { questionDidChange(true) } }
    }
    .ignoresSafeArea()
    // The chrome, toasts and lists follow the
    // theme like the main window (a dark theme under a light system drew dark text on the dark toast cards).
    .preferredColorScheme(palette.resolvedColorScheme)
    .onAppear { app.refreshDisplayedTabs(immediately: true) }
  }

  /// The popup modal (548 × 548 in the main window) fits the page card with its action bar.
  private func popupSize(in card: CGSize) -> CGSize {
    CGSize(width: min(Metrics.popupModalSize.width, card.width - 32),
           height: min(Metrics.popupModalSize.height, card.height - 32 - 38))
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
