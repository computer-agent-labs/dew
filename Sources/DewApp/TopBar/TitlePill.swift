import AppKit
import CoreImage
import DewCore

/// A page's title pill: back / forward at its left, the focus indicator, then the favicon and title centred in the row
/// while there's room, and the page's buttons at its right (reload while the pointer is on the pill, copy link). A
/// click on the title edits the address ("Replace current page" in its tooltip); holding back or forward 0.5 s opens
/// the history menu (`HistoryMenu`).
///
/// The title: 13 pt medium, primary at 80 % (100 % hovered), the whole title at 80 % again on the band unless its ink
/// is strong (`ToolbarInk.textOpacity`). Icons: 24 pt slots, 13 pt bold, the band's icon ink, the accent at 80 %
/// hovered.
///
/// Its hover has three zones (`HoverZone`): the 5 pt after back / forward, the title (between the left-hand controls
/// and the right-hand buttons), and the 5 pt at the right end. Any of them lights the title; the title alone shows the
/// address's scheme, its tooltip, the pointing hand and (a mini-window's) the fill, and takes the click.
///
/// While the sidebar is hidden by choice (and always in a mini-window's pill), the workspace leads the title.
///
/// A right-click: Copy link, Edit link, "Settings for <site>…" (the site's settings in a popover under the pill, 350 pt
/// wide) and Preferences (Always show top bar, Show website address).
///
/// A private page's pill has the "Incognito" tag after its left controls; a page with video, Picture in Picture; a site
/// with saved or new passwords, the key. The main row's pill has the workspace's pinned extensions right before Copy
/// link (`ExtensionPillCluster`). Every control says what it does in a tooltip.
///
/// What it shows is read in its observation (`Shown`, value-compared) and kept; `layout()` reads only that.
@MainActor
final class TitlePill: NSView {
  private let app: AppState
  let side: Bool
  var tab: BrowserTab? {
    didSet {
      guard tab !== oldValue else { return }
      if tab == nil {
        pillHoverIntent.reset()
        hoveringPill = false
        hoverZone = nil
      }
      favicon.tab = tab; summary?.tab = tab; project.tab = tab; observe()
      // The side pill's "…" open as another page comes into the pane: its rows run on that one.
      if showsPageCommands { overflowList?.page = tab?.id }
    }
  }
  var ink: ToolbarInk? { didSet { if ink != oldValue { needsLayout = true } } }

  private let back = NavButton(forward: false)
  private let forward = NavButton(forward: true)
  private let focusIndicator = StillLayer()
  private let favicon: Favicon
  /// A thread's title as last set (its agent's name, and the words' opacity its prefix's is taken back out of).
  private var shownThreadLook: String?
  private let title = PillTitleLabel(labelWithString: "")
  /// The title's size for its current words (measuring a text field on every layout was most of the top bar's time).
  private var measuredTitle: CGSize?
  /// The title's words' own width (`measuredTitle`'s without the label's insets), rounded up to the pixel.
  private var measuredWords: CGFloat = 0
  private let titleGroup = NSView()
  /// Where its words are, for E2E tests (`topbar.titleWords.<id>`): a plain view over them, so the label itself
  /// carries no probe that follows each new title's width.
  private let wordsProbe = AnchorHost()
  /// `DEW_RENDER=public`: the title's words as SwiftUI draws them under `pressShrink`'s rest scale (`RestScaledWords`),
  /// over the label, which keeps their size, their name and the words when they don't fit.
  private let restTitle = RestScaledWords.enabled ? RestScaledWords() : nil
  /// Over the title's zone: its tooltip, its accessibility ("Edit address"); clicks go to the pill.
  private let titleArea = PillTitleArea()
  /// Held, the title presses in (`pressShrink(pressingTitle, scale: 0.97)`).
  private let titlePress = PressBounce(scale: 0.97)
  private let reload: PillIconButton
  private let copyLink: PillIconButton
  /// Dew Agent's Summarize, after the focus indicator (not in a mini-window's pill or a private page's).
  private let summary: (any TitleSummaryButton)?
  /// "Translate", before copy link: on a page in another language, while its popover shows or Dew Agent rewords the page.
  private let translator = PillIconButton(symbol: "character.bubble.fill")
  /// Picture in Picture, on a page with video (`.pip`); in the accent while it's out.
  private let pip = PillIconButton(symbol: "pip.enter")
  /// The key (`.passwords`): the site's saved passwords, or Save password.
  private let passwords = PillIconButton(symbol: "key.fill")
  /// A page served from this Mac: its project's button (`.project`), first of the
  /// situational ones, its width from its label.
  private let project: LocalProjectChip
  /// The page fitted to its pane's width (`.widthFit`, after a local page's project): in the accent; a click is Actual
  /// Size (`app.zoom(_, .reset)`), which undoes the fit.
  private let widthFit = PillIconButton(symbol: "arrow.left.and.right")
  /// `IncognitoTag`, on a private page.
  private let incognitoTag = IncognitoTag()
  /// `PageProfileTag`, on a page on its own profile (never a private one: those take no page profile).
  private let profileTag = PageProfileTag()
  /// The focus indicator's box, for its tooltip ("Currently typing" / "Currently focused").
  private let focusHost = ClickThroughView()
  private lazy var translatorPopover = AppExtras.topBar?.translatorPopover(app: app)
  /// The page the translator's popover is attached for (nil: detached).
  private weak var translatorTab: BrowserTab?
  /// "<icon> Work /" before the title while the sidebar is hidden by choice (always in a mini-window's pill): a click
  /// shows the sidebar.
  private let breadcrumb = Breadcrumb()
  /// The workspace breadcrumb may show (the main row's; never the side page's).
  var showsWorkspace = true { didSet { if showsWorkspace != oldValue { refresh() } } }
  /// A mini-window's pill (`MiniWindowHeaderView`): the breadcrumb always (with `showsWorkspace`), no focus indicator,
  /// and a fill under the title while it's hovered (6 %, 10 % held); its controls' ids start `miniWindow.`.
  var miniWindow = false { didSet { if miniWindow != oldValue { refresh() } } }
  private let hoverFill = StillShapeLayer()
  /// The mini-window's Done hovered: the title struck through (primary at 70 %).
  var strikethrough = false { didSet { if strikethrough != oldValue { needsLayout = true } } }
  private let strike = Strikethrough()
  /// The pointer has dwelled on the pill (reload shows, URL expands).
  private var hoveringPill = false { didSet { if hoveringPill != oldValue { minimumMayHaveChanged() } } }
  /// TitlePill's `hoveringTitle`: which of its zones has the pointer once hover settles.
  private var hoverZone: HoverZone?
  /// Short hover-intent wait so sweeping up to the menu bar or across the top bar doesn't flash reload / shift the URL.
  private let pillHoverIntent = HoverIntent(delay: HoverIntentTiming.reaction)
  /// The zones as last laid out (pill points).
  private var zones: (left: CGRect, center: CGRect, right: CGRect) = (.zero, .zero, .zero)
  private var tracking: NSTrackingArea?
  private var observation: StateObservation?
  /// Redraws the person's icons on its own buttons when they may draw differently (`CommandIcons.changed`).
  private var iconsWatch: CommandIconsWatch?
  /// Whether an agent's mark or Dew Agent's notice is on the page (`agentLabelsShown`), the only time the title's gap is read.
  private var agentObservation: StateObservation?
  /// Stop or Reload (`displaysLoading`), apart from `observation`: the load's phase flips loading <-> loaded at every
  /// load start and end (iframes' too), and each read the whole pill again (its page's back, its key, its translator…)
  /// though Reload stayed Reload once the page looked loaded. Now that reads only the phase.
  private var loadingObservation: StateObservation?
  /// Stop (else Reload), as `loadingObservation` last read it.
  private var shownLoading = false
  private var toolTips: [ToolTip] = []
  /// What it shows, as last read (`readShown`).
  private var shown = Shown() {
    didSet {
      guard shown != oldValue else { return }
      shownVersion &+= 1
      minimumMayHaveChanged()
      if shown.title != oldValue.title { onTitleWidthChange?() }
    }
  }
  /// The top bar lays the row out again when the title changes, while its width can decide whether a right sidebar's row
  /// folds (`TopBar.sideRowSplit`); nil otherwise, so a title change costs nothing more.
  var onTitleWidthChange: (() -> Void)?
  /// The title's words' width at 13 pt medium, measured once per title: what it asks for when a right sidebar's row may
  /// fold (`SidebarRowFold`), never measured again in a layout or a slide.
  /// Counts each change of what it shows: what a right sidebar's row fold is worked out from, unchanged while this is
  /// (`TopBar.sideRowSplit`).
  private(set) var shownVersion = 0
  /// The room its title's words have in a pill `width` wide, as `layout` gives it at rest: the width less its left-hand
  /// controls, its right-hand buttons as it picks them there and their 5 pt at the end, the 10 pt between, and the favicon
  /// with its 4 pt. Worked out only (for `SidebarRowFold`).
  func wordsRoom(width: CGFloat) -> CGFloat {
    // As its last layout kept off the left and right (its buttons don't change with its width beside a side card), else
    // worked out from what it shows.
    if let laidMins { return width - laidMins.left - laidMins.right - 10 - 19 }
    let s = shown
    let step = chosenStep(s, width: width)
    let sum = rightButtons(step.fold, s, hovering: false, project: step.project).reduce(0) { $0 + self.width(of: $1, s, project: step.project) }
    return width - leftControlsWidth(s) - (5 + sum) - 10 - 19
  }
  /// What its last layout kept off the left and right of the title (`layout`'s `leftMin` and `rightMin`).
  private(set) var laidMins: (left: CGFloat, right: CGFloat)?
  /// The project button's width in that layout (in `laidMins.right`; 0 folded or without one).
  private(set) var laidProjectWidth: CGFloat = 0
  /// How the project button shows when the side card's row decides it (`SidebarRowFold`: folded, it's in the row's "…");
  /// nil: whole, or as the main row's pill picks (`TitlePill.project`).
  var projectFold: ProjectFold? {
    didSet {
      guard projectFold != oldValue else { return }
      needsLayout = true
      minimumMayHaveChanged()
    }
  }
  /// The project button's whole and icon-only widths, nil without one (`TitlePill.projectWidths`).
  var projectWidths: (whole: CGFloat, icon: CGFloat)? {
    let s = shown
    guard let label = s.project else { return nil }
    return (LocalProjectButtonMetrics.width(label, errors: s.projectErrors), LocalProjectButtonMetrics.width(label.iconOnly, errors: s.projectErrors))
  }
  /// The title's least room while its project button is whole or its icon (`TitlePill.projectTitleRoom`): its favicon
  /// and its own words, at most `ButtonFit.titleMinimum`'s.
  private var projectTitleRoom: CGFloat { 16 + 4 + min(titleWordsWidth, ButtonFit.titleMinimum - 20) }
  /// The project's card from the "…" it folded into (the main row's own, or the side row's).
  func openProjectCard(from anchor: NSView) { project.toggleCard(from: anchor) }
  var titleWordsWidth: CGFloat {
    let text = shown.title
    if let cached = titleWidthCache, cached.text == text, cached.scale == DewType.scale { return cached.width }
    let width = ceil((text as NSString).size(withAttributes: [.font: DewType.font(13, weight: .medium)]).width)
    titleWidthCache = (text, DewType.scale, width)
    return width
  }
  private var titleWidthCache: (text: String, scale: CGFloat, width: CGFloat)?
  /// The side row's `.transition(.opacity)` (the top bar shows and hides the side page's pill with it).
  let rowFade = OpacityTransition()
  /// "Your buttons"' views beyond the pill's own: the top bar's built-ins moved here, the person's own commands, the spaces
  /// and the "…" (made as they come, kept).
  private var ownViews: [PillButton: NSView] = [:]
  private var ownTips: [PillButton: ToolTip] = [:]
  private var decors: [ButtonLayout.Item: EditableDecor] = [:]
  /// The variant last laid out (what folds into the "…"), and how its project button showed.
  private var laidFold: ButtonFold?
  private var laidProject: ProjectFold = .whole
  /// The right-hand buttons were laid out once: a button coming in after that fades in on `.transition(.opacity)` under
  /// the layout's curve even on its first arrival (reload on the pill's first hover); only the pill's own first layout
  /// puts them at once (a new pill's buttons are there with it).
  private var laidButtons = false
  private var overflowPopover: DewPopover?
  private var overflowList: ButtonOverflowList?
  /// The workspace's pinned extensions (the main row's pill only), made once they have a place.
  private var extensionCluster: ExtensionPillCluster?
  private let editOutline = StillShapeLayer()
  /// Back and forward together, editable as one while customizing (`BackForwardButtons.editableButton`).
  private let navProbe = AnchorHost()
  private var registeredBar = false
  private var overflowAnchors: [String] = []
  private var overflowAnchorHosts: [NSView] = []
  private var siteSettingsObserver: NSObjectProtocol?

  enum HoverZone { case left, center, right }

  static let iconWidth: CGFloat = 24
  /// The Summarize button is off for now (`TitlePill.summaryButtonShown`): back and forward take its place.
  static let summaryButtonShown = false

  /// Everything the pill lays out from, read in its observation and compared as a whole: a page writing the same title,
  /// address or loading phase again while it runs (a load's progress) lays nothing out.
  private struct Shown: Equatable {
    struct Crumb: Equatable {
      var id: UUID
      var icon: WorkspaceIcon
      /// Dew's own workspaces' tile glyph, drawn in the icon's place (`SpecialWorkspaceGlyph`).
      var glyph: SpecialWorkspaceGlyph?
      var title: String?
    }

    var tabID: UUID?
    /// The person's icons for reload and copy link (`BarButtons.chosen`).
    var reloadIcon = ChosenGlyph()
    var copyLinkIcon = ChosenGlyph()
    var title = ""
    /// A thread's chat: its agent's name, whose "Dew Agent · " is drawn as quiet as the breadcrumb.
    var threadAgentName: String?
    /// A coding agent's run thread with the composer's header: its header already says its title,
    /// so the bar doesn't say it again (no favicon, no words).
    var titleInThreadHeader = false
    var url: URL?
    var host: String?
    /// `app.runtime.canGoBack(tab)` (back to its opener too).
    var canBack = false
    /// The page's own `canGoBack` (its change moves the pill on a spring).
    var pageCanGoBack = false
    var canForward = false
    /// The focus indicator's symbol ("text.cursor" while typing, else the pane's), nil without one: a script moving the
    /// focus between fields, or on and off one in a pill with no indicator, lays nothing out.
    var focusSymbol: String?
    var showsSummary = false
    var isPrivate = false
    /// The page's own profile, not its workspace's (`PageProfileTag`): nil on one that follows its workspace.
    var ownProfile: PageProfileTag.Shown?
    var showsTranslator = false
    var hasVideo = false
    var inPictureInPicture = false
    var showsPasswords = false
    /// The local page's project button (`LocalProjectButton`): nil without one (and always in a mini-window's pill).
    var project: LocalProjectChipLabel?
    /// The page's temporary width fit (`TabLiveState.pageWidthFitFactor`), nil at its own zoom.
    var pageWidthFitFactor: Double?
    /// A watched page's errors, counted on the project's button.
    var projectErrors = 0
    var accent: NSColor = .accentMain
    var showsURL = false
    var crumb: Crumb?
    /// "Your buttons": the title bar's buttons in the person's order (`ButtonLayout.titleBar`), the top bar's built-ins
    /// moved here that apply now and the person's own commands that run here (the main row's pill only), what may fold
    /// (`TitlePill.foldable`), back and forward's place, customizing (the main row's pill), and the one being dragged.
    var titleBarItems: [ButtonLayout.Item] = []
    var applying: Set<ButtonLayout.BuiltIn> = []
    var running: Set<CommandID> = []
    var looks: [ButtonLayout.Item: ButtonCluster.Look] = [:]
    var foldable: [ButtonLayout.Item] = []
    var hasBackForward = true
    var editing = false
    var dragged: ButtonLayout.Item?
    /// Carried off by its title (`DragController.beginAddressDrag`): the title has left the bar, as the
    /// row it became (`app.sidebar.addressDragTabID`; never a mini-window's).
    var addressDragged = false
    /// Focus mode is on (focus mode's button moved here is lit then).
    var focusModeOn = false
    /// The workspace in front and the icons its pinned extensions take here (`ExtensionPillLayout.places`; 0 off the main
    /// row's pill).
    var extensionWorkspace: UUID?
    var extensionPlaces = 0
  }

