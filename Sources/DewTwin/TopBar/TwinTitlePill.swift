import AppKit
import CoreImage
import DewCore

/// A page's title pill (TopBarView.swift's `TitleBarPill` with `BackForwardButtons`, in AppKit): back / forward at its
/// left, the focus indicator, then the favicon and title centred in the row while there's room, and the page's buttons
/// at its right (reload while the pointer is on the pill, copy link). A click on the title edits the address.
///
/// The title: 13 pt medium, primary at 80 % (100 % hovered), the whole title at 80 % again on the band unless its ink is
/// strong (`ToolbarInk.textOpacity`). Icons: 24 pt slots, 13 pt bold, the band's icon ink, the accent at 80 % hovered.
///
/// While the sidebar is hidden by choice (and always in a mini-window's pill), the workspace leads the title.
///
/// A right-click: Copy link, Edit link, "Settings for <site>…" (the site's settings in a popover under the pill, 350 pt
/// wide) and Preferences (Always show top bar, Show website address).
///
/// A private page's pill has the "Incognito" tag after its left controls; a page with video, Picture in Picture; a site
/// with saved or new passwords, the key. Every control says what it does in a tooltip.
@MainActor
final class TwinTitlePill: NSView {
  private let app: AppState
  let side: Bool
  var tab: BrowserTab? { didSet { if tab !== oldValue { favicon.tab = tab; summary?.tab = tab; observe() } } }
  var ink: ToolbarInk? { didSet { if ink != oldValue { needsLayout = true } } }

  private let back = TwinNavButton(forward: false)
  private let forward = TwinNavButton(forward: true)
  private let focusIndicator = TwinStillLayer()
  private let favicon: TwinFavicon
  private let title = TwinLabel(labelWithString: "")
  /// The title's size for its current words (measuring a text field on every layout was most of the top bar's time).
  private var measuredTitle: CGSize?
  private let titleGroup = NSView()
  private let reload: TwinPillIconButton
  private let copyLink: TwinPillIconButton
  /// Dew Agent's Summarize, after the focus indicator (not in a mini-window's pill or a private page's).
  private let summary: (any TitleSummaryButton)?
  /// "Translate", before copy link: on a page in another language, while its popover shows or Dew Agent rewords the page.
  private let translator = TwinPillIconButton(symbol: "character.bubble.fill")
  /// Picture in Picture, on a page with video (`.pip`); in the accent while it's out.
  private let pip = TwinPillIconButton(symbol: "pip.enter")
  /// The key (`.passwords`): the site's saved passwords, or Save password.
  private let passwords = TwinPillIconButton(symbol: "key.fill")
  /// `IncognitoTag`, on a private page.
  private let incognitoTag = TwinIncognitoTag()
  /// The focus indicator's box, for its tooltip ("Currently typing" / "Currently focused").
  private let focusHost = TwinClickThroughView()
  private lazy var translatorPopover = AppExtras.topBar?.translatorPopover(app: app)
  /// The page the translator's popover is attached for (nil: detached).
  private weak var translatorTab: BrowserTab?
  /// "<icon> Work /" before the title while the sidebar is hidden by choice (always in a mini-window's pill): a click
  /// shows the sidebar.
  private let breadcrumb = TwinBreadcrumb()
  /// The workspace breadcrumb may show (the main row's; never the side page's).
  var showsWorkspace = true { didSet { if showsWorkspace != oldValue { needsLayout = true } } }
  /// A mini-window's pill (`MiniWindowHeaderView`): the breadcrumb always (with `showsWorkspace`), no focus indicator,
  /// and a fill under the title while it's hovered (6 %, 10 % held).
  var miniWindow = false { didSet { if miniWindow != oldValue { needsLayout = true } } }
  private let hoverFill = TwinStillShapeLayer()
  /// The mini-window's Done hovered: the title struck through (primary at 70 %).
  var strikethrough = false { didSet { if strikethrough != oldValue { needsLayout = true } } }
  private let strike = TwinStrikethrough()
  private var hoveringPill = false
  private var hoveringTitle = false
  /// The pointer is on the title itself (TitleBarPill's `hoveringTitle == .center`: its click area between the left and
  /// right controls), not the pill's 5 pt edges, which only light it.
  private var hoveringCenter = false
  /// The title's click area as last laid out (between the left-hand controls and the right-hand buttons).
  private var titleZone: CGRect = .zero
  /// "Replace current page", while the pointer is on the title (`hoveringCenter`).
  private var replaceTip: TwinToolTip?
  private var tracking: NSTrackingArea?
  private var observation: TwinObservation?
  private var toolTips: [TwinToolTip] = []

  static let iconWidth: CGFloat = 24

