import AppKit
import os
import DewCore
import SwiftUI

// The "Keep in" ⌄ workspace list of a link's mini-window (M opens it too).
//
// Found (2026-10-28): opening and closing it looked laggy and low-FPS. SwiftUI's `.popover` built a new hosting
// view for every opening, sized it in several passes (its scroll view measuring every workspace's row), then ordered
// the window in — 57 ms of main thread on a profile's 34 workspaces, in the frame NSPopover's time-based open animation
// starts in, so its first frames were lost — and tore it all down on close. Here one NSPopover per mini-window keeps its
// list built (prepared once, after the window appears) at a size known in advance (`WorkspaceListMetrics`): opening
// only orders it in, closing only orders it out. Nothing here counts frames: NSPopover animates by time, at whatever
// rate the screen runs.

/// The list's layout, fixed so the popover's size never has to be asked of SwiftUI. The SwiftUI list it replaces was
/// always 300 × 290, however many rows (measured on a real profile, 2026-10-28: search 28, rows 217, divider 1,
/// footer 24, in a 5 inset with 5 between).
enum WorkspaceListMetrics {
  static let width: CGFloat = 300
  /// Around the whole list (its `.padding`).
  static let inset: CGFloat = 5
  /// Between the search field, the rows, the divider and the footer.
  static let spacing: CGFloat = 5
  static let searchHeight: CGFloat = 28
  static let rowHeight: CGFloat = 32
  /// The rows run this far into the gap above the divider (the old list's `.padding(.bottom, -5)`).
  static let rowsOverlap: CGFloat = 5
  static let dividerHeight: CGFloat = 1
  /// "Remember for <host>" and its switch.
  static let footerHeight: CGFloat = 24
  static let height: CGFloat = 290

  /// The rows' viewport: what the rest leaves (217).
  static var rowsHeight: CGFloat { height - (2 * inset + searchHeight + 3 * spacing - rowsOverlap + dividerHeight + footerHeight) }

  static var contentSize: NSSize { NSSize(width: width, height: height) }
}

/// What one showing of the list starts from; the list's view is kept, so it's reset here instead of rebuilt.
@MainActor
@Observable
final class WorkspaceListSession {
  var query = ""
  var remember = false
  /// Bumped once the list is in its window: the search field takes the keyboard.
  private(set) var focusRequest = 0
  /// Bumped when it's hidden: the next showing starts at the top of the list.
  private(set) var scrollResetRequest = 0

  func requestFocus() { focusRequest &+= 1 }

  /// Done while it's hidden, so the next opening has nothing to redo.
  func didHide() {
    if !query.isEmpty { query = "" }
    if remember { remember = false }
    scrollResetRequest &+= 1
  }
}

/// The ⌄ list of one link's mini-window, owned by its `MiniWindowController` from the window's opening to its closing
/// (rebuilt when the window is rehomed). `MiniWindowState.showWorkspaceList` mirrors whether it shows.
@MainActor
final class MiniWindowWorkspaceList: NSObject, NSPopoverDelegate {
  enum Phase { case hidden, opening, shown, closing }

  private(set) var phase = Phase.hidden
  let session = WorkspaceListSession()

  private weak var tab: BrowserTab?
  private let state: MiniWindowState
  private let app: AppState
  private let popover = DewPopover()
  private var hosting: NSView?
  /// The ⌄ (`WorkspaceListChevronNSView`): the popover points at it.
  private weak var anchor: NSView?
  private var prepareWork: DispatchWorkItem?
  private var disposed = false
  /// ⌄ or M again while it was closing: it shows again once closed.
  private var showAfterClose = false
  /// The mouse-down that closed it (a click outside it — on ⌄ too, which then mustn't reopen it on mouse-up).
  private var closingEvent: (number: Int, timestamp: TimeInterval)?
  private var showInterval: OSSignpostIntervalState?
  private var closeInterval: OSSignpostIntervalState?

  /// E2E: each lifecycle step, as it happens (`UIMiniWindowDropdownPerfTests`).
  var onMark: (@MainActor (String) -> Void)?

  private static let signposter = OSSignposter(subsystem: "com.dewbrowser.macos", category: "MiniWindowWorkspaceList")
  /// After the window shows and its page starts loading, so building the list doesn't add to the window's own opening.
  private static let prepareDelay: TimeInterval = 0.5