  init(app: AppState, side: Bool) {
    self.app = app
    self.side = side
    favicon = Favicon(app: app)
    // The tab shown: an agent thread's icon in the label's colour (`TabFaviconView(tab:lit: true)`).
    favicon.lit = true
    reload = PillIconButton(symbol: "arrow.clockwise")
    copyLink = PillIconButton(symbol: "link")
    summary = AppExtras.topBar?.summaryButton(app: app, side: side)
    project = LocalProjectChip(app: app, side: side)
    super.init(frame: .zero)
    // A new Text size: the title made and measured again at it (the row's height stays: `Metrics.topBarRowHeight`).
    DewType.observe(self) { [weak self] in
      self?.measuredTitle = nil
      self?.needsLayout = true
    }
    wantsLayer = true
    titleGroup.wantsLayer = true
    // What's in it shows only inside it: its width moves on the shell's curve, so the words are cut where it is on each
    // frame, not drawn past it over the buttons after it (`layout`'s title).
    titleGroup.layer?.masksToBounds = true
    DewType.track(title, 13, weight: .medium)
    title.lineBreakMode = .byTruncatingTail
    title.maximumNumberOfLines = 1
    title.cell?.truncatesLastVisibleLine = true
    titleGroup.addSubview(breadcrumb)
    titleGroup.addSubview(favicon)
    titleGroup.addSubview(title)
    titleGroup.addSubview(wordsProbe)
    if let restTitle { titleGroup.layer?.addSublayer(restTitle.layer) }
    hoverFill.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(hoverFill)
    breadcrumb.action = { [weak app] in
      guard let app else { return }
      withAppAnimation(.fastSnap) { app.layout.showLeftPanel = true }
    }
    project.isHidden = true
    for view in ([titleGroup, titleArea, back, forward, reload, copyLink, summary, translator, widthFit, pip, passwords, project, incognitoTag,
                  profileTag, focusHost] as [NSView?]).compactMap({ $0 }) {
      addSubview(view)
    }
    // `app.togglePictureInPicture(of:)`: from a page's full screen it waits for the page to leave it first.
    pip.action = { [weak self] in if let self, let tab = self.tab { self.app.togglePictureInPicture(of: tab) } }
    passwords.action = { [weak self] in if let self, let tab = self.tab { self.app.passwords?.keyButtonAction(tabID: tab.id) } }
    profileTag.action = { [weak self] in
      guard let self, let tab = self.tab else { return }
      self.profileTag.showMenu(TabRowMenu.profileChoices(for: tab, app: self.app))
    }
    widthFit.highlighted = true
    // Only while the page is still fitted: a fit that ended under a held press leaves the site's own zoom alone.
    widthFit.action = { [weak self] in
      if let self, let tab = self.tab, tab.liveState.pageWidthFitFactor != nil { self.app.zoom(tab.id, .reset) }
    }
    focusIndicator.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(focusIndicator)
    pillHoverIntent.onChange = { [weak self] active in
      guard let self else { return }
      guard active else {
        guard self.hoveringPill || self.hoverZone != nil else { return }
        self.hoveringPill = false
        self.hoverZone = nil
        self.hoverLaidOut()
        return
      }
      guard let window = self.window, !self.isHiddenOrHasHiddenAncestor, !self.rowFade.leaving else {
        self.pillHoverIntent.reset()
        return
      }
      let windowPoint = AgentHoverPointer.pointer(in: window)
      let live = self.convert(windowPoint, from: nil)
      guard !ModalHoverGate.covers(self, at: windowPoint),
            self.bounds.contains(live) && self.rowClip?.contains(live) != false else {
        self.pillHoverIntent.reset()
        return
      }
      let initialZone = self.zone(at: live)
      self.hoveringPill = true
      self.hoverZone = initialZone
      self.hoverLaidOut()
      // Inserting Reload narrows `zones.center`; re-check the live pointer against the updated zones.
      let finalZone = self.zone(at: live)
      if finalZone != self.hoverZone {
        self.hoverZone = finalZone
        self.hoverLaidOut()
      }
    }
    back.action = { [weak self] in if let self, let tab = self.tab { self.app.runtime.goBack(tab) } }
    forward.action = { [weak self] in if let self, let tab = self.tab { self.app.runtime.goForward(tab) } }
    for (button, isForward) in [(back, false), (forward, true)] {
      button.longPress = { [weak self] view, event in
        guard let self, let tab = self.tab else { return }
        HistoryMenu.show(tab: tab, forward: isForward, app: self.app, in: view, event: event)
      }
    }
    reload.action = { [weak self] in
      guard let self, let tab = self.tab else { return }
      tab.liveState.displaysLoading ? self.app.runtime.stop(tab) : self.app.runtime.reload(tab, byPerson: true)
    }
    copyLink.action = { [weak self] in self?.copyLinkNow() }
    translator.highlighted = true
    // As Translate page (TitlePill's): refused with Reword and translate off, and its page is focused first (the
    // popover is the focused page's).
    translator.action = { [weak self] in
      guard let self, let tab = self.tab else { return }
      AppExtras.topBar?.translate(tab, app: self.app)
    }
    titleArea.press = { [weak self] in self?.editAddress() }
    // A group that contains its children, with its `topbar.titleBar`, in every pill.
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("topbar.titleBar")
    // The favicon is an image to VoiceOver (unnamed).
    favicon.setAccessibilityElement(true)
    favicon.setAccessibilityRole(.image)
    Pointer.region(self) { [weak self] point in
      guard let self else { return false }
      return self.zones.center.contains(point) && self.rowClip?.contains(point) != false
    }
    makeToolTips()
    retag()
    addSubview(navProbe)
    editOutline.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "strokeColor": NSNull()]
    editOutline.isHidden = true
    layer?.addSublayer(editOutline)
    // "Settings for <site>…" without its menu, for E2E runs only: the main row's pill of the page the notification names.
    siteSettingsObserver = NotificationCenter.default.addObserver(forName: TitlePill.showSiteSettings, object: nil, queue: .main) {
      [weak self] note in
      let id = note.object as? UUID
      MainActor.assumeIsolated {
        guard let self, UIAnchors.underE2E, self.showsOwnButtons, let id, self.tab?.id == id else { return }
        self.showSitePreferences()
      }
    }
  }

  /// A view for one of "Your buttons"' pill buttons (`pillButton`): made once, kept.
  private func ownView(_ button: PillButton) -> NSView {
    if let view = ownViews[button] { return view }
    let view: NSView
    switch button {
    case .other(let b):
      let made = PillIconButton(symbol: "command")
      made.icon = BarButtons.liveIcon(b, app: app)
      made.setAccessibilityLabel(b.title)
      made.setAccessibilityIdentifier("topbar.button.\(b.anchorName)")
      ViewAnchors.tag(made, "topbar.button.\(b.anchorName)")
      // A built-in moved into the pill keeps its guide anchor.
      if let anchor = b.anchorID { ViewAnchors.anchor(made, anchor) }
      made.action = { [weak app] in if let app { BarButtons.run(.builtIn(b), app: app) } }
      ownTips[button] = ToolTip(on: made, app: app) { [weak app] in app.map { [BarButtons.toolTip(b, app: $0)] } ?? [] }
      view = made
    case .command(let id):
      let made = PillIconButton(symbol: "command")
      made.setAccessibilityLabel(BarButtons.title(.command(id), app: app))
      // The side page's pill's: its own ids, and run on its page.
      let anchor = side ? "topbar.side.button.own.\(id.rawValue)" : "topbar.button.own.\(id.rawValue)"
      made.setAccessibilityIdentifier(anchor)
      ViewAnchors.tag(made, anchor)
      made.action = { [weak self, weak app] in
        guard let app else { return }
        if let self, self.side, let page = self.tab?.id {
          app.commandSystem?.env.run(id, target: .page(page), source: .button)
        } else {
          app.commandSystem?.env.run(id)
        }
      }
      ownTips[button] = ToolTip(on: made, app: app) { [weak app, side] in
        guard let app else { return [] }
        let env = app.commandSystem?.env
        // The side page's: its side twin's keys (Pin side page's), as its "…" lists them.
        let shortcut = side ? BarButtons.onSidePage(id, env: env).shortcut : env?.row(id).flatMap { env?.rowShortcutStrings(id, row: $0) } ?? []
        return [DewToolTip(BarButtons.title(.command(id), app: app), shortcut: shortcut)]
      }
      view = made
    case .space:
      view = SpaceSlot(frame: CGRect(x: 0, y: 0, width: SpaceSlot.pillWidth, height: 30))
    default:
      let made = PillIconButton(symbol: "ellipsis")
      made.setAccessibilityLabel("More buttons")
      made.setAccessibilityIdentifier(side ? "topbar.side.overflow.titleBar" : "topbar.overflow.titleBar")
      ViewAnchors.tag(made, side ? "topbar.side.overflow.titleBar" : "topbar.overflow.titleBar")
      made.action = { [weak self] in self?.toggleOverflow() }
      ownTips[button] = ToolTip(on: made, app: app) { [DewToolTip("More buttons")] }
      view = made
    }
    view.isHidden = true
    addSubview(view)
    ownViews[button] = view
    return view
  }

  private func decor(_ item: ButtonLayout.Item, host: NSView) -> EditableDecor {
    if let decor = decors[item], decor.host === host { return decor }
    decors[item]?.remove()
    let decor = EditableDecor(item: item, place: .titleBar, app: app, host: host, id: "titleBar.\(item.id)")
    decors[item] = decor
    return decor
  }

  /// While customizing (the main row's pill): back and forward editable as one, the pill's outline, where drops land in the
  /// title bar; any time, the "…"'s guide anchors (the folded built-ins').
  private func layoutYourButtons(_ s: Shown, fold: ButtonFold?, height: CGFloat) {
    guard showsOwnButtons else { return }
    let shownNav = [back, forward].filter { !$0.isHidden && $0.isShown }
    let nav = shownNav.map(\.frame)
    // Back and forward a little smaller while customizing, as one (`.scaleEffect` on their pair, about its centre).
    let navGroup = nav.first.map { first in nav.dropFirst().reduce(first) { $0.union($1) } }
    for button in [back, forward] {
      let on = s.editing && s.hasBackForward && shownNav.contains(button)
      let scale = on ? ButtonEditing.glyphScale : 1
      let shift = on ? (1 - scale) * ((navGroup?.midX ?? button.frame.midX) - button.frame.midX) : 0
      button.setEditScale(scale, shift: shift, animation: layoutMotion)
    }
    if s.editing, s.hasBackForward, let first = nav.first {
      let frame = nav.dropFirst().reduce(first) { $0.union($1) }
      navProbe.frame = frame
      decor(.builtIn(.backForward), host: navProbe).update(editing: true, dragged: s.dragged == .builtIn(.backForward), visible: true,
                                                           frame: frame, in: self, motion: layoutMotion)
    } else {
      // Customizing ended with back and forward still here: their − goes on the change's curve (scaled to its centre and
      // faded, as the right-hand buttons' do), not at once.
      decors[.builtIn(.backForward)]?.update(editing: false, dragged: false, visible: s.hasBackForward && !nav.isEmpty, frame: .zero,
                                             in: self, motion: layoutMotion)
    }
    YourButtons.outline(editOutline, in: bounds, shown: s.editing, appearance: effectiveAppearance, motion: layoutMotion)
    if s.editing != registeredBar || s.editing {
      registeredBar = s.editing
      app.buttonEditing.setBarProbe(self, present: s.editing, for: .titleBar)
    }
    let anchors = ButtonLayout.anchorIDs(fold?.folded ?? [])
    if anchors != overflowAnchors, let overflow = ownViews[.overflow] {
      overflowAnchors = anchors
      overflowAnchorHosts.forEach { $0.removeFromSuperview() }
      overflowAnchorHosts = anchors.map { id in
        let host = AnchorHost(frame: overflow.bounds)
        host.autoresizingMask = [.width, .height]
        overflow.addSubview(host)
        ViewAnchors.anchor(host, id)
        return host
      }
    }
    overflowList?.items = fold?.folded ?? []
    overflowList?.project = laidProject == .folded ? tab : nil
    if fold?.folded.isEmpty != false, laidProject != .folded { overflowPopover?.close() }
  }

  /// Its "…" lists a folded project: not a side pill's whose project the side card's row decides (it's in that row's).
  private var listsProject: Bool { showsOwnButtons || projectFold == nil }

  /// The "…"'s list of the folded buttons (`ButtonOverflowList` in `.dewPopover(arrowEdge: .bottom)`).
  private func toggleOverflow() {
    if let popover = overflowPopover, popover.isShown {
      popover.close()
      return
    }
    guard let anchor = ownViews[.overflow] else { return }
    let list = ButtonOverflowList(app: app, place: .titleBar, items: laidFold?.folded ?? [])
    list.project = laidProject == .folded && listsProject ? tab : nil
    // The side page's: its commands run on its page.
    if showsPageCommands { list.page = tab?.id }
    list.openProject = { [weak self, weak anchor] in if let self, let anchor { self.openProjectCard(from: anchor) } }
    overflowList = list
    overflowPopover = list.present(from: anchor) { [weak self] in
      self?.overflowList = nil
      self?.needsLayout = true
    }
    needsLayout = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  // Fading out with its row: nothing in it takes the pointer, and it's out of the accessibility tree.
  override func hitTest(_ point: NSPoint) -> NSView? {
    if rowFade.leaving { return nil }
    // Cut off by its row: nothing there takes the pointer.
    if let clip = rowClip, let superview, !clip.contains(convert(point, from: superview)) { return nil }
    let hit = super.hitTest(point)
    // A mini-window's title (its favicon and words) takes its press as the pill: the pill's first click and its drag
    // are the window's (`acceptsFirstMouse`, `mouseDragged`), not the label's. The workspace breadcrumb takes no press
    // of its own (`Breadcrumb.hitTest`): the title's click area lies over it.
    if miniWindow, let hit, hit !== self, hit.isDescendant(of: titleGroup), !hit.isDescendant(of: breadcrumb) { return self }
    return hit
  }
  /// In this order: the workspace breadcrumb, the favicon and the title, then back, forward, Summarize, the Incognito
  /// tag, the title's "Edit address" and the right-hand buttons, each with its own id inside the pill's group
  /// (`topbar.titleBar`).
  override func accessibilityChildren() -> [Any]? {
    guard !rowFade.leaving else { return [] }
    let order = ([breadcrumb, favicon, title, back, forward, summary, incognitoTag, profileTag, titleArea] as [NSView?]).compactMap { $0 }
    return AccessibilityFixes.ordered(super.accessibilityChildren() ?? []) { child in
      order.firstIndex { AccessibilityFixes.isIn(child, $0) } ?? order.count
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  private func observe() {
    observation?.cancel()
    agentObservation?.cancel()
    loadingObservation?.cancel()
    agentLabels = agentLabelsShown()
    agentObservation = StateObservation(value: { [weak self] in self?.agentLabelsShown() ?? false }, changed: { [weak self] _ in
      guard let self else { return }
      self.agentLabels = self.agentLabelsShown()
      // A mark or notice came: the gap as last laid out goes to it now, in this update, before its label is placed.
      if self.agentLabels { self.publishLaidTitleGap() }
    })
    shownLoading = readLoading()
    loadingObservation = StateObservation(value: { [weak self] in self?.readLoading() ?? false }, changed: { [weak self] _ in
      guard let self else { return }
      self.shownLoading = self.readLoading()
      // What a change of it did as one of `Shown`'s fields: the symbol and its id, and a layout.
      self.applyShown()
      self.needsLayout = true
    })
    shown = readShown()
    laidCanGoBack = shown.pageCanGoBack
    iconsWatch = CommandIconsWatch { [weak self] in
      self?.reload.needsLayout = true
      self?.copyLink.needsLayout = true
    }
    observation = StateObservation(value: { [weak self] in self?.readShown() ?? Shown() }, changed: { [weak self] animation in
      guard let self else { return }
      let wasEditing = self.shown.editing
      self.shown = self.readShown()
      self.applyShown()
      // `TopBarNavigation.animationWrapper(.interactiveSpring(), value: tab.liveState.canGoBack)`: back coming or going
      // moves the pill's insides (the title re-centring) on that spring, and back / forward scale and fade.
      if self.shown.pageCanGoBack != self.laidCanGoBack {
        self.laidCanGoBack = self.shown.pageCanGoBack
        self.layoutMotion = AnimationPolicy.app(.interactiveSpring())
      } else if self.shown.editing != wasEditing {
        // Customizing starting or ending (`customizeButtons`' and `done`'s `withAppAnimation(.fastSnap)`): the buttons'
        // glyphs shrink or grow, the −s and the outline come and go, on that curve, whichever of the bar's observations
        // hears it first.
        self.layoutMotion = AnimationPolicy.app(animation ?? .fastSnap)
      } else {
        self.needsLayout = true
        return
      }
      self.needsLayout = true
      self.layoutSubtreeIfNeeded()
      self.layoutMotion = nil
    })
    applyShown()
    needsLayout = true
  }

  /// `showsWorkspace` or `miniWindow` changed: what it shows is read again.
  private func refresh() {
    // A mini-window's pill places no agent label.
    agentLabels = agentLabelsShown()
    agentObservation?.resync()
    shown = readShown()
    applyShown()
    needsLayout = true
  }

  /// Stop, else Reload (`displaysLoading`): the load's phase only, not its progress (observed by `loadingObservation`).
  private func readLoading() -> Bool { tab?.liveState.displaysLoading ?? false }

  /// What the pill shows, read (and so observed by `observation`).
  private func readShown() -> Shown {
    var s = Shown()
    s.reloadIcon = BarButtons.chosen(.reload, app: app)
    s.copyLinkIcon = BarButtons.chosen(.copyLink, app: app)
    guard let tab else { return s }
    let live = tab.liveState
    s.tabID = tab.id
    // A dev template's title is drawn as its project's (`drawnTitle`; only drawn, never sent).
    s.title = tab.drawnTitle ?? ""
    if tab.dewPage == .agentThread {
      let thread = app.library.agentThread(tab: tab.id)
      s.threadAgentName = thread?.agentName
      if let thread, thread.kind == .outside { s.titleInThreadHeader = AppExtras.topBar?.threadHasRun(thread.id) == true }
    }
    s.url = tab.url
    s.host = tab.url?.host()
    s.canBack = app.runtime.canGoBack(tab)
    s.pageCanGoBack = live.canGoBack
    s.canForward = live.canGoForward
    // The focused page's pill only (split screen has one per pane): its pane, or "Currently typing". The page's focus is
    // read only here, and only with the indicator on (`showsTypingIndicator` first): a pill that can't show it (a
    // mini-window's, the other pane's) isn't told of every focus change a page's scripts make.
    if !miniWindow, let ws = tab.workspace, ws.liveState.focusedOn != .app, (ws.liveState.focusedOn == .secondary) == side {
      let typing = app.showsTypingIndicator && live.displaysEditableFocused
      if app.splitScreenShowsSideTab || typing {
        s.focusSymbol = typing ? "text.cursor" : (side ? "rectangle.righthalf.inset.fill" : "rectangle.lefthalf.inset.fill")
      }
    }
    s.isPrivate = app.runtime.isPrivate(tab)
    s.ownProfile = PageProfileTag.shown(tab, app: app)
    s.addressDragged = !miniWindow && app.sidebar.addressDragTabID == tab.id
    // TitlePill's `showsSummaryButton`: off for now (`TitlePill.summaryButtonShown`); else not in
    // a mini-window, not on a private page (its incognito tag's place); a report, or a page with summaries on.
    s.showsSummary = Self.summaryButtonShown && !miniWindow && !s.isPrivate
      && (live.pageReport != nil || (!tab.isNativePage && app.backend?.ai.isOn(.summaries) != false))
    // Translate's button: the page is in another language than the Mac's (`TopBarExtras.showsTranslator`).
    s.showsTranslator = !miniWindow && AppExtras.topBar?.showsTranslator(on: tab, app: app) == true
    s.hasVideo = live.hasVideo
    s.inPictureInPicture = live.isInPictureInPicture
    s.showsPasswords = app.passwords?.showsKeyButton(tabID: tab.id) == true
    if !miniWindow {
      s.project = Self.projectLabel(tab: tab, app: app)
      if s.project != nil { s.projectErrors = app.localProjects.errors.count(for: tab) }
    }
    s.pageWidthFitFactor = live.pageWidthFitFactor
    s.accent = side ? app.palette.accentAlt : app.palette.accent
    s.showsURL = app.preferences.showURLInTitleBar
    // `showsWorkspace, miniWindow || (leftPanelFloatingEnabled && focusModeCache != true)`: not because focus mode floated
    // a docked sidebar.
    if showsWorkspace, !side, miniWindow || (app.layout.leftPanelFloatingEnabled && app.focus.focusModeCache != true), let ws = tab.workspace {
      s.crumb = Shown.Crumb(id: ws.id, icon: ws.workspaceIcon, glyph: SpecialWorkspaceGlyph.glyph(for: ws), title: ws.title)
    }
    let layout = app.preferences.buttonLayout
    s.titleBarItems = layout.titleBar
    s.hasBackForward = layout.contains(.backForward)
    if showsOwnButtons {
      let env = app.commandSystem?.env
      for item in layout.titleBar {
        switch item {
        case .builtIn(.reload), .builtIn(.backForward), .builtIn(.copyLink): break
        case .builtIn(let b):
          if BarButtons.applies(b, app: app) {
            s.applying.insert(b)
            s.looks[item] = ButtonCluster.Look(icon: BarButtons.liveIcon(b, app: app), enabled: true)
          }
        case .command(let id):
          if BarButtons.runs(id, app: app) {
            s.running.insert(id)
            let row = env?.row(id)
            s.looks[item] = ButtonCluster.Look(icon: BarButtons.icon(id, row: row), enabled: !(row?.disabled ?? true))
          }
        default: break
        }
      }
      s.foldable = Self.foldable(app)
      if s.applying.contains(.focusMode) { s.focusModeOn = app.focus.focusMode }
      s.editing = app.buttonEditing.isEditing
      if let drag = app.buttonEditing.drag, drag.source == .titleBar { s.dragged = drag.item }
      if let extensions = app.extensions, let ws = app.currentWorkspace {
        s.extensionWorkspace = ws.id
        s.extensionPlaces = extensions.pillLayout(in: ws.id).places
      }
    } else if showsPageCommands {
      // The side page's pill: the person's own that act on one page (`PageCommands`), run on its page; they fold into
      // its "…" as the main pill's do.
      let env = app.commandSystem?.env
      // On or off by the side page, not the main one (`BarButtons.onSidePage`).
      let ids = layout.sidePillCommands { [app] id in PageCommands.acts(id, library: app.library) && BarButtons.onSidePage(id, env: env).runs }
      for id in ids {
        s.running.insert(id)
        s.looks[.command(id)] = ButtonCluster.Look(icon: BarButtons.icon(id, row: env?.row(id)), enabled: !BarButtons.onSidePage(id, env: env).disabled)
      }
      s.foldable = ids.map(ButtonLayout.Item.command)
    }
    return s
  }

  // MARK: "Your buttons" (TitlePill's `rightButtons`)

  /// The main row's pill: the person's own buttons, and the editor's (`ButtonEditing`).
  /// The title label's opacity (a carry's fade, a thread title's ink): on its layer, eased by `LayerMotion`, and on
  /// the view as well, so AppKit keeping the layer in step with `alphaValue` doesn't undo it.
  private var shownTitleInk: CGFloat?
  private func setTitleOpacity(_ value: CGFloat, animation: Animation?) {
    guard let layer = title.layer else { return }
    LayerMotion.set(layer, "opacity", to: value, animation: animation)
    guard title.alphaValue != value else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    title.alphaValue = value
    CATransaction.commit()
  }

  private var showsOwnButtons: Bool { !side && !miniWindow }
  /// The side page's pill in split screen: the person's own title-bar buttons that act on one page, each run on its page.
  private var showsPageCommands: Bool { side && !miniWindow }


  /// A built-in, one moved here from the top bar, one of the person's own, a space, the workspace's pinned extensions, or
  /// the "…" of the ones that folded.
  enum PillButton: Hashable {
    case reload, pip, passwords, translator, copyLink, widthFit, project
    case other(ButtonLayout.BuiltIn)
    case command(CommandID)
    case space(Int)
    case extensions
    case overflow

    var isSpace: Bool {
      if case .space = self { return true }
      return false
    }

    /// Its place in the layout; nil for the ones that only show when they apply, and the "…".
    var item: ButtonLayout.Item? {
      switch self {
      case .reload: return .builtIn(.reload)
      case .copyLink: return .builtIn(.copyLink)
      case .other(let b): return .builtIn(b)
      case .command(let id): return .command(id)
      case .space(let n): return .space(n)
      case .pip, .passwords, .translator, .widthFit, .project, .extensions, .overflow: return nil
      }
    }

    /// A space 16 pt (`ButtonSpaceSlot.pillWidth`), a button 24 (`iconWidth`); the project's from its label
    /// (`TitlePill.width(of:_:)`).
    var width: CGFloat { isSpace ? 16 : 24 }
  }

  /// The project button's label on a local page (`TitlePill.projectLabel`), nil when it shows none.
  static func projectLabel(tab: BrowserTab, app: AppState) -> LocalProjectChipLabel? {
    app.localProjects.state(for: tab.url).flatMap { LocalProjectChipLabel.make($0.state, run: app.localProjects.servers.run(for: $0.state)) }
  }

  /// A button's room: the project's from its label (`TitlePill.situationalWidth`), the extensions' a place each and
  /// a little after (`ExtensionPillCluster.width(places:)`, wider than buttons), the others' their own.
  private func width(of button: PillButton, _ s: Shown, project: ProjectFold = .whole) -> CGFloat {
    if button == .project, let label = s.project {
      return LocalProjectButtonMetrics.width(project == .icon ? label.iconOnly : label, errors: s.projectErrors)
    }
    if button == .extensions { return ExtensionPillCluster.width(places: s.extensionPlaces) }
    return button.width
  }

  /// The icons the workspace's pinned extensions take in the main row's pill (`TitlePill.extensionPlaceCount`).
  static func extensionPlaceCount(_ app: AppState) -> Int {
    guard let extensions = app.extensions, let ws = app.currentWorkspace else { return 0 }
    return extensions.pillLayout(in: ws.id).places
  }

  /// The title bar's buttons the main pill may fold, in the layout's order (`TitlePill.foldable`): copy link, the
  /// person's own while they run, the top bar's built-ins moved here while they apply. Not reload: it shows only while the
  /// pointer is on the title bar, taking its room from the title then, so nothing folds or comes back as it comes and goes.
  static func foldable(_ app: AppState) -> [ButtonLayout.Item] {
    ButtonLayout.spacedOut(app.preferences.buttonLayout.titleBar.filter { item in
      switch item {
      case .builtIn(.copyLink): return true
      case .builtIn(.reload), .builtIn(.backForward): return false
      case .builtIn(let b): return BarButtons.applies(b, app: app)
      case .command(let id): return BarButtons.runs(id, app: app)
      case .space: return true
      case .unknown: return false
      }
    })
  }

  /// The pill's least width before the right-hand buttons beside it fold (`TitlePill.minimumWidth(tab:side:app:)`,
  /// the top bar's `MainRowMinimum`): its controls, the title at its least, the buttons that never fold, and the "…" its
  /// own fold into. From what it shows, never measured.
  static func rowMinimum(tab: BrowserTab, app: AppState) -> CGFloat {
    let navigation = !app.preferences.buttonLayout.contains(.backForward) ? 0
      : CGFloat((app.runtime.canGoBack(tab) ? 1 : 0) + (tab.liveState.canGoForward ? 1 : 0)) * Metrics.topBarButtonMaxWidth
    let live = tab.liveState
    var focus = false
    if let ws = tab.workspace, ws.liveState.focusedOn != .app, ws.liveState.focusedOn != .secondary {
      focus = app.splitScreenShowsSideTab || (app.showsTypingIndicator && live.displaysEditableFocused)
    }
    let isPrivate = app.runtime.isPrivate(tab)
    let summary = summaryButtonShown && !isPrivate && (live.pageReport != nil || (!tab.isNativePage && app.backend?.ai.isOn(.summaries) != false))
    let left = CGFloat(1 + (focus ? 1 : 0) + (summary ? 1 : 0)) * iconWidth
      + (isPrivate ? IncognitoTag.width + IncognitoTag.leading : 0) + PageProfileTag.room(PageProfileTag.shown(tab, app: app)) + navigation
    let crumb = app.layout.leftPanelFloatingEnabled && app.focus.focusModeCache != true && tab.workspace != nil
    // The project button at its least: in the "…" (`ProjectFold`).
    let project = projectLabel(tab: tab, app: app) != nil
    let situational = (live.pageWidthFitFactor != nil ? 1 : 0) + (live.hasVideo ? 1 : 0) + (app.passwords?.showsKeyButton(tabID: tab.id) == true ? 1 : 0)
      + (AppExtras.topBar?.showsTranslator(on: tab, app: app) == true ? 1 : 0)
    let right = CGFloat(situational + (foldable(app).isEmpty && !project ? 0 : 1)) * iconWidth
      + ExtensionPillCluster.width(places: extensionPlaceCount(app))
    return left + 10 + ButtonFit.titleMinimum + (crumb ? ButtonFit.breadcrumbMinimum : 0) + right
  }

  /// The right-hand buttons with `fold`'s out (`TitlePill.rightButtons`): the title bar's in the person's order,
  /// reload only while the pointer is on the pill (never while customizing), the width fit, Picture in Picture, passwords
  /// and translate while they apply just before copy link (or last without it); the person's own and the moved built-ins
  /// on the main row's pill only (the side page's pill: the person's own that act on one page, `sidePillCommands`), and so the workspace's pinned extensions, right before copy link (after the ones that
  /// come and go, so those never move them), or last without it; spaces only between two buttons; the "…" last when some
  /// folded.
  private func rightButtons(_ fold: ButtonFold?, _ s: Shown, hovering: Bool, project: ProjectFold) -> [PillButton] {
    var situational: [PillButton] = []
    // A page served from this Mac: its project, first, next to the title (folded: in the "…").
    if s.project != nil, project != .folded { situational.append(.project) }
    if s.pageWidthFitFactor != nil { situational.append(.widthFit) }
    if s.hasVideo { situational.append(.pip) }
    if s.showsPasswords { situational.append(.passwords) }
    if s.showsTranslator { situational.append(.translator) }
    let shownSet = fold.map { Set($0.shown) }
    var b: [PillButton] = []
    // The side pill folds only its page commands: its copy link stays, as before they could show there.
    for item in s.titleBarItems where shownSet?.contains(item) != false || item == .builtIn(.reload) || (!showsOwnButtons && item == .builtIn(.copyLink)) {
      switch item {
      case .builtIn(.reload): if hovering, !s.editing { b.append(.reload) }
      case .builtIn(.copyLink):
        b += situational
        situational = []
        if s.extensionPlaces > 0 { b.append(.extensions) }
        b.append(.copyLink)
      case .builtIn(.backForward): break
      case .builtIn(let other): if showsOwnButtons, s.applying.contains(other) { b.append(.other(other)) }
      case .command(let id): if showsOwnButtons || showsPageCommands, s.running.contains(id) { b.append(.command(id)) }
      case .space(let n): if showsOwnButtons { b.append(.space(n)) }
      case .unknown: break
      }
    }
    let extensions: [PillButton] = s.extensionPlaces > 0 && !b.contains(.extensions) ? [.extensions] : []
    var out: [PillButton] = []
    for button in b + situational + extensions {
      if button.isSpace, out.last?.isSpace ?? true { continue }
      out.append(button)
    }
    while out.last?.isSpace == true { out.removeLast() }
    // A pill that doesn't fold its own buttons has a "…" for its project alone when it decides that itself (`projectFold`
    // nil: not the side card's row, whose "…" it is in then).
    let more = fold.map { !$0.folded.isEmpty || (project == .folded && s.project != nil && listsProject) }
      ?? (project == .folded && s.project != nil && projectFold == nil)
    return out + (more ? [.overflow] : [])
  }

  /// The left-hand controls' width (`leftControlsWidth`): the title keeps clear of them.
  private func leftControlsWidth(_ s: Shown) -> CGFloat {
    CGFloat(1 + (s.focusSymbol != nil ? 1 : 0) + (s.showsSummary ? 1 : 0)) * Self.iconWidth
      + (s.isPrivate ? IncognitoTag.width + IncognitoTag.leading : 0) + PageProfileTag.room(s.ownProfile)
      + (s.hasBackForward ? CGFloat([s.canBack, s.canForward].filter { $0 }.count) * Self.navigationWidth : 0)
  }

  /// The first way that fits the pill's width, the most first (`ViewThatFits` over `ButtonFold.variants`, a local page's
  /// project button going to its icon and into the "…" before any of them, `ProjectFold.pillSteps`): one fits when its
  /// buttons leave the title its least (`ButtonFit.titleMinimum`, and the breadcrumb's). A pill that doesn't fold its
  /// own shows the project as `projectFold` says.
  private func chosenStep(_ s: Shown, width: CGFloat) -> (fold: ButtonFold?, project: ProjectFold) {
    // The side page's pill with page commands of the person's folds them as the main one does (its project as the side
    // card's row decides, when it does).
    guard showsOwnButtons || !s.foldable.isEmpty else {
      // The side page's pill deciding its own project button (the side card's row doesn't): to its icon, then into a "…"
      // of its own, before its title has less than its least (`TitlePill`'s side branch).
      guard projectFold == nil, s.project != nil, !miniWindow else { return (nil, projectFold ?? .whole) }
      let fixed = leftControlsWidth(s) + 10 + projectTitleRoom + (s.crumb != nil ? ButtonFit.breadcrumbMinimum : 0)
      for project in [ProjectFold.whole, .icon] {
        let buttons = rightButtons(nil, s, hovering: false, project: project).reduce(0) { $0 + self.width(of: $1, s, project: project) }
        if fixed + buttons <= width { return (nil, project) }
      }
      return (nil, .folded)
    }
    let variants = ButtonFold.variants(s.foldable)
    var steps = ProjectFold.pillSteps(variants: variants.count, project: s.project != nil)
    if !showsOwnButtons, let decided = projectFold { steps = (0..<max(1, variants.count)).map { (variant: $0, project: decided) } }
    let fixed = leftControlsWidth(s) + 10 + ButtonFit.titleMinimum + (s.crumb != nil ? ButtonFit.breadcrumbMinimum : 0)
    func fold(_ i: Int) -> ButtonFold? { variants.indices.contains(i) ? variants[i] : nil }
    // While the project button is out, the title's own least (`projectTitleRoom`) in place of `titleMinimum`.
    let titleRoom = s.project == nil ? ButtonFit.titleMinimum : projectTitleRoom
    for step in steps {
      let project = step.project ?? .whole
      let buttons = rightButtons(fold(step.variant), s, hovering: false, project: project).reduce(0) { $0 + self.width(of: $1, s, project: project) }
      let title = project == .folded ? 0 : titleRoom - ButtonFit.titleMinimum
      if fixed + title + buttons <= width { return (fold(step.variant), project) }
    }
    let last = steps.last
    return (last.flatMap { fold($0.variant) }, last?.project ?? .whole)
  }

  /// What follows from what it shows, outside layout: the symbols and their ids, the site's popover going with another
  /// page or site, the translator's popover hanging from its button.
  private func applyShown() {
    // The workspace's pinned extensions: made the first time they have a place, then kept on the workspace in front.
    if let ws = shown.extensionWorkspace {
      if let cluster = extensionCluster {
        if cluster.workspaceID != ws { cluster.workspaceID = ws }
      } else if shown.extensionPlaces > 0, let cluster = ExtensionShellSlots.pillCluster(app: app, workspaceID: ws) {
        cluster.isHidden = true
        // Before Copy link among the pill's views, so VoiceOver reads them in that order.
        addSubview(cluster, positioned: .below, relativeTo: copyLink)
        extensionCluster = cluster
      }
    } else if let cluster = extensionCluster {
      // No page: the row is gone, and with it its icons' frames, the puzzle's and a waiting "New extension!" (which
      // held the top bar). Made again with the next page.
      extensionCluster = nil
      cluster.removeFromSuperview()
    }
    reload.symbol = shownLoading ? "xmark" : "arrow.clockwise"
    reload.chosen = shown.reloadIcon
    copyLink.chosen = shown.copyLinkIcon
    pip.symbol = shown.inPictureInPicture ? "pip.exit" : "pip.enter"
    pip.highlighted = shown.inPictureInPicture
    // Named by its tooltip's words, and hinted with them.
    if let factor = shown.pageWidthFitFactor {
      let title = DewToolTip.pageWidthFitTitle(factor)
      if widthFit.accessibilityLabel() != title {
        widthFit.setAccessibilityLabel(title)
        widthFit.setAccessibilityHelp(title)
      }
    }
    retag()
    closeSitePopoverIfMoved()
    // The translator's popover hangs from its button while it shows (TitlePill's `dewAgentTranslatorPopover`): laid out
    // first, so it hangs from where the button is.
    if shown.showsTranslator, let tab, translatorTab !== tab {
      needsLayout = true
      layoutSubtreeIfNeeded()
      translatorPopover?.attach(to: translator, tab: tab)
      translatorTab = tab
    } else if !shown.showsTranslator, translatorTab != nil {
      translatorPopover?.detach()
      translatorTab = nil
    }
  }

  // MARK: E2E ids

  /// The ids as last tagged: the key, and each view's ids.
  private var taggedFor: String?
  private var taggedIDs: [ObjectIdentifier: [String]] = [:]

  /// Its E2E frames (`e2eFrame`): `topbar[.side].*` or a mini-window's `miniWindow.*`; reload's and Picture in
  /// Picture's name their current symbol; the title and a mini-window's pill name their page.
  private func retag() {
    let prefix = miniWindow ? "miniWindow" : side ? "topbar.side" : "topbar"
    let id = shown.tabID?.uuidString ?? ""
    let key = "\(prefix)|\(id)|\(reload.symbol)|\(pip.symbol)"
    guard key != taggedFor else { return }
    taggedFor = key
    let tags: [(NSView, [String])] = [
      (back, ["\(prefix).back"]),
      (forward, ["\(prefix).forward"]),
      (reload, ["\(prefix).button.\(reload.symbol)"]),
      (copyLink, ["\(prefix).button.link"]),
      (translator, ["\(prefix).button.character.bubble.fill", "topbar.translator"]),
      (pip, ["\(prefix).button.\(pip.symbol)"]),
      (passwords, ["\(prefix).button.key.fill"]),
      (widthFit, ["\(prefix).button.arrow.left.and.right"]),
      (self, [miniWindow ? "miniWindow.titleBar.\(id)" : side ? "topbar.side.titleBar" : "topbar.titleBar"]),
      (titleGroup, id.isEmpty ? [] : ["\(miniWindow ? "miniWindow" : "topbar").title.\(id)"]),
      // Its words alone, not the breadcrumb and favicon before them.
      (wordsProbe, id.isEmpty ? [] : ["\(miniWindow ? "miniWindow" : "topbar").titleWords.\(id)"]),
      // The title's room ("Your buttons": it keeps `ButtonFit.titleMinimum` before buttons fold).
      (titleArea, ["\(prefix).titleArea"]),
    ]
    // Only the views whose ids changed: a load starting or ending changes reload's symbol alone, and taking off and
    // putting back every view's probes made 19 or 20 cursor-rect invalidations each time (the app's input logs: 138 in
    // a run, in 7 bursts); a symbol change makes 2 now.
    for (view, ids) in tags where taggedIDs[ObjectIdentifier(view)] != ids {
      taggedIDs[ObjectIdentifier(view)] = ids
      ViewAnchors.untag(view)
      for id in ids { ViewAnchors.tag(view, id) }
    }
    back.setAccessibilityIdentifier("\(prefix).back")
    forward.setAccessibilityIdentifier("\(prefix).forward")
  }

  private func makeToolTips() {
    let side = self.side
    toolTips = [
      ToolTip(on: back, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip(side ? "Go back in side" : "Go back", shortcut: side ? app.keycaps(.goBackInSideView) : app.keycaps(.goBack))]
      },
      ToolTip(on: forward, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip(side ? "Go forward in side" : "Go forward", shortcut: side ? app.keycaps(.goForwardInSideView) : app.keycaps(.goForward))]
      },
      ToolTip(on: translator, app: app) { [DewToolTip("Translate")] },
      ToolTip(on: profileTag, app: app) { [DewToolTip("Change page profile")] },
      ToolTip(on: reload, app: app) { [weak self] in
        guard let self, let tab = self.tab else { return [] }
        return [DewToolTip(tab.liveState.displaysLoading ? "Stop loading" : "Reload page", shortcut: self.app.keycaps(.reloadPage))]
      },
      ToolTip(on: pip, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip("Toggle Picture-in-Picture", shortcut: side ? app.keycaps(.togglePipInSidePage) : app.keycaps(.togglePipInMainPage))]
      },
      ToolTip(on: passwords, app: app) { [weak self] in
        guard let self, let tab = self.tab else { return [] }
        return [DewToolTip(self.app.passwords?.pendingSave(tabID: tab.id) != nil ? "Save password" : "Passwords")]
      },
      ToolTip(on: widthFit, app: app) { [weak self] in
        guard let self, let tab = self.tab else { return [] }
        return [DewToolTip(DewToolTip.pageWidthFitTitle(tab.liveState.pageWidthFitFactor ?? 1), shortcut: self.app.keycaps(.zoomReset))]
      },
      ToolTip(on: copyLink, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip(side ? "Copy link in side" : "Copy link", shortcut: side ? app.keycaps(.copyLinkSidePage) : app.keycaps(.copyLinkMainPage))]
      },
      ToolTip(on: focusHost, app: app) { [weak self] in
        guard let self, let tab = self.tab else { return [] }
        return [DewToolTip(self.app.showsTypingIndicator && tab.liveState.displaysEditableFocused ? "Currently typing" : "Currently focused")]
      },
      // On the title, which a click opens to replace the page; not on the pill's 5 pt edges, which only light it
      // (crossing one on the way to a button flashed it).
      ToolTip(on: titleArea, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip(side ? "Replace current page in side" : "Replace current page", icon: "magnifyingglass",
                           shortcut: app.keycaps(side ? .editSidePageLink : .editMainPageLink))]
      },
    ]
  }

  // MARK: Layout

  /// The curve the next layout's moves run on (the top bar's, while it moves the pill with a shell change).
  var layoutMotion: Animation?
  /// Where the row's clip cuts the pill off, in pill points (the row and its padding, leading-aligned in the room the
  /// top bar gives it): set by the top bar before it lays the pill out. Nothing outside it draws or takes the pointer.
  /// Nil: not cut (a mini-window's pill).
  var rowClip: CGRect? { didSet { if rowClip != oldValue { needsLayout = true } } }
  private let rowClipMask = CALayer()
  /// The top bar lays the row out again when `minimumWidth` changes (a hover bringing reload, back coming in).
  var onMinimumWidthChange: (() -> Void)?
  private var reportedMinimum: CGFloat?

  /// The narrowest the pill lays out at, its title row's minimum: the left controls, the breadcrumb's and favicon's
  /// fixed parts with their 4 and 5 pt gaps, and the right-hand buttons (`rightButtons`, `iconWidth` each). A row
  /// narrower than this lays the pill out this wide from its leading edge, and the row's clip cuts its end off. The
  /// texts count as nothing here: how narrow a truncated title gets (its ellipsis) only a picture can tell.
  var minimumWidth: CGFloat {
    let s = shown
    let controls = CGFloat(1 + (s.focusSymbol != nil ? 1 : 0) + (s.showsSummary ? 1 : 0)) * Self.iconWidth
      + (s.hasBackForward ? CGFloat([s.canBack, s.canForward].filter { $0 }.count) * Self.navigationWidth : 0)
      + (s.isPrivate ? IncognitoTag.width + IncognitoTag.leading : 0) + PageProfileTag.room(s.ownProfile)
    // The right-hand buttons with everything that may fold in the "…" (the main row's pill), reload while hovered.
    let least = showsOwnButtons || !s.foldable.isEmpty ? ButtonFold.variants(s.foldable).last : nil
    let leastProject: ProjectFold = showsOwnButtons ? .folded : projectFold ?? (miniWindow ? .whole : .folded)
    let right = rightButtons(least, s, hovering: hoveringPill, project: leastProject).reduce(0) { $0 + self.width(of: $1, s, project: leastProject) }
    let crumb = s.crumb.map { Breadcrumb.fixedWidth(icon: $0.icon) + 5 } ?? 0
    return controls + 5 + crumb + 15 + 4 + 5 + right
  }

  private func minimumMayHaveChanged() {
    guard onMinimumWidthChange != nil else { return }
    let minimum = minimumWidth
    guard minimum != reportedMinimum else { return }
    reportedMinimum = minimum
    onMinimumWidthChange?()
  }
  /// The page's `canGoBack` as last laid out (its change animates, `observe`).
  private var laidCanGoBack: Bool?
  /// The row between the left-hand controls and the title, as last published for an agent's marker label.
  private var publishedGap: (tab: UUID, gap: ClosedRange<CGFloat>?)?
  /// The title's x in the pill and what it was laid out from, at the last layout (for a gap published outside layout).
  private var laidTitle: (x: CGFloat, shown: Shown)?
  /// An agent's mark or Dew Agent's notice is on this pill's page (`agentObservation`).
  private var agentLabels = false

  private func put(_ view: NSView, _ frame: CGRect) {
    LayerMotion.set(view, frame: frame, animation: layoutMotion)
  }

  /// Back's and forward's width each (`TopBarGlyph`: `.frame(maxWidth: Metrics.topBarButtonMaxWidth)`).
  static let navigationWidth = Metrics.topBarButtonMaxWidth

  /// A label's inset before and after its words (NSTextField's cell).
  static let textInset: CGFloat = 2
  /// The title's ellipsis at 13 pt medium: less room than this shows no words.
  static var ellipsisWidth: CGFloat { ceil(("…" as NSString).size(withAttributes: [.font: DewType.font(13, weight: .medium)]).width) }
  /// Until when (system uptime) a narrowing title keeps its wider label (`layout`).
  private var titleHeldUntil: TimeInterval = 0

  /// Moved without a new size, its glyphs and favicon snap to the pixels again (`PixelSnap`).
  override func setFrameOrigin(_ newOrigin: NSPoint) {
    let moved = newOrigin != frame.origin
    super.setFrameOrigin(newOrigin)
    if moved { needsLayout = true; PixelSnap.relayout(self) }
  }

  override func layout() {
    super.layout()
    layoutRowClip()
    let s = shown
    guard s.tabID != nil else { return }
    let height = bounds.height
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    var left: CGFloat = 0
    // Back / forward, each 35 pt: the glyph's frame (at most 35, at least 28) takes its most beside the title's
    // flexible zone, as the minimum width counts it (at 28 the glyphs and all after them sat 7 pt left).
    for (button, shownNow) in [(back, s.hasBackForward && s.canBack), (forward, s.hasBackForward && s.canForward)] {
      button.ink = ink
      if shownNow {
        let frame = CGRect(x: left, y: (height - Metrics.topBarButtonHeight) / 2, width: Self.navigationWidth, height: Metrics.topBarButtonHeight)
        if !button.isShown {
          // `.transition(.scale.combined(with: .opacity))`: in at its place, not from where it last was.
          LayerMotion.set(button, frame: frame, animation: nil)
          button.appear(animation: layoutMotion)
        } else {
          put(button, frame)
        }
        left += Self.navigationWidth
      } else if button.isShown {
        // Out the same way, where it was.
        button.disappear(animation: layoutMotion)
      }
    }
    // The left zone: 5 pt after back / forward.
    zones.left = CGRect(x: left, y: 0, width: 5, height: height)
    left += 5
    // The focus indicator: 15 pt semibold, the accent (the band's ink where the accent doesn't read).
    if let symbol = s.focusSymbol {
      let color = Ink.accent(s.accent, on: ink, appearance: appearance)
      // Each set only when it changed: the pill lays out on every title write and focus flip, and a set of the same
      // contents or frame still dirtied the layer for the next commit.
      if let image = SymbolImages.image(symbol, pointSize: 15, weight: .semibold, color: color, appearance: appearance, scale: scale) {
        if (focusIndicator.contents as AnyObject?) !== image.image { focusIndicator.contents = image.image }
        if focusIndicator.contentsScale != scale { focusIndicator.contentsScale = scale }
        // Its bitmap 1:1 on whole pixels (`PixelSnap`).
        let frame = PixelSnap.snap(CGRect(x: left + (Self.iconWidth - image.size.width) / 2, y: (height - image.size.height) / 2,
                                              width: image.size.width, height: image.size.height), in: self)
        if focusIndicator.frame != frame { focusIndicator.frame = frame }
        let host = CGRect(x: left, y: 0, width: Self.iconWidth, height: height)
        if focusHost.frame != host { focusHost.frame = host }
      }
      if focusIndicator.isHidden { focusIndicator.isHidden = false }
      left += Self.iconWidth
    } else if !focusIndicator.isHidden {
      focusIndicator.isHidden = true
    }
    // Only on a change: each host's tooltip hears every set of `isHidden` (KVO).
    Self.setHidden(focusHost, s.focusSymbol == nil)
    if let summary { Self.setHidden(summary, !s.showsSummary) }
    if s.showsSummary, let summary {
      summary.ink = ink
      put(summary, CGRect(x: left, y: (height - 30) / 2, width: Self.iconWidth, height: 30))
      left += Self.iconWidth
    }
    // `IncognitoTag`: 2 pt after the controls before it, 21 pt tall.
    Self.setHidden(incognitoTag, !s.isPrivate)
    if s.isPrivate {
      // On whole pixels (centred in the 30 pt row, its 4.5 pt inset rounds).
      put(incognitoTag, PixelSnap.snap(CGRect(x: left + IncognitoTag.leading, y: (height - 21) / 2, width: IncognitoTag.width,
                                                   height: 21), in: self))
      left += IncognitoTag.leading + IncognitoTag.width
    }
    // `PageProfileTag`: where the Incognito tag sits (a page has one or the other), 2 pt after the controls, 21 pt tall.
    Self.setHidden(profileTag, s.ownProfile == nil)
    if let own = s.ownProfile {
      profileTag.show(own)
      put(profileTag, PixelSnap.snap(CGRect(x: left + PageProfileTag.leading, y: (height - 21) / 2, width: PageProfileTag.width(own),
                                            height: 21), in: self))
      left += PageProfileTag.room(own)
    }
    // Right: reload while the pointer is on the pill, then the translator, then copy link; 5 pt at the end.
    var right = bounds.width - 5
    zones.right = CGRect(x: right, y: 0, width: 5, height: height)
    // From the right: copy link, the translator, the key, Picture in Picture, the width fit, reload (`rightButtons`' order,
    // reversed).
    // Each comes and goes on `.transition(.opacity)`, under the layout's curve (at once without one); one coming in is at
    // its place at once, the others move over for it.
    // The buttons in the layout's order ("Your buttons", `rightButtons`), the main row's pill folding what has no room
    // into a "…". Each built-in comes and goes on `.transition(.opacity)`, under the layout's curve (at once without one);
    // one coming in is at its place at once, the others move over for it.
    let step = chosenStep(s, width: bounds.width)
    let fold = step.fold
    let buttons = rightButtons(fold, s, hovering: hoveringPill, project: step.project)
    laidFold = fold
    laidProject = step.project
    if !showsOwnButtons {
      // Its "…" for the project and its page commands that folded (`chosenStep`): what its list shows
      // (`layoutYourButtons` is the main row's).
      overflowList?.items = fold?.folded ?? []
      overflowList?.project = laidProject == .folded && listsProject ? tab : nil
      if fold?.folded.isEmpty != false, laidProject != .folded || projectFold != nil { overflowPopover?.close() }
    }
    let fixed: [PillButton: PillIconButton] = [.reload: reload, .pip: pip, .passwords: passwords, .translator: translator, .copyLink: copyLink,
                                                   .widthFit: widthFit]
    let wanted = Set(buttons)
    // The project's button: out on `.transition(.opacity)` where it was, under the layout's curve.
    if !wanted.contains(.project), !project.isHidden { fadeProject(in: false) }
    // The extensions: gone with their last icon (each icon fades in the cluster itself).
    if !wanted.contains(.extensions), let cluster = extensionCluster, !cluster.isHidden { cluster.isHidden = true }
    for (key, button) in fixed {
      button.ink = ink
      button.accent = s.accent
      if !wanted.contains(key) { button.show(false, animation: button.frame.isEmpty ? nil : layoutMotion) }
    }
    // One of the person's own (or a built-in moved here) that went: out on `.transition(.opacity)` where it was, its −
    // with it, under the layout's curve (at once without one).
    for (key, view) in ownViews where !wanted.contains(key) {
      if let button = view as? PillIconButton {
        button.show(false, animation: button.frame.isEmpty ? nil : layoutMotion)
      } else {
        view.isHidden = true
      }
      if let item = key.item {
        decors[item]?.update(editing: false, dragged: false, visible: false, frame: .zero, in: self, motion: layoutMotion)
      }
    }
    var projectWidth: CGFloat = 0
    for button in buttons.reversed() {
      let buttonWidth = self.width(of: button, s, project: step.project)
      right -= buttonWidth
      let frame = CGRect(x: right, y: 0, width: buttonWidth, height: height)
      let view: NSView
      if button == .project {
        project.ink = ink
        project.accent = s.accent
        project.label = step.project == .icon ? s.project?.iconOnly : s.project
        project.errors = s.projectErrors
        projectWidth = buttonWidth
        let arriving = project.isHidden || project.frame.isEmpty
        if arriving { LayerMotion.set(project, frame: frame, animation: nil) } else { put(project, frame) }
        if arriving { fadeProject(in: true) }
        project.needsLayout = true
        continue
      } else if button == .extensions {
        // Its icons come and go in it, each fading on its own; the cluster itself is in place at once and moves with the
        // others (`.fixedSize()` in the row's `HStack`).
        guard let cluster = extensionCluster else { continue }
        let arriving = cluster.isHidden || cluster.frame.isEmpty
        cluster.isHidden = false
        let clusterFrame = CGRect(x: right, y: (height - 30) / 2, width: buttonWidth, height: 30)
        if arriving { LayerMotion.set(cluster, frame: clusterFrame, animation: nil) } else { put(cluster, clusterFrame) }
        continue
      } else if let own = fixed[button] {
        let arriving = !own.isShown
        own.show(true, animation: own.frame.isEmpty && !laidButtons ? nil : layoutMotion)
        if arriving { LayerMotion.set(own, frame: frame, animation: nil) } else { put(own, frame) }
        view = own
      } else {
        let made = ownView(button)
        if let pillButton = made as? PillIconButton {
          pillButton.ink = ink
          pillButton.accent = s.accent
          if case .other(let b) = button { pillButton.highlighted = b == .focusMode && s.focusModeOn }
          if case .overflow = button { pillButton.highlighted = overflowPopover?.isShown == true }
          if let item = button.item, let look = s.looks[item] {
            pillButton.icon = look.icon
            pillButton.isEnabled = look.enabled
          }
        }
        if let pillButton = made as? PillIconButton {
          // In on `.transition(.opacity)` at its place, as the fixed ones; turned back while leaving, from where it shows.
          let arriving = !pillButton.isShown || made.frame.isEmpty
          pillButton.show(true, animation: made.frame.isEmpty && !laidButtons ? nil : layoutMotion)
          if arriving { LayerMotion.set(made, frame: frame, animation: nil) } else { put(made, frame) }
        } else {
          let arriving = made.isHidden || made.frame.isEmpty
          made.isHidden = false
          if arriving { LayerMotion.set(made, frame: frame, animation: nil) } else { put(made, frame) }
        }
        view = made
      }
      // In the layout: editable while customizing (the main row's pill).
      if showsOwnButtons, let item = button.item {
        decor(item, host: view).update(editing: s.editing, dragged: s.dragged == item, visible: true, frame: frame, in: self,
                                       motion: layoutMotion)
      }
    }
    laidButtons = true
    layoutYourButtons(s, fold: fold, height: height)
    // The title's zone (`titleClickArea`): between the left-hand controls and the right-hand buttons.
    let center = CGRect(x: left, y: 0, width: max(0, right - left), height: height)
    zones.center = center
    if titleArea.frame != center { titleArea.frame = center }
    // Its pointing hand as a cursor rect (`PillTitleArea.handRect`): where the title takes the click, inside the row's
    // cut (the region's test), in the area's points (it isn't flipped; the pill is).
    let cut = rowFade.leaving ? CGRect.null : center.intersection(rowClip ?? center)
    titleArea.handRect = cut.isNull || cut.isEmpty ? .zero
      : CGRect(x: cut.minX - center.minX, y: center.maxY - cut.maxY, width: cut.width, height: cut.height)
    // The title: favicon (15 pt) 4 pt before the text, centred between the left and right controls while there's room.
    let lit = hoverZone != nil
    let opacity = ink?.textOpacity(0.8) ?? 0.8
    // The carry's fade, when it just began or ended (not the first layout).
    let carryMotion: Animation? = shownAddressDragged != nil && shownAddressDragged != s.addressDragged ? AnimationPolicy.app(.fastSnap) : nil
    let textOpacity = ink?.textOpacity(lit ? 1 : 0.8) ?? (lit ? 1 : 0.8)
    // Set and measured only when the words change: a page loading lays the top bar out many times a second.
    title.wantsLayer = true
    if s.showsURL {
      let (url, wordsWidth) = urlTitle(s.url, hovering: hoverZone == .center, scale: scale)
      if url != shownURLTitle || measuredTitle == nil {
        shownURLTitle = url
        title.attributedStringValue = url
        let size = title.intrinsicContentSize
        measuredTitle = CGSize(width: ceil(size.width), height: ceil(size.height))
        measuredWords = wordsWidth
      }
      setTitleOpacity(s.addressDragged ? 0 : 1, animation: carryMotion ?? layoutMotion)
    } else {
      let threadLook = s.threadAgentName.map { "\($0)|\(textOpacity)|\(s.title)" }
      let wordsChanged = threadLook == nil ? s.title != title.stringValue : threadLook != shownThreadLook
      if shownURLTitle != nil || wordsChanged || measuredTitle == nil || (threadLook == nil) != (shownThreadLook == nil) {
        shownURLTitle = nil
        shownThreadLook = threadLook
        DewType.track(title, 13, weight: .medium)
        if let agentName = s.threadAgentName {
          // A thread's chat: "Dew Agent · " at the breadcrumb's 50 %, its words read first. The label's layer carries the
          // words' opacity, so the prefix's is taken back out of it.
          let prefix = NSColor.labelColor.opacity(min(1, (ink?.textOpacity(0.5) ?? 0.5) / max(0.01, textOpacity)))
          title.attributedStringValue = AgentThreadTitle.attributed(s.title, agentName: agentName, font: DewType.font(13, weight: .medium),
                                                                        color: .labelColor, prefixColor: prefix)
        } else {
          title.stringValue = s.title
        }
        let size = title.intrinsicContentSize
        measuredTitle = CGSize(width: ceil(size.width), height: ceil(size.height))
        // The words' own width rounded up to the pixel (the label's is its cell's, with insets).
        measuredWords = (title.attributedStringValue.size().width * scale).rounded(.up) / scale
      }
      // Set again only when it isn't already: setting it marks the text field for display, so the title drew again.
      // (Not over a thread's title: the colour would go over its quiet prefix too.)
      // The primary at 80 %, all of it hovered, in the words' own ink: an opacity on the label didn't show (its
      // `alphaValue` at 0.8 left its layer at 1, a mini-window's title at full ink: light 60 against the reference
      // capture's 89). A thread's title keeps it on the label: its quiet prefix's ink is taken relative to it.
      if s.threadAgentName == nil, shownTitleInk != CGFloat(textOpacity) {
        // Eased: the words fade from one ink to the other over the motion's length, the spring's settling time on an
        // ease-out (a fade takes no spring).
        if shownTitleInk != nil, let motion = carryMotion ?? layoutMotion, AnimationPolicy.app.enabled, let layer = title.layer {
          let curve = motion.caAnimation(keyPath: "opacity", in: layer)
          let fade = CATransition()
          fade.type = .fade
          fade.duration = curve.duration  // motion: the curve as given; `speed` (below, from the policy) plays it at the app's length
          fade.speed = curve.speed
          fade.timingFunction = (curve as? CASpringAnimation) == nil ? (curve as? CABasicAnimation)?.timingFunction : CAMediaTimingFunction(name: .easeOut)
          // Its start held until it begins: the first frame drew the new ink at once, then faded back up to it.
          LayerMotion.startsShown(fade)
          layer.add(fade, forKey: "dew.titleInk")
        }
        shownTitleInk = CGFloat(textOpacity)
        title.textColor = NSColor.labelColor.opacity(textOpacity)
      } else if s.threadAgentName != nil {
        shownTitleInk = nil
      }
      // Standing in for the words' layer, which shows and hides at once: there at once too, so a title cut short as the
      // sidebar shows doesn't fade in from nothing on the move's curve while the words are already gone. Read here, as the
      // last layout left it, before the words' block below sets it for this one.
      let wordsShown = restTitle.map { !$0.layer.isHidden } ?? false
      setTitleOpacity(s.addressDragged ? 0 : CGFloat(s.threadAgentName == nil ? 1 : textOpacity),
                      animation: carryMotion ?? (wordsShown ? nil : layoutMotion))
    }
    // Group opacity (the favicon's plate and picture overlap, so it can't go on each part instead), set only on a change.
    // Compared with what it last set: the layer keeps the opacity as a Float, so reading it back never matched.
    if shownGroupOpacity != CGFloat(opacity) {
      shownGroupOpacity = CGFloat(opacity)
      titleGroup.alphaValue = CGFloat(opacity)
    }
    // The favicon and the words only: the workspace crumb stays.
    if favicon.isHidden != s.titleInThreadHeader { favicon.isHidden = s.titleInThreadHeader }
    // (The label's own: with its room, below.)
    // Carried off by its title, the favicon and the words fade out of the bar on the fast snap (`carryMotion`); the
    // workspace crumb stays.
    if shownAddressDragged != s.addressDragged {
      shownAddressDragged = s.addressDragged
      for layer in [favicon.layer, restTitle?.layer].compactMap({ $0 }) {
        LayerMotion.set(layer, "opacity", to: s.addressDragged ? 0 : 1, animation: carryMotion)
      }
    }
    // The words' own width: a label measures 2 pt of inset each side (NSTextField's cell). Counted in, the group was
    // 4 pt wider and, centred, sat 2 pt left (measured 19 Nov).
    let textWidth = measuredWords
    // The breadcrumb: 13 pt medium at 50 % (70 % with the pointer on the pill's zones), 5 pt before the favicon.
    // It comes and goes with the shell's move (the sidebar hidden or shown): growing from nothing at the group's start and
    // fading in, or shrinking back and fading out, on the move's curve, so the favicon and the words after it are pushed
    // along rather than overrun (a recording, 26 Nov). At once without a move.
    var crumbWidth: CGFloat = 0
    if let crumb = s.crumb {
      let arriving = breadcrumb.isHidden || crumbLeaving
      crumbLeaving = false
      crumbToken &+= 1
      if arriving {
        // From nothing, move or not: a leave shrank only its layer, so its frame and its layer agree again here.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        breadcrumb.frame = CGRect(x: 0, y: 0, width: 0, height: height)
        CATransaction.commit()
        if let layer = breadcrumb.layer { LayerMotion.set(layer, "opacity", to: 0, animation: nil) }
      }
      Self.setHidden(breadcrumb, false)
      breadcrumb.show(id: crumb.id, icon: crumb.icon, glyph: crumb.glyph, title: crumb.title, opacity: ink?.textOpacity(lit ? 0.7 : 0.5) ?? (lit ? 0.7 : 0.5),
                      appearance: appearance, scale: scale)
      crumbWidth = breadcrumb.naturalWidth + 5
      if let layer = breadcrumb.layer { LayerMotion.set(layer, "opacity", to: 1, animation: arriving ? layoutMotion : nil) }
    } else if !breadcrumb.isHidden, !crumbLeaving {
      if let motion = layoutMotion, let layer = breadcrumb.layer {
        // Its layer only: the view keeps its frame, so its name isn't cut short while it goes.
        crumbLeaving = true
        crumbToken &+= 1
        let token = crumbToken
        LayerMotion.set(layer, frame: CGRect(x: layer.frame.minX, y: layer.frame.minY, width: 0, height: layer.bounds.height),
                            animation: motion)
        LayerMotion.set(layer, "opacity", to: 0, animation: motion)
        DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration) { [weak self] in
          guard let self, self.crumbLeaving, self.crumbToken == token else { return }
          self.crumbLeaving = false
          Self.setHidden(self.breadcrumb, true)
        }
      } else {
        Self.setHidden(breadcrumb, true)
      }
    }
    let natural = crumbWidth + 15 + 4 + textWidth
    // The left minimum counts an icon's width more than the controls drawn (5 pt zone and all): `left + 5` let a short
    // title start 14 pt sooner and keep more of its words ("Github –…" against the reference capture's "Github…", kit
    // overflow at 760 pt).
    let leftMin = leftControlsWidth(s), rightMin = bounds.width - right + 5 - 5
    if laidMins?.left != leftMin || laidMins?.right != rightMin || laidProjectWidth != projectWidth {
      laidMins = (leftMin, rightMin)
      laidProjectWidth = projectWidth
      // A right sidebar's row fold is worked out from these (`wordsRoom`): the bar lays the row out again.
      onMinimumWidthChange?()
    }
    let room = max(0, bounds.width - leftMin - rightMin - 10)
    let groupWidth = min(natural, room)
    // Short of room, the title first: the breadcrumb gets what the title's whole
    // words leave, its name down to "…" (its icon, the ellipsis, the slash and the 5 pt before the favicon), before the
    // title gives up any.
    let crumbLeast = s.crumb.map { Breadcrumb.fixedWidth(icon: $0.icon) + Self.ellipsisWidth + 5 } ?? 0
    let shownCrumb = crumbWidth == 0 ? 0 : min(crumbWidth, max(crumbLeast, groupWidth - (15 + 4 + textWidth)))
    // Centred in the pill when both sides' minimums allow, else pushed off the larger one.
    var x = (bounds.width - groupWidth) / 2
    x = max(x, leftMin + 5)
    x = min(x, bounds.width - rightMin - 5 - groupWidth)
    // On whole pixels, the centred group's origin rounded: at x.5 its words were drawn half a pixel left.
    put(titleGroup, PixelSnap.snap(CGRect(x: x, y: 0, width: groupWidth, height: height), in: self))
    publishTitleGap(titleX: x, s)
    if shownCrumb > 0 { put(breadcrumb, CGRect(x: 0, y: 0, width: max(0, shownCrumb - 5), height: height)) }
    // On whole pixels (`PixelSnap`): centred in the 30 pt row, a 7.5 pt inset rounds.
    put(favicon, PixelSnap.snap(CGRect(x: shownCrumb, y: (height - 15) / 2, width: 15, height: 15), in: titleGroup))
    let textHeight = measuredTitle?.height ?? 0
    // The label's frame takes its inset back on each side, so its words start 4 pt after the favicon.
    // A point more than the words need, so a width rounded under them never cuts the last letter off.
    let wordsRoom = max(0, groupWidth - shownCrumb - 19)
    var label = CGRect(x: shownCrumb + 19 - Self.textInset, y: (height - textHeight) / 2,
                       width: wordsRoom + 2 * Self.textInset + 1, height: textHeight)
    // Narrower on the shell's curve (a right sidebar hidden, its buttons coming onto this band): the words keep the width
    // they had until the move is over, cut by the group's edge as it closes in, then truncate to the new one. Truncated
    // at once, the title went to its favicon on the move's first frame.
    let now = ProcessInfo.processInfo.systemUptime
    if let motion = layoutMotion, title.frame.width > label.width {
      titleHeldUntil = now + motion.duration
      let token = titleHeldUntil
      DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration + 0.02) { [weak self] in
        guard let self, self.titleHeldUntil == token else { return }
        self.needsLayout = true
      }
    } else if layoutMotion != nil {
      titleHeldUntil = 0
    }
    if now < titleHeldUntil { label.size.width = max(label.width, title.frame.width) }
    put(title, label)
    // No room for even an ellipsis: no words, the title hidden (the label drew a sliver of its truncation, a stroke
    // after the favicon).
    let squeezedOut = now >= titleHeldUntil && wordsRoom < Self.ellipsisWidth
    if title.isHidden != (s.titleInThreadHeader || squeezedOut) { title.isHidden = s.titleInThreadHeader || squeezedOut }
    if UIAnchors.underE2E {
      let words = CGRect(x: shownCrumb + 19, y: label.minY, width: min(textWidth, wordsRoom), height: label.height)
      if wordsProbe.frame != words { wordsProbe.frame = words }
      if wordsProbe.isHidden != title.isHidden { wordsProbe.isHidden = title.isHidden }
    }
    // The words as drawn inside `pressShrink` at rest: their own layer, in the primary at the text's opacity, scaled
    // 0.9999 about the favicon-and-title stack's centre (measured: 0 px off the reference capture for three
    // titles, light; the group's 80 % stays the group's). Only a plain title shown whole, not held: else the label as
    // before.
    if let restTitle {
      let words = !s.showsURL && !miniWindow && !titlePress.isPressed && groupWidth >= natural && textHeight > 0 && !s.title.isEmpty
        && !s.titleInThreadHeader
      restTitle.layer.isHidden = !words
      title.drawnByRestWords = words
      let stack = CGRect(x: shownCrumb, y: 0, width: 15 + 4 + textWidth, height: height)
      let wordsFrame = CGRect(x: shownCrumb + 19, y: (height - textHeight) / 2, width: textWidth, height: textHeight)
      if words {
        // The label's own words, as measured (`measuredWords`): a thread not asked anything yet reads "New chat" there, not
        // its agent's name (`AgentThreadTitle.shown`); drawn from `s.title`, "Dew Agent" was cut to the width of "New chat".
        restTitle.update(title.attributedStringValue.string, size: DewType.size(13), weight: .medium, color: NSColor.labelColor.opacity(textOpacity),
                         frame: wordsFrame, centre: CGPoint(x: stack.midX, y: stack.midY), appearance: appearance, scale: scale,
                         animation: layoutMotion)
      } else {
        // Hidden (the title cut short, held, or the address shown): kept at this layout's place, at once, so the move that
        // shows the words again (a cut title whole once the sidebar hides) starts here, with the favicon.
        restTitle.place(frame: CGRect(origin: wordsFrame.origin, size: restTitle.layer.bounds.size),
                        centre: CGPoint(x: stack.midX, y: stack.midY))
      }
      // The favicon's picture under the same scale about the same centre (its layers, through the view layer's
      // `sublayerTransform`: AppKit keeps the view layer's own transform).
      if let faviconLayer = favicon.layer {
        var rest = CATransform3DIdentity
        if words {
          let k = RestScaledWords.restScale
          let c = favicon.convert(CGPoint(x: shownCrumb + (15 + 4 + textWidth) / 2, y: height / 2), from: titleGroup)
          // About the layer's anchor point (a view layer's is its corner): v → k·v + (1 − k)(c − anchor).
          let a = CGPoint(x: faviconLayer.anchorPoint.x * faviconLayer.bounds.width + faviconLayer.bounds.minX,
                          y: faviconLayer.anchorPoint.y * faviconLayer.bounds.height + faviconLayer.bounds.minY)
          let dx = (1 - k) * (c.x - a.x), dy = (1 - k) * (c.y - a.y)
          rest = CATransform3DConcat(CATransform3DMakeScale(k, k, 1), CATransform3DMakeTranslation(dx, dy, 0))
        }
        if !CATransform3DEqualToTransform(faviconLayer.sublayerTransform, rest) {
          CATransaction.begin(); CATransaction.setDisableActions(true)
          faviconLayer.sublayerTransform = rest
          CATransaction.commit()
        }
      }
      // Carried, the label stays where the carry put it (0, fading): only the words' own layer stands in for it at rest.
      if let layer = title.layer, !s.addressDragged, words || layer.opacity == 0 {
        setTitleOpacity(words ? 0 : CGFloat(s.showsURL || s.threadAgentName == nil ? 1 : textOpacity), animation: nil)
      }
    }
    if miniWindow {
      if strike.bar.superlayer == nil { titleGroup.layer?.addSublayer(strike.bar) }
      title.wantsLayer = true
      strike.update(strikethrough, over: title, color: NSColor.labelColor.opacity(0.7), appearance: appearance)
      layoutFaviconSaturation(struck: strikethrough)
    }
    // `MiniWindowPillHover`: on the title's zone.
    if hoverFill.isHidden != !miniWindow { hoverFill.isHidden = !miniWindow }
    if miniWindow {
      hoverFill.frame = bounds
      hoverFill.path = Shapes.continuous(bounds, radius: Metrics.tabActionCornerRadius)
      let fill: CGFloat = hoverZone == .center ? (pressingTitle ? 0.1 : 0.06) : 0
      // Eases only when the hover or press changed it; a theme switch changes it at once.
      let eases = shownHoverFill.map { $0 != fill } ?? false
      shownHoverFill = fill
      LayerMotion.replace(hoverFill, "fillColor", to: NSColor.labelColor.opacity(fill).cgColor(in: appearance),
                              animation: eases ? AnimationPolicy.app(.easeInOut(duration: 0.1)) : nil)
    }
  }

  /// The project's button in or out on `.transition(.opacity)`, under the layout's curve (at once without one).
  private func fadeProject(in shown: Bool) {
    project.wantsLayer = true
    if shown {
      project.isHidden = false
      project.layer?.opacity = layoutMotion == nil || !laidButtons ? 1 : 0
      if let layer = project.layer { LayerMotion.set(layer, "opacity", to: 1, animation: laidButtons ? layoutMotion : nil) }
    } else {
      project.closeCard()
      guard let layer = project.layer, let motion = layoutMotion else { project.isHidden = true; return }
      LayerMotion.set(layer, "opacity", to: 0, animation: motion)
      let shownProject = { [weak self] in self?.shown.project != nil }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
        guard let self, !shownProject() else { return }
        self.project.isHidden = true
      }
    }
  }

  /// The mini-window hover fill the last layout showed: it eases only when that changes.
  private var shownHoverFill: CGFloat?

  /// `view.isHidden = hidden`, only when that changes it.
  private static func setHidden(_ view: NSView, _ hidden: Bool) {
    if view.isHidden != hidden { view.isHidden = hidden }
  }

  /// The row's cut (`rowClip`), moving with the pill on the same curve; none without one.
  ///
  /// On the pill's layer only while it cuts something: the clip doesn't hold the whole pill (a pill laid out wider than
  /// its row), or a motion runs (the pill, its clip or its insides moving on the shell's curve, which can pass the
  /// clip's edge), until that motion has settled (`settleRowClip`). Nothing in the pill draws past its bounds, so a
  /// clip holding them cuts nothing and the look is the same without it; a masked layer drew the whole pill offscreen
  /// on each change of it (a title write, a focus flip). Off, the mask still follows the clip, so a motion that puts it
  /// back runs from where it was, as when it stayed on.
  private func layoutRowClip() {
    guard let layer else { return }
    guard let clip = rowClip else {
      if layer.mask === rowClipMask { layer.mask = nil }
      return
    }
    let moving = layoutMotion != nil && AnimationPolicy.app.enabled
    let cuts = !clip.contains(bounds)
    if !rowClipPlaced {
      rowClipPlaced = true
      rowClipMask.backgroundColor = NSColor.black.cgColor
      rowClipMask.actions = ["bounds": NSNull(), "position": NSNull()]
      LayerMotion.set(rowClipMask, frame: clip, animation: nil)
    }
    if layer.mask === rowClipMask {
      LayerMotion.set(rowClipMask, frame: clip, animation: layoutMotion)
      if !cuts, !moving, rowClipSettles == nil { layer.mask = nil }
    } else if cuts || moving {
      layer.mask = rowClipMask
      LayerMotion.set(rowClipMask, frame: clip, animation: layoutMotion)
    } else {
      LayerMotion.set(rowClipMask, frame: clip, animation: nil)
    }
    if moving, let motion = layoutMotion { holdRowClip(for: motion.duration) }
  }

  /// The breadcrumb is shrinking and fading out with a shell move (hidden once the move is over), and which change that was.
  private var crumbLeaving = false
  private var crumbToken = 0
  /// The title group's opacity as last set (`layout`).
  private var shownGroupOpacity: CGFloat?
  private var shownAddressDragged: Bool?
  /// The row's cut has been placed once (its first frame is set at once, not moved to from nothing).
  private var rowClipPlaced = false
  /// While a motion settles: when the last one started is over, and its token (a later motion moves it on).
  private var rowClipSettles: (until: TimeInterval, token: Int)?
  private var rowClipToken = 0

  /// Keeps the row's cut on until `duration` from now (the latest motion's), then takes it off if it cuts nothing.
  private func holdRowClip(for duration: TimeInterval) {
    let until = ProcessInfo.processInfo.systemUptime + duration
    if let settles = rowClipSettles, settles.until >= until { return }
    rowClipToken &+= 1
    let token = rowClipToken
    rowClipSettles = (until, token)
    DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.05) { [weak self] in
      MainActor.assumeIsolated { self?.settleRowClip(token) }
    }
  }

  /// The motion that held the row's cut on is over: off if the clip holds the whole pill and nothing of it still moves
  /// (looked at again every 0.1 s, up to 2 s; still moving after that, it stays on until the pill's next layout).
  private func settleRowClip(_ token: Int, tries: Int = 0) {
    guard let settles = rowClipSettles, settles.token == token, let layer else { return }
    let stillMoving = [layer, rowClipMask].contains { ($0.animationKeys() ?? []).contains { $0.hasPrefix("dew.") } }
    if stillMoving, tries < 20 {
      rowClipSettles = (ProcessInfo.processInfo.systemUptime + 0.1, token)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
        MainActor.assumeIsolated { self?.settleRowClip(token, tries: tries + 1) }
      }
      return
    }
    rowClipSettles = nil
    guard !stillMoving else { return }
    if layer.mask === rowClipMask, let clip = rowClip, clip.contains(bounds) { layer.mask = nil }
  }

  /// Where `AgentEdgeLabel.room` and `ExtensionMarkerRoom` read the title's gap: PaneCards' `agentLabelOnEdge` and the
  /// edge labels, only while the page has an agent's mark, Dew Agent's notice or an extension's marker (PaneCards.swift's
  /// gate).
  private func agentLabelsShown() -> Bool {
    guard !miniWindow, let tab else { return false }
    return AppExtras.topBar?.agentLabelShows(on: tab.id) == true || !ExtensionDebuggers.shared.marks(on: tab.id).isEmpty
  }

  /// The gap as last laid out, published now (a mark or notice just came).
  private func publishLaidTitleGap() {
    guard let laid = laidTitle, laid.shown.tabID == shown.tabID, let found = titleGap(titleX: laid.x, laid.shown) else { return }
    let (tabID, gap) = found
    if let last = publishedGap, last.tab == tabID, last.gap == gap { return }
    publishedGap = (tabID, gap)
    PageMarkerSpace.shared.setTitleGap(gap, for: tabID)
  }

  /// The row between the left-hand controls and the title (window x), for an agent's marker label on the card's edge
  /// (`publishTitleGap`); not a mini-window's (its page has no card). Published after the layout, only when it changed
  /// and only while the page has a mark or notice to place by it (no one reads it otherwise): the focus indicator coming
  /// and going with each focus change a page's scripts make moves the gap, and each write placed the agent's overlays
  /// again. A mark or notice coming publishes the gap as last laid out (`publishLaidTitleGap`).
  private func publishTitleGap(titleX: CGFloat, _ s: Shown) {
    laidTitle = (titleX, s)
    guard agentLabels, let found = titleGap(titleX: titleX, s) else { return }
    let (tabID, gap) = found
    if let last = publishedGap, last.tab == tabID, last.gap == gap { return }
    publishedGap = (tabID, gap)
    DispatchQueue.main.async { MainActor.assumeIsolated { PageMarkerSpace.shared.setTitleGap(gap, for: tabID) } }
  }

  /// The gap for a title at `titleX` in the pill, laid out from `s`; nil in a mini-window or out of a window.
  private func titleGap(titleX: CGFloat, _ s: Shown) -> (UUID, ClosedRange<CGFloat>?)? {
    guard !miniWindow, window != nil, let tabID = s.tabID else { return nil }
    let pillMinX = convert(CGPoint.zero, to: nil).x
    // `leftControlsWidth`: one icon's width, the focus indicator's, the summary's, the incognito tag's, and back / forward.
    let controls = CGFloat(1 + (s.focusSymbol != nil ? 1 : 0) + (s.showsSummary ? 1 : 0)) * Self.iconWidth
      + CGFloat([s.canBack, s.canForward].filter { $0 }.count) * Self.navigationWidth
      + (s.isPrivate ? IncognitoTag.width + IncognitoTag.leading : 0) + PageProfileTag.room(s.ownProfile)
    let leading = pillMinX + controls + 5, titleMinX = pillMinX + titleX
    return (tabID, titleMinX > leading ? leading...titleMinX : nil)
  }

  // MARK: Hover and click

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { setHover(event) }
  // Pointer action: none — the hover look
  override func mouseMoved(with event: NSEvent) { setHover(event) }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) {
    pillHoverIntent.setHovering(false)
    guard hoveringPill || hoverZone != nil else { return }
    hoveringPill = false
    hoverZone = nil
    hoverLaidOut()
  }

  private func zone(at point: NSPoint) -> HoverZone? {
    if zones.center.contains(point) { return .center }
    if zones.left.contains(point) { return .left }
    if zones.right.contains(point) { return .right }
    return nil
  }

  private func setHover(_ event: NSEvent) {
    let windowPoint = event.locationInWindow
    let point = convert(windowPoint, from: nil)
    let inside = !ModalHoverGate.covers(self, at: windowPoint) && bounds.contains(point) && rowClip?.contains(point) != false
    let zone = inside ? zone(at: point) : nil
    if !inside {
      pillHoverIntent.setHovering(false)
      guard hoveringPill || hoverZone != nil else { return }
      hoveringPill = false
      hoverZone = nil
      hoverLaidOut()
      return
    }
    if pillHoverIntent.isActive {
      guard !hoveringPill || zone != hoverZone else { return }
      hoveringPill = true
      hoverZone = zone
      hoverLaidOut()
    } else {
      pillHoverIntent.setHovering(true)
    }
  }

  /// A hover change (`hoveringTitle`, `hoveringButtons`) lays the title out on the slow smooth curve while the address
  /// is shown, else on the fast snap: the scheme coming in re-centres the address slowly; the title's 80 → 100 %
  /// quickly; reload comes and goes on the same curve, the pointer coming onto the pill over a button included.
  private func hoverLaidOut() {
    let previous = layoutMotion
    layoutMotion = AnimationPolicy.app(shown.showsURL ? .slowSmooth : .fastSnap)
    needsLayout = true
    layoutSubtreeIfNeeded()
    layoutMotion = previous
  }

  private var pressingTitle = false {
    didSet {
      guard pressingTitle != oldValue else { return }
      pressingTitle ? titlePress.down(titleGroup) : titlePress.up(titleGroup)
      if miniWindow { needsLayout = true }
    }
  }
  /// The press began on the title.
  private var pressBegan = false
  /// A mini-window's press on the title, for the window's drag (`mouseDragged`).
  private var titleDown: NSEvent?
  /// How far (pt) a mini-window's title press moves before it drags the window: past a click's 3–4 pt wobble.
  static let miniWindowDragSlop: CGFloat = 6
  /// The main window's press on the title's zone, while it may still become a drag (as `PageAddressHandleNSView.down`).
  private var pressDown: NSEvent?
  /// The press carried the page off (`DragController.beginAddressDrag`): the drag is the drag controller's now.
  private var carryingPage = false

  /// A mini-window's title takes the first click, so a link's mini-window opened behind drags by its title at once; the
  /// main window's pill doesn't.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { miniWindow }

  /// The page's title is its handle in the main window's bars (`TitlePill.showsAddressHandle`): not a
  /// mini-window's (its title drags the window), not while customizing this bar's buttons, not in Agents.
  private var showsAddressHandle: Bool {
    !miniWindow && !(showsOwnButtons && app.buttonEditing.isEditing) && tab?.workspace?.isAgents != true
  }

  // Pointer action: top-bar-drag
  override func mouseDown(with event: NSEvent) {
    // Only the title takes a click (its zone); the rest of the pill around the controls does nothing.
    pressBegan = zones.center.contains(convert(event.locationInWindow, from: nil))
    pressingTitle = pressBegan
    titleDown = pressBegan && miniWindow ? event : nil
    pressDown = pressBegan && showsAddressHandle ? event : nil
    carryingPage = false
  }

  // Pointer action: top-bar-drag
  override func mouseDragged(with event: NSEvent) {
    guard pressBegan, !carryingPage else { return }
    // A mini-window's title, moved past a click's wobble: the window server drags the window from that mouse-down (as
    // the header's empty strip, `TopBarChromeNSView`), and the let-go edits nothing (as `PageAddressHandleNSView`).
    if let down = titleDown, let window {
      let at = event.locationInWindow, from = down.locationInWindow
      if hypot(at.x - from.x, at.y - from.y) >= Self.miniWindowDragSlop {
        titleDown = nil
        pressBegan = false
        pressingTitle = false
        if !window.styleMask.contains(.fullScreen) { window.performDrag(with: down) }
        return
      }
    }
    // The main window's title is its page's handle (`PageAddressHandleNSView`): past 4 pt a press on the favicon and
    // words (a little past their ends) carries the page to the other pane, one beside them moves the window, as the
    // bar's empty space does.
    if let down = pressDown, let window {
      let dx = event.locationInWindow.x - down.locationInWindow.x, dy = event.locationInWindow.y - down.locationInWindow.y
      guard hypot(dx, dy) >= PageAddressHandleNSView.slop else {
        pressingTitle = zones.center.contains(convert(event.locationInWindow, from: nil))
        return
      }
      pressingTitle = false
      // The favicon and the words, not the workspace crumb before them.
      let start = titleGroup.frame.minX + favicon.frame.minX, end = titleGroup.frame.maxX
      let span = (start - 6)...max(start - 6, end + 6)
      if let tab, span.contains(convert(down.locationInWindow, from: nil).x),
         app.dragController.beginAddressDrag(tab, from: titleFrameInWindow()) {
        carryingPage = true
        return
      }
      pressDown = nil
      pressBegan = false
      window.performDrag(with: down)
      return
    }
    // Dragged off the title it no longer looks held (a release there doesn't edit).
    pressingTitle = zones.center.contains(convert(event.locationInWindow, from: nil))
  }

  // Pointer action: top-bar-drag
  override func mouseUp(with event: NSEvent) {
    let began = pressBegan, carried = carryingPage
    pressBegan = false
    titleDown = nil
    pressDown = nil
    carryingPage = false
    pressingTitle = false
    guard began, !carried, zones.center.contains(convert(event.locationInWindow, from: nil)) else { return }
    editAddress()
  }

  /// The title (favicon and words) in the window, top-left: the carried page's row comes off it.
  private func titleFrameInWindow() -> CGRect? {
    guard let content = window?.contentView else { return nil }
    let r = titleGroup.convert(titleGroup.bounds, to: nil)
    return CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // Gone while held: no let-go comes (`titleClickArea.onDisappear`).
    if window == nil {
      pressBegan = false
      titleDown = nil
      pressDown = nil
      carryingPage = false
      pressingTitle = false
      pillHoverIntent.reset()
      hoveringPill = false
      hoverZone = nil
    }
  }

  override func viewDidHide() {
    super.viewDidHide()
    pillHoverIntent.reset()
    hoveringPill = false
    hoverZone = nil
  }

  /// The title's click: the command bar edits (replaces) this page's address. A look at the address counts towards the
  /// website-name suggestion (`SuggestionSignal.addressChecked`).
  private func editAddress() {
    guard let tab else { return }
    app.commandSystem?.env.recordSuggestionSignal?(.addressChecked, tab.id)
    app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id)))
  }

  override func removeFromSuperview() {
    if translatorTab != nil { translatorPopover?.detach() }
    translatorTab = nil
    super.removeFromSuperview()
  }

  // MARK: The right-click menu and the site's settings (`.contextMenu`, `.popover(isPresented: $showingSitePreferences)`)

  private var sitePopover: DewPopover?
  /// The page and site the popover is about: another page or site closes it (`.onChange(of: tab.url?.host())`, `tab.id`).
  private var sitePopoverFor: (tab: UUID, host: String?)?

  // Pointer action: top-bar-menu
  override func menu(for event: NSEvent) -> NSMenu? {
    guard let tab else { return nil }
    let host = tab.url?.host()
    let app = self.app
    return Menus.menu([
      .button("Copy link" + (side ? " (side)" : "")) { [weak self] in self?.copyLinkNow() },
      .button("Edit link" + (side ? " (side)" : "")) { [weak app] in app?.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id))) },
      .divider,
      .button("Settings for \(host ?? "this website")", enabled: host != nil && app.commandSystem?.sitePreferences != nil) { [weak self] in
        self?.showSitePreferences()
      },
      .divider,
      // Always show top bar: not with the sidebar at the top, where the bar goes with it (`topBarHidesWithSidebar`).
      .menu("Preferences", (app.layout.sidebarPlacement.topBarHidesWithSidebar ? [] as [DewMenuItem] : [
        .button("Always show top bar", checked: !app.preferences.enableAutoHideTopBar) { [weak app] in
          guard let app else { return }
          // Every window follows (`preferenceDidChange`), not just this one.
          app.setBoolPreference(.enableAutoHideTopbar, !app.preferences.enableAutoHideTopBar)
        },
      ]) + [
        .button("Show website address", checked: app.preferences.showURLInTitleBar) { [weak app] in app?.preferences.showURLInTitleBar.toggle() },
      ]),
    ] + (showsOwnButtons ? [.divider, .button("Customize Buttons") { [weak app] in app?.customizeButtons() }] : []))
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
    let content = SitePreferencesView(editor: editor, env: commands.env, app: app, showsWebsiteData: true, tabID: tab.id)
    content.setAccessibilityIdentifier("topbar.sitePreferences")
    ViewAnchors.tag(content, "topbar.sitePreferences")
    let size = CGSize(width: 350, height: content.height(width: 350))
    content.frame = CGRect(origin: .zero, size: size)
    // On the frame's frost (`DewPopoverFallbackFill`), for content with no fill of its own.
    let controller = DewPopoverFallbackFill.controller(content, app: app)
    let popover = DewPopover()
    // the top bar's site settings: a click on its anchor closes it and goes on.
    popover.anchorClickOnlyCloses = false
    popover.behavior = .transient
    // In the window's light or dark, not the page band's (`inWindowAppearance`).
    let dark = app.palette.resolvedColorScheme == .dark
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    popover.appearance = NSAppearance(named: contrast ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
                                      : (dark ? .darkAqua : .aqua))
    content.appearance = popover.appearance
    popover.contentViewController = controller
    popover.contentSize = size
    content.dismiss = { [weak popover] in popover?.close() }
    // The suggestion's card gone: the popover takes the menu's new height (else the rows move up over an empty band).
    content.heightChanged = { [weak popover, weak content] in
      guard let content else { return }
      let size = CGSize(width: 350, height: content.height(width: 350))
      content.frame.size = size
      popover?.contentSize = size
    }
    popover.show(relativeTo: bounds, of: self, preferredEdge: isFlipped ? .maxY : .minY)
    sitePopover = popover
    sitePopoverFor = (tab.id, host)
  }

  /// Another page, or the page on another site: the popover goes.
  private func closeSitePopoverIfMoved() {
    guard let open = sitePopoverFor else { return }
    if sitePopover?.isShown != true || shown.tabID != open.tab || shown.host != open.host {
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
    guard LaunchMeasure.coreImage, struck != faviconStruck, let layer = favicon.layer else { return }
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
      LayerMotion.replace(layer, "filters.colors.inputSaturation", to: struck ? 0.2 : 1, animation: motion)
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
    if struck, motion != nil {
      let work = DispatchWorkItem(block: apply)
      faviconSaturationWork = work
      // A 0.2 s delay inside the policy's animation: at the app's length, and none with animations off (the policy
      // drops the animation, its delay with it).
      DispatchQueue.main.asyncAfter(deadline: .now() + Motion.duration(0.2), execute: work)
    } else {
      apply()
    }
  }

  /// The URL title as last set (nil: the page's title shows).
  private var shownURLTitle: NSAttributedString?

  /// The address with "Show website address", and its width: the scheme only while the pointer is on the title (60 %),
  /// the host (with a port that isn't the scheme's own: `AddressHost`) medium at 80 %, the path at 60 %, the query and
  /// fragment at 62.5 % of that; body, one line. Each part (scheme, host, path, query, fragment) is measured alone and
  /// sized up to the whole pixel, and placed at the sum of those before it, no kerning from one to the next. One string
  /// here, so each part's last letter carries the kern that puts the next where it starts (measured 19 Nov: one run
  /// of text came out 3 pt narrower, its parts drifting).
  private func urlTitle(_ url: URL?, hovering: Bool, scale: CGFloat) -> (NSAttributedString, CGFloat) {
    let regular = DewType.font(13), medium = DewType.font(13, weight: .medium)
    func ink(_ opacity: CGFloat) -> NSColor { NSColor.labelColor.opacity(self.ink?.textOpacity(opacity) ?? opacity) }
    let out = NSMutableAttributedString()
    guard let url, let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      out.append(NSAttributedString(string: url?.absoluteString ?? "", attributes: [.font: regular, .foregroundColor: NSColor.labelColor]))
      return (out, out.size().width)
    }
    var parts: [NSAttributedString] = []
    if hovering, let scheme = comps.scheme { parts.append(NSAttributedString(string: "\(scheme)://", attributes: [.font: regular, .foregroundColor: ink(0.6)])) }
    parts.append(NSAttributedString(string: AddressHost.text(comps), attributes: [.font: medium, .foregroundColor: ink(0.8)]))
    if !comps.path.isEmpty && comps.path != "/" { parts.append(NSAttributedString(string: comps.path, attributes: [.font: regular, .foregroundColor: ink(0.6)])) }
    if let q = comps.query { parts.append(NSAttributedString(string: "?\(q)", attributes: [.font: regular, .foregroundColor: ink(0.6 * 0.625)])) }
    if let f = comps.fragment { parts.append(NSAttributedString(string: "#\(f)", attributes: [.font: regular, .foregroundColor: ink(0.6 * 0.625)])) }
    parts = parts.filter { $0.length > 0 }
    // Each part's words' width rounded up to the pixel (the reference capture's frames are whole: 223 pt here).
    let widths = parts.map { ($0.size().width * scale).rounded(.up) / scale }
    var start: CGFloat = 0
    for (i, part) in parts.enumerated() {
      out.append(part)
      start += widths[i]
      guard i + 1 < parts.count else { break }
      // Where the next part starts in one run of text, and where it should start (on a whole pixel).
      let natural = out.size().width
      let wanted = (start * scale).rounded() / scale
      out.addAttribute(.kern, value: wanted - natural, range: NSRange(location: out.length - 1, length: 1))
    }
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingMiddle
    out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length))
    return (out, widths.reduce(0, +))
  }

  private func copyLinkNow() {
    guard let tab, let url = tab.url else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.absoluteString, forType: .string)
    app.commandSystem?.env.recordSuggestionSignal?(.addressChecked, tab.id)
    app.toasts.post(Toast(title: "Copied link", text: url.host() ?? url.absoluteString, icon: "link", iconColorRole: side ? .accentAlt : .accent))
  }
}

