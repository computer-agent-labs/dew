import AppKit
import DewCore
import SwiftUI

/// The needs-you cards at a window's top right, in their own
/// `NSHostingView` beside the window's root, above the modal layer and under the command layer, as the toast layer is
/// (`ToastLayer`): a card's change lays out only this layer. It takes clicks and hover only inside the cards'
/// frames (`NeedsYouHitBox`, as `ToastHitBox`), so a page under it gets every click beside them and none through them;
/// the engine asks it what a page's mouse event is over (`dewLayerOverContent`).
@MainActor
enum NeedsYouCornerLayer {
  static func install(root content: NSView, anchor: NSView?, app: AppState) -> NSView? {
    guard let frameView = content.superview else { return nil }
    let hitArea = NeedsYouHitBox()
    let host = NeedsYouHostingView(rootView: NeedsYouLayerRoot(app: app, hitArea: hitArea))
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.hitArea = hitArea
    hitArea.host = host
    host.frame = content.frame
    host.autoresizingMask = [.width, .height]
    host.identifier = .dewLayerOverContent
    frameView.addSubview(host, positioned: .above, relativeTo: anchor ?? content)
    app.services.needsYou.cornerLayers.add(host)
    return host
  }
}

/// The card frames the layer takes clicks in (top-left origin, the layer's coordinates); not observed.
@MainActor
final class NeedsYouHitBox {
  var rects: [CGRect] = []
  /// The layer: the cards slide in on it when the first comes up (`NeedsYouHostingView.slideIn`).
  weak var host: NeedsYouHostingView?
}

final class NeedsYouHostingView: NSHostingView<NeedsYouLayerRoot> {
  var hitArea = NeedsYouHitBox()

  override func hitTest(_ point: NSPoint) -> NSView? {
    let rects = hitArea.rects
    guard !rects.isEmpty else { return nil }
    var local = convert(point, from: superview)
    if !isFlipped { local.y = bounds.height - local.y }
    guard rects.contains(where: { $0.contains(local) }) else { return nil }
    return super.hitTest(point)
  }

  private static let slideKey = "dew.needsYou.slide"

  /// The cards come in from the window's trailing edge, on the toasts' spring (`ToastHostingView.makeSpring`)
  /// in Core Animation (design rules M1, M13): the model is at rest at once, so hit testing sees the end. None with Allow Animations off
  /// or Reduce Motion (design rule M7).
  func slideIn(travel: CGFloat) {
    wantsLayer = true
    guard let layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAnimation(forKey: Self.slideKey)
    layer.setValue(CGFloat(0), forKeyPath: "transform.translation.x")
    if AnimationPolicy.app.enabled, !Motion.reduceMotion {
      layer.add(ToastHostingView.makeSpring(from: travel, to: 0, keyPath: "transform.translation.x"), forKey: Self.slideKey)
    }
    CATransaction.commit()
  }

  /// The corner layer in `view`'s tree (the window's frame view), if it has one (tests).
  static func find(in view: NSView) -> NeedsYouHostingView? {
    if let host = view as? NeedsYouHostingView { return host }
    for subview in view.subviews {
      if let host = find(in: subview) { return host }
    }
    return nil
  }
}

/// The layer's root: the shell's geometry worked out as the root does, and the corner where the cards go: below the
/// top bar, 12 from the content's trailing edge, clamped above any composer it would cover.
struct NeedsYouLayerRoot: View {
  let app: AppState
  let hitArea: NeedsYouHitBox

  var body: some View {
    GeometryReader { proxy in
      let geometry = ShellGeometry(ShellGeometry.Input(app: app, size: proxy.size))
      NeedsYouCornerView(host: app.services.needsYou.host(of: app),
                         area: NeedsYouCornerView.area(geometry: geometry, size: proxy.size, sidePage: showsSidePage),
                         avoiding: ToastPlacement.areas(Array(app.toastAvoids.values)), yields: yields)
    }
    .coordinateSpace(.named(NeedsYouCornerView.coordinateSpace))
    .onPreferenceChange(NeedsYouCornerView.FramesKey.self) { [hitArea, app] frames in
      MainActor.assumeIsolated {
        let rects = frames.visible
        // The first card up: the column slides in from past the window's edge.
        if hitArea.rects.isEmpty, let first = rects.first, let host = hitArea.host {
          host.slideIn(travel: max(0, host.bounds.width - first.minX))
        }
        hitArea.rects = rects
        app.services.needsYou.cardFrames[app.services.needsYou.host(of: app)] = rects
      }
    }
    .environment(\.colorScheme, app.palette.resolvedColorScheme)
    .sidebarAnimationPolicy(app)
    .environment(app)
    .environment(app.palette)
    .environment(app.library)
    .maxGlassHostState(app.maxGlassHost)
    .ignoresSafeArea()
  }