  init(app: AppState, side: Bool) {
    self.app = app
    self.side = side
    favicon = TwinFavicon(app: app)
    reload = TwinPillIconButton(symbol: "arrow.clockwise")
    copyLink = TwinPillIconButton(symbol: "link")
    summary = AppExtras.topBar?.summaryButton(app: app, side: side)
    super.init(frame: .zero)
    wantsLayer = true
    titleGroup.wantsLayer = true
    title.font = NSFont.systemFont(ofSize: 13, weight: .medium)
    title.lineBreakMode = .byTruncatingTail
    title.maximumNumberOfLines = 1
    title.cell?.truncatesLastVisibleLine = true
    titleGroup.addSubview(breadcrumb)
    titleGroup.addSubview(favicon)
    titleGroup.addSubview(title)
    hoverFill.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(hoverFill)
    breadcrumb.action = { [weak app] in
      guard let app else { return }
      withAppAnimation(.fastSnap) { app.layout.showLeftPanel = true }
    }
    for view in ([titleGroup, back, forward, reload, copyLink, summary, translator, pip, passwords, incognitoTag, focusHost] as [NSView?]).compactMap { $0 } { addSubview(view) }
    // `app.togglePictureInPicture(of:)`: from a page's full screen it waits for the page to leave it first.
    pip.action = { [weak self] in if let self, let tab = self.tab { self.app.togglePictureInPicture(of: tab) } }
    passwords.action = { [weak self] in if let self, let tab = self.tab { self.app.passwords?.keyButtonAction(tabID: tab.id) } }
    focusIndicator.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(focusIndicator)
    back.action = { [weak self] in if let self, let tab = self.tab { self.app.runtime.goBack(tab) } }
    forward.action = { [weak self] in if let self, let tab = self.tab { self.app.runtime.goForward(tab) } }
    reload.action = { [weak self] in
      guard let self, let tab = self.tab else { return }
      tab.liveState.displaysLoading ? self.app.runtime.stop(tab) : self.app.runtime.reload(tab)
    }
    copyLink.action = { [weak self] in self?.copyLinkNow() }
    translator.highlighted = true
    translator.action = { [weak self] in self?.app.layout.showingTranslatorPopover = true }
    let prefix = side ? "topbar.side" : "topbar"
    E2EViewFramesTwin.tag(back, "\(prefix).back")
    E2EViewFramesTwin.tag(forward, "\(prefix).forward")
    E2EViewFramesTwin.tag(copyLink, "\(prefix).button.link")
    E2EViewFramesTwin.tag(translator, "\(prefix).button.character.bubble.fill")
    E2EViewFramesTwin.tag(translator, "topbar.translator")
    E2EViewFramesTwin.tag(pip, "\(prefix).button.pip.enter")
    E2EViewFramesTwin.tag(passwords, "\(prefix).button.key.fill")
    E2EViewFramesTwin.tag(self, side ? "topbar.side.titleBar" : "topbar.titleBar")
    setAccessibilityIdentifier("topbar.titleBar")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  private func observe() {
    observation?.cancel()
    laidCanGoBack = tab?.liveState.canGoBack
    observation = TwinObservation(value: { [weak self] in self?.readState() ?? TwinReads() }, changed: { [weak self] _ in
      guard let self else { return }
      // `TopBarNavigation.animationWrapper(.interactiveSpring(), value: tab.liveState.canGoBack)`: back coming or going
      // moves the pill's insides (the title re-centring) on that spring, and back / forward scale and fade in.
      let canGoBack = self.tab?.liveState.canGoBack
      guard canGoBack != self.laidCanGoBack else { self.needsLayout = true; return }
      self.laidCanGoBack = canGoBack
      self.layoutMotion = AnimationPolicy.app(.interactiveSpring())
      self.needsLayout = true
      self.layoutSubtreeIfNeeded()
      self.layoutMotion = nil
    })
    let side = self.side
    toolTips = [
      TwinToolTip(on: back, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip(side ? "Go back in side" : "Go back", shortcut: side ? app.keycaps(.goBackInSideView) : app.keycaps(.goBack))]
      },
      TwinToolTip(on: forward, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip(side ? "Go forward in side" : "Go forward", shortcut: side ? app.keycaps(.goForwardInSideView) : app.keycaps(.goForward))]
      },
      TwinToolTip(on: translator, app: app) { [DewToolTip("Translate")] },
      TwinToolTip(on: reload, app: app) { [weak self] in
        guard let self, let tab = self.tab else { return [] }
        return [DewToolTip(tab.liveState.displaysLoading ? "Stop loading" : "Reload page", shortcut: self.app.keycaps(.reloadPage))]
      },
      TwinToolTip(on: pip, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip("Toggle Picture-in-Picture", shortcut: side ? app.keycaps(.togglePipInSidePage) : app.keycaps(.togglePipInMainPage))]
      },
      TwinToolTip(on: passwords, app: app) { [weak self] in
        guard let self, let tab = self.tab else { return [] }
        return [DewToolTip(self.app.passwords?.pendingSave(tabID: tab.id) != nil ? "Save password" : "Passwords")]
      },
      TwinToolTip(on: copyLink, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip(side ? "Copy link in side" : "Copy link", shortcut: side ? app.keycaps(.copyLinkSidePage) : app.keycaps(.copyLinkMainPage))]
      },
      TwinToolTip(on: focusHost, app: app) { [weak self] in
        guard let self, let tab = self.tab else { return [] }
        return [DewToolTip(tab.liveState.isEditableFocused && self.app.showsTypingIndicator ? "Currently typing" : "Currently focused")]
      },
    ]
    // The pill's own: on the title, which a click opens to replace the page; not on the pill's 5 pt edges, which only light
    // it (crossing one on the way to a button flashed it). It waits from when the pointer reaches the title.
    let replace = TwinToolTip(on: self, app: app) { [weak app] in
      guard let app else { return [] }
      return [DewToolTip(side ? "Replace current page in side" : "Replace current page", icon: "magnifyingglass",
                         shortcut: app.keycaps(side ? .editSidePageLink : .editMainPageLink))]
    }
    replace.showWhen = { [weak self] in self?.hoveringCenter ?? false }
    replaceTip = replace
    toolTips.append(replace)
    needsLayout = true
  }

  /// What the pill shows, read (and so observed) and compared as a whole: a page writing the same title, address or
  /// loading state again while it runs lays nothing out.
  private func readState() -> TwinReads {
    var r = TwinReads()
    r.same(tab)
    guard let tab else { return r }
    r.add(tab.userFacingTitle)
    r.add(tab.url)
    r.add(tab.liveState.canGoForward)
    r.add(tab.liveState.canGoBack)
    r.add(app.runtime.canGoBack(tab))
    r.add(tab.liveState.displaysLoading)
    r.add(tab.liveState.isEditableFocused)
    r.add(tab.workspace?.liveState.focusedOn)
    r.add(app.splitScreenShowsSideTab)
    r.add(app.preferences.showURLInTitleBar)
    r.add(side ? app.palette.accentAlt : app.palette.accent)
    r.add(app.layout.leftPanelFloatingEnabled)
    r.add(app.focus.focusModeCache)
    r.add(tab.workspace?.title)
    r.add(tab.workspace?.workspaceIcon)
    r.add(tab.liveState.pageReport == nil)
    r.add(tab.isNativePage)
    r.add(app.backend?.ai.isOn(.summaries))
    r.add(tab.liveState.hasVideo)
    r.add(tab.liveState.isInPictureInPicture)
    r.add(app.passwords?.showsKeyButton(tabID: tab.id))
    r.add(tab.liveState.pageLanguage)
    r.add(tab.liveState.isDewAgentRewording)
    r.add(app.layout.showingTranslatorPopover)
    r.add(tab.url?.host())  // the site's settings popover closes on another site
    return r
  }

  /// TitleBarPill's `showsSummaryButton`: not in a mini-window, not on a private page (its incognito tag's place); a
  /// report, or a page with summaries on.
  private var showsSummary: Bool {
    guard !miniWindow, let tab, !app.runtime.isPrivate(tab) else { return false }
    return tab.liveState.pageReport != nil || (!tab.isNativePage && app.backend?.ai.isOn(.summaries) != false)
  }

  /// `showsWorkspace, miniWindow || (leftPanelFloatingEnabled && focusModeCache != true)`: not because focus mode floated
  /// a docked sidebar.
  private var breadcrumbWorkspace: Workspace? {
    guard showsWorkspace, !side, miniWindow || (app.layout.leftPanelFloatingEnabled && app.focus.focusModeCache != true) else { return nil }
    return tab?.workspace
  }

  // MARK: Layout

  /// The focused page's pill only (split screen has one per pane): its pane, or "Currently typing".
  private var focusSymbol: String? {
    guard !miniWindow, let tab, let ws = tab.workspace, ws.liveState.focusedOn != .app, (ws.liveState.focusedOn == .secondary) == side else { return nil }
    let typing = tab.liveState.isEditableFocused && app.showsTypingIndicator
    guard app.splitScreenShowsSideTab || typing else { return nil }
    return typing ? "text.cursor" : (side ? "rectangle.righthalf.inset.fill" : "rectangle.lefthalf.inset.fill")
  }

  /// The curve the next layout's moves run on (the top bar's, while it moves the pill with a shell change).
  var layoutMotion: Animation?
  /// The page's `canGoBack` as last laid out (its change animates, `observe`).
  private var laidCanGoBack: Bool?

  private func put(_ view: NSView, _ frame: CGRect) {
    TwinLayerMotion.set(view, frame: frame, animation: layoutMotion)
  }

  override func layout() {
    super.layout()
    // What it lays out from now is what it shows (`TwinObservation.resync`).
    defer { observation?.resync() }
    closeSitePopoverIfMoved()
    guard let tab else { return }
    let height = bounds.height
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    var left: CGFloat = 0
    // Back / forward, each 28 pt (its glyph's frame, at least 28).
    let canBack = app.runtime.canGoBack(tab), canForward = tab.liveState.canGoForward
    for (button, shown) in [(back, canBack), (forward, canForward)] {
      let appearing = shown && button.isHidden
      button.isHidden = !shown
      button.ink = ink
      if shown {
        let frame = CGRect(x: left, y: (height - Metrics.topBarButtonHeight) / 2, width: 28, height: Metrics.topBarButtonHeight)
        if appearing {
          // `.transition(.scale.combined(with: .opacity))`: in at its place, not from where it last was.
          TwinLayerMotion.set(button, frame: frame, animation: nil)
          button.appear(animation: layoutMotion)
        } else {
          put(button, frame)
        }
        left += 28
      }
    }
    left += 5
    // The focus indicator: 15 pt semibold, the accent (the band's ink where the accent doesn't read).
    if let symbol = focusSymbol {
      let accent = side ? app.palette.accentAlt : app.palette.accent
      let color = TwinInk.accent(accent, on: ink, appearance: appearance)
      if let image = TwinSymbols.image(symbol, pointSize: 15, weight: .semibold, color: color, appearance: appearance, scale: scale) {
        focusIndicator.contents = image.image
        focusIndicator.contentsScale = scale
        focusIndicator.frame = CGRect(x: left + (Self.iconWidth - image.size.width) / 2, y: (height - image.size.height) / 2,
                                      width: image.size.width, height: image.size.height)
        focusHost.frame = CGRect(x: left, y: 0, width: Self.iconWidth, height: height)
      }
      focusIndicator.isHidden = false
      left += Self.iconWidth
    } else {
      focusIndicator.isHidden = true
    }
    focusHost.isHidden = focusSymbol == nil
    summary?.isHidden = !showsSummary
    if showsSummary, let summary {
      summary.ink = ink
      put(summary, CGRect(x: left, y: (height - 30) / 2, width: Self.iconWidth, height: 30))
      left += Self.iconWidth
    }
    // `IncognitoTag`: 2 pt after the controls before it, 21 pt tall.
    let showsIncognito = app.runtime.isPrivate(tab)
    incognitoTag.isHidden = !showsIncognito
    if showsIncognito {
      put(incognitoTag, CGRect(x: left + TwinIncognitoTag.leading, y: (height - 21) / 2, width: TwinIncognitoTag.width, height: 21))
      left += TwinIncognitoTag.leading + TwinIncognitoTag.width
    }
    // Right: reload while the pointer is on the pill, then the translator, then copy link; 5 pt at the end.
    let showsTranslator = !miniWindow && AppExtras.topBar?.showsTranslator(on: tab, app: app) == true
    var right = bounds.width - 5
    // From the right: copy link, the translator, the key, Picture in Picture, reload (`rightButtons`' order, reversed).
    pip.symbol = tab.liveState.isInPictureInPicture ? "pip.exit" : "pip.enter"
    pip.highlighted = tab.liveState.isInPictureInPicture
    let showsPasswords = app.passwords?.showsKeyButton(tabID: tab.id) == true
    for (button, shown) in [(copyLink, true), (translator, showsTranslator), (passwords, showsPasswords), (pip, tab.liveState.hasVideo),
                            (reload, hoveringPill)] {
      button.isHidden = !shown
      button.ink = ink
      button.accent = side ? app.palette.accentAlt : app.palette.accent
      guard shown else { continue }
      right -= Self.iconWidth
      put(button, CGRect(x: right, y: 0, width: Self.iconWidth, height: height))
    }
    reload.symbol = tab.liveState.displaysLoading ? "xmark" : "arrow.clockwise"
    // `titleClickArea`: after the left-hand controls, up to the right-hand buttons.
    titleZone = CGRect(x: left, y: 0, width: max(0, right - left), height: height)
    // The translator's popover hangs from its button while it shows (TitleBarPill's `dewAgentTranslatorPopover`).
    if showsTranslator, translatorTab !== tab {
      translatorPopover?.attach(to: translator, tab: tab)
      translatorTab = tab
    } else if !showsTranslator, translatorTab != nil {
      translatorPopover?.detach()
      translatorTab = nil
    }
    // The title: favicon (15 pt) 4 pt before the text, centred between the left and right controls while there's room.
    let opacity = ink?.textOpacity(0.8) ?? 0.8
    let textOpacity = ink?.textOpacity(hoveringTitle ? 1 : 0.8) ?? (hoveringTitle ? 1 : 0.8)
    // Set and measured only when the words change: a page loading lays the top bar out many times a second.
    title.wantsLayer = true
    if app.preferences.showURLInTitleBar {
      let url = urlTitle(tab.url, hovering: hoveringTitle)
      if url != shownURLTitle || measuredTitle == nil {
        shownURLTitle = url
        title.attributedStringValue = url
        let size = title.intrinsicContentSize
        measuredTitle = CGSize(width: ceil(size.width), height: ceil(size.height))
      }
      if let layer = title.layer { TwinLayerMotion.set(layer, "opacity", to: 1, animation: layoutMotion) }
    } else {
      let text = tab.userFacingTitle ?? ""
      if shownURLTitle != nil || text != title.stringValue || measuredTitle == nil {
        shownURLTitle = nil
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.stringValue = text
        let size = title.intrinsicContentSize
        measuredTitle = CGSize(width: ceil(size.width), height: ceil(size.height))
      }
      title.textColor = .labelColor
      // The primary at 80 %, all of it hovered, eased with the hover (`.animationWrapper(.fastSnap, value: hoveringTitle)`).
      if let layer = title.layer { TwinLayerMotion.set(layer, "opacity", to: CGFloat(textOpacity), animation: layoutMotion) }
    }
    titleGroup.alphaValue = opacity
    let textWidth = measuredTitle?.width ?? 0
    // The breadcrumb: 13 pt medium at 50 % (70 % with the pointer on the title), 5 pt before the favicon.
    var crumbWidth: CGFloat = 0
    if let ws = breadcrumbWorkspace {
      breadcrumb.isHidden = false
      breadcrumb.show(ws, opacity: ink?.textOpacity(hoveringTitle ? 0.7 : 0.5) ?? (hoveringTitle ? 0.7 : 0.5), appearance: appearance, scale: scale)
      crumbWidth = breadcrumb.naturalWidth + 5
    } else {
      breadcrumb.isHidden = true
    }
    let natural = crumbWidth + 15 + 4 + textWidth
    let leftMin = left + 5, rightMin = bounds.width - right + 5 - 5
    let room = max(0, bounds.width - leftMin - rightMin - 10)
    let groupWidth = min(natural, room)
    // Short of room, the breadcrumb and the title share it (neither under half while both need more).
    let shownCrumb = crumbWidth == 0 ? 0 : min(crumbWidth, max(groupWidth / 2, groupWidth - (15 + 4 + textWidth)))
    // Centred in the pill when both sides' minimums allow, else pushed off the larger one.
    var x = (bounds.width - groupWidth) / 2
    x = max(x, leftMin + 5)
    x = min(x, bounds.width - rightMin - 5 - groupWidth)
    put(titleGroup, CGRect(x: x, y: 0, width: groupWidth, height: height))
    // The row between the left-hand controls and the title (window x), for an agent's marker label on the card's edge
    // (`publishTitleGap`); not a mini-window's (its page has no card).
    if !miniWindow, window != nil {
      let pillMinX = convert(CGPoint.zero, to: nil).x
      // `leftControlsWidth`: one icon's width, the focus indicator's, and back / forward.
      let controls = CGFloat(1 + (focusSymbol != nil ? 1 : 0) + (showsSummary ? 1 : 0)) * Self.iconWidth + CGFloat([canBack, canForward].filter { $0 }.count) * 28
        + (showsIncognito ? TwinIncognitoTag.width + TwinIncognitoTag.leading : 0)
      let leading = pillMinX + controls + 5, titleMinX = pillMinX + x
      AgentPresence.shared.setTitleGap(titleMinX > leading ? leading...titleMinX : nil, for: tab.id)
    }
    if shownCrumb > 0 { put(breadcrumb, CGRect(x: 0, y: 0, width: max(0, shownCrumb - 5), height: height)) }
    put(favicon, CGRect(x: shownCrumb, y: (height - 15) / 2, width: 15, height: 15))
    let textHeight = measuredTitle?.height ?? 0
    put(title, CGRect(x: shownCrumb + 19, y: (height - textHeight) / 2, width: max(0, groupWidth - shownCrumb - 19), height: textHeight))
    if miniWindow {
      if strike.bar.superlayer == nil { titleGroup.layer?.addSublayer(strike.bar) }
      title.wantsLayer = true
      strike.update(strikethrough, over: title, color: NSColor.labelColor.opacity(0.7), appearance: appearance)
      layoutFaviconSaturation(struck: strikethrough)
    }
    // `MiniWindowPillHover`.
    hoverFill.isHidden = !miniWindow
    if miniWindow {
      hoverFill.frame = bounds
      hoverFill.path = TwinShapes.continuous(bounds, radius: Metrics.tabActionCornerRadius)
      let fill: CGFloat = hoveringTitle ? (pressingTitle ? 0.1 : 0.06) : 0
      TwinLayerMotion.replace(hoverFill, "fillColor", to: NSColor.labelColor.opacity(fill).cgColor(in: appearance),
                              animation: AnimationPolicy.app(.easeInOut(duration: 0.1)))
    }
  }

  // MARK: Hover and click

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { setHover(event) }
  override func mouseMoved(with event: NSEvent) { setHover(event) }
  override func mouseExited(with event: NSEvent) {
    hoveringPill = false
    hoveringTitle = false
    setHoveringCenter(false)
    hoverLaidOut()
  }

  /// TitleBarPill's `hoverZone(.center, _)`: the tooltip's `showWhen`.
  private func setHoveringCenter(_ on: Bool) {
    guard on != hoveringCenter else { return }
    hoveringCenter = on
    replaceTip?.showWhenChanged()
  }

  private func setHover(_ event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    let overTitle = bounds.contains(point) && !back.frame.contains(point) && !forward.frame.contains(point)
      && !copyLink.frame.contains(point) && !(reload.isHidden ? false : reload.frame.contains(point))
      && !(summary.map { $0.isHidden ? false : $0.frame.contains(point) } ?? false) && !(translator.isHidden ? false : translator.frame.contains(point))
      && !(pip.isHidden ? false : pip.frame.contains(point)) && !(passwords.isHidden ? false : passwords.frame.contains(point))
    setHoveringCenter(bounds.contains(point) && titleZone.contains(point))
    guard !hoveringPill || overTitle != hoveringTitle else { return }
    hoveringPill = true
    hoveringTitle = overTitle
    hoverLaidOut()
    // Reload came in at the right as the pointer reached the pill: the title's area as it is now.
    setHoveringCenter(titleZone.contains(point))
  }

  /// A hover change lays the title out on `.animationWrapper(showURLInTitleBar ? .slowSmooth : .fastSnap, value: hoveringTitle)`:
  /// the scheme coming in re-centres the address slowly; the title's 80 → 100 % quickly.
  private func hoverLaidOut() {
    let previous = layoutMotion
    layoutMotion = AnimationPolicy.app(app.preferences.showURLInTitleBar ? .slowSmooth : .fastSnap)
    needsLayout = true
    layoutSubtreeIfNeeded()
    layoutMotion = previous
  }

  private var pressingTitle = false

  override func mouseDown(with event: NSEvent) {
    pressingTitle = true
    if miniWindow { needsLayout = true }
  }

  override func mouseUp(with event: NSEvent) {
    pressingTitle = false
    if miniWindow { needsLayout = true }
    guard let tab, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id)))
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .pointingHand)
  }

  override func removeFromSuperview() {
    if translatorTab != nil { translatorPopover?.detach() }
    translatorTab = nil
    super.removeFromSuperview()
  }

  // MARK: The right-click menu and the site's settings (`.contextMenu`, `.popover(isPresented: $showingSitePreferences)`)

  private var sitePopover: NSPopover?
  /// The page and site the popover is about: another page or site closes it (`.onChange(of: tab.url?.host())`, `tab.id`).
  private var sitePopoverFor: (tab: UUID, host: String?)?

  override func menu(for event: NSEvent) -> NSMenu? {
    guard let tab else { return nil }
    let host = tab.url?.host()
    let app = self.app
    return TwinMenus.menu([
      .button("Copy link" + (side ? " (side)" : "")) { [weak self] in self?.copyLinkNow() },
      .button("Edit link" + (side ? " (side)" : "")) { [weak app] in app?.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id))) },
      .divider,
      .button("Settings for \(host ?? "this website")…", enabled: host != nil && app.commandSystem?.sitePreferences != nil) { [weak self] in
        self?.showSitePreferences()
      },
      .divider,
      .menu("Preferences", [
        .button("Always show top bar", checked: !app.preferences.enableAutoHideTopBar) { [weak app] in
          guard let app else { return }
          app.preferences.enableAutoHideTopBar.toggle()
          app.layout.autoHideTopBar = app.preferences.enableAutoHideTopBar
        },
        .button("Show website address", checked: app.preferences.showURLInTitleBar) { [weak app] in app?.preferences.showURLInTitleBar.toggle() },
      ]),
    ])
  }

  /// `commands.sitePreferencesPopover(host:isSideTab:privateProfile:pageProfile:pageURL:tabID:)`: the site's settings with
  /// its page tweaks and Website data, 350 pt wide, under the pill (`arrowEdge: .bottom`).
  private func showSitePreferences() {
    guard let tab, let host = tab.url?.host(), let commands = app.commandSystem, let sites = commands.sitePreferences, window != nil else { return }
    // `sitePreferenceEditor(host:privateProfile:pageProfile:pageURL:)`: a private page's edits stay in memory for the
    // session, in its off-the-record context; a "separate cookies" workspace's page gets its own profile's.
    let editor: SitePreferenceEditor
    if let privateProfile = app.privateProfile(of: tab) {
      guard let privateStore = sites.privateStore else { return }
      editor = SitePreferenceEditor(host: host, store: privateStore, engine: sites.engine, profile: privateProfile, pageURL: tab.url)
    } else {
      editor = SitePreferenceEditor(host: host, store: sites.store, engine: sites.engine, pageProfile: app.pageProfile(of: tab), pageURL: tab.url)
    }
    sitePopover?.close()
    let content = TwinSitePreferencesView(editor: editor, env: commands.env, app: app, showsWebsiteData: true, tabID: tab.id)
    content.setAccessibilityIdentifier("topbar.sitePreferences")
    let size = CGSize(width: 350, height: content.height(width: 350))
    content.frame = CGRect(origin: .zero, size: size)
    let controller = NSViewController()
    controller.view = content
    let popover = NSPopover()
    popover.behavior = .transient
    popover.contentViewController = controller
    popover.contentSize = size
    content.dismiss = { [weak popover] in popover?.close() }
    popover.show(relativeTo: bounds, of: self, preferredEdge: isFlipped ? .maxY : .minY)
    sitePopover = popover
    sitePopoverFor = (tab.id, host)
  }

  /// Another page, or the page on another site: the popover goes.
  private func closeSitePopoverIfMoved() {
    guard let shown = sitePopoverFor else { return }
    if sitePopover?.isShown != true || tab?.id != shown.tab || tab?.url?.host() != shown.host {
      sitePopover?.close()
      sitePopover = nil
      sitePopoverFor = nil
    }
  }

  /// The mini-window's favicon under Done: `.saturation(strikethrough ? 0.2 : 1)` on `.easeInOut(duration: 0.2)
  /// .delay(strikethrough ? 0.2 : 0)`, after the line is drawn through the title.
  private var faviconStruck: Bool?
  private var faviconSaturationWork: DispatchWorkItem?

  private func layoutFaviconSaturation(struck: Bool) {
    guard TwinMeasure.coreImage, struck != faviconStruck, let layer = favicon.layer else { return }
    let first = faviconStruck == nil
    faviconStruck = struck
    // At rest unstruck (saturation 1) the icon has no filter: a filter at rest still sent every commit with the pill in it
    // through Core Image (a page that keeps changing its title, Speedometer, commits the pill all the time).
    if first, !struck { return }
    favicon.layerUsesCoreImageFilters = true
    if layer.filters == nil, let filter = CIFilter(name: "CIColorControls") {
      filter.name = "colors"
      filter.setValue(1, forKey: kCIInputSaturationKey)
      layer.filters = [filter]
    }
    faviconSaturationWork?.cancel()
    let motion = first ? nil : AnimationPolicy.app(.easeInOut(duration: 0.2))
    let apply = { [weak self, weak layer] in
      guard let layer else { return }
      TwinLayerMotion.replace(layer, "filters.colors.inputSaturation", to: struck ? 0.2 : 1, animation: motion)
      guard !struck else { return }
      // Back at 1 once the ease ends: the filter comes off.
      let off = DispatchWorkItem { [weak self, weak layer] in
        guard let self, let layer, self.faviconStruck == false else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.filters = nil
        CATransaction.commit()
      }
      self?.faviconSaturationWork = off
      DispatchQueue.main.asyncAfter(deadline: .now() + (motion?.duration ?? 0) + 0.05, execute: off)
    }
    if struck, !first {
      let work = DispatchWorkItem(block: apply)
      faviconSaturationWork = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    } else {
      apply()
    }
  }

  /// The URL title as last set (nil: the page's title shows).
  private var shownURLTitle: NSAttributedString?

  /// `URLTitle` ("Show website address"): the scheme only while the pointer is on the title (60 %), the host medium at
  /// 80 %, the path at 60 %, the query and fragment at 62.5 % of that; body, one line.
  private func urlTitle(_ url: URL?, hovering: Bool) -> NSAttributedString {
    let regular = NSFont.systemFont(ofSize: 13), medium = NSFont.systemFont(ofSize: 13, weight: .medium)
    func ink(_ opacity: CGFloat) -> NSColor { NSColor.labelColor.opacity(self.ink?.textOpacity(opacity) ?? opacity) }
    let out = NSMutableAttributedString()
    guard let url, let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      out.append(NSAttributedString(string: url?.absoluteString ?? "", attributes: [.font: regular, .foregroundColor: NSColor.labelColor]))
      return out
    }
    if hovering, let scheme = comps.scheme { out.append(NSAttributedString(string: "\(scheme)://", attributes: [.font: regular, .foregroundColor: ink(0.6)])) }
    out.append(NSAttributedString(string: comps.host ?? "", attributes: [.font: medium, .foregroundColor: ink(0.8)]))
    if !comps.path.isEmpty && comps.path != "/" { out.append(NSAttributedString(string: comps.path, attributes: [.font: regular, .foregroundColor: ink(0.6)])) }
    if let q = comps.query { out.append(NSAttributedString(string: "?\(q)", attributes: [.font: regular, .foregroundColor: ink(0.6 * 0.625)])) }
    if let f = comps.fragment { out.append(NSAttributedString(string: "#\(f)", attributes: [.font: regular, .foregroundColor: ink(0.6 * 0.625)])) }
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingMiddle
    out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length))
    return out
  }

  private func copyLinkNow() {
    guard let tab, let url = tab.url else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.absoluteString, forType: .string)
    app.toasts.post(Toast(title: "Copied link", text: url.host() ?? url.absoluteString, icon: "link", iconColorRole: side ? .accentAlt : .accent))
  }
}

