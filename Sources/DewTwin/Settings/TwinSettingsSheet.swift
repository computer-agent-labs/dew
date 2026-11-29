import AppKit
import CoreImage
import DewCore

/// A sheet over Settings (UI/Preferences/SettingsSheet.swift's `SettingsSheet`, in AppKit). Settings stays open under
/// it, blurred, dimmed and out of reach; closing the sheet leaves Settings on the same tab. It's the one way Settings
/// shows a sub-view: Waypoints, Website data, Site Search, Agent access, and every question a Settings row asks. It's
/// Settings' own layer (`TwinPreferences.present(sheet:)`), not a second modal in `ModalCenter`; Esc and a click on the
/// window's backdrop reach it first through `ModalCenter.childClickOut`.
@MainActor
struct TwinSettingsSheet {
  enum Kind {
    /// A panel of rows: a title and ✕ on top, `content` under them (it scrolls itself when it needs to), then `footer`
    /// (its height at a width).
    case panel(title: String, content: NSView, footer: (view: NSView, height: (CGFloat) -> CGFloat)?)
    /// A confirmation, in the app's alert look. Like the alert it replaces, a click outside does nothing and Esc runs its
    /// Cancel button.
    case dialog(SensitiveOperation)
    /// Dew's sign-in card (`TwinSignInModal`, with a close), over Settings: it replaced Settings (Sign in
    /// as a sheet, Import stays its own window). Esc and a click outside close it, as they closed the card before.
    case signIn
  }

  let id: String
  let kind: Kind
  /// This presentation of the sheet (another of the same `id` is another token).
  let token = UUID()
  /// A grey line under the title: what the sheet is for (it was each sub-page's intro line).
  var subtitle: String?
  /// The sub-page it shows, for `dew ui state` (`ModalCenter.shownPreferencesCategory`).
  var category: PreferencesCategory?
  /// Runs after the sheet closes, however it closes (✕, Esc, a click outside, a dialog's button).
  var onClose: (() -> Void)?
}

/// `SettingsSheetMetrics`: every panel one size (as wide as Settings' cards, as tall as the page less 14 pt); Settings
/// behind a sheet blurred 7 pt and dimmed 12 %.
enum TwinSettingsSheetMetrics {
  static let panelWidth: CGFloat = 744
  static let panelHeight: CGFloat = 456
  static let blurRadius: CGFloat = 7
  static let dimOpacity: CGFloat = 0.12
}

/// `PreferencesModalView`'s statics that shared code asks (DewCommands+Screen's `personsReading`): the tab a sub-page's
/// sheet opens over.
@MainActor
enum PreferencesModalView {
  /// The tab a sub-page's sheet opens over; nil, `category` is a tab of its own.
  static func sheetHost(_ category: PreferencesCategory) -> PreferencesCategory? {
    switch category {
    case .siteSearch: return .general
    case .websiteSettings(.manageWebsiteData): return .websiteSettings(.settings)
    case .agentAccess: return PreferencesCategory.agentAccessHost
    default: return nil
    }
  }
}

/// Waypoints' words (LinkRulesSection.swift's `LinkRulesCopy`; 2026-11-17: link rules are "waypoints").
enum TwinLinkRulesCopy {
  static let title = "Waypoints"
  static let subtitle = "Send matching links from other apps to the workspace you pick."
  static let empty = "No waypoints yet. Add one below, or switch on “Remember” in a link’s mini-window."

  /// "None yet", "1 waypoint", "3 waypoints · 1 paused".
  static func summary(count: Int, paused: Int) -> String {
    guard count > 0 else { return "None yet" }
    let rules = count == 1 ? "1 waypoint" : "\(count) waypoints"
    return paused > 0 ? "\(rules) · \(paused) paused" : rules
  }

  @MainActor static func summary(_ context: any CommandContext) -> String {
    let archived = Set(context.archivedWorkspaces.map(\.id))
    return summary(count: context.linkRules.count, paused: context.linkRules.filter { archived.contains($0.workspaceID) }.count)
  }
}