  /// The right card is a page (split view: the cards sit at the window's corner), not Dew Agent's chat or another panel
  /// (they sit at the pages' edge, clear of it).
  private var showsSidePage: Bool {
    !app.rightPanel.showing || app.rightPanel.sideViewType == .sideWebView || app.rightPanel.sideViewType == .home
  }

  /// A centred card (a page's question, What's New, an agent's box), the command bar's modals, the sign-in card or
  /// setup: the corner gives way, its input and hit areas included. The notification gates use the same rule.
  private var yields: Bool { app.services.needsYou.yields(app.services.needsYou.host(of: app)) }
}

/// The cards for one host (a window's layer, or a mini-window's page, `MiniWindows+SwiftUI`): at most 3, newest on top,
/// 8 apart, the rest behind "+N more", which opens them inside the room there is.
struct NeedsYouCornerView: View {
  let host: NeedsYou.Host
  /// Where the column's top-right corner sits and how low it may reach (top-left origin, the layer's coordinates).
  let area: CGRect
  var avoiding: [CGRect] = []
  /// Something centred is up: nothing shows.
  var yields = false
  var width: CGFloat = NeedsYouCornerView.width
  @Environment(AppState.self) private var app
  @State private var expanded = false
  @State private var height: CGFloat = 0

  static let width = NeedsYouPlacement.width
  static let gap = NeedsYouPlacement.gap
  static let shownAtOnce = 3
  static let trailingInset = NeedsYouPlacement.inset
  static let coordinateSpace = "dew.needsYouLayer"
  /// The emboss shadow's reach past a card's trailing and bottom edges (design rule S7).
  static let shadowReach = EmbossMetrics.shadowReach

  /// The cards' frames and the column's (the scroll view's, what of them shows), in the layer's coordinates.
  struct Frames: Equatable {
    var cards: [CGRect] = []
    var viewport: CGRect?

    /// What takes clicks: each card's part the column shows (G).
    var visible: [CGRect] { viewport.map { NeedsYouPlacement.visible(cards, in: $0) } ?? cards }
  }

  struct FramesKey: PreferenceKey {
    static let defaultValue = Frames()
    static func reduce(value: inout Frames, nextValue: () -> Frames) {
      let next = nextValue()
      value.cards.append(contentsOf: next.cards)
      value.viewport = next.viewport ?? value.viewport
    }
  }

  /// The column's place in a window: under the top bar, its trailing edge 12 inside the pages' (main and side card).
  static func area(geometry: ShellGeometry, size: CGSize, sidePage: Bool) -> CGRect {
    let pages = sidePage ? geometry.mainCard.union(geometry.sideCard ?? geometry.mainCard) : geometry.mainCard
    return NeedsYouPlacement.column(window: size, topBar: geometry.topBar, pages: pages)
  }

  /// How tall the column may be: down to the window's bottom inset, or above the first composer under it.
  static func maxHeight(area: CGRect, avoiding: [CGRect], width: CGFloat) -> CGFloat {
    NeedsYouPlacement.height(in: CGRect(x: area.maxX - width, y: area.minY, width: width, height: area.height), avoiding: avoiding)
  }

  private var cards: [NeedsYou.Entry] { yields ? [] : app.services.needsYou.cards(for: host) }

