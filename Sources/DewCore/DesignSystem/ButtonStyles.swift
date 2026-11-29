import SwiftUI

// Reusable button styles. Colours come from parameters or from
// the injected `Palette` (`@Environment(Palette.self)`, optional; brand colours without one).
// Hover uses `.onHover`.

// MARK: - Top bar

/// A 16pt secondary symbol in a ≤35×28 frame,
/// 50% when disabled (the `.disabled` option or a `.disabled(_:)` button), hover scale 1.2 (`interactiveSpring`), clipped r5. Tooltips are the
/// caller's business (`.help` or the app's tooltip view).
public struct TopBarButtonStyle: ButtonStyle {
  public struct DisplayOptions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let useSystemIcon = DisplayOptions(rawValue: 1 << 0)
    public static let disabled = DisplayOptions(rawValue: 1 << 2)
  }

  public var cornerRadius: CGFloat
  public var scale: CGFloat
  public var minWidth: CGFloat?
  public var maxWidth: CGFloat?
  public var minHeight: CGFloat?
  public var maxHeight: CGFloat?
  public var options: DisplayOptions
  /// On a card's toolbar band: its ink (secondary, or primary on a mid-tone band, `ToolbarInk`).
  @Environment(\.toolbarInk) private var ink

  public init(
    cornerRadius: CGFloat = Metrics.topBarButtonCornerRadius,
    scale: CGFloat = 1,
    minWidth: CGFloat? = nil,
    maxWidth: CGFloat? = Metrics.topBarButtonMaxWidth,
    minHeight: CGFloat? = Metrics.topBarButtonHeight,
    maxHeight: CGFloat? = Metrics.topBarButtonHeight,
    options: DisplayOptions = [.useSystemIcon]
  ) {
    self.cornerRadius = cornerRadius
    self.scale = scale
    self.minWidth = minWidth
    self.maxWidth = maxWidth
    self.minHeight = minHeight
    self.maxHeight = maxHeight
    self.options = options
  }

  private var disabled: Bool { options.contains(.disabled) }

  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .modifier(DisabledDimming(disabled: disabled))
      .frame(height: 50)
      .scaleEffect(scale)
      .padding(5)
      .font(options.contains(.useSystemIcon) ? .system(size: Metrics.topBarSymbolSize) : .body)
      .frame(minWidth: minWidth, maxWidth: maxWidth, minHeight: minHeight, maxHeight: maxHeight)
      .contentShape(Rectangle())
      .foregroundStyle(ink?.icon ?? Color.secondary)
      .modifier(HoverScale(disabled: disabled))
      .smoothCornerRadius(cornerRadius)
      .frame(alignment: .trailing)
      .dewButtonPointer(enabled: !disabled)
  }

  /// Half opacity when disabled, by the option or by the environment (once, not twice when both say so).
  private struct DisabledDimming: ViewModifier {
    let disabled: Bool
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
      content.opacity(disabled || !isEnabled ? StandardButtonStyle.disabledOpacity : 1)
    }
  }

  private struct HoverScale: ViewModifier {
    let disabled: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func body(content: Content) -> some View {
      // A hover that began before the button was disabled ends with it.
      let grown = hovering && !disabled && isEnabled
      content
        .environment(\.hoverScale, grown ? 1.2 : 1)
        .scaleEffect(grown ? 1.2 : 1)
        .animationWrapper(.interactiveSpring(), value: grown)
        // Pointer action: none — the hover look
        .onHover { hovering in
          self.hovering = hovering
        }
    }
  }
}

// MARK: - Bouncy / Basic (`View/Components/Buttons/ButtonStyles.swift`)

/// Press-to-shrink (`ButtonStyles.Bouncy`). `.tab` 0.98, `.workspace` 0.9, `.modifier` 0.98 (keeps inner animations).
public struct BouncyButtonStyle: ButtonStyle {
  public var scale: CGFloat
  public var allowInternalAnimations: Bool

  public init(scale: CGFloat, allowInternalAnimations: Bool = false) {
    self.scale = scale
    self.allowInternalAnimations = allowInternalAnimations
  }

  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .applyIf(!allowInternalAnimations) { $0.transaction { $0.animation = nil } }
      .scaleEffect(configuration.isPressed ? scale : 0.9999)
      .animationWrapper(configuration.isPressed ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3), value: configuration.isPressed)
      .dewButtonPointer()
  }
}

