import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of MainWindowController (MainWindowController.swift): the window's root view and its host. Kept apart
// so the AppKit twin shares the controller and gives its own root (Sources/DewTwin).

extension MainWindowController {
  /// SwiftUI windows host `CommandLayer` (and `WindowDimInCommandLayer`) in a sibling `NSHostingView` beside the root;
  /// the AppKit twin draws its own `KeyDim` inside `TwinRootView` and overrides this to `false`.
  static let usesExternalCommandLayer = true

  /// Warms the SwiftUI card levitation shadow pre-cutout slices off-main before `CefInitialize` so Frame 0 hits warm
  /// caches instead of baking slices synchronously on the main thread (keeps `LaunchPrefetch.swift` SwiftUI-free for the
  /// AppKit twin, which warms its own slices in `MainWindowController+Twin`).
  static func warmLaunchShadowSlices() {
    let windowCornerRadius: CGFloat
    if #available(macOS 26, *) { windowCornerRadius = 16 } else { windowCornerRadius = 10 }
    let cardCornerRadius = ShellGeometry.cardCornerRadius(windowCornerRadius: windowCornerRadius)
    let cardCoverRadius = max(0, cardCornerRadius - ShellGeometry.cardOutlineInset)
    let continuousCorners = WindowCorners.layerCurve == .continuous
    // Default to 2x Retina to avoid DisplayServices / WindowServer Mach IPC (`NSScreen.main`) before `app.run()`.
    let displayScale: CGFloat = 2
    DispatchQueue.global(qos: .userInitiated).async {
      CardLevitationShadow.warmUp(cornerRadius: cardCornerRadius, coverRadius: cardCoverRadius,
                                  continuous: continuousCorners, scale: displayScale)
    }
  }

  /// The window's content: the whole shell (`RootView`) in its root host.
  static func makeRootView(app: AppState, initialSize: CGSize = CGSize(width: 1440, height: 900)) -> NSView {
    // The needs-you cards' own layer, made on demand (`ensureOverlayLayer(.corner)`).
    if makeCornerLayer == nil { makeCornerLayer = { root, anchor, app in NeedsYouCornerLayer.install(root: root, anchor: anchor, app: app) } }
    // Pages' permission cards and agents' boxes go to that layer.
    ModalPresenter.hasCorner = true
    let root = RootView()
      .environment(app)
      .environment(app.palette)
      .environment(app.library)
      .sidebarAnimationPolicy(app)
      .e2eAppearsActive()
    LaunchMarks.mark("root.rootValueMade")
    let hosting = RootHostingView(rootView: root)
    LaunchMarks.mark("root.hostingMade")
    hosting.sizingOptions = []
    return hosting
  }

  /// The toast stack's own layer, beside the root in the window's frame view, made here, outside any SwiftUI update
  /// (`ToastLayer`); nil with `DEW_TOASTS_IN_ROOT=1`.
  static func makeToastLayer(above root: NSView, relativeTo anchor: NSView? = nil, app: AppState) -> ToastHostingView? {
    ToastLayer.install(above: root, relativeTo: anchor, app: app)
  }

  /// The command modals' own layer with the inactive window's dim, beside the root in the window's frame view, under the
  /// toasts' layer, made here, outside any SwiftUI update (`CommandLayer`); nil with `DEW_COMMAND_LAYER_IN_ROOT=1`.
  static func makeCommandLayer(above root: NSView, relativeTo anchor: NSView? = nil, app: AppState) -> NSView? {
    CommandLayer.install(above: root, relativeTo: anchor, app: app)
  }

  /// Peek, the pages' questions and pop-ups in their own layer, beside the root in the window's frame view, under the
  /// command layer, made here, outside any SwiftUI update (`ModalLayer.install`); nil with `DEW_PEEK_IN_ROOT=1`.
  static func makeModalLayer(above root: NSView, relativeTo anchor: NSView? = nil, app: AppState) -> NSView? {
    ModalLayer.install(above: root, relativeTo: anchor, app: app)
  }

  /// Runs `body` with the shell's animations off (a live resize follows the window's edge instead of a spring).
  func withoutShellAnimation(_ body: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, body)
  }
}

/// The window's root SwiftUI host; counts its layout passes for the perf harness (`SidebarCellCounters`).
final class RootHostingView<Content: View>: NSHostingView<Content> {

  override func layout() {
    let launchFirst = LaunchMarks.isOn && !LaunchMarks.rootDone
    if launchFirst { LaunchMarks.mark("root.firstLayoutStart") }
    let t0 = CACurrentMediaTime()
    super.layout()
    let ms = (CACurrentMediaTime() - t0) * 1000
    SidebarCellCounters.rootLayouts += 1
    SidebarCellCounters.rootLayoutMs += ms
    SwitchCost.add("layout.root", ms: ms)
    #if DEW_MAX_GLASS_LAB
    MaxGlassCloseTrace.layout(ms: ms)
    #endif
    if launchFirst { LaunchMarks.rootLaidOut() }
    if ShellPerfCounters.enabled { ShellPerfCounters.touch() }
    let main = window as? MainWindow
    main?.noteRootLayoutToFirstFrame(size: bounds.size, ms: ms)
    main?.noteShellLayout()
  }