/// Back or forward (`BackForwardButtons` + `TopBarGlyph`): `chevron.left` (turned for forward) at 16 pt in the band's icon
/// ink; hovered it grows to 1.2× (`interactiveSpring`), held it shrinks to 0.9 and springs back (0.2 s, damping 0.3).
@MainActor
final class TwinNavButton: NSView {
  var action: (() -> Void)?
  var ink: ToolbarInk? { didSet { if ink != oldValue { needsLayout = true } } }
  private let forward: Bool
  private let glyph = TwinStillLayer()
  private var tracking: NSTrackingArea?
  private var hovering = false
  private var pressing = false

  init(forward: Bool) {
    self.forward = forward
    super.init(frame: .zero)
    wantsLayer = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let color: NSColor = ink?.strong == true ? .labelColor : .secondaryLabelColor
    guard let image = TwinSymbols.image("chevron.left", pointSize: Metrics.topBarSymbolSize, color: color, appearance: effectiveAppearance,
                                        scale: window?.backingScaleFactor ?? 2) else { return }
    glyph.contents = image.image
    glyph.contentsScale = image.scale
    glyph.bounds = CGRect(origin: .zero, size: image.size)
    glyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
    if forward { glyph.setAffineTransform(CGAffineTransform(rotationAngle: .pi)) }
  }