public extension ButtonStyle where Self == BouncyButtonStyle {
  static var tab: BouncyButtonStyle { BouncyButtonStyle(scale: 0.98) }
  static var workspace: BouncyButtonStyle { BouncyButtonStyle(scale: 0.9) }
  static var modifier: BouncyButtonStyle { BouncyButtonStyle(scale: 0.98, allowInternalAnimations: true) }
}

/// Opacity-only feedback (`ButtonStyles.Basic`): 0.7 → 0.9 hovered → 1 pressed (or 0.2 → 0.5 → 0.6 when not inverted).
public struct BasicButtonStyle: ButtonStyle {
  public var invertHoverOpacity: Bool

  public init(invertHoverOpacity: Bool = true) {
    self.invertHoverOpacity = invertHoverOpacity
  }

  public func makeBody(configuration: Configuration) -> some View {
    BasicButtonBody(configuration: configuration, invertHoverOpacity: invertHoverOpacity)
      .dewButtonPointer()
  }

  public static func opacity(hovered: Bool, pressed: Bool, invertHoverOpacity: Bool = true) -> Double {
    if invertHoverOpacity {
      return hovered ? (pressed ? 1 : 0.9) : 0.7
    }
    return hovered ? (pressed ? 0.6 : 0.5) : 0.2
  }

  private struct BasicButtonBody: View {
    let configuration: Configuration
    let invertHoverOpacity: Bool
    @State private var hovered = false

    var body: some View {
      let opacity = BasicButtonStyle.opacity(hovered: hovered, pressed: configuration.isPressed, invertHoverOpacity: invertHoverOpacity)
      configuration.label
        .opacity(opacity)
        .animationWrapper(.interactiveSpring(), value: opacity)
        // Pointer action: none — the hover look
        .onHover { hovered = $0 }
    }
  }
}

public extension ButtonStyle where Self == BasicButtonStyle {
  static var basic: BasicButtonStyle { BasicButtonStyle() }
  static func basic(invertHoverOpacity: Bool) -> BasicButtonStyle { BasicButtonStyle(invertHoverOpacity: invertHoverOpacity) }
}

// MARK: - Standard (`View/Components/Buttons/StandardButtons.swift`)

/// Filled button (`ButtonStyles.Standard`): hover `color.highlighted(.low)`, press `.highlighted(.mild)`, press scale
/// (default 0.97) with `interactiveSpring` in / `spring(0.2, 0.3)` out, radius 5, padding 10×8.
/// A `.disabled(_:)` button draws at half opacity with no hover (it looked and lit up like an enabled one: sign-in's
/// "Continue with email" before the address was valid); `disabled` only drops the hover.
/// The old animated shine and unused `shadow` flag are not ported.
public struct StandardButtonStyle: ButtonStyle {
  public enum ScaleStyle: Sendable { case content, button }

  public var color: Color
  public var hoveredColor: Color?
  public var pressedColor: Color?
  public var radius: CGFloat
  public var scaleAmount: CGFloat?
  public var scaleStyle: ScaleStyle
  public var foregroundColor: Color
  public var hoveredForegroundColor: Color?
  public var font: Font
  public var hollow: Bool
  public var animateHover: Bool
  public var defaultOpacity: CGFloat
  public var hoveredOpacity: CGFloat
  public var horizontalPadding: CGFloat
  public var verticalPadding: CGFloat
  public var borderLineWidth: CGFloat
  public var borderColor: Color?
  public var fillContainer: Bool
  public var disabled: Bool
  /// Clip the label to the rounded shape. `false`: only the background is rounded, so a label that overflows the
  /// button (a glyph drawn past its box) isn't cut.
  public var clipsLabel: Bool