/// A panel sheet (`SettingsPanelSheet`): the title (15 pt semibold) and its grey subtitle (12 pt), ✕ on the cards' right
/// edge, the content 20 pt in, the footer at the bottom 12 pt under it, 20 pt from the sheet's edge; on Settings' glass
/// with its outline, a primary 12 % edge and a soft shadow (black 25 %, 24 pt, 10 pt down).
@MainActor
final class TwinSettingsPanelSheet: NSView {
  private let shadowLayer = TwinStillShapeLayer()
  private let glass: TwinPanelGlass
  /// `panelOverlay`'s clip, 1 pt in, as Settings' own (`TwinPreferences.glassClip`).
  private let glassClip = NSView()
  private let edge = TwinStillShapeLayer()
  private let title = TwinLabel(labelWithString: "")
  private let subtitle = TwinWrapLabel(wrappingLabelWithString: "")
  private let close = CloseX()
  private let content: NSView
  private let footer: (view: NSView, height: (CGFloat) -> CGFloat)?

  init(app: AppState, id: String, title: String, subtitle: String?, content: NSView,
       footer: (view: NSView, height: (CGFloat) -> CGFloat)?, close: @escaping () -> Void) {
    glass = TwinPanelGlass(app: app)
    self.content = content
    self.footer = footer
    super.init(frame: CGRect(x: 0, y: 0, width: TwinSettingsSheetMetrics.panelWidth, height: TwinSettingsSheetMetrics.panelHeight))
    wantsLayer = true
    layer?.masksToBounds = false
    for l in [shadowLayer, edge] { l.actions = ["path": NSNull(), "shadowPath": NSNull(), "strokeColor": NSNull()] }
    layer?.addSublayer(shadowLayer)
    glass.cornerRadius = SettingsMetrics.sheetRadius
    glass.rimInset = 1
    glassClip.wantsLayer = true
    glassClip.layer?.masksToBounds = true
    glassClip.layer?.cornerCurve = .continuous
    glassClip.addSubview(glass)
    addSubview(glassClip)
    self.title.stringValue = title
    self.title.font = .systemFont(ofSize: 15, weight: .semibold)
    self.title.setAccessibilityRole(.staticText)
    addSubview(self.title)
    self.subtitle.stringValue = subtitle ?? ""
    self.subtitle.font = .systemFont(ofSize: 12)
    self.subtitle.isSelectable = false
    self.subtitle.isHidden = subtitle == nil
    addSubview(self.subtitle)
    self.close.action = close
    addSubview(self.close)
    addSubview(content)
    if let footer { addSubview(footer.view) }
    edge.fillColor = nil
    edge.lineWidth = 1
    edge.zPosition = 6
    layer?.addSublayer(edge)
    E2EViewFramesTwin.tag(self, "preferences.sheet")
    E2EViewFramesTwin.tag(self, "preferences.sheet.\(id)")
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var fittingSize: NSSize { NSSize(width: TwinSettingsSheetMetrics.panelWidth, height: TwinSettingsSheetMetrics.panelHeight) }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let shape = TwinShapes.continuous(bounds, radius: SettingsMetrics.sheetRadius)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shadowLayer.frame = bounds
    shadowLayer.path = nil
    shadowLayer.shadowPath = shape
    shadowLayer.shadowColor = NSColor.black.cgColor
    shadowLayer.shadowOpacity = 0.25
    shadowLayer.shadowRadius = 24
    // 10 pt DOWN: this view is flipped, so its layer's y runs down (−10 drew it up).
    shadowLayer.shadowOffset = TwinShadow.offset(down: 10, for: shadowLayer)
    // Only outside the sheet: a `shadowPath` shadow is drawn under the whole shape, and the glass over it lets it through
    // (light sheets read 242,239,237 for today's 251,248,245; dark hid it). SwiftUI's `.shadow` shows none inside.
    let outside = CAShapeLayer()
    let around = CGMutablePath()
    around.addRect(bounds.insetBy(dx: -80, dy: -80))
    around.addPath(shape)
    outside.path = around
    outside.fillRule = .evenOdd
    shadowLayer.mask = outside
    edge.frame = bounds
    edge.path = TwinShapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: SettingsMetrics.sheetRadius - 0.5)
    edge.strokeColor = NSColor.labelColor.opacity(0.12).cgColor(in: appearance)
    CATransaction.commit()
    glassClip.frame = bounds.insetBy(dx: 1, dy: 1)
    glassClip.layer?.cornerRadius = SettingsMetrics.sheetRadius - 1
    glass.frame = CGRect(x: -1, y: -1, width: bounds.width, height: bounds.height)
    let inner = bounds.insetBy(dx: 20, dy: 0)
    // The header: the title over its subtitle, ✕ (24 pt) at the top right, 10 pt from the text.
    let closeSize: CGFloat = 24
    close.frame = CGRect(x: inner.maxX - closeSize, y: 16, width: closeSize, height: closeSize)
    let textWidth = inner.width - closeSize - 10
    let ts = title.intrinsicContentSize
    title.frame = CGRect(x: inner.minX - 2, y: 16, width: min(ts.width, textWidth + 4), height: ceil(ts.height))
    var y = 16 + ceil(ts.height)
    subtitle.textColor = TwinSettings.secondaryText
    if !subtitle.isHidden {
      let sh = ceil(subtitle.sizeThatFits(NSSize(width: textWidth + 4, height: .greatestFiniteMagnitude)).height)
      subtitle.frame = CGRect(x: inner.minX - 2, y: y + 3, width: textWidth + 4, height: sh)
      y += 3 + sh
    }
    y = max(y, 16 + closeSize) + 12
    // The footer at the bottom (20 pt in), the content filling what's between.
    var bottom = bounds.height - 20
    if let footer {
      let fh = footer.height(inner.width)
      footer.view.frame = CGRect(x: inner.minX, y: bottom - fh, width: inner.width, height: fh)
      bottom -= fh + 12
    }
    content.frame = CGRect(x: inner.minX, y: y, width: inner.width, height: max(0, bottom - y))
  }

  /// The sheet's ✕ (`preferences.sheet.close`): xmark 12 pt semibold, secondary, on the right of its 24 pt box.
  final class CloseX: NSView {
    /// Takes the first click into a window that isn't key, as today's SwiftUI button does (`TwinStandardButton`'s note).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var action: (() -> Void)?
    private let glyph = TwinStillLayer()
    private var tip: TwinToolTip?

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      glyph.actions = ["contents": NSNull(), "frame": NSNull()]
      layer?.addSublayer(glyph)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel("Close")
      setAccessibilityIdentifier("preferences.sheet.close")
      E2EViewFramesTwin.tag(self, "preferences.sheet.close")
      TwinPointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil, tip == nil, let app = (NSApp.delegate as? AppDelegate)?.appState {
        tip = TwinToolTip(on: self, app: app, text: { "Close" })
      }
    }

    override func layout() {
      super.layout()
      if let image = TwinSymbols.image("xmark", pointSize: 12, weight: .semibold, color: .secondaryLabelColor, appearance: effectiveAppearance,
                                       scale: window?.backingScaleFactor ?? 2) {
        image.apply(to: glyph)
        glyph.frame = CGRect(x: bounds.width - image.size.width, y: (bounds.height - image.size.height) / 2, width: image.size.width,
                             height: image.size.height)
      }
    }

    /// The press began here: only then does the release act (a button's click, as today's ✕ `Button`).
    private var pressed = false

    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) { pressed = true }
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      defer { pressed = false }
      if pressed, bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
    override func accessibilityPerformPress() -> Bool { action?(); return action != nil }
  }
}