  init(tab: BrowserTab, state: MiniWindowState, app: AppState) {
    self.tab = tab
    self.state = state
    self.app = app
    super.init()
    popover.behavior = .transient
    // Always animated, as SwiftUI's popover was whatever "Allow Animations" says: shown or closed without animation, a
    // transient popover that a click closed (E2E, 2026-10-28) left the mini-window deaf to every later click on ⌄.
    popover.animates = true
    popover.delegate = self
  }

  /// The popover's window while it shows (E2E).
  var window: NSWindow? { popover.isShown ? hosting?.window : nil }

  /// Built (`prepareSoon`): showing only orders it in.
  var isPrepared: Bool { hosting != nil }

  func mark(_ step: String) { onMark?(step) }

  // MARK: Building

  func prepareSoon() {
    guard hosting == nil, !disposed, prepareWork == nil else { return }
    let work = DispatchWorkItem { [weak self] in
      self?.prepareWork = nil
      self?.prepare()
    }
    prepareWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.prepareDelay, execute: work)
  }

  /// Builds the list once, laid out at its size outside any window: its views and the visible rows are made here
  /// instead of on the click.
  private func prepare() {
    guard hosting == nil, !disposed, let tab else { return }
    prepareWork?.cancel()
    prepareWork = nil
    let interval = Self.signposter.beginInterval("prepare")
    let size = WorkspaceListMetrics.contentSize
    let root = OpenInWorkspaceListRoot(tab: tab, session: session,
                                       go: { [weak self] workspace, remember in self?.go(workspace, remember: remember) },
                                       cancel: { [weak self] in self?.close() })
      .environment(app)
      .environment(app.palette)
      .environment(\.faviconLoader, FaviconLoader.shared)
      .sidebarAnimationPolicy(app)
    let hosting = NSHostingView(rootView: root)
    // Sized by the popover only: no intrinsic size for AppKit to ask SwiftUI for.
    hosting.sizingOptions = []
    // Unclipped: the list's background reaches past its bounds to paint the popover's arrow and edges in the theme's
    // colour (`popoverFill`; `TopBarPopoverController` too).
    let container = NSView(frame: NSRect(origin: .zero, size: size))
    for view in [container, hosting] as [NSView] {
      view.wantsLayer = true
      view.layer?.masksToBounds = false
      view.clipsToBounds = false
    }
    hosting.frame = container.bounds
    hosting.autoresizingMask = [.width, .height]
    container.addSubview(hosting)
    let controller = NSViewController()
    controller.view = container
    // The controller first: NSPopover takes its size from the controller's view, then from `contentSize`.
    popover.contentViewController = controller
    popover.contentSize = size
    container.layoutSubtreeIfNeeded()
    self.hosting = hosting
    Self.signposter.endInterval("prepare", interval)
    onMark?("prepared")
  }

  // MARK: Showing

  /// ⌄'s keyboard / accessibility press, and M.
  func toggle() {
    switch phase {
    case .hidden: show()
    case .opening, .shown: close()
    case .closing: showAfterClose.toggle()
    }
  }

  func show() {
    guard phase == .hidden, !disposed, let tab, tab.workspace != nil, let anchor, let anchorWindow = anchor.window,
          anchorWindow.isVisible, !anchor.bounds.isEmpty else { return }
    if hosting == nil {
      onMark?("prepareOnDemand")
      prepare()
    }
    phase = .opening
    state.showWorkspaceList = true
    showInterval = Self.signposter.beginInterval("show")
    onMark?("showEntry")
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    onMark?("showReturn")
    guard popover.isShown else {
      // AppKit didn't show it (the anchor left its window meanwhile).
      phase = .hidden
      state.showWorkspaceList = false
      endShowInterval()
      return
    }
    // The search field takes the keyboard now, not at the end of the animation: typing right away isn't lost.
    if NSApp.isActive, let window = hosting?.window, !window.isKeyWindow { window.makeKey() }
    session.requestFocus()
  }

  func close() {
    showAfterClose = false
    guard phase == .opening || phase == .shown else { return }
    onMark?("closeRequest")
    popover.performClose(nil)
  }

  /// A row (or ↩): the popover closes as the page moves; the move doesn't wait for the animation (it may close the
  /// mini-window, which ends the list too).
  private func go(_ workspace: Workspace, remember: Bool) {
    guard let tab, OpenInWorkspaceList.workspaces(for: tab, app: app).contains(where: { $0 === workspace }) else { return }
    close()
    app.effects.openInWorkspace(tab, workspace, remember: remember)
  }

  /// Whether `event` is the mouse-down that closed the list (NSPopover closes a transient popover on a mouse-down
  /// outside it before that event reaches the view under it).
  func wasClosed(by event: NSEvent) -> Bool {
    guard let closingEvent else { return false }
    return closingEvent.number == event.eventNumber && closingEvent.timestamp == event.timestamp
  }

  // MARK: NSPopoverDelegate

  func popoverDidShow(_ notification: Notification) {
    if phase == .opening { phase = .shown }
    endShowInterval()
    onMark?("didShow")
    // The field didn't get the keyboard as the list went in (its window wasn't key yet): now.
    if let window = hosting?.window, !(window.firstResponder is NSText) {
      if NSApp.isActive, !window.isKeyWindow { window.makeKey() }
      session.requestFocus()
    }
  }

  func popoverWillClose(_ notification: Notification) {
    endShowInterval()
    phase = .closing
    if let event = NSApp.currentEvent, [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
      closingEvent = (event.eventNumber, event.timestamp)
    }
    closeInterval = Self.signposter.beginInterval("close")
    onMark?("willClose")
  }

  func popoverDidClose(_ notification: Notification) {
    phase = .hidden
    // Only now: until the list's window has gone, it has the keyboard, and the mini-window keeps its active look.
    state.showWorkspaceList = false
    // Closed from the list itself (Esc, ⌄, a pick that keeps the window): the keyboard goes back to the mini-window. A
    // click on another window keeps it there.
    if !disposed, NSApp.isActive, let mini = anchor?.window, mini.isVisible, !mini.isKeyWindow,
       NSApp.keyWindow == nil || NSApp.keyWindow === hosting?.window {
      mini.makeKey()
    }
    session.didHide()
    if let closeInterval { Self.signposter.endInterval("close", closeInterval) }
    closeInterval = nil
    onMark?("didClose")
    guard showAfterClose, !disposed else { return }
    showAfterClose = false
    // Not from inside AppKit's close.
    DispatchQueue.main.async { [weak self] in self?.show() }
  }

  private func endShowInterval() {
    if let showInterval { Self.signposter.endInterval("show", showInterval) }
    showInterval = nil
  }

  // MARK: Anchor and lifetime

  func attach(anchor view: NSView) { anchor = view }

  /// ⌄ left the header (the header was rebuilt): the list goes with it, at once.
  func detach(anchor view: NSView) {
    guard anchor === view else { return }
    anchor = nil
    closeNow()
  }

  /// The mini-window closes or is rehomed: the list goes for good.
  func dispose() {
    guard !disposed else { return }
    disposed = true
    prepareWork?.cancel()
    prepareWork = nil
    closeNow()
    // Even if AppKit's close callbacks come later (or never, the delegate gone): the window's mirror is cleared.
    phase = .hidden
    state.showWorkspaceList = false
    onMark = nil
    popover.delegate = nil
    popover.contentViewController = nil
    hosting = nil
    anchor = nil
  }

  private func closeNow() {
    showAfterClose = false
    guard popover.isShown else { return }
    popover.animates = false
    popover.close()
    popover.animates = true
  }
}

