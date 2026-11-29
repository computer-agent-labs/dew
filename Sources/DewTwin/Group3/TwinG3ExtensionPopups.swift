import AppKit
import DewCore

/// The extensions' command modals (Modals/CommandModalLayer.swift's cases): the install prompt, an extension's request,
/// new permissions, the centred popup, and the default password manager / ad blocker choosers. nil for the others.
@MainActor
enum Group3ExtensionModals {
  static func view(for modal: Modal, system: CommandSystem, app: AppState) -> NSView? {
    guard let extensions = system.extensions else {
      // Today's `if let extensions { … }` with no else: the backdrop and nothing on it (the others have named stubs).
      switch modal {
      case .extensionRequestPrompt, .extensionPermissionsPrompt, .extensionPopup: return TwinG3NoModal()
      default: return nil
      }
    }
    switch modal {
    case .installExtensionPrompt(let name, let icon, _):
      return TwinExtensionInstallPrompt.card(app: app, system: extensions, name: name, icon: icon)
    case .extensionRequestPrompt:
      // No prompt pending (a stale presentation): nothing on the backdrop, as today's `if let … { }`.
      guard let request = extensions.pendingPrompt else { return TwinG3NoModal() }
      return TwinExtensionRequestPrompt(app: app, system: extensions, request: request)
    case .extensionPermissionsPrompt(let extensionID):
      return TwinExtensionPermissionsPrompt(app: app, system: extensions, extensionID: extensionID)
    case .extensionPopup(let extensionID):
      return TwinExtensionPopupCard(app: app, system: extensions, extensionID: extensionID)
    case .chooseDefaultAdBlocker:
      return TwinExtensionDefaultChooser.list(env: system.env, app: app, system: extensions, passwordManager: false)
    case .chooseDefaultPasswordManager:
      return TwinExtensionDefaultChooser.list(env: system.env, app: app, system: extensions, passwordManager: true)
    default:
      return nil
    }
  }
}

/// A command modal that shows nothing (today's empty `if let` branch): no size, so the layer draws no card or shadow, as
/// the centred popup without its session.
@MainActor
final class TwinG3NoModal: TwinG3Modal {
  override var fittingSize: NSSize { .zero }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// `ExtensionDefaultChooserView`: "Choose a password manager" / "Choose an ad blocker", each choice numbered.
@MainActor
enum TwinExtensionDefaultChooser {
  static func list(env: CommandEnvironment, app: AppState, system: ExtensionsSystem, passwordManager: Bool) -> NSView {
    let choices = passwordManager ? system.passwordManagerChoices : system.adBlockerChoices
    let options = choices.enumerated().map { index, choice in
      TwinModalOption(title: choice.title, subtitle: choice.subtitle, icon: choice.icon, iconSize: 23, applyCircleMask: choice.isExtension,
                      shortcutLabels: ["\(index + 1)"]) { [weak system] in
        if passwordManager { system?.setDefaultPasswordManager(choice.id) } else { system?.setDefaultAdBlocker(choice.id) }
      }
    }
    return TwinModalSearchList(env: env, app: app, placeholder: passwordManager ? "Choose a password manager" : "Choose an ad blocker",
                               iconName: passwordManager ? "key.fill" : "shield.checkerboard", celebratingCompletion: true, options: options)
  }
}

// MARK: - Icons

/// An extension's icon (`ExtensionIconImage`): the engine's PNG (or the icon it set for the page), else the puzzle piece
/// (85 % of the size, semibold). One Chrome turned off until its new permissions are accepted is greyed (90 %) at 60 %, with
/// an orange "!" at its bottom right.
@MainActor
final class TwinExtensionIcon: NSView {
  private let system: ExtensionsSystem
  var id: String { didSet { if id != oldValue { observation?.cancel(); observation = nil; observeAgain() } } }

  /// An icon that arrives later, or the approval look, redraw it: read here into `picture` and `needsApproval` (the port
  /// rule: `layout()` reads neither the model nor the icons, nor the disk `system.icon` falls back to).
  private func observeAgain() {
    observation = TwinObservation(value: { [weak self] in self?.readSource() }, changed: { [weak self] _ in self?.takeSource() })
    takeSource()
  }

  private struct Source: Equatable {
    var png: Data?
    var needsApproval: Bool
  }

  private func readSource() -> Source {
    let info = system.model.info(id)
    return Source(png: info?.iconPNG, needsApproval: info?.needsPermissionApproval == true)
  }

  private func takeSource() {
    picture = system.icon(id)
    needsApproval = system.model.info(id)?.needsPermissionApproval == true
    needsLayout = true
  }

  /// The extension's own icon (`system.icon`), as last read.
  private var picture: NSImage?
  private var needsApproval = false
  var size: CGFloat { didSet { needsLayout = true } }
  /// The icon the extension set for the page (setIcon).
  var image: NSImage? { didSet { needsLayout = true } }
  /// The puzzle piece's colour (`ExtensionPopupIcon`: the accent; else the ink it's drawn in).
  var fallbackColor: NSColor? { didSet { if fallbackColor != oldValue { needsLayout = true } } }
  /// SwiftUI's `.grayscale(_:)` from around it (the new-extension ghost's 0.8, the Disabled zone's 0.8), on top of its own
  /// approval look; baked into its picture (the port rule: no Core Image filter on a layer at rest).
  var grayscale: CGFloat = 0 { didSet { if grayscale != oldValue { needsLayout = true } } }
  /// The last picture greyed for it, and what it was made from.
  private var baked: (key: Baked, image: CGImage)?

  private struct Baked: Equatable {
    var source: ObjectIdentifier
    var amount: CGFloat
    var pixels: CGSize
  }
  /// `ExtensionIconImage`: greyed while it needs the person's OK, the puzzle piece at 85 %; off: `ExtensionPopupIcon` (the
  /// piece at the full size, never greyed).
  var showsApproval = true
  private let icon = TwinStillLayer()
  private let badge = TwinStillLayer()

  private var observation: TwinObservation?

  init(system: ExtensionsSystem, id: String, size: CGFloat) {
    self.system = system
    self.id = id
    self.size = size
    super.init(frame: .zero)
    wantsLayer = true
    observeAgain()
    for layer in [icon, badge] { layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "opacity": NSNull()] }
    layer?.addSublayer(icon)
    layer?.addSublayer(badge)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override var fittingSize: NSSize { NSSize(width: size, height: size) }

  // Its picture's place is rounded in the window (`layout()`): a new window or a move lays it out again.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    needsLayout = true
  }