  /// `TopBarGlyph`'s two `.animation(value:)`s: a hover change on `interactiveSpring()`; a press on it too, the let-go on
  /// response 0.2, damping 0.3 (hovered or not).
  private func applyScale(pressChanged: Bool) {
    let scale: CGFloat = pressing ? 0.9 : hovering ? 1.2 : 1
    let animation: Animation = pressChanged && !pressing ? .spring(response: 0.2, dampingFraction: 0.3) : .interactiveSpring()
    TwinLayerMotion.set(glyph, "transform.scale", to: scale, animation: AnimationPolicy.app(animation))
  }

  /// Shown again under `animation` (`.transition(.scale.combined(with: .opacity))`): from nothing at its centre, fading in.
  func appear(animation: Animation?) {
    guard let animation, let layer else { return }
    layoutSubtreeIfNeeded()
    layer.opacity = 0
    TwinLayerMotion.set(layer, "opacity", to: 1, animation: animation)
    TwinLayerMotion.set(glyph, "transform.scale", to: 0, animation: nil)
    TwinLayerMotion.set(glyph, "transform.scale", to: pressing ? 0.9 : hovering ? 1.2 : 1, animation: animation)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { hovering = true; applyScale(pressChanged: false) }
  override func mouseExited(with event: NSEvent) { hovering = false; applyScale(pressChanged: false) }

  // Taken away under the pointer (back hidden on the first page, the pill gone) while hovered or held: no exit or let-go
  // comes (`TopBarTrackingNSView`). The hover ends here, or it came back grown.
  override func viewDidHide() {
    super.viewDidHide()
    endHover()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { endHover() }
  }

  private func endHover() {
    guard hovering || pressing else { return }
    hovering = false
    pressing = false
    TwinLayerMotion.set(glyph, "transform.scale", to: 1, animation: nil)
  }

  override func mouseDown(with event: NSEvent) { pressing = true; applyScale(pressChanged: true) }
  override func mouseUp(with event: NSEvent) {
    pressing = false
    applyScale(pressChanged: true)
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .pointingHand)
  }
}