extension TitlePill {
  /// The pill `part` is in, if any.
  static func pill(of part: NSView) -> TitlePill? {
    var next = part.superview
    while let view = next {
      if let pill = view as? TitlePill { return pill }
      next = view.superview
    }
    return nil
  }

  /// VoiceOver's "show menu" on a part of the pill: the pill's menu on the part (every element in the pill has the
  /// action: the favicon, the title, each button).
  static func showMenu(from part: NSView) -> Bool {
    guard let pill = pill(of: part) else { return false }
    return AccessibilityFixes.showContextMenu(of: pill, at: part)
  }
}

/// The pill's title: a static text with the pill's menu.
final class PillTitleLabel: Label {
  override func keepsAccessibilityAction(_ selector: Selector) -> Bool { selector == #selector(accessibilityPerformShowMenu) }
  /// The rest words (`RestScaledWords`, a layer) draw the title while this label is faded out: it's still the title
  /// an assistive app reads (it had left the tree with its fade: no title in the pill to VoiceOver).
  var drawnByRestWords = false
  override func isAccessibilityElement() -> Bool { drawnByRestWords || super.isAccessibilityElement() }
  override func accessibilityPerformShowMenu() -> Bool { TitlePill.showMenu(from: self) }
  override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
    selector == #selector(accessibilityPerformShowMenu) ? TitlePill.pill(of: self) != nil : super.isAccessibilitySelectorAllowed(selector)
  }
}