  var body: some View {
    let all = cards
    let shown = expanded ? all : Array(all.prefix(Self.shownAtOnce))
    let more = all.count - shown.count
    let limit = Self.maxHeight(area: area, avoiding: avoiding, width: width)
    ZStack(alignment: .topLeading) {
      if !all.isEmpty {
        ScrollView(.vertical, showsIndicators: false) {
          VStack(alignment: .trailing, spacing: Self.gap) {
            ForEach(shown) { entry in
              NeedsYouCard(entry: entry, host: host)
                .frame(width: width)
            }
            if more > 0 || (expanded && all.count > Self.shownAtOnce) {
              NeedsYouMoreRow(more: more, expanded: expanded) {
                if AgentInput.refuse(AgentPresence.onlyYouAnswer) { return }
                expanded.toggle()
              }
              .frame(width: width, alignment: .trailing)
            }
          }
          // Room for the cards' emboss shadow, which the scroll view would clip (design rule S7).
          .padding([.trailing, .bottom], Self.shadowReach)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollDisabled(height <= limit)
        .frame(width: width + Self.shadowReach, height: min(height, limit), alignment: .top)
        // What of the column can show: a card scrolled below it takes no clicks (G). The column's room, not the scroll
        // view's measured frame, which can trail what's drawn by a row.
        // (A background's preference adds to the cards' rather than replacing them.)
        .background {
          Color.clear.preference(key: FramesKey.self,
                                 value: Frames(viewport: CGRect(x: max(0, area.maxX - width), y: area.minY, width: width + Self.shadowReach,
                                                                height: limit)))
        }
        // Moved by padding, not an offset, so the frames that take clicks move with what's drawn.
        .padding(.top, area.minY)
        .padding(.leading, max(0, area.maxX - width))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }
    .accessibilityIdentifier("needsYou.stack")
    .onChange(of: all.count) { _, count in if count <= Self.shownAtOnce { expanded = false } }
    // A card that came up or moved (another on top, the list reordered, another window) waits its guard again (C).
    .onAppear { app.services.needsYou.placed(shown.map(\.id), after: []) }
    .onChange(of: shown.map(\.id)) { old, new in app.services.needsYou.placed(new, after: old) }
  }
}

/// "+N more", or "Show fewer" when they're open, on the cards' surface.
private struct NeedsYouMoreRow: View {
  let more: Int
  let expanded: Bool
  let toggle: () -> Void
  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    Button(action: toggle) {
      Text(expanded ? "Show fewer" : "+\(more) more")
        .font(.system(size: 12, weight: .semibold, design: .rounded))
        .foregroundStyle(NeedsYouCard.accentInk(palette, increasedContrast: contrast == .increased))
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        // The cards' own surface (the floating tip card's), so the column reads as one family.
        .background { HintCardSurface(shape: HintCardShape(side: nil, tip: nil), outline: true, lightFillOpacity: NeedsYouCard.lightFillOpacity) }
        .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .accessibilityIdentifier("needsYou.more")
    .e2eFrame("needsYou.more")
    .reportsNeedsYouFrame()
  }
}

/// One needs-you card: the floating tip card at the toast's width, reused (design rule K1). `HintA2StripBody` on the tip's
/// own surface (`HintCardSurface` in `HintCardShape(side: nil, tip: nil)`, radius 14: live glass over the page with
/// `HintEmboss`, design rule G7's outline in light glass), insets 11 x 9: the 12 pt icon (the accent ✋ for an agent's ask, the site's
/// favicon for a page's), "<Agent> needs you" in the brand font, 13.5 bold, the toast's ✕ (design rule X10), "<task>: <what it needs>" as the
/// 12 body up to 3 lines; then its answers where they can be given here (design rule A3) and Go to it, the toast's text action (design rule A1).
/// No shadow but the emboss's, no backdrop (design rules G17, G18). Every control is the person's alone.
struct NeedsYouCard: View {
  let entry: NeedsYou.Entry
  /// The window it shows in: a press re-checks its ask is still this card's there (C).
  let host: NeedsYou.Host
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  /// Insets.
  static let insets = CGSize(width: 11, height: 9)
  /// The glass's light-mode tint: the dark mode's 85 %, not the app's 65 % (design rule C10 over a busy page, fixed in the tint: design rule C11).
  static let lightFillOpacity = 0.85
  /// The accent ink's contrast on the theme's background (the ✋, Go to it): over a busy page the composed glass is darker
  /// than the background itself, so 5 there keeps text at 4.5 on the card (design rule C10, fixed in the ink: design rule C11).
  static let accentInkContrast = 5.0

  /// The accent as the card's ✋ and Go to it draw it.
  @MainActor static func accentInk(_ palette: Palette, increasedContrast: Bool) -> Color {
    palette.accent.readable(on: palette.background, minimum: increasedContrast ? 7 : accentInkContrast)
  }

  private var needsYou: NeedsYou { app.services.needsYou }

  /// A press now answers: out of the guard after the card came up or last moved, and its ask still this card's, by id,
  /// when the click is handled (`NeedsYou.answerable`).
  private var answers: Bool { needsYou.answerable(entry, in: host) }

  var body: some View {
    let ink = self.ink
    let shape = HintCardShape(side: nil, tip: nil)
    HintA2StripBody(icon: icon, iconImage: favicon, title: entry.title, bodyParts: [.text(entry.line)], ink: ink,
                    gotIt: {
                      guard !AgentInput.refuse(AgentPresence.onlyYouAnswer) else { return }
                      close()
                    },
                    trailing: .close(label: "Dismiss", id: "needsYou.dismiss.\(entry.id)"), bodyLineLimit: 3,
                    below: AnyView(NeedsYouCardBelow(entry: entry, host: host, answers: { answers })))
      .padding(.horizontal, Self.insets.width)
      .padding(.vertical, Self.insets.height)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background { HintCardSurface(shape: shape, outline: true, lightFillOpacity: Self.lightFillOpacity) }
      .contentShape(shape)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("needsYou.card.\(entry.id)")
      .e2eFrame("needsYou.card.\(entry.id)")
      .reportsNeedsYouFrame()
  }

  /// The tip's ink on glass, its ✋ in the card's deeper accent (`accentInk`).
  private var ink: HintInk {
    var ink = HintInk.onGlass(palette, increasedContrast: contrast == .increased)
    ink.discInk = Self.accentInk(palette, increasedContrast: contrast == .increased)
    return ink
  }

  /// The accent ✋ for an agent's ask (design rule A9); a page's own question shows its site's favicon instead (`favicon`), the Dew
  /// mark when it has none (design rule I3).
  private var icon: String { entry.kind == .heldPage ? HintIconView.dewMark : "hand.raised.fill" }

  /// A held page question's site's real favicon, as its page row shows it: never fetched for the card.
  private var favicon: NSImage? {
    guard entry.kind == .heldPage, let tab = entry.tabID.flatMap(app.library.tab(withID:)) else { return nil }
    let icon = FaviconLoader.shared.rowIcon(engineImage: tab.liveState.faviconImage, faviconURL: tab.faviconURL, pageURL: tab.url,
                                            isPrivate: tab.isPrivatePage, preferOffline: true)
    if case .image(let image) = icon { return image }
    return nil
  }

  /// ✕: a held question's is the person's own dismissal, as on its page; a chat's ask's only hides its card.
  private func close() {
    if let modal = needsYou.heldModal(entry) {
      // An answer: not in the guard after the card came up.
      guard answers else { return }
      needsYou.answeredInCard(modal)
      ModalPresenter.answerDefault(modal)
    } else {
      needsYou.closeCard(entry.id)
      needsYou.keysBack(from: host, now: true)
    }
  }
}

/// What a card shows under its body: its answers, why one didn't go (design rule K27), and Go to it.
private struct NeedsYouCardBelow: View {
  let entry: NeedsYou.Entry
  let host: NeedsYou.Host
  let answers: () -> Bool
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  private var needsYou: NeedsYou { app.services.needsYou }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      content
      if let problem = needsYou.problems[entry.id] {
        // Design rule K27: one line under what failed, in the failure colour, 13 regular.
        Text(verbatim: problem)
          .font(.system(size: 13))
          .foregroundStyle(Color.alert)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("needsYou.problem.\(entry.id)")
          .e2eFrame("needsYou.problem.\(entry.id)")
      }
      ToastActionPill(action: Toast.Action(title: "Go to it", perform: {}), testID: "needsYou.goTo.\(entry.id)",
                      ink: NeedsYouCard.accentInk(palette, increasedContrast: contrast == .increased)) {
        guard !AgentInput.refuse(AgentPresence.onlyYouAnswer) else { return }
        needsYou.goTo(entry)
      }
    }
    .padding(.top, 3)
  }

