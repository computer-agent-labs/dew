import AppKit
import Combine
import DewCore
import SwiftUI

// Tooltips and key caps. An `NSPopover` no longer fits them: macOS 26+ draws
// popovers with near-pill
// corners and a soft tip that only joins a flat edge, so a 35 pt side tooltip wobbled and a tip pushed to a corner
// became a blob. The bubble is now our own click-through child window: the update card's continuous corners and
// a soft tip on the flat part of the edge facing the control (a 35 pt tooltip beside its control just fits one);
// when the screen edge pushes the tip off that part, the corner itself becomes the tip (the side edge runs straight to
// the point).
// Old `.top` tips appear below the control, `.bottom` above, `.leading` on its trailing side (flipping when there's no
// room); Peek's buttons' above, or on their left with no room above. Show delay 0.3 s (1.5 s with "Reduce hints");
// hidden while a modal is up, except over a modal's own controls (`overModals`).


/// One tooltip row.
struct TopBarToolTip: Identifiable, Equatable {
  var title: String
  /// SF Symbol shown before the title (20 pt slot).
  var icon: String?
  /// Key-cap strings in display order (`["command", "arrow.left"]`, `["shift", "["]`, `["space"]` …).
  var shortcut: [String]

  init(_ title: String, icon: String? = nil, shortcut: [String] = []) {
    self.title = title
    self.icon = icon
    self.shortcut = shortcut
  }

  var id: String { title + "." + shortcut.joined(separator: ".") }

  /// Key caps are accent (primary) unless the combo contains shift or → (accentAlt).
  var keyCapStyle: TopBarKeyCap.Style {
    shortcut.contains("shift") || shortcut.contains("arrow.right") ? .secondary : .primary
  }
}

/// Default shortcuts of the commands the top bar advertises (the default mapping,
/// rendered through `Shortcut.strings`: modifiers in shift/command/control/option order, then the key).
enum TopBarShortcut {
  static let toggleLeftPanel = ["command", "arrow.left"]
  static let toggleRightPanel = ["command", "arrow.right"]
  static let lazySearch = ["space"]
  static let goBack = ["["]
  static let goForward = ["]"]
  static let goBackInSide = ["shift", "["]
  static let goForwardInSide = ["shift", "]"]
  static let focusMode = ["f"]
  static let toggleAssistant = ["a"]
  static let editMainPageLink = ["option", "space"]
  static let editSidePageLink = ["shift", "option", "space"]
  static let copyLinkMainPage = ["l"]
  static let copyLinkSidePage = ["shift", "l"]
  static let reloadPage = ["command", "r"]
  static let summarizeMainPage = ["s"]
  static let summarizeSidePage = ["shift", "s"]
  static let toggleTagsManager = ["option", "t"]
  static let togglePipMainPage = ["o"]
  static let togglePipSidePage = ["shift", "o"]
  static let doneMainPage = ["d"]
  static let doneSidePage = ["shift", "d"]
  static let toggleMainPagePopOut = ["option", "o"]
  static let toggleSidePagePopOut = ["shift", "option", "o"]
  static let goBackToMainLockedURL = ["control", "r"]
  static let goBackToSideLockedURL = ["shift", "control", "r"]
  static let newPage = ["command", "t"]
  static let newPageInSide = ["shift", "command", "t"]
  static let createWorkspace = ["command", "n"]
  static let favoriteExtensionsLauncher = ["e"]
}

extension View {
  /// Old `addToolTip(hovering:reverseToolTips:tipPosition:tooltips:)`.
  /// - Parameters:
  ///   - externalHover: hover reported by an AppKit overlay covering the control (replaces SwiftUI hover tracking).
  ///   - showWhen: extra gate replacing the hover state for showing (the title pill shows its tip only while one of
  ///     its hover zones is hovered; its own hover still drives the delay).
  ///   - placement: below the control (top bar), above it (the update card), beside it (sidebar rows), or above it with
  ///     no room there on the left (Peek's buttons: the column's top is by the window's).
  ///   - overModals: shown while a modal is up (a control of the modal's own: Peek's buttons).
  func topBarToolTip(_ tooltips: [TopBarToolTip], reversed: Bool = false, externalHover: Bool? = nil, showWhen: Bool? = nil,
                     placement: TopBarToolTipPlacement = .below, overModals: Bool = false) -> some View {
    modifier(TopBarToolTipModifier(tooltips: reversed ? tooltips.reversed() : tooltips, externalHover: externalHover, showWhen: showWhen,
                                   placement: placement, overModals: overModals))
  }
}