  /// While the shell moves, the answer SwiftUI last gave: AppKit asks on every frame (rebuilding the window's drag regions,
  /// for each view in the title-bar strip) and SwiftUI answers by walking the whole focus tree, 10-27 ms a sidebar or
  /// focus-mode toggle on a real profile (shell-perf profile, 2026-11-10). The answer is kept only within a motion
  /// and until the next key press, click or first-responder change (`MainWindow.focusEpoch`), which can change what takes
  /// the keyboard; at rest it asks SwiftUI every time, as before.
  override var acceptsFirstResponder: Bool {
    let main = window as? MainWindow
    if let main, main.isShellMoving, let last = lastAcceptsFirstResponder, last.epoch == main.focusEpoch {
      return last.answer
    }
    let answer = super.acceptsFirstResponder
    lastAcceptsFirstResponder = (answer, main?.focusEpoch ?? 0)
    return answer
  }

  private var lastAcceptsFirstResponder: (answer: Bool, epoch: Int)?

  /// AppKit's question (private, asked of each view in the title-bar strip as it rebuilds the window's drag regions):
  /// what of this view the window server must not move the window from. Unanswered, the whole strip (its top 32 pt) was
  /// the window server's to drag, over every top-bar button, AppKit's back and forward included: a click on Lazy Search
  /// with a normal click's small wobble moved the window a few points while the button acted. So it answers all of it:
  /// the window moves from the top bar's empty space and the window's top margin, whose `TopBarChromeNSView`s drag it and
  /// zoom on a double-click themselves. While the sign-in card shows (`isMovableByWindowBackground`) the strip stays the
  /// window server's, as before.
  @objc(_opaqueRectForWindowMoveWhenInTitlebar) func opaqueRectForWindowMoveWhenInTitlebar() -> NSRect {
    window?.isMovableByWindowBackground == true ? .zero : bounds
  }

  // MARK: Hover under a modal or inside self-tracked areas

  /// A modal is up in this window (`AppState.isAnyModalShowing`: the shell's own, or a command modal in the active
  /// window) and the pointer isn't where a click goes through it (the shown sidebar under a page's question), OR the
  /// pointer is strictly inside an uncovered live web page or AppKit tab list that owns its own tracking areas, and
  /// SwiftUI was told the pointer left. AppKit sends the root's tracking area its moves whatever is drawn
  /// over it, and SwiftUI hit-tests only its own tree, so without this a sidebar or top-bar button under Settings'
  /// backdrop still hovered, and moving the pointer across a web page or tab list walked the entire root SwiftUI tree
  /// on every 60-120 Hz mouse-moved event. Read on each move, not observed: a modal's open or close doesn't update the
  /// root, and a button lit as one opens goes out on the next move. Clicks don't need it: they go to the target layer.
  private var hoverCovered = false

  private func isHoverSuppressed(at windowPoint: NSPoint) -> Bool {
    if isUnderDewModal(at: windowPoint) { return true }
    return RootHoverBypass.enabled && isOverSelfTrackedArea(at: windowPoint)
  }

  /// True when `windowPoint` lies strictly inside an uncovered live web page (`BrowserContainerView`) or sidebar page
  /// list (`TabListContainerView`) that tracks its own hover/cursor, with no SwiftUI window-level or page overlay active.
  private func isOverSelfTrackedArea(at windowPoint: NSPoint) -> Bool {
    guard let window, window.attachedSheet == nil,
          let controller = window.windowController as? MainWindowController else { return false }
    let app = controller.app
    guard !app.showsWelcomeCard, !app.showsThemePicker, !app.buttonEditing.isEditing, !app.isAnyModalShowing,
          !app.missionControlBlur, app.signInIntro == nil,
          !app.sidebar.isDragging, !app.rightPanel.showHover, !app.workspaceRow.isVisible,
          !app.workspaceRow.swipe.isActive, app.workspaceRow.swipe.view?.isCovered != true,
          app.presentationHold == nil,
          !(app.layout.leftPanelFloatingEnabled && app.layout.sidebarVisible),
          !(app.layout.topBarFloating && app.layout.currentShowTopBar),
          !app.layout.showingLeftPanelPopover, !app.layout.showingExtensionPopover, !app.layout.showingTranslatorPopover,
          app.extensions?.popup?.placement != .anchored,
          !(AppState.toastsInRoot && !app.toasts.toasts.isEmpty),
          !(!app.layout.sidebarVisible && (app.sidebar.showWorkspaceNumbers || app.sidebar.flashWorkspaceSwitcher))
    else { return false }

    if Self.point(windowPoint, inUncoveredWebContainer: app.mainBrowserContainer, tab: app.displayedPrimaryTab, app: app, window: window) {
      return true
    }
    if app.rightPanel.showing, PaneToolbarTint.sideShowsPage(app),
       Self.point(windowPoint, inUncoveredWebContainer: app.sideBrowserContainer, tab: app.displayedSecondaryTab, app: app, window: window) {
      return true
    }
    if app.layout.sidebarVisible, let list = app.tabListContainer, list.window === window, !list.isHiddenOrHasHiddenAncestor {
      let insetX = TabListContainerView.bleed + 4
      let rect = list.bounds.insetBy(dx: insetX, dy: 4)
      if rect.width > 0, rect.height > 0, rect.contains(list.convert(windowPoint, from: nil)) {
        return true
      }
    }
    return false
  }