/// Settings' layer while a sheet is up (`PreferencesModalView.sheetLayer`): Settings under it as a still, blurred once
/// (no filter on a layer), dimmed 12 % and clipped to Settings' corners; a click on the dim goes to the sheet
/// (`sheetClickOut`); the sheet centred.
@MainActor
final class TwinSettingsSheetLayer: NSView {
  let sheet: TwinSettingsSheet
  let sheetView: NSView
  private let frost = TwinStillLayer()
  private let dim = Dim()

  init(sheet: TwinSettingsSheet, sheetView: NSView, settingsStill: CGImage?, tap: @escaping () -> Void) {
    self.sheet = sheet
    self.sheetView = sheetView
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = false
    frost.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull()]
    frost.contents = settingsStill
    frost.contentsGravity = .resize
    layer?.addSublayer(frost)
    dim.tap = tap
    addSubview(dim)
    addSubview(sheetView)
    E2EViewFramesTwin.tag(dim, "preferences.sheet.dim")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Only the dim and the sheet take clicks, never the layer itself. A closing layer (its dim and sheet gone, the blur
  /// easing off for 0.18 s) let a click on Settings through to nothing: today's sheet layer leaves the view tree at once,
  /// so Settings takes the next click (ui/settings "Keep locked pages on top…": the switch clicked right after Esc
  /// cancelled the question asked nothing).
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  /// The blurred still fades in (`.animationWrapper(.easeOut(duration: 0.18), value: sheet?.id)`) or out.
  func fadeStill(in shown: Bool, completion: (() -> Void)? = nil) {
    TwinLayerMotion.set(frost, "opacity", to: shown ? 1 : 0, animation: AnimationPolicy.app(.easeOut(duration: 0.18)))
    guard let completion else { return }
    if AnimationPolicy.app.enabled {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: completion)
    } else {
      completion()
    }
  }