/// Side of the control the tooltip appears on.
enum TopBarToolTipPlacement {
  case below, above
  /// Beside the control, on its trailing side.
  case trailing
  /// Above the control; on its leading side when the screen has no room above (below would cover the next control).
  case aboveElseLeading
}

private struct TopBarToolTipModifier: ViewModifier {
  @Environment(AppState.self) private var app
  /// In the sidebar: it hid (past the window's edge) under a still pointer, so no hover change closes the tip.
  @Environment(\.sidebarShown) private var sidebarShown
  let tooltips: [TopBarToolTip]
  let externalHover: Bool?
  let showWhen: Bool?
  let placement: TopBarToolTipPlacement
  let overModals: Bool

  @State private var hovering = false
  @State private var timeComplete = false
  @State private var delayTask: Task<Void, Never>?

  func body(content: Content) -> some View {
    content
      .onHover { inside in
        guard externalHover == nil else { return }
        hoverChanged(inside)
      }
      .onChange(of: externalHover) { _, inside in
        if let inside { hoverChanged(inside) }
      }
      .padding(5)
      .overlay(
        TopBarToolTipAnchor(isPresented: shouldShow, tooltips: tooltips, palette: app.palette, animates: app.preferences.enableAnimations,
                            placement: placement)
          .allowsHitTesting(false)
      )
      .padding(-5)
      .onDisappear {
        delayTask?.cancel()
        delayTask = nil
      }
      // Another app came forward under a still pointer: no exit comes, and the tip stayed up over that app
      // (next to ⌥⌘N's bar).
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in hoverChanged(false) }
  }

  private var shouldShow: Bool {
    (showWhen ?? hovering) && timeComplete && !tooltips.isEmpty && (overModals || app.modals.current == nil) && sidebarShown
      // A tile dragged from under the pointer sends no hover change: the tip would ride along beside the ghost.
      && !app.sidebar.isDragging
      // ⌥⌘N's bar floats over another app: no Dew tip shows with it.
      && app.commandSystem?.env.modals.modal?.isQuickSearch != true
  }

  private func hoverChanged(_ inside: Bool) {
    let inside = inside && !app.sidebar.isDragging
    timeComplete = false
    hovering = inside
    delayTask?.cancel()
    delayTask = nil
    guard inside else { return }
    let delay: Duration = app.preferences.reduceHints ? .milliseconds(1500) : .milliseconds(300)
    delayTask = Task { @MainActor in
      do { try await Task.sleep(for: delay) } catch { return }
      timeComplete = true
    }
  }
}

/// Invisible anchor (padded 5 pt around the control) that owns the bubble window.
private struct TopBarToolTipAnchor: NSViewRepresentable {
  let isPresented: Bool
  let tooltips: [TopBarToolTip]
  let palette: Palette
  let animates: Bool
  let placement: TopBarToolTipPlacement

  func makeNSView(context: Context) -> TopBarPassthroughView { TopBarPassthroughView() }

  func updateNSView(_ view: TopBarPassthroughView, context: Context) {
    context.coordinator.update(anchor: view, isPresented: isPresented, tooltips: tooltips, palette: palette, animates: animates,
                               placement: placement)
  }