  private static func point(_ windowPoint: NSPoint, inUncoveredWebContainer container: NSView?, tab: BrowserTab?,
                            app: AppState, window: NSWindow) -> Bool {
    guard let container, let tab, container.window === window, !container.isHiddenOrHasHiddenAncestor,
          let page = container.subviews.first, !page.isHidden else { return false }
    let containerRect = container.bounds.insetBy(dx: 8, dy: 8)
    let pageRect = page.bounds.insetBy(dx: 8, dy: 8)
    guard containerRect.width > 0, containerRect.height > 0, pageRect.width > 0, pageRect.height > 0,
          containerRect.contains(container.convert(windowPoint, from: nil)),
          pageRect.contains(page.convert(windowPoint, from: nil)) else { return false }
    let live = tab.liveState
    guard !tab.isNewPage, tab.dewPage == nil, live.startedFirstLoad, live.loadError == nil,
          live.miniWindowID == nil, !live.inFullscreenWindow,
          live.pageReport == nil, live.trouble == nil, !live.isFinding,
          live.comeback == nil, live.currentSlowPage == nil,
          app.passwords?.controller.suggestions[tab.id]?.visible != true,
          app.passwords?.autofill?.controller.suggestions[tab.id]?.visible != true else { return false }
    let presence = AgentPresence.shared
    return presence.marks[tab.id] == nil && presence.questions[tab.id] == nil && presence.pointings(on: tab.id).isEmpty
  }

  private var hoverTrackingArea: NSTrackingArea? {
    trackingAreas.first(where: { $0.owner === self && $0.options.contains(.mouseMoved) })
      ?? trackingAreas.first(where: { $0.owner === self && $0.options.contains(.mouseEnteredAndExited) })
  }

  // Pointer action: none — plumbing: hover stops under a modal or inside self-tracked web/list areas
  override func mouseEntered(with event: NSEvent) {
    guard event.trackingArea === hoverTrackingArea else { return super.mouseEntered(with: event) }
    hoverCovered = isHoverSuppressed(at: event.locationInWindow)
    if !hoverCovered { super.mouseEntered(with: event) }
  }

  // Pointer action: none — plumbing: hover stops under a modal or inside self-tracked web/list areas
  override func mouseMoved(with event: NSEvent) {
    if isHoverSuppressed(at: event.locationInWindow) {
      if !hoverCovered, let exit = ownAreaEvent(.mouseExited, like: event) { super.mouseExited(with: exit) }
      hoverCovered = true
      return
    }
    if hoverCovered {
      hoverCovered = false
      if let entry = ownAreaEvent(.mouseEntered, like: event) { super.mouseEntered(with: entry) }
    }
    super.mouseMoved(with: event)
  }

  // Pointer action: none — plumbing: hover stops under a modal or inside self-tracked web/list areas
  override func mouseExited(with event: NSEvent) {
    guard event.trackingArea === hoverTrackingArea else { return super.mouseExited(with: event) }
    let told = hoverCovered   // SwiftUI already has its exit (or never had the entry)
    hoverCovered = false
    if !told { super.mouseExited(with: event) }
  }

  /// An entry or exit of the root's own tracking area (SwiftUI's) at `event`'s point.
  private func ownAreaEvent(_ type: NSEvent.EventType, like event: NSEvent) -> NSEvent? {
    guard let area = hoverTrackingArea, let window else { return nil }
    return NSEvent.enterExitEvent(with: type, location: event.locationInWindow, modifierFlags: event.modifierFlags,
                                  timestamp: event.timestamp, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                  trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()), userData: nil)
  }
}

/// `DEW_ROOT_HOVER_ALL=1`: keep forwarding every `mouseMoved` inside live web pages and the AppKit tab list through
/// SwiftUI's root/column hover hit-testing (kill switch for self-tracked area bypass).
enum RootHoverBypass {
  static let enabled = ProcessInfo.processInfo.environment["DEW_ROOT_HOVER_ALL"] != "1"
}

extension NSView {
  /// As `isUnderDewModal`, but not at `windowPoint` where a click goes through the shell's modal to the shown sidebar
  /// under a page's question (`ModalLayerHostingView.letsThrough`), with no command modal over it: hover follows the
  /// clicks there.
  func isUnderDewModal(at windowPoint: NSPoint) -> Bool {
    guard let controller = window?.windowController as? MainWindowController, controller.app.isAnyModalShowing else { return false }
    if controller.app.isCommandModalShowing { return true }
    return (controller.modalLayer as? ModalLayerHostingView)?.letsThrough(windowPoint: windowPoint) != true
  }
}