  override func setFrameOrigin(_ newOrigin: NSPoint) {
    super.setFrameOrigin(newOrigin)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let box = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
    let needsYou = showsApproval && needsApproval
    // `.grayscale(0.9)` while it needs the person's OK (10 % of the colour left), under what's around it.
    let amount = 1 - (1 - (needsYou ? 0.9 : 0)) * (1 - min(max(grayscale, 0), 1))
    if let picture = image ?? self.picture {
      // `.resizable().aspectRatio(contentMode: .fit)`, high interpolation.
      let s = picture.size
      let k = min(size / max(s.width, 1), size / max(s.height, 1))
      let fit = CGSize(width: s.width * k, height: s.height * k)
      let pixels = CGSize(width: (fit.width * scale).rounded(), height: (fit.height * scale).rounded())
      // Drawn at its pixels (`.interpolation(.high)`), then greyed when it needs the person's OK: left to the layer to
      // shrink (trilinear), the icon came out softer than today's, its ring blurred.
      if let image = greyed(picture, pixels: pixels, amount: amount) {
        icon.contents = image
      } else {
        icon.contents = picture.layerContents(forContentsScale: scale)
      }
      icon.contentsScale = scale
      icon.contentsGravity = .resizeAspect
      icon.minificationFilter = .trilinear
      // Centred on whole pixels of the WINDOW, as SwiftUI places it (shared causes 2 and 23): rounded in this view's own
      // space, an icon in a view on a half point (the manager's tiles) sat half a pixel right, both its sides blended
      // (read as ~2 px bigger and softer than today's), and a pixel low.
      icon.frame = TwinTextPixels.snapped(TwinPixel.centred(fit, on: CGPoint(x: box.midX, y: box.midY), scale: scale), in: self)
    } else if let glyph = TwinSymbols.image("puzzlepiece.extension.fill", pointSize: size * (showsApproval ? 0.85 : 1), weight: .semibold,
                                            color: fallbackColor ?? .labelColor, appearance: appearance, scale: scale) {
      icon.contents = amount > 0 ? greyed(glyph.image, id: ObjectIdentifier(glyph.image), amount: amount) : glyph.image
      icon.contentsScale = glyph.scale
      icon.contentsGravity = .resize
      icon.frame = TwinTextPixels.snapped(TwinPixel.centred(glyph.size, on: CGPoint(x: box.midX, y: box.midY), scale: scale), in: self)
    }
    icon.opacity = needsYou ? 0.6 : 1
    badge.isHidden = !needsYou
    if needsYou {
      let side = max(8, (size * 0.5).rounded())
      if badgeScale != scale, let symbol = Self.approvalBadge {
        badge.contents = symbol.layerContents(forContentsScale: scale)
        badge.contentsScale = scale
        badge.contentsGravity = .resize
        badgeScale = scale
      }
      // `.offset(x: badge * 0.3, y: badge * 0.3)`: SwiftUI's offset layer lies on whole device pixels (2.7 pt is 3 at 1x).
      let shift = (side * 0.3 * scale).rounded() / scale
      badge.frame = CGRect(x: box.maxX - side + shift, y: box.maxY - side + shift, width: side, height: side)
    }
  }

  /// `picture` drawn into `pixels` with high-quality interpolation (SwiftUI's `.resizable().interpolation(.high)`).
  private static func drawn(_ picture: NSImage, pixels: CGSize) -> CGImage? {
    let w = Int(pixels.width), h = Int(pixels.height)
    guard w > 0, h > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    var rect = CGRect(x: 0, y: 0, width: w, height: h)
    guard let source = picture.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
    context.interpolationQuality = .high
    context.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
    return context.makeImage()
  }

  /// The orange "!" (white on orange), made once (two colours: TwinSymbols draws one).
  private static let approvalBadge: NSImage? = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: nil)?
    .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.white, .systemOrange]))
  private var badgeScale: CGFloat?

  /// `picture` at `pixels`, greyed by `amount`, made again only when the picture, the amount or its pixels change.
  private func greyed(_ picture: NSImage, pixels: CGSize, amount: CGFloat) -> CGImage? {
    let key = Baked(source: ObjectIdentifier(picture), amount: amount, pixels: pixels)
    if let baked, baked.key == key { return baked.image }
    guard let source = Self.drawn(picture, pixels: pixels) else { return nil }
    let image = TwinG3Grayscale.image(source, amount: amount) ?? source
    baked = (key, image)
    return image
  }

  /// A drawn picture (the puzzle piece) greyed by `amount`, made again only when it or the amount change.
  private func greyed(_ source: CGImage, id: ObjectIdentifier, amount: CGFloat) -> CGImage {
    let key = Baked(source: id, amount: amount, pixels: CGSize(width: source.width, height: source.height))
    if let baked, baked.key == key { return baked.image }
    let image = TwinG3Grayscale.image(source, amount: amount) ?? source
    baked = (key, image)
    return image
  }
}

/// SwiftUI's `.grayscale(_:)` baked once instead of a Core Image filter left on a layer (the port rule): each pixel or
/// colour `amount` of the way to its luminance (Rec. 709 weights, as Core Image's colour controls), alpha kept.
enum TwinG3Grayscale {
  static func image(_ source: CGImage, amount: CGFloat) -> CGImage? {
    let width = source.width, height = source.height
    guard amount > 0, width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let data = context.data else { return nil }
    let count = width * height * 4
    let pixels = data.bindMemory(to: UInt8.self, capacity: count)
    let k = Float(min(amount, 1))
    // Premultiplied channels mix as the straight ones do (the same factor on each).
    for i in stride(from: 0, to: count, by: 4) {
      let r = Float(pixels[i]), g = Float(pixels[i + 1]), b = Float(pixels[i + 2])
      let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
      pixels[i] = UInt8(min(255, max(0, (r + (y - r) * k).rounded())))
      pixels[i + 1] = UInt8(min(255, max(0, (g + (y - g) * k).rounded())))
      pixels[i + 2] = UInt8(min(255, max(0, (b + (y - b) * k).rounded())))
    }
    return context.makeImage()
  }

  static func color(_ color: NSColor, amount: CGFloat, appearance: NSAppearance) -> NSColor {
    guard amount > 0 else { return color }
    var resolved = color
    appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.extendedSRGB) ?? color }
    let r = resolved.redComponent, g = resolved.greenComponent, b = resolved.blueComponent
    let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
    let k = min(amount, 1)
    return NSColor(red: r + (y - r) * k, green: g + (y - g) * k, blue: b + (y - b) * k, alpha: resolved.alphaComponent)
  }
}

/// A page's view in a box (`ExtensionBrowserHost` and `ExtensionBrowserContainer`): the handle's view fills it, the layer
/// clipped to its corners (Chromium's compositor layers are rounded too), the top ones or not.
@MainActor
final class TwinExtensionBrowserBox: NSView {
  var cornerRadius: CGFloat = 8 { didSet { if cornerRadius != oldValue { needsLayout = true } } }
  var roundsTopCorners = true { didSet { if roundsTopCorners != oldValue { needsLayout = true } } }
  private(set) var handle: (any BrowserHandle)?
  /// The page view it shows: the only subview `show` and `clear` take away (an E2E frame's probe on the box, as
  /// `extension.sidePanel.page`'s, stays; taking every subview away took the probe with it, so the frame was never found).
  private weak var shown: NSView?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Shows `handle`'s view (another page this box showed goes); the page gets the keyboard when `focus`.
  func show(_ handle: any BrowserHandle, focus: Bool) {
    ExtensionPageMirror.removeMirrors(from: layer)  // the page back after sliding shut with its mirror
    let view = handle.view
    guard view.superview !== self else { shown = view; self.handle = handle; return }
    if let old = shown, old !== view, old.superview === self { old.removeFromSuperview() }
    view.removeFromSuperview()
    view.frame = bounds
    view.autoresizingMask = [.width, .height]
    // Under any probe (which takes no clicks), as the first subview.
    addSubview(view, positioned: .below, relativeTo: nil)
    shown = view
    handle.setVisible(true)
    if focus { handle.focusContent() }
    self.handle = handle
  }

  func clear() {
    if let old = shown, old.superview === self { old.removeFromSuperview() }
    shown = nil
    handle = nil
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    guard let layer else { return }
    layer.cornerRadius = cornerRadius
    layer.cornerCurve = .continuous
    // Corners are named in the layer's own coordinates: its bottom is max Y when it renders flipped.
    let flipped = layer.contentsAreFlipped()
    let bottom: CACornerMask = flipped ? [.layerMinXMaxYCorner, .layerMaxXMaxYCorner] : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    let top: CACornerMask = flipped ? [.layerMinXMinYCorner, .layerMaxXMinYCorner] : [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
    layer.maskedCorners = roundsTopCorners ? bottom.union(top) : bottom
  }
}

/// A glyph button in one of today's styles: `.basic` (the glyph at 70 %, 90 % hovered, 100 % pressed, on an interactive
/// spring), `.plain` (no look of its own) or `.standard(color: .clear, hoveredColor:, pressedColor:, radius: 6)` (the fill
/// on an interactive spring while hovered, its pressed fill and a 97 % press, springing back on (0.2, 0.3)). With
/// animations off every change is at once. A tooltip.
@MainActor
final class TwinG3GlyphButton: NSView {
  /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  enum Style { case basic, plain, standard(hovered: NSColor, pressed: NSColor) }
  var action: (() -> Void)?
  private(set) var symbol: String
  var pointSize: CGFloat
  var weight: NSFont.Weight
  private(set) var color: NSColor
  var style: Style = .basic { didSet { restyle(animated: false) } }
  private let glyph = TwinStillLayer()
  private let press = TwinPress(scale: 0.97)
  private var hovering = false
  private var pressed = false
  private var tracking: NSTrackingArea?
  private var tip: TwinToolTip?