  public init(
    color: Color,
    hoveredColor: Color? = nil,
    pressedColor: Color? = nil,
    radius: CGFloat = 5,
    scaleAmount: CGFloat? = 0.97,
    scaleStyle: ScaleStyle = .button,
    foregroundColor: Color = .primary,
    hoveredForegroundColor: Color? = nil,
    font: Font = .headline.weight(.medium),
    hollow: Bool = false,
    animateHover: Bool = true,
    defaultOpacity: CGFloat = 1,
    hoveredOpacity: CGFloat = 1,
    horizontalPadding: CGFloat = 10,
    verticalPadding: CGFloat = 8,
    borderLineWidth: CGFloat = 0,
    borderColor: Color? = nil,
    fillContainer: Bool = false,
    disabled: Bool = false,
    clipsLabel: Bool = true
  ) {
    self.color = color
    self.hoveredColor = hoveredColor
    self.pressedColor = pressedColor
    self.radius = radius
    self.scaleAmount = scaleAmount
    self.scaleStyle = scaleStyle
    self.foregroundColor = foregroundColor
    self.hoveredForegroundColor = hoveredForegroundColor
    self.font = font
    self.hollow = hollow
    self.animateHover = animateHover
    self.defaultOpacity = defaultOpacity
    self.hoveredOpacity = hoveredOpacity
    self.horizontalPadding = horizontalPadding
    self.verticalPadding = verticalPadding
    self.borderLineWidth = borderLineWidth
    self.borderColor = borderColor
    self.fillContainer = fillContainer
    self.disabled = disabled
    self.clipsLabel = clipsLabel
  }

  /// A `.disabled(_:)` button's opacity (the top bar's disabled buttons' too).
  public static let disabledOpacity: CGFloat = 0.5

  func currentColor(pressed: Bool, hovered: Bool) -> Color {
    if pressed { return pressedColor ?? hoveredColor?.highlighted(.low) ?? color.highlighted(.mild) }
    if hovered { return hoveredColor ?? color.highlighted(.low) }
    return color
  }

  public func makeBody(configuration: Configuration) -> some View {
    StandardButtonBody(configuration: configuration, style: self)
      .dewButtonPointer(enabled: !disabled)
  }
}

private struct StandardButtonBody: View {
  let configuration: ButtonStyleConfiguration
  let style: StandardButtonStyle
  @Environment(\.isEnabled) private var isEnabled

  /// The pointer is over the button (kept while disabled, so the hover shows again once it's enabled).
  @State private var pointerInside = false
  private var hovered: Bool { pointerInside && isEnabled && !style.disabled }
  // Driven from `isPressed` via onChange so the press animation never blocks removal transitions.
  @State private var animatableIsPressed = false

  private var scale: CGFloat {
    guard let amount = style.scaleAmount else { return 1 }
    return animatableIsPressed ? amount : 1
  }

  private var textColor: Color {
    if style.hollow { return style.currentColor(pressed: animatableIsPressed, hovered: hovered) }
    return hovered ? style.hoveredForegroundColor ?? style.foregroundColor : style.foregroundColor
  }

  /// The fill: a plain rectangle when the label is clipped (the clip rounds it), else the rounded shape itself.
  @ViewBuilder
  private func backgroundShape<S: ShapeStyle>(_ fill: S) -> some View {
    if style.clipsLabel {
      Rectangle().fill(fill)
    } else {
      RoundedRectangle(cornerRadius: style.radius, style: .continuous).fill(fill)
    }
  }

  var body: some View {
    let fill = style.currentColor(pressed: animatableIsPressed, hovered: hovered)
    configuration.label
      .font(style.font)
      .foregroundStyle(textColor)
      .padding(.horizontal, style.horizontalPadding)
      .padding(.vertical, style.verticalPadding)
      .onChange(of: configuration.isPressed) { _, isPressed in
        animatableIsPressed = isPressed
      }
      .applyIf(style.fillContainer) { $0.frame(maxWidth: .infinity, maxHeight: .infinity) }
      .applyIf(style.scaleStyle == .content) { $0.scaleEffect(scale) }
      .applyIf(!style.hollow) { $0.background { backgroundShape(fill) } }
      .contentShape(Rectangle())
      .applyIf(style.clipsLabel) { $0.smoothCornerRadius(style.radius) }
      .applyIf(style.borderLineWidth != 0) {
        $0.overlay(
          RoundedRectangle(cornerRadius: style.radius, style: .continuous)
            .inset(by: hovered && !style.hollow ? -style.borderLineWidth / 4 : 0)
            .stroke(style.borderColor ?? fill, lineWidth: style.hollow ? 2 : hovered ? style.borderLineWidth / 2 : style.borderLineWidth)
        )
      }
      .opacity((hovered ? style.hoveredOpacity : style.defaultOpacity) * (isEnabled ? 1 : StandardButtonStyle.disabledOpacity))
      .applyIf(style.scaleStyle == .button) { $0.scaleEffect(scale) }
      // Pointer action: none — the hover look
      .onHover { pointerInside = $0 }
      .applyIf(style.animateHover) { $0.animationWrapper(.interactiveSpring(), value: hovered) }
      .animationWrapper(animatableIsPressed ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3), value: animatableIsPressed)
  }
}

