import AppKit
import DewCore
import QuartzCore

// What a setup step puts over the app preview's page or window (Onboarding/SetupPreviewOverlays.swift, in AppKit): Lazy
// Search over the page (The basics) and macOS's default-browser prompt (Default browser). Each is a view in the preview
// window's stack (`TwinPreviewWindow`), at its scaled place, its glass a view of its own (`TwinPreviewGlassPane`) with what
// it shows drawn over the glass's fill in the window's points. The look tiles and the member card are the setup's
// (`TwinSetupLookThumbnail`, `TwinSetupMemberCard`).

/// Lazy Search over the page (SetupPreviewOverlays.swift's `PreviewLazySearch`, in AppKit): the page dimmed (black 30 %
/// dark / 12 % light), and 20 pt under the page's top bar the bar on glass (508 pt wide, r18, ink 92 % / paper 90 %, a
/// shadow of black 25 %, r24, 10 down): the query (17 pt) by its magnifying glass in a 54 pt row, a half-strength
/// divider, then 38 pt rows 2 apart in 8 pt: the search in the engine picked (selected: embossed in the page's colour),
/// the research engine's row, Dew Agent's while AI is on, and a page. Its frame is the page card's, scaled; it's clipped to
/// the card's corners.
@MainActor
final class TwinPreviewLazySearch: NSView {
  static let query = "best pastel de nata in lisbon"

  private let app: AppState
  private let dim = TwinPreviewFlipped()
  private let panel = TwinPreviewGlassPane()
  private let layers = TwinPreviewLayers()
  private static let panelWidth: CGFloat = 508

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = .continuous
    dim.wantsLayer = true
    addSubview(dim)
    addSubview(panel)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private enum RowIcon {
    case icon(SetupPreviewSpec.Icon)
    case symbol(String)
  }

  private struct Row {
    let key: String
    let icon: RowIcon
    let title: String
    let hint: String
    var selected = false
  }

  /// Drawn for `search`, in `theme`, the selected row in `selection`, the window drawn at `scale` (`ink` pixels per
  /// window point); a change moves and fades its rows on `animation`.
  func update(search: SetupPreviewSpec.LazySearch, theme t: TwinPreviewTheme, selection: NSColor, scale: CGFloat, ink: CGFloat,
              animation: Animation?) {
    let appearance = effectiveAppearance
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.cornerRadius = 10 * scale
    dim.frame = bounds
    dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(t.dark ? 0.3 : 0.12).cgColor
    CATransaction.commit()

    var rows = [Row(key: "search", icon: .icon(search.searchIcon), title: Self.query, hint: search.search, selected: true)]
    if search.ai { rows.append(Row(key: "ai", icon: .symbol("sparkles"), title: "Ask AI about this page", hint: "Tab")) }
    rows.append(Row(key: "page", icon: .icon(.asset("nytcooking")), title: "Pastéis de nata · NYT Cooking", hint: "Open page"))

    let width = Self.panelWidth
    let header: CGFloat = 54, rowHeight: CGFloat = 38, rowGap: CGFloat = 2, inset: CGFloat = 8
    let height = header + 1 + inset + CGFloat(rows.count) * rowHeight + CGFloat(rows.count - 1) * rowGap + inset
    panel.style(cornerRadius: 18, fill: (t.dark ? TwinPreviewTheme.ink : TwinPreviewTheme.paper).withAlphaComponent(t.dark ? 0.92 : 0.9),
                shadow: TwinPreviewGlassPane.Shadow(opacity: 0.25, radius: 24, y: 10))
    // Centred on the page, floating 20 pt under its top bar.
    panel.place(CGRect(x: (TwinPreviewWindow.pageFrame.width - width) / 2, y: 60, width: width, height: height), scale: scale, animation: animation)

    let d = TwinPreviewDraw(layers: layers, appearance: appearance, dark: t.dark, ink: ink)
    let root = panel.canvas.content
    layers.begin(animation)
    // The query, by its magnifying glass.
    var x: CGFloat = 18
    if let glass = d.symbol("magnifyingglass", size: 16, color: t.muted) {
      d.ink("header.glass", glass, in: root, origin: CGPoint(x: x, y: header / 2 - glass.size.height / 2))
      x += glass.size.width + 10
    }
    if let query = d.text(Self.query, size: 17, color: t.text, maxWidth: width - 18 - x - 10) {
      d.ink("header.query", query, in: root, origin: CGPoint(x: x, y: header / 2 - query.size.height / 2))
    }
    // `Divider().opacity(0.5)`.
    let divider = d.group("divider", in: root, frame: CGRect(x: 0, y: header, width: width, height: 1))
    layers.color(divider, "backgroundColor", d.cg(NSColor.separatorColor.opacity(0.5)))
    var y = header + 1 + inset
    for row in rows {
      drawRow(row, in: root, frame: CGRect(x: inset, y: y, width: width - 2 * inset, height: rowHeight), theme: t, selection: selection, d: d)
      y += rowHeight + rowGap
    }
    layers.end()
  }