  init(symbol: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .secondaryLabelColor) {
    self.symbol = symbol
    self.pointSize = pointSize
    self.weight = weight
    self.color = color
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 6
    layer?.cornerCurve = .continuous
    layer?.addSublayer(glyph)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    restyle(animated: false)
    TwinPointer.button(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func setTip(_ app: AppState, _ text: String) {
    tip = TwinToolTip(on: self, app: app, text: { text })
    setAccessibilityLabel(text)
  }

  /// A new symbol or colour; under an animation the glyph crossfades to it (SwiftUI's change of an `Image` in a transaction).
  func show(symbol: String, color: NSColor, animation: Animation? = nil) {
    guard symbol != self.symbol || color != self.color else { return }
    // The old look fades out over the new one fading in, both on `animation`'s own curve.
    if let animation = AnimationPolicy.app.enabled ? animation : nil, glyph.contents != nil, let host = layer {
      let old = TwinStillLayer()
      old.contents = glyph.contents
      old.contentsScale = glyph.contentsScale
      old.frame = glyph.frame
      old.opacity = glyph.presentation()?.opacity ?? glyph.opacity
      host.addSublayer(old)
      let target = CGFloat(glyph.opacity)
      TwinLayerMotion.set(glyph, "opacity", to: 0, animation: nil)
      TwinLayerMotion.set(glyph, "opacity", to: target, animation: animation)
      TwinLayerMotion.set(old, "opacity", to: 0, animation: animation)
      DispatchQueue.main.asyncAfter(deadline: .now() + animation.duration) { old.removeFromSuperlayer() }
    }
    self.symbol = symbol
    self.color = color
    needsLayout = true
  }

  var glyphSize: CGSize {
    TwinSymbols.image(symbol, pointSize: pointSize, weight: weight, color: color, appearance: effectiveAppearance, scale: 2)?.size ?? .zero
  }

  override var fittingSize: NSSize { glyphSize }

  /// The style's look for the pointer and the press, on the style's spring (`spring`: the press's own, for a press or a
  /// release; else the hover's interactive spring).
  private func restyle(animated: Bool, spring pressSpring: Animation? = nil) {
    guard let layer else { return }
    let spring = animated ? (pressSpring ?? AnimationPolicy.app(.interactiveSpring())) : nil
    switch style {
    case .basic:
      // `BasicButtonStyle.opacity`: 70 %, 90 % hovered, 100 % pressed.
      let opacity: CGFloat = hovering ? (pressed ? 1 : 0.9) : 0.7
      // Compared as the layer keeps it (a Float): 0.7 isn't exactly 0.7 there.
      if glyph.opacity != Float(opacity) { TwinLayerMotion.set(glyph, "opacity", to: opacity, animation: spring) }
    case .plain:
      glyph.opacity = 1
    case .standard(let hovered, let pressedFill):
      glyph.opacity = 1
      let fill = (pressed ? pressedFill : hovering ? hovered : .clear).cgColor(in: effectiveAppearance)
      if layer.backgroundColor != fill { TwinLayerMotion.replace(layer, "backgroundColor", to: fill, animation: spring) }
    }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    if let image = TwinSymbols.image(symbol, pointSize: pointSize, weight: weight, color: color, appearance: appearance,
                                     scale: window?.backingScaleFactor ?? 2) {
      image.apply(to: glyph)
      glyph.frame = CGRect(x: (bounds.width - image.size.width) / 2, y: (bounds.height - image.size.height) / 2,
                           width: image.size.width, height: image.size.height)
    }
    restyle(animated: false)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  private func setPressed(_ on: Bool) {
    guard on != pressed else { return }
    pressed = on
    if case .standard = style { if on { press.down(self) } else { press.up(self) } }
    // `StandardButtonBody`: the press wrapper animates the fill too, interactive in and spring (0.2, 0.3) out. `.basic`
    // keeps its interactive spring for every change.
    var pressSpring: Animation?
    if case .standard = style { pressSpring = AnimationPolicy.app(on ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3)) }
    restyle(animated: true, spring: pressSpring)
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovering = true; restyle(animated: true) }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; restyle(animated: true) }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { setPressed(true) }
  // Pointer action: none — a button
  override func mouseDragged(with event: NSEvent) { setPressed(bounds.contains(convert(event.locationInWindow, from: nil))) }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    let inside = bounds.contains(convert(event.locationInWindow, from: nil))
    setPressed(false)
    if inside { action?() }
  }
  override func accessibilityPerformPress() -> Bool { action?(); return true }
}

// MARK: - Prompts

/// `ExtensionInstallPromptView`: "Install <name>" — only add to this workspace, add to all, or cancel.
@MainActor
enum TwinExtensionInstallPrompt {
  static func card(app: AppState, system: ExtensionsSystem, name: String, icon: IconSpec) -> NSView {
    let workspace = system.workspaceLabel(system.currentWorkspaceID)
    return TwinPromptCard(app: app, title: "Install \(name)", iconSpec: icon, text: "This will install the extension from the Chrome Web Store.",
                          buttons: [
                            TwinPromptCard.Button(title: workspace.map { "Only add to \($0)" } ?? "Add to this workspace", role: .mainAction) { [weak system] in
                              guard let system else { return }
                              system.answerInstall(system.currentWorkspaceID.map { .workspace($0) } ?? .global)
                            },
                            TwinPromptCard.Button(title: "Add to all workspaces", role: .secondaryAction) { [weak system] in system?.answerInstall(.global) },
                            TwinPromptCard.Button(title: "Cancel", role: .cancelAction) { [weak system] in system?.answerInstall(nil) },
                          ], keyRowAlways: false, identifier: "modal.dialog")
  }
}

/// `ExtensionPromptLayout`: a row per permission, with a symbol for what it reaches (Chrome's English messages).
enum TwinExtensionPromptRows {
  static func rows(_ permissions: [String]) -> [PromptCopy.Row] {
    permissions.map { PromptCopy.Row(icon: symbol(for: $0), label: $0) }
  }

  static func symbol(for permission: String) -> String {
    let p = permission.lowercased()
    if p.contains("website") || p.contains("site") { return "globe" }
    if p.contains("history") { return "clock.arrow.circlepath" }
    if p.contains("bookmark") { return "bookmark" }
    if p.contains("download") { return "arrow.down.circle" }
    if p.contains("clipboard") { return "doc.on.clipboard" }
    if p.contains("tab") { return "rectangle.on.rectangle" }
    if p.contains("notification") { return "bell" }
    if p.contains("location") { return "location" }
    if p.contains("communicate") || p.contains("native") { return "app.connected.to.app.below.fill" }
    return "puzzlepiece.extension"
  }
}

/// A card with an extension's own icon as its header (`ExtensionPromptLayout.icon`: `ContentModalIcon.image`, 30 pt,
/// fitted), else the puzzle piece in the accent. The card keeps the icon's room (an empty symbol) and the picture is laid
/// over it.
@MainActor
class TwinExtensionIconCard: TwinG3Modal {
  let card: TwinPromptCard
  private let picture: NSImage?
  private let icon = TwinStillLayer()

