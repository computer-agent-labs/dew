import AppKit
import DewCore
import SwiftUI

// Small ports of the old `Utils/*` view helpers used by the sidebar rows (AnimatedStrikethrough, PulsingModifier,
// RotationTransition.simplePivotY, MiddleClickView, Shimmer, TextFieldThatWorks, KeyboardShortcutView, IconView /
// IconViewPrime, `bindingTab` / `tabRename` button styles). Kept inside the rows folder.

// MARK: - Environment plumbing

/// "Allow Animations" (`AnimationPolicy`) for a SwiftUI tree, following the preference live (it's read in `body`).
struct AppAnimationPolicy: ViewModifier {
  let app: AppState
  func body(content: Content) -> some View {
    content.environment(\.animationPolicy, AnimationPolicy(enabled: app.preferences.enableAnimations))
  }
}

extension View {
  /// Every SwiftUI root (main window, sidebar table cells, drag panels, mini-windows) applies the "Allow Animations"
  /// preference; it follows changes live.
  func sidebarAnimationPolicy(_ app: AppState) -> some View {
    modifier(AppAnimationPolicy(app: app))
  }

  @ViewBuilder
  func applyingIf<Transformed: View>(_ condition: Bool, _ transform: (Self) -> Transformed) -> some View {
    if condition { transform(self) } else { self }
  }
}

/// Section colour (`TabList.Section.color(forPalette:)`): main → accent, side → accentAlt.
@MainActor
func sidebarSectionColor(_ section: TabListSection, palette: Palette) -> Color {
  switch section {
  case .main: return palette.accent
  case .side: return palette.accentAlt
  }
}

// MARK: - Animated strikethrough (`Utils/AnimatedStrikethrough.swift`)

private struct AnimatedStrikethrough: ViewModifier {
  let visible: Bool
  let color: Color

  func body(content: Content) -> some View {
    ZStack(alignment: .leading) {
      content
        .layoutPriority(1)
        .opacity(visible ? 0.5 : 1)
      RoundedRectangle(cornerRadius: 2)
        .fill(color)
        .frame(height: 2)
        .frame(maxWidth: visible ? nil : 0)
        .offset(y: 1)
    }
    .animationWrapper(.easeInOut(duration: 0.2).delay(visible ? 0.2 : 0), value: visible)
  }
}

extension View {
  func animatedStrikethrough(_ visible: Bool, color: Color = .primary) -> some View {
    modifier(AnimatedStrikethrough(visible: visible, color: color))
  }
}

// MARK: - Pulsing (`Utils/PulsingModifier.swift`)

struct PulsingModifier: ViewModifier {
  enum Intensity: CGFloat { case soft = 1.01, regular = 1.05, strong = 1.1, mega = 1.5 }
  var enabled: Bool
  var intensity: Intensity = .regular
  @State private var isActive = false

  func body(content: Content) -> some View {
    if enabled {
      content
        .rotationEffect(intensity == .strong && isActive ? .degrees(-4) : .degrees(0))
        .scaleEffect(isActive ? intensity.rawValue : 1)
        .onAppear { isActive = true }
        .onDisappear { isActive = false }
        .loopAnimationWrapper(.spring(response: intensity == .mega ? 2 : 1, dampingFraction: 0), value: isActive)
    } else {
      content
    }
  }
}

extension View {
  func pulsing(_ enabled: Bool = true, intensity: PulsingModifier.Intensity = .regular) -> some View {
    modifier(PulsingModifier(enabled: enabled, intensity: intensity))
  }
}

// MARK: - Y-axis card flip (`RotationTransition.simplePivotY`)

private struct PivotYEffect: ViewModifier {
  let angle: Double
  func body(content: Content) -> some View {
    content.rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), anchor: .center, perspective: 0.5)
  }
}

extension AnyTransition {
  /// 0.1 s ease-out rotate away, then 0.1 s ease-in rotate in (perspective 0.5).
  static func simplePivotY(reversed: Bool = false, policy: AnimationPolicy = .enabled) -> AnyTransition {
    let time = 0.1
    let angle = 89.99
    let insertion = AnyTransition.modifier(active: PivotYEffect(angle: reversed ? angle : -angle), identity: PivotYEffect(angle: 0))
    let removal = AnyTransition.modifier(active: PivotYEffect(angle: reversed ? -angle : angle), identity: PivotYEffect(angle: 0))
    guard policy.enabled else { return .identity }
    return .asymmetric(insertion: insertion.animation(Motion.scaled(.easeIn(duration: time).delay(time))),
                       removal: removal.animation(Motion.scaled(.easeOut(duration: time))))
  }
}