  @ViewBuilder private var content: some View {
    if let modal = needsYou.heldModal(entry) {
      NeedsYouHeldAnswers(modal: modal, answers: answers) { needsYou.answeredInCard(modal) }
    } else if let ask = entry.ask, let thread = entry.thread,
              let open = (NSApp.delegate as? AppDelegate)?.agentPermissions?.openAsk(id: ask, in: thread) {
      NeedsYouAgentAsk(ask: open, answers: answers)
    } else if let question = needsYou.pageAsk(entry), !question.isNotice, !question.allowsReply {
      NeedsYouPageAskAnswers(entry: entry, host: host)
    }
  }
}

/// Buttons that sit together (design rule K3): side by side, one width, at least 128 each, trailing, the way out first and the one
/// main action last and filled; no keys (nothing approves by default). More than fit in one row: none (the card's Go
/// to it is its way to them).
private struct NeedsYouButtonRow: View {
  let buttons: [ContentModalButton]

  static let minWidth: CGFloat = 128
  static let spacing: CGFloat = 8

  /// macOS's order in a row: the way out first, the main one last, the others between in their own order.
  private var ordered: [ContentModalButton] {
    func rank(_ button: ContentModalButton) -> Int { button.role == .mainAction ? 2 : button.role == .cancelAction ? 0 : 1 }
    return buttons.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
  }