  init(card make: (IconSpec) -> TwinPromptCard, picture: NSImage?) {
    self.picture = picture
    card = make(picture == nil ? .symbol("puzzlepiece.extension.fill") : .symbol(""))
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(card)
    icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    icon.zPosition = 10
    layer?.addSublayer(icon)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var fittingSize: NSSize { card.fittingSize }

  override func layout() {
    super.layout()
    card.frame = bounds
    guard let picture else { icon.contents = nil; return }
    let scale = window?.backingScaleFactor ?? 2
    let s = picture.size
    let k = min(30 / max(s.width, 1), 30 / max(s.height, 1))
    let fit = CGSize(width: s.width * k, height: s.height * k)
    icon.contents = picture.layerContents(forContentsScale: scale)
    icon.contentsScale = scale
    icon.contentsGravity = .resizeAspect
    // `TwinPromptCard`'s icon box: 30 pt, 10 pt under the card's 20 pt top.
    icon.frame = CGRect(x: (bounds.width - fit.width) / 2, y: 20 + 10 + (30 - fit.height) / 2, width: fit.width, height: fit.height)
  }
}

/// `ExtensionPermissionsPromptView`: "<name> is off" — its update asks for new permissions; allow and turn on, remove it, or
/// not now.
@MainActor
final class TwinExtensionPermissionsPrompt: TwinExtensionIconCard {
  init(app: AppState, system: ExtensionsSystem, extensionID: String) {
    let info = system.model.info(extensionID)
    let name = info?.name ?? "This extension"
    let permissions = info?.newPermissions ?? []
    let buttons = [
      TwinPromptCard.Button(title: "Allow and turn on", role: .mainAction) { [weak system] in system?.answerNewPermissions(extensionID, allow: true) },
      TwinPromptCard.Button(title: "Remove \(name)", role: .secondaryAction) { [weak system] in
        system?.answerNewPermissions(extensionID, allow: false, remove: true)
      },
      TwinPromptCard.Button(title: "Not now", role: .cancelAction) { [weak system] in system?.answerNewPermissions(extensionID, allow: false) },
    ]
    let rows: NSView? = permissions.isEmpty ? nil : TwinPermissionRows(rows: TwinExtensionPromptRows.rows(permissions), note: nil)
    if let rows { E2EViewFramesTwin.tag(rows, "extension.permissionsPrompt.list") }
    super.init(card: { icon in
      TwinPromptCard(app: app, title: "\(name) is off", iconSpec: icon,
                     text: permissions.isEmpty ? "Its update asks for new permissions." : "Its update asks to:", buttons: buttons, content: rows,
                     contentSpacing: permissions.isEmpty ? nil : 12, identifier: "modal.extensionPermissions")
    }, picture: system.icon(extensionID))
    E2EViewFramesTwin.tag(self, "extension.permissionsPrompt.\(extensionID)")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
}

/// `ExtensionRequestPromptView`: `chrome.permissions.request` ("<name> asks for more" — Allow / Deny) or removing itself
/// ("Remove <name>?" — Keep it / Remove: keeping is the default, removing takes a click).
@MainActor
final class TwinExtensionRequestPrompt: TwinExtensionIconCard {
  init(app: AppState, system: ExtensionsSystem, request: any ExtensionPromptRequest) {
    let name = request.extensionID.flatMap { system.model.info($0)?.name } ?? request.extensionName
    let permissions = request.kind == .permissions
    // Dew's own install's prompt: "Don't allow" is the no, and takes no Esc (Esc closes it with no answer).
    let explicitNo = request is any UnansweredPromptHandling
    let buttons = permissions ? [
      TwinPromptCard.Button(title: "Allow", role: .mainAction) { [weak system] in system?.answerExtensionPrompt(allow: true) },
      TwinPromptCard.Button(title: explicitNo ? "Don't allow" : "Deny", role: .cancelAction, shortcutEnabled: !explicitNo) { [weak system] in
        system?.answerExtensionPrompt(allow: false)
      },
    ] : [
      TwinPromptCard.Button(title: "Keep it", role: .mainAction) { [weak system] in system?.answerExtensionPrompt(allow: false) },
      TwinPromptCard.Button(title: "Remove", role: .mildDanger, shortcutEnabled: false) { [weak system] in system?.answerExtensionPrompt(allow: true) },
    ]
    let rows: NSView? = request.lines.isEmpty ? nil
      : TwinPermissionRows(rows: permissions ? TwinExtensionPromptRows.rows(request.lines)
                                             : request.lines.map { PromptCopy.Row(icon: "puzzlepiece.extension", label: $0) },
                           note: nil)
    // An import's "asks for more" (not installed yet) brings its icon and its own line.
    super.init(card: { icon in
      TwinPromptCard(app: app, title: permissions ? "\(name) asks for more" : "Remove \(name)?", iconSpec: icon,
                     text: request.message ?? (permissions ? (request.lines.isEmpty ? "It asks for new permissions." : "It asks to:")
                                                           : "It's removed from every workspace."),
                     buttons: buttons, content: rows, contentSpacing: request.lines.isEmpty ? nil : 12, identifier: "modal.extensionRequest")
    }, picture: request.iconFile.flatMap { NSImage(contentsOf: $0) } ?? request.extensionID.flatMap { system.icon($0) })
    E2EViewFramesTwin.tag(self, "extension.requestPrompt")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
}

// MARK: - The centred popup

/// `ExtensionPopupCard` (old `ModalView(style: .extension)`): the extension's icon (30 pt) and name (title, bold, two lines,
/// 220 pt at most) 12 pt apart and centred, "Send to side" at the top right; 20 pt under it the popup page at its content
/// size (r8); 20 pt in, on the panel glass (r18, rim 1 pt in) with the panel outline. It places itself: centred down the
/// window (`extraTop`), as today's top padding does.
@MainActor
final class TwinExtensionPopupCard: TwinG3Modal {
  private let app: AppState
  private let system: ExtensionsSystem
  private let extensionID: String
  private let glass: TwinPanelGlass
  private let outline = TwinStillShapeLayer()
  private let icon: TwinExtensionIcon
  private let name = twinG3Label("", font: .boldSystemFont(ofSize: 22), lines: 2)
  private let side = TwinG3GlyphButton(symbol: "rectangle.rightthird.inset.fill", pointSize: 17)
  private let box = TwinExtensionBrowserBox()
  private var observation: TwinObservation?
  /// Its session's page and the name and accent it shows, as `sync` read them (the port rule: `layout()` and
  /// `fittingSize`, which the modal layer's layout asks, read only this).
  private var shown = Shown()

  private struct Shown: Equatable {
    /// nil: no live session for it.
    var contentSize: CGSize?
    var handleID: BrowserID?
    var name = ""
    var accent: NSColor = .accentMain
  }