/// A title pill's icon button (`TitleBarIconButton`): 13 pt bold, the band's icon ink, the accent at 80 % while hovered.
@MainActor
final class TwinPillIconButton: NSView {
  var action: (() -> Void)?
  var symbol: String { didSet { if symbol != oldValue { needsLayout = true } } }
  var ink: ToolbarInk? { didSet { if ink != oldValue { needsLayout = true } } }
  var accent: NSColor = .accentMain { didSet { if accent != oldValue { needsLayout = true } } }
  /// In the accent at rest too (`TitleBarIconButton.highlighted`: the translator).
  var highlighted = false { didSet { if highlighted != oldValue { needsLayout = true } } }
  private let glyph = TwinStillLayer()
  private var tracking: NSTrackingArea?
  private var hovering = false
  /// `PressShrinkButtonStyle()`: held, the glyph shrinks to 85 % and springs back.
  private let press = TwinPress(scale: 0.85)

  init(symbol: String) {
    self.symbol = symbol
    super.init(frame: .zero)
    wantsLayer = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let color = hovering || highlighted ? TwinInk.accent(accent, on: ink, appearance: appearance, opacity: 0.8)
      : (ink?.strong == true ? NSColor.labelColor : .secondaryLabelColor)
    guard let image = TwinSymbols.image(symbol, pointSize: 13, weight: .bold, color: color, appearance: appearance,
                                        scale: window?.backingScaleFactor ?? 2) else { return }
    glyph.contents = image.image
    glyph.contentsScale = image.scale
    glyph.bounds = CGRect(origin: .zero, size: image.size)
    glyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
  override func mouseDown(with event: NSEvent) { press.down(self) }
  override func mouseDragged(with event: NSEvent) { press.dragged(event, in: self) }
  override func mouseUp(with event: NSEvent) {
    press.up(self)
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .pointingHand)
  }
}