/// The title's zone in the pill (`titleClickArea`): its tooltip's host and its accessibility element, "Edit address" (a
/// button); clicks go to the pill, which presses the title.
@MainActor
final class PillTitleArea: NSView {
  /// Enabled to an assistive app (`NSView`'s own answer reads as dimmed); it's never disabled.
  override func isAccessibilityEnabled() -> Bool { true }
  var press: (() -> Void)?

  /// The pointing hand over the title (area points; empty: none), as a cursor rect. AppKit sets a cursor rect's cursor
  /// again each time it rebuilds them with the pointer in it: the window becoming key, `MainWindow`'s motion hold
  /// ending at the first real move (`DewApplication.sendEvent`), the page's own cursor rect changing as the pointer
  /// leaves it. The pill's cursor-update area (`Pointer.region`) only sets it as the pointer enters, so the main
  /// window's pill, reached from the page, kept the arrow after such a rebuild. The region stays: the
  /// arrow on the pill's other parts and `Pointer.refresh`. Not in hidden-desktop runs, as `TopBarTrackingNSView` (they
  /// never own the pointer).
  var handRect: CGRect = .zero {
    didSet { if handRect != oldValue { window?.invalidateCursorRects(for: self) } }
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    guard !TestLaunch.isBackground, !handRect.isEmpty else { return }
    addCursorRect(handRect, cursor: .pointingHand)
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel("Edit address")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func accessibilityPerformPress() -> Bool {
    press?()
    return true
  }
  override func accessibilityPerformShowMenu() -> Bool { TitlePill.showMenu(from: self) }
  override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
    selector == #selector(accessibilityPerformShowMenu) ? TitlePill.pill(of: self) != nil : super.isAccessibilitySelectorAllowed(selector)
  }
}

