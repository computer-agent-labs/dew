import AppKit
import CoreImage
import DewCore

/// A page's title pill: back, forward and reload at its left, then the title's plate: the favicon and title centered in
/// the plate while there's room, the focus indicator after it, and at the plate's end the local project's button and
/// copy link; then the page's other buttons. A click on the title edits the address ("Replace current page" in its
/// tooltip); holding back or forward 0.5 s opens the history menu (`HistoryMenu`).
///
/// The title: 13 pt medium, secondary (primary hovered), the whole title at 80 % again on the band unless its ink
/// is strong (`ToolbarInk.textOpacity`). Buttons: 28 × 28 plates 4 pt apart, the band's icon ink.
///
/// Its hover is the title's plate: from the left-hand controls (reload's right edge) through copy link's end, in the main
/// window and a mini-window alike. The title's zone (`HoverZone.center`, the plate up to its buttons) lights the title
/// and shows the address's scheme, its tooltip, the pointing hand and the fill, and takes the click; over the plate's
/// buttons (`HoverZone.right`) the fill stays and they take their own clicks.
///
/// A mini-window's pill is the main window's: the same buttons, plates, centered title and zone. While the sidebar is
/// hidden by choice (and always in a mini-window's pill), the workspace leads the title.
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
  let sidebarNavigation = FlippedSegment()
  weak var sidebarAgent: TopBarButton?
  private let mirrorsFocus: Bool
  var inSidebar = false { didSet { if inSidebar != oldValue { refresh() } } }
  /// Laid out with no page (the address in the sidebar in an empty workspace; not the split screen's mirror of the
  /// focused page): Back, Forward and Reload dimmed, and a click on the address starts a New Page.
  private var keepsEmptyRow: Bool { inSidebar && tab == nil && !mirrorsFocus }

  var tab: BrowserTab? {
    didSet {
      guard tab !== oldValue else { return }
      if tab == nil {
        pillHoverIntent.reset()
        hoveringPill = false
        hoverZone = nil
      }
      favicon.tab = tab; summary?.tab = tab; project.tab = tab; observe()
      // In the sidebar the row stays with no page (`keepsEmptyRow`): laid out again as it empties or fills.
      if inSidebar, (tab == nil) != (oldValue == nil) { needsLayout = true }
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
  /// The title's mask while the Incognito tag shows its word over it (`coverTitle`): the title from the tag's end on.
  private let titleCover = CALayer()
  /// `PageProfileTag`, on a page on its own profile (never a private one: those take no page profile).
  private let profileTag = PageProfileTag()
  /// `PageProfileTag.connection`: "Not secure" on a page that isn't; a click shows its site's settings, Connection on top.
  private let connectionTag = PageProfileTag()
  /// The focus indicator's box, for its tooltip ("Currently typing" / "Currently on a video" / "Currently focused").
  private let focusHost = ClickThroughView()
  private lazy var translatorPopover = AppExtras.topBar?.translatorPopover(app: app)
  /// The page the translator's popover is attached for (nil: detached).
  private weak var translatorTab: BrowserTab?
  /// "<icon> Work /" before the title while the sidebar is hidden by choice (always in a mini-window's pill): a click
  /// shows the sidebar.
  private let breadcrumb = Breadcrumb()
  /// The workspace breadcrumb may show (the main row's; never the side page's).
  var showsWorkspace = true { didSet { if showsWorkspace != oldValue { refresh() } } }
  /// A mini-window's pill (`MiniWindowHeaderView`): the main window's, with the breadcrumb always (with `showsWorkspace`)
  /// and no focus indicator; its controls' ids start `miniWindow.`.
  var miniWindow = false { didSet { if miniWindow != oldValue { refresh() } } }
  /// Whether this pill hosts the workspace's pinned extensions + puzzle (`mainPill` in single pane, `sidePill` in split).
  var hostsExtensions: Bool { didSet { if hostsExtensions != oldValue { refresh() } } }
  /// In split screen, `TopBar` may host main overflow / puzzle on the side band when main card width cannot fit them.
  var externalHostsOverflow = false { didSet { if externalHostsOverflow != oldValue { needsLayout = true } } }
  /// The top bar's right-hand buttons that folded while they sit right after this row (the side page's in split screen,
  /// the page's with one page): they draw no "…" of their own, so a row shows one. This row's "…" shows for them too, and
  /// lists them after its own.
  var barFolded: [ButtonLayout.Item] = [] {
    didSet {
      guard barFolded != oldValue else { return }
      overflowList?.joinedAfter = barJoined
      needsLayout = true
    }
  }

  /// The room the top bar's buttons in `barFolded` left beside the row. The row folds its pinned extensions, project
  /// button and own buttons as if they were still there (`chosenStep`), so the room only widens the title: nothing the row
  /// folded comes back as they fold in (design rule M14).
  var barFoldedRoom: CGFloat = 0 { didSet { if barFoldedRoom != oldValue { needsLayout = true } } }

  private var barJoined: ButtonOverflowList.Joined? { barFolded.isEmpty ? nil : .init(place: .topBar, items: barFolded) }
  /// Called when the overflow popover opens or closes so an externally hosted overflow button tracks `isOpen`.
  var onOverflowOpenChange: ((Bool) -> Void)?
  private var extraOverflowRows: [ButtonOverflowList.ExtraRow] = []
  private var trailingGapRange: ClosedRange<CGFloat>?
  private let hoverFill = StillShapeLayer()
  /// In the sidebar, the address field's light: the emboss's (`Emboss.lightImage`, liquid glass's light redrawn), the
  /// theme's on the field, along its top and, as Apple's glass lights a field, along its bottom at 70 % (its band alone);
  /// no shadow (the field lies in the glass, it isn't raised).
  private let fieldLight = Emboss()
  /// The address field's light along its bottom, a share of its top's (Apple's field on the iPhone: about 0.7).
  static let fieldBottomLight = 0.7
  /// The mini-window's Done hovered: the title struck through (primary at 70 %).
  var strikethrough = false { didSet { if strikethrough != oldValue { needsLayout = true } } }
  private let strike = Strikethrough()
  /// The pointer has dwelled on the pill (the URL expands).
  private var hoveringPill = false { didSet { if hoveringPill != oldValue { minimumMayHaveChanged() } } }
  /// TitlePill's `hoveringTitle`: which of its zones has the pointer once hover settles.
  private var hoverZone: HoverZone?
  /// Short hover-intent wait so sweeping up to the menu bar or across the top bar doesn't flash the title's hover fill.
  private let pillHoverIntent = HoverIntent(delay: HoverIntentTiming.reaction)
  /// Whether the pointer is currently over the clickable title/URL zone (for hover-reset E2E tests).
  var isTitleHovered: Bool { hoverZone == .center }
  /// Whether the title's plate is lit: the pointer on the title or on the plate's buttons (E2E tests).
  var isPlateLit: Bool { hoverZone == .center || hoverZone == .right }
  /// The zones as last laid out (pill points): `center` the title's, `right` the plate's buttons (the local project's,
  /// copy link).
  private var zones: (center: CGRect, right: CGRect) = (.zero, .zero)
  /// The title's plate as last laid out: the title's zone and its buttons (pill points).
  private var plateRect: CGRect = .zero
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
  /// What its last layout kept off the left and right of the title (`layout`'s `leftMin` and `rightMin`).
  private(set) var laidMins: (left: CGFloat, right: CGFloat)?
  /// The project button's width in that layout (in `laidMins.right`; 0 folded or without one).
  private(set) var laidProjectWidth: CGFloat = 0
  /// Under E2E, what its last layout showed (design rule M14 folds it away one way): Back, Forward and leading Reload,
  /// its buttons (not the "…" or a space), each pinned extension inline (by place), the puzzle, the tags, the address
  /// and Summarize, and the project button (its icon, and its label when whole). A narrower row never shows one more.
  private(set) var laidShown: Set<String> = []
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
  /// the layout's curve even on its first arrival (a page's own button coming in); only the pill's own first layout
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

  enum HoverZone { case center, right }

  static let iconWidth: CGFloat = 24
  static let unifiedNavGap: CGFloat = 12
  /// What the identity tags (Incognito, the page's own profile) add after the plate's gap that follows the last of them:
  /// the title starts `unifiedNavGap` after them, as it does after reload, rather than a plate's gap (the favicon sat
  /// 4 pt from the tag, left-aligned or pushed in).
  static let identityTitleExtra: CGFloat = unifiedNavGap - Metrics.topBarPlateGap
  /// In the sidebar's address field the identity tag comes first, at the field's own inset (`addressInset`, 12 pt: where
  /// the favicon starts without one, and the extensions glyph opposite), and the title 8 pt after it (between related
  /// items, design rule S1).
  static let sidebarTagGap: CGFloat = 8
  /// The Summarize button is off for now (`TitlePill.summaryButtonShown`): back and forward take its place.
  static let summaryButtonShown = false

  /// Whether `.reload` sits in its default leading slot (present in `.titleBar` and not relocated after `.copyLink`).
  static func isReloadLeading(_ items: [ButtonLayout.Item]) -> Bool {
    guard let reloadIdx = items.firstIndex(of: .builtIn(.reload)) else { return false }
    guard let copyIdx = items.firstIndex(of: .builtIn(.copyLink)) else { return reloadIdx == 0 || (reloadIdx == 1 && items.first == .builtIn(.backForward)) }
    return reloadIdx < copyIdx
  }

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
    /// A chat, no web page: its row is its name and the window's buttons. Nothing that acts on a page (`dropPageButtons`),
    /// and the name isn't an address to edit.
    var isChat = false
    var url: URL?
    var host: String?
    /// `app.runtime.canGoBack(tab)` (back to its opener too).
    var canBack = false
    /// The page's own `canGoBack` (its change moves the pill on a spring).
    var pageCanGoBack = false
    var canForward = false
    /// The focus indicator's symbol ("text.cursor" while typing, "play.rectangle" while a video has the plain keys,
    /// else the pane's), nil without one: a script moving the focus between fields, or on and off one in a pill with no
    /// indicator, lays nothing out.
    var focusSymbol: String?
    var showsSummary = false
    var isPrivate = false
    /// The page's own profile, not its workspace's (`PageProfileTag`): nil on one that follows its workspace.
    var ownProfile: PageProfileTag.Shown?
    /// "Not secure" on a page that isn't (`PageProfileTag.connection`): nil on a secure one.
    var connection: PageProfileTag.Shown?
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
    var accentIcon: NSColor = .accentMain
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

  init(app: AppState, side: Bool, mirrorsFocus: Bool = false) {
    self.mirrorsFocus = mirrorsFocus
    self.app = app
    self.side = side
    self.hostsExtensions = !side
    favicon = Favicon(app: app)
    // The tab shown: an agent thread's icon in the label's color (`TabFaviconView(tab:lit: true)`).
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
    layer?.insertSublayer(fieldLight.light, at: 0)
    breadcrumb.action = { [weak app] in
      guard let app else { return }
      withAppAnimation(.fastSnap) { app.layout.showLeftPanel = true }
    }
    incognitoTag.onExpand = { [weak self] in self?.incognitoTagExpanded() }
    project.isHidden = true
    for view in ([titleGroup, titleArea, back, forward, reload, copyLink, summary, translator, widthFit, pip, passwords, project, incognitoTag,
                  profileTag, connectionTag, focusHost] as [NSView?]).compactMap({ $0 }) {
      addSubview(view)
    }
    // `app.togglePictureInPicture(of:)`: from a page's full screen it waits for the page to leave it first.
    pip.action = { [weak self] in if let self, let tab = self.tab { self.app.togglePictureInPicture(of: tab) } }
    passwords.action = { [weak self] in if let self, let tab = self.tab { self.app.passwords?.keyButtonAction(tabID: tab.id) } }
    profileTag.action = { [weak self] in
      guard let self, let tab = self.tab else { return }
      self.profileTag.showMenu(TabRowMenu.profileChoices(for: tab, app: self.app))
    }
    connectionTag.action = { [weak self] in self?.showSitePreferences(from: self?.connectionTag) }
    connectionTag.setAccessibilityIdentifier("topbar.connectionTag")
    ViewAnchors.tag(connectionTag, "topbar.connectionTag")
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
  /// Folded into the "…", a built-in's guide anchor is on the "…" (the top bar's too, when they're listed here).
  private func tagOverflowAnchors(_ anchors: [String]) {
    guard anchors != overflowAnchors, let overflow = ownViews[.overflow] else { return }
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

  private func layoutYourButtons(_ s: Shown, fold: ButtonFold?, height: CGFloat) {
    guard showsOwnButtons else { return }
    let shownNav = [back, forward].filter { !$0.isHidden && $0.isShown }
    let nav = shownNav.map(\.frame)
    // Back and forward a little smaller while customizing, as one (`.scaleEffect` on their pair, about its center).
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
      // Customizing ended with back and forward still here: their − goes on the change's curve (scaled to its center and
      // faded, as the right-hand buttons' do), not at once.
      decors[.builtIn(.backForward)]?.update(editing: false, dragged: false, visible: s.hasBackForward && !nav.isEmpty, frame: .zero,
                                             in: self, motion: layoutMotion)
    }
    YourButtons.outline(editOutline, in: bounds, shown: s.editing, appearance: effectiveAppearance, motion: layoutMotion)
    if s.editing != registeredBar || s.editing {
      registeredBar = s.editing
      app.buttonEditing.setBarProbe(self, present: s.editing, for: .titleBar)
    }
    tagOverflowAnchors(ButtonLayout.anchorIDs((fold?.folded ?? []) + barFolded))
    overflowList?.extraRows = extraOverflowRows
    overflowList?.items = fold?.folded ?? []
    overflowList?.project = laidProject == .folded ? tab : nil
    if fold?.folded.isEmpty != false, laidProject != .folded, extraOverflowRows.isEmpty, barFolded.isEmpty { overflowPopover?.close() }
  }

  /// Its "…" lists a folded project: not a side pill's whose project the side card's row decides (it's in that row's).
  private var listsProject: Bool { showsOwnButtons || projectFold == nil }

  /// The "…"'s list of the folded buttons (`ButtonOverflowList` in `.dewPopover(arrowEdge: .bottom)`).
  private func toggleOverflow() {
    guard let anchor = ownViews[.overflow] else { return }
    toggleOverflow(from: anchor)
  }

  /// Opens or closes this pill's overflow list anchored to `anchor` (used both by the pill's own "…" and by `TopBar`'s
  /// side-band slot in extreme-narrow split windows so actions still target this pane's page).
  func toggleOverflow(from anchor: NSView) {
    if let popover = overflowPopover, popover.isShown {
      popover.close()
      return
    }
    overflowAnchor = anchor
    let list = ButtonOverflowList(app: app, place: .titleBar, items: laidFold?.folded ?? [])
    list.extraRows = extraOverflowRows
    list.joinedAfter = barJoined
    list.project = laidProject == .folded && listsProject ? tab : nil
    if showsPageCommands { list.page = tab?.id }
    list.openProject = { [weak self, weak anchor] in if let self, let anchor { self.openProjectCard(from: anchor) } }
    overflowList = list
    overflowPopover = list.present(from: anchor) { [weak self] in
      self?.overflowList = nil
      self?.onOverflowOpenChange?(false)
      self?.needsLayout = true
    }
    onOverflowOpenChange?(true)
    needsLayout = true
  }

  var isOverflowOpen: Bool { overflowPopover?.isShown == true }
  /// What this pill's "…" last opened from: its own, or the top bar's side-band slot.
  private weak var overflowAnchor: NSView?
  /// The puzzle's list opened from the "…" ("Extensions", while the row is too narrow for the puzzle).
  private var extensionsList: DewPopover?
  /// The row folds the extensions into its "…" (as last laid out): the "…" stands for the puzzle as the place an
  /// extension's popup hangs from (`ExtensionsSystem.popupAnchor`), so one opened from its Extensions row hangs from the
  /// "…" that was clicked. The hidden puzzle and icons report nothing meanwhile.
  private var foldsExtensionsNow = false
  private let foldOwner = UUID()
  private var reportedFold: CGRect?

  /// The "…"'s frame in its window's content (top left), as the puzzle reports its own: while the row folds the
  /// extensions, it's shown, and this is the active window on the workspace in front; else nothing of this pill's. The
  /// top bar hiding as a whole (or a Peek's cover) keeps it, as it keeps a shown puzzle's.
  private func reportFoldAnchor() {
    guard let system = app.extensions else { return }
    if foldsExtensionsNow, let dots = ownViews[.overflow], !dots.isHidden, !isHidden, let content = dots.window?.contentView,
       app.isActiveWindow, shown.extensionWorkspace == system.currentWorkspaceID {
      let r = dots.convert(dots.bounds, to: nil)
      let frame = CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height)
      guard frame != reportedFold else { return }
      reportedFold = frame
      system.reportPuzzleFrame(frame, owner: foldOwner)
    } else if reportedFold != nil {
      reportedFold = nil
      system.reportPuzzleFrame(nil, owner: foldOwner)
    }
  }

  /// The workspace's extensions, the puzzle's list, from where this pill's "…" opened (the "…" closes as its row runs).
  private func showExtensionsList() {
    guard let ws = shown.extensionWorkspace, let system = app.extensions,
          let anchor = overflowAnchor ?? ownViews[.overflow], anchor.window != nil else { return }
    extensionsList?.close()
    extensionsList = ExtensionPillOverflowList.present(app: app, system: system, workspaceID: ws, from: anchor, delegate: nil).0
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  // Fading out with its row: nothing in it takes the pointer, and it's out of the accessibility tree.
  override func hitTest(_ point: NSPoint) -> NSView? {
    if rowFade.leaving { return nil }
    // Cut off by its row: nothing there takes the pointer.
    let local = superview.map { convert(point, from: $0) } ?? point
    if let clip = rowClip, !clip.contains(local) { return nil }
    let hit = super.hitTest(point)
    // The band's space outside the controls and the title's zone passes through to `TopBarChromeNSView` underneath, so
    // dragging the window by the empty bar and double-click zoom keep working. The title (its favicon and words) takes
    // its press as the pill: in a mini-window the pill's first click and its drag are the window's (`acceptsFirstMouse`,
    // `mouseDragged`), not the label's. The workspace breadcrumb takes no press of its own (`Breadcrumb.hitTest`): the
    // title's click area lies over it.
    if hit === self { return plateRect.contains(local) ? self : nil }
    if let hit, hit.isDescendant(of: titleGroup), !hit.isDescendant(of: breadcrumb) { return self }
    return hit
  }
  /// In this order: the workspace breadcrumb, the favicon and the title, then back, forward, Summarize, the Incognito
  /// tag, the title's "Edit address" and the right-hand buttons, each with its own id inside the pill's group
  /// (`topbar.titleBar`).
  override func accessibilityChildren() -> [Any]? {
    guard !rowFade.leaving else { return [] }
    let order = ([breadcrumb, favicon, title, back, forward, summary, incognitoTag, profileTag, connectionTag, titleArea] as [NSView?]).compactMap { $0 }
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
      // moves the pill's insides (the title re-centering) on that spring, and back / forward scale and fade.
      if self.shown.pageCanGoBack != self.laidCanGoBack {
        self.laidCanGoBack = self.shown.pageCanGoBack
        self.layoutMotion = AnimationPolicy.app(.interactiveSpring())
      } else if self.shown.editing != wasEditing {
        // Customizing starting or ending (`customizeButtons`' and `done`'s `withAppAnimation(.fastSnap)`): the buttons'
        // glyphs shrink or grow, the −s and the outline come and go, on that curve, whichever of the bar's observations
        // hears it first. That curve already plays at the app's length (design rule M1: the factor applies once).
        self.layoutMotion = AnimationPolicy.app.enabled ? animation ?? AnimationPolicy.app(.fastSnap) : nil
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
    // Whether it has the pinned extensions is the top bar's call alone (`hostsExtensions`, set in its layout with the
    // shell's move): a side pill losing its page as split screen closes keeps them until its card's edge has wiped them.
    if hostsExtensions, !miniWindow, let extensions = app.extensions, let ws = app.currentWorkspace {
      s.extensionWorkspace = ws.id
      s.extensionPlaces = extensions.pillLayout(in: ws.id).places
    }
    // The bar's buttons are the person's layout, page or not: the sidebar's address keeps them with no page
    // (`keepsEmptyRow`), dimmed where they act on one.
    readButtons(into: &s)
    guard let tab else { return s }
    let live = tab.liveState
    s.tabID = tab.id
    // A dev template's title is drawn as its project's (`drawnTitle`; only drawn, never sent).
    s.title = tab.drawnTitle ?? ""
    if tab.dewPage == .agentThread {
      let thread = app.library.chat(shownBy: tab)
      s.threadAgentName = thread?.agentName
      // An Activity entry: named as its row names it (`AgentHub.activityName`).
      if let thread, let name = AgentHub.activityName(thread, library: app.library) {
        s.title = AgentThread.displayTitle(agentName: thread.agentName, title: name)
      }
      dropPageButtons(from: &s)
    }
    s.url = tab.url
    s.host = tab.url?.host()
    s.canBack = !s.isChat && app.runtime.canGoBack(tab)
    s.pageCanGoBack = !s.isChat && live.canGoBack
    s.canForward = !s.isChat && live.canGoForward
    // The focused page's pill only (split screen has one per pane): its pane, or "Currently typing". The page's focus is
    // read only here, and only with the indicator on (`showsTypingIndicator` first): a pill that can't show it (a
    // mini-window's, the other pane's) isn't told of every focus change a page's scripts make.
    if !miniWindow, let ws = tab.workspace, ws.liveState.focusedOn != .app, (ws.liveState.focusedOn == .secondary) == side {
      let typing = app.showsTypingIndicator && live.displaysEditableFocused
      // A video the person clicked has the plain keys (`TabLiveState.videoHasKeys`): "Currently on a video".
      let video = !typing && app.showsTypingIndicator && live.videoHasKeys
      if app.splitScreenShowsSideTab || typing || video {
        s.focusSymbol = typing ? "text.cursor" : video ? "play.rectangle"
          : (side ? "rectangle.righthalf.inset.fill" : "rectangle.lefthalf.inset.fill")
      }
    }
    s.isPrivate = app.runtime.isPrivate(tab)
    s.ownProfile = PageProfileTag.shown(tab, app: app)
    s.connection = PageProfileTag.connection(tab, app: app)
    s.addressDragged = !miniWindow && app.sidebar.addressDragTabID == tab.id
    // TitlePill's `showsSummaryButton`: off for now (`TitlePill.summaryButtonShown`); else not in
    // a mini-window, not on a private page (its incognito tag's place); a report, or a page with summaries on.
    s.showsSummary = Self.summaryButtonShown && !miniWindow && !s.isPrivate
      && (live.pageReport != nil || (!tab.isNativePage && app.backend?.ai.isOn(.summaries) != false))
    // Translate's button: the page is in neither the Mac's language nor the one it would be translated into
    // (`TopBarExtras.showsTranslator`).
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
    s.accentIcon = side ? app.palette.accentAltIcon : app.palette.accentIcon
    s.showsURL = !s.isChat
      && (inSidebar || app.preferences.showURLInTitleBar || (!miniWindow && app.sidebarAddressSelected && (!side || app.showsSidebarAddress)))
    // `showsWorkspace, miniWindow || (leftPanelFloatingEnabled && focusModeCache != true)`: not because focus mode floated
    // a docked sidebar.
    if showsWorkspace, !side, miniWindow || (app.layout.leftPanelFloatingEnabled && app.focus.focusModeCache != true), let ws = tab.workspace {
      s.crumb = Shown.Crumb(id: ws.id, icon: ws.workspaceIcon, glyph: SpecialWorkspaceGlyph.glyph(for: ws), title: ws.title)
    }
    return s
  }

  /// A chat's row: without Back, Forward, Reload, Copy link, the extensions and the person's own page commands, which
  /// have no page to act on. In the sidebar the navigation keeps its place above the field, dimmed, so nothing there moves
  /// from a page to a chat. Customizing shows them all.
  private func dropPageButtons(from s: inout Shown) {
    guard !miniWindow, !s.editing else { return }
    s.isChat = true
    s.extensionPlaces = 0
    guard !inSidebar else { return }
    let library = app.library
    func stays(_ item: ButtonLayout.Item) -> Bool {
      switch item {
      case .builtIn(.backForward), .builtIn(.reload), .builtIn(.copyLink): return false
      case .command(let id): return !PageCommands.acts(id, library: library)
      default: return true
      }
    }
    s.hasBackForward = false
    s.titleBarItems.removeAll { !stays($0) }
    s.foldable = ButtonLayout.spacedOut(s.foldable.filter(stays))
  }

  /// The bar's buttons as the person laid them out (`ButtonLayout`), and the ones they added that show now: read from
  /// the app alone, so the same with no page.
  private func readButtons(into s: inout Shown) {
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

    /// Inside the title's plate, at its end: the local project's button and copy link. Every other right-hand button
    /// sits after the plate.
    var inPlate: Bool { self == .project || self == .copyLink }

    /// The button that shows `item` in the row (`item`'s inverse); nil for one that has none.
    init?(item: ButtonLayout.Item) {
      switch item {
      case .builtIn(.reload): self = .reload
      case .builtIn(.copyLink): self = .copyLink
      case .builtIn(.backForward): return nil
      case .builtIn(let b): self = .other(b)
      case .command(let id): self = .command(id)
      case .space(let n): self = .space(n)
      case .unknown: return nil
      }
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
  }

  /// The project button's label on a local page (`TitlePill.projectLabel`), nil when it shows none.
  static func projectLabel(tab: BrowserTab, app: AppState) -> LocalProjectChipLabel? {
    app.localProjects.state(for: tab.url).flatMap { LocalProjectChipLabel.make($0.state, run: app.localProjects.servers.run(for: $0.state)) }
  }

  /// A button's room: the project's from its label, the extensions cluster's (`ExtensionPillCluster.width(places:)`),
  /// or 28 pt plates.
  private func width(of button: PillButton, _ s: Shown, project: ProjectFold = .whole, extensionPlaces: Int? = nil) -> CGFloat {
    if button == .project, let label = s.project {
      return LocalProjectButtonMetrics.width(project == .icon ? label.iconOnly : label, errors: s.projectErrors)
    }
    if button == .extensions { return ExtensionPillCluster.width(places: extensionPlaces ?? s.extensionPlaces) }
    return button.isSpace ? 16 : Metrics.topBarButtonMaxWidth
  }

  private func totalWidth(of buttons: [PillButton], _ s: Shown, project: ProjectFold = .whole, extensionPlaces: Int? = nil) -> CGFloat {
    guard !buttons.isEmpty else { return 0 }
    let gap = Metrics.topBarPlateGap
    var sum: CGFloat = 0
    for (idx, btn) in buttons.enumerated() {
      if idx > 0 {
        sum += btn == .extensions ? TopBar.groupGap : gap
      }
      sum += width(of: btn, s, project: project, extensionPlaces: extensionPlaces)
    }
    return sum
  }

  /// The icons the workspace's pinned extensions take in the main row's pill (`TitlePill.extensionPlaceCount`).
  static func extensionPlaceCount(_ app: AppState) -> Int {
    guard let extensions = app.extensions, let ws = app.currentWorkspace else { return 0 }
    return extensions.pillLayout(in: ws.id).places
  }

  /// Whether the workspace's extension puzzle shows (installed list non-empty).
  static func hasExtensionPuzzle(_ app: AppState) -> Bool {
    guard let extensions = app.extensions, app.currentWorkspace != nil else { return false }
    return !extensions.model.shown.isEmpty
  }

  /// The title bar's buttons the main pill may fold, in the layout's order (`TitlePill.foldable`): copy link, the
  /// person's own while they run, the top bar's built-ins moved here while they apply. Not reload, which keeps its place
  /// beside back and forward (or where it was moved to) and gives way by its own steps.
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
  /// the top bar's `MainRowMinimum`): steady nav slots, identity tags, title minimum, situational buttons, overflow,
  /// and ONLY the 28 pt extension puzzle (not inline pins) so pins fold into the puzzle before `rightCluster` folds.
  static func rowMinimum(tab: BrowserTab, app: AppState) -> CGFloat {
    let layout = app.preferences.buttonLayout
    let plate = Metrics.topBarButtonMaxWidth
    let gap = Metrics.topBarPlateGap
    // A chat's row has none of a page's buttons (`dropPageButtons`): its icon and a few letters of its name, cut before
    // the right-hand buttons fold.
    if tab.dewPage == .agentThread, !app.buttonEditing.isEditing { return 15 + 4 + 64 + 8 }
    let hasBackForward = layout.contains(.backForward)
    let reloadLeading = isReloadLeading(layout.titleBar)
    let navCount = (hasBackForward ? 2 : 0) + (reloadLeading ? 1 : 0)
    let navWidth = navCount > 0 ? CGFloat(navCount) * plate + CGFloat(navCount - 1) * gap + unifiedNavGap : 0
    let live = tab.liveState
    var focus = false
    if let ws = tab.workspace, ws.liveState.focusedOn != .app, ws.liveState.focusedOn != .secondary {
      focus = app.splitScreenShowsSideTab || (app.showsTypingIndicator && (live.displaysEditableFocused || live.videoHasKeys))
    }
    let isPrivate = app.runtime.isPrivate(tab)
    let summary = summaryButtonShown && !isPrivate && (live.pageReport != nil || (!tab.isNativePage && app.backend?.ai.isOn(.summaries) != false))
    let left = navWidth
      + (summary ? plate + gap : 0)
      + (isPrivate ? IncognitoTag.width + IncognitoTag.leading + gap : 0)
      + (PageProfileTag.shown(tab, app: app) != nil ? PageProfileTag.room(PageProfileTag.shown(tab, app: app)) + gap : 0)
      + (PageProfileTag.connection(tab, app: app) != nil ? PageProfileTag.room(PageProfileTag.connection(tab, app: app)) + gap : 0)
      + (isPrivate || PageProfileTag.shown(tab, app: app) != nil || PageProfileTag.connection(tab, app: app) != nil ? identityTitleExtra : 0)
    let crumb = app.layout.leftPanelFloatingEnabled && app.focus.focusModeCache != true && tab.workspace != nil
    let project = projectLabel(tab: tab, app: app) != nil
    let situational = (live.pageWidthFitFactor != nil ? 1 : 0) + (live.hasVideo ? 1 : 0) + (app.passwords?.showsKeyButton(tabID: tab.id) == true ? 1 : 0)
      + (AppExtras.topBar?.showsTranslator(on: tab, app: app) == true ? 1 : 0)
    let relocatedReload = !reloadLeading && layout.titleBar.contains(.builtIn(.reload)) ? 1 : 0
    let hasOverflow = (!foldable(app).isEmpty || project) ? 1 : 0
    let puzzleCount = hasExtensionPuzzle(app) ? 1 : 0
    let rightCount = situational + relocatedReload + hasOverflow + puzzleCount
    let right = rightCount > 0 ? CGFloat(rightCount) * plate + CGFloat(rightCount - 1) * gap + 8 : 0
    let focusRoom: CGFloat = focus ? (iconWidth + 4) : 0
    return left + ButtonFit.titleMinimum + (crumb ? ButtonFit.breadcrumbMinimum : 0) + focusRoom + right
  }

  /// The right-hand buttons with `fold`'s out (`TitlePill.rightButtons`). Leading Reload stays on the left, relocated
  /// Reload shows without hover, and extensions always sit at the very trailing edge after any `"…"` overflow so `"…"`
  /// appearing never shifts the puzzle.
  private func rightButtons(_ fold: ButtonFold?, _ s: Shown, hovering: Bool, project: ProjectFold,
                            suppressExtensions: Bool = false, forceOverflow: Bool = false,
                            suppressOverflow: Bool = false, suppressSituational: Bool = false,
                            suppressTrailingReload: Bool = false, suppressCopyLink: Bool = false) -> [PillButton] {
    if inSidebar {
      var buttons: [PillButton] = []
      if hovering, s.url != nil, !s.isChat { buttons.append(.copyLink) }
      if s.extensionPlaces > 0, !suppressExtensions { buttons.append(.extensions) }
      return buttons
    }
    var situational: [PillButton] = []
    if !suppressSituational {
      if s.project != nil, project != .folded { situational.append(.project) }
      if s.pageWidthFitFactor != nil { situational.append(.widthFit) }
      if s.hasVideo { situational.append(.pip) }
      if s.showsPasswords { situational.append(.passwords) }
      if s.showsTranslator { situational.append(.translator) }
    }
    let reloadLeading = Self.isReloadLeading(s.titleBarItems)
    let shownSet = fold.map { Set($0.shown) }
    var b: [PillButton] = []
    for item in s.titleBarItems where shownSet?.contains(item) != false || item == .builtIn(.reload) || (!showsOwnButtons && item == .builtIn(.copyLink)) {
      switch item {
      case .builtIn(.reload):
        if !reloadLeading, !suppressTrailingReload { b.append(.reload) }
      case .builtIn(.copyLink):
        b += situational
        situational = []
        if !suppressCopyLink { b.append(.copyLink) }
      case .builtIn(.backForward): break
      case .builtIn(let other): if showsOwnButtons, s.applying.contains(other) { b.append(.other(other)) }
      case .command(let id): if showsOwnButtons || showsPageCommands, s.running.contains(id) { b.append(.command(id)) }
      case .space(let n): if showsOwnButtons { b.append(.space(n)) }
      case .unknown: break
      }
    }
    // The local project's button and copy link lead, inside the title's plate (`inPlate`); the rest come after it.
    let ordered = b + situational
    var out: [PillButton] = []
    for button in ordered.filter(\.inPlate) + ordered.filter({ !$0.inPlate }) {
      if button.isSpace, out.last?.isSpace ?? true { continue }
      out.append(button)
    }
    while out.last?.isSpace == true { out.removeLast() }
    let more = !suppressOverflow && (forceOverflow || (fold.map { !$0.folded.isEmpty || (project == .folded && s.project != nil && listsProject) }
      ?? (project == .folded && s.project != nil && projectFold == nil)))
    if more { out.append(.overflow) }
    if s.extensionPlaces > 0, !suppressExtensions { out.append(.extensions) }
    return out
  }

  /// The left-hand controls' width (`leftControlsWidth`).
  private func leftControlsWidth(_ s: Shown, showBack: Bool = true, showForward: Bool = true, showLeadingReload: Bool? = nil) -> CGFloat {
    let plate = Metrics.topBarButtonMaxWidth
    let gap = Metrics.topBarPlateGap
    let reloadLeading = showLeadingReload ?? Self.isReloadLeading(s.titleBarItems)
    let navCount = (s.hasBackForward && showBack ? 1 : 0) + (s.hasBackForward && showForward ? 1 : 0) + (reloadLeading ? 1 : 0)
    let nav = navCount > 0 ? CGFloat(navCount) * plate + CGFloat(navCount - 1) * gap + Self.unifiedNavGap : 0
    return nav
      + (s.showsSummary ? plate + gap : 0)
      + (s.isPrivate ? IncognitoTag.width + IncognitoTag.leading + gap : 0)
      + (s.ownProfile != nil ? PageProfileTag.room(s.ownProfile) + gap : 0)
      + (s.connection != nil ? PageProfileTag.room(s.connection) + gap : 0)
      + (s.isPrivate || s.ownProfile != nil || s.connection != nil ? Self.identityTitleExtra : 0)
  }

  /// One way the pill's own part of the row shows: its buttons' fold (nil: it has none of its own), its project
  /// button's, and whether it folds any of its own buttons (`own`).
  private typealias PillStep = (fold: ButtonFold?, project: ProjectFold, own: Bool)

  /// The pill's own ways to show, the most first (`ProjectFold.pillSteps`): its project button whole, its icon, in the
  /// "…", then its own buttons folding, the last-placed first. A pill with no buttons of its own has the project's steps
  /// alone; one whose project the side card's row decides (`projectFold`) keeps that.
  private func pillSteps(_ s: Shown) -> [PillStep] {
    if inSidebar { return [(nil, .folded, false)] }
    guard showsOwnButtons || !s.foldable.isEmpty else {
      guard projectFold == nil, s.project != nil, !miniWindow else { return [(nil, projectFold ?? .whole, false)] }
      return [ProjectFold.whole, .icon, .folded].map { form -> PillStep in (nil, form, false) }
    }
    let variants = ButtonFold.variants(s.foldable)
    var steps = ProjectFold.pillSteps(variants: variants.count, project: s.project != nil)
    if !showsOwnButtons, let decided = projectFold { steps = (0..<max(1, variants.count)).map { (variant: $0, project: decided) } }
    return steps.map { step -> PillStep in
      (variants.indices.contains(step.variant) ? variants[step.variant] : nil, step.project ?? .whole, step.variant > 0)
    }
  }

  /// The title's own width in the row: its breadcrumb's, its favicon and its words.
  private func titleWidth(_ s: Shown) -> CGFloat {
    (s.crumb.map { Breadcrumb.fixedWidth(icon: $0.icon) + 5 } ?? 0) + 19 + titleWordsWidth
  }

  /// How the row folds at `width` before its navigation does, in design rule M14's order (`ProjectFold.walk`): the title
  /// shrinks to its floor; then the project button goes to its icon; then the pinned extensions fold into the puzzle's
  /// list, one at a time from `maxInlinePins`; then the rest of the pill's own steps (`pillSteps`): the project button
  /// into the "…", then its own buttons. One
  /// check (`rowFits`) judges every step, at the floor of the fold that would come next (`ButtonFit.walkFloor`): the
  /// title's own width before a pin or the project button folds, `ButtonFit.titleMinimum` before one of the pill's own
  /// buttons does, except at the project button's step into the "…", which keeps the title's own width so the project
  /// button goes there alone first (`ProjectFold.floorsOwnButtons`); if none fits, all of them fold, and the
  /// navigation's steps go on from there (`layout`).
  private func chosenStep(_ s: Shown, width: CGFloat, maxInlinePins: Int = .max,
                          forceOverflow: Bool = false, suppressOverflow: Bool = false) -> (pins: Int, step: PillStep) {
    let steps = pillSteps(s)
    // The title's favicon and words: the breadcrumb's least is the floor's own (`ButtonFit.walkFloor`).
    let title: CGFloat = 19 + titleWordsWidth
    let leadReload = Self.isReloadLeading(s.titleBarItems)
    let foldsPins = s.extensionPlaces > 0 && !inSidebar
    // Every pin to start with (`.max`), never more than the workspace has or the row could hold side by side, as in
    // `layout`: the walk folds them one at a time.
    let pinned = foldsPins ? s.extensionWorkspace.flatMap { app.extensions?.model.shownPinnedExtensions(in: $0).count } ?? 0 : 0
    let startPins = min(maxInlinePins, pinned, Int(max(0, width) / (ExtensionPillCluster.placeWidth + ExtensionPillCluster.gap)))
    let (projects, own) = (steps.map(\.project), steps.map(\.own))
    let walked = ProjectFold.walk(pins: foldsPins ? startPins : 0, steps: steps.count,
                                  pinsFoldAt: ProjectFold.pinsFoldAt(projects)) { pins, index in
      rowFits(s, width: width, pins: pins, step: steps[index], leadReload: leadReload, forceMore: forceOverflow,
              minTitle: ButtonFit.walkFloor(ownButtons: ProjectFold.floorsOwnButtons(projects: projects, own: own,
                                                                                    index: index, pins: pins),
                                            titleWidth: title, breadcrumb: s.crumb != nil),
              noMore: suppressOverflow)
    }
    return (foldsPins ? walked.pins : maxInlinePins, steps[walked.step])
  }

  /// Whether the row fits `width` with `pins` pinned extensions inline and the pill's own part as `step`, the title
  /// keeping `minTitle` (none with the address hidden): the one check each fold step is judged by (`chosenStep`, and
  /// the navigation's steps in `layout`).
  private func rowFits(_ s: Shown, width: CGFloat, pins: Int, step: PillStep, back: Bool = true, fwd: Bool = true,
                       leadReload: Bool, trailReloadOff: Bool = false, copyLinkOff: Bool = false, forceMore: Bool = false,
                       hideAddr: Bool = false, hideId: Bool = false, hideSit: Bool = false, minTitle: CGFloat,
                       noExt: Bool = false, noMore: Bool = false) -> Bool {
    rowNeed(s, pins: pins, step: step, back: back, fwd: fwd, leadReload: leadReload, trailReloadOff: trailReloadOff,
            copyLinkOff: copyLinkOff, forceMore: forceMore, hideAddr: hideAddr, hideId: hideId, hideSit: hideSit,
            minTitle: minTitle, noExt: noExt, noMore: noMore) <= width + 0.5
  }

  /// Split screen's side row: the least width it keeps before the navigation's first fold (Forward), with its pinned
  /// extensions, project button and own buttons folded, its "…" shown and the title at the least Forward keeps it
  /// (`layout`'s step 4). The top bar's buttons after it fold into its "…" before it goes under this (design rule M14).
  /// `hostsExtensions` is what the top bar is about to give it, in the same layout: the puzzle counts from the pass the
  /// focus moves to this page, not the one after.
  func navigationFloor(hostsExtensions hosts: Bool) -> CGFloat {
    var s = shown
    s.extensionPlaces = 0
    s.extensionWorkspace = nil
    if hosts, !miniWindow, let extensions = app.extensions, let ws = app.currentWorkspace {
      s.extensionWorkspace = ws.id
      s.extensionPlaces = extensions.pillLayout(in: ws.id).places
    }
    guard s.tabID != nil, !inSidebar, let folded = pillSteps(s).last else { return 0 }
    return rowNeed(s, pins: 0, step: folded, leadReload: Self.isReloadLeading(s.titleBarItems), forceMore: true,
                   minTitle: max(32, min(64, titleWidth(s))), noMore: externalHostsOverflow)
  }

  /// The width `rowFits` checks against.
  private func rowNeed(_ s: Shown, pins: Int, step: PillStep, back: Bool = true, fwd: Bool = true,
                       leadReload: Bool, trailReloadOff: Bool = false, copyLinkOff: Bool = false, forceMore: Bool = false,
                       hideAddr: Bool = false, hideId: Bool = false, hideSit: Bool = false, minTitle: CGFloat,
                       noExt: Bool = false, noMore: Bool = false) -> CGFloat {
    let plate = Metrics.topBarButtonMaxWidth
    let gap = Metrics.topBarPlateGap
    let rightBtns = rightButtons(step.fold, s, hovering: false, project: step.project,
                                 suppressExtensions: noExt, forceOverflow: forceMore,
                                 suppressOverflow: noMore, suppressSituational: hideSit,
                                 suppressTrailingReload: trailReloadOff, suppressCopyLink: copyLinkOff)
    var places = 0
    if !noExt, s.extensionPlaces > 0, let wsID = s.extensionWorkspace, let ext = app.extensions {
      places = ext.pillLayout(in: wsID, maxInline: pins).places
    }
    let rW = totalWidth(of: rightBtns, s, project: step.project, extensionPlaces: places)
    let identityW: CGFloat = hideId ? 0 : (
      (s.isPrivate ? IncognitoTag.leading + IncognitoTag.width + gap : 0)
      + (s.ownProfile != nil ? PageProfileTag.room(s.ownProfile) + gap : 0)
      + (s.connection != nil ? PageProfileTag.room(s.connection) + gap : 0)
    )
    let lW: CGFloat
    if hideAddr {
      let navC = (s.hasBackForward && back ? 1 : 0) + (s.hasBackForward && fwd ? 1 : 0) + (leadReload ? 1 : 0)
      let navW: CGFloat = navC > 0 ? CGFloat(navC) * plate + CGFloat(navC - 1) * gap : 0
      lW = navW + (navW > 0 && identityW > 0 ? Self.unifiedNavGap : 0) + identityW
    } else {
      lW = leftControlsWidth(s, showBack: back, showForward: fwd, showLeadingReload: leadReload)
    }
    let focusW: CGFloat = (!hideAddr && s.focusSymbol != nil) ? 24 : 0
    let addrW: CGFloat = hideAddr ? 0 : (minTitle + focusW + (rW > 0 ? 8 : 0))
    let sep: CGFloat = (hideAddr && identityW == 0 && lW > 0 && rW > 0) ? gap : 0
    return lW + addrW + sep + rW
  }

  /// What follows from what it shows, outside layout: the symbols and their ids, the site's popover going with another
  /// page or site, the translator's popover hanging from its button.
  private func applyShown() {
    // The workspace's pinned extensions: made the first time they have a place, then kept on the workspace in front.
    if let ws = shown.extensionWorkspace {
      if let cluster = extensionCluster {
        if cluster.workspaceID != ws { cluster.workspaceID = ws }
      } else if shown.extensionPlaces > 0,
                let cluster = takeRestingCluster(for: ws) ?? ExtensionShellSlots.pillCluster(app: app, workspaceID: ws) {
        // One handed off and taken back before its move ended (a close called back mid-open): the new one is at the same
        // place, so the old one goes now rather than drawing the icons twice.
        dropRetiredClusters()
        cluster.isHidden = true
        // Before Copy link among the pill's views, so VoiceOver reads them in that order.
        if cluster.superview !== self { addSubview(cluster, positioned: .below, relativeTo: copyLink) }
        extensionCluster = cluster
        extensionsFadeIn = extensionsHandOffFades ? extensionsHandOff : nil
      }
    } else if let cluster = extensionCluster {
      // No page or handed off to the other pane in split screen: untag icons/puzzle immediately before removing.
      extensionCluster = nil
      if let motion = extensionsHandOff, cluster.layer != nil, window != nil, !isHidden, !cluster.isHidden {
        // Handed off while the pages move: it stays where it is, inert, and this pill's cut (its card's edge) wipes it
        // as it passes; the other pill's edge brings the new one in at its own place. Out once the move is over.
        cluster.retire()
        if extensionsHandOffFades {
          rest(cluster, fadingOn: motion)
        } else {
          // A card's edge moves: the top bar lifts it over the gap between the cards (`takeHandedOverGap`) and lets it go
          // once the move is over, timed from there: a wait started here and then moved with it could end at once.
          retiredClusters.append(cluster)
          handedOverGap = (cluster, { [weak self, weak cluster] in
            cluster?.removeFromSuperview()
            self?.retiredClusters.removeAll { $0 === cluster }
          })
        }
      } else {
        cluster.leave()
        cluster.removeFromSuperview()
      }
    }
    // Another workspace in front while one handed off is still on its way out: its icons aren't this workspace's.
    if let ws = app.currentWorkspace?.id, retiredClusters.contains(where: { $0.workspaceID != ws }) { dropRetiredClusters() }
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
    let prefix = mirrorsFocus ? "sidebar.address" : miniWindow ? "miniWindow" : side ? "topbar.side" : "topbar"
    let titlePrefix = mirrorsFocus || miniWindow ? prefix : "topbar"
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
      (self, [miniWindow ? "miniWindow.titleBar.\(id)" : "\(prefix).titleBar"]),
      (titleGroup, id.isEmpty ? [] : ["\(titlePrefix).title.\(id)"]),
      // Its words alone, not the breadcrumb and favicon before them.
      (wordsProbe, id.isEmpty ? [] : ["\(titlePrefix).titleWords.\(id)"]),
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
      ToolTip(on: connectionTag, app: app) { [DewToolTip("Connection and certificate")] },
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
        return [DewToolTip(self.app.passwords?.offersSave(tabID: tab.id) == true ? "Save password" : "Passwords")]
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
        let live = tab.liveState
        let typing = self.app.showsTypingIndicator && live.displaysEditableFocused
        let video = self.app.showsTypingIndicator && live.videoHasKeys
        return [DewToolTip(typing ? "Currently typing" : video ? "Currently on a video" : "Currently focused")]
      },
      // On the title, which a click opens to replace the page; not on the pill's 5 pt edges, which only light it
      // (crossing one on the way to a button flashed it).
      ToolTip(on: titleArea, app: app) { [weak self, weak app] in
        guard let app, self?.shown.isChat != true else { return [] }
        return [DewToolTip(side ? "Replace current page in side" : "Replace current page", icon: "magnifyingglass",
                           shortcut: app.keycaps(side ? .editSidePageLink : .editMainPageLink))]
      },
    ]
  }

  // MARK: Layout

  /// The curve the next layout's moves run on (the top bar's, while it moves the pill with a shell change).
  var layoutMotion: Animation?
  /// This layout's moving together (`RowPush`), nil when it doesn't; and the title's end on its way (pill points).
  private var rowPush: RowPush?
  private var titleEndWay: [CGFloat]?
  /// The layout under way is the top bar's move (a shell change, a focus click's glide): buttons folding into the row's
  /// "…" on it stay where they are while the edges beside them cover them, and buttons coming out of it are uncovered at
  /// their places (`merges`).
  var foldsMerge = false
  /// Where each right-hand button was last laid out (pill points).
  private var laidRightFrames: [PillButton: CGRect] = [:]
  /// What the row's "…" listed at the last layout, of the buttons that can show in the row.
  private var laidListed: Set<PillButton> = []
  /// The extensions' fold into the row's "…" and back out (`merges`): leaving, the cluster is drawn until the edges
  /// beside it have covered it (or it has faded, going some other way), taking no clicks.
  private let extensionsFade = OpacityTransition()

  /// Folded into the "…" on the move by the edges beside it: a button, the local project's, copy link and the Extensions
  /// button among them (the pinned extensions go into the Extensions button first, `ExtensionPillCluster.setInline`).
  /// Going, it stays where it is, whole, and the edges of what stays beside it in the row (or the title's end) cover it
  /// as they pass; coming back, it's at its place at once and they uncover it (`foldCuts`, design rule M14's cut). Not
  /// the "…" itself or a space.
  private static func merges(_ key: PillButton) -> Bool { key != .overflow && !key.isSpace }

  /// The gap after the title's end at which it cuts what stands after it on the move (`cutByEdges`).
  private static let titleCutGap: CGFloat = 4

  /// Whether this layout lists `key` in the row's "…": one of the row's own buttons folded, the project's button folded,
  /// one of the side row's that gave way to the title (copy link, a reload placed after it), or the extensions, as one
  /// Extensions row.
  private func listedInOverflow(_ key: PillButton, _ s: Shown, fold: ButtonFold?, project: ProjectFold, copyLinkOff: Bool,
                                trailingReloadOff: Bool, extensionsOff: Bool) -> Bool {
    switch key {
    case .project: return project == .folded && s.project != nil && listsProject
    case .copyLink where copyLinkOff, .reload where trailingReloadOff, .extensions where extensionsOff: return true
    default: return key.item.map { fold?.folded.contains($0) == true } ?? false
    }
  }

  /// `layer` (a view at `frame`, pill points) cut on the move at the edges beside it: everything of it before `left` and
  /// past `right` is hidden, each edge going from where it shows now to where the move takes it (pill points). Nil for a
  /// side with no edge. With no edge at all, nothing to cut by: whole (coming) or gone at once (`going`). The cut is gone
  /// once the move ends.
  private static func cutByEdges(_ layer: CALayer, frame: CGRect, left: (from: CGFloat, to: CGFloat)?,
                                 right: (from: CGFloat, to: CGFloat)?, going: Bool, motion: Animation) {
    func shown(_ l: CGFloat?, _ r: CGFloat?) -> CGRect {
      let lo = (l ?? frame.minX - 4000) - frame.minX
      let hi = (r ?? frame.maxX + 4000) - frame.minX
      return CGRect(x: lo, y: -40, width: max(0, hi - lo), height: frame.height + 80)
    }
    guard left != nil || right != nil || going else {
      layer.mask = nil
      return
    }
    let mask = CALayer()
    mask.backgroundColor = NSColor.black.cgColor
    layer.mask = mask
    if left == nil, right == nil {
      LayerMotion.set(mask, frame: .zero, animation: nil)
    } else {
      LayerMotion.set(mask, frame: shown(left?.from, right?.from), animation: nil)
      LayerMotion.set(mask, frame: shown(left?.to, right?.to), animation: motion)
    }
    LayerMotion.after(motion, on: mask) { [weak layer, weak mask] in
      guard let layer, let mask, layer.mask === mask else { return }
      layer.mask = nil
    }
  }

  /// A right-hand button's view: the project's, the extensions', a fixed one or one of its own.
  private func rightView(_ key: PillButton, fixed: [PillButton: PillIconButton]) -> NSView? {
    switch key {
    case .project: return project
    case .extensions: return extensionCluster
    default: return fixed[key] ?? ownViews[key]
    }
  }

  /// Shown, or on its way in (not gone, not fading out).
  private func rightShown(_ key: PillButton, fixed: [PillButton: PillIconButton]) -> Bool {
    switch key {
    case .project: return project.isShown
    case .extensions: return extensionCluster.map { extensionsFade.isShown($0) } ?? false
    default: return (rightView(key, fixed: fixed) as? PillIconButton)?.isShown ?? false
    }
  }
  /// Back, Forward and Reload arriving or leaving on the bar's move (`views`): what follows them slides over them or off
  /// them (moving together, `rowPush`), and its leading edge, on its way (`edge`, pill points), covers or uncovers them
  /// as it passes, so none is drawn over what follows (design rule M14's cut, at a moving edge). A leaving one is hidden
  /// once the move is over. Without an edge to follow (no title), at once.
  private func wipeNav(_ views: [NSView], edge: [CGFloat]?) {
    for view in views {
      guard let layer = view.layer else { continue }
      guard let push = rowPush, let edge else {
        if let nav = view as? NavButton, !nav.isShown { nav.disappear(animation: nil) }
        if let pill = view as? PillIconButton, !pill.isShown { pill.show(false, animation: nil) }
        continue
      }
      push.cut(layer, frame: view.frame, from: nil, to: edge, going: true)
    }
  }

  /// Where the row's clip cuts the pill off, in pill points (the row and its padding, leading-aligned in the room the
  /// top bar gives it): set by the top bar before it lays the pill out. Nothing outside it draws or takes the pointer.
  /// Nil: not cut (a mini-window's pill).
  var rowClip: CGRect? { didSet { if rowClip != oldValue { needsLayout = true } } }
  private let rowClipMask = CALayer()
  /// The shell's move while the top bar hands this pill's pinned extensions to the other page's pill (set around
  /// `hostsExtensions` turning off): the cluster stays where it is until the move is over, under the row's cut.
  var extensionsHandOff: Animation?
  /// Clusters handed off and still on their way out under the row's cut (`retire`), until their move ends.
  private var retiredClusters: [ExtensionPillCluster] = []

  private func dropRetiredClusters() {
    for cluster in retiredClusters { cluster.removeFromSuperview() }
    retiredClusters.removeAll()
  }
  /// The cluster a fading hand-off took from this pill (focus moving to the other page in split screen), resting hidden
  /// with its icons and puzzle, inert (`ExtensionPillCluster.retire`), until the extensions come back here.
  private var restingCluster: ExtensionPillCluster?

  /// Fades `cluster` out where it is on `motion`, then hides it as this pill's resting cluster.
  private func rest(_ cluster: ExtensionPillCluster, fadingOn motion: Animation) {
    if let older = restingCluster, older !== cluster {
      older.leave()
      older.removeFromSuperview()
    }
    restingCluster = cluster
    guard let layer = cluster.layer else { return }
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self, weak cluster] in
      MainActor.assumeIsolated {
        // Taken back before the fade ended, it's this pill's again: it stays.
        if let cluster, self?.restingCluster === cluster { cluster.isHidden = true }
      }
    }
    LayerMotion.set(layer, "opacity", to: 0, animation: motion)
    CATransaction.commit()
  }

  /// The resting cluster, awake on `workspace` (its fade out stopped, at full opacity, to fade in at its place as a new one
  /// would): its icons and puzzle read the extensions as they are now. Nil without one.
  private func takeRestingCluster(for workspace: UUID) -> ExtensionPillCluster? {
    guard let cluster = restingCluster else { return nil }
    restingCluster = nil
    if let layer = cluster.layer { LayerMotion.set(layer, "opacity", to: 1, animation: nil) }
    if cluster.workspaceID != workspace { cluster.workspaceID = workspace }
    cluster.wake()
    return cluster
  }
  /// The hand-off has no card's edge to cut it (focus moving to the other page in split screen): the leaving cluster
  /// fades out where it is and the arriving one fades in at its place, on `extensionsHandOff`, while both rows re-lay
  /// out on it.
  var extensionsHandOffFades = false
  /// A cluster made by a fading hand-off: it fades in on that curve when it's first placed.
  private var extensionsFadeIn: Animation?
  /// The cluster this layout handed off as a card's edge moves, until the top bar takes it over the gap between the
  /// cards (`TopBar`'s `PinsOverGap`). It stays one of this pill's handed-off clusters: they go as before, from wherever
  /// it is.
  private var handedOverGap: (cluster: ExtensionPillCluster, gone: @MainActor () -> Void)?

  /// The cluster this layout handed off as a card's edge moves, and what lets it go (out of wherever it is, and off this
  /// pill's handed-off ones), for the top bar to run once the move is over.
  func takeHandedOverGap() -> (cluster: ExtensionPillCluster, gone: @MainActor () -> Void)? {
    defer { handedOverGap = nil }
    return handedOverGap
  }

  /// The row's cut moved by its card's edge on the shell's curve: from `from` (where the edge starts, at once; nil goes
  /// on from where it is, as a reversal mid-move does) to `clip`. What's laid out stays where it is: the edge shows or
  /// hides it as it passes.
  func wipeRowClip(from: CGRect?, to clip: CGRect, motion: Animation?) {
    guard let layer else { rowClip = clip; return }
    placeRowClipMask(at: from ?? clip)
    if let from { LayerMotion.set(rowClipMask, frame: from, animation: nil) }
    rowClip = clip
    layer.mask = rowClipMask
    LayerMotion.set(rowClipMask, frame: clip, animation: motion)
    if let motion, AnimationPolicy.app.enabled { holdRowClip(for: motion.duration) }
  }

  /// The cut's first frame, set at once (not moved to from nothing).
  private func placeRowClipMask(at clip: CGRect) {
    guard !rowClipPlaced else { return }
    rowClipPlaced = true
    rowClipMask.backgroundColor = NSColor.black.cgColor
    rowClipMask.actions = ["bounds": NSNull(), "position": NSNull()]
    LayerMotion.set(rowClipMask, frame: clip, animation: nil)
  }
  /// The top bar lays the row out again when `minimumWidth` changes (back coming in, a page's own button showing).
  var onMinimumWidthChange: (() -> Void)?
  private var reportedMinimum: CGFloat?

  /// The narrowest the pill lays out at, its title row's minimum: the left controls, the breadcrumb's and favicon's
  /// fixed parts with their 4 and 5 pt gaps, and the right-hand buttons (`rightButtons`, `iconWidth` each). A row
  /// narrower than this lays the pill out this wide from its leading edge, and the row's clip cuts its end off. The
  /// texts count as nothing here: how narrow a truncated title gets (its ellipsis) only a picture can tell.
  var minimumWidth: CGFloat {
    let s = shown
    let controls = leftControlsWidth(s)
    let least = showsOwnButtons || !s.foldable.isEmpty ? ButtonFold.variants(s.foldable).last : nil
    let leastProject: ProjectFold = showsOwnButtons ? .folded : projectFold ?? .folded
    let extPlaces = s.extensionPlaces > 0 ? 1 : 0  // reserve only puzzle (28 pt), not inline pins
    let right = totalWidth(of: rightButtons(least, s, hovering: false, project: leastProject), s, project: leastProject, extensionPlaces: extPlaces)
    let crumb = s.crumb.map { Breadcrumb.fixedWidth(icon: $0.icon) + 5 } ?? 0
    return controls + crumb + 15 + 4 + 8 + right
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

  /// The Incognito tag grew to show its word, or went back to its hat (`IncognitoTag.expanded`): its width runs there on
  /// the interactive spring (the hover move), its word fading in or out with it, and the title under it is covered as it
  /// goes (`coverTitle`), never moved (design rule S4). With Reduce Motion, a 0.15 s crossfade instead (M7); with
  /// animations off, at once.
  private func incognitoTagExpanded() {
    let tag = incognitoTag
    guard !tag.isHidden else { return }
    let reduce = Motion.reduceMotion
    let motion: Animation? = reduce ? nil : .interactiveSpring()
    if reduce, AnimationPolicy.app.enabled {
      for layer in [tag.layer, titleGroup.layer].compactMap({ $0 }) {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = Motion.duration(0.15)
        layer.add(fade, forKey: "dew.incognitoWord")
      }
    }
    LayerMotion.set(tag, frame: CGRect(x: tag.frame.minX, y: tag.frame.minY, width: tag.shownWidth, height: tag.frame.height),
                    animation: motion)
    tag.showWord(animation: motion)
    coverTitle(motion)
  }

  /// The title hidden under the Incognito tag while it shows its word: a mask on the title from a plate's gap after the
  /// tag's end on, so the address doesn't show through the grown tag nor its cut letters touch it (the sidebar's field is
  /// glass, with no one color to paint under it). No mask at rest: it goes once the tag is back to its hat.
  private func coverTitle(_ motion: Animation?) {
    guard let layer = titleGroup.layer else { return }
    let tag = incognitoTag
    /// The title from `x` (the pill's) on, in the title's own coordinates.
    func rect(from x: CGFloat) -> CGRect {
      let start = min(layer.bounds.width, max(0, x - titleGroup.frame.minX))
      return CGRect(x: start, y: 0, width: layer.bounds.width - start, height: layer.bounds.height)
    }
    let gap = Metrics.topBarPlateGap
    let rest = rect(from: tag.frame.minX + IncognitoTag.width + gap)
    if tag.expanded, !tag.isHidden {
      if layer.mask !== titleCover {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleCover.backgroundColor = NSColor.black.cgColor  // color: a mask's coverage
        titleCover.frame = rest
        layer.mask = titleCover
        CATransaction.commit()
      }
      LayerMotion.set(titleCover, frame: rect(from: tag.frame.maxX + gap), animation: motion)
    } else if layer.mask === titleCover {
      LayerMotion.set(titleCover, frame: rest, animation: motion)
      DispatchQueue.main.asyncAfter(deadline: .now() + (motion?.duration ?? 0)) { [weak self] in
        guard let self, !self.incognitoTag.expanded, layer.mask === self.titleCover else { return }
        layer.mask = nil
      }
    }
  }

  /// Back's and forward's width each (`TopBarGlyph`: `.frame(maxWidth: Metrics.topBarButtonMaxWidth)`).
  static let navigationWidth = Metrics.topBarButtonMaxWidth

  /// A label's inset before and after its words (NSTextField's cell).
  static let textInset: CGFloat = 2
  /// The title's favicon's width, from the breadcrumb's end, and where its words start (4 pt after it): the drawing and
  /// the cut that rides the title's end on the bar's move both take them.
  static let faviconWidth: CGFloat = 15
  static let wordsStart: CGFloat = 19
  /// The title's ellipsis at 13 pt medium: less room than this shows no words.
  static var ellipsisWidth: CGFloat { ceil(("…" as NSString).size(withAttributes: [.font: DewType.font(13, weight: .medium)]).width) }
  /// Until when (system uptime) a narrowing title keeps its wider label (`layout`).
  private var titleHeldUntil: TimeInterval = 0
  /// The title group's width held through a narrowing move, the width it's going to, and which hold it is (`layout`).
  /// Its end is on the layer's clock, the move's own: developer mode's slow motion slows that clock, not the system's.
  private var groupHeld: (width: CGFloat, to: CGFloat, serial: Int)?
  private var groupHolds = 0
  /// The mask on the title group while it's held wider than its place (`groupHeld`): its trailing edge is the title's end.
  private let titleCut = CALayer()

  /// Where the title group shows now: its layer as drawn, ending at the mask's edge while it's held (`groupHeld`). A cut
  /// put on since the screen last drew (no presentation yet) isn't drawn yet: the group shows whole.
  private var titleShown: CGRect {
    var shown = titleGroup.layer?.presentation()?.frame ?? titleGroup.frame
    if titleGroup.layer?.mask === titleCut, let cut = titleGroup.layer?.presentation()?.mask {
      shown.size.width = min(shown.width, max(0, cut.frame.maxX))
    }
    return shown
  }

  /// The held title group's mask, ending `width` points from the group's start (it covers nothing before or above it).
  private func titleCutFrame(width: CGFloat) -> CGRect {
    CGRect(x: -40, y: -40, width: max(0, width) + 40, height: (titleGroup.layer?.bounds.height ?? 0) + 80)
  }

  /// The held title's cut stopped where it shows, for a motion on a curve that isn't sampled to start from: a sampled
  /// edge's keyframes (`RowPush.edge`, not additive) still running would run on under the new additive motion, which
  /// would then start off by the edge's end less the new one.
  private func stopCutWhereShown() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let shown = titleGroup.layer?.presentation()?.mask { titleCut.bounds = shown.bounds }
    CATransaction.commit()
    LayerMotion.stop(titleCut, "bounds.size")
  }

  /// The held title group's mask on, its edge where the title shows its end now (`end`, pill points), or gone at once.
  private func cutTitle(from end: CGFloat?) {
    guard let layer = titleGroup.layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let end {
      if layer.mask !== titleCut {
        titleCut.backgroundColor = NSColor.black.cgColor  // color: a mask's coverage
        titleCut.anchorPoint = .zero
        titleCut.frame = titleCutFrame(width: end - (layer.presentation()?.frame ?? layer.frame).minX)
        layer.mask = titleCut
      }
    } else if layer.mask === titleCut {
      titleCut.removeAllAnimations()
      layer.mask = nil
    }
    CATransaction.commit()
  }

  /// Moved without a new size, its glyphs and favicon snap to the pixels again (`PixelSnap`).
  override func setFrameOrigin(_ newOrigin: NSPoint) {
    let moved = newOrigin != frame.origin
    super.setFrameOrigin(newOrigin)
    if moved { needsLayout = true; PixelSnap.relayout(self) }
  }

  override func layout() {
    super.layout()
    // The site's settings, open, keep pointing at what opened them as the row moves it (a button arriving after).
    defer { followSitePopoverOpener() }
    layoutRowClip()
    if inSidebar {
      layer?.backgroundColor = app.palette.levels.background2Glass.cgColor(in: effectiveAppearance)
      let dark = ColorMath.isDark(effectiveAppearance)
      fieldLight.update(rect: bounds, cornerRadius: Metrics.appCornerRadius, dark: dark, isOn: true, scale: window?.backingScaleFactor ?? 2,
                        rim: app.palette.levels.rim(dark: dark, on: app.palette.levels.background2Glass.rgba(for: effectiveAppearance)),
                        bottom: Self.fieldBottomLight, withShadow: false)
    } else {
      // color: off, no light drawn
      fieldLight.update(rect: bounds, cornerRadius: Metrics.appCornerRadius, dark: false, isOn: false, rim: nil)
    }
    let s = shown
    guard s.tabID != nil || keepsEmptyRow else {
      foldsExtensionsNow = false
      reportFoldAnchor()
      return
    }
    let height = bounds.height
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2

    // MARK: Progressive fit (design rule M14's order, `ButtonFit`)
    let plate = Metrics.topBarButtonMaxWidth
    let gap = Metrics.topBarPlateGap
    let hasReloadInBar = s.titleBarItems.contains(.builtIn(.reload))
    let reloadDefaultLeading = Self.isReloadLeading(s.titleBarItems)
    let separate = inSidebar
    var showBack = s.hasBackForward && !separate
    var showForward = s.hasBackForward && !separate
    // The bar's move folds and unfolds on its curve, each by an edge passing over it: buttons into the row's "…" and back
    // under the edges beside them (`merges`), pinned extensions into the Extensions button under its edge
    // (`ExtensionPillCluster.setInline`), Back, Forward and Reload under the title's edge (`wipeNav`). Not while
    // customizing: a button's editing surface goes straight to its place.
    let foldsSlide = foldsMerge && FoldMotion.slides(layoutMotion) != nil && !separate && !s.editing
    // Moving together (`RowPush`) on such a move.
    let push = foldsSlide ? layer.flatMap { RowPush(layoutMotion, on: $0) } : nil
    rowPush = push
    // Shown at rest, so while customizing too: the bars keep the layout they have at rest.
    var showLeadingReload = reloadDefaultLeading && !separate
    var suppressTrailingReload = false
    var suppressCopyLink = false
    var hideAddress = false
    var hideIdentity = false
    var suppressSituational = false
    /// Too narrow for the puzzle as well: the pinned extensions and the puzzle are one "Extensions" row in this row's "…".
    var foldsExtensions = false
    let suppressOverflow = externalHostsOverflow
    // The top bar's folded buttons are in this row's "…" (`barFolded`), so it shows from the start.
    var forceOverflow = !barFolded.isEmpty && !separate
    var foldedNavExtras: [ButtonOverflowList.ExtraRow] = []

    let hasExt = s.extensionPlaces > 0
    let wsID = s.extensionWorkspace
    // Every pin to start with, never more than the row could hold side by side; step 2 folds them one at a time.
    let pinned = hasExt ? wsID.flatMap { app.extensions?.model.shownPinnedExtensions(in: $0).count } ?? 0 : 0
    let pinPitch = ExtensionPillCluster.placeWidth + ExtensionPillCluster.gap
    var maxInlinePins = min(pinned, Int(max(0, bounds.width) / pinPitch))
    func extPlaces(pins: Int) -> Int {
      guard hasExt, let wsID, let ext = app.extensions else { return 0 }
      return ext.pillLayout(in: wsID, maxInline: pins).places
    }
    // Steps 1 to 3, one walk in design rule M14's order (`chosenStep`): the title to its floor, the project button to its
    // icon, the pinned extensions into the puzzle, the project button into the "…", then the pill's own buttons. The steps below
    // fold the navigation from there on and never take one of these back, so a narrower row never shows more. The walk
    // leaves out the room the top bar's folded buttons left (`barFoldedRoom`): their folding brings none of these back.
    let walked = chosenStep(s, width: max(0, bounds.width - barFoldedRoom), maxInlinePins: maxInlinePins,
                            forceOverflow: forceOverflow, suppressOverflow: suppressOverflow)
    maxInlinePins = walked.pins
    let step = walked.step
    func fitCheck(pins: Int, back: Bool, fwd: Bool, leadReload: Bool, trailReloadOff: Bool,
                  copyLinkOff: Bool = false, forceMore: Bool, hideAddr: Bool, hideId: Bool = false,
                  hideSit: Bool, minTitle: CGFloat, noExt: Bool = false, noMore: Bool = suppressOverflow) -> Bool {
      rowFits(s, width: bounds.width, pins: pins, step: step, back: back, fwd: fwd, leadReload: leadReload,
              trailReloadOff: trailReloadOff, copyLinkOff: copyLinkOff, forceMore: forceMore, hideAddr: hideAddr,
              hideId: hideId, hideSit: hideSit, minTitle: minTitle, noExt: noExt || foldsExtensions, noMore: noMore)
    }

    let actualTitleW = titleWidth(s)
    // Keep Back, Forward and Reload together on normal split panes: let long titles truncate to 64 pt (or natural width if shorter)
    // before ever folding Forward or Reload into "…".
    func foldFloor(_ width: CGFloat) -> CGFloat { max(32, min(64, width)) }
    let navFoldFloor = foldFloor(actualTitleW)

    // Step 4: extreme-narrow progressive fold (Forward -> Reload/Stop -> Side Copy Link -> hide address -> Back ->
    // situational -> identity badges). Keeping identity badges through address/Back folding preserves Incognito and
    // profile context, while folding Side Copy Link + address before Back keeps Back clickable on narrow Side bands.
    let tabKey = s.tabID?.uuidString ?? ""
    if !separate && !fitCheck(pins: maxInlinePins, back: showBack, fwd: showForward, leadReload: showLeadingReload,
                 trailReloadOff: false, forceMore: forceOverflow, hideAddr: false, hideSit: false,
                 minTitle: navFoldFloor) {
      if showForward {
        showForward = false
        forceOverflow = true
        foldedNavExtras.append(.init(id: "\(tabKey):forward", icon: .symbol(forward.symbol), title: "Go Forward", disabled: !s.canForward) { [weak self] in
          self?.forward.action?()
        })
      }
      if !fitCheck(pins: maxInlinePins, back: showBack, fwd: showForward, leadReload: showLeadingReload,
                   trailReloadOff: suppressTrailingReload, forceMore: forceOverflow, hideAddr: false, hideSit: false,
                   minTitle: navFoldFloor), (showLeadingReload || (!reloadDefaultLeading && hasReloadInBar)) {
        showLeadingReload = false
        suppressTrailingReload = true
        forceOverflow = true
        let loading = shownLoading
        foldedNavExtras.append(.init(id: "\(tabKey):reload", icon: .symbol(loading ? "xmark" : "arrow.clockwise"),
                                     title: loading ? "Stop Loading" : "Reload Page", disabled: false) { [weak self] in
          self?.reload.action?()
        })
      }
      // On a Side pill, Copy Link isn't part of `s.foldable`: fold it into overflow before hiding address or Back.
      if !showsOwnButtons, s.titleBarItems.contains(.builtIn(.copyLink)),
         !fitCheck(pins: maxInlinePins, back: showBack, fwd: showForward, leadReload: showLeadingReload,
                   trailReloadOff: suppressTrailingReload, copyLinkOff: false, forceMore: forceOverflow,
                   hideAddr: false, hideSit: false, minTitle: 32) {
        suppressCopyLink = true
        forceOverflow = true
        let copyIcon = s.copyLinkIcon.spec(for: "link") ?? .symbol("link")
        foldedNavExtras.append(.init(id: "\(tabKey):copyLink", icon: copyIcon, title: "Copy Link", disabled: false) { [weak self] in
          self?.copyLink.action?()
        })
      }
      // No room for the puzzle either (the pinned ones already folded into it): the extensions go into this row's "…" as
      // one row, which opens the puzzle's list from it, before the address or Back go. They stay this page's.
      if hasExt, !fitCheck(pins: maxInlinePins, back: showBack, fwd: showForward, leadReload: showLeadingReload,
                           trailReloadOff: suppressTrailingReload, copyLinkOff: suppressCopyLink, forceMore: forceOverflow,
                           hideAddr: false, hideSit: false, minTitle: 32) {
        foldsExtensions = true
        forceOverflow = true
        foldedNavExtras.append(.init(id: "\(tabKey):extensions", icon: .symbol(SymbolImages.extensionsPuzzleSymbol),
                                     title: "Extensions", disabled: false) { [weak self] in self?.showExtensionsList() })
      }
      // Allow title down to 32 pt, then hide address (keeping identity badges) before folding Back into overflow.
      if !fitCheck(pins: maxInlinePins, back: showBack, fwd: showForward, leadReload: showLeadingReload,
                   trailReloadOff: suppressTrailingReload, copyLinkOff: suppressCopyLink, forceMore: forceOverflow,
                   hideAddr: false, hideSit: false, minTitle: 32) {
        hideAddress = true
        if !fitCheck(pins: maxInlinePins, back: showBack, fwd: showForward, leadReload: showLeadingReload,
                     trailReloadOff: suppressTrailingReload, copyLinkOff: suppressCopyLink, forceMore: forceOverflow,
                     hideAddr: true, hideId: false, hideSit: false, minTitle: 0) {
          if showBack {
            showBack = false
            forceOverflow = true
            foldedNavExtras.insert(.init(id: "\(tabKey):back", icon: .symbol(back.symbol), title: "Go Back", disabled: !s.canBack) { [weak self] in
              self?.back.action?()
            }, at: 0)
          }
          if !fitCheck(pins: maxInlinePins, back: showBack, fwd: showForward, leadReload: showLeadingReload,
                       trailReloadOff: suppressTrailingReload, copyLinkOff: suppressCopyLink, forceMore: forceOverflow,
                       hideAddr: true, hideId: false, hideSit: false, minTitle: 0) {
            suppressSituational = true
          }
          if !fitCheck(pins: maxInlinePins, back: showBack, fwd: showForward, leadReload: showLeadingReload,
                       trailReloadOff: suppressTrailingReload, copyLinkOff: suppressCopyLink, forceMore: forceOverflow,
                       hideAddr: true, hideId: false, hideSit: suppressSituational, minTitle: 0) {
            // Last, the tags. The room they free brings nothing back (design rule M14: nothing unfolds as the row
            // narrows): Back and the situational buttons stay in the "…".
            hideIdentity = true
          }
        }
      }
    }
    extraOverflowRows = foldedNavExtras

    // Reserve the inset before truncating a URL. The trailing icon sits inside a wider hit target.
    let addressInset: CGFloat = separate ? Metrics.appMargin + gap : 0
    let buttonInset: CGFloat = separate ? addressInset - (plate - 15) / 2 : 0
    var left = addressInset
    /// The right edge of the last left-hand control (back, forward, reload, Summarize, the Incognito and profile tags):
    /// where the title's zone starts, a plate's gap after it.
    var leftControlsEnd: CGFloat?
    let navY = (height - Metrics.topBarButtonHeight) / 2
    // Reuse the same controls above the address, including press-and-hold history and Stop while loading.
    let navHost: NSView = separate ? sidebarNavigation : self
    let navRoom = sidebarNavigation.bounds.width
    let navCount = (s.hasBackForward ? 2 : 0) + (hasReloadInBar ? 1 : 0)
    let agentMin = sidebarAgent?.keyWidth(compact: true) ?? 0
    let navWidth = min(plate, max(0, (navRoom - agentMin) / CGFloat(max(1, navCount)) - gap))
    var navX: CGFloat = 0
    func placeAbove(_ button: NSView) {
      button.frame = CGRect(x: navX, y: (sidebarNavigation.bounds.height - Metrics.topBarButtonHeight) / 2,
                            width: navWidth, height: Metrics.topBarButtonHeight)
      navX += navWidth + gap
    }
    var anyNav = false
    // Back, Forward and Reload coming or going on the bar's move: uncovered or covered by the leading edge of what
    // follows them (`wipeNav`), drawn from where that edge shows now.
    var wiping: [NSView] = []
    let followers = ([summary, incognitoTag, profileTag, connectionTag, titleGroup] as [NSView?]).compactMap { $0 }
    let followersShown: [ObjectIdentifier: CGFloat] = foldsSlide ? Dictionary(uniqueKeysWithValues: followers.compactMap { view in
      guard !view.isHidden, !view.frame.isEmpty else { return nil }
      return (ObjectIdentifier(view), view.layer?.presentation()?.frame.minX ?? view.frame.minX)
    }) : [:]
    // Moving together: where each of them shows now and was laid out last, before this layout moves it (the push starts
    // from there).
    var followersDrawn: [ObjectIdentifier: (drawn: CGRect, laid: CGRect)] = [:]
    if push != nil {
      for view in followers where !view.isHidden && !view.frame.isEmpty {
        followersDrawn[ObjectIdentifier(view)] = ((view.layer?.presentation() ?? view.layer)?.frame ?? view.frame, view.frame)
      }
    }
    for (button, shownNow, enabled) in [(back, showBack, s.canBack), (forward, showForward, s.canForward)] {
      button.ink = ink
      button.isEnabled = enabled
      if button.superview !== navHost { navHost.addSubview(button) }
      if separate && s.hasBackForward {
        placeAbove(button)
        if !button.isShown {
          button.layer?.mask = nil
          button.appear(animation: nil)
        }
      } else if shownNow {
        if anyNav { left += gap }
        let frame = CGRect(x: left, y: navY, width: plate, height: Metrics.topBarButtonHeight)
        if !button.isShown {
          LayerMotion.set(button, frame: frame, animation: nil)
          button.appear(animation: nil)
          // Uncovered on this move (a new cut), else whole at once: no cut left from a move still under way.
          button.layer?.mask = nil
          if foldsSlide { wiping.append(button) }
        } else {
          put(button, frame)
        }
        left += plate
        anyNav = true
      } else if button.isShown {
        if foldsSlide, let motion = layoutMotion, !button.frame.isEmpty {
          button.disappear(animation: motion, fades: false)
          wiping.append(button)
        } else {
          button.disappear(animation: nil)
        }
      }
    }
    let reloadAbove = separate && hasReloadInBar
    // Nothing to reload with no page (`keepsEmptyRow`): dimmed, as Back and Forward are.
    reload.isEnabled = s.tabID != nil && !s.isChat
    let reloadHost: NSView = reloadAbove ? sidebarNavigation : self
    if reload.superview !== reloadHost { reloadHost.addSubview(reload) }
    if reloadAbove {
      reload.ink = nil
      reload.accent = s.accent
      placeAbove(reload)
      if !reload.isShown { reload.layer?.mask = nil }
      reload.show(true, animation: nil)
    } else if showLeadingReload {
      if anyNav { left += gap }
      reload.ink = ink
      reload.accent = s.accent
      let frame = CGRect(x: left, y: navY, width: plate, height: Metrics.topBarButtonHeight)
      let arriving = !reload.isShown || reload.frame.isEmpty
      if arriving { reload.layer?.mask = nil }
      reload.show(true, animation: nil)
      if arriving { LayerMotion.set(reload, frame: frame, animation: nil) } else { put(reload, frame) }
      if arriving, foldsSlide { wiping.append(reload) }
      if showsOwnButtons {
        decor(.builtIn(.reload), host: reload).update(editing: s.editing, dragged: s.dragged == .builtIn(.reload),
                                                      visible: true, frame: frame, in: self, motion: layoutMotion)
      }
      left += plate
      anyNav = true
    } else if reloadDefaultLeading {
      if foldsSlide, let motion = layoutMotion, reload.isShown, !reload.frame.isEmpty {
        reload.show(false, animation: motion, fades: false)
        wiping.append(reload)
      } else {
        reload.show(false, animation: nil)
      }
      decors[.builtIn(.reload)]?.update(editing: false, dragged: false, visible: false, frame: .zero, in: self, motion: layoutMotion)
    }
    if anyNav {
      leftControlsEnd = left
      left += Self.unifiedNavGap
    }
    if let summary { Self.setHidden(summary, !s.showsSummary || hideAddress) }
    if s.showsSummary, !hideAddress, let summary {
      summary.ink = ink
      let sw = plate
      put(summary, CGRect(x: left, y: (height - 30) / 2, width: sw, height: 30))
      leftControlsEnd = left + sw
      left += sw + gap
    }
    Self.setHidden(incognitoTag, !s.isPrivate || hideIdentity)
    if s.isPrivate, !hideIdentity {
      // Its hat's room only: grown to show its word, it lies over the title (`coverTitle`), which stays where it is.
      let tagX = separate ? addressInset : left + IncognitoTag.leading
      put(incognitoTag, PixelSnap.snap(CGRect(x: tagX, y: (height - 21) / 2, width: incognitoTag.shownWidth, height: 21), in: self))
      leftControlsEnd = tagX + IncognitoTag.width
      left = tagX + IncognitoTag.width + gap
    }
    Self.setHidden(profileTag, s.ownProfile == nil || hideIdentity)
    if let own = s.ownProfile, !hideIdentity {
      profileTag.levels = app.palette.levels
      profileTag.show(own)
      let tagX = separate && leftControlsEnd == nil ? addressInset : left + PageProfileTag.leading
      put(profileTag, PixelSnap.snap(CGRect(x: tagX, y: (height - 21) / 2, width: PageProfileTag.width(own),
                                            height: 21), in: self))
      leftControlsEnd = tagX + PageProfileTag.width(own)
      left = tagX + PageProfileTag.width(own) + gap
    }
    Self.setHidden(connectionTag, s.connection == nil || hideIdentity)
    if let connection = s.connection, !hideIdentity {
      connectionTag.show(connection)
      let tagX = separate && leftControlsEnd == nil ? addressInset : left + PageProfileTag.leading
      put(connectionTag, PixelSnap.snap(CGRect(x: tagX, y: (height - 21) / 2, width: PageProfileTag.width(connection),
                                               height: 21), in: self))
      leftControlsEnd = tagX + PageProfileTag.width(connection)
      left = tagX + PageProfileTag.width(connection) + gap
    }
    if !hideIdentity, s.isPrivate || s.ownProfile != nil || s.connection != nil {
      left += separate ? Self.sidebarTagGap - gap : Self.identityTitleExtra
    }
    if let agent = sidebarAgent {
      agent.keyCompact = agent.keyWidth(compact: false) > navRoom - navX
      let width = agent.keyWidth(compact: agent.keyCompact)
      agent.frame = CGRect(x: navRoom - width, y: (sidebarNavigation.bounds.height - Metrics.topBarButtonHeight) / 2,
                           width: width, height: Metrics.topBarButtonHeight)
    }
    var right = bounds.width - buttonInset
    zones.right = .zero
    // The pins the Extensions button shows, once its place in the row is known (`setInline`, below).
    var inlinePins: Int?
    if let cluster = extensionCluster {
      cluster.ink = ink
      if separate {
        // Reserve Copy even before hover, so the pinned extensions never shuffle under the pointer. A pin folds before
        // the address goes under the least Back and Forward keep the title (`foldFloor`: 64 pt, or its own width when
        // shorter), measured on the address this row draws (as at rest, so the pins don't shuffle under the pointer
        // either), never the page's title, which the sidebar doesn't show. At rest the address also has Copy's place.
        let addressW = (s.crumb.map { Breadcrumb.fixedWidth(icon: $0.icon) + 5 } ?? 0)
          + 19 + urlTitle(s.url, hovering: false, scale: scale).1
        let addressFloor = foldFloor(addressW)
        let room = max(0, right - left - plate - 2 * gap - addressFloor)
        while maxInlinePins > 0 && ExtensionPillCluster.width(places: extPlaces(pins: maxInlinePins)) > room {
          maxInlinePins -= 1
        }
      }
      inlinePins = maxInlinePins
    }
    let fold = step.fold
    let buttons = rightButtons(fold, s, hovering: hoveringPill, project: step.project,
                               suppressExtensions: foldsExtensions, forceOverflow: forceOverflow,
                               suppressOverflow: suppressOverflow, suppressSituational: suppressSituational,
                               suppressTrailingReload: suppressTrailingReload, suppressCopyLink: suppressCopyLink)
    laidFold = fold
    laidProject = step.project
    if UIAnchors.underE2E {
      var shownNow = Set(buttons.filter { !$0.isSpace && ![.extensions, .overflow, .project].contains($0) }.map { "\($0)" })
      let named: [(String, Bool)] = [
        ("back", s.hasBackForward && showBack), ("forward", s.hasBackForward && showForward), ("leading reload", showLeadingReload),
        ("puzzle", hasExt && !foldsExtensions), ("incognito", s.isPrivate && !hideIdentity),
        ("profile", s.ownProfile != nil && !hideIdentity), ("connection", s.connection != nil && !hideIdentity),
        ("address", !hideAddress), ("summary", s.showsSummary && !hideAddress),
        ("project icon", s.project != nil && step.project != .folded), ("project label", s.project != nil && step.project == .whole),
      ]
      for (name, on) in named where on { shownNow.insert(name) }
      let pins = hostsExtensions && !foldsExtensions && extensionCluster != nil ? maxInlinePins : 0
      for place in 0..<max(0, pins) { shownNow.insert("pin \(place)") }
      laidShown = shownNow
    }
    if !showsOwnButtons {
      overflowList?.extraRows = extraOverflowRows
      overflowList?.items = fold?.folded ?? []
      overflowList?.project = laidProject == .folded && listsProject ? tab : nil
      if fold?.folded.isEmpty != false, laidProject != .folded || projectFold != nil, extraOverflowRows.isEmpty, barFolded.isEmpty { overflowPopover?.close() }
    }
    let fixed: [PillButton: PillIconButton] = [.reload: reload, .pip: pip, .passwords: passwords, .translator: translator, .copyLink: copyLink,
                                                   .widthFit: widthFit]
    let wanted = Set(buttons)
    if let cluster = extensionCluster, let pins = inlinePins {
      // Leaving the row on the bar's move (into the "…", or gone), it holds still whole, its pins with it, while the
      // edges beside it cover it: nothing in it moves, since it doesn't stay (design rule M14). That holds on any layout
      // until it's covered (one with no move of its own while the bar's runs too: it's still leaving), and its pins are
      // set again once it's back. Not while it's handed between the pages' rows: that has its own move
      // (`extensionsHandOff`).
      let leaving = !wanted.contains(.extensions) && !cluster.isHidden && (foldsSlide || extensionsFade.leaving)
      if !leaving {
        cluster.setInline(pins, fold: foldsSlide && extensionsHandOff == nil && extensionsFadeIn == nil ? layoutMotion : nil,
                          gate: "move \(layoutMotion != nil), slides \(FoldMotion.slides(layoutMotion) != nil), folds merge \(foldsMerge), "
                            + "in the sidebar \(separate), customizing \(s.editing), handed off \(extensionsHandOff != nil), "
                            + "fading in \(extensionsFadeIn != nil)")
      }
    }
    // The buttons going into this row's "…" on the bar's move, and those coming out of it (`merges`).
    func listed(_ key: PillButton) -> Bool {
      listedInOverflow(key, s, fold: fold, project: step.project, copyLinkOff: suppressCopyLink, trailingReloadOff: suppressTrailingReload,
                       extensionsOff: foldsExtensions)
    }
    let merges = foldsSlide
    // The extensions merge only as this pill's own (not handed between the pages' rows, `extensionsHandOff`).
    func mergesHere(_ key: PillButton) -> Bool {
      Self.merges(key) && (key != .extensions || (extensionsHandOff == nil && extensionsFadeIn == nil))
    }
    let folding = merges && wanted.contains(.overflow)
      ? Set(laidRightFrames.keys.filter { mergesHere($0) && !wanted.contains($0) && listed($0) }) : []
    let unfolding = merges && laidRightFrames[.overflow] != nil
      ? Set(buttons.filter { mergesHere($0) && laidRightFrames[$0] == nil && laidListed.contains($0) }) : []
    // Buttons (and the "…") turned back while still on their way out where the last move left them (`FoldMotion.turnedBack`).
    let turnedBack: Set<PillButton> = merges ? Set(buttons.filter { key in
      guard key == .overflow || unfolding.contains(key), let view = rightView(key, fixed: fixed) else { return false }
      return FoldMotion.turnedBack(view, shown: rightShown(key, fixed: fixed))
    }) : []
    // A "…" coming or going with the buttons folding into it or coming out of it: it stands at its place, whole, and the
    // edges beside it that stay (the title's trailing edge, when no button stays before it) uncover or cover it as they
    // pass, so it's never drawn over the title or under a button that slides over its place (`foldCuts`).
    let dotsStill = layoutMotion != nil && !hideAddress
      && ((laidRightFrames[.overflow] == nil && wanted.contains(.overflow) && !folding.isEmpty)
        || (laidRightFrames[.overflow] != nil && !wanted.contains(.overflow) && !unfolding.isEmpty))
    /// A button's way in or out of the row on this layout. One folding is held whole for the move (cut by the edges beside
    /// it, then hidden); one coming out of the "…" is in at once (uncovered by them); any other fades on the move.
    func foldFade(_ key: PillButton) -> Animation? {
      guard let motion = layoutMotion else { return nil }
      if folding.contains(key) { return motion }
      if unfolding.contains(key) { return nil }
      if key == .overflow, dotsStill, wanted.contains(.overflow) { return nil }
      return motion
    }
    if !wanted.contains(.project), project.isShown { fadeProject(in: false, animation: foldFade(.project), fades: !folding.contains(.project)) }
    if !wanted.contains(.extensions), let cluster = extensionCluster, extensionsFade.isShown(cluster) {
      // Into the "…" with the buttons folding there, cut by the edges beside it; else gone at once.
      let folds = folding.contains(.extensions)
      extensionsFade.show(cluster, false, animation: folds ? foldFade(.extensions) : nil, fades: !folds)
      cluster.inert = extensionsFade.leaving
    }
    for (key, button) in fixed {
      if key == .reload && (showLeadingReload || reloadAbove) { continue }
      button.ink = ink
      button.accent = s.accent
      if !wanted.contains(key) { button.show(false, animation: button.frame.isEmpty ? nil : foldFade(key), fades: !folding.contains(key)) }
    }
    for (key, view) in ownViews where !wanted.contains(key) {
      if let button = view as? PillIconButton {
        // Folding, or a "…" standing still as it goes, it stays whole: the edges beside it (the title's trailing edge, for
        // the "…") cover it.
        button.show(false, animation: button.frame.isEmpty ? nil : foldFade(key),
                    fades: !(folding.contains(key) || (key == .overflow && dotsStill)))
      } else {
        view.isHidden = true
      }
      if let item = key.item {
        decors[item]?.update(editing: false, dragged: false, visible: false, frame: .zero, in: self, motion: layoutMotion)
      }
    }
    let trailingExtPlaces = s.extensionWorkspace != nil
      ? app.extensions?.pillLayout(in: s.extensionWorkspace!, maxInline: maxInlinePins).places : nil
    var projectWidth: CGFloat = 0
    /// The plate's buttons' span (`PillButton.inPlate`), pill points.
    var plateButtons: (minX: CGFloat, maxX: CGFloat)?
    var laidNow: [PillButton: CGRect] = [:]
    // Where each button laid out last shows now, before this layout moves it (moving together starts from there).
    var drawnBefore: [PillButton: CGRect] = [:]
    if push != nil {
      for key in laidRightFrames.keys {
        if let layer = rightView(key, fixed: fixed)?.layer { drawnBefore[key] = (layer.presentation() ?? layer).frame }
      }
    }
    let reversedButtons = Array(buttons.reversed())
    for (idx, button) in reversedButtons.enumerated() {
      if idx > 0 {
        let prev = reversedButtons[idx - 1]
        right -= (prev == .extensions && !inSidebar) ? TopBar.groupGap : gap
      }
      let buttonWidth = self.width(of: button, s, project: step.project, extensionPlaces: trailingExtPlaces)
      right -= buttonWidth
      let btnH = button != .project && button != .extensions ? Metrics.topBarButtonHeight : height
      let btnY = (height - btnH) / 2
      let frame = CGRect(x: right, y: btnY, width: buttonWidth, height: btnH)
      laidNow[button] = frame
      if button.inPlate {
        plateButtons = (min(plateButtons?.minX ?? frame.minX, frame.minX), max(plateButtons?.maxX ?? frame.maxX, frame.maxX))
      }
      let view: NSView
      if button == .project {
        project.ink = ink
        project.accent = s.accent
        project.accentIcon = s.accentIcon
        let arriving = !project.isShown || project.frame.isEmpty
        // Its words and dot are covered or uncovered on the row's move, as one change (`setLabel`); arriving, it shows as
        // it is.
        project.setLabel(step.project == .icon ? s.project?.iconOnly : s.project, animation: arriving ? nil : layoutMotion)
        project.errors = s.projectErrors
        projectWidth = buttonWidth
        if arriving, !turnedBack.contains(.project) { LayerMotion.set(project, frame: frame, animation: nil) } else { put(project, frame) }
        if arriving, !unfolding.contains(.project) { project.layer?.mask = nil }
        if arriving { fadeProject(in: true, animation: foldFade(.project)) }
        project.needsLayout = true
        continue
      } else if button == .extensions {
        guard let cluster = extensionCluster else { continue }
        let arriving = !extensionsFade.isShown(cluster) || cluster.frame.isEmpty
        let clusterFrame = CGRect(x: right, y: (height - 30) / 2, width: buttonWidth, height: 30)
        laidNow[button] = clusterFrame
        if arriving, !turnedBack.contains(button) { LayerMotion.set(cluster, frame: clusterFrame, animation: nil) } else { put(cluster, clusterFrame) }
        if unfolding.contains(button) {
          extensionsFade.show(cluster, true, animation: foldFade(button))
        } else {
          if arriving { cluster.layer?.mask = nil }
          extensionsFade.show(cluster, true, animation: nil)
          if arriving, let fade = extensionsFadeIn { LayerMotion.fadeIn(cluster, animation: fade) }
        }
        cluster.inert = false
        extensionsFadeIn = nil
        continue
      } else if let own = fixed[button] {
        let arriving = !own.isShown
        if arriving, !unfolding.contains(button) { own.layer?.mask = nil }
        own.show(true, animation: own.frame.isEmpty && !laidButtons ? nil : foldFade(button))
        if arriving, !turnedBack.contains(button) { LayerMotion.set(own, frame: frame, animation: nil) } else { put(own, frame) }
        view = own
      } else {
        let made = ownView(button)
        if let pillButton = made as? PillIconButton {
          pillButton.ink = ink
          pillButton.accent = s.accent
          if case .other(let b) = button { pillButton.highlighted = b == .focusMode && s.focusModeOn }
          if case .overflow = button {
            pillButton.isOpen = overflowPopover?.isShown == true
          }
          if let item = button.item, let look = s.looks[item] {
            pillButton.icon = look.icon
            pillButton.isEnabled = look.enabled
          }
        }
        if let pillButton = made as? PillIconButton {
          let arriving = !pillButton.isShown || made.frame.isEmpty
          // Not uncovered on this move: whole, with no cut left from a fold still under way (the "…" standing still gets
          // its own below, `foldCuts`).
          if arriving, !unfolding.contains(button) { made.layer?.mask = nil }
          pillButton.show(true, animation: made.frame.isEmpty && !laidButtons ? nil : foldFade(button))
          if arriving, !turnedBack.contains(button) { LayerMotion.set(made, frame: frame, animation: nil) } else { put(made, frame) }
        } else {
          let arriving = made.isHidden || made.frame.isEmpty
          made.isHidden = false
          if arriving { LayerMotion.set(made, frame: frame, animation: nil) } else { put(made, frame) }
        }
        view = made
      }
      if showsOwnButtons, let item = button.item {
        decor(item, host: view).update(editing: s.editing, dragged: s.dragged == item, visible: true, frame: frame, in: self,
                                       motion: layoutMotion)
      }
    }
    laidButtons = true
    // Moving together: the rightmost button that stays leads on the move's curve (the Extensions button with its pins
    // that stay, which move as one); each after it that stays is pushed by the one before it (`RowPush.pushed`), its
    // trailing edge by that one's leading edge, its own leading edge by its trailing one. What folds, comes out of the
    // "…" or arrives isn't in the chain: it holds still, cut by the edges passing.
    var pusher: (way: [CGFloat], distance: CGFloat)?
    // The pusher's drawn leading edge on its way (pill points), and so the edge drawn after the project button: its
    // words are cut there rather than at the button's own end, which nothing draws.
    var pusherEdge: [CGFloat]?
    var projectEdge: [CGFloat]?
    if let push {
      for key in reversedButtons where !key.isSpace && !folding.contains(key) && !unfolding.contains(key) {
        guard let laid = laidRightFrames[key], let drawn = drawnBefore[key], let end = laidNow[key],
              let view = rightView(key, fixed: fixed), let layer = view.layer, !view.isHidden else { continue }
        // Laid out again on the same move with its place unchanged: its way goes on as it is, and nothing before it
        // pushes what follows.
        guard laid != end else {
          pusher = nil
          pusherEdge = nil
          continue
        }
        if key == .project { projectEdge = pusherEdge }
        let trailDistance = drawn.maxX - end.maxX, leadDistance = drawn.minX - end.minX
        if key == .extensions || pusher == nil {
          // On the move's own curve: the leader (and the Extensions button, its pins moving inside it on that curve).
          let way = RowPush.Way(lead: push.own(leadDistance), trail: push.own(trailDistance))
          push.move(layer, from: drawn, to: end, way)
          push.record(view, way)
          // What stays of the pins goes with the Extensions button: its edge is theirs.
          pusher = key == .extensions ? (way.trail, trailDistance) : (way.lead, leadDistance)
          let edgeEnd = end.minX + (key == .extensions ? extensionCluster?.staysFrom ?? 0 : 0)
          pusherEdge = pusher.map { $0.way.map { edgeEnd + $0 } }
          continue
        }
        guard let before = pusher else { continue }
        let trail = push.pushed(trailDistance, by: before.way, over: before.distance)
        let way = RowPush.Way(lead: push.pushed(leadDistance, by: trail, over: trailDistance), trail: trail)
        push.move(layer, from: drawn, to: end, way)
        push.record(view, way)
        pusher = (way.lead, leadDistance)
        pusherEdge = way.lead.map { end.minX + $0 }
      }
    }
    // Its way for its words' cut; laid out again with its place unchanged, it keeps the one it has.
    if let push {
      if let way = push.way(of: project) { project.push = (push, way, projectEdge) }
    } else {
      project.push = nil
    }
    // Each button folding or unfolding on this move, and a "…" standing still as it comes or goes (`dotsStill`): the edges
    // beside it in the row that stay (where they show now, and where they go), cut once the title is placed (its end is
    // the edge before it when nothing else is).
    var foldCuts: [(layer: CALayer, frame: CGRect, going: Bool, left: (from: CGFloat, to: CGFloat)?, right: (from: CGFloat, to: CGFloat)?,
                    leftKey: PillButton?, rightKey: PillButton?)] = []
    if layoutMotion != nil, !folding.isEmpty || !unfolding.isEmpty {
      let stayers = Set(laidRightFrames.keys).intersection(laidNow.keys).filter { !$0.isSpace }
      func shownNow(_ key: PillButton) -> CGRect {
        rightView(key, fixed: fixed)?.layer?.presentation()?.frame ?? laidRightFrames[key] ?? .zero
      }
      for key in folding.union(unfolding).union(dotsStill ? [.overflow] : []) {
        let going = key == .overflow ? !wanted.contains(.overflow) : folding.contains(key)
        let side = going ? laidRightFrames : laidNow
        guard let at = side[key], let layer = rightView(key, fixed: fixed)?.layer else { continue }
        let others = stayers.subtracting([key])
        let before = others.filter { side[$0]!.maxX <= at.minX + 1 }.max { side[$0]!.maxX < side[$1]!.maxX }
        let after = others.filter { side[$0]!.minX >= at.maxX - 1 }.min { side[$0]!.minX < side[$1]!.minX }
        // The Extensions button's edge is that of what stays in it, which rides its trailing edge (`staysFrom`).
        func leading(_ key: PillButton) -> (from: CGFloat, to: CGFloat) {
          guard key == .extensions, let stays = extensionCluster?.staysFrom, let end = laidNow[key] else {
            return (shownNow(key).minX, laidNow[key]!.minX)
          }
          return (shownNow(key).maxX - (end.width - stays), end.minX + stays)
        }
        foldCuts.append((layer, at, going, before.map { (shownNow($0).maxX, laidNow[$0]!.maxX) }, after.map(leading), before, after))
      }
    }
    laidRightFrames = laidNow
    // What this row's "…" lists now, for the next layout's buttons coming out of it.
    let foldedKeys = (fold?.folded ?? []).compactMap(PillButton.init(item:))
    laidListed = Set(foldedKeys + Array(fixed.keys) + Array(ownViews.keys) + [.project, .extensions]).filter { !wanted.contains($0) && listed($0) }
    foldsExtensionsNow = foldsExtensions
    reportFoldAnchor()
    let hasRightButtons = !buttons.isEmpty
    layoutYourButtons(s, fold: fold, height: height)
    if !showsOwnButtons { tagOverflowAnchors(ButtonLayout.anchorIDs(barFolded)) }
    // The title: favicon (15 pt) 4 pt before the text, centered between the left and right controls while there's room.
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
          // A thread's chat: "Dew Agent · " in the breadcrumb's resting words (tertiary, primary on a strong band), its
          // words read first.
          let prefix: NSColor = ink?.strong == true ? .textPrimary : .textTertiary
          title.attributedStringValue = AgentThreadTitle.attributed(s.title, agentName: agentName, font: DewType.font(13, weight: .medium),
                                                                        color: .textPrimary, prefixColor: prefix)
        } else {
          title.stringValue = s.title
        }
        let size = title.intrinsicContentSize
        measuredTitle = CGSize(width: ceil(size.width), height: ceil(size.height))
        // The words' own width rounded up to the pixel (the label's is its cell's, with insets).
        measuredWords = (title.attributedStringValue.size().width * scale).rounded(.up) / scale
      }
      // Set again only when it isn't already: setting it marks the text field for display, so the title drew again.
      // (Not over a thread's title: the color would go over its quiet prefix too.)
      // The secondary, the primary hovered, in the words' own ink: an opacity on the label didn't show (its
      // `alphaValue` at 0.8 left its layer at 1, a mini-window's title at full ink: light 60 against the reference
      // capture's 89). A thread's title keeps it on the label.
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
        title.textColor = textOpacity < 1 ? NSColor.textSecondary : .textPrimary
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
    // With no page (`keepsEmptyRow`) no favicon either: the empty address shows nothing of a page.
    let hideFavicon = s.tabID == nil
    if favicon.isHidden != hideFavicon { favicon.isHidden = hideFavicon }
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
    // 4 pt wider and, centered, sat 2 pt left (measured 19 Nov).
    let textWidth = measuredWords
    // The breadcrumb: 13 pt medium, tertiary (secondary with the pointer on the pill's zones), 5 pt before the favicon.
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
    let leftMin = leftControlsWidth(s, showBack: showBack, showForward: showForward, showLeadingReload: showLeadingReload)
    let rightMin = bounds.width - right
    if laidMins?.left != leftMin || laidMins?.right != rightMin || laidProjectWidth != projectWidth {
      laidMins = (leftMin, rightMin)
      laidProjectWidth = projectWidth
      onMinimumWidthChange?()
    }
    let focusRoom: CGFloat = (s.focusSymbol != nil && !hideAddress) ? 24 : 0
    let trailingPad: CGFloat = hasRightButtons ? 8 : addressInset - buttonInset
    let room = hideAddress ? 0 : max(0, right - left - focusRoom - trailingPad)
    let groupWidth = min(natural, room)
    let crumbLeast = s.crumb.map { Breadcrumb.fixedWidth(icon: $0.icon) + Self.ellipsisWidth + 5 } ?? 0
    let shownCrumb = crumbWidth == 0 ? 0 : min(crumbWidth, max(crumbLeast, groupWidth - (15 + 4 + textWidth)))
    // Centered in the title's plate (from a plate's gap after the left-hand controls through copy link's end), clamped
    // between the left-hand controls and the right-hand buttons.
    let maxX = max(left, right - focusRoom - trailingPad - groupWidth)
    let plateStart = leftControlsEnd.map { $0 + gap } ?? 0
    let plateEnd = plateButtons?.maxX ?? (hasRightButtons ? right - gap : bounds.width)
    // In the sidebar's field a chat's name starts where an address does.
    let x = min(maxX, s.showsURL || (s.isChat && inSidebar) ? left : max(left, (plateStart + plateEnd) / 2 - groupWidth / 2))
    Self.setHidden(titleGroup, hideAddress || groupWidth <= 0)
    let snappedGroup = PixelSnap.snap(CGRect(x: x, y: 0, width: groupWidth, height: height), in: self)
    // Narrower on the bar's move: the title group keeps the width it had until the move is over, so its words stay drawn
    // (AppKit draws a view only inside its superview's frame: at the narrow frame they were cut at their end place on the
    // move's first frame, and the buttons slid across the gap), and a mask's edge closes in on its end's way, the edge the
    // buttons after it are cut by (design rule M14's cut). Once the move is over the group takes its place, and the
    // words their shortened text, in one layout. Wider, or turned back, it takes its width at once and its own end moves
    // away. Not with Reduce Motion or animations off (`FoldMotion.slides`): at once.
    let now = ProcessInfo.processInfo.systemUptime
    // A layout off the move that changes where it's going: there at once, as any.
    if let held = groupHeld, hideAddress || groupWidth <= 0 || (layoutMotion == nil && abs(held.to - snappedGroup.width) > 0.5) {
      groupHeld = nil
    }
    let shown = titleShown
    let layerDrawn = titleGroup.layer?.presentation()?.frame ?? titleGroup.frame
    let heldBefore = groupHeld
    if let motion = layoutMotion {
      let holds = FoldMotion.slides(motion) != nil && !titleGroup.isHidden && !titleGroup.frame.isEmpty
        && (titleGroup.layer?.mask == nil || titleGroup.layer?.mask === titleCut)
      let width = groupHeld?.width ?? titleGroup.frame.width
      if holds, let held = groupHeld, abs(held.to - snappedGroup.width) <= 0.5 {
        // Laid out again on the same move, going to the same width: held as it is, to the same end.
      } else if holds, snappedGroup.width < width - 0.5 {
        groupHolds &+= 1
        let serial = groupHolds
        groupHeld = (width, snappedGroup.width, serial)
        if let layer = titleGroup.layer {
          LayerMotion.after(motion, on: layer) { [weak self] in
            guard let self, self.groupHeld?.serial == serial else { return }
            self.groupHeld = nil
            self.needsLayout = true
          }
        }
      } else {
        groupHeld = nil
      }
    }
    var groupFrame = snappedGroup
    if let held = groupHeld { groupFrame.size.width = max(snappedGroup.width, held.width) }
    // Laid out again on the same move with its place and its cut unchanged: its way goes on as it is. Held, the same
    // only while it's going to the same end: held at the same width toward a new end (another narrowing before the move
    // is over), it goes on from where it shows its end, its edge toward the new one.
    let sameEnd = groupHeld.map { held in heldBefore.map { abs($0.to - held.to) <= 0.5 } ?? false } ?? true
    let laidAgain = titleGroup.frame == groupFrame && (groupHeld == nil) == (titleGroup.layer?.mask !== titleCut) && sameEnd
    // The title's end where it shows now, a gap after it: the edge that cuts what stands after it on the move.
    let titleDrawn = titleGroup.isHidden || titleGroup.frame.isEmpty || laidAgain ? nil : shown
    let titleEndShown = titleGroup.isHidden || titleGroup.frame.isEmpty ? nil : shown.maxX + Self.titleCutGap
    // A layout with no motion while the title still slides to the end it keeps (its words arriving after Back's spring
    // began, wider or narrower): it takes its new width, the change at its start, and its slide goes on, as the marker's
    // after it does, rather than stopping there with the marker still on its way over the words.
    let titleKeepsSliding = layoutMotion == nil && abs(titleGroup.frame.maxX - groupFrame.maxX) <= 0.5
      && (titleGroup.layer?.animationKeys() ?? []).contains { $0.hasPrefix("dew.") }
    let leftRunning = LayerMotion.leavesMotionsRunning
    LayerMotion.leavesMotionsRunning = leftRunning || titleKeepsSliding
    put(titleGroup, groupFrame)
    LayerMotion.leavesMotionsRunning = leftRunning
    // Moving together, the title is pushed by the last button that stays, as they are by each other.
    if let push, let drawn = titleDrawn, !titleGroup.isHidden, let layer = titleGroup.layer {
      let trailDistance = drawn.maxX - snappedGroup.maxX, leadDistance = drawn.minX - snappedGroup.minX
      let trail = pusher.map { push.pushed(trailDistance, by: $0.way, over: $0.distance) } ?? push.own(trailDistance)
      let way = RowPush.Way(lead: push.pushed(leadDistance, by: trail, over: trailDistance), trail: trail)
      if groupHeld != nil {
        // Held: its start on the title's way, its width kept (the mask's edge rides its end, below).
        let resize = layerDrawn.width - groupFrame.width
        push.move(layer, from: layerDrawn, to: groupFrame,
                  RowPush.Way(lead: way.lead, trail: push.left.indices.map { way.lead[$0] + resize * push.left[$0] }))
      } else {
        // From where it shows its end (a held one's mask edge, turned back): its own end takes over from the mask.
        push.move(layer, from: drawn, to: snappedGroup, way)
        cutTitle(from: nil)
      }
      push.record(titleGroup, way)
    }
    // Moving together, what stays before the title (the Not secure, profile and Incognito tags, the summary button) is
    // pushed by it, right to left, as the buttons after it are by each other: each stands still until the one after it
    // arrives a normal gap away, so none moves while Back, Forward or Reload are still going from under it. With the
    // title hidden, by the last button that stays.
    if let push {
      var before: (way: [CGFloat], distance: CGFloat)? = push.way(of: titleGroup).map { way in
        (way.lead, titleDrawn.map { $0.minX - snappedGroup.minX } ?? 0)
      } ?? (titleGroup.isHidden ? pusher : nil)
      for view in followers.reversed() where view !== titleGroup && !view.isHidden {
        guard let at = followersDrawn[ObjectIdentifier(view)], let layer = view.layer else { continue }
        let drawn = at.drawn, end = view.frame
        // Laid out again on the same move with its place unchanged: its way goes on as it is.
        guard at.laid != end else {
          before = nil
          continue
        }
        let trailDistance = drawn.maxX - end.maxX, leadDistance = drawn.minX - end.minX
        let trail = before.map { push.pushed(trailDistance, by: $0.way, over: $0.distance) } ?? push.own(trailDistance)
        let way = RowPush.Way(lead: push.pushed(leadDistance, by: trail, over: trailDistance), trail: trail)
        push.move(layer, from: drawn, to: end, way)
        push.record(view, way)
        before = (way.lead, leadDistance)
      }
    }
    let titleEnd = titleGroup.isHidden ? nil : titleEndShown.map { (from: $0, to: snappedGroup.maxX + Self.titleCutGap) }
    /// An edge's way in pill points, moving together: `end` plus what it still has to go.
    func path(_ end: CGFloat, _ way: [CGFloat]?) -> [CGFloat]? { way.map { $0.map { end + $0 } } }
    // Moving together, the title's end is where its drawing ends: its words, else its favicon (no words, or none shown),
    // with no gap after it, on its way from where it's drawn to where it ends. Its frame runs past what it draws. Words
    // that show at the end show from the move's start, cut by the title's own end (it clips them): its frame's end on
    // each frame once that's past where they start, its favicon's end before.
    let titleEndPath: [CGFloat]? = {
      // Not moving on this layout: where it is.
      guard titleEnd != nil, let push else { return nil }
      let trail = push.way(of: titleGroup)?.trail ?? push.own(0)
      let wordsEnd = groupWidth - shownCrumb - Self.wordsStart >= Self.ellipsisWidth
      let gapEnd = wordsEnd ? 0 : max(0, groupWidth - (shownCrumb + Self.faviconWidth))
      let drawnWidth = (titleDrawn ?? snappedGroup).width
      let wordsNow = !title.isHidden && !title.stringValue.isEmpty
      let gapNow = wordsNow ? 0 : max(0, drawnWidth - favicon.frame.maxX)
      if wordsEnd {
        let lead = push.way(of: titleGroup)?.lead ?? push.own(0)
        return push.left.indices.map { k in
          let start = snappedGroup.minX + lead[k], end = snappedGroup.maxX + trail[k]
          return end > start + shownCrumb + Self.wordsStart + 0.5 ? end : min(end, start + shownCrumb + Self.faviconWidth)
        }
      }
      return push.left.indices.map { k in snappedGroup.maxX + trail[k] - (gapEnd + (gapNow - gapEnd) * push.left[k]) }
    }()
    titleEndWay = titleEndPath
    // The held title's cut: its edge on the title end's way (the buttons after it cut by the same edge), else on the
    // move's curve; gone once the move is over, or at once when the group is no longer held.
    if groupHeld != nil, titleDrawn != nil, !titleGroup.isHidden, let motion = FoldMotion.slides(layoutMotion) {
      cutTitle(from: shown.maxX)
      if let push, let path = titleEndPath, let lead = push.way(of: titleGroup)?.lead {
        push.edge(titleCut, frame: groupFrame, riding: lead, to: path, margin: 40)
      } else {
        stopCutWhereShown()
        LayerMotion.set(titleCut, frame: titleCutFrame(width: snappedGroup.width), animation: motion)
      }
    } else if groupHeld == nil, titleGroup.layer?.mask === titleCut {
      if push == nil, let motion = FoldMotion.slides(layoutMotion), !titleGroup.isHidden {
        // Turned back on a curve that isn't sampled: the edge runs out to the group's end on it.
        stopCutWhereShown()
        LayerMotion.set(titleCut, frame: titleCutFrame(width: groupFrame.width), animation: motion)
        LayerMotion.after(motion, on: titleCut) { [weak self] in
          guard let self, self.groupHeld == nil else { return }
          self.cutTitle(from: nil)
        }
      } else {
        cutTitle(from: nil)
      }
    }
    if let push {
      /// An edge that isn't pushed on this layout (laid out again with its place unchanged): from where it shows now to
      /// where it goes, on the move's curve.
      func onCurve(_ edge: (from: CGFloat, to: CGFloat)) -> [CGFloat] { push.own(edge.from - edge.to).map { edge.to + $0 } }
      for cut in foldCuts {
        // Each edge on its own way: a button's that stays, else the title's end.
        let leftPath = cut.leftKey.flatMap { key in
          rightView(key, fixed: fixed).flatMap { view in laidNow[key].flatMap { path($0.maxX, push.way(of: view)?.trail) } }
        } ?? cut.left.map(onCurve) ?? titleEndPath
        let rightPath = cut.rightKey.flatMap { key in
          rightView(key, fixed: fixed).flatMap { view in
            laidNow[key].flatMap { end in
              key == .extensions ? path(end.minX + (extensionCluster?.staysFrom ?? 0), push.way(of: view)?.trail)
                : path(end.minX, push.way(of: view)?.lead)
            }
          }
        } ?? cut.right.map(onCurve)
        push.cut(cut.layer, frame: cut.frame, from: leftPath, to: rightPath, going: cut.going)
      }
    } else if let motion = layoutMotion {
      // A move whose curve can't be sampled: each edge from where it shows now to where it goes, on the move's curve.
      for cut in foldCuts {
        Self.cutByEdges(cut.layer, frame: cut.frame, left: cut.left ?? titleEnd, right: cut.right, going: cut.going, motion: motion)
      }
    }
    if !wiping.isEmpty {
      // The first of what follows the left-hand controls, at the edge it draws: on its way, or from where it shows now to
      // its place on the move's curve.
      let edge = followers.first { !$0.isHidden && followersShown[ObjectIdentifier($0)] != nil }
      let navEdge = edge.flatMap { edge in
        push.flatMap { push in
          push.way(of: edge).map { $0.lead.map { edge.frame.minX + $0 } }
            ?? followersShown[ObjectIdentifier(edge)].map { shown in push.own(shown - edge.frame.minX).map { edge.frame.minX + $0 } }
        }
      }
      wipeNav(wiping, edge: navEdge)
    }
    if incognitoTag.expanded || titleGroup.layer?.mask === titleCover { coverTitle(nil) }
    var addressTrailingEnd = snappedGroup.maxX
    let focusBox: CGFloat = 20
    if let symbol = s.focusSymbol, !hideAddress, right - (addressTrailingEnd + 4) >= focusBox {
      let color: NSColor = ink?.strong == true ? .textPrimary : .textSecondary
      if let image = SymbolImages.image(symbol, pointSize: 14, weight: .regular, color: color, appearance: appearance, scale: scale) {
        if (focusIndicator.contents as AnyObject?) !== image.image { focusIndicator.contents = image.image }
        if focusIndicator.contentsScale != scale { focusIndicator.contentsScale = scale }
        let fx = addressTrailingEnd + 4
        let frame = PixelSnap.snap(CGRect(x: fx + (focusBox - image.size.width) / 2, y: (height - image.size.height) / 2,
                                              width: image.size.width, height: image.size.height), in: self)
        placeMarker(frame, titleEnd: titleEnd)
        let host = CGRect(x: fx, y: 0, width: focusBox, height: height)
        if focusHost.frame != host { focusHost.frame = host }
        addressTrailingEnd = fx + focusBox
      }
      Self.setHidden(focusHost, false)
    } else {
      removeMarker(titleEnd: titleEnd)
      Self.setHidden(focusHost, true)
    }
    // The title's plate: from the left-hand controls (a plate's gap after reload) through copy link's end, 28 pt tall, the
    // local project's button and copy link inside it at its end, as wide in a mini-window as in the main window. The
    // title's zone (its click, tooltip, pointing hand) is the plate up to those buttons, a gap before them; over them
    // (`zones.right`) the plate stays lit and they take their own clicks. The band above and below stays draggable
    // (`TopBarChromeNSView`).
    if hideAddress || groupWidth <= 0 {
      zones.center = .zero
      zones.right = .zero
      plateRect = .zero
      titleArea.frame = .zero
      titleArea.handRect = .zero
    } else {
      let zoneMinX = leftControlsEnd.map { $0 + gap } ?? 0
      let zoneMaxX = hasRightButtons ? right - gap : bounds.width
      // In the sidebar the entire address field is a target, including its top and bottom padding.
      let plateHeight = inSidebar ? height : Metrics.topBarButtonHeight
      let plateY = (height - plateHeight) / 2
      let wide = CGRect(x: zoneMinX, y: plateY, width: max(0, zoneMaxX - zoneMinX), height: plateHeight)
      zones.center = wide
      if let plateButtons {
        zones.right = CGRect(x: zoneMaxX, y: plateY, width: max(0, plateButtons.maxX - zoneMaxX), height: plateHeight)
        plateRect = wide.union(zones.right)
      } else {
        zones.right = .zero
        plateRect = wide
      }
      if titleArea.frame != wide { titleArea.frame = wide }
      let cut = rowFade.leaving ? CGRect.null : wide.intersection(rowClip ?? wide)
      titleArea.handRect = cut.isNull || cut.isEmpty || s.isChat ? .zero
        : CGRect(x: cut.minX - wide.minX, y: wide.maxY - cut.maxY, width: cut.width, height: cut.height)
    }
    // Open stretch beside the centered address for `AgentEdgeLabel` / `ExtensionMarkerRoom`: pick the wider clear span.
    let leadStart = left
    let leadEnd = snappedGroup.minX - 8
    let trailStart = addressTrailingEnd + 8
    let trailEnd = right - 8
    let leadSpan = leadEnd - leadStart
    let trailSpan = trailEnd - trailStart
    if leadSpan >= trailSpan, leadSpan > 0 {
      trailingGapRange = leadStart...leadEnd
    } else if trailSpan > 0 {
      trailingGapRange = trailStart...trailEnd
    } else {
      trailingGapRange = nil
    }
    publishTitleGap(titleX: x, s)
    if shownCrumb > 0 { put(breadcrumb, CGRect(x: 0, y: 0, width: max(0, shownCrumb - 5), height: height)) }
    // On whole pixels (`PixelSnap`): centered in the 30 pt row, a 7.5 pt inset rounds.
    put(favicon, PixelSnap.snap(CGRect(x: shownCrumb, y: (height - Self.faviconWidth) / 2, width: Self.faviconWidth,
                                       height: Self.faviconWidth), in: titleGroup))
    let textHeight = measuredTitle?.height ?? 0
    // The label's frame takes its inset back on each side, so its words start 4 pt after the favicon.
    // A point more than the words need, so a width rounded under them never cuts the last letter off.
    let wordsRoom = max(0, groupWidth - shownCrumb - Self.wordsStart)
    var label = CGRect(x: shownCrumb + Self.wordsStart - Self.textInset, y: (height - textHeight) / 2,
                       width: wordsRoom + 2 * Self.textInset + 1, height: textHeight)
    // Narrower on the shell's curve (a right sidebar hidden, its buttons coming onto this band): the words keep the width
    // they had until the move is over, cut by the group's edge as it closes in, then truncate to the new one. Truncated
    // at once, the title went to its favicon on the move's first frame.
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
    // Held while its group is held too (`groupHeld`): the words shorten in the layout that narrows the group.
    let wordsHeld = now < titleHeldUntil || groupHeld != nil
    if wordsHeld { label.size.width = max(label.width, title.frame.width) }
    put(title, label)
    // No room for even an ellipsis: no words, the title hidden (the label drew a sliver of its truncation, a stroke
    // after the favicon).
    let squeezedOut = !wordsHeld && wordsRoom < Self.ellipsisWidth
    if title.isHidden != squeezedOut { title.isHidden = squeezedOut }
    if UIAnchors.underE2E {
      let words = CGRect(x: shownCrumb + Self.wordsStart, y: label.minY, width: min(textWidth, wordsRoom), height: label.height)
      if wordsProbe.frame != words { wordsProbe.frame = words }
      if wordsProbe.isHidden != title.isHidden { wordsProbe.isHidden = title.isHidden }
    }
    // The words as drawn inside `pressShrink` at rest: their own layer, in the primary at the text's opacity, scaled
    // 0.9999 about the favicon-and-title stack's center (measured: 0 px off the reference capture for three
    // titles, light; the group's 80 % stays the group's). Only a plain title shown whole, not held: else the label as
    // before.
    if let restTitle {
      let words = !s.showsURL && !miniWindow && !titlePress.isPressed && groupWidth >= natural && textHeight > 0 && !s.title.isEmpty
      restTitle.layer.isHidden = !words
      title.drawnByRestWords = words
      let stack = CGRect(x: shownCrumb, y: 0, width: Self.wordsStart + textWidth, height: height)
      let wordsFrame = CGRect(x: shownCrumb + Self.wordsStart, y: (height - textHeight) / 2, width: textWidth, height: textHeight)
      if words {
        // The label's own words, as measured (`measuredWords`): a thread not asked anything yet reads "New chat" there, not
        // its agent's name (`AgentThreadTitle.shown`); drawn from `s.title`, "Dew Agent" was cut to the width of "New chat".
        restTitle.update(title.attributedStringValue.string, size: DewType.size(13), weight: .medium, color: textOpacity < 1 ? NSColor.textSecondary : .textPrimary,
                         frame: wordsFrame, center: CGPoint(x: stack.midX, y: stack.midY), appearance: appearance, scale: scale,
                         animation: layoutMotion)
      } else {
        // Hidden (the title cut short, held, or the address shown): kept at this layout's place, at once, so the move that
        // shows the words again (a cut title whole once the sidebar hides) starts here, with the favicon.
        restTitle.place(frame: CGRect(origin: wordsFrame.origin, size: restTitle.layer.bounds.size),
                        center: CGPoint(x: stack.midX, y: stack.midY))
      }
      // The favicon's picture under the same scale about the same center (its layers, through the view layer's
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
      strike.update(strikethrough, over: title, color: .textSecondary, appearance: appearance)
      layoutFaviconSaturation(struck: strikethrough)
    }
    // The title's plate (`plateRect`), r6 (bare at rest, whisper-calm 6% hover / 10% pressed so wide URLs stay bare and
    // never read like an input box), lit over the title or its buttons, in the main window and a mini-window alike.
    let showsHoverPlate = !hideAddress && !plateRect.isEmpty
    if hoverFill.isHidden != !showsHoverPlate { hoverFill.isHidden = !showsHoverPlate }
    if showsHoverPlate {
      // Use the field's own edges and corner shape, including the space around Copy.
      hoverFill.frame = inSidebar ? bounds : plateRect
      if inSidebar {
        hoverFill.path = CGPath(roundedRect: hoverFill.bounds, cornerWidth: Metrics.appCornerRadius,
                                cornerHeight: Metrics.appCornerRadius, transform: nil)
      } else {
        hoverFill.path = Shapes.continuous(hoverFill.bounds, radius: Metrics.topBarButtonCornerRadius)
      }
      let hoverOpacity: CGFloat = ink?.strong == true ? 0.09 : 0.06
      let pressOpacity: CGFloat = ink?.strong == true ? 0.14 : 0.10
      let fill: CGFloat = hoverZone == .center || hoverZone == .right ? (pressingTitle ? pressOpacity : hoverOpacity) : 0
      let eases = shownHoverFill.map { $0 != fill } ?? false
      shownHoverFill = fill
      // color: a plate on the page's own band (ToolbarInk)
      LayerMotion.replace(hoverFill, "fillColor", to: NSColor.textPrimary.opacity(fill).cgColor(in: appearance),
                              animation: eases ? AnimationPolicy.app(.easeOut(duration: 0.1)) : nil)
    }
  }

  /// The page's marker after the title (its pane, typing, a video) leaving: it stands where it was while the title's end
  /// covers it, then hides.
  private var markerLeaving = false
  /// Each marker change: only the last one's end hides it.
  private var markerToken = 0

  /// The page's marker at `frame`, a few points after the title. Coming in on the layout's move, it stands at its place
  /// from the start, whole, and the title's trailing edge (`titleEnd`, where it shows now and where it goes) uncovers it
  /// as it passes, so it's never drawn over the title's words. Shown already, it moves with the title on the title's
  /// curve, Reduce Motion or not (the title still moves under it, on the Back and Forward spring). Coming without a move
  /// (or under Reduce Motion), at once.
  private func placeMarker(_ frame: CGRect, titleEnd: (from: CGFloat, to: CGFloat)?) {
    let arriving = focusIndicator.isHidden || markerLeaving
    markerLeaving = false
    markerToken &+= 1
    if !arriving, let motion = layoutMotion, AnimationPolicy.app.enabled {
      let drawn = (focusIndicator.presentation() ?? focusIndicator).frame
      let moves = focusIndicator.frame != frame
      LayerMotion.set(focusIndicator, frame: frame, animation: motion)
      // Moving together: with the title's end, and its own way to its place after it.
      if moves, let push = rowPush, let titleWay = push.way(of: titleGroup) {
        let distance = drawn.minX - frame.minX, titleDistance = titleWay.trail.first ?? 0
        let way = push.left.indices.map { titleWay.trail[$0] + (distance - titleDistance) * push.left[$0] }
        push.move(focusIndicator, from: drawn, to: frame, RowPush.Way(lead: way, trail: way))
      }
      return
    }
    guard let motion = FoldMotion.slides(layoutMotion) else {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      focusIndicator.mask = nil
      LayerMotion.set(focusIndicator, frame: frame, animation: nil)
      focusIndicator.isHidden = false
      CATransaction.commit()
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    LayerMotion.set(focusIndicator, frame: frame, animation: nil)
    focusIndicator.isHidden = false
    CATransaction.commit()
    if let push = rowPush, titleEnd != nil, let way = titleEndWay {
      push.cut(focusIndicator, frame: frame, from: way, to: nil, going: false)
      return
    }
    Self.cutByEdges(focusIndicator, frame: frame, left: titleEnd, right: nil, going: false, motion: motion)
  }

  /// The page's marker going: on the layout's move it stands where it is, whole, while the title's trailing edge
  /// (`titleEnd`) covers it as it passes, then hides; without a move (or under Reduce Motion), at once.
  private func removeMarker(titleEnd: (from: CGFloat, to: CGFloat)?) {
    guard !focusIndicator.isHidden, !markerLeaving else { return }
    markerToken &+= 1
    guard let motion = FoldMotion.slides(layoutMotion), window != nil else {
      focusIndicator.mask = nil
      focusIndicator.isHidden = true
      return
    }
    markerLeaving = true
    let token = markerToken
    if let push = rowPush, titleEnd != nil, let way = titleEndWay {
      push.cut(focusIndicator, frame: focusIndicator.frame, from: way, to: nil, going: true)
    } else {
      Self.cutByEdges(focusIndicator, frame: focusIndicator.frame, left: titleEnd, right: nil, going: true, motion: motion)
    }
    LayerMotion.after(motion, on: focusIndicator) { [weak self] in
      guard let self, self.markerToken == token, self.markerLeaving else { return }
      self.markerLeaving = false
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      self.focusIndicator.isHidden = true
      self.focusIndicator.mask = nil
      CATransaction.commit()
    }
  }

  /// The project's button in or out on `.transition(.opacity)`, under `animation` (the layout's curve; at once without
  /// one, or before the row's first layout). Folding into the "…" (`fades` false), it stays whole for the move while the
  /// edges beside it cover it, then hides, as when its page has none.
  private func fadeProject(in shown: Bool, animation: Animation?, fades: Bool = true) {
    project.show(shown, animation: laidButtons ? animation : nil, fades: fades)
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
    placeRowClipMask(at: clip)
    if layer.mask === rowClipMask {
      // Off only once nothing of the pill or its cut still moves: the hold above runs on the wall clock and gives up,
      // and a slowed window (developer mode's Slow motion) is still moving then.
      var stillMoving = [layer, rowClipMask].contains { ($0.animationKeys() ?? []).contains { $0.hasPrefix("dew.") } }
      // A layout with no motion while the card's edge still carries the cut (the bar laid out again mid-slide, the row
      // a little wider or narrower): the cut takes its new end and keeps sliding to it, rather than stopping there.
      let keepsSliding = !moving && stillMoving
      // Added to the root's own setting for its pass (a divider drag's), never cleared under it.
      let leftRunning = LayerMotion.leavesMotionsRunning
      LayerMotion.leavesMotionsRunning = leftRunning || keepsSliding
      LayerMotion.set(rowClipMask, frame: clip, animation: layoutMotion)
      LayerMotion.leavesMotionsRunning = leftRunning
      stillMoving = stillMoving || keepsSliding
      if !moving, !stillMoving {
        // The move that handed a cluster off is over, or was cut short by a change with none: it's gone with it. One still
        // on its own way out (a focus change's crossfade, which moves no cut) stays until its fade ends.
        for cluster in retiredClusters where !(cluster.layer?.animationKeys() ?? []).contains(where: { $0.hasPrefix("dew.") }) {
          cluster.removeFromSuperview()
          retiredClusters.removeAll { $0 === cluster }
        }
        if !cuts, rowClipSettles == nil { layer.mask = nil }
      }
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
    guard !miniWindow, !mirrorsFocus, let tab else { return false }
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

  /// The open horizontal stretch for `AgentEdgeLabel` and `ExtensionMarkerRoom` in window x; publishes the trailing
  /// free stretch beside the centered title so overlays never collide with nav or title.
  private func titleGap(titleX: CGFloat, _ s: Shown) -> (UUID, ClosedRange<CGFloat>?)? {
    guard !miniWindow, window != nil, let tabID = s.tabID else { return nil }
    let pillMinX = convert(CGPoint.zero, to: nil).x
    guard let range = trailingGapRange else { return (tabID, nil) }
    return (tabID, (pillMinX + range.lowerBound)...(pillMinX + range.upperBound))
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
    guard !shown.isChat else { return nil }
    if zones.center.contains(point) { return .center }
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
  /// is shown, else on the fast snap: the scheme coming in re-centers the address slowly; the title's 80 → 100 %
  /// quickly, the pointer coming onto the pill over a button included.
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
      // The plate's fill: 10 % held, 6 % hovered (`layout`), in the main window and a mini-window alike.
      needsLayout = true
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
  /// The press slides the page's card to trade places with the other pane's (`PageSlide`).
  private var slidingPage = false
  private var root: RootView? { sequence(first: self as NSView, next: \.superview).lazy.compactMap { $0 as? RootView }.first }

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
    slidingPage = false
  }

  // Pointer action: top-bar-drag
  override func mouseDragged(with event: NSEvent) {
    guard pressBegan, !carryingPage else { return }
    if slidingPage {
      guard let root, let tab else { return }
      // Over the sidebar the page is the sidebar's to drag: its row comes off the pointer there.
      if !root.movePageSlide(to: event.locationInWindow) {
        slidingPage = false
        carryingPage = app.dragController.beginAddressDrag(tab)
        if !carryingPage { pressBegan = false }
      }
      return
    }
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
      // Two pages open: anywhere on the address takes the page, its card with it, to trade places with the other one.
      if let tab, let root, root.beginPageSlide(tab, press: down.locationInWindow, pointer: event.locationInWindow) {
        slidingPage = true
        return
      }
      // The favicon and the words, not the workspace crumb before them.
      let start = titleGroup.frame.minX + favicon.frame.minX, end = titleGroup.frame.maxX
      let span = (start - 6)...max(start - 6, end + 6)
      if let tab, !shown.isChat, span.contains(convert(down.locationInWindow, from: nil).x),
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
    let began = pressBegan, carried = carryingPage || slidingPage
    if slidingPage { root?.dropPageSlide(at: event.locationInWindow) }
    slidingPage = false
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
      reportFoldAnchor()
      pressBegan = false
      titleDown = nil
      pressDown = nil
      carryingPage = false
      slidingPage = false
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
    reportFoldAnchor()
  }

  /// The title's click: the command bar edits (replaces) this page's address. A look at the address counts towards the
  /// website-name suggestion (`SuggestionSignal.addressChecked`). With no page (the sidebar's address in an empty
  /// workspace) it starts a New Page, as ⌘T does.
  private func editAddress() {
    guard let tab else {
      if keepsEmptyRow { app.actions.newPage() }
      return
    }
    guard !shown.isChat else { return }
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
  /// What the open site settings point at: the tag that opened them, if any; the title otherwise (`sitePopoverRect`).
  private weak var sitePopoverOpener: NSView?
  /// The page and site the popover is about: another page or site closes it (`.onChange(of: tab.url?.host())`, `tab.id`).
  private var sitePopoverFor: (tab: UUID, host: String?)?

  // Pointer action: top-bar-menu
  override func menu(for event: NSEvent) -> NSMenu? {
    guard let tab else { return nil }
    let host = tab.url?.host()
    let app = self.app
    // An extension's own page: the extension's settings, by its name (not on a private page).
    let extensionSettings = WebsitePreferences.extensionSettings(for: tab.url, app: app)
    let settingsTitle = extensionSettings?.title ?? "Settings for \(host ?? "this website")"
    let settingsEnabled = host != nil && app.commandSystem?.sitePreferences != nil && (extensionSettings == nil || app.privateProfile(of: tab) == nil)
    return Menus.menu((shown.isChat ? [] as [DewMenuItem] : [
      .button("Copy link" + (side ? " (side)" : "")) { [weak self] in self?.copyLinkNow() },
      .button("Edit link" + (side ? " (side)" : "")) { [weak app] in app?.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id))) },
      .divider,
      .button(settingsTitle, enabled: settingsEnabled) { [weak self] in
        self?.showSitePreferences()
      },
      .divider,
    ]) + (app.sidebarAddressSelected ? [] : [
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
    ]) + (showsOwnButtons ? [.divider, .button("Customize Buttons") { [weak app] in app?.customizeButtons() }] : []))
  }

  /// `commands.sitePreferencesPopover(host:isSideTab:privateProfile:pageProfile:pageURL:tabID:)`: the site's settings with
  /// its page tweaks and Website data, 350 pt wide, under the pill (`arrowEdge: .bottom`). Its arrow points at what opened
  /// it: `anchor` (the "Not secure" tag), else the title (the title's menu), or the pill's middle while no title shows.
  private func showSitePreferences(from anchor: NSView? = nil) {
    guard let tab, let host = tab.url?.host(), let commands = app.commandSystem, let sites = commands.sitePreferences, window != nil else { return }
    // An extension's own page: its camera and microphone in Website settings, by its name.
    if let extensionSettings = WebsitePreferences.extensionSettings(for: tab.url, app: app) {
      if app.privateProfile(of: tab) == nil { commands.env.modals.present(.preferencesList(host: extensionSettings.key)) }
      return
    }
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
    let content = SitePreferencesView(editor: editor, env: commands.env, app: app, showsWebsiteData: true, tabID: tab.id,
                                      connection: PageConnectionReadout.read(tab, app: app))
    // Show certificate: macOS's sheet over this pill's window (a mini-window's own), once the popover has closed.
    content.showCertificate = { [weak self, weak app] in
      guard let self, let app, let window = self.window, let tab = self.tab, let readout = PageConnectionReadout.read(tab, app: app) else { return }
      DispatchQueue.main.async { CertificateSheet.show(readout, over: window) }
    }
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
    sitePopoverOpener = anchor
    popover.show(relativeTo: sitePopoverRect(), of: self, preferredEdge: isFlipped ? .maxY : .minY)
    sitePopover = popover
    sitePopoverFor = (tab.id, host)
  }

  /// Where the site settings point: the middle of what opened them (`sitePopoverOpener`), else of the title, else of the
  /// pill while neither shows. Only across: the pill's whole height, so they hang at the same height whichever opened them.
  private func sitePopoverRect() -> CGRect {
    let opener = [sitePopoverOpener, titleGroup].compactMap { $0 }.first { !$0.isHidden && $0.superview === self && $0.frame.width > 0 }
    return opener.map { CGRect(x: $0.frame.minX, y: bounds.minY, width: $0.frame.width, height: bounds.height) } ?? bounds
  }

  private func followSitePopoverOpener() {
    guard let popover = sitePopover, popover.isShown, !popover.isClosing else { return }
    let rect = sitePopoverRect()
    if popover.positioningRect != rect { popover.positioningRect = rect }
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

  /// The address with "Show website address", and its width: the scheme only while the pointer is on the title (tertiary),
  /// the host (with a port that isn't the scheme's own: `AddressHost`) medium in secondary, the path, the query and
  /// fragment in tertiary (all primary on a strong band); body, one line. Each part (scheme, host, path, query, fragment) is measured alone and
  /// sized up to the whole pixel, and placed at the sum of those before it, no kerning from one to the next. One string
  /// here, so each part's last letter carries the kern that puts the next where it starts (measured 19 Nov: one run
  /// of text came out 3 pt narrower, its parts drifting).
  private func urlTitle(_ url: URL?, hovering: Bool, scale: CGFloat) -> (NSAttributedString, CGFloat) {
    let regular = DewType.font(13), medium = DewType.font(13, weight: .medium)
    func ink(_ level: NSColor) -> NSColor { self.ink?.strong == true ? .textPrimary : level }
    let out = NSMutableAttributedString()
    guard let url, let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      out.append(NSAttributedString(string: url?.absoluteString ?? "", attributes: [.font: regular, .foregroundColor: NSColor.textPrimary]))
      return (out, out.size().width)
    }
    var parts: [NSAttributedString] = []
    if hovering, let scheme = comps.scheme { parts.append(NSAttributedString(string: "\(scheme)://", attributes: [.font: regular, .foregroundColor: ink(.textTertiary)])) }
    parts.append(NSAttributedString(string: AddressHost.text(comps), attributes: [.font: medium, .foregroundColor: ink(.textSecondary)]))
    // Two pages can share a host. Keep the path visible when switching between them.
    if inSidebar, !mirrorsFocus, !hovering, comps.host != nil {
      return (parts[0], parts[0].size().width)
    }
    // Decoded, each on one line (`AddressHost.oneLine`): `%0A` in a query drawn as a line break stacked the address in lines.
    if !comps.path.isEmpty && comps.path != "/" {
      parts.append(NSAttributedString(string: AddressHost.oneLine(comps.path), attributes: [.font: regular, .foregroundColor: ink(.textTertiary)]))
    }
    if let q = comps.query { parts.append(NSAttributedString(string: "?\(AddressHost.oneLine(q))", attributes: [.font: regular, .foregroundColor: ink(.textTertiary)])) }
    if let f = comps.fragment { parts.append(NSAttributedString(string: "#\(AddressHost.oneLine(f))", attributes: [.font: regular, .foregroundColor: ink(.textTertiary)])) }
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

/// A 16 pt Back or Forward arrow in the band's icon ink, on a 28×28 r6 plate that shows
/// hovered (8 %) and held (14 %); held, the glyph shrinks to 0.97 and springs back. Its clicks, hold and hover come from
/// its surface (`TopBarHistoryButtonNSView`): a click navigates, holding 0.5 s opens the history menu (the release is
/// then swallowed), dragged out it no longer looks held.
@MainActor
final class NavButton: NSView {
  /// Enabled to an assistive app only when history navigation is available (unavailable arrows report disabled).
  override func isAccessibilityEnabled() -> Bool { isEnabled }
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
  var isEnabled = true {
    didSet {
      guard isEnabled != oldValue else { return }
      surface.isEnabled = isEnabled
      if !isEnabled {
        hovering = false
        pressing = false
      }
      Pointer.refresh(self)
      needsLayout = true
    }
  }
  fileprivate let symbol: String
  private let plate = StillLayer()
  private let glyph = StillLayer()
  private let scaleLayer = StillLayer()
  private let editLayer = StillLayer()
  private var edit = (scale: CGFloat(1), shift: CGFloat(0))
  private let surface = TopBarHistoryButtonNSView()
  private var hovering = false
  private var pressing = false
  private var leaving = false
  private var generation = 0

  /// Shown, or on its way in (not gone, not leaving).
  var isShown: Bool { !isHidden && !leaving }

  init(forward: Bool) {
    symbol = forward ? "arrow.right" : "arrow.left"
    super.init(frame: .zero)
    wantsLayer = true
    isHidden = true
    plate.cornerRadius = Metrics.topBarButtonCornerRadius
    plate.cornerCurve = .continuous
    plate.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(plate)
    scaleLayer.addSublayer(glyph)
    editLayer.addSublayer(scaleLayer)
    layer?.addSublayer(editLayer)
    surface.autoresizingMask = [.width, .height]
    addSubview(surface)
    surface.onHover = { [weak self] inside in
      guard let self else { return }
      self.hovering = inside && self.isEnabled
      self.applyScale(pressChanged: false)
    }
    surface.onPress = { [weak self] pressed in
      guard let self else { return }
      self.pressing = pressed && self.isEnabled
      self.applyScale(pressChanged: true)
    }
    surface.onClick = { [weak self] in
      guard let self, self.isEnabled else { return }
      self.action?()
    }
    surface.onLongPress = { [weak self] view, event in
      guard let self, self.isEnabled else { return }
      self.longPress?(view, event)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(forward ? "Forward" : "Back")
    Pointer.button(self) { [weak self] in self?.isEnabled ?? false }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func isAccessibilityElement() -> Bool { super.isAccessibilityElement() && !leaving }
  override func hitTest(_ point: NSPoint) -> NSView? { leaving ? nil : super.hitTest(point) }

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

  /// "Your buttons" while customizing: back and forward at `scale` together, about their pair's center (`shift`: this
  /// one's move toward it). Starting and ending customizing crossfade: the glyph at its old size fades out over the new
  /// one fading in, on `animation`, rather than shrinking. A change of the shift alone (the pair gained or lost one)
  /// moves it on `animation`.
  func setEditScale(_ scale: CGFloat, shift: CGFloat, animation: Animation?) {
    guard scale != edit.scale || shift != edit.shift else { return }
    let crossfade = scale != edit.scale
    edit = (scale, shift)
    let transform = CATransform3DScale(CATransform3DMakeTranslation(shift, 0, 0), scale, scale, 1)
    // `animation` already plays at the app's length (the pill's layout motion): as given (design rule M1).
    guard crossfade, let motion = AnimationPolicy.app.enabled ? animation : nil, let root = layer, !isHidden else {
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
    plate.frame = bounds
    plate.cornerRadius = Metrics.topBarButtonCornerRadius
    editLayer.bounds = CGRect(origin: .zero, size: bounds.size)
    editLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
    scaleLayer.bounds = CGRect(origin: .zero, size: bounds.size)
    scaleLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
    CATransaction.commit()
    updatePlate(animated: false)
    let color: NSColor
    if isEnabled {
      color = ink?.strong == true ? .textPrimary : .textSecondary
    } else if let ink {
      // On the page's own band the disabled glyph is the primary words at the band's own opacity (`ToolbarInk`), the
      // least that still reads at 3:1 there: a fixed level can fall under it on a mid-tone band.
      // color: a disabled glyph on the page's own band (ToolbarInk)
      color = NSColor.textPrimary.opacity(ink.disabledIconOpacity())
    } else {
      color = .textDisabled
    }
    guard let image = SymbolImages.image(symbol, pointSize: Metrics.topBarSymbolSize, color: color, appearance: effectiveAppearance,
                                        scale: window?.backingScaleFactor ?? 2) else { return }
    image.apply(to: glyph)
    PixelSnap.place(glyph, CGRect(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2,
                                      width: image.size.width, height: image.size.height), in: self)
  }

  override func viewDidHide() {
    super.viewDidHide()
    hovering = false
    updatePlate(animated: false)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      hovering = false
      updatePlate(animated: false)
    }
  }

  private func updatePlate(animated: Bool) {
    let opacity: Double
    if !isEnabled {
      opacity = 0
    } else if pressing {
      opacity = ink?.pressPlateOpacity ?? 0.14
    } else if hovering {
      opacity = ink?.hoverPlateOpacity ?? 0.08
    } else {
      opacity = 0
    }
    // color: a plate on the page's own band (ToolbarInk)
    let fill = NSColor.textPrimary.opacity(opacity).cgColor(in: effectiveAppearance)
    LayerMotion.replace(plate, "backgroundColor", to: fill,
                        animation: animated ? AnimationPolicy.app(.easeOut(duration: 0.1)) : nil)
  }

  /// The plate's hover and press (0.1 s ease-out); held, the glyph at 0.97, the let-go on response 0.2, damping 0.5.
  private func applyScale(pressChanged: Bool) {
    guard !leaving else { return }
    updatePlate(animated: true)
    let scale: CGFloat = pressing ? 0.97 : 1
    let animation: Animation = pressChanged && !pressing ? .spring(response: 0.2, dampingFraction: 0.5) : .easeOut(duration: 0.1)
    LayerMotion.set(scaleLayer, "transform.scale", to: scale, animation: AnimationPolicy.app(animation))
  }

  /// Shown again, under `animation`: from nothing at its center, scaling up and fading in; at once without one. Under a
  /// still pointer it's hovered, as a tracking surface reports when it comes into its window.
  func appear(animation: Animation?) {
    generation += 1
    leaving = false
    isHidden = false
    hovering = false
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
  /// with no tooltip. `fades` false: it stays as drawn, taking no clicks (something else covers it as it goes, the
  /// title's edge), and is hidden once `animation` is over.
  func disappear(animation: Animation?, fades: Bool = true) {
    generation += 1
    // Leaving first: the hover's and press's ends below don't spring the glyph back as it goes.
    leaving = animation != nil && layer != nil
    surface.cancelPress()
    surface.setHovering(false)
    pressing = false
    hovering = false
    guard leaving, let animation, let layer else {
      leaving = false
      isHidden = true
      return
    }
    let current = generation
    guard fades else {
      return LayerMotion.after(animation, on: layer) { [weak self] in
        guard let self, self.generation == current, self.leaving else { return }
        self.leaving = false
        self.isHidden = true
      }
    }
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

/// A title pill's icon button: a 16 pt regular glyph in the band's icon ink (the accent while `highlighted`), on a 28×28
/// r6 plate that shows hovered (8 %), open (10 %) and held (14 %). A button to accessibility, named by its symbol.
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
  /// In the accent at rest too (`TitleBarIconButton.highlighted`: the translator, PiP, width-fit, active focus).
  var highlighted = false { didSet { if highlighted != oldValue { needsLayout = true } } }
  /// Its popover is open (the overflow "…"): the plate shows at 10 %.
  var isOpen = false { didSet { if isOpen != oldValue { needsLayout = true } } }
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
  private let plate = StillLayer()
  private let glyph = StillLayer()
  private var tracking: NSTrackingArea?
  private var hovering = false
  private var pressed = false
  private var shownPlateOpacity: Double?
  /// Held, the glyph shrinks to 0.97 and springs back.
  private let platePress = PressBounce(scale: 0.97)
  /// `.transition(.opacity)`: it fades in and out with its pill's layout.
  private let fade = OpacityTransition()

  /// Shown, or on its way in (not gone, not fading out).
  var isShown: Bool { fade.isShown(self) }

  /// Shown or hidden under `animation` (`.transition(.opacity)`). Gone, it's no longer hovered: shown again, it starts
  /// unhovered. `fades` false: leaving, it stays as drawn until `animation` is over (`OpacityTransition`).
  func show(_ on: Bool, animation: Animation?, fades: Bool = true) {
    fade.show(self, on, animation: animation, fades: fades) { [weak self] in
      guard let self, self.hovering else { return }
      self.hovering = false
      self.needsLayout = true
    }
    // Shown again whole, by its layer: still dimmed while it can't run.
    if on, !isEnabled, animation == nil, let layer { LayerMotion.set(layer, "opacity", to: 0.5, animation: nil) }
  }

  init(symbol: String) {
    self.symbol = symbol
    super.init(frame: .zero)
    wantsLayer = true
    plate.cornerRadius = Metrics.topBarButtonCornerRadius
    plate.cornerCurve = .continuous
    plate.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(plate)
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

  override var isHidden: Bool {
    didSet { if oldValue, !isHidden { needsLayout = true } }
  }

  override func layout() {
    super.layout()
    // Hidden (a button the page's row has no room or use for), it draws nothing: its glyph waits until it shows
    // (`isHidden`), rather than drawn in every new ink or look it's given meanwhile.
    guard !isHidden else { return }
    let appearance = effectiveAppearance
    plate.frame = bounds
    plate.cornerRadius = Metrics.topBarButtonCornerRadius
    let plateOpacity: Double = !isEnabled ? 0
      : pressed ? (ink?.pressPlateOpacity ?? 0.14)
      : isOpen ? (ink?.openPlateOpacity ?? 0.10)
      : hovering ? (ink?.hoverPlateOpacity ?? 0.08) : 0
    let changed = shownPlateOpacity.map { $0 != plateOpacity } ?? false
    shownPlateOpacity = plateOpacity
    // color: a plate on the page's own band (ToolbarInk)
    LayerMotion.replace(plate, "backgroundColor", to: NSColor.textPrimary.opacity(plateOpacity).cgColor(in: appearance),
                        animation: changed ? AnimationPolicy.app(.easeOut(duration: 0.1)) : nil)
    // A neutral plate on hover; the accent for active (`highlighted`) states only.
    let color: NSColor = highlighted ? Ink.accent(accent, on: ink, appearance: appearance)
      : (ink?.strong == true ? NSColor.textPrimary : .textSecondary)
    let glyphPointSize = Metrics.topBarSymbolSize
    let glyphWeight: NSFont.Weight = .regular
    let chosenSpec: IconSpec? = { if case .symbol? = chosen.icon { return nil }; return chosen.spec(for: symbol) }()
    // Design exception I1: the person's own icon, an emoji among them: theirs, as a workspace's icon is.
    if let icon = icon ?? chosenSpec {
      let scale = window?.backingScaleFactor ?? 2
      let box: CGFloat = icon.isIconLike ? 0 : 16
      guard let drawn = IconGlyph.draw(icon, .init(color: color, fontSize: glyphPointSize, weight: glyphWeight, size: box,
                                                       height: box, imageCornerRadius: 3),
                                           cache: nil, offline: true, appearance: appearance, scale: scale) else { return }
      drawn.apply(to: glyph)
      glyph.contentsScale = scale
      let size = drawn.frame.size
      PixelSnap.place(glyph, CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                        width: size.width, height: size.height), in: self)
      return
    }
    let scale = window?.backingScaleFactor ?? 2
    guard let image = SymbolImages.image(chosen.symbolName(for: symbol) ?? symbol, pointSize: glyphPointSize, weight: glyphWeight, color: color, appearance: appearance,
                                        scale: scale) else { return }
    image.apply(to: glyph)
    PixelSnap.place(glyph, CGRect(origin: image.origin(centeredIn: bounds, scale: scale), size: image.size), in: self)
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
  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }
    pressed = true
    platePress.down(self)
    needsLayout = true
  }
  // Pointer action: none — a button
  override func mouseDragged(with event: NSEvent) {
    guard isEnabled else { return }
    let inside = bounds.contains(convert(event.locationInWindow, from: nil))
    if pressed != inside { pressed = inside; needsLayout = true }
    platePress.dragged(event, in: self)
  }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    let was = pressed
    pressed = false
    platePress.up(self)
    needsLayout = true
    if was, isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }
}

/// ToolbarInk's color choices on NSColor.
@MainActor
enum Ink {
  /// `accent` at `opacity` on the band where it reaches 3:1 over every point of it, else the band's primary ink.
  static func accent(_ accent: NSColor, on ink: ToolbarInk?, appearance: NSAppearance, opacity: Double = 1) -> NSColor {
    // color: the accent faded on the page's own band (ToolbarInk), as its plates are
    guard let ink, let bandAppearance = NSAppearance(named: ink.isDark ? .darkAqua : .aqua) else { return accent.opacity(opacity) }
    let reads = accent.srgbRGBA(for: bandAppearance).minimumContrast(over: ink.backgrounds, opacity: opacity) >= Contrast.icon
    // color: the accent faded on the page's own band (ToolbarInk), as its plates are
    return reads ? accent.opacity(opacity) : opacity < 1 ? NSColor.textSecondary : .textPrimary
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
  private var ink: NSColor = .textPrimary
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
  /// The pill lays the title's click area (the whole center zone) over the breadcrumb, so a click on the workspace name
  /// edits the address; the breadcrumb's own button never gets one. The click falls to the pill.
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  /// What it was last drawn for: the top bar lays out on every shell change, and redrawing the icon and setting the
  /// name's color each time was a share of a toggle's commit (a trace: 2 ms).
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
    let ink: NSColor = opacity >= 1 ? .textPrimary : opacity >= 0.7 ? .textSecondary : .textTertiary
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
    // Its bitmap 1:1 on whole pixels (`PixelSnap`): centered in its box, it sat half a pixel left.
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
    // center (the whole breadcrumb). Not while held, nor with the name cut short.
    guard restWords.count == 2 else { return }
    let words = !press.isPressed && fits && !name.stringValue.isEmpty
    let k = RestScaledWords.restScale
    let center = CGPoint(x: bounds.midX, y: bounds.midY)
    if words {
      let p = icon.position
      icon.position = CGPoint(x: center.x + k * (p.x - center.x), y: center.y + k * (p.y - center.y))
    }
    icon.setAffineTransform(words ? CGAffineTransform(scaleX: k, y: k) : .identity)
    name.alphaValue = words ? 0 : 1
    slash.alphaValue = words ? 0 : 1
    let scale = window?.backingScaleFactor ?? 2
    for (rest, (label, size)) in zip(restWords, [(name, DewType.size(13)), (slash, DewType.size(15))]) {
      rest.layer.isHidden = !words
      guard words else { continue }
      rest.update(label.stringValue, size: size, weight: .medium, color: ink, frame: label.frame.insetBy(dx: 2, dy: 0), center: center,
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

/// The top bar's "Incognito" tag (`IncognitoTag`): the incognito symbol (12.5 pt, 13 pt wide), 7 pt in each side, 21 pt
/// tall, in `#d9d1ff` on fig at 16 % (r5). The pointer resting on it for a cut-off text's wait (`DewToolTipTiming`'s
/// `.reveal`: 0.8 s, 1.5 s with "Reduce hints") grows it to show "Incognito" (11.5 pt semibold, 5 pt after the symbol)
/// over the title, which stays where it is (`TitlePill.incognitoTagExpanded`); the pointer leaving it, a click, a key
/// or a scroll puts it back. VoiceOver reads "Incognito" either way. It never takes a click: the title's zone under it
/// does.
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
  /// Its width at rest: the symbol, 7 pt in each side.
  static let width: CGFloat = 7 + symbolWidth + 7
  /// `y` (from the tag's top) on a whole pixel, a half one rounding toward the top.
  private static func upward(_ y: CGFloat, scale: CGFloat) -> CGFloat { (y * scale - 0.5).rounded(.up) / scale }

  /// The word's own width (unrounded).
  static var wordWidth: CGFloat { ("Incognito" as NSString).size(withAttributes: [.font: DewType.font(fontSize, weight: .semibold)]).width }
  /// Its width showing its word: the symbol and "Incognito" 5 pt apart, 7 pt in each side.
  static var expandedWidth: CGFloat { 7 + symbolWidth + 5 + ceil(wordWidth) + 7 }
  /// Grown to show its word (the pointer rested on it).
  private(set) var expanded = false
  var shownWidth: CGFloat { expanded ? Self.expandedWidth : Self.width }
  /// Its pill sizes it and covers the title under it as `expanded` changes.
  var onExpand: (() -> Void)?
  private let symbol = StillLayer()
  private let label = Label(labelWithString: "Incognito")
  private var tracking: NSTrackingArea?
  private var waiting: DispatchWorkItem?
  /// While grown: a click, a key or a scroll anywhere in the app puts it back.
  private var monitor: Any?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 5
    layer?.cornerCurve = .continuous
    // The word shows as the tag grows over it.
    layer?.masksToBounds = true
    layer?.addSublayer(symbol)
    DewType.track(label, Self.fontSize, weight: .semibold)
    // `.accessibilityElement(children: .combine)`: the tag is one element, its word no text of its own.
    label.setAccessibilityElement(false)
    label.wantsLayer = true
    label.layer?.opacity = 0
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityLabel("Incognito")
    setAccessibilityIdentifier("topbar.incognitoTag")
    ViewAnchors.tag(self, "topbar.incognitoTag")
  }

  override func accessibilityPerformShowMenu() -> Bool { TitlePill.showMenu(from: self) }
  override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
    selector == #selector(accessibilityPerformShowMenu) ? TitlePill.pill(of: self) != nil : super.isAccessibilitySelectorAllowed(selector)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — resting on it shows its word
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — shows the tag's word, as a tooltip would
  override func mouseEntered(with event: NSEvent) {
    waiting?.cancel()
    let delay = DewToolTipTiming().delay(for: .reveal, reduceHints: DewToolTipCenter.shared.reduceHints, now: 0)
    let item = DispatchWorkItem { [weak self] in self?.setExpanded(true) }
    waiting = item
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
  }

  // Pointer action: none — puts the tag's word away, as a tooltip goes
  override func mouseExited(with event: NSEvent) { setExpanded(false) }
  override func viewDidHide() {
    super.viewDidHide()
    setExpanded(false)
  }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil { setExpanded(false) }
  }

  /// Grows it to show its word, or puts it back to its hat (the pointer's rest and its leaving; a test drives it).
  func setExpanded(_ on: Bool) {
    waiting?.cancel()
    waiting = nil
    guard on != expanded, !on || (window != nil && !isHiddenOrHasHiddenAncestor) else { return }
    expanded = on
    if on {
      // Pointer action: none — any click, key or scroll puts the word away, as it does a tooltip
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) {
        [weak self] event in
        self?.setExpanded(false)
        return event
      }
    } else if let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
    }
    onExpand?()
  }

  /// Its word fading in as it grows, out as it goes back (`TitlePill.incognitoTagExpanded`'s move).
  func showWord(animation: Animation?) {
    guard let layer = label.layer else { return }
    LayerMotion.set(layer, "opacity", to: expanded ? 1 : 0, animation: animation)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    layer?.backgroundColor = InkGlass.tag.cgColor(in: appearance)
    label.textColor = InkGlass.tagText
    let scale = window?.backingScaleFactor ?? 2
    // 7 pt in, the word 5 pt after the symbol.
    let start: CGFloat = 7
    if let image = SymbolImages.image(DewSymbol.incognito.rawValue, pointSize: 12.5, color: InkGlass.tagText, appearance: appearance,
                                     scale: window?.backingScaleFactor ?? 2) {
      image.apply(to: symbol)
      // Its bitmap 1:1 on whole pixels (`PixelSnap`), a half pixel going up: the glyph and word sit a pixel higher
      // than a center rounded down the tag (19 Nov: both measured 0.85 px under the reference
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
/// chip, the title's hover): the primary at 6 % (10 % under the pointer), a 6 pt dot in the profile's own color
/// (design rule X15) and its name (11.5 pt medium, at most 110 pt, cut at its end) 5 pt apart, in the primary at 75 %
/// (all of it under the pointer). The dot sits on the middle of the name's capitals (half the cap height up from the
/// baseline, design rule S6). A click, a VoiceOver press or "show menu" lists the page menu's Profile choices under it; held, it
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
    /// In the dot's place, an SF Symbol in the words' ink: the connection's tag (`ConnectionStatus.Tag`), not a profile.
    var symbol: String? = nil
    /// The words and symbol in the failure color (a certificate that isn't valid), with the words (design rule C6).
    var alert = false
  }

  static let leading: CGFloat = 2
  static let fontSize: CGFloat = 11.5
  static let dot: CGFloat = 6
  /// A symbol in the dot's place: an inline mark's 12 pt (design rule S9's table: 12 inline mark).
  static let symbolSize: CGFloat = 12
  static let nameMax: CGFloat = 110
  private static var font: NSFont { DewType.font(fontSize, weight: .medium) }

  /// The page's own profile when it shows one: the switch on, a profile other than its workspace's.
  static func shown(_ tab: BrowserTab, app: AppState) -> Shown? {
    app.library.shownOwnProfile(of: tab).map { Shown(name: $0.name, color: $0.color) }
  }

  /// The page's "Not secure" tag, for a page that isn't (`ConnectionStatus.tag`): plain http in the neutral ink, a
  /// certificate the person continued past in the failure color. None beside a warning page: it says so itself.
  static func connection(_ tab: BrowserTab, app: AppState) -> Shown? {
    guard !tab.isNativePage else { return nil }
    let live = tab.liveState
    // A page showing its error card (a certificate's, or the one for a site with no https) says it already.
    let showsWarning = AgentErrorCard.shows(live.loadState.error)
    guard let tag = ConnectionStatus.tag(url: tab.url, passedCertificateError: live.passedCertificateError, showsWarning: showsWarning) else {
      return nil
    }
    return Shown(name: ConnectionStatus.Tag.words, color: .blue, symbol: "lock.slash", alert: tag == .certificateError)
  }

  private static func nameWidth(_ name: String) -> CGFloat {
    min(nameMax, ceil((name as NSString).size(withAttributes: [.font: font]).width))
  }
  /// The dot's (or symbol's) width.
  private static func leadWidth(_ shown: Shown) -> CGFloat { shown.symbol == nil ? dot : symbolSize }
  static func width(_ shown: Shown) -> CGFloat { 7 + leadWidth(shown) + 5 + nameWidth(shown.name) + 7 }
  /// Its room in the pill: nothing without one, else its width and the 2 pt before it.
  static func room(_ shown: Shown?) -> CGFloat { shown.map { leading + width($0) } ?? 0 }

  var action: (() -> Void)?
  private var shown: Shown?
  private let dotLayer = StillLayer()
  private let label = Label(labelWithString: "")
  private var tracking: NSTrackingArea?
  private var hovering = false { didSet { if hovering != oldValue { needsLayout = true } } }
  var levels: ThemeLevels = .fixed { didSet { if levels != oldValue { needsLayout = true } } }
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
    setAccessibilityLabel(shown.symbol == nil ? "Page profile: \(shown.name)" : shown.name)
    setAccessibilityRole(shown.symbol == nil ? .popUpButton : .button)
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
    let ink = shown.alert ? NSColor.alertRed : (hovering ? NSColor.textPrimary : .textSecondary)
    label.textColor = ink
    let ls = label.intrinsicContentSize
    let lead = Self.leadWidth(shown)
    // The label's 2 pt inset before its words (NSTextField's cell) taken back.
    label.frame = PixelSnap.snap(CGRect(x: 7 + lead + 5 - 2, y: (bounds.height - ls.height) / 2,
                                        width: Self.nameWidth(shown.name) + 4, height: ls.height), in: self)
    let scale = window?.backingScaleFactor ?? 2
    // Design rule S6: the dot's (or symbol's) middle on the middle of the name's capitals (half the cap height above the
    // baseline; a profile's name most often starts with one, "Not secure" does), on whole pixels.
    let middle = label.frame.minY + label.firstBaselineOffsetFromTop - Self.font.capHeight / 2
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.backgroundColor = (hovering ? levels.background3Glass : levels.background2Glass).cgColor(in: appearance)
    if let symbol = shown.symbol {
      dotLayer.backgroundColor = nil
      dotLayer.cornerRadius = 0
      if let drawn = IconGlyph.draw(.symbol(symbol), .init(color: ink, fontSize: 10, weight: .semibold, size: Self.symbolSize, height: Self.symbolSize),
                                    cache: nil, offline: true, appearance: appearance, scale: scale) {
        drawn.apply(to: dotLayer)
        dotLayer.frame = drawn.frame.offsetBy(dx: 7, dy: Pixel.round(middle - Self.symbolSize / 2, scale: scale))
      }
    } else {
      dotLayer.contents = nil
      dotLayer.cornerRadius = Self.dot / 2
      // Design exception X15: the dot is the profile's own color, under 3:1 for pale ones; its name sits beside it.
      dotLayer.backgroundColor = color.cgColor(in: appearance)
      dotLayer.frame = CGRect(x: 7, y: Pixel.round(middle - Self.dot / 2, scale: scale), width: Self.dot, height: Self.dot)
    }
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