public extension ButtonStyle where Self == StandardButtonStyle {
  static func standard(color: Color, hoveredColor: Color? = nil, pressedColor: Color? = nil, radius: CGFloat = 5, scaleAmount: CGFloat? = 0.97, scaleStyle: StandardButtonStyle.ScaleStyle = .button, animateHover: Bool = true, foregroundColor: Color = .primary, horizontalPadding: CGFloat = 10, verticalPadding: CGFloat = 8, fillContainer: Bool = false, clipsLabel: Bool = true) -> StandardButtonStyle {
    StandardButtonStyle(color: color, hoveredColor: hoveredColor, pressedColor: pressedColor, radius: radius, scaleAmount: scaleAmount, scaleStyle: scaleStyle, foregroundColor: foregroundColor, animateHover: animateHover, horizontalPadding: horizontalPadding, verticalPadding: verticalPadding, fillContainer: fillContainer, clipsLabel: clipsLabel)
  }

  /// Tinted chip: accent @30%, hover @20%.
  static func simple(_ accent: Color, hoveredColor: Color? = nil, slim: Bool = false, disabled: Bool = false) -> StandardButtonStyle {
    StandardButtonStyle(color: accent.opacity(0.3), hoveredColor: (hoveredColor ?? accent).opacity(0.2), radius: 5, scaleAmount: 0.97, verticalPadding: slim ? 2 : 8, disabled: disabled)
  }

  /// Outline only; text takes the colour.
  static func hollow(_ accent: Color) -> StandardButtonStyle {
    StandardButtonStyle(color: accent, hoveredColor: accent.opacity(0.7), radius: 5, scaleAmount: nil, hollow: true)
  }
}

// MARK: - Modal action buttons (`Action.Style`)

/// Modal action buttons (`ButtonStyles.Action` + `Action.Style` colours): 13pt semibold, radius 8, padding 15×12, press 0.98, colours per role
/// from the environment `Palette`.
public struct ActionButtonStyle: ButtonStyle {
  /// `ActionButtonRole` (ActionButtonRole.swift, SwiftUI-free: modals name it).
  public typealias Role = ActionButtonRole

  public var role: Role

  public init(_ role: Role) {
    self.role = role
  }

  public func makeBody(configuration: Configuration) -> some View {
    ActionButtonBody(configuration: configuration, role: role)
      .dewButtonPointer()
  }

  /// Colours for `role` given the palette's background and accent.
  public static func colors(for role: Role, background: Color, accent: Color) -> (background: Color, hoveredBackground: Color, foreground: Color, hoveredForeground: Color) {
    let fill: Color
    switch role {
    case .mainAction: fill = accent
    case .secondaryAction: fill = accent.saturate(by: 5).lighten(by: 7)
    case .cancelAction, .surpriseDanger: fill = background.highlighted(.low)
    case .touchIdAction: fill = .primary
    case .mildDanger: fill = .mildDanger
    }
    let hovered: Color
    switch role {
    case .mainAction, .secondaryAction: hovered = fill.highlighted(.low)
    case .cancelAction: hovered = background.highlighted(.mild)
    case .touchIdAction: hovered = Color.primary.opacity(0.8)
    case .mildDanger, .surpriseDanger: hovered = Color.mildDanger.opacity(0.8)
    }
    let foreground: Color
    switch role {
    case .mainAction, .secondaryAction, .mildDanger: foreground = background
    case .cancelAction, .surpriseDanger: foreground = quietInk(on: fill)
    case .touchIdAction: foreground = .staticBackground
    }
    let hoveredForeground: Color
    switch role {
    case .surpriseDanger: hoveredForeground = background
    case .cancelAction: hoveredForeground = quietInk(on: hovered, hovered.highlighted(.low))  // hovered, and pressed (StandardButtonStyle)
    default: hoveredForeground = foreground
    }
    return (fill, hovered, foreground, hoveredForeground)
  }