  var body: some View {
    let count = CGFloat(buttons.count)
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 0) {
        Spacer(minLength: 0)
        ContentModalButtonRow(spacing: Self.spacing) {
          ForEach(Array(ordered.enumerated()), id: \.offset) { _, button in
            if button.role == .mainAction {
              ContentModalActionButton(button: button, minWidth: 0, showsShortcuts: false)
            } else {
              // A dialog button's height alone in its row too (a Skip under chips), as the main one's.
              AgentDialogDecline(button: button, fills: true).frame(height: 40)
            }
          }
        }
        .frame(minWidth: count * Self.minWidth + max(0, count - 1) * Self.spacing)
        .fixedSize()
      }
      Color.clear.frame(height: 0)
    }
  }
}

extension NeedsYou {
  /// A source's button for a card (design rule A3): the same title, role, list and call, behind the card's checks (the person's
  /// alone, out of the guard, the same ask still this card's), no key, and its own id (`needsYou.<source's id>.<entry>`).
  func cardButton(_ button: ContentModalButton, entry: Entry, host: Host) -> ContentModalButton {
    var copy = button
    copy.shortcutEnabled = false
    copy.testID = "needsYou.\(button.testID ?? "button.\(button.title)").\(entry.id)"
    copy.action = { [weak self] in
      guard let self, self.mayAnswer(entry, in: host) else { return }
      button.action()
      self.keysBack(from: host, now: true)
      self.refreshSoon()
    }
    copy.more = button.more.map { cardItem($0, entry: entry, host: host) }
    return copy
  }

  private func cardItem(_ item: DewMenuItem, entry: Entry, host: Host) -> DewMenuItem {
    var copy = item
    switch item.kind {
    case .action(let perform):
      copy.kind = .action { [weak self] in
        guard let self, self.mayAnswer(entry, in: host) else { return }
        perform()
        self.refreshSoon()
      }
    case .submenu(let items): copy.kind = .submenu(items.map { cardItem($0, entry: entry, host: host) })
    case .section(let items): copy.kind = .section(items.map { cardItem($0, entry: entry, host: host) })
    case .divider: break
    }
    return copy
  }
}

/// `dew ask-human` asked without `--reply` on a page off screen, answered as its banner does (`AgentQuestionBanner`):
/// Skip (its "Can't") and Done; one it can't take keeps the card up with why.
private struct NeedsYouPageAskAnswers: View {
  let entry: NeedsYou.Entry
  let host: NeedsYou.Host
  @Environment(AppState.self) private var app

  private var needsYou: NeedsYou { app.services.needsYou }

  var body: some View {
    NeedsYouButtonRow(buttons: [
      ContentModalButton(title: "Done", role: .mainAction, shortcutEnabled: false, testID: "needsYou.agent.question.done.\(entry.id)") { answer(done: true) },
      ContentModalButton(title: "Skip", role: .cancelAction, shortcutEnabled: false, testID: "needsYou.agent.question.cant.\(entry.id)") { answer(done: false) },
    ])
  }

  private func answer(done: Bool) {
    needsYou.answerPageAsk(entry, done: done, in: host)
    if needsYou.problems[entry.id] == nil { needsYou.keysBack(from: host, now: true) }
  }
}