/// Back or forward: `chevron.left` (turned for forward) at 16 pt in the band's icon ink; hovered it grows to 1.2×
/// (`interactiveSpring`), held it shrinks to 0.9 and springs back (0.2 s, damping 0.3). Its clicks, hold and hover come
/// from its surface (`TopBarHistoryButtonNSView`): a click navigates, holding 0.5 s opens the history menu (the release
/// is then swallowed), dragged out it no longer looks held.
@MainActor
final class NavButton: NSView {
  /// Enabled to an assistive app (`NSView`'s own answer reads as dimmed); it's never disabled.
  override func isAccessibilityEnabled() -> Bool { true }
  /// Moved without a new size, its glyph snaps to the pixels again (`PixelSnap` depends on where it is).
  override func setFrameOrigin(_ newOrigin: NSPoint) {
    let moved = newOrigin != frame.origin
    super.setFrameOrigin(newOrigin)
    if moved { needsLayout = true }
  }

  var action: (() -> Void)?
  /// Held 0.5 s: the history menu, from the surface (`HistoryMenu.show`).
  var longPress: ((NSView, NSEvent) -> Void)?
  var ink: ToolbarInk? { didSet { if ink != oldValue { needsLayout = true } } }
  private let forward: Bool
  private let glyph = StillLayer()
  /// The glyph's scaled holder, as big as the button: the hover and held scales (1.2, 0.9) and the scale transition are
  /// about the button's frame's centre, not the pixel-snapped glyph's (scaled about its own centre, the hovered chevron
  /// sat up to 0.1 px off: the back/forward hover and held captures, 33-57 px).
  private let scaleLayer = StillLayer()
  /// The glyph's holder, as big as the button: "Your buttons"' scale while customizing (`EditableButton`'s
  /// `.scaleEffect(ButtonEditing.glyphScale)` on back and forward together), about their pair's centre.
  private let editLayer = StillLayer()
  /// That scale and its sideways shift (toward the pair's centre).
  private var edit = (scale: CGFloat(1), shift: CGFloat(0))
  private let surface = TopBarHistoryButtonNSView()
  private let hoverIntent = HoverIntent(delay: HoverIntentTiming.reaction)
  private var hovering = false
  private var pressing = false
  /// Fading out (`.transition(.scale.combined(with: .opacity))` on removal): no clicks, out of the accessibility tree.
  private var leaving = false
  /// Each appear / disappear: a departure hides it only if nothing came after it.
  private var generation = 0