/// ToolbarInk's colour choices on NSColor (ToolbarInk+SwiftUI.swift's `accent`).
@MainActor
enum TwinInk {
  /// `accent` at `opacity` on the band where it reaches 3:1 over every point of it, else the band's primary ink.
  static func accent(_ accent: NSColor, on ink: ToolbarInk?, appearance: NSAppearance, opacity: Double = 1) -> NSColor {
    guard let ink, let bandAppearance = NSAppearance(named: ink.isDark ? .darkAqua : .aqua) else { return accent.opacity(opacity) }
    let reads = accent.srgbRGBA(for: bandAppearance).minimumContrast(over: ink.backgrounds, opacity: opacity) >= Contrast.icon
    return reads ? accent.opacity(opacity) : NSColor.labelColor.opacity(opacity)
  }
}

/// The workspace breadcrumb (`TitleBarPill`'s): its icon (glyphs in a 20 pt box, images 16 pt r4, 13 pt medium), its
/// name (13 pt medium) and "/" (15 pt medium, 1 pt each side), 4 pt apart, in primary at `opacity`; held it shrinks to
/// 95 % and springs back; a click shows the sidebar.
@MainActor
final class TwinBreadcrumb: NSView {
  var action: (() -> Void)?
  private let icon = TwinStillLayer()
  private let name = TwinLabel(labelWithString: "")
  private let slash = TwinLabel(labelWithString: "/")
  private let press = TwinPress(scale: 0.95)
  private var iconBox: CGFloat = 16
  private(set) var naturalWidth: CGFloat = 0

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
    layer?.addSublayer(icon)
    name.font = .systemFont(ofSize: 13, weight: .medium)
    name.lineBreakMode = .byTruncatingTail
    name.maximumNumberOfLines = 1
    slash.font = .systemFont(ofSize: 15, weight: .medium)
    addSubview(name)
    addSubview(slash)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  /// What it was last drawn for: the top bar lays out on every shell change, and redrawing the icon and setting the
  /// name's colour each time was a share of a toggle's commit (2 ms in a trace).
  private var drawnFor: String?