// MARK: - ⌄

/// The header's ⌄: an AppKit surface takes its clicks (`WorkspaceListChevronNSView`), so a click that closes the open
/// list (NSPopover closes on that mouse-down) doesn't reopen it on mouse-up, as a SwiftUI button would.
struct WorkspaceListChevron: View {
  let list: MiniWindowWorkspaceList
  /// `MiniWindowState.showWorkspaceList`.
  let open: Bool
  /// The header's, for the divider beside it.
  @Binding var hovering: Bool
  @State private var pressed = false
  /// Pressed, or the list opened: the tip stays away until the pointer leaves ⌄ (it stayed up
  /// behind the open list).
  @State private var tipDismissed = false
  @Environment(AppState.self) private var app

  var body: some View {
    Image(systemName: "chevron.down")
      .pressShrink(pressed, scale: MiniWindowActionButtonStyle.pressedScale(.icon))
      .tabActionStyle(.icon, hovering: .constant(hovering || open))
      // Its own width: in the header's fixed-size group the style's flexible 25 pt would shrink to the glyph.
      .frame(width: Metrics.leftIconWidth)
      .overlay(WorkspaceListChevronSurface(list: list, onHover: { hovering = $0 }, onPress: { pressed = $0 }))
      .dewToolTip([DewToolTip("Another workspace", shortcut: app.keycaps(.moveMainPage))], externalHover: hovering,
                  showWhen: hovering && !open && !tipDismissed)
      .onChange(of: pressed) { _, pressed in if pressed { tipDismissed = true } }
      .onChange(of: open, initial: true) { _, open in if open { tipDismissed = true } }
      // Back on ⌄ while the list shows: still dismissed, or closing the list would bring it up under the pointer.
      .onChange(of: hovering) { _, hovering in tipDismissed = hovering && open }
  }
}