// MARK: - Shimmer (rename nudge)

private struct Shimmer: ViewModifier {
  let active: Bool
  let animation: Animation
  /// A repeating sweep keeps its period (`loopAnimationWrapper`); a single sweep plays at the app's length.
  var loop = false
  @State private var moved = false
  private let band: CGFloat = 0.3

  func body(content: Content) -> some View {
    if active {
      content
        .mask(
          LinearGradient(colors: [.black.opacity(0.3), .black, .black.opacity(0.3)],
                         startPoint: UnitPoint(x: moved ? 1 : -band, y: moved ? 1 : -band),
                         endPoint: UnitPoint(x: moved ? 1 + band : 0, y: moved ? 1 + band : 0))
            .modifier(ShimmerAnimation(animation: animation, loop: loop, moved: moved))
        )
        .onAppear { moved = true }
    } else {
      content
    }
  }
}

private struct ShimmerAnimation: ViewModifier {
  let animation: Animation
  let loop: Bool
  let moved: Bool

  func body(content: Content) -> some View {
    if loop {
      content.loopAnimationWrapper(animation, value: moved)
    } else {
      content.animationWrapper(animation, value: moved)
    }
  }
}

extension View {
  /// `loop`: the sweep repeats (its period isn't a move's length: as designed).
  func shimmering(active: Bool, animation: Animation, loop: Bool = false) -> some View {
    modifier(Shimmer(active: active, animation: animation, loop: loop))
  }
}

// MARK: - Button styles

/// `ButtonStyles.BindingTab`: the tab-action icon look with an externally observed hover flag.
struct TabBindingButtonStyle: ButtonStyle {
  @Binding var hovering: Bool
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.tabActionStyle(.icon, hovering: $hovering)
      .dewButtonPointer()
  }
}

extension ButtonStyle where Self == StandardButtonStyle {
  /// `.tabRename(accent)`: accent @30 %, hover @50 %, radius 5, press 0.97, vertical padding 5.
  static func tabRename(_ accent: Color) -> StandardButtonStyle {
    StandardButtonStyle(color: accent.opacity(0.3), hoveredColor: accent.opacity(0.5), radius: 5, scaleAmount: 0.97, scaleStyle: .button,
                        verticalPadding: 5)
  }
}

/// `SaveFromTextFieldIcon` (TabRow.swift): "Save" (accent) / "Cancel" (secondary@0.5) / "Surprise me" (fig) / "Delete" (alertRed).
struct SaveFromTextFieldButton: View {
  let showCancelButton: Bool
  var surpriseMe = false
  var allowDelete = false
  let action: () -> Void
  @Environment(Palette.self) private var palette

  private var info: (title: String, color: Color) {
    if surpriseMe { return ("Surprise me", .dewAgent) }
    if showCancelButton { return allowDelete ? ("Delete", .alertRed) : ("Cancel", Color.secondary.opacity(0.5)) }
    return ("Save", palette.accent)
  }

  var body: some View {
    Button(info.title, action: action)
      .buttonStyle(.tabRename(info.color))
      .frame(maxHeight: .infinity)
  }
}

// MARK: - Full Keyboard Access

/// Whether keyboard navigation is on (System Settings › Keyboard › Keyboard navigation, `AppleKeyboardUIMode`: AppKit's
/// `isFullKeyboardAccessEnabled`, what makes buttons Tab stops), followed live: read again when the system says the
/// keyboard mode changed (and once more on the next turn, after AppKit's own observer of it), and when the app becomes
/// active. A page row's pill is then a keyboard stop, as it always was (`TabRowView.pillButton`). Not the separate
/// Accessibility › Full Keyboard Access, which moves through accessibility elements: the pill stays a `Button` for those.
@MainActor @Observable
final class FullKeyboardAccess {
  static let shared = FullKeyboardAccess()
  private(set) var isOn: Bool
  /// Tests: on or off whatever the system says; nil follows the system.
  @ObservationIgnored var override: Bool? { didSet { refresh() } }
  @ObservationIgnored private var observers: [NSObjectProtocol] = []