  func show(_ workspace: Workspace, opacity: Double, appearance: NSAppearance, scale: CGFloat) {
    let key = "\(workspace.id)|\(String(describing: workspace.workspaceIcon))|\(workspace.title ?? "")|\(opacity)|\(appearance.name.rawValue)|\(scale)"
    guard key != drawnFor else { return }
    drawnFor = key
    let shown = workspace.workspaceIcon
    // `WorkspaceIcon.isIconLike`: emoji and symbols in a 20 pt box, images 16 pt.
    if case .symbolOrEmoji = shown { iconBox = 20 } else { iconBox = 16 }
    let ink = NSColor.labelColor.opacity(opacity)
    if let drawn = TwinWorkspaceIcon.draw(shown, color: ink, fontSize: 13, weight: .medium, box: iconBox, imageCornerRadius: 4,
                                          maxGlyphWidth: nil, appearance: appearance, scale: scale) {
      icon.contents = drawn.image
      icon.contentsScale = scale
      icon.frame = drawn.frame
    }
    // (Set only when it's different: setting a label's words lays the window out again.)
    if name.stringValue != workspace.title ?? "" { name.stringValue = workspace.title ?? "" }
    name.textColor = ink
    slash.textColor = ink
    setAccessibilityLabel(workspace.title ?? "")
    naturalWidth = iconBox + 4 + (name.intrinsicContentSize.width - 4) + 4 + 1 + (slash.intrinsicContentSize.width - 4) + 1
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let h = bounds.height
    icon.position = CGPoint(x: icon.frame.width / 2 + (iconBox - icon.frame.width) / 2, y: h / 2)
    let ss = slash.intrinsicContentSize
    let slashX = bounds.width - 1 - (ss.width - 4) - 2
    slash.frame = CGRect(x: slashX, y: (h - ss.height) / 2, width: ss.width, height: ss.height)
    let ns = name.intrinsicContentSize
    let nameX = iconBox + 4
    name.frame = CGRect(x: nameX - 2, y: (h - ns.height) / 2, width: max(0, min(ns.width, slashX + 2 - 1 - 4 - nameX + 4)), height: ns.height)
  }