  /// A row: its icon (16 pt), its title (14 pt, one line), its hint at the end (the text at 60 %), 10 pt in.
  private func drawRow(_ row: Row, in parent: CALayer, frame: CGRect, theme t: TwinPreviewTheme, selection: NSColor, d: TwinPreviewDraw) {
    let key = "row.\(row.key)"
    let g = d.group(key, in: parent, frame: frame)
    let local = CGRect(origin: .zero, size: frame.size)
    let middle = frame.height / 2
    if row.selected { TwinPreviewEmbossed.draw("\(key).selected", in: g, frame: local, fill: selection, cornerRadius: 9, d: d) }
    switch row.icon {
    case .icon(let icon):
      TwinPreviewFavicon.draw("\(key).icon", icon, size: 16, in: g, origin: CGPoint(x: 10, y: middle - 8), d: d)
    case .symbol(let name):
      d.ink("\(key).symbol", d.symbol(name, size: 14, color: TwinPreviewTheme.grape), in: g, center: CGPoint(x: 10 + 8, y: middle))
    }
    let hint = d.text(row.hint, size: 14, color: t.text.withAlphaComponent(t.text.alphaComponent * 0.6))
    if let hint { d.ink("\(key).hint", hint, in: g, origin: CGPoint(x: frame.width - 10 - hint.size.width, y: middle - hint.size.height / 2)) }
    let titleX: CGFloat = 10 + 16 + 10
    let room = frame.width - titleX - 10 - 10 - 10 - (hint?.size.width ?? 0)
    if let title = d.text(row.title, size: 14, color: t.text, maxWidth: max(0, room)) {
      d.ink("\(key).title", title, in: g, origin: CGPoint(x: titleX, y: middle - title.size.height / 2))
    }
  }
}

/// macOS's own default-browser prompt over the app (SetupPreviewOverlays.swift's `DefaultBrowserAlert`, in AppKit): what
/// the system shows, so the step says it's coming, and the pointer rests on the button to click. The window dimmed
/// (black 18 % dark / 8 % light, in its 16 pt corners); the prompt (330 pt wide, 24 pt in, r26, white 16 % dark / 97 %
/// light at 92 % on glass, a shadow of black 35 %, r40, 16 down) centred over the page rather than the window (152 pt
/// right of the middle), so the sidebar still reads as the app behind it: Dew's icon (64 pt), the question (15 pt bold,
/// centred), "Use “Dew”" (blue, the pointer on it) and "Keep “<current>”" (primary at 8 %), capsules 34 high, 8 apart.
/// Its frame is the preview window's.
@MainActor
final class TwinDefaultBrowserAlert: NSView {
  private let app: AppState
  /// The browser macOS will offer to keep.
  private(set) var current: String
  private let dim = TwinPreviewFlipped()
  private let panel = TwinPreviewGlassPane()
  private static let width: CGFloat = 330
  private static let blue = NSColor(srgbRed: 0, green: 0.48, blue: 1, alpha: 1)

  init(app: AppState, current: String) {
    self.app = app
    self.current = current
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = .continuous
    dim.wantsLayer = true
    addSubview(dim)
    addSubview(panel)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// Drawn naming `current`, the window drawn at `scale` (`ink` pixels per window point).
  func update(current: String, scale: CGFloat, ink: CGFloat, animation: Animation?) {
    self.current = current
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.cornerRadius = 16 * scale
    dim.frame = bounds
    dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(dark ? 0.18 : 0.08).cgColor
    CATransaction.commit()

    let width = Self.width, inset: CGFloat = 24, column = width - 2 * inset
    let question = TwinPreviewInk.text("Do you want to change your default web browser to “Dew” or keep using “\(current)”?",
                                       font: .systemFont(ofSize: 15, weight: .bold), color: .labelColor, maxWidth: column, multiline: true,
                                       alignment: .center, appearance: appearance, scale: ink)
    let questionHeight = question?.size.height ?? 0
    let height = inset + 64 + 14 + questionHeight + 14 + 34 + 8 + 34 + inset
    let window = SetupPreviewSpec.windowSize
    panel.style(cornerRadius: 26, fill: (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.97, alpha: 1)).withAlphaComponent(0.92),
                shadow: TwinPreviewGlassPane.Shadow(opacity: 0.35, radius: 40, y: 16))
    panel.place(CGRect(x: (window.width - width) / 2 + 152, y: (window.height - height) / 2, width: width, height: height), scale: scale,
                animation: animation)
    panel.draw(ink: ink, appearance: appearance) { content, ink in
      // Dew's icon on its plate (`SetupAppIcon(image: SetupAppIcon.dew, size: 64)`).
      content.addSublayer(Self.appIcon(NSApp.applicationIconImage, size: 64, origin: CGPoint(x: (width - 64) / 2, y: inset), dark: dark,
                                       appearance: appearance, scale: ink))
      var y = inset + 64 + 14
      if let question {
        content.addSublayer(question.layer(origin: CGPoint(x: inset + (column - question.size.width) / 2, y: y)))
      }
      y += questionHeight + 14
      // "Use “Dew”", with the pointer resting on it: what to click when the real one shows.
      let use = CGRect(x: inset, y: y, width: column, height: 34)
      content.addSublayer(Self.capsule(use, fill: Self.blue.cgColor))
      if let label = TwinPreviewInk.text("Use “Dew”", font: .systemFont(ofSize: 14, weight: .medium), color: .white, maxWidth: column,
                                         appearance: appearance, scale: ink) {
        content.addSublayer(label.layer(origin: CGPoint(x: use.midX - label.size.width / 2, y: use.midY - label.size.height / 2)))
      }
      content.addSublayer(Self.pointer(at: CGPoint(x: use.midX + 62, y: use.midY + 22), appearance: appearance, scale: ink))
      let keep = CGRect(x: inset, y: use.maxY + 8, width: column, height: 34)
      content.addSublayer(Self.capsule(keep, fill: NSColor.labelColor.opacity(0.08).cgColor(in: appearance)))
      if let label = TwinPreviewInk.text("Keep “\(current)”", font: .systemFont(ofSize: 14, weight: .medium), color: .labelColor, maxWidth: column,
                                         appearance: appearance, scale: ink) {
        content.addSublayer(label.layer(origin: CGPoint(x: keep.midX - label.size.width / 2, y: keep.midY - label.size.height / 2)))
      }
    }
  }