  private init() {
    isOn = NSApplication.shared.isFullKeyboardAccessEnabled
    let refresh: @Sendable (Notification) -> Void = { _ in MainActor.assumeIsolated { FullKeyboardAccess.shared.refresh() } }
    let modeChanged: @Sendable (Notification) -> Void = { _ in
      MainActor.assumeIsolated { FullKeyboardAccess.shared.refresh() }
      DispatchQueue.main.async { MainActor.assumeIsolated { FullKeyboardAccess.shared.refresh() } }
    }
    observers.append(DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.KeyboardUIModeDidChange"), object: nil,
                                                                         queue: .main, using: modeChanged))
    observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main,
                                                            using: refresh))
  }

  func refresh() {
    let now = override ?? NSApplication.shared.isFullKeyboardAccessEnabled
    if now != isOn { isOn = now }
  }
}

// MARK: - Middle click (`Utils/MiddleClickView.swift`)

/// Transparent overlay that only claims middle clicks (hit-testing returns nil for every other event), so it never
/// steals left clicks, hovers or drags from the row underneath.
struct MiddleClickView: NSViewRepresentable {
  let action: @MainActor () -> Void

  final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let event = NSApp.currentEvent else { return nil }
      switch event.type {
      case .otherMouseDown, .otherMouseUp, .otherMouseDragged:
        return event.buttonNumber == 2 ? super.hitTest(point) : nil
      default:
        return nil
      }
    }
  }

  @MainActor
  final class Coordinator: NSObject {
    var action: (@MainActor () -> Void)?
    @objc func click(_ sender: Any) { action?() }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> PassthroughView {
    let view = PassthroughView(frame: .zero)
    // Pointer action: page-middle-click
    let recognizer = NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.click(_:)))
    recognizer.buttonMask = 0x4
    view.addGestureRecognizer(recognizer)
    context.coordinator.action = action
    return view
  }

  func updateNSView(_ nsView: PassthroughView, context: Context) {
    context.coordinator.action = action
  }

  /// Fills the offer without an Auto Layout measurement per row.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: PassthroughView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

// MARK: - Text field (`TextFieldThatWorks` + `CustomNSTextField`)

/// Borderless `NSTextField`: accent caret and selection (accent@0.3), auto-focus with select-all, Return → submit,
/// Esc → cancel, focus loss → resign.
struct SidebarTextField: NSViewRepresentable {
  var placeholder: String?
  @Binding var text: String
  var font: NSFont = .systemFont(ofSize: 13)
  var kerning: CGFloat?
  var accent: NSColor = .controlAccentColor
  var autoFocus = true
  /// Without `autoFocus`, take focus only from a click in the field or Tab — not when a popover opening picks its first
  /// key view (which selected the whole text as if renaming).
  var focusOnDemand = false
  var onSubmit: () -> Void
  var onCancel: (() -> Void)?
  var onResign: (() -> Void)?
  /// A rename: a click anywhere outside the field ends it (`onResign`). A click on another sidebar row doesn't take the
  /// keys by itself, so without this the field stayed open.
  var endsOnClickAway = false

  func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

  func makeNSView(context: Context) -> SidebarNSTextField {
    let field = SidebarNSTextField(fieldFont: font, autoFocus: autoFocus, accent: accent)
    field.focusOnDemand = focusOnDemand && !autoFocus
    field.endsOnClickAway = endsOnClickAway
    field.drawsBackground = false
    field.backgroundColor = .clear
    field.isBezeled = false
    field.isBordered = false
    field.focusRingType = .none
    field.usesSingleLineMode = true
    field.lineBreakMode = .byTruncatingTail
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.allowsEditingTextAttributes = kerning != nil
    field.delegate = context.coordinator
    field.placeholderString = placeholder
    apply(text, to: field)
    return field
  }

  func updateNSView(_ field: SidebarNSTextField, context: Context) {
    context.coordinator.parent = self
    field.accent = accent
    if field.placeholderString != placeholder { field.placeholderString = placeholder }
    if field.stringValue != text { apply(text, to: field) }
  }

  private func apply(_ value: String, to field: NSTextField) {
    if let kerning {
      field.attributedStringValue = NSAttributedString(string: value, attributes: [.kern: kerning, .font: font, .foregroundColor: NSColor.labelColor])
    } else {
      field.stringValue = value
    }
  }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: SidebarTextField
    init(parent: SidebarTextField) { self.parent = parent }