  func startHidden() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    frost.opacity = 0
    CATransaction.commit()
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    frost.frame = bounds
    CATransaction.commit()
    dim.frame = bounds
    let s = sheetView.fittingSize
    sheetView.frame = CGRect(x: ((bounds.width - s.width) / 2).rounded(), y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
  }

  /// Black at 12 %, clipped to Settings' shape; a click on it is a click outside the sheet.
  final class Dim: NSView {
    /// Today's tap area takes no click into a window that isn't key or with Dew behind (its SwiftUI gesture ignores the
    /// window-activating click); a background test run's posted press is no such click (`TwinActivatingPress`).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !TwinActivatingPress.isActivating(in: window) }
    // No first mouse, as today's dim: an `.onTapGesture`, which SwiftUI keeps from the click that makes
    // the window key (the first-click spec's tap areas).
    var tap: (() -> Void)?
    private let fill = TwinStillShapeLayer()
    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      fill.actions = ["path": NSNull(), "fillColor": NSNull()]
      layer?.addSublayer(fill)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      fill.frame = bounds
      fill.path = TwinShapes.continuous(bounds, radius: SettingsMetrics.sheetRadius)
      fill.fillColor = NSColor.black.withAlphaComponent(TwinSettingsSheetMetrics.dimOpacity).cgColor
      CATransaction.commit()
    }
    /// The press began on the dim: only then is the release a tap (today's dim is an `onTapGesture`, which needs both).
    /// A release alone, from a press that went to the sheet's field, closed the sheet under it (ui/air traffic
    /// "typing goes to the field"; the twin's input log showed `closeSheet` from `Dim.mouseUp` as the click on the new
    /// rule's field let go).
    private var pressed = false

    // Pointer action: none — a click outside the sheet
    override func mouseDown(with event: NSEvent) { pressed = true }
    // Pointer action: none — a click outside the sheet
    override func mouseUp(with event: NSEvent) {
      defer { pressed = false }
      guard pressed, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      tap?()
    }
  }

  /// Settings' own views as a still, blurred `blurRadius` (as SwiftUI's `.blur(radius:)`): made once as the sheet opens.
  static func blurredStill(of view: NSView, hiding hidden: [NSView]) -> CGImage? {
    guard view.bounds.width > 0, view.bounds.height > 0 else { return nil }
    let was = hidden.map(\.isHidden)
    for v in hidden { v.isHidden = true }
    defer { for (v, w) in zip(hidden, was) { v.isHidden = w } }
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: rep)
    guard let still = rep.cgImage else { return nil }
    let scale = CGFloat(still.width) / view.bounds.width
    let extent = CGRect(x: 0, y: 0, width: still.width, height: still.height)
    let out = CIImage(cgImage: still).applyingGaussianBlur(sigma: Double(TwinSettingsSheetMetrics.blurRadius * scale))
    return blurContext.createCGImage(out.cropped(to: extent), from: extent)
  }

  /// Core Image in sRGB (as the layers composite), for the still.
  private static let blurContext: CIContext = {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    return CIContext(options: [.workingColorSpace: srgb, .outputColorSpace: srgb])
  }()
}