  /// Shown, or on its way in (not gone, not leaving).
  var isShown: Bool { !isHidden && !leaving }

  init(forward: Bool) {
    self.forward = forward
    super.init(frame: .zero)
    wantsLayer = true
    isHidden = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    scaleLayer.addSublayer(glyph)
    editLayer.addSublayer(scaleLayer)
    layer?.addSublayer(editLayer)
    surface.autoresizingMask = [.width, .height]
    addSubview(surface)
    hoverIntent.onChange = { [weak self] _ in self?.applyScale(pressChanged: false) }
    surface.onHover = { [weak self] inside in
      guard let self else { return }
      self.hovering = inside
      self.hoverIntent.setHovering(inside)
    }
    surface.onPress = { [weak self] pressed in
      guard let self else { return }
      self.pressing = pressed
      self.applyScale(pressChanged: true)
    }
    surface.onClick = { [weak self] in self?.action?() }
    surface.onLongPress = { [weak self] view, event in self?.longPress?(view, event) }
    // The glyph speaks as its symbol, `chevron.left` (turned for forward).
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(SymbolImages.spokenName("chevron.left").name ?? (forward ? "Forward" : "Back"))
    Pointer.button(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func isAccessibilityElement() -> Bool { super.isAccessibilityElement() && !leaving }
  override func hitTest(_ point: NSPoint) -> NSView? { leaving ? nil : super.hitTest(point) }

  override func accessibilityPerformPress() -> Bool {
    action?()
    return true
  }
  override func accessibilityPerformShowMenu() -> Bool { TitlePill.showMenu(from: self) }
  override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
    selector == #selector(accessibilityPerformShowMenu) ? TitlePill.pill(of: self) != nil : super.isAccessibilitySelectorAllowed(selector)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  /// "Your buttons" while customizing: back and forward at `scale` together, about their pair's centre (`shift`: this
  /// one's move toward it). Starting and ending customizing crossfade: the glyph at its old size fades out over the new
  /// one fading in, on `animation`, rather than shrinking. A change of the shift alone (the pair gained or lost one)
  /// moves it on `animation`.
  func setEditScale(_ scale: CGFloat, shift: CGFloat, animation: Animation?) {
    guard scale != edit.scale || shift != edit.shift else { return }
    let crossfade = scale != edit.scale
    edit = (scale, shift)
    let transform = CATransform3DScale(CATransform3DMakeTranslation(shift, 0, 0), scale, scale, 1)
    guard crossfade, let motion = animation.flatMap({ AnimationPolicy.app($0) }), let root = layer, !isHidden else {
      LayerMotion.replace(editLayer, "transform", to: NSValue(caTransform3D: transform), animation: crossfade ? nil : animation)
      if crossfade { LayerMotion.set(editLayer, "opacity", to: 1, animation: nil) }
      return
    }
    // A copy of the glyph as it shows now, fading out over it.
    let shown = editLayer.presentation() ?? editLayer
    let ghost = StillLayer()
    ghost.frame = editLayer.frame
    ghost.transform = shown.transform
    ghost.opacity = shown.opacity
    let scaled = StillLayer()
    scaled.bounds = scaleLayer.bounds
    scaled.position = scaleLayer.position
    scaled.transform = (scaleLayer.presentation() ?? scaleLayer).transform
    let copy = StillLayer()
    copy.contents = glyph.contents
    copy.contentsScale = glyph.contentsScale
    copy.bounds = glyph.bounds
    copy.position = glyph.position
    copy.transform = (glyph.presentation() ?? glyph).transform
    scaled.addSublayer(copy)
    ghost.addSublayer(scaled)
    root.insertSublayer(ghost, above: editLayer)
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak ghost] in
      MainActor.assumeIsolated { ghost?.removeFromSuperlayer() }
    }
    LayerMotion.set(ghost, "opacity", to: 0, animation: motion, gated: false)
    CATransaction.commit()
    LayerMotion.replace(editLayer, "transform", to: NSValue(caTransform3D: transform), animation: nil)
    LayerMotion.set(editLayer, "opacity", to: 0, animation: nil)
    LayerMotion.set(editLayer, "opacity", to: 1, animation: motion, gated: false)
  }