    func controlTextDidBeginEditing(_ notification: Notification) {
      (notification.object as? SidebarNSTextField)?.configureEditor()
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      parent.text = field.stringValue
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      parent.onResign?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      switch commandSelector {
      case #selector(NSResponder.insertNewline(_:)):
        textView.selectedRange = NSRange(location: 0, length: (textView.string as NSString).length)
        parent.onSubmit()
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        guard let onCancel = parent.onCancel else { return false }
        onCancel()
        return true
      default:
        return false
      }
    }
  }
}

final class SidebarNSTextField: NSTextField {
  private let fieldFont: NSFont
  private let autoFocus: Bool
  var accent: NSColor
  var focusOnDemand = false
  var endsOnClickAway = false
  private weak var lastWindow: NSWindow?
  private var clickAwayMonitor: Any?

  init(fieldFont: NSFont, autoFocus: Bool, accent: NSColor) {
    self.fieldFont = fieldFont
    self.autoFocus = autoFocus
    self.accent = accent
    super.init(frame: .zero)
    super.font = fieldFont
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var font: NSFont? {
    get { super.font }
    set { super.font = fieldFont }
  }

  override var acceptsFirstResponder: Bool {
    guard focusOnDemand else { return super.acceptsFirstResponder }
    guard let event = NSApp.currentEvent, event.window === window, [.leftMouseDown, .keyDown].contains(event.type) else { return false }
    return super.acceptsFirstResponder
  }

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    configureEditor()
    if result && endsOnClickAway { watchClicksAway() }
    return result
  }

  override func textDidEndEditing(_ notification: Notification) {
    stopWatchingClicks()
    super.textDidEndEditing(notification)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { stopWatchingClicks() }
    super.viewWillMove(toWindow: newWindow)
  }

  /// While editing, a mouse-down outside the field (another row, a button, the page, another window) ends editing
  /// first; the click itself goes on as usual.
  private func watchClicksAway() {
    guard clickAwayMonitor == nil else { return }
    // Pointer action: none — a click outside ends a rename
    clickAwayMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
      nonisolated(unsafe) let e = event
      MainActor.assumeIsolated {
        guard let self, let window = self.window, self.currentEditor() != nil else { self?.stopWatchingClicks(); return }
        let inside = e.window === window && self.bounds.contains(self.convert(e.locationInWindow, from: nil))
        if !inside { window.makeFirstResponder(nil) }
      }
      return event
    }
  }

  private func stopWatchingClicks() {
    if let monitor = clickAwayMonitor { NSEvent.removeMonitor(monitor) }
    clickAwayMonitor = nil
  }

  func configureEditor() {
    if let editor = currentEditor() as? NSTextView {
      // AppKit reuses the window's field editor. Its background must stay transparent too, including when focus
      // arrives by clicking rather than by the rename command; otherwise it paints a dark rectangle over the row.
      editor.drawsBackground = false
      editor.backgroundColor = .clear
      editor.insertionPointColor = accent
      editor.selectedTextAttributes[.backgroundColor] = accent.withAlphaComponent(0.3)
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window !== lastWindow else { return }
    lastWindow = window
    guard autoFocus, window != nil else { return }
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self, let window = self.window else { return }
        window.makeFirstResponder(self)
        self.currentEditor()?.selectedRange = NSRange(location: 0, length: (self.stringValue as NSString).length)
      }
    }
  }
}

// MARK: - Icons (`IconView` + `IconViewPrime`)

/// `IconViewPrime` for workspace icons: resolves the loaded image through the environment's `FaviconLoader`, then
/// draws `WorkspaceIconGlyph` (DewCore).
struct SidebarIconView: View {
  let icon: WorkspaceIcon
  var color: Color?
  var font: Font?
  var size: CGFloat = 40
  var ignoreSizeForIcons = false
  /// Round a loaded image's corners (glyphs are never clipped; see `WorkspaceIconGlyph`).
  var imageCornerRadius: CGFloat?
  /// Scale symbols wider than this down to fit it (slots that clip).
  var maxGlyphWidth: CGFloat?
  @Environment(\.faviconLoader) private var loader