  /// The quiet role's words: the secondary grey at 70 %, made opaque on its fill and moved the least for 4.5:1 there
  /// (`readable(on:)`, design rules C10, C12). Since 2026-11-29 X3 no longer holds Cancel's text. With two fills
  /// (hovered and pressed share an ink), the one of the two inks that reads on both, per appearance.
  static func quietInk(on fills: Color...) -> Color {
    let inks = fills.map { Color.secondary.opacity(0.7).flattened(over: $0).readable(on: $0) }
    guard inks.count > 1 else { return inks[0] }
    let candidates = inks.map { NSColor($0) }, surfaces = fills.map { NSColor($0) }
    return .dynamic { appearance in
      let window = ColorMath.isDark(appearance) ? RGBA(r: 0.12, g: 0.12, b: 0.12) : RGBA(r: 1, g: 1, b: 1)
      let under = surfaces.compactMap { $0.srgbRGBA(in: appearance)?.composited(over: window) }
      func worst(_ ink: NSColor) -> Double {
        guard let rgba = ink.srgbRGBA(in: appearance) else { return 0 }
        return under.map { rgba.composited(over: $0).contrastRatio(with: $0) }.min() ?? 0
      }
      return candidates.max { worst($0) < worst($1) } ?? candidates[0]
    }
  }
}

private struct ActionButtonBody: View {
  @Environment(Palette.self) private var palette: Palette?
  let configuration: ButtonStyleConfiguration
  let role: ActionButtonStyle.Role

  var body: some View {
    let colors = ActionButtonStyle.colors(for: role, background: palette?.background ?? .staticBackground, accent: palette?.accent ?? .accentMain)
    StandardButtonStyle(
      color: colors.background,
      hoveredColor: colors.hoveredBackground,
      radius: 8,
      scaleAmount: 0.98,
      scaleStyle: .button,
      foregroundColor: colors.foreground,
      hoveredForegroundColor: colors.hoveredForeground,
      font: .system(size: 13, weight: .semibold),
      horizontalPadding: 15,
      verticalPadding: 12
    )
    .makeBody(configuration: configuration)
  }
}

public extension ButtonStyle where Self == ActionButtonStyle {
  static var mainAction: ActionButtonStyle { ActionButtonStyle(.mainAction) }
  static var secondaryAction: ActionButtonStyle { ActionButtonStyle(.secondaryAction) }
  static var cancelAction: ActionButtonStyle { ActionButtonStyle(.cancelAction) }
  static var touchIdAction: ActionButtonStyle { ActionButtonStyle(.touchIdAction) }
  static var mildDanger: ActionButtonStyle { ActionButtonStyle(.mildDanger) }
  static var surpriseDanger: ActionButtonStyle { ActionButtonStyle(.surpriseDanger) }
}

// MARK: - Navigation buttons (`NavigationButton`)

/// `NavigationButton` `.main` / `.cancel` (Preferences › Account): 12 pt medium, one line, padding 8 (6 in a modal),
/// radius 7, hover `.highlighted(.low)`, a press only scales; `.cancel` is the background, one step darker in a modal.
/// A label with `.frame(maxWidth: .infinity)` fills the width.
public struct NavigationButtonStyle: ButtonStyle {
  public enum Role: Sendable { case main, cancel }

  public var role: Role
  public var inModal: Bool

  public init(_ role: Role, inModal: Bool = false) {
    self.role = role
    self.inModal = inModal
  }

  public func makeBody(configuration: Configuration) -> some View {
    NavigationButtonBody(configuration: configuration, role: role, inModal: inModal)
      .dewButtonPointer()
  }
}

private struct NavigationButtonBody: View {
  @Environment(Palette.self) private var palette: Palette?
  let configuration: ButtonStyleConfiguration
  let role: NavigationButtonStyle.Role
  let inModal: Bool

  var body: some View {
    let background = palette?.background ?? .staticBackground
    let fill = role == .main ? palette?.accent ?? .accentMain : inModal ? background.highlighted(.low) : background
    let padding: CGFloat = inModal ? 6 : 8
    let hovered = role == .cancel && !inModal ? fill : fill.highlighted(.low)
    StandardButtonStyle(
      color: fill,
      hoveredColor: hovered,
      pressedColor: hovered,
      radius: 7,
      scaleAmount: 0.98,
      foregroundColor: role == .main ? background : .secondary,
      font: .system(size: 12, weight: .medium),
      horizontalPadding: padding,
      verticalPadding: padding
    )
    .makeBody(configuration: configuration)
    .lineLimit(1)
  }
}