  static func dismantleNSView(_ view: TopBarPassthroughView, coordinator: Coordinator) {
    coordinator.close(animated: false)
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  @MainActor
  final class Coordinator {
    private var window: TopBarToolTipWindow?
    private var hosting: NSHostingView<AnyView>?
    /// Sizes the bubble's body before it is placed.
    private lazy var measure = NSHostingView(rootView: AnyView(EmptyView()))
    private var shown: (tooltips: [TopBarToolTip], layout: TopBarToolTipLayout)?
    /// Read once more in `deinit` (nonisolated), which only removes it.
    nonisolated(unsafe) private var windowWillClose: NSObjectProtocol?

    deinit {
      if let windowWillClose { NotificationCenter.default.removeObserver(windowWillClose) }
    }

    func update(anchor: NSView, isPresented: Bool, tooltips: [TopBarToolTip], palette: Palette, animates: Bool,
                placement: TopBarToolTipPlacement) {
      guard isPresented else {
        close(animated: animates)
        return
      }
      guard let parent = anchor.window, let screen = parent.screen ?? NSScreen.main else { return }
      measure.rootView = AnyView(TopBarToolTipView(tooltips: tooltips).environment(palette))
      let anchorOnScreen = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
      let layout = TopBarToolTipLayout.place(body: measure.fittingSize, anchor: anchorOnScreen, screen: screen.visibleFrame,
                                             placement: placement)
      if let shown, shown.tooltips == tooltips, shown.layout == layout, window != nil { return }
      shown = (tooltips, layout)

      let isNew = window == nil
      let window = self.window ?? TopBarToolTipWindow()
      let hosting = self.hosting ?? NSHostingView(rootView: AnyView(EmptyView()))
      hosting.rootView = AnyView(TopBarToolTipBubble(tooltips: tooltips, layout: layout).environment(palette))
      // The bubble takes the frame's colour, so its text follows the frame's scheme, not the control's (the top bar
      // turns light under a light page while a dark frame stays dark).
      window.appearance = NSAppearance(named: palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
      window.show(layout)
      if isNew {
        hosting.sizingOptions = []
        window.contentView = hosting
        window.level = parent.level
        window.alphaValue = animates ? 0 : 1
        parent.addChildWindow(window, ordered: .above)
        self.window = window
        self.hosting = hosting
        // A shown tooltip keeps its window alive: a mini-window closed by the hovered button (pip.exit, Done) stayed
        // behind as an empty window in Mission Control, and still claimed its page when it was popped out again.
        windowWillClose = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: parent,
                                                                 queue: nil) { [weak self] _ in
          MainActor.assumeIsolated { self?.close(animated: false) }
        }
      }
      window.displayIfNeeded()
      // The shadow follows the drawn bubble, which SwiftUI may finish drawing on the next pass.
      window.invalidateShadow()
      DispatchQueue.main.async { [weak window] in window?.invalidateShadow() }
      if isNew, animates {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0.12
          window.animator().alphaValue = 1
        }
      }
    }

    func close(animated: Bool) {
      if let windowWillClose { NotificationCenter.default.removeObserver(windowWillClose) }
      windowWillClose = nil
      shown = nil
      hosting = nil
      guard let window else { return }
      self.window = nil
      window.parent?.removeChildWindow(window)
      guard animated else {
        window.orderOut(nil)
        return
      }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.1
        window.animator().alphaValue = 0
      }
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(120))
        window.orderOut(nil)
      }
    }
  }
}

/// Never hit-testable.
final class TopBarPassthroughView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The tooltip's own window: borderless, see-through, never key, clicks go through to what's under it.
final class TopBarToolTipWindow: NSPanel {
  /// Where it is and how its tip is drawn (read by the E2E tests).
  private(set) var layout: TopBarToolTipLayout?

  func show(_ layout: TopBarToolTipLayout) {
    self.layout = layout
    setFrame(layout.frame, display: false)
  }