/// A held page question's answers, in the card: what it asks (the page card's rows, the camera card's macOS note) and its
/// buttons, with "Remember for this site" where the page's card has it.
private struct NeedsYouHeldAnswers: View {
  let modal: ModalPresenter.Modal
  let answers: () -> Bool
  let done: () -> Void
  @State private var remember = false

  /// "Remember for this site": the person's alone, like every control here .
  private var rememberToggle: Binding<Bool> {
    Binding(get: { remember }, set: { value in
      if AgentInput.refuse(AgentPresence.onlyYouAnswer) { return }
      remember = value
    })
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      switch modal {
      case .permission(let request, _):
        let copy = PromptCopy.permissionAnswers(canAllowOnce: request.canAllowOnce)
        PermissionRowsView(rows: PromptCopy.rows(for: request.kinds), remember: copy.asksRemember ? rememberToggle : nil)
        buttons(allow: copy.allowTitle, refuse: copy.refuseTitle) { allow in
          request.respond(allow ? .allow : copy.refusal, remember: copy.remember(allow: allow, toggle: remember))
        }
      case .mediaCapture(let request, _, let isPrivate):
        let copy = PromptCopy.mediaAnswers(screenShare: PromptCopy.isScreenShare(request.kinds), canAllowOnce: request.canAllowOnce,
                                           isPrivate: isPrivate)
        // The centred camera card's System Settings note (D).
        PermissionRowsView(rows: PromptCopy.rows(for: request.kinds), remember: copy.asksRemember ? rememberToggle : nil,
                           note: MediaCaptureModalView.macOSNote(for: request))
        buttons(allow: copy.allowTitle, refuse: copy.refuseTitle) { allow in
          request.respond(allowed: allow ? request.kinds : [], remember: copy.remember(allow: allow, toggle: remember))
        }
      default:
        EmptyView()
      }
    }
  }

  private func buttons(allow: String, refuse: String, answer: @escaping (Bool) -> Void) -> some View {
    HStack(spacing: 8) {
      Spacer(minLength: 0)
      AgentDialogDecline(button: button(refuse, role: .cancelAction) { answer(false) })
      ContentModalActionButton(button: button(allow, role: .mainAction) { answer(true) }, minWidth: 0, showsShortcuts: false)
        .fixedSize(horizontal: true, vertical: false)
    }
  }

  /// Clicks only, the person's alone, and not in the guard after the card came up.
  private func button(_ title: String, role: ActionButtonStyle.Role, _ action: @escaping () -> Void) -> ContentModalButton {
    ContentModalButton(title: title, role: role, shortcutEnabled: false, testID: "needsYou.button.\(title)") {
      guard !AgentInput.refuse(AgentPresence.onlyYouAnswer), answers() else { return }
      done()
      action()
    }
  }
}

/// An outside agent's Dew ask, answered in the card: the dialog's inline controls, drawn bare.
private struct NeedsYouAgentAsk: View {
  let ask: AgentAsk
  let answers: () -> Bool

  var body: some View {
    let permissions = (NSApp.delegate as? AppDelegate)?.agentPermissions
    Group {
      if let question = ask as? AgentQuestion {
        AgentPermissionModalView(question: question, inline: true) { answer, everySite in
          guard !AgentInput.refuse(AgentPermissionModalView.onlyYou), answers() else { return }
          permissions?.answer(question, answer, everySite: everySite)
        }
        .id(question.id)
      } else if let files = ask as? AgentFileQuestion {
        AgentFileModalView(question: files, inline: true) { allow in
          guard !AgentInput.refuse(AgentPermissionModalView.onlyYou), answers() else { return }
          permissions?.answer(files, allow: allow)
        }
        .id(files.id)
      }
    }
    .environment(\.agentDialogBare, true)
  }
}

private extension View {
  /// The frame that takes clicks (`NeedsYouHitBox`, the layer's coordinates), cut to what the column shows
  /// (`NeedsYouCornerView`'s viewport).
  func reportsNeedsYouFrame() -> some View {
    background {
      GeometryReader { proxy in
        Color.clear.preference(key: NeedsYouCornerView.FramesKey.self,
                               value: NeedsYouCornerView.Frames(cards: [proxy.frame(in: .named(NeedsYouCornerView.coordinateSpace))]))
      }
    }
  }
}

extension EnvironmentValues {
  /// An agent dialog drawn inside another card (a needs-you card): its inline layout without a surface of its own.
  @Entry var agentDialogBare = false
}