  init(app: AppState, system: ExtensionsSystem, extensionID: String) {
    self.app = app
    self.system = system
    self.extensionID = extensionID
    glass = TwinPanelGlass(app: app)
    icon = TwinExtensionIcon(system: system, id: extensionID, size: 30)
    icon.showsApproval = false
    super.init(frame: .zero)
    wantsLayer = true
    glass.cornerRadius = 18
    glass.rimInset = 1
    addSubview(glass)
    addSubview(icon)
    addSubview(name)
    side.setTip(app, "Send to side")
    side.action = { [weak system] in system?.movePopup(to: .side) }
    addSubview(side)
    box.cornerRadius = 8
    addSubview(box)
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.zPosition = 5
    layer?.addSublayer(outline)
    observation = TwinObservation(value: { [weak self] in self?.readShown() }, changed: { [weak self] _ in self?.sync() })
    sync()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private var session: ExtensionsSystem.PopupSession? {
    guard let session = system.popup, session.extensionID == extensionID, session.handle != nil else { return nil }
    return session
  }

  private func readShown() -> Shown {
    let session = self.session
    return Shown(contentSize: session?.contentSize, handleID: session?.handle?.id, name: system.model.info(extensionID)?.name ?? "",
                 accent: app.palette.accent)
  }

  private func sync() {
    shown = readShown()
    name.stringValue = shown.name
    icon.fallbackColor = shown.accent
    side.isHidden = system.setSidePopupVisible == nil
    if let handle = session?.handle { box.show(handle, focus: true) } else { box.clear() }
    isHidden = shown.contentSize == nil
    sizeChanged()
  }

  private var pageSize: CGSize { shown.contentSize ?? .zero }

  private var headerHeight: CGFloat {
    name.preferredMaxLayoutWidth = 220
    return max(30, ceil(name.intrinsicContentSize.height))
  }

  override var fittingSize: NSSize {
    guard shown.contentSize != nil else { return .zero }
    return NSSize(width: pageSize.width + 40, height: 20 + headerHeight + 20 + pageSize.height + 20)
  }

  /// `.padding(.top, max(0, (windowHeight - 24 - (height + 180)) / 2))`, on top of the layer's top bar.
  override func extraTop(windowHeight: CGFloat) -> CGFloat {
    max(0, (windowHeight - 24 - (pageSize.height + 180)) / 2)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    glass.frame = bounds
    if !LiquidGlass.isAvailable { glass.fillColor = nil }
    outline.frame = bounds
    outline.path = TwinShapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 17.5)
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
    let h = headerHeight
    let n = name.intrinsicContentSize
    let nameWidth = min(220, ceil(n.width))
    let rowWidth = 30 + 12 + nameWidth
    let x = ((bounds.width - rowWidth) / 2).rounded()
    icon.frame = CGRect(x: x, y: 20 + (h - 30) / 2, width: 30, height: 30)
    name.frame = CGRect(x: x + 30 + 12 - 2, y: 20 + (h - ceil(n.height)) / 2, width: nameWidth + 4, height: ceil(n.height))
    let s = side.glyphSize
    side.frame = CGRect(x: bounds.width - 20 - s.width, y: 20, width: s.width, height: s.height)
    box.frame = CGRect(x: 20, y: 20 + h + 20, width: pageSize.width, height: pageSize.height)
  }
}

// MARK: - The side popup and the side panel

/// `ExtensionSidePopupView`: the popup docked in the right panel: "‹ Back" (to the manager), the name and its icon
/// (title 2, bold, centred), "Back to its icon"; 10 pt above and below; then the page at min(panel, its size), at the
/// top, r8. 15 × 20 pt in; the panel colour behind it before macOS 26. Gone back to its icon while the panel slides
/// shut (`ExtensionsSystem.leavingSide`): as it was, the page left in the popover and its mirror under the box, no clicks.
@MainActor
final class TwinExtensionSidePopup: NSView {
  private let app: AppState
  private let system: ExtensionsSystem
  private let back = TwinG3TextButton(title: "Back", symbol: "chevron.left", spacing: 4)
  private let name = twinG3Label("", font: .boldSystemFont(ofSize: 17), alignment: .center, lines: 2)
  private let icon: TwinExtensionIcon
  private let toIcon = TwinG3GlyphButton(symbol: "rectangle.inset.topleft.filled", pointSize: 17)
  private let box = TwinExtensionBrowserBox()
  private var observation: TwinObservation?
  /// The docked session's page size (nil: none docked) and the panel colour, as `sync` read them (the port rule).
  private var shownContentSize: CGSize?
  private var background: NSColor = .staticBackground

  /// What it shows, value-compared: a write of the same size, page or colour lays nothing out.
  private struct Shown: Equatable {
    var extensionID: String?
    var contentSize: CGSize?
    var handleID: BrowserID?
    /// Docked (not sliding shut after going back to its icon).
    var live = true
    var name = ""
    var background: NSColor = .staticBackground
    var accent: NSColor = .accentMain
  }

  init(app: AppState, system: ExtensionsSystem) {
    self.app = app
    self.system = system
    icon = TwinExtensionIcon(system: system, id: "", size: 20)
    icon.showsApproval = false
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 8
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    back.action = { [weak system] in system?.closePopup(returnToManager: true) }
    toIcon.setTip(app, "Back to its icon")
    toIcon.action = { [weak system] in system?.movePopup(to: .anchored) }
    E2EViewFramesTwin.tag(toIcon, "extension.side.backToIcon")
    E2EViewFramesTwin.tag(box, "extension.side.page")
    box.cornerRadius = 8
    for view in [back, name, icon, toIcon, box] as [NSView] { addSubview(view) }
    observation = TwinObservation(value: { [weak self] in self?.readShown() }, changed: { [weak self] _ in self?.sync() })
    sync()
  }

  private func readShown() -> Shown {
    let session = self.session
    let leaving = session.flatMap { $0.placement == .side ? nil : system.leavingSide }
    return Shown(extensionID: session?.extensionID, contentSize: leaving?.contentSize ?? session?.contentSize,
                 handleID: session?.handle?.id, live: leaving == nil,
                 name: session.flatMap { system.model.info($0.extensionID)?.name } ?? "", background: app.palette.background,
                 accent: app.palette.accent)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The docked popup, or the one that has just gone back to its icon while the panel slides shut, or the one going after
  /// its ‹ Back (`ExtensionsSystem.backClosing`: as it was until its page closes).
  private var session: ExtensionsSystem.PopupSession? {
    guard let session = system.popup ?? system.backClosing?.session, session.handle != nil,
          session.placement == .side || system.leavingSide?.extensionID == session.extensionID else { return nil }
    return session
  }

  /// No clicks while it slides shut, or while it goes after its ‹ Back.
  override func hitTest(_ point: NSPoint) -> NSView? { live && !retiring ? super.hitTest(point) : nil }
  private var live = true
  /// Going after its ‹ Back (`ExtensionsSystem.backClosing`, `TwinExtensionsSideSlot`): out of sight under the Extensions
  /// list, out of the pointer's and VoiceOver's reach.
  var retiring = false
  override func isAccessibilityElement() -> Bool { retiring ? false : super.isAccessibilityElement() }
  override func accessibilityChildren() -> [Any]? { retiring ? [] : super.accessibilityChildren() }
  override func accessibilityHitTest(_ point: NSPoint) -> Any? { retiring ? nil : super.accessibilityHitTest(point) }

  private func sync() {
    let now = readShown()
    background = now.background
    icon.fallbackColor = now.accent
    needsLayout = true
    guard let session, let handle = session.handle else {
      shownContentSize = nil
      box.clear()
      for view in subviews { view.isHidden = true }
      return
    }
    shownContentSize = now.contentSize
    for view in subviews { view.isHidden = false }
    name.stringValue = now.name
    icon.id = session.extensionID
    live = now.live
    // Sliding shut: the page is in the popover now, its mirror under where it was (`ExtensionPageMirror.showUnderPage`).
    if now.live { box.show(handle, focus: true) }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    layer?.backgroundColor = LiquidGlass.isAvailable ? nil : background.cgColor(in: effectiveAppearance)
    guard let contentSize = shownContentSize else { return }
    let inner = bounds.insetBy(dx: 20, dy: 15)
    let b = back.fittingSize
    let t = toIcon.glyphSize
    name.preferredMaxLayoutWidth = max(0, inner.width - b.width - t.width - 16 - 26)
    let n = name.intrinsicContentSize
    let rowHeight = max(b.height, ceil(n.height), 20, t.height)
    back.frame = CGRect(x: inner.minX, y: inner.minY + 10 + (rowHeight - b.height) / 2, width: b.width, height: b.height)
    toIcon.frame = CGRect(x: inner.maxX - t.width, y: inner.minY + 10 + (rowHeight - t.height) / 2, width: t.width, height: t.height)
    let titleWidth = min(ceil(n.width), name.preferredMaxLayoutWidth) + 6 + 20
    let tx = (inner.midX - titleWidth / 2).rounded()
    name.frame = CGRect(x: tx - 2, y: inner.minY + 10 + (rowHeight - ceil(n.height)) / 2, width: titleWidth - 26 + 4, height: ceil(n.height))
    icon.frame = CGRect(x: tx + titleWidth - 20, y: inner.minY + 10 + (rowHeight - 20) / 2, width: 20, height: 20)
    let top = inner.minY + 10 + rowHeight + 10
    let room = CGSize(width: inner.width, height: max(0, inner.maxY - top))
    let page = CGSize(width: min(room.width, contentSize.width), height: min(room.height, contentSize.height))
    box.frame = CGRect(x: (inner.midX - page.width / 2).rounded(), y: top, width: page.width, height: page.height)
  }
}

/// `ExtensionSidePanelView`: an extension's side panel (`chrome.sidePanel`) in the right panel, its page filling it 6 pt in
/// (r8), not taking the keyboard; the panel colour behind it before macOS 26.
@MainActor
final class TwinExtensionSidePanel: NSView {
  private let app: AppState
  private let system: ExtensionsSystem
  private let extensionID: String
  private let box = TwinExtensionBrowserBox()
  private var observation: TwinObservation?

