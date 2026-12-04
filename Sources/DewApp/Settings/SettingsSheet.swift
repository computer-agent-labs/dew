import AppKit
import CoreImage
import DewCore

/// A sheet over Settings (UI/Preferences/SettingsSheet.swift's `SettingsSheet`, in AppKit). Settings stays open under
/// it, blurred, dimmed and out of reach; closing
/// the sheet leaves Settings on the same tab. It's the one way Settings shows a sub-view: Waypoints,
/// Website data, Site Search, Agent access, and every question a Settings row asks. It's Settings' own layer
/// (`PreferencesView.present(sheet:)`), not a second modal in `ModalCenter`; Esc and a click on the window's backdrop
/// reach it first through `ModalCenter.childClickOut`.
@MainActor
struct SettingsSheet {
  enum Kind {
    /// A panel of rows: a title and ✕ on top, `content` under them (it scrolls itself when it needs to), then `footer`
    /// (its height at a width).
    case panel(title: String, content: NSView, footer: (view: NSView, height: (CGFloat) -> CGFloat)?)
    /// A confirmation, in the app's alert look. Like the alert it replaces, a click outside does nothing and Esc runs its
    /// Cancel button.
    case dialog(SensitiveOperation)
    /// Dew's sign-in card (`SignInModal`, with a close), as a sheet over Settings (Import stays its own window). Esc
    /// and a click outside close it.
    case signIn
    /// A card of its own in the app's dialog look (Change Name's `CommandDialogs.nameCard`), whose buttons close the
    /// sheet. Esc and a click outside close it, unless `holdsOpen` (a save under way).
    case card(NSView, holdsOpen: @MainActor () -> Bool)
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
  /// The sheet it was opened from (How Tidy sorts from Page features): closing this one shows that one again in its
  /// place, Settings staying blurred under them, instead of going back to the page.
  var back: (() -> SettingsSheet)?
  /// A panel as tall as its content (its height at the content's width) instead of the one size every panel has: Change
  /// plan's cards. Nil: `SettingsSheetMetrics.panelHeight`.
  var contentHeight: ((CGFloat) -> CGFloat)?
}

extension SettingsSheet {
  /// This sheet as tall as `page`'s content (at most Settings' height less 32 pt), laid out again when the page is built
  /// again (a switch adding or taking its nested rows).
  @MainActor
  func sized(to page: SettingsPage) -> SettingsSheet {
    var sheet = self
    sheet.contentHeight = { [weak page] width in page?.contentHeight(width: width) ?? 0 }
    page.sizeChanged = { [weak page] in
      var view = page?.superview
      while let v = view {
        v.needsLayout = true
        if v is SettingsSheetLayer { break }
        view = v.superview
      }
    }
    return sheet
  }
}

/// A sheet's content with a column down its left from the sheet's top (`SettingsPanelSheet.layout`): the column's width
/// (to where what's beside it starts, its gap included; 0: no column), and how far down the sheet's header reaches over
/// the rest (the content puts what's beside the column under it).
@MainActor
protocol SettingsSheetSideColumn: AnyObject {
  var sideColumnWidth: CGFloat { get }
  var headerHeight: CGFloat { get set }
}

/// `SettingsSheetMetrics`: every panel one size (as wide as Settings' cards, as tall as the page less 14 pt); Settings
/// behind a sheet blurred 7 pt and dimmed 12 %.
enum SettingsSheetMetrics {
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

/// Waypoints' words (LinkRulesSection.swift's `LinkRulesCopy`): link rules are called waypoints.
enum LinkRulesCopy {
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
final class SettingsPanelSheet: NSView {
  private let shadowLayer = StillShapeLayer()
  private let glass: PanelGlass
  /// `panelOverlay`'s clip, 1 pt in, as Settings' own (`PreferencesView.glassClip`).
  private let glassClip = NSView()
  private let edge = StillShapeLayer()
  private let title = Label(labelWithString: "")
  private let subtitle = WrapLabel(wrappingLabelWithString: "")
  private let close = CloseX(identifier: "preferences.sheet.close", plate: false)
  private let content: NSView
  private let footer: (view: NSView, height: (CGFloat) -> CGFloat)?
  private let contentHeight: ((CGFloat) -> CGFloat)?