  private static func capsule(_ rect: CGRect, fill: CGColor) -> CALayer {
    let shape = TwinStillShapeLayer()
    shape.frame = rect
    shape.path = TwinShapes.continuous(CGRect(origin: .zero, size: rect.size), radius: rect.height / 2)
    shape.fillColor = fill
    return shape
  }

  /// The pointer: `cursorarrow` black-weight white (26 pt) under regular black (22 pt), a soft shadow (black 30 %, r2,
  /// 1 down).
  private static func pointer(at center: CGPoint, appearance: NSAppearance, scale: CGFloat) -> CALayer {
    let group = TwinStillLayer()
    let room: CGFloat = 20
    group.frame = CGRect(x: center.x - room, y: center.y - room, width: 2 * room, height: 2 * room)
    group.shadowColor = NSColor.black.cgColor
    group.shadowOpacity = 0.3
    group.shadowRadius = 2
    group.shadowOffset = CGSize(width: 0, height: TwinPreviewShadow.down)
    for (size, weight, color) in [(CGFloat(26), NSFont.Weight.black, NSColor.white), (CGFloat(22), NSFont.Weight.regular, NSColor.black)] {
      guard let glyph = TwinPreviewInk.symbol("cursorarrow", pointSize: size, weight: weight, color: color, appearance: appearance, scale: scale) else {
        continue
      }
      group.addSublayer(glyph.layer(origin: CGPoint(x: room - glyph.size.width / 2, y: room - glyph.size.height / 2)))
    }
    return group
  }

  /// An app's icon (SetupPieces.swift's `SetupAppIcon` with an image): the icon at `size` on a white plate 80 % its size
  /// (r22.5 % of that; 92 % in dark), so a white plate still holds on a white row, with a soft edge (black 14 %,
  /// r size/40 + 0.6, size/60 + 0.3 down).
  static func appIcon(_ image: NSImage?, size: CGFloat, origin: CGPoint, dark: Bool, appearance: NSAppearance, scale: CGFloat) -> CALayer {
    let group = TwinStillLayer()
    group.frame = CGRect(origin: origin, size: CGSize(width: size, height: size))
    group.shadowColor = NSColor.black.cgColor
    group.shadowOpacity = 0.14
    group.shadowRadius = size / 40 + 0.6
    group.shadowOffset = CGSize(width: 0, height: (size / 60 + 0.3) * TwinPreviewShadow.down)
    let plateSize = size * 0.8
    let plate = TwinStillShapeLayer()
    plate.frame = CGRect(x: (size - plateSize) / 2, y: (size - plateSize) / 2, width: plateSize, height: plateSize)
    plate.path = TwinShapes.continuous(CGRect(x: 0, y: 0, width: plateSize, height: plateSize), radius: plateSize * 0.225)
    plate.fillColor = NSColor.white.withAlphaComponent(dark ? 0.92 : 1).cgColor
    group.addSublayer(plate)
    if let image {
      let picture = TwinStillLayer()
      picture.frame = CGRect(x: 0, y: 0, width: size, height: size)
      picture.contents = TwinPreviewInk.picture(image, points: CGSize(width: size, height: size), appearance: appearance, scale: scale)
      picture.contentsGravity = .resize
      picture.minificationFilter = .trilinear
      group.addSublayer(picture)
    }
    return group
  }
}