  init() {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    ignoresMouseEvents = true
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    animationBehavior = .none
    collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// Bubble measurements: the update card's corners (a page row's), the macOS 14 popover tip.
enum TopBarToolTipMetrics {
  static let cornerRadius = Metrics.tabRowCornerRadius
  /// A continuous corner has bent less than half a point this far from the corner (its curve starts at 1.53 radii but
  /// barely leaves the edge before 0.8), so a tip's foot can stand there: a 35 pt side fits one.
  static var cornerFlat: CGFloat { cornerRadius * 0.8 }
  /// From the body's edge to the tip's point.
  static let tipLength: CGFloat = 7
  /// Half the tip's base, its soft feet included.
  static let tipHalfWidth: CGFloat = 9
  /// Along the edge, from where a corner tail leaves it to the corner (past the corner's curve).
  static let tailLength: CGFloat = 22
  /// Room around the bubble for its outline.
  static let outline: CGFloat = 1
  /// Closest the bubble comes to the screen's edge.
  static let screenMargin: CGFloat = 4
}

/// Where the tip sits on the bubble's edge facing the control.
enum TopBarToolTipTip: Equatable {
  /// Soft tip at this distance from the edge's start (its left, or its top).
  case centered(CGFloat)
  /// The corner at the edge's end (right / bottom) or start becomes the point.
  case corner(atEnd: Bool)
}

/// The bubble's window frame and its tip, for a body of a given size next to an anchor (all in screen points).
struct TopBarToolTipLayout: Equatable {
  /// Window frame, outline room included.
  var frame: CGRect
  /// The bubble's edge facing the control.
  var side: Edge
  var tip: TopBarToolTipTip

  static func place(body: CGSize, anchor a: CGRect, screen s: CGRect, placement: TopBarToolTipPlacement) -> Self {
    let m = TopBarToolTipMetrics.self
    let margin = m.screenMargin, length = m.tipLength
    // A soft tip needs the flat part of the edge on both sides of its point; off it, the nearer corner is the tip.
    func tipAt(_ offset: CGFloat, along edge: CGFloat) -> TopBarToolTipTip {
      let fits = offset >= m.cornerFlat + m.tipHalfWidth && offset <= edge - m.cornerFlat - m.tipHalfWidth
      return fits ? .centered(offset) : .corner(atEnd: offset > edge / 2)
    }
    let bubble: CGRect, side: Edge, tip: TopBarToolTipTip
    let fitsBelow = a.minY - length - body.height >= s.minY + margin
    let fitsAbove = a.maxY + length + body.height <= s.maxY - margin
    if placement != .trailing && (placement != .aboveElseLeading || fitsAbove) {
      let below = placement == .below ? fitsBelow || !fitsAbove : !(fitsAbove || !fitsBelow)
      let x = max(min(a.midX - body.width / 2, s.maxX - margin - body.width), s.minX + margin)
      tip = tipAt(a.midX - x, along: body.width)
      bubble = CGRect(x: x, y: below ? a.minY - length - body.height : a.maxY, width: body.width, height: body.height + length)
      side = below ? .top : .bottom
    } else {
      let fitsTrailing = a.maxX + length + body.width <= s.maxX - margin
      let fitsLeading = a.minX - length - body.width >= s.minX + margin
      let trailing = placement == .trailing ? fitsTrailing || !fitsLeading : fitsTrailing && !fitsLeading
      let y = max(min(a.midY - body.height / 2, s.maxY - margin - body.height), s.minY + margin)
      tip = tipAt(y + body.height - a.midY, along: body.height)
      bubble = CGRect(x: trailing ? a.maxX : a.minX - body.width - length, y: y, width: body.width + length, height: body.height)
      side = trailing ? .leading : .trailing
    }
    return .init(frame: bubble.insetBy(dx: -m.outline, dy: -m.outline), side: side, tip: tip)
  }
}

/// Bubble outline: the update card's and toasts' continuous rounded rectangle, with the tip merged into the edge facing
/// the control (a soft tip whose feet curve into the edge), or the corner squared off into a tail.
struct TopBarToolTipShape: Shape {
  let side: Edge
  let tip: TopBarToolTipTip

  func path(in rect: CGRect) -> Path {
    let m = TopBarToolTipMetrics.self
    let along = side == .top || side == .bottom ? rect.width : rect.height
    // Drawn as if the tip were on top (`u` along the edge, `v` down from the point), then mapped onto `side`.
    func p(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
      switch side {
      case .top: CGPoint(x: rect.minX + u, y: rect.minY + v)
      case .bottom: CGPoint(x: rect.minX + u, y: rect.maxY - v)
      case .leading: CGPoint(x: rect.minX + v, y: rect.minY + u)
      case .trailing: CGPoint(x: rect.maxX - v, y: rect.minY + u)
      }
    }
    let t = m.tipLength
    let body: CGRect = switch side {
    case .top: CGRect(x: rect.minX, y: rect.minY + t, width: rect.width, height: rect.height - t)
    case .bottom: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - t)
    case .leading: CGRect(x: rect.minX + t, y: rect.minY, width: rect.width - t, height: rect.height)
    case .trailing: CGRect(x: rect.minX, y: rect.minY, width: rect.width - t, height: rect.height)
    }
    let path = Path(roundedRect: body, cornerRadius: m.cornerRadius, style: .continuous)
    // The tip reaches 2 pt into the body so the two merge without a seam.
    var extra = Path()
    switch tip {
    case .centered(let c):
      let hw = m.tipHalfWidth
      extra.move(to: p(c - hw, t + 2))
      extra.addLine(to: p(c - hw, t))
      extra.addCurve(to: p(c, 0), control1: p(c - hw * 0.5, t), control2: p(c - hw * 0.35, 0))
      extra.addCurve(to: p(c + hw, t), control1: p(c + hw * 0.35, 0), control2: p(c + hw * 0.5, t))
      extra.addLine(to: p(c + hw, t + 2))
    case .corner(let atEnd):
      // Squares the corner off (past where it starts to bend) and runs the side edge straight up to the point.
      let u = { (x: CGFloat) in atEnd ? along - x : x }
      let tail = m.tailLength, square = m.cornerRadius * 2
      extra.move(to: p(u(tail), t))
      extra.addCurve(to: p(u(0), 0), control1: p(u(tail * 0.45), t), control2: p(u(1.5), t * 0.4))
      extra.addLine(to: p(u(0), t + square))
      extra.addLine(to: p(u(tail), t + square))
    }
    extra.closeSubpath()
    return path.union(extra)
  }
}

/// The tooltip body inside its bubble.
private struct TopBarToolTipBubble: View {
  let tooltips: [TopBarToolTip]
  let layout: TopBarToolTipLayout
  @Environment(Palette.self) private var palette