private struct WorkspaceListChevronSurface: NSViewRepresentable {
  let list: MiniWindowWorkspaceList
  var onHover: @MainActor (Bool) -> Void
  var onPress: @MainActor (Bool) -> Void

  func makeNSView(context: Context) -> WorkspaceListChevronNSView {
    let view = WorkspaceListChevronNSView()
    // Over the glyph, it hides the glyph's own pointing hand.
    view.pointer = true
    view.list = list
    list.attach(anchor: view)
    return view
  }

  func updateNSView(_ view: WorkspaceListChevronNSView, context: Context) {
    view.onHover = onHover
    view.onPress = onPress
    guard view.list !== list else { return }
    view.list?.detach(anchor: view)
    view.list = list
    list.attach(anchor: view)
  }

  static func dismantleNSView(_ view: WorkspaceListChevronNSView, coordinator: ()) {
    view.setPressed(false, report: false)
    view.list?.detach(anchor: view)
  }
}

final class WorkspaceListChevronNSView: TopBarTrackingNSView {
  weak var list: MiniWindowWorkspaceList?
  /// The list was open (or closing on this very click) when the press began: the click closes it, never reopens it.
  private var pressBeganOpen = false

  override var mouseDownCanMoveWindow: Bool { false }
  /// One click opens it, the mini-window key or not.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {
    guard let list else { return }
    pressBeganOpen = list.phase != .hidden || list.wasClosed(by: event)
    setPressed(true)
  }

  // Pointer action: none — a button
  override func mouseDragged(with event: NSEvent) {
    guard list != nil else { return }
    setPressed(contains(event))
  }

  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    setPressed(false)
    guard let list, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    list.mark("mouseUp")
    if pressBeganOpen { list.close() } else { list.show() }
  }

  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .button }
  override func accessibilityLabel() -> String? { "Another workspace" }
  override func accessibilityPerformPress() -> Bool {
    list?.toggle()
    return true
  }
}

// MARK: - The list

/// The hosted root: the theme's light or dark follows the palette live. The popover itself takes the mini-window's
/// appearance (set from the theme, `MiniWindowRootView.preferredColorScheme`), as SwiftUI's popover did.
private struct OpenInWorkspaceListRoot: View {
  let tab: BrowserTab
  let session: WorkspaceListSession
  let go: (Workspace, Bool) -> Void
  let cancel: () -> Void
  @Environment(Palette.self) private var palette

  var body: some View {
    OpenInWorkspaceList(tab: tab, session: session, go: go, cancel: cancel)
      .preferredColorScheme(palette.resolvedColorScheme)
  }
}

/// Old `OpenInSelectorButton` popover: the page's workspace first ("– default"), then every other one; hovering a row
/// shows "Go" ("Save and Go" with "Remember for <site>" on, which saves a rule "contains <site>": that workspace for the
/// site's links from other apps). Typing filters it; ↩ goes to the first row left (2026-10-28). Laid out at fixed heights
/// (`WorkspaceListMetrics`), the rows lazily.
struct OpenInWorkspaceList: View {
  let tab: BrowserTab
  @Bindable var session: WorkspaceListSession
  let go: (Workspace, Bool) -> Void
  let cancel: () -> Void

  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @FocusState private var queryFocused: Bool

  private typealias M = WorkspaceListMetrics
  private static let topID = "top"

  /// Only workspaces the page can move to (none across the private browsing boundary, `BrowserActions.canMove`), the
  /// page's own first.
  @MainActor
  static func workspaces(for tab: BrowserTab, app: AppState) -> [Workspace] {
    let current = tab.workspace
    return (current.map { [$0] } ?? []) + app.library.workspacesArray.filter { $0 !== current && app.actions.canMove(tab, to: $0) }
  }