  override func mouseDown(with event: NSEvent) { press.down(self) }
  override func mouseDragged(with event: NSEvent) { press.dragged(event, in: self) }
  override func mouseUp(with event: NSEvent) {
    press.up(self)
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .pointingHand)
  }
}

/// The top bar's "Incognito" tag (`IncognitoTag`): the incognito symbol (12.5 pt, 13 pt wide) and "Incognito" (11.5 pt
/// semibold) 5 pt apart, 7 pt in, 21 pt tall, in `#d9d1ff` on fig at 16 % (r5).
@MainActor
final class TwinIncognitoTag: NSView {
  static let leading: CGFloat = 2
  static let symbolWidth: CGFloat = 13
  static let fontSize: CGFloat = 11.5
  static let width: CGFloat = {
    let word = ("Incognito" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]).width
    return 7 + symbolWidth + 5 + ceil(word) + 7
  }()
  private let symbol = TwinStillLayer()
  private let label = TwinLabel(labelWithString: "Incognito")

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 5
    layer?.cornerCurve = .continuous
    layer?.addSublayer(symbol)
    label.font = .systemFont(ofSize: Self.fontSize, weight: .semibold)
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityLabel("Incognito")
    setAccessibilityIdentifier("topbar.incognitoTag")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    layer?.backgroundColor = InkGlass.tag.cgColor(in: appearance)
    label.textColor = InkGlass.tagText
    if let image = TwinSymbols.image(DewSymbol.incognito.rawValue, pointSize: 12.5, color: InkGlass.tagText, appearance: appearance,
                                     scale: window?.backingScaleFactor ?? 2) {
      symbol.contents = image.image
      symbol.contentsScale = image.scale
      symbol.frame = CGRect(x: 7 + (Self.symbolWidth - image.size.width) / 2, y: (bounds.height - image.size.height) / 2,
                            width: image.size.width, height: image.size.height)
    }
    let ls = label.intrinsicContentSize
    label.frame = CGRect(x: 7 + Self.symbolWidth + 5 - 2, y: (bounds.height - ls.height) / 2, width: ls.width, height: ls.height)
  }
}