  private var imageURL: URL? {
    switch icon {
    case .symbolOrEmoji: return nil
    case .image(let url, _): return url
    case .favicon(let site, _): return FaviconLoader.faviconURL(forSite: site)
    }
  }

  var body: some View {
    WorkspaceIconGlyph(icon: icon, image: imageURL.flatMap { loader.entry(for: $0).image }, color: color, font: font,
                       size: size, ignoreSizeForIcons: ignoreSizeForIcons, imageCornerRadius: imageCornerRadius,
                       maxGlyphWidth: maxGlyphWidth)
  }
}

/// A workspace icon grayed out while the workspace is always there and empty (Quick; 2026-11-16), a little less
/// while it's the one shown or under the pointer. Grayed, the ⚡️ is a pale gray that vanished on light themes
/// (2026-11-18), so there it's darkened toward the "+" beside it; dark themes keep the pale gray.
private struct GrayedOutWorkspaceIcon: ViewModifier {
  let grayed: Bool
  let emphasized: Bool
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    let light = colorScheme == .light
    content
      .saturation(grayed ? 0 : 1)
      .brightness(grayed && light ? -0.45 : 0)
      .opacity(grayed ? (emphasized ? (light ? 0.8 : 0.7) : (light ? 0.6 : 0.45)) : 1)
  }
}

extension View {
  func grayedOutWorkspaceIcon(_ grayed: Bool, emphasized: Bool) -> some View {
    modifier(GrayedOutWorkspaceIcon(grayed: grayed, emphasized: emphasized))
  }
}

extension WorkspaceIcon {
  /// `ModalDataIcon.isIconLike`: emoji / SF Symbols (no rounding) vs images (radius 5).
  var isIconLike: Bool {
    if case .symbolOrEmoji = self { return true }
    return false
  }
}

// MARK: - A row's ⋯ menu, opened from its whole box

/// Laid over a row's ⋯ (a SwiftUI `Menu` as AppKit's borderless pop-up button, in `tabActionStyle`'s box): a press in
/// the box around the pop-up button opens the same menu, below the box (the pop-up button keeps its own small size
/// whatever box it's in, and a SwiftUI-drawn `.button` menu in a row showed nothing). On the pop-up button itself it
/// lets the press through, so the button opens its own menu and `dew ui click` still lists it. The SwiftUI menu content
/// becomes an `NSMenu` (`NSHostingMenu`) at each press.
struct RowMenuArea<Content: View>: NSViewRepresentable {
  @ViewBuilder let content: () -> Content

  func makeNSView(context: Context) -> RowMenuAreaView { RowMenuAreaView() }

  func updateNSView(_ view: RowMenuAreaView, context: Context) {
    let environment = context.environment
    let content = content
    view.makeMenu = { NSHostingMenu(rootView: content().environment(\.self, environment)) }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: RowMenuAreaView, context: Context) -> CGSize? {
    proposal.replacingUnspecifiedDimensions(by: CGSize(width: Metrics.leftIconWidth, height: Metrics.leftIconWidth))
  }
}

final class RowMenuAreaView: NSView {
  var makeMenu: (() -> NSMenu)?
  override var isFlipped: Bool { true }

  // Not an accessibility element: the pop-up button under it is the ⋯ VoiceOver and the accessibility tree list.
  override func isAccessibilityElement() -> Bool { false }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// Asked while it works out what's under it.
  private var lookingBelow = false

  /// Not over the pop-up button it lies on: that one takes its own clicks. What's under the point is the window's hit
  /// test without this view (SwiftUI keeps its platform views in containers of its own, not side by side).
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !lookingBelow else { return nil }
    guard let hit = super.hitTest(point) else { return nil }
    guard let superview, let window, let root = window.contentView?.superview ?? window.contentView else { return hit }
    lookingBelow = true
    let below = root.hitTest(superview.convert(point, to: nil))
    lookingBelow = false
    var view = below
    while let current = view {
      if current is NSPopUpButton { return nil }
      view = current.superview
    }
    return hit
  }

  // Pointer action: page-menu, folder-menu
  override func mouseDown(with event: NSEvent) { open() }
  // Pointer action: page-menu, folder-menu
  override func rightMouseDown(with event: NSEvent) { open() }

  private func open() {
    guard let menu = makeMenu?() else { return }
    // Under the box, its left edge on the box's (the pop-up button's place).
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY + 2), in: self)
  }

  override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
