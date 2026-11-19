import AppKit
import DewCore

/// The right panel's "Extensions" (Extensions/Views/ExtensionsManagerView.swift's `ExtensionsManagerView`, ⌥E): the header
/// (‹ Back · Extensions ⓘ · +), the info nudge, the default password manager and ad blocker, then the drop zones "Active
/// everywhere" / "Active in <workspace>" / "Disabled" with draggable tiles, their pins and menus. "+" switches to the store
/// ("Popular Extensions"). 15 pt in, 10 pt apart; the nudge comes and goes on an interactive spring.
@MainActor
final class TwinExtensionsManager: NSView {
  enum DropTarget: Hashable { case global, workspace, disabled }

  private let app: AppState
  private let system: ExtensionsSystem
  private var storeMode: Bool
  /// The info card: closed until its header button opens it.
  private var showInfo = false
  private let header: Header
  private let nudge: InfoNudge
  private let storeButton: TwinExtensionNavButton
  private let scroll = NSScrollView()
  private let document = TwinExtensionSuggestionsFlipped()
  private var sectionsView: Sections?
  private var storeView: StoreGrid?
  private var observation: TwinObservation?
  private var springing = false
  private var nudgeFade = 0

  init(app: AppState, system: ExtensionsSystem) {
    self.app = app
    self.system = system
    storeMode = system.model.installed.isEmpty
    header = Header(app: app)
    nudge = InfoNudge(app: app)
    storeButton = TwinExtensionNavButton(app: app, title: "Open Chrome Extension Store", icon: "cart.fill", style: .plainFilled(.information),
                                         bloated: true)
    super.init(frame: .zero)
    wantsLayer = true
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = document
    for view in [header, nudge, storeButton, scroll] as [NSView] { addSubview(view) }
    header.back = { [weak self] in
      guard let self else { return }
      if self.storeMode { self.setStore(false) } else { self.system.context.toggleSideView(.extensions) }
    }
    header.add = { [weak self] in self?.setStore(true) }
    header.loadUnpacked = { [weak system] in system?.loadUnpacked() }
    header.info = { [weak self] in
      guard let self else { return }
      self.setInfo(!self.showInfo)
    }
    nudge.gotIt = { [weak self] in
      guard let self else { return }
      self.setInfo(false)
    }
    storeButton.action = { [weak system] in system?.openWebStore() }
    observation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] _ in self?.needsLayout = true }
    rebuildBody()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func setStore(_ on: Bool) {
    storeMode = on
    rebuildBody()
  }

  /// `.animationWrapper(.interactiveSpring(), value: showInfo)`: the nudge fades and the rest moves.
  private func setInfo(_ on: Bool) {
    // A second click on a nudge already going changes nothing.
    guard on != showInfo else { return }
    showInfo = on
    nudge.acceptsClicks = on
    // The ⓘ crossfades to its new look on the same spring.
    header.infoAnimation = AnimationPolicy.app(.interactiveSpring())
    withAppAnimation(.interactiveSpring()) {
      self.springing = true
      self.layoutBody(animation: AnimationPolicy.app(.interactiveSpring()))
      self.springing = false
    }
  }

  private func rebuildBody() {
    sectionsView?.removeFromSuperview()
    storeView?.removeFromSuperview()
    sectionsView = nil
    storeView = nil
    if storeMode {
      let view = StoreGrid(app: app, system: system)
      document.addSubview(view)
      storeView = view
    } else {
      let view = Sections(app: app, system: system)
      view.sizeChanged = { [weak self] in self?.needsLayout = true }
      document.addSubview(view)
      sectionsView = view
    }
    header.storeMode = storeMode
    header.showInfo = showInfo
    needsLayout = true
  }

  override func layout() {
    super.layout()
    layoutBody(animation: nil)
  }

  private func layoutBody(animation: Animation?) {
    let inner = bounds.insetBy(dx: 15, dy: 15)
    header.storeMode = storeMode
    header.showInfo = showInfo
    let hh = header.height(width: inner.width)
    header.frame = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: hh)
    var y = inner.minY + hh + 10
    let infoShown = showInfo && !storeMode
    let nh = nudge.height(width: inner.width)
    TwinLayerMotion.set(nudge, frame: CGRect(x: inner.minX, y: y, width: inner.width, height: nh), animation: animation)
    // A plain layout pass leaves a running fade alone; the nudge hides once it has faded out.
    let opacity: CGFloat = infoShown ? 1 : 0
    if let layer = nudge.layer, CGFloat(layer.opacity) != opacity { TwinLayerMotion.set(layer, "opacity", to: opacity, animation: animation) }
    if infoShown {
      nudgeFade += 1
      nudge.isHidden = false
      y += nh + 10
    } else if !nudge.isHidden {
      if let animation {
        nudgeFade += 1
        let generation = nudgeFade
        DispatchQueue.main.asyncAfter(deadline: .now() + animation.duration) { [weak self] in
          guard let self, self.nudgeFade == generation, !(self.showInfo && !self.storeMode) else { return }
          self.nudge.isHidden = true
        }
      } else if nudge.layer?.animationKeys()?.isEmpty ?? true {
        nudge.isHidden = true
      }
    }
    storeButton.isHidden = !storeMode
    if storeMode {
      let sh = storeButton.fittingSize.height
      storeButton.frame = CGRect(x: inner.minX, y: y, width: inner.width, height: sh)
      y += sh + 10
    }
    TwinLayerMotion.set(scroll, frame: CGRect(x: inner.minX, y: y, width: inner.width, height: max(0, inner.maxY - y)), animation: animation)
    let content: NSView? = sectionsView ?? storeView
    let ch = (content as? Sections)?.height(width: inner.width) ?? (content as? StoreGrid)?.height(width: inner.width) ?? 0
    document.frame = CGRect(x: 0, y: 0, width: inner.width, height: ch)
    content?.frame = document.bounds
  }

  // MARK: Header

  /// ‹ Back (body, 3 pt, 4 pt up) on the left; on the right "+" (title, secondary, "Add extensions") or the store's ⋯ menu
  /// (20 pt semibold, secondary: Advanced › Load unpacked extension); in the middle the title (title 2, bold, two lines, 60 pt
  /// in, 10 pt above and below) and the ⓘ toggle (title 2; the information blue filled while open or hovered, else
  /// secondary at 70 %).
  final class Header: NSView {
    var back: (() -> Void)?
    var add: (() -> Void)?
    var info: (() -> Void)?
    var loadUnpacked: (() -> Void)?
    var storeMode = false { didSet { if storeMode != oldValue { needsLayout = true } } }
    var showInfo = false { didSet { if showInfo != oldValue { needsLayout = true } } }
    /// The animation the next ⓘ change happens under (a click on it springs; a hover doesn't).
    var infoAnimation: Animation?
    private let app: AppState
    private let backButton = TwinG3TextButton(title: "Back", symbol: "chevron.left", spacing: 3)
    private let plus = TwinG3GlyphButton(symbol: "plus.app.fill", pointSize: 22)
    private let more = TwinG3GlyphButton(symbol: "ellipsis.circle.fill", pointSize: 20, weight: .semibold)
    private let title = twinG3Label("", font: .boldSystemFont(ofSize: 17), alignment: .center, lines: 2)
    private let infoButton = TwinG3GlyphButton(symbol: "questionmark.circle", pointSize: 17)
    private var infoHovered = false
    private var tracking: NSTrackingArea?

    init(app: AppState) {
      self.app = app
      super.init(frame: .zero)
      backButton.action = { [weak self] in self?.back?() }
      E2EViewFramesTwin.tag(backButton, "extensions.back")
      plus.setTip(app, "Add extensions")
      plus.action = { [weak self] in self?.add?() }
      more.setAccessibilityLabel("More")
      more.action = { [weak self] in self?.openMore() }
      more.opensMenu { [weak self] in self?.moreItems ?? [] }
      infoButton.style = .plain
      infoButton.action = { [weak self] in self?.info?() }
      E2EViewFramesTwin.tag(infoButton, "extensions.info.toggle")
      for view in [backButton, plus, more, title, infoButton] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var moreItems: [DewMenuItem] {
      [.section("Advanced", [
        .button("Load unpacked extension", systemImage: "puzzlepiece.extension.fill") { [weak self] in self?.loadUnpacked?() },
      ])]
    }

    private func openMore() {
      TwinMenus.menu(moreItems).popUp(positioning: nil, at: CGPoint(x: 0, y: more.bounds.maxY + 2), in: more)
    }

    func height(width: CGFloat) -> CGFloat {
      title.stringValue = storeMode ? "Popular Extensions" : "Extensions"
      title.preferredMaxLayoutWidth = max(0, width - 120 - (storeMode ? 0 : 6 + 20))
      return max(ceil(title.intrinsicContentSize.height) + 20, backButton.fittingSize.height + 4, 30)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the hover look
      let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — the hover look
    override func mouseMoved(with event: NSEvent) {
      let over = !infoButton.isHidden && infoButton.frame.contains(convert(event.locationInWindow, from: nil))
      if over != infoHovered { infoHovered = over; needsLayout = true }
    }

    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) {
      if infoHovered { infoHovered = false; needsLayout = true }
    }

    override func layout() {
      super.layout()
      let h = bounds.height
      let b = backButton.fittingSize
      backButton.frame = CGRect(x: 0, y: (h - b.height) / 2 - 2, width: b.width, height: b.height)
      plus.isHidden = storeMode
      more.isHidden = !storeMode
      let p = plus.glyphSize
      // Centred on whole pixels as SwiftUI places them, a half going down: the + and the ⓘ sat 1 px high.
      let scale = window?.backingScaleFactor ?? 2
      plus.frame = CGRect(x: bounds.width - p.width, y: TwinPixel.round((h - p.height) / 2, scale: scale), width: p.width, height: p.height)
      more.frame = CGRect(x: bounds.width - 23, y: (h - 23) / 2, width: 23, height: 23)
      infoButton.isHidden = storeMode
      let lit = showInfo || infoHovered
      infoButton.show(symbol: "questionmark.circle\(lit ? ".fill" : "")", color: lit ? .information : NSColor.secondaryLabelColor.opacity(0.7),
                      animation: infoAnimation)
      infoAnimation = nil
      title.stringValue = storeMode ? "Popular Extensions" : "Extensions"
      title.preferredMaxLayoutWidth = max(0, bounds.width - 120 - (storeMode ? 0 : 6 + 20))
      let t = title.intrinsicContentSize
      let i = storeMode ? CGSize.zero : infoButton.glyphSize
      let tw = min(ceil(t.width), title.preferredMaxLayoutWidth)
      let rowWidth = tw + (storeMode ? 0 : 6 + i.width)
      let x = ((bounds.width - rowWidth) / 2).rounded()
      title.frame = CGRect(x: x - 2, y: (h - ceil(t.height)) / 2, width: tw + 4, height: ceil(t.height))
      infoButton.frame = CGRect(x: x + tw + 6, y: TwinPixel.round((h - i.height) / 2, scale: scale), width: i.width, height: i.height)
    }
  }

  // MARK: Info nudge

  /// "Extensions in Dew": the bulb (title, rounded, bold, the information blue) and the title (title 2, rounded, bold, 15
  /// pt above the rows), centred; the three rows (emoji and title in title 3 rounded; the text in body, secondary), 20 pt
  /// apart; "Got it!" on the right (rounded semibold, 7 pt in, 120 pt at most, on the blue, r5). 25 × 20 pt in, the blue at
  /// 10 % (over the theme's colour before macOS 26), r8.
  final class InfoNudge: NSView {
    var gotIt: (() -> Void)?
    /// Off while it fades out (SwiftUI's leaving view takes no clicks).
    var acceptsClicks = true { didSet { if acceptsClicks != oldValue { TwinPointer.refresh(buttonPlate) } } }
    private let app: AppState
    private let bulb = TwinStillLayer()
    private let heading = twinG3Label("Extensions in Dew", font: TwinG3Fonts.rounded(17, .bold), alignment: .center, lines: 1)
    private var rows: [(NSTextField, NSTextField)] = []
    private let button = TwinLabel(labelWithString: "Got it!")
    private let buttonPlate = NSView()
    /// The theme's background (the port rule: read by `paletteObservation`, not in `layout()`).
    private var background: NSColor
    private var paletteObservation: TwinObservation?

    init(app: AppState) {
      self.app = app
      background = app.palette.background
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 8
      layer?.cornerCurve = .continuous
      layer?.masksToBounds = true
      bulb.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(bulb)
      addSubview(heading)
      for (emoji, title, text) in [
        ("🧩", "Download any extension",
         "You can download extensions directly from the Chrome Extension Store, except ad-blockers (because it's already built-in!)."),
        ("👌", "Workspace-specific",
         "Choose which workspaces to activate your extensions in. They're installed in every workspace; each profile keeps their sign-in separate."),
        ("📌", "Pinned", "Pin any extension to easily access it from your left panel."),
      ] {
        let head = twinG3Label("")
        head.attributedStringValue = twinG3Markdown("\(emoji) **\(title)**", font: TwinG3Fonts.rounded(15, .regular), color: .labelColor)
        let body = twinG3Label(text, font: TwinG3Fonts.rounded(13, .regular), color: .secondaryLabelColor)
        addSubview(head)
        addSubview(body)
        rows.append((head, body))
      }
      buttonPlate.wantsLayer = true
      buttonPlate.layer?.cornerRadius = 5
      buttonPlate.layer?.cornerCurve = .continuous
      button.font = TwinG3Fonts.rounded(13, .semibold)
      button.alignment = .center
      buttonPlate.addSubview(button)
      addSubview(buttonPlate)
      TwinPointer.button(buttonPlate) { [weak self] in self?.acceptsClicks ?? false }
      E2EViewFramesTwin.tag(buttonPlate, "extensions.info.gotIt")
      E2EViewFramesTwin.tag(self, "extensions.info")
      paletteObservation = TwinObservation(value: { [weak app] in app?.palette.background }, changed: { [weak self] _ in
        guard let self else { return }
        self.background = self.app.palette.background
        self.needsLayout = true
      })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func measure(_ width: CGFloat) -> (bulb: CGSize, heading: CGFloat, rows: [(CGFloat, CGFloat)]) {
      let inner = width - 50
      let b = TwinSymbols.image("lightbulb.fill", pointSize: 22, weight: .bold, color: .information, appearance: effectiveAppearance, scale: 2)?.size ?? .zero
      let rowHeights = rows.map { head, body -> (CGFloat, CGFloat) in
        head.preferredMaxLayoutWidth = inner
        body.preferredMaxLayoutWidth = inner
        return (ceil(head.intrinsicContentSize.height), ceil(body.intrinsicContentSize.height))
      }
      return (b, ceil(heading.intrinsicContentSize.height), rowHeights)
    }

    func height(width: CGFloat) -> CGFloat {
      let m = measure(width)
      let rowsHeight = m.rows.reduce(0) { $0 + $1.0 + 5 + $1.1 } + CGFloat(max(0, m.rows.count - 1)) * 20
      return 20 + m.bulb.height + 10 + m.heading + 15 + 25 + rowsHeight + 25 + 15 + 20
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let base = LiquidGlass.isAvailable ? NSColor.clear : background
      let tint = NSColor.information.opacity(0.1)
      layer?.backgroundColor = LiquidGlass.isAvailable ? tint.cgColor(in: appearance)
        : base.blended(withFraction: 0.1, of: .information)?.cgColor(in: appearance) ?? tint.cgColor(in: appearance)
      let m = measure(bounds.width)
      var y: CGFloat = 20
      if let g = TwinSymbols.image("lightbulb.fill", pointSize: 22, weight: .bold, color: .information, appearance: appearance,
                                   scale: window?.backingScaleFactor ?? 2) {
        bulb.contents = g.image
        bulb.contentsScale = g.scale
        bulb.frame = CGRect(x: (bounds.width - g.size.width) / 2, y: y, width: g.size.width, height: g.size.height)
      }
      y += m.bulb.height + 10
      heading.frame = CGRect(x: 23, y: y, width: bounds.width - 46, height: m.heading)
      y += m.heading + 15 + 25
      for (index, (head, body)) in rows.enumerated() {
        let h = m.rows[index]
        head.frame = CGRect(x: 25 - 2, y: y, width: bounds.width - 50 + 4, height: h.0)
        y += h.0 + 5
        body.frame = CGRect(x: 25 - 2, y: y, width: bounds.width - 50 + 4, height: h.1)
        y += h.1 + (index == rows.count - 1 ? 0 : 20)
      }
      y += 25
      // `.frame(maxHeight: 15)` around the button: it overflows that row, centred on it; 10 pt past the right padding.
      let b = button.intrinsicContentSize
      let w = min(120, b.width - 4 + 14)
      let bh = ceil(b.height) + 14
      buttonPlate.layer?.backgroundColor = NSColor.information.cgColor(in: appearance)
      buttonPlate.frame = CGRect(x: bounds.width - 25 + 10 - w, y: y + (15 - bh) / 2, width: w, height: bh)
      button.textColor = background
      button.frame = CGRect(x: 0, y: (bh - ceil(b.height)) / 2, width: w, height: ceil(b.height))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { acceptsClicks ? super.hitTest(point) : nil }

    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if buttonPlate.frame.contains(convert(event.locationInWindow, from: nil)) { gotIt?() }
    }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
  }

  // MARK: Sections

  /// The sections (`sections`): the default password manager and ad blocker (each its title and tile), "Active everywhere",
  /// "Active in <workspace>" (and, for a workspace with its own profile, a line on it), "Disabled" (or, empty, a 60 pt drop
  /// area). Drag a tile to another zone to move it; ⌘-hovering a section shows its shortcut.
  final class Sections: NSView {
    private let app: AppState
    private let system: ExtensionsSystem
    var sizeChanged: (() -> Void)?
    private var parts: [NSView] = []
    private var observation: TwinObservation?
    private var dragOver: DropTarget?
    private var dragging = false
    private var hoveredSection: DropTarget?
    private var hoveredDefault: String?

    init(app: AppState, system: ExtensionsSystem) {
      self.app = app
      self.system = system
      super.init(frame: .zero)
      // Rebuilt only when what it shows is different (a write of the same record, as Add on the folders page saves, isn't).
      observation = TwinObservation(value: { [weak self] in self?.snapshot() }, changed: { [weak self] _ in self?.rebuild() })
      rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private struct Snapshot: Equatable {
      var defaults: [String]
      var global: [String]
      var inWorkspace: [String]
      var disabled: [String]
      var workspaceID: UUID?
      var workspaceTitle: String?
      var workspaceIcon: String?
      var ownProfile: Bool
      var pinned: [String]
      var names: [String]
      var unpacked: [String]
      var unpackedToAdd: Int
      /// The workspace zone's tint, taken when it's made.
      var accent: NSColor
    }

    private func snapshot() -> Snapshot {
      let model = system.model
      let workspaceID = system.currentWorkspaceID
      let pmID = ExtensionDefaults.normalizedPasswordManager(model.settings.defaultPasswordManager)
      let blockerID = model.settings.defaultAdBlocker
      let workspace = system.workspace(workspaceID)
      return Snapshot(defaults: model.globallyActive().filter { $0.id == pmID || $0.id == blockerID }.map(\.id),
                      global: model.globallyActive().filter { $0.id != pmID && $0.id != blockerID }.map(\.id),
                      inWorkspace: workspaceID.map { model.workspaceOnlyActive(in: $0).map(\.id) } ?? [],
                      disabled: model.disabled(in: workspaceID).map(\.id), workspaceID: workspaceID, workspaceTitle: workspace?.title,
                      workspaceIcon: workspace?.icon, ownProfile: workspace?.hasOwnProfile == true,
                      pinned: model.pinnedExtensions(in: workspaceID).map(\.id),
                      names: model.installed.map {
                        "\($0.id)|\($0.name)|\($0.needsPermissionApproval)|\($0.version)|\($0.optionsURL?.absoluteString ?? "")"
                      },
                      unpacked: system.unpackedRecord.entries.map(\.id), unpackedToAdd: system.unpackedToAdd, accent: app.palette.accent)
    }

    private var keycaps: (CommandID) -> [String] { { [weak self] in self?.system.env.shortcuts.keycaps(for: $0) ?? [] } }

    func rebuild() {
      parts.forEach { $0.removeFromSuperview() }
      parts = []
      let model = system.model
      let workspaceID = system.currentWorkspaceID
      let pmID = ExtensionDefaults.normalizedPasswordManager(model.settings.defaultPasswordManager)
      let blockerID = model.settings.defaultAdBlocker
      let defaults = model.globallyActive().filter { $0.id == pmID || $0.id == blockerID }
      let global = model.globallyActive().filter { $0.id != pmID && $0.id != blockerID }
      let inWorkspace = workspaceID.map { model.workspaceOnlyActive(in: $0) } ?? []
      let disabled = model.disabled(in: workspaceID)
      let workspaceLabel = system.workspaceLabel(workspaceID) ?? "this workspace"

      for info in defaults {
        let isPM = info.id == pmID
        let title = SectionTitle(app: app, title: isPM ? "Password manager" : "Ad blocker", icon: isPM ? "key.fill" : "shield.checkerboard", scale: 0.9)
        let tile = TwinExtensionManagerTile(app: app, system: system, info: info, scope: .global, workspaceID: workspaceID, draggable: false)
        let group = SectionGroup([title, tile], spacing: 7)
        group.hover = { [weak self, weak title] on in
          guard let self else { return }
          self.hoveredDefault = on ? info.id : nil
          title?.keys = isPM && on ? self.keycaps(.openPasswordManager) : []
        }
        add(group)
      }

      let globalTitle = SectionTitle(app: app, title: "Active everywhere", icon: "star.fill", scale: 0.9)
      let globalZone = DropZone(app: app, target: .global, color: .star, isEmpty: global.isEmpty, idleText: "Extensions here are active in all workspaces!",
                                dropText: "Activate for all workspaces!", content: grid(global, scope: .global, workspaceID: workspaceID))
      let globalGroup = SectionGroup([globalTitle, globalZone], spacing: 7)
      globalGroup.hover = { [weak self, weak globalTitle] on in
        self?.hoveredSection = on ? .global : nil
        globalTitle?.keys = on ? self?.keycaps(.favoriteExtensionsLauncher) ?? [] : []
      }
      add(globalGroup)

      if let workspaceID {
        let workspace = system.workspace(workspaceID)
        let title = SectionTitle(app: app, title: "Active in \(workspace?.title ?? "this workspace")",
                                 icon: (workspace?.icon).flatMap { $0.isEmpty ? nil : $0 } ?? "paperclip", scale: 1)
        let zone = DropZone(app: app, target: .workspace, color: app.palette.accent, isEmpty: inWorkspace.isEmpty,
                            idleText: "Extensions here are only active in \(workspaceLabel)", dropText: "Activate for \(workspaceLabel) only!",
                            content: grid(inWorkspace, scope: .workspace(workspaceID), workspaceID: workspaceID))
        var views: [NSView] = [title, zone]
        if workspace?.hasOwnProfile == true {
          let note = twinG3Label(WorkspaceProfileTexts.extensionsInSeparateProfile, font: .systemFont(ofSize: 10), color: .secondaryLabelColor)
          views.append(TwinG3Inset(note, horizontal: 10))
        }
        let group = SectionGroup(views, spacing: 7)
        group.hover = { [weak self, weak title] on in
          self?.hoveredSection = on ? .workspace : nil
          title?.keys = on ? self?.keycaps(.favoriteExtensionsLauncher) ?? [] : []
        }
        add(group)
      }

      // Empty: a clear 60 pt drop area, which becomes the "Disabled" title and zone while a tile is over it (the same views,
      // so a drag over it never rebuilds the manager under the dragged tile).
      let title = SectionTitle(app: app, title: "Disabled", icon: "circle.slash", scale: 1)
      let content = grid(disabled, scope: .disabled, workspaceID: workspaceID)
      content.desaturated = true
      let zone = DropZone(app: app, target: .disabled, color: .secondaryLabelColor, isEmpty: disabled.isEmpty, idleText: "",
                          dropText: "Drop here to disable!", tintWhenIdle: false, content: content)
      zone.bareWhenIdle = disabled.isEmpty
      disabledTitle = disabled.isEmpty ? title : nil
      title.isHidden = disabled.isEmpty && dragOver != .disabled
      let group = SectionGroup([title, zone], spacing: 7)
      group.hover = { [weak self, weak title] on in
        self?.hoveredSection = on ? .disabled : nil
        title?.keys = on ? self?.keycaps(.toggleExtensionsManager) ?? [] : []
      }
      add(group)
      // "From folders on your Mac · n", once an import found any (`unpackedRow`).
      if !system.unpackedRecord.entries.isEmpty { add(SectionGroup([UnpackedRow(app: app, system: system)], spacing: 0)) }
      for case let group as SectionGroup in parts {
        for case let zone as DropZone in group.items {
          zone.over = dragOver == zone.target
          zone.dragging = dragging
          zone.entered = { [weak self] target in self?.setOver(target) }
          zone.exited = { [weak self] target in if self?.dragOver == target { self?.setOver(nil) } }
          zone.dropped = { [weak self] target, id in self?.drop(id, on: target) }
        }
      }
      needsLayout = true
      sizeChanged?()
    }

    private func add(_ view: NSView) {
      addSubview(view)
      parts.append(view)
    }

    private func grid(_ items: [ExtensionInfo], scope: ExtensionScope, workspaceID: UUID?) -> TileGrid {
      let grid = TileGrid(items.map { info in
        TwinExtensionManagerTile(app: app, system: system, info: info, scope: scope, workspaceID: workspaceID, draggable: true)
      })
      for tile in grid.tiles { tile.dragBegan = { [weak self] in self?.dragging = true; self?.refreshZones() } }
      return grid
    }

    /// The empty Disabled area's title, shown while a tile is over it.
    private weak var disabledTitle: SectionTitle?

    private func setOver(_ target: DropTarget?) {
      dragOver = target
      refreshZones()
    }

    private func refreshZones() {
      disabledTitle?.isHidden = dragOver != .disabled
      for case let group as SectionGroup in parts {
        for case let zone as DropZone in group.items {
          zone.over = dragOver == zone.target
          zone.dragging = dragging
        }
      }
      needsLayout = true
      sizeChanged?()
    }

    /// `dropDelegate(_:)`'s move.
    private func drop(_ id: String, on target: DropTarget) {
      dragOver = nil
      dragging = false
      let model = system.model
      guard let workspace = system.currentWorkspaceID else {
        if target == .global { model.move(id, to: .global, from: nil) }
        rebuild()
        return
      }
      switch target {
      case .global: model.move(id, to: .global, from: workspace)
      case .workspace: model.move(id, to: .workspace(workspace), from: workspace)
      case .disabled:
        system.disable(id)
        rebuild()
        return
      }
      Task { await model.syncChromeEnabledState(for: workspace) }
      rebuild()
    }

    func height(width: CGFloat) -> CGFloat {
      parts.reduce(0) { $0 + (($1 as? SectionGroup)?.height(width: width) ?? 0) } + CGFloat(max(0, parts.count - 1)) * 10
    }

    override func layout() {
      super.layout()
      var y: CGFloat = 0
      for part in parts {
        let h = (part as? SectionGroup)?.height(width: bounds.width) ?? 0
        part.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
        y += h + 10
      }
    }
  }

  /// "From folders on your Mac · 2" (`unpackedRow`): a `.dewPlain` button (no pressed look, the pointing hand), 34 pt tall, on the
  /// background highlighted (low) with 8 pt smooth corners, 12 pt in: the folder (body, secondary), 8 pt, the words
  /// (medium, taking the rest, on two lines in a narrow panel), how many aren't in Dew yet (semibold, secondary, while
  /// any), 8 pt, the chevron (caption bold, secondary). It opens the page.
  final class UnpackedRow: NSView {
    static let height: CGFloat = 34
    private let app: AppState
    private let system: ExtensionsSystem
    private let folder = TwinStillLayer()
    private let chevron = TwinStillLayer()
    private let title = twinG3Label("From folders on your Mac", font: .systemFont(ofSize: 13, weight: .medium), lines: 2)
    private let count = twinG3Label("", font: .systemFont(ofSize: 13, weight: .semibold), color: .secondaryLabelColor, lines: 1)
    private let toAdd: Int
    private var observation: TwinObservation?
    /// The theme's background, read by `observation` (the port rule: not in `layout()`).
    private var background: NSColor

    init(app: AppState, system: ExtensionsSystem) {
      self.app = app
      self.system = system
      toAdd = system.unpackedToAdd
      background = app.palette.background
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 8
      layer?.cornerCurve = .continuous
      for sub in [folder, chevron] { layer?.addSublayer(sub) }
      count.stringValue = "\(toAdd)"
      count.isHidden = toAdd == 0
      // The row's 34 pt fit two lines; a third is cut, as today's Text is in its fixed height.
      title.lineBreakMode = .byWordWrapping
      title.cell?.truncatesLastVisibleLine = true
      // Its fill follows the theme (a palette change doesn't lay the row out again by itself).
      observation = TwinObservation(value: { [weak self] in self?.app.palette.background }, changed: { [weak self] _ in
        guard let self else { return }
        self.background = self.app.palette.background
        self.needsLayout = true
      })
      for view in [title, count] { addSubview(view) }
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel(toAdd > 0 ? "From folders on your Mac, \(toAdd) to add" : "From folders on your Mac")
      E2EViewFramesTwin.tag(self, "extensions.unpacked")
      TwinPointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityPerformPress() -> Bool { system.openUnpackedExtensionsPage(); return true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { system.openUnpackedExtensionsPage() }
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      layer?.backgroundColor = background.highlighted(.low).cgColor(in: appearance)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      var x: CGFloat = 12
      if let g = TwinSymbols.image("folder.fill", pointSize: 13, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
        folder.contents = g.image
        folder.contentsScale = g.scale
        folder.frame = CGRect(x: x, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
        x += g.size.width + 8
      }
      var right = bounds.width - 12
      if let g = TwinSymbols.image("chevron.right", pointSize: 10, weight: .bold, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
        chevron.contents = g.image
        chevron.contentsScale = g.scale
        chevron.frame = CGRect(x: right - g.size.width, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
        right -= g.size.width + 8
      }
      CATransaction.commit()
      // The labels' cells draw 2 pt in from each side: their frames reach 2 pt past the text's edges.
      if !count.isHidden {
        let size = count.intrinsicContentSize
        count.frame = CGRect(x: right - size.width + 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        right -= size.width - 4 + 8
      }
      let width = max(0, right - x)
      title.preferredMaxLayoutWidth = width
      let h = min(bounds.height, ceil(title.intrinsicContentSize.height))
      title.frame = CGRect(x: x - 2, y: (bounds.height - h) / 2, width: width + 4, height: h)
    }
  }

  /// A section's views stacked `spacing` apart, its ⌘-hover reported (`.cmdHover`).
  final class SectionGroup: NSView {
    let items: [NSView]
    let spacing: CGFloat
    var hover: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    init(_ items: [NSView], spacing: CGFloat) {
      self.items = items
      self.spacing = spacing
      super.init(frame: .zero)
      for item in items { addSubview(item) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    static func height(of item: NSView, width: CGFloat) -> CGFloat {
      if let zone = item as? DropZone { return zone.height(width: width) }
      if let title = item as? SectionTitle { return title.height }
      if let tile = item as? TwinExtensionManagerTile { return tile.height(width: width) }
      if let inset = item as? TwinG3Inset { return inset.height(width: width) }
      if item is UnpackedRow { return UnpackedRow.height }
      return item.fittingSize.height
    }

    private var shown: [NSView] { items.filter { !$0.isHidden } }

    func height(width: CGFloat) -> CGFloat {
      shown.reduce(0) { $0 + Self.height(of: $1, width: width) } + CGFloat(max(0, shown.count - 1)) * spacing
    }

    override func layout() {
      super.layout()
      var y: CGFloat = 0
      for item in shown {
        let h = Self.height(of: item, width: bounds.width)
        item.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
        y += h + spacing
      }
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
    override func mouseEntered(with event: NSEvent) { hover?(true) }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hover?(false) }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil { hover?(false) }
    }
  }

  /// A section's heading (`ExtensionSectionTitle`): its icon (title 2, secondary, scaled), 8 pt, its title (medium,
  /// secondary, one line), and 16 pt key caps while ⌘-hovered; 20 pt above, 10 pt in.
  final class SectionTitle: NSView {
    private let app: AppState
    private let icon: String?
    private let scale: CGFloat
    private let glyph = TwinStillLayer()
    private let label: NSTextField
    var keys: [String] = [] { didSet { if keys != oldValue { needsLayout = true } } }
    private var caps: [CALayer] = []
    /// The theme's colours for the key caps (the port rule: read by `paletteObservation`, not in `layout()`).
    private var colors: TwinPaletteColors
    private var paletteObservation: TwinObservation?

    init(app: AppState, title: String, icon: String? = nil, scale: CGFloat = 1) {
      self.app = app
      colors = TwinPaletteColors(app.palette)
      self.icon = icon
      self.scale = scale
      label = twinG3Label(title, font: .systemFont(ofSize: 13, weight: .medium), color: .secondaryLabelColor, lines: 1)
      super.init(frame: .zero)
      wantsLayer = true
      glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
      layer?.addSublayer(glyph)
      addSubview(label)
      paletteObservation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
        guard let self else { return }
        self.colors = colors
        if !self.keys.isEmpty { self.needsLayout = true }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    var height: CGFloat { 20 + max(ceil(label.intrinsicContentSize.height), 22, keys.isEmpty ? 0 : 16) }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      let rowTop: CGFloat = 20
      let rowHeight = bounds.height - rowTop
      var x: CGFloat = 10
      if let icon, let drawn = TwinIconGlyph.draw(.symbol(icon), .init(color: .secondaryLabelColor, fontSize: 17, size: 22, height: 22), cache: nil,
                                                  offline: true, appearance: appearance, scale: scale) {
        glyph.contents = drawn.image
        glyph.contentsScale = scale
        glyph.setAffineTransform(.identity)
        glyph.frame = drawn.frame.offsetBy(dx: x, dy: rowTop + (rowHeight - 22) / 2)
        // `.scaleEffect(scale)`: about its centre, not changing its room.
        glyph.setAffineTransform(CGAffineTransform(scaleX: self.scale, y: self.scale))
        x += drawn.frame.width + 8
      } else {
        glyph.contents = nil
      }
      let l = label.intrinsicContentSize
      label.frame = CGRect(x: x - 2, y: rowTop + (rowHeight - l.height) / 2, width: min(l.width, bounds.width - x), height: l.height)
      x += l.width - 4 + 8
      for cap in caps { cap.removeFromSuperlayer() }
      caps = []
      if !keys.isEmpty, let host = layer {
        // In macOS's order (⌥⌘←).
        let drawn = TwinKeycap.row(keys, size: 16, style: .primary, colors: colors, appearance: appearance, scale: scale)
        _ = TwinKeycap.place(drawn, in: &caps, parent: host, x: x, midY: rowTop + rowHeight / 2, scale: scale)
      }
    }
  }

  /// A drop zone (`dropZone`): its tiles, and under them (or alone, when empty and tinted) the zone's line (body, medium,
  /// centred; in the zone's colour a step up, or secondary); at least 60 pt; the colour at 10 % while a tile is over it or it's
  /// empty, a 4 pt edge in it while a dragged tile is over it, r5.
  final class DropZone: NSView {
    let target: DropTarget
    private let app: AppState
    private let color: NSColor
    private let isEmpty: Bool
    private let idleText: String
    private let dropText: String
    private let tintWhenIdle: Bool
    private let content: TileGrid?
    private let line = twinG3Label("", font: .systemFont(ofSize: 13, weight: .medium), alignment: .center)
    private let edge = TwinStillShapeLayer()
    /// The disabled zone while empty: a clear 60 pt drop area only, until a tile is over it.
    var bareWhenIdle = false { didSet { needsLayout = true } }
    private var bare: Bool { bareWhenIdle && !over }
    var over = false { didSet { if over != oldValue { needsLayout = true } } }
    var dragging = false { didSet { if dragging != oldValue { needsLayout = true } } }
    var entered: ((DropTarget) -> Void)?
    var exited: ((DropTarget) -> Void)?
    var dropped: ((DropTarget, String) -> Void)?

    init(app: AppState, target: DropTarget, color: NSColor, isEmpty: Bool, idleText: String, dropText: String, tintWhenIdle: Bool = true,
         content: TileGrid?) {
      self.app = app
      self.target = target
      self.color = color
      self.isEmpty = isEmpty
      self.idleText = idleText
      self.dropText = dropText
      self.tintWhenIdle = tintWhenIdle
      self.content = content
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 5
      layer?.cornerCurve = .continuous
      layer?.masksToBounds = true
      edge.fillColor = nil
      edge.actions = ["path": NSNull(), "lineWidth": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(edge)
      if let content, !isEmpty { addSubview(content) }
      addSubview(line)
      // Pointer action: extension-drag
      registerForDraggedTypes([.string])
      E2EViewFramesTwin.tag(self, "extension.section.\(target)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var showsLine: Bool { !bare && (over || (isEmpty && tintWhenIdle)) }

    private func lineHeight(_ width: CGFloat) -> CGFloat {
      line.stringValue = dragging && over ? dropText : idleText
      line.preferredMaxLayoutWidth = max(0, width - 30)
      return ceil(line.intrinsicContentSize.height)
    }

    func height(width: CGFloat) -> CGFloat {
      guard !bare else { return 60 }
      var h: CGFloat = 0
      if !isEmpty, let content { h += content.height(width: width) }
      if showsLine { h += lineHeight(width) + (isEmpty ? 0 : 10) }
      return max(60, h)
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let tinted = !bare && (over || (isEmpty && tintWhenIdle))
      layer?.backgroundColor = tinted ? color.opacity(0.1).cgColor(in: appearance) : nil
      edge.frame = bounds
      edge.path = TwinShapes.continuous(bounds, radius: 5)
      edge.lineWidth = dragging && over ? 4 : 0
      edge.strokeColor = color.cgColor(in: appearance)
      var stack: CGFloat = 0
      let ch = !isEmpty ? content?.height(width: bounds.width) ?? 0 : 0
      let lh = showsLine ? lineHeight(bounds.width) + (isEmpty ? 0 : 10) : 0
      stack = ch + lh
      var y = ((bounds.height - stack) / 2).rounded()
      if !isEmpty, let content {
        content.frame = CGRect(x: 0, y: y, width: bounds.width, height: ch)
        y += ch
      }
      line.isHidden = !showsLine
      if showsLine {
        line.textColor = color == .secondaryLabelColor ? .secondaryLabelColor : color.highlighted(.mild)
        line.frame = CGRect(x: 15 - 2, y: y, width: bounds.width - 30 + 4, height: lineHeight(bounds.width))
      }
    }

    // `.onDrop(of: [.plainText, .utf8PlainText])`.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      entered?(target)
      return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .move }

    override func draggingExited(_ sender: NSDraggingInfo?) { exited?(target) }

    // Pointer action: extension-drag
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      guard let id = sender.draggingPasteboard.string(forType: .string) else { return false }
      let target = target
      let dropped = dropped
      DispatchQueue.main.async { dropped?(target, id) }
      return true
    }
  }

  /// `LazyVGrid(columns: [.adaptive(minimum: 150, alignment: .top)], spacing: 10)` with 1 pt around it: columns of equal
  /// width, 8 pt apart, rows 10 pt apart, each row as tall as its tallest tile. Desaturated (20 %) for the disabled zone:
  /// `.grayscale(0.8)` baked into each tile's colours (the port rule: no Core Image filter on a layer at rest).
  final class TileGrid: NSView {
    let tiles: [TwinExtensionManagerTile]
    var desaturated = false {
      didSet { for tile in tiles { tile.grayscale = desaturated ? 0.8 : 0 } }
    }

    init(_ tiles: [TwinExtensionManagerTile]) {
      self.tiles = tiles
      super.init(frame: .zero)
      for tile in tiles { addSubview(tile) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func columns(_ width: CGFloat) -> (count: Int, width: CGFloat) {
      let usable = width - 2
      let count = max(1, Int((usable + 8) / (150 + 8)))
      return (count, (usable - CGFloat(count - 1) * 8) / CGFloat(count))
    }

    private func rowHeights(_ width: CGFloat) -> [CGFloat] {
      let c = columns(width)
      return stride(from: 0, to: tiles.count, by: c.count).map { start in
        tiles[start..<min(start + c.count, tiles.count)].map { $0.height(width: c.width) }.max() ?? 0
      }
    }

    func height(width: CGFloat) -> CGFloat {
      let rows = rowHeights(width)
      return rows.reduce(0, +) + CGFloat(max(0, rows.count - 1)) * 10 + 2
    }

    override func layout() {
      super.layout()
      let c = columns(bounds.width)
      let rows = rowHeights(bounds.width)
      var y: CGFloat = 1
      for (row, h) in rows.enumerated() {
        for column in 0..<c.count {
          let index = row * c.count + column
          guard index < tiles.count else { break }
          tiles[index].frame = CGRect(x: 1 + CGFloat(column) * (c.width + 8), y: y, width: c.width, height: h)
        }
        y += h + 10
      }
    }
  }

  // MARK: Store

  /// Store mode (`ExtensionsStoreGrid`): the bundled "Popular" list by category (a heading each), tiles opening the Web
  /// Store page; an installed one uninstalls on a click.
  final class StoreGrid: NSView {
    struct Entry {
      let id: String
      let name: String
      let category: String
    }

    static let popular: [Entry] = [
      Entry(id: "aeblfdkhhhdcdjpifhhbdiojplfjncoa", name: "1Password", category: "Password Manager"),
      Entry(id: "nngceckbapebfimnlniiiahkandclblb", name: "Bitwarden", category: "Password Manager"),
      Entry(id: "fdjamakpfbbddfjaooikfcpapjohcfmg", name: "Dashlane", category: "Password Manager"),
      Entry(id: "hdokiejnpimakedhajhdlcegeplioahd", name: "LastPass", category: "Password Manager"),
      Entry(id: "bfogiafebfohielmmehodmfbbebbbpei", name: "Keeper", category: "Password Manager"),
      Entry(id: ExtensionDefaults.recommendedAdBlockerID, name: "uBlock Origin Lite", category: "Ad Blocker"),
      Entry(id: "kbfnbcaeplbcioakkpcpgfkobkghlhen", name: "Grammarly", category: "Productivity"),
      Entry(id: "eimadpbcbfnmbkopoojfekhnkhdbieeh", name: "Dark Reader", category: "Productivity"),
    ]

    private var parts: [(SectionTitle, StoreRow)] = []

    init(app: AppState, system: ExtensionsSystem) {
      super.init(frame: .zero)
      let categories = Self.popular.reduce(into: [String]()) { if !$0.contains($1.category) { $0.append($1.category) } }
      for category in categories {
        let title = SectionTitle(app: app, title: category)
        let row = StoreRow(Self.popular.filter { $0.category == category }.map { StoreTile(app: app, system: system, entry: $0) })
        addSubview(title)
        addSubview(row)
        parts.append((title, row))
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func height(width: CGFloat) -> CGFloat {
      parts.reduce(0) { $0 + $1.0.height + 10 + $1.1.height(width: width) } + CGFloat(max(0, parts.count - 1)) * 10
    }

    override func layout() {
      super.layout()
      var y: CGFloat = 0
      for (title, row) in parts {
        title.frame = CGRect(x: 0, y: y, width: bounds.width, height: title.height)
        y += title.height + 10
        let h = row.height(width: bounds.width)
        row.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
        y += h + 10
      }
    }
  }

  /// A category's tiles, in the manager's grid.
  final class StoreRow: NSView {
    private let tiles: [StoreTile]

    init(_ tiles: [StoreTile]) {
      self.tiles = tiles
      super.init(frame: .zero)
      for tile in tiles { addSubview(tile) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func columns(_ width: CGFloat) -> (count: Int, width: CGFloat) {
      let count = max(1, Int((width + 8) / (150 + 8)))
      return (count, (width - CGFloat(count - 1) * 8) / CGFloat(count))
    }

    func height(width: CGFloat) -> CGFloat {
      let c = columns(width)
      let rows = stride(from: 0, to: tiles.count, by: c.count).map { start in
        tiles[start..<min(start + c.count, tiles.count)].map { $0.height(width: c.width) }.max() ?? 0
      }
      return rows.reduce(0, +) + CGFloat(max(0, rows.count - 1)) * 10
    }

    override func layout() {
      super.layout()
      let c = columns(bounds.width)
      var y: CGFloat = 0
      var start = 0
      while start < tiles.count {
        let slice = tiles[start..<min(start + c.count, tiles.count)]
        let h = slice.map { $0.height(width: c.width) }.max() ?? 0
        for (column, tile) in slice.enumerated() {
          tile.frame = CGRect(x: CGFloat(column) * (c.width + 8), y: y, width: c.width, height: h)
        }
        y += h + 10
        start += c.count
      }
    }
  }

  /// A store tile (`StoreTile`): the icon (35 pt, 10 pt down), the name (medium, centred) and "Installed" / "Download now"
  /// (light, secondary; the second while hovered) 5 pt apart, 10 pt in (15 below), the panel colour a step up at 50 % while
  /// hovered (r5); ⓘ at the top right opens its Web Store page.
  final class StoreTile: NSView {
    private let app: AppState
    private let system: ExtensionsSystem
    private let entry: StoreGrid.Entry
    private let icon: TwinExtensionIcon
    private let name: NSTextField
    private let state = twinG3Label("", font: .systemFont(ofSize: 13, weight: .light), color: .secondaryLabelColor, alignment: .center, lines: 1)
    private let info = TwinG3GlyphButton(symbol: "info.circle.fill", pointSize: 13)
    private var hovered = false
    private var tracking: NSTrackingArea?
    private var observation: TwinObservation?
    /// Whether it's installed and the theme's background, read by `observation` (the port rule: not in `layout()`).
    private var look: Look

    private struct Look: Equatable {
      var installed: Bool
      var background: NSColor
    }

    init(app: AppState, system: ExtensionsSystem, entry: StoreGrid.Entry) {
      self.app = app
      self.system = system
      self.entry = entry
      look = Look(installed: system.model.info(entry.id) != nil, background: app.palette.background)
      icon = TwinExtensionIcon(system: system, id: entry.id, size: 35)
      name = twinG3Label(entry.name, font: .systemFont(ofSize: 13, weight: .medium), alignment: .center)
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 5
      layer?.cornerCurve = .continuous
      for view in [icon, name, state, info] as [NSView] { addSubview(view) }
      info.style = .plain
      info.setTip(app, "Open in the Web Store")
      info.setAccessibilityLabel("Open \(entry.name) in the Web Store")
      info.action = { [weak self] in self?.openDetail() }
      observation = TwinObservation(value: { [weak self] in self?.readLook() }, changed: { [weak self] _ in
        guard let self else { return }
        self.look = self.readLook()
        self.needsLayout = true
      })
    }

    private func readLook() -> Look { Look(installed: system.model.info(entry.id) != nil, background: app.palette.background) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var installed: Bool { system.model.info(entry.id) != nil }

    func height(width: CGFloat) -> CGFloat {
      name.preferredMaxLayoutWidth = max(0, width - 20)
      return 10 + 10 + 35 + 5 + ceil(name.intrinsicContentSize.height) + 5 + ceil(state.intrinsicContentSize.height) + 10 + 5
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      layer?.backgroundColor = look.background.highlighted(.low).opacity(hovered ? 0.5 : 0).cgColor(in: appearance)
      state.stringValue = look.installed ? "Installed" : "Download now"
      state.alphaValue = look.installed || hovered ? 1 : 0
      var y: CGFloat = 20
      icon.frame = CGRect(x: (bounds.width - 35) / 2, y: y, width: 35, height: 35)
      y += 35 + 5
      name.preferredMaxLayoutWidth = max(0, bounds.width - 20)
      let n = ceil(name.intrinsicContentSize.height)
      name.frame = CGRect(x: 10 - 2, y: y, width: bounds.width - 20 + 4, height: n)
      y += n + 5
      let s = ceil(state.intrinsicContentSize.height)
      state.frame = CGRect(x: 10 - 2, y: y, width: bounds.width - 20 + 4, height: s)
      let g = info.glyphSize
      info.frame = CGRect(x: bounds.width - 10 - g.width, y: 10, width: g.width, height: g.height)
    }

    private func openDetail() { system.context.openWebStorePage(entry.id) }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the hover look
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — the hover look
    override func mouseEntered(with event: NSEvent) { hovered = true; needsLayout = true }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hovered = false; needsLayout = true }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      if installed { system.uninstall(entry.id) } else { openDetail() }
    }
  }
}

/// A view `horizontal` points in from each side (a wrapping label).
@MainActor
final class TwinG3Inset: NSView {
  private let inner: NSView
  private let horizontal: CGFloat

  init(_ inner: NSView, horizontal: CGFloat) {
    self.inner = inner
    self.horizontal = horizontal
    super.init(frame: .zero)
    addSubview(inner)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat {
    if let label = inner as? NSTextField {
      label.preferredMaxLayoutWidth = max(0, width - horizontal * 2)
      return ceil(label.intrinsicContentSize.height)
    }
    return inner.fittingSize.height
  }

  override func layout() {
    super.layout()
    inner.frame = CGRect(x: horizontal - 2, y: 0, width: max(0, bounds.width - horizontal * 2 + 4), height: bounds.height)
  }
}

/// SF Pro Rounded (`.system(_, design: .rounded)`).
enum TwinG3Fonts {
  static func rounded(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
    return NSFont(descriptor: descriptor, size: size) ?? base
  }
}

/// A manager tile (`ExtensionManagerTile`): the icon (35 pt, 10 pt down), the name (medium,
/// centred) and, for one Chrome turned off until its new permissions are accepted, "Needs your OK" (caption, medium,
/// orange), 5 pt apart, 10 pt in (15 below); the panel colour a step up at 50 % while hovered (r5). A click opens its popup
/// (a disabled tile is turned on in this workspace; one needing approval opens Dew's prompt); the pin at the top right
/// (title 2) pins it to the title row; a right click: its menu. Drag it to another zone.
@MainActor
final class TwinExtensionManagerTile: NSView, NSDraggingSource {
  private let app: AppState
  private let system: ExtensionsSystem
  private let info: ExtensionInfo
  private let scope: ExtensionScope
  private let workspaceID: UUID?
  private let draggable: Bool
  var dragBegan: (() -> Void)?
  private let icon: TwinExtensionIcon
  private let name: NSTextField
  private let needs = twinG3Label("Needs your OK", font: .systemFont(ofSize: 10, weight: .medium), color: .systemOrange, alignment: .center, lines: 1)
  private let pin = TwinG3GlyphButton(symbol: "pin.fill", pointSize: 17)
  private var hovered = false
  private var pinHovered = false
  private var tracking: NSTrackingArea?
  private var mouseDownAt: NSPoint?
  private var observation: TwinObservation?
  /// Whether it's pinned and the theme's colours, read by `observation` (the port rule: not in `layout()`).
  private var look = Look()
  /// The Disabled zone's `.grayscale(0.8)`: its icon, its hover fill and "Needs your OK" drawn greyed.
  var grayscale: CGFloat = 0 {
    didSet {
      guard grayscale != oldValue else { return }
      icon.grayscale = grayscale
      needsLayout = true
    }
  }

  private struct Look: Equatable {
    var pinned = false
    var background: NSColor = .staticBackground
    var accent: NSColor = .accentMain
  }

  init(app: AppState, system: ExtensionsSystem, info: ExtensionInfo, scope: ExtensionScope, workspaceID: UUID?, draggable: Bool) {
    self.app = app
    self.system = system
    self.info = info
    self.scope = scope
    self.workspaceID = workspaceID
    self.draggable = draggable
    icon = TwinExtensionIcon(system: system, id: info.id, size: 35)
    name = twinG3Label(info.name, font: .systemFont(ofSize: 13, weight: .medium), alignment: .center)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 5
    layer?.cornerCurve = .continuous
    for view in [icon, name, needs] as [NSView] { addSubview(view) }
    needs.isHidden = !info.needsPermissionApproval
    if info.needsPermissionApproval { E2EViewFramesTwin.tag(needs, "extension.tile.needsPermissions.\(info.id)") }
    if scope != .disabled {
      pin.action = { [weak self] in
        guard let self else { return }
        self.system.model.setPinned(info.id, in: workspaceID, pinned: !self.isPinned)
      }
      pin.style = .plain
      addSubview(pin)
      E2EViewFramesTwin.tag(pin, "extension.tile.pin.\(info.id)")
    }
    E2EViewFramesTwin.tag(self, "extension.tile.\(info.id)")
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(info.name)
    observation = TwinObservation(value: { [weak self] in self?.readLook() }, changed: { [weak self] _ in
      guard let self else { return }
      self.look = self.readLook()
      self.needsLayout = true
    })
    look = readLook()
  }

  private func readLook() -> Look {
    Look(pinned: system.model.isPinned(info.id, in: workspaceID), background: app.palette.background, accent: app.palette.accent)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var isPinned: Bool { system.model.isPinned(info.id, in: workspaceID) }

  func height(width: CGFloat) -> CGFloat {
    name.preferredMaxLayoutWidth = max(0, width - 20)
    // 9 pt between the icon and the name, as today's VStack (5 pt spacing round a `Spacer(minLength: 0)`) draws it at 1x:
    // measured (5 left every name 4 px high, 10 left it 1 px low and every tile 1 px tall).
    return 10 + 10 + 35 + 9 + ceil(name.intrinsicContentSize.height) + (needs.isHidden ? 0 : 5 + ceil(needs.intrinsicContentSize.height)) + 10 + 5
  }

  private var pinTip: TwinToolTip?

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let fill = look.background.highlighted(.low).opacity(hovered ? 0.5 : 0)
    layer?.backgroundColor = TwinG3Grayscale.color(fill, amount: grayscale, appearance: appearance).cgColor(in: appearance)
    needs.textColor = TwinG3Grayscale.color(.systemOrange, amount: grayscale, appearance: appearance)
    var y: CGFloat = 20
    icon.frame = CGRect(x: (bounds.width - 35) / 2, y: y, width: 35, height: 35)
    // `Spacer(minLength: 0)` between the icon and the name, the VStack's 5 pt either side of it: the name sits at the tile's
    // bottom, at least 10 pt under the icon.
    name.preferredMaxLayoutWidth = max(0, bounds.width - 20)
    let n = ceil(name.intrinsicContentSize.height)
    let k = needs.isHidden ? 0 : 5 + ceil(needs.intrinsicContentSize.height)
    y = max(y + 35 + 9, bounds.height - 15 - k - n)
    name.frame = CGRect(x: 10 - 2, y: y, width: bounds.width - 20 + 4, height: n)
    if !needs.isHidden {
      needs.frame = CGRect(x: 10 - 2, y: y + n + 5, width: bounds.width - 20 + 4, height: k - 5)
    }
    if pin.superview != nil {
      let pinned = look.pinned
      pin.show(symbol: "pin.fill", color: pinned ? look.accent.opacity(pinHovered ? 0.7 : 1) : NSColor.secondaryLabelColor.opacity(pinHovered ? 0.5 : 0.1))
      pin.alphaValue = pinHovered ? 0.7 : 1
      if pinTip == nil { pinTip = TwinToolTip(on: pin, app: app, text: { [weak self] in self?.isPinned == true ? "Unpin" : "Pin to left panel" }) }
      pin.setAccessibilityLabel(pinned ? "Unpin \(info.name)" : "Pin \(info.name)")
      let g = pin.glyphSize
      pin.frame = CGRect(x: bounds.width - 10 - g.width, y: 10, width: g.width, height: g.height)
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovered = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovered = false; pinHovered = false; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseMoved(with event: NSEvent) {
    let over = pin.superview != nil && pin.frame.contains(convert(event.locationInWindow, from: nil))
    if over != pinHovered { pinHovered = over; needsLayout = true }
  }

  // Pointer action: extension-drag
  override func mouseDown(with event: NSEvent) { mouseDownAt = event.locationInWindow }

  // Pointer action: extension-drag
  override func mouseDragged(with event: NSEvent) {
    guard draggable, let start = mouseDownAt else { return }
    let p = event.locationInWindow
    guard hypot(p.x - start.x, p.y - start.y) > 3 else { return }
    mouseDownAt = nil
    // `.onDrag { NSItemProvider(object: info.id as NSString) }`.
    let item = NSDraggingItem(pasteboardWriter: info.id as NSString)
    let image = NSImage(size: bounds.size)
    // The dragged picture is the tile in its colours (today's drag preview draws the tile without the zone's grey).
    let grey = grayscale
    grayscale = 0
    layoutSubtreeIfNeeded()
    if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
      cacheDisplay(in: bounds, to: rep)
      image.addRepresentation(rep)
    }
    grayscale = grey
    item.setDraggingFrame(bounds, contents: image)
    dragBegan?()
    // Pointer action: extension-drag
    beginDraggingSession(with: [item], event: event, source: self)
  }

  // Pointer action: extension-drag
  override func mouseUp(with event: NSEvent) {
    defer { mouseDownAt = nil }
    guard mouseDownAt != nil, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    click()
  }

  override func accessibilityPerformPress() -> Bool { click(); return true }

  private func click() {
    let model = system.model
    if info.needsPermissionApproval {
      system.reviewNewPermissions(info.id, activate: scope == .disabled)
    } else if scope == .disabled, let workspaceID {
      model.enableInWorkspace(info.id, workspace: workspaceID)
      Task { await model.syncChromeEnabledState(for: workspaceID) }
    } else {
      system.togglePopup(info.id)
    }
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .move }

  /// `ExtensionTileMenu`.
  // Pointer action: extension-menu
  override func menu(for event: NSEvent) -> NSMenu? {
    let model = system.model
    let system = system
    let info = info
    let workspaceID = workspaceID
    let enabled = scope != .disabled
    let global = scope == .global
    var items: [DewMenuItem] = []
    if info.needsPermissionApproval {
      items.append(.button("Allow new permissions…") { [scope] in system.reviewNewPermissions(info.id, activate: scope == .disabled) })
      items.append(.divider)
    }
    if enabled {
      items.append(.button("Options", enabled: info.optionsURL != nil) { system.openOptions(info.id) })
      items.append(.divider)
      let pinned = model.isPinned(info.id, in: workspaceID)
      items.append(.button("Pin to left panel", checked: pinned) { model.setPinned(info.id, in: workspaceID, pinned: !pinned) })
    }
    if !global || !enabled {
      items.append(.button("Activate in all workspaces") {
        model.move(info.id, to: .global, from: workspaceID)
        Task { await model.syncChromeEnabledState(for: workspaceID) }
      })
    }
    if global || !enabled, let workspaceID {
      items.append(.button(system.workspaceLabel(workspaceID).map { "Activate only in \($0)" } ?? "Activate only in this workspace") {
        model.move(info.id, to: .workspace(workspaceID), from: workspaceID)
        Task { await model.syncChromeEnabledState(for: workspaceID) }
      })
    }
    items.append(.divider)
    if enabled { items.append(.button("Disable") { system.disable(info.id) }) }
    items.append(.button("Uninstall") { system.uninstall(info.id) })
    items.append(.divider)
    items.append(.button("Check for updates") {
      Task {
        await model.controller.refresh()
        system.context.showToast(ToastRequest(title: "Already up to date!", subtitle: "\(info.name) \(info.version)", icon: "checkmark.circle.fill",
                                              importance: .critical, sentiment: .positive))
      }
    })
    // `Text("Version: …")` in a menu: shown, not chosen.
    items.append(.button("Version: \(info.version)", enabled: false) {})
    return TwinMenus.menu(items)
  }
}