  override func layout() {
    super.layout()
    surface.frame = bounds
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    editLayer.bounds = CGRect(origin: .zero, size: bounds.size)
    editLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
    scaleLayer.bounds = CGRect(origin: .zero, size: bounds.size)
    scaleLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
    CATransaction.commit()
    let color: NSColor = ink?.strong == true ? .labelColor : .secondaryLabelColor
    guard let image = SymbolImages.image("chevron.left", pointSize: Metrics.topBarSymbolSize, color: color, appearance: effectiveAppearance,
                                        scale: window?.backingScaleFactor ?? 2) else { return }
    image.apply(to: glyph)
    // Its bitmap 1:1 on whole pixels (`PixelSnap`).
    PixelSnap.place(glyph, CGRect(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2,
                                      width: image.size.width, height: image.size.height), in: self)
    if forward { glyph.setAffineTransform(CGAffineTransform(rotationAngle: .pi)) }
  }

  override func viewDidHide() {
    super.viewDidHide()
    hovering = false
    hoverIntent.reset()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      hovering = false
      hoverIntent.reset()
    }
  }

  /// `TopBarGlyph`'s two `.animation(value:)`s: a hover change on `interactiveSpring()`; a press on it too, the let-go on
  /// response 0.2, damping 0.3 (hovered or not).
  private func applyScale(pressChanged: Bool) {
    guard !leaving else { return }
    if !pressing, hoverIntent.isActive, hovering {
      guard let window, !isHiddenOrHasHiddenAncestor,
            !ModalHoverGate.covers(self, at: AgentHoverPointer.pointer(in: window)) else {
        hovering = false
        hoverIntent.reset()
        LayerMotion.set(scaleLayer, "transform.scale", to: 1, animation: AnimationPolicy.app(.interactiveSpring()))
        return
      }
    }
    let scale: CGFloat = pressing ? 0.9 : (hoverIntent.isActive && hovering) ? 1.2 : 1
    let animation: Animation = pressChanged && !pressing ? .spring(response: 0.2, dampingFraction: 0.3) : .interactiveSpring()
    LayerMotion.set(scaleLayer, "transform.scale", to: scale, animation: AnimationPolicy.app(animation))
  }

  /// Shown again, under `animation`: from nothing at its centre, scaling up and fading in; at once without one. Under a
  /// still pointer it's hovered, as a tracking surface reports when it comes into its window.
  func appear(animation: Animation?) {
    generation += 1
    leaving = false
    isHidden = false
    hovering = false
    hoverIntent.reset()
    pressing = false
    layoutSubtreeIfNeeded()
    if let animation, let layer {
      layer.opacity = 0
      LayerMotion.set(layer, "opacity", to: 1, animation: animation)
      LayerMotion.set(scaleLayer, "transform.scale", to: 0, animation: nil)
      LayerMotion.set(scaleLayer, "transform.scale", to: 1, animation: animation)
    } else {
      LayerMotion.set(scaleLayer, "transform.scale", to: 1, animation: nil)
      layer?.opacity = 1
    }
    // Deferred, as `TopBarTrackingNSView.viewDidMoveToWindow` does.
    let current = generation
    Task { @MainActor [weak self] in
      guard let self, self.generation == current, self.isShown, let window = self.window else { return }
      let point = self.surface.convert(window.mouseLocationOutsideOfEventStream, from: nil)
      if self.surface.bounds.contains(point) { self.surface.setHovering(true) }
    }
  }

  /// Taken away (nothing to go back or forward to): scaled and faded out under `animation`, else at once. Its hover and
  /// press end here, as a removed surface's would: without that, Back taken away under the pointer came back grown,
  /// with no tooltip.
  func disappear(animation: Animation?) {
    generation += 1
    // Leaving first: the hover's and press's ends below don't spring the glyph back as it goes.
    leaving = animation != nil && layer != nil
    surface.cancelPress()
    surface.setHovering(false)
    pressing = false
    hovering = false
    hoverIntent.reset()
    guard leaving, let animation, let layer else {
      leaving = false
      isHidden = true
      return
    }
    let current = generation
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.generation == current, self.leaving else { return }
        self.leaving = false
        self.isHidden = true
      }
    }
    LayerMotion.set(layer, "opacity", to: 0, animation: animation)
    LayerMotion.set(scaleLayer, "transform.scale", to: 0, animation: animation)
    CATransaction.commit()
  }
}

/// A title pill's icon button: 13 pt bold, the band's icon ink, the accent at 80 % while hovered. A button to
/// accessibility, named by its symbol.
@MainActor
final class PillIconButton: NSView {
  /// Enabled to an assistive app (`NSView`'s own answer reads as dimmed), dimmed only while it is.
  override func isAccessibilityEnabled() -> Bool { isEnabled }
  /// Moved without a new size, its glyph snaps to the pixels again (`PixelSnap` depends on where it is).
  override func setFrameOrigin(_ newOrigin: NSPoint) {
    let moved = newOrigin != frame.origin
    super.setFrameOrigin(newOrigin)
    if moved { needsLayout = true }
  }

  var action: (() -> Void)?
  var symbol: String { didSet { if symbol != oldValue { symbolChanged() } } }
  var ink: ToolbarInk? { didSet { if ink != oldValue { needsLayout = true } } }
  var accent: NSColor = .accentMain { didSet { if accent != oldValue { needsLayout = true } } }
  /// In the accent at rest too (`TitleBarIconButton.highlighted`: the translator).
  var highlighted = false { didSet { if highlighted != oldValue { needsLayout = true } } }
  /// Any icon instead of `symbol` (`TitleBarIconButton.glyph`: one of the person's own commands, or a top-bar built-in
  /// moved here): `IconGlyph(icon:font: .body.bold(), size: isIconLike ? nil : 16, imageCornerRadius: 3)`.
  var icon: IconSpec? { didSet { if icon != oldValue { needsLayout = true } } }
  /// A built-in's own button (reload, copy link): the person's icon for its command at rest (`BarButtons.chosen`), a
  /// symbol in the button's ink, an emoji as `icon` is.
  var chosen = ChosenGlyph() { didSet { if chosen != oldValue { needsLayout = true } } }
  /// Can't run now (one of the person's own whose row is disabled): at half opacity, takes no click.
  var isEnabled = true { didSet { if isEnabled != oldValue { alphaValue = isEnabled ? 1 : 0.5 } } }
  /// "Your buttons" while customizing: the glyph at `ButtonEditing.glyphScale`.
  private(set) var editScale: CGFloat = 1
  /// Its own right-click menu ("Your buttons": Remove Button, Customize Buttons); nil: the pill's.
  var contextMenu: (() -> NSMenu?)?

  func setEditScale(_ scale: CGFloat, animation: Animation?) {
    guard scale != editScale else { return }
    editScale = scale
    LayerMotion.set(glyph, "transform.scale", to: scale, animation: animation)
  }

  // Pointer action: button-right-click
  override func menu(for event: NSEvent) -> NSMenu? { contextMenu?() ?? super.menu(for: event) }
  private let glyph = StillLayer()
  private var tracking: NSTrackingArea?
  private var hovering = false
  /// `PressShrinkButtonStyle()`: held, the glyph shrinks to 85 % and springs back.
  private let press = PressBounce(scale: 0.85)
  /// `.transition(.opacity)`: it fades in and out with its pill's layout.
  private let fade = OpacityTransition()

  /// Shown, or on its way in (not gone, not fading out).
  var isShown: Bool { fade.isShown(self) }

  /// Shown or hidden under `animation` (`.transition(.opacity)`). Gone, it's no longer hovered: shown again, it starts
  /// unhovered.
  func show(_ on: Bool, animation: Animation?) {
    fade.show(self, on, animation: animation) { [weak self] in
      guard let self, self.hovering else { return }
      self.hovering = false
      self.needsLayout = true
    }
  }

  init(symbol: String) {
    self.symbol = symbol
    super.init(frame: .zero)
    wantsLayer = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    symbolChanged()
    Pointer.button(self)
    addGestureRecognizer(TitlebarClickClaim(target: nil, action: nil))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func isAccessibilityElement() -> Bool { super.isAccessibilityElement() && !fade.leaving }
  override func hitTest(_ point: NSPoint) -> NSView? { fade.leaving ? nil : super.hitTest(point) }
  /// A button, not the title bar under it (as `TopBarButton` and the project chip): the first click into a window that
  /// isn't key runs it. Its press is its own (`TitlebarClickClaim`): without that, the title bar's double-click
  /// recognizer kept that first press from it.
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  private func symbolChanged() {
    // The symbol's spoken name ("Link", not AppKit's "link").
    setAccessibilityLabel(SymbolImages.spokenName(symbol).name ?? symbol)
    needsLayout = true
  }

  override func accessibilityPerformPress() -> Bool {
    guard isEnabled else { return false }
    action?()
    return true
  }
  override func accessibilityPerformShowMenu() -> Bool { TitlePill.showMenu(from: self) }
  override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
    selector == #selector(accessibilityPerformShowMenu) ? TitlePill.pill(of: self) != nil : super.isAccessibilitySelectorAllowed(selector)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let color = hovering || highlighted ? Ink.accent(accent, on: ink, appearance: appearance, opacity: 0.8)
      : (ink?.strong == true ? NSColor.labelColor : .secondaryLabelColor)
    let chosenSpec: IconSpec? = { if case .symbol? = chosen.icon { return nil }; return chosen.spec(for: symbol) }()
    // Design exception I1: the person's own icon, an emoji among them: theirs, as a workspace's icon is.
    if let icon = icon ?? chosenSpec {
      let scale = window?.backingScaleFactor ?? 2
      // Bold body, drawn at 13 pt semibold (measured, 19 Nov: bold's ink is 11 % heavier than the reference
      // capture's; semibold's matches to 0.5 %).
      // In the button's ink, as a built-in's symbol below (the accent under the pointer): the person's own buttons look
      // like Dew's beside them (since 2026-12-01; they drew in the primary from 2026-11-19).
      // A glyph at its own size, in no box (so it lands on whole pixels here, centred and snapped below; in a 20 pt box
      // it was drawn half a pixel off inside its own picture); an image in a 16 pt one.
      let box: CGFloat = icon.isIconLike ? 0 : 16
      guard let drawn = IconGlyph.draw(icon, .init(color: color, fontSize: 13, weight: .semibold, size: box,
                                                       height: box, imageCornerRadius: 3),
                                           cache: nil, offline: true, appearance: appearance, scale: scale) else { return }
      drawn.apply(to: glyph)
      glyph.contentsScale = scale
      let size = drawn.frame.size
      PixelSnap.place(glyph, CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                        width: size.width, height: size.height), in: self)
      restScale()
      return
    }
    // `.body.bold()` is 13 pt semibold for a symbol (above).
    let scale = window?.backingScaleFactor ?? 2
    guard let image = SymbolImages.image(chosen.symbolName(for: symbol) ?? symbol, pointSize: 13, weight: .semibold, color: color, appearance: appearance,
                                        scale: scale) else { return }
    image.apply(to: glyph)
    // Centred, on a pixel, its bitmap 1:1 on whole pixels (`PixelSnap`).
    PixelSnap.place(glyph, CGRect(origin: image.origin(centredIn: bounds, scale: scale), size: image.size), in: self)
    restScale()
  }

  /// A press-shrinking button's rest: its label at `.scaleEffect(0.9999)`, a transform on the glyph's own layer about
  /// the label's centre (the button's: its label fills it). Core Animation's filtering of that
  /// transform moves the glyph's edges by a level, as the reference captures have it. Not while held or in the
  /// editor's scale (those transforms are the glyph's then).
  private func restScale() {
    guard editScale == 1, !press.isPressed else { return }
    let k = RestScaledWords.restScale
    let c = CGPoint(x: bounds.midX, y: bounds.midY), p = glyph.position
    glyph.position = CGPoint(x: c.x + k * (p.x - c.x), y: c.y + k * (p.y - c.y))
    glyph.setAffineTransform(CGAffineTransform(scaleX: k, y: k))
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
  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { press.down(self) }
  // Pointer action: none — a button
  override func mouseDragged(with event: NSEvent) { press.dragged(event, in: self) }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    press.up(self)
    if isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }
}