// MARK: - BrowserTab row actions (`View/LeftPanel/Tabs/TabStyles.swift`)

/// BrowserTab-row action look: `.icon` (25 wide, bold 13, primary@60%, 85% until hovered) or `.text`
/// (regular 13, primary@50% → 60% hovered); hover fill primary@8%, radius 6, easeInOut 0.1. (Fainter rests made an
/// unselected row's lock and the mini-window's buttons all but vanish.)
public enum TabActionStyle: Sendable {
  case icon, text

  public var width: CGFloat? {
    switch self {
    case .icon: return Metrics.leftIconWidth
    case .text: return nil
    }
  }

  public var weight: Font.Weight {
    switch self {
    case .icon: return .bold
    case .text: return .regular
    }
  }
}

private struct TabActionModifier: ViewModifier {
  let style: TabActionStyle
  @Binding var hovering: Bool

  func body(content: Content) -> some View {
    content
      .buttonStyle(.dewPlain)
      .font(.system(size: 13, weight: style.weight))
      .foregroundStyle(Color.primary.opacity(style == .icon || hovering ? 0.6 : 0.5))
      // Icons rest a little fainter than hovered; at 66 % (of primary 60 %) an unselected row's lock all but vanished.
      .opacity(style == .text || hovering ? 1 : 0.85)
      .frame(maxWidth: style.width)
      .frame(maxHeight: .infinity)
      .background(Color.primary.opacity(hovering ? 0.08 : 0))
      .animationWrapper(.easeInOut(duration: 0.1), value: hovering)
      .smoothCornerRadius(Metrics.tabActionCornerRadius)
      // The whole box takes the click, not the glyph's pixels; its fill is clear at rest, which takes no clicks. Inside
      // a Button's label (`.tabIcon`, `TabBindingButtonStyle`) that makes the box the button; outside one it can't.
      .contentShape(Rectangle())
      // Pointer action: none — the hover look
      .onHover { hovering = $0 }
      .dewPointerStyle(.link)
  }
}

private struct StatefulTabActionModifier: ViewModifier {
  let style: TabActionStyle
  @State private var hovering = false

  func body(content: Content) -> some View {
    content.modifier(TabActionModifier(style: style, hovering: $hovering))
  }
}

public extension View {
  func tabActionStyle(_ style: TabActionStyle) -> some View {
    modifier(StatefulTabActionModifier(style: style))
  }

  func tabActionStyle(_ style: TabActionStyle, hovering: Binding<Bool>) -> some View {
    modifier(TabActionModifier(style: style, hovering: hovering))
  }
}

/// Button style form of `tabActionStyle` (old `.tabIcon` / `.tabText` / `.tabAction`).
public struct TabActionButtonStyle: ButtonStyle {
  public var style: TabActionStyle
  /// `.tabAction` adds 5pt vertical padding to the icon look.
  public var verticalPadding: CGFloat

  public init(_ style: TabActionStyle, verticalPadding: CGFloat = 0) {
    self.style = style
    self.verticalPadding = verticalPadding
  }

  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .padding(.vertical, verticalPadding)
      .tabActionStyle(style)
  }
}

public extension ButtonStyle where Self == TabActionButtonStyle {
  static var tabIcon: TabActionButtonStyle { TabActionButtonStyle(.icon) }
  static var tabText: TabActionButtonStyle { TabActionButtonStyle(.text) }
  static var tabAction: TabActionButtonStyle { TabActionButtonStyle(.icon, verticalPadding: 5) }
}

private struct HoverScaleKey: EnvironmentKey {
  static let defaultValue: CGFloat = 1
}

public extension EnvironmentValues {
  /// How much a hovered top-bar button has grown its label (`TopBarButtonStyle`): content drawn as a bitmap draws that
  /// much finer, so it stays sharp at the larger size (`LayerSymbol`).
  var hoverScale: CGFloat {
    get { self[HoverScaleKey.self] }
    set { self[HoverScaleKey.self] = newValue }
  }
}
