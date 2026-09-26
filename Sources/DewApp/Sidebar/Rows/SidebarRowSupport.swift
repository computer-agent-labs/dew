import AppKit
import DewCore
import SwiftUI

// Small ports of the old `Utils/*` view helpers used by the sidebar rows (AnimatedStrikethrough, PulsingModifier,
// RotationTransition.simplePivotY, MiddleClickView, Shimmer, TextFieldThatWorks, KeyboardShortcutView, IconView /
// IconViewPrime, `bindingTab` / `tabRename` button styles). Kept inside the rows folder.

// MARK: - Environment plumbing

extension View {
  /// Rows are hosted outside the main SwiftUI tree (NSTableView cells, drag panels), so the "Enable animations"
  /// preference (`AnimationPolicy`) is re-applied here.
  func sidebarAnimationPolicy(_ app: AppState) -> some View {
    environment(\.animationPolicy, AnimationPolicy(enabled: app.preferences.enableAnimations))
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

/// Shared, cross-row transient state: the tab whose ✓ is hovered
/// strikes through its children's titles too. Injected through an environment default so no core change is needed.
@MainActor
@Observable
final class TabRowSharedState {
  /// The tab whose "Mark as done" button is hovered.
  var hoveringDoneTabID: UUID?
  nonisolated init() {}
}

private struct TabRowSharedStateKey: EnvironmentKey {
  static let defaultValue: TabRowSharedState = TabRowSharedState()
}

extension EnvironmentValues {
  var tabRowSharedState: TabRowSharedState {
    get { self[TabRowSharedStateKey.self] }
    set { self[TabRowSharedStateKey.self] = newValue }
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
        .animationWrapper(.spring(response: intensity == .mega ? 2 : 1, dampingFraction: 0), value: isActive)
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
    return .asymmetric(insertion: insertion.animation(.easeIn(duration: time).delay(time)), removal: removal.animation(.easeOut(duration: time)))
  }

  /// Old `maskedScale(x:y:anchor:)`: scale inside a clip, from `anchor`.
  static func maskedScaleY(anchor: UnitPoint) -> AnyTransition {
    .modifier(active: MaskedScaleY(scale: 0.0001, anchor: anchor), identity: MaskedScaleY(scale: 1, anchor: anchor))
  }
}

struct MaskedScaleY: ViewModifier {
  let scale: CGFloat
  let anchor: UnitPoint
  func body(content: Content) -> some View {
    content.scaleEffect(x: 1, y: max(scale, 0.0001), anchor: anchor).clipped()
  }
}

// MARK: - Shimmer (rename nudge)

private struct Shimmer: ViewModifier {
  let active: Bool
  let animation: Animation
  @State private var moved = false
  private let band: CGFloat = 0.3

  func body(content: Content) -> some View {
    if active {
      content
        .mask(
          LinearGradient(colors: [.black.opacity(0.3), .black, .black.opacity(0.3)],
                         startPoint: UnitPoint(x: moved ? 1 : -band, y: moved ? 1 : -band),
                         endPoint: UnitPoint(x: moved ? 1 + band : 0, y: moved ? 1 + band : 0))
            .animation(animation, value: moved)
        )
        .onAppear { moved = true }
    } else {
      content
    }
  }
}

extension View {
  func shimmering(active: Bool, animation: Animation) -> some View {
    modifier(Shimmer(active: active, animation: animation))
  }
}

// MARK: - Button styles

/// `ButtonStyles.BindingTab`: the tab-action icon look with an externally observed hover flag.
struct TabBindingButtonStyle: ButtonStyle {
  @Binding var hovering: Bool
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.tabActionStyle(.icon, hovering: $hovering)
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
  var onSubmit: () -> Void
  var onCancel: (() -> Void)?
  var onResign: (() -> Void)?

  func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

  func makeNSView(context: Context) -> SidebarNSTextField {
    let field = SidebarNSTextField(fieldFont: font, autoFocus: autoFocus, accent: accent)
    field.drawsBackground = false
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
  private weak var lastWindow: NSWindow?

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

  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    if let editor = currentEditor() as? NSTextView {
      editor.insertionPointColor = accent
      editor.selectedTextAttributes[.backgroundColor] = accent.withAlphaComponent(0.3)
    }
    return result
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

/// Resolves an icon string: a single emoji renders as text, a single letter/digit becomes
/// `<x>.circle.fill`, a valid SF Symbol name renders as the symbol, anything else falls back to `circle.dashed`.
enum SidebarGlyph: Equatable {
  case emoji(String)
  case symbol(String)

  static func resolve(_ icon: String) -> SidebarGlyph {
    if icon.isSingleEmoji { return .emoji(icon) }
    if icon.count == 1, let c = icon.first, c.isLetter || c.isNumber { return .symbol("\(c.lowercased()).circle.fill") }
    if !icon.isEmpty, NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil { return .symbol(icon) }
    return .symbol("circle.dashed")
  }

  var isSymbol: Bool { if case .symbol = self { return true } else { return false } }
}

struct SidebarGlyphView: View {
  let icon: String
  var color: Color?

  var body: some View {
    switch SidebarGlyph.resolve(icon) {
    case .emoji(let e):
      Text(e)
    case .symbol(let name):
      Image(systemName: name)
        .applyingIf(color != nil) { $0.foregroundStyle(color ?? .primary) }
    }
  }
}

/// `IconViewPrime` for workspace icons (emoji / SF Symbol / "<letter>.circle.fill" / image URL / site favicon).
struct SidebarIconView: View {
  let icon: WorkspaceIcon
  var color: Color?
  var font: Font?
  var size: CGFloat = 40
  var ignoreSizeForIcons = false
  @Environment(\.faviconLoader) private var loader

  var body: some View {
    switch icon {
    case .symbolOrEmoji(let s):
      glyph(s)
    case .image(let url, let fallback):
      remote(url, fallback: fallback)
    case .favicon(let site, let fallback):
      if let url = FaviconLoader.faviconURL(forSite: site) { remote(url, fallback: fallback) } else { glyph(fallback) }
    }
  }

  @ViewBuilder
  private func remote(_ url: URL, fallback: String) -> some View {
    if let image = loader.entry(for: url).image {
      Image(nsImage: image)
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: size, height: size)
    } else {
      glyph(fallback)
    }
  }

  private func glyph(_ s: String) -> some View {
    SidebarGlyphView(icon: s, color: color)
      .applyingIf(font != nil) { $0.font(font) }
      .applyingIf(!ignoreSizeForIcons) { $0.aspectRatio(contentMode: .fit).frame(width: size, height: size) }
  }
}

extension WorkspaceIcon {
  /// `ModalDataIcon.isIconLike`: emoji / SF Symbols (no rounding) vs images (radius 5).
  var isIconLike: Bool {
    if case .symbolOrEmoji = self { return true }
    return false
  }
}

// MARK: - Window appearance for floating panels

/// Applies the palette's colour scheme to the hosting window (drag preview panel lives outside the main window).
struct WindowAppearanceSetter: NSViewRepresentable {
  let scheme: ColorScheme?
  func makeNSView(context: Context) -> NSView { NSView() }
  func updateNSView(_ view: NSView, context: Context) {
    let appearance: NSAppearance? = scheme.map { $0 == .dark ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua) } ?? nil
    DispatchQueue.main.async { [weak view] in
      MainActor.assumeIsolated { view?.window?.appearance = appearance }
    }
  }
}