  init(app: AppState, system: ExtensionsSystem, extensionID: String) {
    self.app = app
    self.system = system
    self.extensionID = extensionID
    super.init(frame: .zero)
    wantsLayer = true
    box.cornerRadius = 8
    addSubview(box)
    E2EViewFramesTwin.tag(box, "extension.sidePanel.page")
    setAccessibilityIdentifier("extension.sidePanel")
    observation = TwinObservation(value: { [weak self] in self?.system.sidePanels.shownSession(extensionID)?.handle.id },
                                  changed: { [weak self] _ in self?.sync() })
    background = app.palette.background
    paletteObservation = TwinObservation(value: { [weak app] in app?.palette.background }, changed: { [weak self] _ in
      guard let self else { return }
      self.background = self.app.palette.background
      self.needsLayout = true
    })
    sync()
  }

  /// The panel colour (before macOS 26), read by `paletteObservation` (the port rule).
  private var background: NSColor = .staticBackground
  private var paletteObservation: TwinObservation?

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Today's `ExtensionSidePanelView` sets `extension.sidePanel` on a container that isn't an element: the panel's page
  /// carries it (an AppKit view SwiftUI hosts reads a container's id: the raccoon game's web view, axids 26 Nov).
  override func accessibilityChildren() -> [Any]? {
    TwinAccessibility.identified(accessibilityIdentifier(), super.accessibilityChildren() ?? [])
  }

  override var isFlipped: Bool { true }

  private func sync() {
    if let session = system.sidePanels.shownSession(extensionID) {
      box.isHidden = false
      box.show(session.handle, focus: false)
    } else {
      box.clear()
      box.isHidden = true
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    layer?.backgroundColor = LiquidGlass.isAvailable ? nil : background.cgColor(in: effectiveAppearance)
    box.frame = bounds.insetBy(dx: 6, dy: 6)
  }
}

/// `ExtensionSidePanelTitle`: the extension's icon (16 pt) and name (13 pt semibold, primary, one line, cut off) 6 pt apart,
/// 6 pt in, at the left of the side card's toolbar band while its side panel shows.
@MainActor
final class TwinExtensionSidePanelTitle: NSView {
  private let system: ExtensionsSystem
  private let icon: TwinExtensionIcon
  private let name = twinG3Label("", font: .systemFont(ofSize: 13, weight: .semibold), lines: 1)
  private var observation: TwinObservation?
  private weak var app: AppState?

  /// The name and the puzzle piece's accent, value-compared.
  private struct Shown: Equatable {
    var name = ""
    var accent: NSColor = .accentMain
  }

  init(app: AppState, system: ExtensionsSystem, extensionID: String) {
    self.system = system
    self.app = app
    icon = TwinExtensionIcon(system: system, id: extensionID, size: 16)
    icon.showsApproval = false
    super.init(frame: .zero)
    addSubview(icon)
    addSubview(name)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("extension.sidePanel.title")
    E2EViewFramesTwin.tag(self, "extension.sidePanel.title")
    observation = TwinObservation(value: { [weak self] in self?.read(extensionID) }, changed: { [weak self] _ in self?.update(extensionID) })
    update(extensionID)
  }

  private func read(_ id: String) -> Shown {
    Shown(name: system.model.info(id)?.name ?? "", accent: app?.palette.accent ?? .accentMain)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private func update(_ id: String) {
    let shown = read(id)
    name.stringValue = shown.name
    icon.fallbackColor = shown.accent
    setAccessibilityLabel(name.stringValue)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    icon.frame = CGRect(x: 6, y: (bounds.height - 16) / 2, width: 16, height: 16)
    let n = name.intrinsicContentSize
    name.frame = CGRect(x: 6 + 16 + 6 - 2, y: (bounds.height - n.height) / 2, width: max(0, min(n.width, bounds.width - 28 + 4)), height: n.height)
  }
}

/// A text button with a leading symbol (`.buttonStyle(.basic)`: body, primary; at 70 %, 90 % hovered, 100 % pressed, on an
/// interactive spring).
@MainActor
final class TwinG3TextButton: NSView {
  /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  var action: (() -> Void)?
  /// A `TwinLabel`: its natural width holds the cell's 2 pt either side (a plain label cut "Back" short on macOS 26).
  private let label = TwinLabel(labelWithString: "")
  private let glyph = TwinStillLayer()
  private let symbol: String?
  private let spacing: CGFloat
  private var hovering = false
  private var pressed = false
  private var tracking: NSTrackingArea?

  init(title: String, symbol: String?, spacing: CGFloat, font: NSFont = .systemFont(ofSize: 13)) {
    self.symbol = symbol
    self.spacing = spacing
    super.init(frame: .zero)
    wantsLayer = true
    layer?.opacity = 0.7
    label.stringValue = title
    label.font = font
    addSubview(label)
    layer?.addSublayer(glyph)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(title)
    TwinPointer.button(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func symbolImage() -> TwinSymbols.Rendered? {
    symbol.flatMap { TwinSymbols.image($0, pointSize: label.font?.pointSize ?? 13, color: .labelColor, appearance: effectiveAppearance,
                                       scale: window?.backingScaleFactor ?? 2) }
  }

  override var fittingSize: NSSize {
    let l = label.intrinsicContentSize
    let g = symbolImage()?.size ?? .zero
    return NSSize(width: (g.width > 0 ? g.width + spacing : 0) + l.width - 4, height: max(l.height, g.height))
  }

  override func layout() {
    super.layout()
    var x: CGFloat = 0
    if let g = symbolImage() {
      TwinSymbols.clear(glyph); glyph.contents = g.image
      glyph.contentsScale = g.scale
      glyph.frame = CGRect(x: 0, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
      x = g.size.width + spacing
    }
    let l = label.intrinsicContentSize
    label.frame = CGRect(x: x - 2, y: (bounds.height - l.height) / 2, width: l.width, height: l.height)
  }

  /// `BasicButtonStyle.opacity` on an interactive spring.
  private func restyle() {
    guard let layer else { return }
    let opacity: CGFloat = hovering ? (pressed ? 1 : 0.9) : 0.7
    if layer.opacity != Float(opacity) { TwinLayerMotion.set(layer, "opacity", to: opacity, animation: AnimationPolicy.app(.interactiveSpring())) }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovering = true; restyle() }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; restyle() }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { pressed = true; restyle() }
  // Pointer action: none — a button
  override func mouseDragged(with event: NSEvent) {
    let inside = bounds.contains(convert(event.locationInWindow, from: nil))
    if inside != pressed { pressed = inside; restyle() }
  }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    let inside = bounds.contains(convert(event.locationInWindow, from: nil))
    pressed = false
    restyle()
    if inside { action?() }
  }
  override func accessibilityPerformPress() -> Bool { action?(); return true }
}

// MARK: - The anchored popup

/// `ExtensionPopoverLayout`: the popup's card under its icon with the arrow at it, at least `ExtensionsSystem.popupMinWidth`
/// wide, kept inside the window; without its icon on screen, under the top bar on the left, no arrow.
struct TwinExtensionPopoverLayout: Equatable {
  static let headerHeight: CGFloat = 38
  static let arrowSize = CGSize(width: 20, height: 9)
  static let margin: CGFloat = 8
  static let arrowInset: CGFloat = 28
  static let cornerRadius: CGFloat = 12

  var card: CGRect
  var arrowX: CGFloat?
  var page: CGSize
  var maxPage: CGSize