  var body: some View {
    let shape = TopBarToolTipShape(side: layout.side, tip: layout.tip)
    TopBarToolTipView(tooltips: tooltips)
      .padding(Edge.Set(layout.side), TopBarToolTipMetrics.tipLength)
      .background(shape.fill(palette.background))
      .overlay(shape.stroke(Color.primary.opacity(0.12), lineWidth: 1))
      .padding(TopBarToolTipMetrics.outline)
      .environment(\.colorScheme, palette.resolvedColorScheme)
  }
}

/// Tooltip body: rows share the widest row's width; padding 10 × 2, min height 35; the bubble behind it takes the
/// frame colour.
struct TopBarToolTipView: View {
  let tooltips: [TopBarToolTip]

  var body: some View {
    let showSpacer = tooltips.contains { !$0.shortcut.isEmpty }
    VStack(alignment: .center, spacing: 0) {
      ForEach(tooltips) { tip in
        HStack(spacing: 0) {
          if let icon = tip.icon {
            Image(systemName: icon)
              .foregroundStyle(Color.primary)
              .frame(width: 20)
              .padding(.trailing, 5)
          }
          Text(tip.title)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
            .foregroundStyle(Color.primary)
          if showSpacer {
            Spacer()
          }
          ForEach(Array(tip.shortcut.enumerated()), id: \.offset) { _, key in
            TopBarKeyCap(key: key, size: 20, style: tip.keyCapStyle)
          }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, minHeight: showSpacer ? 26 : nil)
      }
    }
    .fixedSize()
    .padding(.horizontal, 10)
    .padding(.vertical, 2)
    .frame(minHeight: 35)
  }
}

/// Key cap (filled, not highlighted): r3 continuous, height = size, at least square;
/// fill accent (primary) / accentAlt (secondary); glyph in the frame colour.
struct TopBarKeyCap: View {
  enum Style { case primary, secondary }

  let key: String
  var size: CGFloat = 24
  var style: Style = .primary
  @Environment(Palette.self) private var palette

  private enum Kind { case singleCharacter, slash, symbol, specialCharacter }

  private var symbol: String {
    switch key {
    case " ": return "space"
    case "\t": return "tab"
    case "\r": return "return"
    case "function": return "globe"
    case ">": return "chevron.right"
    case "<": return "chevron.left"
    case "→": return "arrow.right"
    case "←": return "arrow.left"
    case "↑": return "arrow.up"
    case "↓": return "arrow.down"
    case "+": return "plus"
    case "-": return "minus"
    case "?": return "questionmark"
    case "!": return "exclamationmark"
    case "$": return "dollarsign"
    case "@": return "at"
    case "click": return "cursorarrow.rays"
    default: return key.lowercased()
    }
  }

  private var kind: Kind {
    let s = symbol
    if [";", "[", "]", ",", "space", "tab", "esc", "shift"].contains(s) { return .specialCharacter }
    if s == "/" { return .slash }
    if s.count == 1 || s.allSatisfy(\.isNumber) { return .singleCharacter }
    return .symbol
  }

  private var fontSize: CGFloat {
    switch kind {
    case .specialCharacter, .symbol: return size * 0.7
    case .singleCharacter, .slash: return size * 0.75
    }
  }

  var body: some View {
    ZStack {
      Image(systemName: "square.fill")
        .foregroundStyle(Color.clear)
        .font(.system(size: size, weight: .regular, design: .monospaced))

      RoundedRectangle(cornerRadius: 3, style: .continuous)
        .padding(.vertical, 1)
        .foregroundStyle(style == .primary ? palette.accent : palette.accentAlt)
        .frame(height: size)
        .frame(maxWidth: .infinity)
        .layoutPriority(-1)

      glyph
        .foregroundStyle(palette.background)
        .lineLimit(1)
        .padding(1)
    }
    .padding(.horizontal, 2)
  }

  @ViewBuilder
  private var glyph: some View {
    switch kind {
    case .singleCharacter:
      Text(symbol.uppercased())
        .font(.system(size: fontSize, weight: .medium, design: .rounded))
        .kerning(-0.75)
    case .slash:
      Image(systemName: "minus")
        .font(.system(size: fontSize, weight: .medium, design: .rounded))
        .rotationEffect(.degrees(120))
    case .symbol:
      Image(systemName: symbol)
        .font(.system(size: fontSize, weight: .bold, design: .rounded))
    case .specialCharacter:
      Text(symbol)
        .font(.system(size: fontSize, weight: .medium, design: .rounded))
        .padding(.bottom, 2)
        .padding(.horizontal, 5)
    }
  }
}
