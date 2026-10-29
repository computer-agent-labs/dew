import AppKit
import Combine
import DewCore
import SwiftUI

// Top-bar tooltips with key-caps. The tooltip is a real `NSPopover` (system chrome and
// arrow, `.applicationDefined`, animates = "Enable animations") anchored on a non-hit-testable view padded 5 pt
// around the control. `.top` / `.topTrailing` tips map to `preferredEdge = .minY` on a non-flipped view, i.e. the
// tip appears BELOW the control with the arrow on top; the sidebar footer's `.bottom` tips
// appear above it (`placement: .above`). Show delay 0.3 s (1.5 s with "Reduce hints"); hidden while a modal is up.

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
  static let toggleMainPagePopOut = ["option", "o"]
}

extension View {
  /// Old `addToolTip(hovering:reverseToolTips:tipPosition:tooltips:)`.
  /// - Parameters:
  ///   - externalHover: hover reported by an AppKit overlay covering the control (replaces SwiftUI hover tracking).
  ///   - showWhen: extra gate replacing the hover state for showing (the title pill shows its tip only while one of
  ///     its hover zones is hovered; its own hover still drives the delay).
  ///   - placement: below the control (top bar), above it (sidebar footer), or above it with no room there on the left
  ///     (Peek's buttons: the column's top is by the window's).
  ///   - overModals: shown while a modal is up (a control of the modal's own: Peek's buttons).
  func topBarToolTip(_ tooltips: [TopBarToolTip], reversed: Bool = false, externalHover: Bool? = nil, showWhen: Bool? = nil,
                     placement: TopBarToolTipPlacement = .below, overModals: Bool = false) -> some View {
    modifier(TopBarToolTipModifier(tooltips: reversed ? tooltips.reversed() : tooltips, externalHover: externalHover, showWhen: showWhen,
                                   placement: placement, overModals: overModals))
  }
}

/// Side of the control the tooltip appears on.
enum TopBarToolTipPlacement {
  case below, above, aboveElseLeading

  /// `NSPopover` edge on the (non-flipped) anchor view.
  var preferredEdge: NSRectEdge { self == .below ? .minY : .maxY }
  /// The edge it goes to when the screen has no room above: the popover would flip below, over the next control.
  var fallbackEdge: NSRectEdge? { self == .aboveElseLeading ? .minX : nil }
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
                            preferredEdge: placement.preferredEdge, fallbackEdge: placement.fallbackEdge)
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

/// Invisible anchor that owns the `NSPopover`.
private struct TopBarToolTipAnchor: NSViewRepresentable {
  let isPresented: Bool
  let tooltips: [TopBarToolTip]
  let palette: Palette
  let animates: Bool
  let preferredEdge: NSRectEdge
  let fallbackEdge: NSRectEdge?

  func makeNSView(context: Context) -> TopBarPassthroughView { TopBarPassthroughView() }

  func updateNSView(_ view: TopBarPassthroughView, context: Context) {
    let content = AnyView(TopBarToolTipView(tooltips: tooltips).environment(palette))
    context.coordinator.update(anchor: view, isPresented: isPresented, content: content, animates: animates, preferredEdge: preferredEdge,
                               fallbackEdge: fallbackEdge)
  }

  static func dismantleNSView(_ view: TopBarPassthroughView, coordinator: Coordinator) {
    coordinator.close()
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  @MainActor
  final class Coordinator {
    private var popover: NSPopover?
    private var controller: TopBarPopoverController?
    /// Read once more in `deinit` (nonisolated), which only removes it.
    nonisolated(unsafe) private var windowWillClose: NSObjectProtocol?

    deinit {
      if let windowWillClose { NotificationCenter.default.removeObserver(windowWillClose) }
    }

    func update(anchor: NSView, isPresented: Bool, content: AnyView, animates: Bool, preferredEdge: NSRectEdge, fallbackEdge: NSRectEdge? = nil) {
      guard isPresented else {
        close()
        return
      }
      if let controller {
        controller.hosting.rootView = content
        return
      }
      guard let window = anchor.window else { return }
      let controller = TopBarPopoverController(content: content)
      let popover = NSPopover()
      popover.behavior = .applicationDefined
      popover.animates = animates
      popover.contentViewController = controller
      popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: preferredEdge)
      // No room above on the screen: AppKit flipped it below, over the next control. Shown on the fallback side instead,
      // before it's drawn.
      if let fallbackEdge, let tip = controller.view.window,
         tip.frame.midY < window.convertToScreen(anchor.convert(anchor.bounds, to: nil)).midY {
        popover.animates = false
        popover.close()
        popover.animates = animates
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: fallbackEdge)
      }
      self.popover = popover
      self.controller = controller
      // A shown popover keeps its window alive: a mini-window closed by the hovered button (pip.exit, Done) stayed
      // behind as an empty window in Mission Control, and still claimed its page when it was popped out again.
      windowWillClose = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                               queue: nil) { [weak self] _ in
        MainActor.assumeIsolated { self?.close() }
      }
    }

    func close() {
      popover?.close()
      popover = nil
      controller = nil
      if let windowWillClose { NotificationCenter.default.removeObserver(windowWillClose) }
      windowWillClose = nil
    }
  }
}

/// Never hit-testable.
final class TopBarPassthroughView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Hosts the tooltip content unclipped so its oversized background paints the popover arrow too.
private final class TopBarPopoverController: NSViewController {
  let hosting: NSHostingController<AnyView>
  private var widthConstraint: NSLayoutConstraint?
  private var heightConstraint: NSLayoutConstraint?

  init(content: AnyView) {
    hosting = NSHostingController(rootView: content)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func loadView() {
    let container = NSView(frame: .zero)
    container.wantsLayer = true
    container.layer?.masksToBounds = false
    container.clipsToBounds = false
    addChild(hosting)
    let hostedView = hosting.view
    hostedView.wantsLayer = true
    hostedView.layer?.masksToBounds = false
    hostedView.clipsToBounds = false
    hostedView.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(hostedView)
    let width = container.widthAnchor.constraint(equalToConstant: 0)
    let height = container.heightAnchor.constraint(equalToConstant: 0)
    NSLayoutConstraint.activate([
      width, height,
      hostedView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      hostedView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
    ])
    widthConstraint = width
    heightConstraint = height
    view = container
  }

  override func viewWillLayout() {
    let size = hosting.view.intrinsicContentSize
    widthConstraint?.constant = size.width
    heightConstraint?.constant = size.height
    super.viewWillLayout()
  }
}

/// Tooltip body: rows share the widest row's width; padding 10 × 2, min height 35; background = frame colour,
/// expanded outward so the popover body and arrow take the theme colour.
struct TopBarToolTipView: View {
  let tooltips: [TopBarToolTip]
  @Environment(Palette.self) private var palette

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
    .background(palette.background.padding(-80))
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