/// ToolbarInk's colour choices on NSColor.
@MainActor
enum Ink {
  /// `accent` at `opacity` on the band where it reaches 3:1 over every point of it, else the band's primary ink.
  static func accent(_ accent: NSColor, on ink: ToolbarInk?, appearance: NSAppearance, opacity: Double = 1) -> NSColor {
    guard let ink, let bandAppearance = NSAppearance(named: ink.isDark ? .darkAqua : .aqua) else { return accent.opacity(opacity) }
    let reads = accent.srgbRGBA(for: bandAppearance).minimumContrast(over: ink.backgrounds, opacity: opacity) >= Contrast.icon
    return reads ? accent.opacity(opacity) : NSColor.labelColor.opacity(opacity)
  }
}

/// The workspace breadcrumb (`TitlePill`'s): its icon (glyphs in a 20 pt box, images 16 pt r4, 13 pt medium), its
/// name (13 pt medium) and "/" (15 pt medium, 1 pt each side), 4 pt apart, in primary at `opacity`; held it shrinks to
/// 95 % and springs back; a click shows the sidebar.
@MainActor
final class Breadcrumb: NSView {
  /// Enabled to an assistive app (`NSView`'s own answer reads as dimmed); it's never disabled.
  override func isAccessibilityEnabled() -> Bool { true }
  /// Moved without a new size, its icon snaps to the pixels again (`PixelSnap`).
  override func setFrameOrigin(_ newOrigin: NSPoint) {
    let moved = newOrigin != frame.origin
    super.setFrameOrigin(newOrigin)
    if moved { needsLayout = true }
  }

  var action: (() -> Void)?
  private let icon = StillLayer()
  private let name = Label(labelWithString: "")
  private let slash = Label(labelWithString: "/")
  private let press = PressBounce(scale: 0.95)
  private var iconBox: CGFloat = 16
  private(set) var naturalWidth: CGFloat = 0
  /// `DEW_RENDER=public`: the name and "/" on layers of their own under the press's rest scale (`RestScaledWords`),
  /// over the labels, which keep their sizes and a cut name.
  private let restWords = RestScaledWords.enabled ? [RestScaledWords(), RestScaledWords()] : []
  private var ink: NSColor = .labelColor
  /// "/" as the breadcrumb draws it (15 pt medium), measured once per Text size.
  private static var slashWidth: CGFloat {
    if let kept = slashWidthKept, kept.scale == DewType.scale { return kept.width }
    let label = Label(labelWithString: "/")
    label.font = DewType.font(15, weight: .medium)
    let width = label.intrinsicContentSize.width
    slashWidthKept = (DewType.scale, width)
    return width
  }
  private static var slashWidthKept: (scale: CGFloat, width: CGFloat)?

  /// Its width with no room for the name: the icon's box, the 4 pt gaps, and "/" with 1 pt each side (as `naturalWidth`).
  static func fixedWidth(icon: WorkspaceIcon) -> CGFloat {
    let box: CGFloat
    if case .symbolOrEmoji = icon { box = 20 } else { box = 16 }
    return box + 4 + 4 + 1 + (slashWidth - 4) + 1
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    // Its width grows and shrinks as it comes and goes with the sidebar (`TitlePill`): what's past it is cut.
    layer?.masksToBounds = true
    icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
    layer?.addSublayer(icon)
    DewType.track(name, 13, weight: .medium)
    name.lineBreakMode = .byTruncatingTail
    name.maximumNumberOfLines = 1
    DewType.track(slash, 15, weight: .medium)
    // A button reads its texts as its name: they're no elements of their own.
    name.setAccessibilityElement(false)
    slash.setAccessibilityElement(false)
    addSubview(name)
    addSubview(slash)
    for words in restWords { layer?.addSublayer(words.layer) }
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    Pointer.button(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  /// The pill lays the title's click area (the whole centre zone) over the breadcrumb, so a click on the workspace name
  /// edits the address; the breadcrumb's own button never gets one. The click falls to the pill.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  /// What it was last drawn for: the top bar lays out on every shell change, and redrawing the icon and setting the
  /// name's colour each time was a share of a toggle's commit (a trace: 2 ms).
  private var drawnFor: String?

  /// The workspace `id` with its icon and title (read by the pill's observation, not here).
  func show(id: UUID, icon workspaceIcon: WorkspaceIcon, glyph: SpecialWorkspaceGlyph?, title: String?, opacity: Double,
            appearance: NSAppearance, scale: CGFloat) {
    let key = "\(id)|\(String(describing: workspaceIcon))|\(glyph?.rawValue ?? "")|\(title ?? "")|\(opacity)|\(appearance.name.rawValue)|\(scale)|\(DewType.scale)"
    guard key != drawnFor else { return }
    drawnFor = key
    let shown = workspaceIcon
    // `WorkspaceIcon.isIconLike`: emoji and symbols in a 20 pt box, images 16 pt.
    if case .symbolOrEmoji = shown { iconBox = 20 } else { iconBox = 16 }
    let ink = NSColor.labelColor.opacity(opacity)
    if let drawn = WorkspaceIconImage.draw(shown, glyph: glyph, color: ink, fontSize: 13, weight: .medium, box: iconBox, imageCornerRadius: 4,
                                          maxGlyphWidth: nil, appearance: appearance, scale: scale) {
      drawn.apply(to: icon)
      icon.contentsScale = scale
      // Its frame unscaled: set under layout's rest scale, the bounds came out 1/0.9999 too big and the star was redrawn
      // off its pixels (breadcrumb-title-hover). Layout scales it again.
      icon.setAffineTransform(.identity)
      icon.frame = drawn.frame
    }
    // (Set only when it's different: setting a label's words lays the window out again.)
    if name.stringValue != title ?? "" { name.stringValue = title ?? "" }
    name.textColor = ink
    slash.textColor = ink
    self.ink = ink
    setAccessibilityLabel(title ?? "")
    nameWords = Self.wordsWidth(name, scale: scale)
    slashWords = Self.wordsWidth(slash, scale: scale)
    naturalWidth = iconBox + 4 + nameWords + 4 + 1 + slashWords + 1
    needsLayout = true
  }

  /// The name's and "/"'s own widths, rounded up to the device pixel. A label's intrinsic width less its 4 pt
  /// of insets rounds up to the point: at 2x the breadcrumb came out up to a point wider (macOS 27: the name a device
  /// pixel left of the reference capture's, the title after it one right).
  private var nameWords: CGFloat = 0
  private var slashWords: CGFloat = 0
  private static func wordsWidth(_ label: NSTextField, scale: CGFloat) -> CGFloat {
    (label.attributedStringValue.size().width * scale).rounded(.up) / scale
  }

  override func layout() {
    super.layout()
    let h = bounds.height
    // Its bitmap 1:1 on whole pixels (`PixelSnap`): centred in its box, it sat half a pixel left.
    let iconSize = icon.bounds.size
    PixelSnap.place(icon, CGRect(x: (iconBox - iconSize.width) / 2, y: (h - iconSize.height) / 2, width: iconSize.width,
                                     height: iconSize.height), in: self)
    let ss = slash.intrinsicContentSize
    let slashX = bounds.width - 1 - slashWords - 2
    slash.frame = CGRect(x: slashX, y: (h - ss.height) / 2, width: ss.width, height: ss.height)
    let ns = name.intrinsicContentSize
    let nameX = iconBox + 4
    // The name's room; when its words fit, the label keeps its whole width (it may reach into the gap by under a point),
    // so a press, which shows the label, never cuts the name short.
    let room = max(0, slashX + 2 - 1 - 4 - nameX + 4)
    let fits = room + 0.001 >= nameWords + 4
    name.frame = CGRect(x: nameX - 2, y: (h - ns.height) / 2, width: fits ? ns.width : min(ns.width, room), height: ns.height)
    // At rest, as the label is drawn inside `pressShrink`: each piece on its own layer, scaled 0.9999 about the label's
    // centre (the whole breadcrumb). Not while held, nor with the name cut short.
    guard restWords.count == 2 else { return }
    let words = !press.isPressed && fits && !name.stringValue.isEmpty
    let k = RestScaledWords.restScale
    let centre = CGPoint(x: bounds.midX, y: bounds.midY)
    if words {
      let p = icon.position
      icon.position = CGPoint(x: centre.x + k * (p.x - centre.x), y: centre.y + k * (p.y - centre.y))
    }
    icon.setAffineTransform(words ? CGAffineTransform(scaleX: k, y: k) : .identity)
    name.alphaValue = words ? 0 : 1
    slash.alphaValue = words ? 0 : 1
    let scale = window?.backingScaleFactor ?? 2
    for (rest, (label, size)) in zip(restWords, [(name, DewType.size(13)), (slash, DewType.size(15))]) {
      rest.layer.isHidden = !words
      guard words else { continue }
      rest.update(label.stringValue, size: size, weight: .medium, color: ink, frame: label.frame.insetBy(dx: 2, dy: 0), centre: centre,
                  appearance: effectiveAppearance, scale: scale)
    }
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { press.down(self) }
  // Pointer action: none — a button
  override func mouseDragged(with event: NSEvent) { press.dragged(event, in: self) }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    press.up(self)
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }

  override func accessibilityPerformPress() -> Bool {
    action?()
    return true
  }
  override func accessibilityPerformShowMenu() -> Bool { TitlePill.showMenu(from: self) }
  override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
    selector == #selector(accessibilityPerformShowMenu) ? TitlePill.pill(of: self) != nil : super.isAccessibilitySelectorAllowed(selector)
  }
}

/// The top bar's "Incognito" tag (`IncognitoTag`): the incognito symbol (12.5 pt, 13 pt wide) and "Incognito" (11.5 pt
/// semibold) 5 pt apart, 7 pt in, 21 pt tall, in `#d9d1ff` on fig at 16 % (r5).
@MainActor
final class IncognitoTag: NSView {
  /// Moved without a new size, its glyph and word snap to the pixels again (`PixelSnap`).
  override func setFrameOrigin(_ newOrigin: NSPoint) {
    let moved = newOrigin != frame.origin
    super.setFrameOrigin(newOrigin)
    if moved { needsLayout = true }
  }

  static let leading: CGFloat = 2
  static let symbolWidth: CGFloat = 13
  static let fontSize: CGFloat = 11.5
  /// `y` (from the tag's top) on a whole pixel, a half one rounding toward the top.
  private static func upward(_ y: CGFloat, scale: CGFloat) -> CGFloat { (y * scale - 0.5).rounded(.up) / scale }

  /// The word's own width (unrounded).
  static var wordWidth: CGFloat { ("Incognito" as NSString).size(withAttributes: [.font: DewType.font(fontSize, weight: .semibold)]).width }
  static var width: CGFloat { 7 + symbolWidth + 5 + ceil(wordWidth) + 7 }
  private let symbol = StillLayer()
  private let label = Label(labelWithString: "Incognito")

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 5
    layer?.cornerCurve = .continuous
    layer?.addSublayer(symbol)
    DewType.track(label, Self.fontSize, weight: .semibold)
    // `.accessibilityElement(children: .combine)`: the tag is one element, its word no text of its own.
    label.setAccessibilityElement(false)
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityLabel("Incognito")
    setAccessibilityIdentifier("topbar.incognitoTag")
  }

  override func accessibilityPerformShowMenu() -> Bool { TitlePill.showMenu(from: self) }
  override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
    selector == #selector(accessibilityPerformShowMenu) ? TitlePill.pill(of: self) != nil : super.isAccessibilitySelectorAllowed(selector)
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
    let scale = window?.backingScaleFactor ?? 2
    // `HStack(spacing: 5)` centred in the tag's frame: 7 pt in plus half of what rounding the word's width up added.
    let start = (bounds.width - (Self.symbolWidth + 5 + Self.wordWidth)) / 2
    if let image = SymbolImages.image(DewSymbol.incognito.rawValue, pointSize: 12.5, color: InkGlass.tagText, appearance: appearance,
                                     scale: window?.backingScaleFactor ?? 2) {
      image.apply(to: symbol)
      // Its bitmap 1:1 on whole pixels (`PixelSnap`), a half pixel going up: the glyph and word sit a pixel higher
      // than a centre rounded down the tag (19 Nov: both measured 0.85 px under the reference
      // capture).
      PixelSnap.place(symbol, CGRect(x: start + (Self.symbolWidth - image.size.width) / 2,
                                         y: Self.upward((bounds.height - image.size.height) / 2, scale: scale),
                                         width: image.size.width, height: image.size.height), in: self)
    }
    let ls = label.intrinsicContentSize
    // The label's 2 pt inset before its word (NSTextField's cell) taken back; on whole pixels, a half going up (above).
    label.frame = PixelSnap.snap(CGRect(x: start + Self.symbolWidth + 5 - 2, y: Self.upward((bounds.height - ls.height) / 2, scale: scale),
                                            width: ls.width, height: ls.height), in: self)
  }
}

/// The top bar's mark for a page on its own profile (Settings › Advanced › Experimental "Per-page profiles"), in the
/// Incognito tag's place and its measure (21 pt tall, r5, 7 pt in), drawn as the top bar's quiet chips are (the branch
/// chip, the title's hover): the primary at 6 % (10 % under the pointer), a 6 pt dot in the profile's own colour
/// (design rule X15) and its name (11.5 pt medium, at most 110 pt, cut at its end) 5 pt apart, in the primary at 75 %
/// (all of it under the pointer). The dot sits on the name's middle (half its x-height up from the baseline,
/// design rule S6). A click, a VoiceOver press or "show menu" lists the page menu's Profile choices under it; held, it
/// presses in to 95 %.
@MainActor
final class PageProfileTag: NSView {
  /// Moved without a new size (the back button showing before it), its dot and name snap to the pixels again
  /// (`PixelSnap`), as the Incognito tag's do.
  override func setFrameOrigin(_ newOrigin: NSPoint) {
    let moved = newOrigin != frame.origin
    super.setFrameOrigin(newOrigin)
    if moved { needsLayout = true }
  }

  struct Shown: Equatable {
    var name: String
    var color: ProfileColor
  }

  static let leading: CGFloat = 2
  static let fontSize: CGFloat = 11.5
  static let dot: CGFloat = 6
  static let nameMax: CGFloat = 110
  private static var font: NSFont { DewType.font(fontSize, weight: .medium) }

  /// The page's own profile when it shows one: the switch on, a profile other than its workspace's.
  static func shown(_ tab: BrowserTab, app: AppState) -> Shown? {
    app.library.shownOwnProfile(of: tab).map { Shown(name: $0.name, color: $0.color) }
  }

  private static func nameWidth(_ name: String) -> CGFloat {
    min(nameMax, ceil((name as NSString).size(withAttributes: [.font: font]).width))
  }
  static func width(_ shown: Shown) -> CGFloat { 7 + dot + 5 + nameWidth(shown.name) + 7 }
  /// Its room in the pill: nothing without one, else its width and the 2 pt before it.
  static func room(_ shown: Shown?) -> CGFloat { shown.map { leading + width($0) } ?? 0 }

  var action: (() -> Void)?
  private var shown: Shown?
  private let dotLayer = StillLayer()
  private let label = Label(labelWithString: "")
  private var tracking: NSTrackingArea?
  private var hovering = false { didSet { if hovering != oldValue { needsLayout = true } } }
  private let press = PressBounce(scale: 0.95)

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 5
    layer?.cornerCurve = .continuous
    dotLayer.cornerRadius = Self.dot / 2
    layer?.addSublayer(dotLayer)
    label.font = Self.font
    label.lineBreakMode = .byTruncatingTail
    label.setAccessibilityElement(false)
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityRole(.popUpButton)
    setAccessibilityIdentifier("topbar.pageProfileTag")
    Pointer.button(self)
    addGestureRecognizer(TitlebarClickClaim(target: nil, action: nil))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  /// A button, not the title bar under it (as `PillIconButton`): the first click into a window that isn't key runs it.
  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  func show(_ shown: Shown) {
    guard shown != self.shown else { return }
    self.shown = shown
    label.stringValue = shown.name
    setAccessibilityLabel("Page profile: \(shown.name)")
    needsLayout = true
  }

  /// The choices under it, as a pop-up button's menu.
  func showMenu(_ items: [DewMenuItem]) {
    guard !items.isEmpty else { return }
    Menus.menu(items).popUp(positioning: nil, at: CGPoint(x: 0, y: bounds.maxY + 4), in: self)
  }

  override func accessibilityPerformPress() -> Bool {
    action?()
    return true
  }
  /// VoiceOver's "show menu": a pop-up button's menu is its own, the Profile choices (as a press), not the pill's.
  override func accessibilityPerformShowMenu() -> Bool {
    action?()
    return action != nil
  }
  override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
    selector == #selector(accessibilityPerformShowMenu) ? action != nil : super.isAccessibilitySelectorAllowed(selector)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    guard let shown else { return }
    let appearance = effectiveAppearance
    let color = WorkspaceSettings.ProfileButton.color(shown.color)
    label.font = Self.font
    label.textColor = NSColor.labelColor.opacity(hovering ? 1 : 0.75)
    let ls = label.intrinsicContentSize
    // The label's 2 pt inset before its words (NSTextField's cell) taken back.
    label.frame = PixelSnap.snap(CGRect(x: 7 + Self.dot + 5 - 2, y: (bounds.height - ls.height) / 2,
                                        width: Self.nameWidth(shown.name) + 4, height: ls.height), in: self)
    let scale = window?.backingScaleFactor ?? 2
    // Design rule S6: the dot's middle on the name's (half its x-height above the baseline), on whole pixels.
    let middle = label.frame.minY + label.firstBaselineOffsetFromTop - Self.font.xHeight / 2
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.backgroundColor = NSColor.labelColor.opacity(hovering ? 0.1 : 0.06).cgColor(in: appearance)
    // Design exception X15: the dot is the profile's own colour, under 3:1 for pale ones; its name sits beside it.
    dotLayer.backgroundColor = color.cgColor(in: appearance)
    dotLayer.frame = CGRect(x: 7, y: Pixel.round(middle - Self.dot / 2, scale: scale), width: Self.dot, height: Self.dot)
    CATransaction.commit()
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
  override func mouseEntered(with event: NSEvent) { hovering = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false }
  override func viewDidHide() {
    super.viewDidHide()
    hovering = false
  }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { press.down(self) }
  // Pointer action: none — a button
  override func mouseDragged(with event: NSEvent) { press.dragged(event, in: self) }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    press.up(self)
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }
}

extension DewToolTip {
  /// The width fit's words (TopBarView.swift's `DewToolTip.pageWidthFitTitle`): its tooltip, its name and hint, in the
  /// title bar and on Peek's button.
  static func pageWidthFitTitle(_ factor: Double) -> String {
    let percent = factor.formatted(.percent.precision(.fractionLength(0...2)))
    return "Page fitted to \(percent). Click for Actual Size."
  }
}