  init(app: AppState, id: String, title: String, subtitle: String?, content: NSView,
       footer: (view: NSView, height: (CGFloat) -> CGFloat)?, contentHeight: ((CGFloat) -> CGFloat)? = nil, close: @escaping () -> Void) {
    glass = PanelGlass(app: app)
    self.content = content
    self.footer = footer
    self.contentHeight = contentHeight
    super.init(frame: CGRect(x: 0, y: 0, width: SettingsSheetMetrics.panelWidth, height: SettingsSheetMetrics.panelHeight))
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
    addSubview(content)
    // Over the content: a content with a side column (`SettingsSheetSideColumn`) runs from the sheet's top, under ✕.
    addSubview(self.close)
    if let footer { addSubview(footer.view) }
    edge.fillColor = nil
    edge.lineWidth = 1
    edge.zPosition = 6
    layer?.addSublayer(edge)
    ViewAnchors.tag(self, "preferences.sheet")
    ViewAnchors.tag(self, "preferences.sheet.\(id)")
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  /// The title's and subtitle's words from the content's left edge: a row's words' 14 pt.
  static let textInset: CGFloat = 14
  override var fittingSize: NSSize {
    let width = SettingsSheetMetrics.panelWidth
    guard let contentHeight else { return NSSize(width: width, height: SettingsSheetMetrics.panelHeight) }
    // The header as `layout()` places it, the content, then 20 pt to the edge (the footer's room when there is one).
    let inner = width - 40
    let footerHeight = footer.map { $0.height(inner) + 12 } ?? 0
    return NSSize(width: width, height: ceil(headerHeight(textWidth: inner - 24 - 10 - Self.textInset) + contentHeight(inner) + footerHeight + 20))
  }

  /// Where the content starts: the title over its subtitle, 16 pt down, at least the ✕'s 24 pt, then 12 pt.
  private func headerHeight(textWidth: CGFloat) -> CGFloat {
    var y = 16 + ceil(title.intrinsicContentSize.height)
    if !subtitle.isHidden {
      y += 3 + ceil(subtitle.sizeThatFits(NSSize(width: textWidth + 4, height: .greatestFiniteMagnitude)).height)
    }
    return max(y, 16 + 24) + 12
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let shape = Shapes.continuous(bounds, radius: SettingsMetrics.sheetRadius)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shadowLayer.frame = bounds
    shadowLayer.path = nil
    shadowLayer.shadowPath = shape
    shadowLayer.shadowColor = NSColor.black.cgColor
    shadowLayer.shadowOpacity = 0.25
    shadowLayer.shadowRadius = 24
    // 10 pt DOWN: this view is flipped, so its layer's y runs down (−10 drew it up).
    shadowLayer.shadowOffset = Shadow.offset(down: 10, for: shadowLayer)
    // Only outside the sheet, as the reference capture has it: a `shadowPath` shadow is drawn under the whole shape,
    // and the glass over it lets it through (light sheets read 242,239,237 for the reference's 251,248,245; dark hid
    // it).
    let outside = CAShapeLayer()
    let around = CGMutablePath()
    around.addRect(bounds.insetBy(dx: -80, dy: -80))
    around.addPath(shape)
    outside.path = around
    outside.fillRule = .evenOdd
    shadowLayer.mask = outside
    edge.frame = bounds
    edge.path = Shapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: SettingsMetrics.sheetRadius - 0.5)
    edge.strokeColor = NSColor.labelColor.opacity(0.12).cgColor(in: appearance)
    CATransaction.commit()
    glassClip.frame = bounds.insetBy(dx: 1, dy: 1)
    glassClip.layer?.cornerRadius = SettingsMetrics.sheetRadius - 1
    glass.frame = CGRect(x: -1, y: -1, width: bounds.width, height: bounds.height)
    let inner = bounds.insetBy(dx: 20, dy: 0)
    // A content with a column down its left (Site settings' sites, `SettingsSheetSideColumn`), as Settings' own page
    // list: the content from the sheet's top, 10 pt in as that list is, and the header over the rest, its words on the
    // words of what's beside the column.
    let side = (content as? SettingsSheetSideColumn).flatMap { $0.sideColumnWidth > 0 ? $0 : nil }
    // The header: the title over its subtitle, ✕ (24 pt) at the top right, 10 pt from the text. The words start on the
    // rows' words, 14 pt into the cards (as a page's name over its page; a label's frame 2 pt before its words).
    let closeSize: CGFloat = 24
    close.frame = CGRect(x: inner.maxX - closeSize, y: 16, width: closeSize, height: closeSize)
    let textX = side.map { 10 + $0.sideColumnWidth + Self.textInset } ?? inner.minX + Self.textInset
    let textWidth = inner.maxX - textX - closeSize - 10
    let ts = title.intrinsicContentSize
    title.frame = CGRect(x: textX - 2, y: 16, width: min(ts.width, textWidth + 4), height: ceil(ts.height))
    var y = 16 + ceil(ts.height)
    subtitle.textColor = Settings.secondaryText
    if !subtitle.isHidden {
      let sh = ceil(subtitle.sizeThatFits(NSSize(width: textWidth + 4, height: .greatestFiniteMagnitude)).height)
      subtitle.frame = CGRect(x: textX - 2, y: y + 3, width: textWidth + 4, height: sh)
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
    if let side {
      content.frame = CGRect(x: 10, y: 10, width: max(0, inner.maxX - 10), height: max(0, bounds.height - 20))
      side.headerHeight = y - 10
      return
    }
    content.frame = CGRect(x: inner.minX, y: y, width: inner.width, height: max(0, bottom - y))
  }

  /// The sheet's ✕ (`preferences.sheet.close`): xmark 12 pt semibold, secondary, on the right of its 24 pt box.
  final class CloseX: NSView {
    /// Takes the first click into a window that isn't key (`StandardButton`'s note).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var action: (() -> Void)?
    private let glyph = StillLayer()
    private var tip: ToolTip?
    /// Design rule K25's plate (primary 8 % hovered, 14 % pressed, r6) with the × centred in its 24 pt box: the
    /// Settings window's ✕. Off (the sheets'), the × sits on the box's right with no plate, as before.
    private let showsPlate: Bool
    private let plate = StillLayer()
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(identifier: String, plate: Bool) {
      showsPlate = plate
      super.init(frame: .zero)
      wantsLayer = true
      self.plate.cornerRadius = 6
      self.plate.cornerCurve = .continuous
      self.plate.actions = ["backgroundColor": NSNull(), "frame": NSNull()]
      if plate { layer?.addSublayer(self.plate) }
      glyph.actions = ["contents": NSNull(), "frame": NSNull()]
      layer?.addSublayer(glyph)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel("Close")
      setAccessibilityIdentifier(identifier)
      ViewAnchors.tag(self, identifier)
      Pointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil, tip == nil, let app = (NSApp.delegate as? AppDelegate)?.appState {
        tip = ToolTip(on: self, app: app, text: { "Close" })
      }
    }

    override func layout() {
      super.layout()
      if let image = SymbolImages.image("xmark", pointSize: 12, weight: .semibold, color: .secondaryLabelColor, appearance: effectiveAppearance,
                                       scale: window?.backingScaleFactor ?? 2) {
        image.apply(to: glyph)
        let x = showsPlate ? (bounds.width - image.size.width) / 2 : bounds.width - image.size.width
        glyph.frame = CGRect(x: x, y: (bounds.height - image.size.height) / 2, width: image.size.width, height: image.size.height)
      }
      if showsPlate {
        plate.frame = bounds
        plate.backgroundColor = NSColor.labelColor.opacity(pressed ? 0.14 : hovering ? 0.08 : 0).cgColor(in: effectiveAppearance)
      }
    }

    /// The press began here: only then does the release act (a button's click).
    private var pressed = false { didSet { if showsPlate { needsLayout = true } } }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      guard showsPlate else { return }
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the hover plate
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — the hover plate
    override func mouseEntered(with event: NSEvent) { hovering = true; if showsPlate { needsLayout = true } }
    // Pointer action: none — the hover plate
    override func mouseExited(with event: NSEvent) { hovering = false; if showsPlate { needsLayout = true } }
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
final class SettingsSheetLayer: NSView {
  let sheet: SettingsSheet
  let sheetView: NSView
  private let frost = StillLayer()
  private let dim = Dim()

  init(sheet: SettingsSheet, sheetView: NSView, settingsStill: CGImage?, tap: @escaping () -> Void) {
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
    ViewAnchors.tag(dim, "preferences.sheet.dim")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Only the dim and the sheet take clicks, never the layer itself. A closing layer (its dim and sheet gone, the blur
  /// easing off for 0.18 s) let a click on Settings through to nothing, where Settings must take the next click
  /// (ui/settings "Keep locked pages on top…": the switch clicked right after Esc cancelled the question asked
  /// nothing).
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  /// The blurred still fades in (`.animationWrapper(.easeOut(duration: 0.18), value: sheet?.id)`) or out.
  func fadeStill(in shown: Bool, completion: (() -> Void)? = nil) {
    LayerMotion.set(frost, "opacity", to: shown ? 1 : 0, animation: AnimationPolicy.app(.easeOut(duration: 0.18)))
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
    // A panel as tall as its content stays 16 pt clear of Settings' edges; its content scrolls past that.
    var s = sheetView.fittingSize
    s.height = min(s.height, max(0, bounds.height - 32))
    sheetView.frame = CGRect(x: ((bounds.width - s.width) / 2).rounded(), y: ((bounds.height - s.height) / 2).rounded(), width: s.width, height: s.height)
  }

  /// Black at 12 %, clipped to Settings' shape; a click on it is a click outside the sheet.
  final class Dim: NSView {
    /// A tap area takes no click into a window that isn't key or with Dew behind (the window-activating click only
    /// brings the window forward); a background test run's posted press is no such click (`ActivatingPress`).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !ActivatingPress.isActivating(in: window) }
    // No first mouse: the click that makes the window key doesn't tap it (the first-click spec's tap areas).
    var tap: (() -> Void)?
    private let fill = StillShapeLayer()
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
      fill.path = Shapes.continuous(bounds, radius: SettingsMetrics.sheetRadius)
      fill.fillColor = NSColor.black.withAlphaComponent(SettingsSheetMetrics.dimOpacity).cgColor
      CATransaction.commit()
    }
    /// A tap is a press and its release both on the dim itself (`ClickOut`): a release alone, from a press that went
    /// to the sheet's field, closed the sheet under it, and so did a click on the sheet's own background (its header, a
    /// card's body), which nothing on the sheet takes and AppKit sends on up to the dim.
    private var clickOut = ClickOut()

    // Pointer action: none — a click outside the sheet
    override func mouseDown(with event: NSEvent) { clickOut.down(event, on: self) }
    // Pointer action: none — a click outside the sheet
    override func mouseUp(with event: NSEvent) { if clickOut.up(event, on: self) { tap?() } }
  }

  /// Settings' own views as a still, blurred `blurRadius`: made once as the sheet opens.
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
    let out = CIImage(cgImage: still).applyingGaussianBlur(sigma: Double(SettingsSheetMetrics.blurRadius * scale))
    return blurContext.createCGImage(out.cropped(to: extent), from: extent)
  }

  /// Core Image in sRGB (as the layers composite), for the still.
  private static let blurContext: CIContext = {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    return CIContext(options: [.workingColorSpace: srgb, .outputColorSpace: srgb])
  }()
}