  static func make(anchor: CGRect?, content: CGSize, window: CGSize, topBarBottom: CGFloat) -> Self {
    let anchor = anchor.flatMap { a in
      a.maxX > 0 && a.minX < window.width && a.maxY > 0 && a.minY < window.height ? a : nil
    }
    let top = anchor.map { $0.maxY + arrowSize.height + 2 } ?? topBarBottom + margin
    let maxPage = CGSize(width: max(0, window.width - 2 * margin), height: max(0, window.height - margin - top - headerHeight))
    let width = min(max(ExtensionsSystem.popupMinWidth, content.width), maxPage.width)
    let height = min(content.height, maxPage.height)
    var x = margin
    var arrowX: CGFloat?
    if let anchor {
      x = min(max(margin, anchor.midX - arrowInset), window.width - margin - width)
      let edge = cornerRadius + arrowSize.width / 2
      arrowX = min(max(anchor.midX - x, edge), width - edge)
    }
    return Self(card: CGRect(x: x, y: top, width: width, height: headerHeight + height), arrowX: arrowX,
                page: CGSize(width: width, height: height), maxPage: maxPage)
  }

  /// `ExtensionPopoverShape`: the card's rounded rect and the arrow on its top edge, pointing up at `arrowX`.
  static func path(card rect: CGRect, arrowX: CGFloat?) -> CGPath {
    let path = CGMutablePath()
    path.addPath(TwinShapes.continuous(rect, radius: cornerRadius))
    guard let arrowX else { return path }
    let x = rect.minX + arrowX
    let half = arrowSize.width / 2
    let tipY = rect.minY - arrowSize.height
    let arrow = CGMutablePath()
    arrow.move(to: CGPoint(x: x - half, y: rect.minY + 1))
    arrow.addCurve(to: CGPoint(x: x - 2, y: tipY + 1), control1: CGPoint(x: x - half + 4, y: rect.minY + 1), control2: CGPoint(x: x - 4, y: tipY + 3))
    arrow.addQuadCurve(to: CGPoint(x: x + 2, y: tipY + 1), control: CGPoint(x: x, y: tipY - 0.5))
    arrow.addCurve(to: CGPoint(x: x + half, y: rect.minY + 1), control1: CGPoint(x: x + 4, y: tipY + 3), control2: CGPoint(x: x + half - 4, y: rect.minY + 1))
    arrow.closeSubpath()
    return path.union(arrow)
  }
}

/// `ExtensionAnchoredPopupLayer`: over the window (above the pages and the floating sidebar, under modals) while a popup
/// hangs from its icon: the card, and a monitor that closes it on a click elsewhere in the window (the click still goes
/// through) or Esc (not while an input method composes, nor while a modal or a dialog is up). Takes clicks on the card only.
@MainActor
final class TwinExtensionAnchoredPopupLayer: NSView {
  private let app: AppState
  private let system: ExtensionsSystem
  private let cardShadow = TwinCardShadow(style: .glassPanel)
  private var card: TwinExtensionPopoverCard?
  private var layoutNow: TwinExtensionPopoverLayout?
  /// The top bar's bottom in the window (the popup sits under it when its icon isn't on screen).
  var topBarBottom: CGFloat = 0 { didSet { if topBarBottom != oldValue { needsLayout = true } } }
  private var monitor: Any?
  private var observation: TwinObservation?
  private var maxPage: CGSize?
  /// The popup hanging from its icon in this window, as `observation` read it (the port rule: `layout()` reads only this).
  private var shown = Shown()
  /// Its page (`Shown` compares its id).
  private var shownHandle: (any BrowserHandle)?

  private struct Shown: Equatable {
    var extensionID: String?
    var handleID: BrowserID?
    var contentSize: CGSize = .zero
    var anchor: CGRect?
  }

  init(app: AppState, system: ExtensionsSystem) {
    self.app = app
    self.system = system
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(cardShadow)
    observation = TwinObservation(value: { [weak self] in self?.readShown() }, changed: { [weak self] _ in self?.takeShown() })
    takeShown()
  }

  private func readShown() -> Shown {
    guard let session, let handle = session.handle else { return Shown() }
    return Shown(extensionID: session.extensionID, handleID: handle.id, contentSize: session.contentSize, anchor: system.popupAnchor)
  }

  private func takeShown() {
    shown = readShown()
    shownHandle = session?.handle
    needsLayout = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The window's size and the top bar's bottom.
  func place(size: CGSize, topBarBottom: CGFloat) {
    self.topBarBottom = topBarBottom
    frame = CGRect(origin: .zero, size: size)
    needsLayout = true
  }

  private var session: ExtensionsSystem.PopupSession? {
    guard !app.requiresSignIn, app.isActiveWindow, let session = system.popup, session.placement == .anchored, session.handle != nil else { return nil }
    return session
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let card, !card.isHidden else { return nil }
    let local = convert(point, from: superview)
    return card.frame.contains(local) ? super.hitTest(point) : nil
  }

  override func layout() {
    super.layout()
    guard let extensionID = shown.extensionID, let handle = shownHandle else {
      card?.removeFromSuperview()
      card = nil
      layoutNow = nil
      cardShadow.isHidden = true
      stopMonitor()
      return
    }
    let layout = TwinExtensionPopoverLayout.make(anchor: shown.anchor, content: shown.contentSize, window: bounds.size, topBarBottom: topBarBottom)
    layoutNow = layout
    if maxPage != layout.maxPage {
      maxPage = layout.maxPage
      // `.onChange(of: layout.maxPage)`: after the update, not from inside the layout pass (the port rule).
      let size = layout.maxPage
      DispatchQueue.main.async { [weak self] in
        guard let self, self.maxPage == size else { return }
        self.system.updatePopupMaxSize(size)
      }
    }
    if card == nil || card?.extensionID != extensionID {
      card?.removeFromSuperview()
      let view = TwinExtensionPopoverCard(app: app, system: system, extensionID: extensionID)
      addSubview(view)
      card = view
    }
    let arrow = TwinExtensionPopoverLayout.arrowSize.height
    card?.frame = CGRect(x: layout.card.minX, y: layout.card.minY - arrow, width: layout.card.width, height: layout.card.height + arrow)
    card?.show(handle, layout: layout)
    // `GlassPanelShadow(shape:)` around the card (from macOS 26; before it, the card's high elevation).
    cardShadow.frame = bounds
    if LiquidGlass.isAvailable {
      cardShadow.isHidden = false
      // Near the window's sides and bottom (`margin` at the tallest) its shadow fades out within the room left there
      // (`panelShadowRoom`).
      let room = TwinShadowFade(leading: layout.card.minX, bottom: bounds.height - layout.card.maxY, trailing: bounds.width - layout.card.maxX)
      cardShadow.show([TwinCardShadow.Card(rect: layout.card, cornerRadius: TwinExtensionPopoverLayout.cornerRadius,
                                       coverRadius: TwinExtensionPopoverLayout.cornerRadius)], fade: room, animation: nil)
    } else {
      cardShadow.isHidden = true
    }
    startMonitor()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { stopMonitor() } else { needsLayout = true }
  }

  private func startMonitor() {
    guard monitor == nil else { return }
    // Pointer action: none — a click outside closes the popup
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
      guard let self else { return event }
      return self.handle(event)
    }
  }

  private func stopMonitor() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }

  private func handle(_ event: NSEvent) -> NSEvent? {
    // Esc is its only key: any other goes on before the window and modal checks (`DEW_KEY_PATH_FULL=1`: after them),
    // as today's `ExtensionPopoverEventMonitor`.
    if !KeyPathSwitch.full, event.type == .keyDown, event.keyCode != 53 { return event }
    guard let window, event.window === window, let layout = layoutNow,
          !(system.env.modals.modal != nil || system.context.isShowingUIModal) else { return event }
    if event.type == .keyDown {
      guard event.keyCode == 53 else { return event }  // Esc
      if let input = window.firstResponder as? NSTextInputClient, input.hasMarkedText() { return event }
      system.closePopup(refocusPage: true)
      return nil
    }
    let point = convert(event.locationInWindow, from: nil)
    let arrow = TwinExtensionPopoverLayout.arrowSize.height
    let popover = CGRect(x: layout.card.minX, y: layout.card.minY - arrow, width: layout.card.width, height: layout.card.height + arrow)
    if popover.contains(point) || system.popupAnchor?.contains(point) == true { return event }
    system.closePopup(refocusPage: false)
    return event
  }
}

/// `ExtensionPopoverCard`: the popover's look (the frame's glass, filled with the theme's background, in the card-and-arrow
/// shape, with the glass panel's shadow; a 0.5 pt edge of primary at 12 %): a 38 pt header (the icon, 16 pt, and the name,
/// 13 pt semibold, 8 pt apart, 12 pt in; "Send to side" when it can dock, and Close, 26 pt each, 6 pt from the right),
/// a 1 pt line of primary at 8 %, then the page edge to edge (its bottom corners rounded).
///
/// The glass takes the arrow through a mask over Apple's glass view (SwiftUI's `glassEffect(in:)` takes the shape itself).
/// The line under the header is lifted over the glass host's fill, as the edge is: a layer added by hand sits under the
/// subviews' layers, so it lay under the fill and didn't show.
@MainActor
final class TwinExtensionPopoverCard: NSView {
  let extensionID: String
  private let app: AppState
  private let system: ExtensionsSystem
  /// Flipped as the card is: its mask and fill take the card's top-down path. A plain (unflipped) host laid them out
  /// bottom-up, so the glass and fill covered the strip above the card as a second, taller card and the arrow hung
  /// from the bottom, under the page, leaving only the edge's small arrow above.
  private let glassHost = TwinExtensionSuggestionsFlipped()
  private let elevation = TwinG3Elevation(high: true)
  private var glass: NSView?
  private let fill = TwinStillShapeLayer()
  private let glassMask = TwinStillShapeLayer()
  private let edge = TwinStillShapeLayer()
  private let icon: TwinExtensionIcon
  private let name = twinG3Label("", font: .systemFont(ofSize: 13, weight: .semibold), lines: 1)
  private let toSide = TwinG3GlyphButton(symbol: "rectangle.rightthird.inset.filled", pointSize: 12, weight: .semibold)
  private let close = TwinG3GlyphButton(symbol: "xmark", pointSize: 12, weight: .semibold)
  private let line = TwinStillLayer()
  private let box = TwinExtensionBrowserBox()

  init(app: AppState, system: ExtensionsSystem, extensionID: String) {
    self.app = app
    self.system = system
    self.extensionID = extensionID
    icon = TwinExtensionIcon(system: system, id: extensionID, size: 16)
    icon.showsApproval = false
    super.init(frame: .zero)
    wantsLayer = true
    glassHost.wantsLayer = true
    glassHost.layer?.mask = glassMask
    if #available(macOS 26, *) {
      let view = TwinGlassView()
      glassHost.addSubview(view)
      glass = view
    }
    glassHost.layer?.addSublayer(fill)
    addSubview(glassHost)
    if let host = layer { elevation.install(in: host) }
    for layer in [fill, glassMask, edge, line] as [CALayer] { layer.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(), "fillColor": NSNull()] }
    edge.fillColor = nil
    edge.lineWidth = 0.5
    edge.zPosition = 20
    line.zPosition = 20
    layer?.addSublayer(edge)
    layer?.addSublayer(line)
    addSubview(icon)
    addSubview(name)
    for (button, help) in [(toSide, "Send to side"), (close, "Close")] {
      button.style = .standard(hovered: NSColor.labelColor.opacity(0.08), pressed: NSColor.labelColor.opacity(0.05))
      button.setTip(app, help)
      addSubview(button)
    }
    toSide.action = { [weak system] in system?.movePopup(to: .side) }
    close.action = { [weak system] in system?.closePopup(refocusPage: true) }
    E2EViewFramesTwin.tag(toSide, "extension.popover.sendToSide")
    box.cornerRadius = TwinExtensionPopoverLayout.cornerRadius
    box.roundsTopCorners = false
    addSubview(box)
    // The card's frame, without the arrow above it (`.e2eFrame("extension.popover")` on the card).
    cardProbe.isHidden = false
    addSubview(cardProbe)
    E2EViewFramesTwin.tag(cardProbe, "extension.popover")
    observation = TwinObservation(value: { [weak self] in self?.readLook() }, changed: { [weak self] _ in self?.takeLook() })
    takeLook()
  }

  private let cardProbe = PassThrough()
  /// The name, whether it can dock and the theme's colours, read by `observation` (the port rule: not in `layout()`, nor
  /// in `show`, which the layer's layout calls).
  private var look = Look()
  private var observation: TwinObservation?

  private struct Look: Equatable {
    var name = ""
    var canDock = false
    var colors = TwinPaletteColors()
  }

  private func readLook() -> Look {
    Look(name: system.model.info(extensionID)?.name ?? "", canDock: system.canDockPopup, colors: TwinPaletteColors(app.palette))
  }

  private func takeLook() {
    look = readLook()
    name.stringValue = look.name
    icon.fallbackColor = look.colors.accent
    toSide.isHidden = !look.canDock
    needsLayout = true
  }

  final class PassThrough: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var shown: TwinExtensionPopoverLayout?

  func show(_ handle: any BrowserHandle, layout: TwinExtensionPopoverLayout) {
    shown = layout
    box.show(handle, focus: true)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    guard let layout = shown else { return }
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let arrow = TwinExtensionPopoverLayout.arrowSize.height
    let card = CGRect(x: 0, y: arrow, width: bounds.width, height: bounds.height - arrow)
    cardProbe.frame = card
    let path = TwinExtensionPopoverLayout.path(card: card, arrowX: layout.arrowX)
    glassHost.frame = bounds
    glassMask.frame = bounds
    glassMask.path = path
    // Before macOS 26 the card and its arrow carry the high elevation (`shape.fill(…).withElevation(.high)`).
    elevation.show(LiquidGlass.isAvailable ? nil : path, in: bounds)
    fill.frame = bounds
    fill.path = path
    if let glass {
      glass.frame = bounds
      if #available(macOS 26, *) { (glass as? TwinGlassView)?.cornerRadius = TwinExtensionPopoverLayout.cornerRadius }
      let opacity = look.colors.incognito ? InkGlass.glassFillOpacity : Palette.glassFillOpacity(dark: dark)
      fill.fillColor = look.colors.background.opacity(opacity).cgColor(in: appearance)
    } else {
      fill.fillColor = look.colors.background.cgColor(in: appearance)
    }
    edge.frame = bounds
    edge.path = path
    edge.strokeColor = NSColor.labelColor.opacity(0.12).cgColor(in: appearance)
    // The header.
    let header = TwinExtensionPopoverLayout.headerHeight
    icon.frame = CGRect(x: 12, y: card.minY + (header - 16) / 2, width: 16, height: 16)
    var right = bounds.width - 6
    close.frame = CGRect(x: right - 26, y: card.minY + (header - 26) / 2, width: 26, height: 26)
    right -= 26
    if !toSide.isHidden {
      toSide.frame = CGRect(x: right - 8 - 26, y: card.minY + (header - 26) / 2, width: 26, height: 26)
      right -= 8 + 26
    }
    let n = name.intrinsicContentSize
    let nx: CGFloat = 12 + 16 + 8
    name.frame = CGRect(x: nx - 2, y: card.minY + (header - n.height) / 2, width: max(0, min(n.width, right - 4 - nx + 4)), height: n.height)
    line.frame = CGRect(x: 0, y: card.minY + header, width: bounds.width, height: 1)
    line.backgroundColor = NSColor.labelColor.opacity(0.08).cgColor(in: appearance)
    box.frame = CGRect(x: 0, y: card.minY + header + 1, width: layout.page.width, height: max(0, layout.page.height - 1))
  }
}