  var body: some View {
    let current = tab.workspace
    let all = Self.workspaces(for: tab, app: app)
    let trimmed = session.query.trimmingCharacters(in: .whitespaces)
    let workspaces = trimmed.isEmpty ? all : all.filter { $0.displayTitle.localizedCaseInsensitiveContains(trimmed) }
    VStack(alignment: .leading, spacing: M.spacing) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Workspace…", text: $session.query)
          .textFieldStyle(.plain)
          .focused($queryFocused)
          .onSubmit { if let first = workspaces.first { go(first, session.remember) } }
          .accessibilityIdentifier("miniWindow.openIn.filter")
      }
      .font(.body)
      .padding(.horizontal, 10)
      .frame(height: M.searchHeight)
      ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
          LazyVStack(spacing: 0) {
            Color.clear.frame(height: 0).id(Self.topID)
            ForEach(workspaces) { workspace in
              OpenInWorkspaceRow(workspace: workspace, isDefault: !session.remember && workspace === current, remember: session.remember,
                                 highlighted: !trimmed.isEmpty && workspace === workspaces.first, hiddenCount: session.scrollResetRequest) {
                go(workspace, session.remember)
              }
            }
          }
        }
        .onChange(of: session.scrollResetRequest) { proxy.scrollTo(Self.topID, anchor: .top) }
      }
      .frame(height: M.rowsHeight)
      .padding(.bottom, -M.rowsOverlap)
      Divider()
        .opacity(0.5)
        .padding(.horizontal, 7)
        .frame(height: M.dividerHeight)
      HStack(spacing: 5) {
        Spacer(minLength: 0)
        // What a rule saved here matches: the site the page is on, without "www." (`LinkRule.siteText(for:)`).
        (Text("Remember for ").font(.caption) + Text(LinkRule.siteText(for: tab.url) ?? "this website").font(.caption.weight(.medium)))
          .foregroundStyle(Color.secondary.opacity(0.7))
          .lineLimit(1)
        Toggle("", isOn: $session.remember)
          .toggleStyle(.switch)
          .labelsHidden()
          .scaleEffect(0.6)
          .tint(palette.accent)
          .accessibilityIdentifier("miniWindow.openIn.remember")
      }
      .frame(height: M.footerHeight)
    }
    .padding(M.inset)
    .frame(width: M.width, height: M.height, alignment: .top)
    .onChange(of: session.focusRequest) { queryFocused = true }
    .onExitCommand(perform: cancel)
    .popoverFill(palette.background)
    .accessibilityIdentifier("miniWindow.openIn.popover")
    .e2eFrame("miniWindow.openIn.popover")
  }
}

private struct OpenInWorkspaceRow: View {
  let workspace: Workspace
  let isDefault: Bool
  let remember: Bool
  /// The row ↩ goes to (the first one a typed filter leaves).
  var highlighted = false
  /// `WorkspaceListSession.scrollResetRequest`: ordered out under the pointer, a row gets no hover exit; the next showing
  /// starts without its "Go".
  var hiddenCount = 0
  let go: () -> Void

  @Environment(Palette.self) private var palette
  @State private var hovering = false

  var body: some View {
    Button(action: go) {
      HStack(spacing: 5) {
        OpenInWorkspaceIcon(workspace: workspace, size: 15)
          .frame(width: 18)
        HStack(spacing: 0) {
          Text(workspace.displayTitle)
            .foregroundStyle(isDefault || hovering || highlighted ? Color.primary : Color.secondary)
          if isDefault {
            Text(" – default").foregroundStyle(.secondary)
          }
        }
        .font(.body.weight(.medium))
        .lineLimit(1)
        Spacer(minLength: 0)
        if hovering || highlighted {
          HStack(spacing: 4) {
            Text(remember ? "Save and Go" : "Go")
              .foregroundStyle(palette.accent.opacity(0.8))
              .fontWeight(.medium)
            Image(systemName: "arrow.right")
              .foregroundStyle(palette.accent)
              .font(.body.weight(.medium))
          }
        }
      }
      .padding(.vertical, 8)
      .padding(.horizontal, 10)
      .frame(height: WorkspaceListMetrics.rowHeight)
      .background(palette.accent.opacity(hovering || highlighted ? 0.1 : 0))
      .smoothCornerRadius(6)
      .contentShape(Rectangle())
      // Pointer action: none — the hover look
      .onHover { hovering = $0 }
      .onChange(of: hiddenCount) { hovering = false }
      .frame(minWidth: 200)
    }
    .buttonStyle(.dewPlain)
    .accessibilityIdentifier("miniWindow.openIn.workspace")
    .e2eFrame("miniWindow.openIn.workspace.\(workspace.id.uuidString)")
  }
}

/// A workspace's icon at the header's text size (old: a letter → "<letter>.circle.fill", emoji, SF Symbol; images too).
struct OpenInWorkspaceIcon: View {
  let workspace: Workspace
  let size: CGFloat

  var body: some View {
    let icon = workspace.workspaceIcon
    SidebarIconView(icon: icon, font: .system(size: size), size: icon.isIconLike ? size + 3 : size, imageCornerRadius: 3)
  }
}
