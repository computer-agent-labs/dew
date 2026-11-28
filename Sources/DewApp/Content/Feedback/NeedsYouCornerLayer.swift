import AppKit
import DewCore
import SwiftUI

/// The cards at a window's top right: the window's own page questions moved
/// there (a site's permission, camera, opening an app, a device, files, an agent's box) and the needs-you cards, one
/// look, in their own `NSHostingView` beside the window's root, above the modal layer and under the command
/// layer, as the toast layer is (`ToastLayer`): a card's change lays out only this layer. It takes clicks and
/// hover only inside the cards' frames (`NeedsYouHitBox`, as `ToastHitBox`), so a page under it gets every click beside
/// them and none through them; the engine asks it what a page's mouse event is over (`dewLayerOverContent`).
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
                         avoiding: ToastPlacement.areas(Array(app.toastAvoids.values)), yields: yields, presenter: app.modals,
                         namesPages: app.displayedSecondaryTab != nil)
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

  /// A centred card (a dialog, a sign-in, a passkey, a pop-up, What's New), the command bar's modals, the sign-in card or
  /// setup: the corner gives way, its input and hit areas included. The notification gates use the same rule.
  private var yields: Bool { app.services.needsYou.yields(app.services.needsYou.host(of: app)) }
}

/// The cards for one host (a window's layer, or a mini-window's page, `MiniWindows+SwiftUI`): its own page questions
/// first, then the needs-you cards, newest on top within each; at most 3, 8 apart, the rest behind "+N more", which opens
/// them inside the room there is.
struct NeedsYouCornerView: View {
  let host: NeedsYou.Host
  /// Where the column's top-right corner sits and how low it may reach (top-left origin, the layer's coordinates).
  let area: CGRect
  var avoiding: [CGRect] = []
  /// Something centred is up: nothing shows.
  var yields = false
  var width: CGFloat = NeedsYouCornerView.width
  /// The questions of the host's pages that show here (`ModalPresenter.corner`).
  var presenter: ModalPresenter?
  /// Two pages show side by side: each page card names its page.
  var namesPages = false
  @Environment(AppState.self) private var app
  @State private var expanded = false
  @State private var height: CGFloat = 0
  /// Each card's height as last drawn (by its id): how many fit (`NeedsYouPlacement.shownCount`).
  @State private var cardHeights: [String: CGFloat] = [:]

  static let width = NeedsYouPlacement.width
  static let gap = NeedsYouPlacement.gap
  static let shownAtOnce = 3
  /// "+N more" with the gap above it.
  static let moreRowHeight: CGFloat = 36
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

  /// One card in the column: a page's question, or a needs-you card.
  struct Item: Identifiable {
    let id: String
    var page: ModalPresenter.Modal?
    var entry: NeedsYou.Entry?
  }

  private var cards: [Item] {
    guard !yields else { return [] }
    let pages = (presenter?.corner ?? []).reversed().map { Item(id: CornerPageCard.guardID($0), page: $0) }
    return pages + app.services.needsYou.cards(for: host).map { Item(id: $0.id, entry: $0) }
  }

  var body: some View {
    let all = cards
    let limit = Self.maxHeight(area: area, avoiding: avoiding, width: width)
    // Each card with its own answers (design rule A1): at most 3, fewer when they don't fit the room, the rest behind "+N more".
    let fitting = NeedsYouPlacement.shownCount(heights: all.prefix(Self.shownAtOnce).map { cardHeights[$0.id] }, total: all.count,
                                               room: limit - Self.shadowReach, most: Self.shownAtOnce, moreRow: Self.moreRowHeight)
    let shown = expanded ? all : Array(all.prefix(fitting))
    let more = all.count - shown.count
    ZStack(alignment: .topLeading) {
      if !all.isEmpty {
        ScrollView(.vertical, showsIndicators: false) {
          VStack(alignment: .trailing, spacing: Self.gap) {
            ForEach(shown) { item in
              Group {
                if let modal = item.page, let presenter {
                  CornerPageCard(modal: modal, presenter: presenter, host: host, namesPage: namesPages)
                } else if let entry = item.entry {
                  NeedsYouCard(entry: entry, host: host)
                }
              }
              .frame(width: width)
              .restartsGuardWhenMoved(item.id)
              .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeights[item.id] = $0 }
            }
            if more > 0 || (expanded && all.count > fitting) {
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
    .onChange(of: all.map(\.id)) { _, ids in
      cardHeights = cardHeights.filter { ids.contains($0.key) }
      if ids.count <= Self.shownAtOnce { expanded = false }
    }
    // A card that came up or moved (another on top, the list reordered, another window) waits its guard again (C).
    .onAppear { app.services.needsYou.placed(shown.map(\.id), after: [], in: host) }
    .onChange(of: shown.map(\.id)) { old, new in app.services.needsYou.placed(new, after: old, in: host) }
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
        .background { HintCardSurface(shape: HintCardShape(side: nil, tip: nil), outline: true, lightFillOpacity: NeedsYouCard.lightFillOpacity,
                                                lightTintDarken: NeedsYouCard.lightTintDarken,
                                                lightTintHueShift: NeedsYouCard.lightTintHueShift, darkOutline: true) }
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
/// `HintEmboss`, design rule G7's outline in light glass), insets 11 x 9: the 12 pt icon (the accent ✋), "<Agent> needs you" in
/// the brand font, 13.5 bold, the toast's ✕ (design rule X10), "<task>: <what it needs>" as the 12 body. A quick ask (design rule A10) answers here: its
/// answers under the body, every one the source offers (the rest in the main button's ⌄, design rule A9), and Go to it as the ↗ just
/// left of the ✕ (design rule A7). A big ask's card is Go to it only: its line in one or two lines and one trailing filled Go to it
/// (design rule A8). No shadow but the emboss's, no backdrop (design rules G17, G18). Every control is the person's alone.
struct NeedsYouCard: View {
  let entry: NeedsYou.Entry
  /// The window it shows in: a press re-checks its ask is still this card's there (C).
  let host: NeedsYou.Host
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  /// Insets.
  static let insets = CGSize(width: 11, height: 9)
  /// The glass's light-mode tint: the theme's tint at 0.92, as a raised face on a floating panel (design rule G13), not the app's 65 %:
  /// design rule C10 over a busy page and the card's step off a white page, both fixed in the tint (design rule C11; the corner cards' climb, where 0.85 left the card at about 1.03:1 on white).
  static let lightFillOpacity = 0.92
  /// The tint's step under the theme's in light mode: on a white page the theme's own tint (near white) left the card
  /// at about 1.02:1 even at 0.92; 3 levels set it off the page in the glass itself (design rule C11), a warm cream (4
  /// read peach), design rule G7's outline and the emboss as they are, no shadow (design rule G17).
  static let lightTintDarken = 4.0
  /// The tint's hue turned toward cream with that step (4 levels alone read peach, 3 too faint on white).
  static let lightTintHueShift = 8.0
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
    // A permission's task on a line of its own, cut alone, and what it needs whole under it. A T3
    // Code thread's: its name, then "Waiting for you in T3 Code" in the quiet ink.
    let split = entry.keepsNeedWhole
    let t3 = entry.kind == .t3Box
    let here = needsYou.answersInCard(entry)
    HintA2StripBody(icon: icon, title: entry.title, bodyParts: [.text(t3 ? entry.task ?? "" : split ? "\(entry.task ?? ""):" : entry.line)], ink: ink,
                    gotIt: {
                      guard !AgentInput.refuse(AgentPresence.onlyYouAnswer) else { return }
                      close()
                    },
                    trailing: .close(label: "Dismiss", id: "needsYou.dismiss.\(entry.id)"), bodyLineLimit: split ? 1 : here ? 3 : 2,
                    below: AnyView(NeedsYouCardBelow(entry: entry, host: host, answers: { answers }, need: split || t3 ? entry.need : nil,
                                                     needInk: t3 ? ink.quietLabel : ink.body, here: here)),
                    // A T3 Code thread's card has one button, Open T3: no Go to it.
                    titleAccessory: here && !t3 ? AnyView(NeedsYouGoToArrow(id: "needsYou.goTo.\(entry.id)") { needsYou.goTo(entry) }) : nil)
      .padding(.horizontal, Self.insets.width)
      .padding(.vertical, Self.insets.height)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background { HintCardSurface(shape: shape, outline: true, lightFillOpacity: Self.lightFillOpacity,
                                                lightTintDarken: Self.lightTintDarken,
                                                lightTintHueShift: Self.lightTintHueShift, darkOutline: true) }
      .contentShape(shape)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("needsYou.card.\(entry.id)")
      .e2eFrame("needsYou.card.\(entry.id)")
      .reportsNeedsYouFrame()
  }

  /// The tip's ink on glass, its ✋ in the card's deeper accent (`accentInk`).
  private var ink: HintInk { Self.ink(palette, increasedContrast: contrast == .increased) }

  /// Every corner card's ink (a needs-you card's, a moved page card's).
  @MainActor static func ink(_ palette: Palette, increasedContrast: Bool) -> HintInk {
    var ink = HintInk.onGlass(palette, increasedContrast: increasedContrast)
    ink.discInk = accentInk(palette, increasedContrast: increasedContrast)
    return ink
  }

  /// The accent ✋ on every needs-you card, a held page question's too: it means needs you everywhere (design rule A9, LAW; the
  /// corner cards' climb). The site's favicon is the page's own permission card's (`CornerPageCard`).
  private var icon: String { "hand.raised.fill" }

  /// A page's real favicon, as its row shows it: never fetched for a card (the Dew mark stands in, design rule I3).
  @MainActor static func favicon(of tab: BrowserTab?) -> NSImage? {
    guard let tab else { return nil }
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

/// What a card shows under its body: a quick ask's (design rule A10) context to read before deciding (an exact call whole in a
/// carved well) and its answers, and why one didn't go (design rule K27); a big ask's one trailing filled Go to it (design rule A8).
private struct NeedsYouCardBelow: View {
  let entry: NeedsYou.Entry
  let host: NeedsYou.Host
  let answers: () -> Bool
  /// What it needs, whole, right under its task's line (`Entry.keepsNeedWhole`).
  var need: String? = nil
  var needInk: Color = .primary
  /// It answers here (`NeedsYou.answersInCard`); else Go to it only.
  var here = true
  @Environment(AppState.self) private var app

  private var needsYou: NeedsYou { app.services.needsYou }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let need {
        // The body's own 12 pt words, 2 pt under the task's line, never cut.
        Text(verbatim: need)
          .font(.system(size: 12))
          .foregroundStyle(needInk)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, -6)
          .e2eFrame("needsYou.need.\(entry.id)")
      }
      if here {
        content
        if let problem = needsYou.problems[entry.id] ?? promptProblem {
          // Design rule K27: one line under what failed, in the failure colour, 13 regular.
          Text(verbatim: problem)
            .font(.system(size: 13))
            .foregroundStyle(Color.alert)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("needsYou.problem.\(entry.id)")
            .e2eFrame("needsYou.problem.\(entry.id)")
        }
      } else {
        // Design rule A8: its one main button, trailing, filled, at least 128 (design rule K3).
        NeedsYouButtonRow(buttons: [ContentModalButton(title: "Go to it", role: .mainAction, shortcutEnabled: false,
                                                       testID: "needsYou.goTo.\(entry.id)") { needsYou.goTo(entry) }])
      }
    }
    .padding(.top, 3)
  }

  /// An outside agent's prompt's answer that didn't go, and why, from the agents' side (`NeedsYouAgentExtras`).
  private var promptProblem: String? { AppExtras.needsYouAgents?.promptProblem(entry, needsYou: needsYou)?() }

  @ViewBuilder private var content: some View {
    if let modal = needsYou.heldModal(entry) {
      // Its line already says what the site wants: no row saying it again.
      CornerAnswers(modal: modal, idPrefix: "needsYou", listsKinds: false, answers: answers) { needsYou.answeredInCard(modal) }
    } else if let open = needsYou.agentAsk(entry) {
      NeedsYouAgentAsk(ask: open, answers: answers)
    } else if let question = needsYou.pageAsk(entry), !question.isNotice, !question.allowsReply {
      NeedsYouPageAskAnswers(entry: entry, host: host)
    }
  }
}

/// Buttons that sit together (design rule K3): side by side, one width, at least 128 each, trailing, the way out first and the one
/// main action last and filled; no keys (nothing approves by default). A button with more answers is a split button
/// (`Don't allow ⌄` too: R7-1) whose list shows every row whole (A12). More than fit in one row: none
/// (the card's ↗ is its way to them).
private struct NeedsYouButtonRow: View {
  let buttons: [ContentModalButton]
  /// A page card's answers have no Go to it to fall back on: when they don't fit at 128 each, they share the row
  /// equally (design rule K3's dialog row), their words cut short, never stacked.
  var sharesRow = false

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
        // A dialog button's height alone in its row too (a Skip under chips), as the main one's.
        ContentModalButtonRow(spacing: Self.spacing) { row }
        .frame(minWidth: count * Self.minWidth + max(0, count - 1) * Self.spacing)
        .fixedSize()
      }
      if sharesRow {
        ContentModalButtonRow(spacing: Self.spacing) { row }
          .frame(maxWidth: .infinity)
      } else {
        Color.clear.frame(height: 0)
      }
    }
  }

  @ViewBuilder private var row: some View {
    ForEach(Array(ordered.enumerated()), id: \.offset) { _, button in
      if button.role == .mainAction || !button.more.isEmpty {
        ContentModalActionButton(button: Self.wholeRows(button), minWidth: 0, showsShortcuts: false)
      } else {
        AgentDialogDecline(button: button, fills: true).frame(height: 40)
      }
    }
  }
}

extension NeedsYouButtonRow {
  /// A corner card's split button's list shows each row whole.
  static func wholeRows(_ button: ContentModalButton) -> ContentModalButton {
    var copy = button
    copy.moreWholeRows = !button.more.isEmpty
    return copy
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

/// A card's carved well (design rule G5, `AgentInsetCardWell`) holding words to read whole before deciding (an exact call, an
/// outgoing message), scrolling inside the card's clamped height when long.
private struct NeedsYouWell: View {
  let text: String
  var code = false
  let id: String

  var body: some View {
    let words = Text(verbatim: text)
      .font(code ? .system(size: 12, design: .monospaced) : .system(size: 12))
      .foregroundStyle(.primary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .textSelection(.enabled)
      .padding(9)
    ViewThatFits(in: .vertical) {
      words
      ScrollView { words }.frame(height: 160)
    }
    .frame(maxHeight: 160)
    .background { AgentInsetCardWell() }
    .accessibilityLabel(Text(verbatim: text))
    .accessibilityIdentifier(id)
    .e2eFrame(id)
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

/// A page question moved to the window's top right: a site's permission, camera / microphone, opening another app,
/// a device chooser, a question about files, or an agent's box, on the needs-you card itself: the
/// floating tip card's surface and `HintA2StripBody` at 350, insets 11 x 9, the site's favicon (the Dew mark when it has
/// none; an agent's box the accent ✋), its own question as the title, the toast's ✕, then its answers in a row (design rule K3). No
/// dim, no backdrop and no window-wide keys: its controls answer clicks only, the person's alone, and not in the
/// double-click interval after it came up or moved. ✕ is the question's safe answer (a site permission's: the person's
/// own dismissal, which counts toward Chromium's block as in Chrome).
struct CornerPageCard: View {
  let modal: ModalPresenter.Modal
  let presenter: ModalPresenter
  /// The window or mini-window it shows in: the keyboard goes back to its page after an answer (design rule M12).
  let host: NeedsYou.Host
  /// Split view: it says which page asks.
  var namesPage = false
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  /// Its place in the column, for the guard (`NeedsYou.placed`), apart from the needs-you cards' ids.
  static func guardID(_ modal: ModalPresenter.Modal) -> String { "page.\(modal.id)" }

  private var needsYou: NeedsYou { app.services.needsYou }

  /// A press answers now: out of the guard after the card came up or last moved, and the question still this
  /// presenter's corner card when the click is handled.
  private var answers: Bool {
    !needsYou.inGuard(Self.guardID(modal)) && presenter.corner.contains { $0.id == modal.id }
  }

  /// The question is still this presenter's: it settles once, here.
  private func settle() -> Bool {
    guard presenter.owns(modal.id) else { return false }
    presenter.remove(id: modal.id)
    needsYou.keysBack(from: host)
    return true
  }

  var body: some View {
    let shape = HintCardShape(side: nil, tip: nil)
    HintA2StripBody(icon: modal.isAgentQuestion ? "hand.raised.fill" : HintIconView.dewMark, iconImage: favicon, title: title,
                    bodyParts: text.map { [.text($0)] } ?? [], ink: NeedsYouCard.ink(palette, increasedContrast: contrast == .increased),
                    gotIt: close, trailing: .close(label: "Dismiss", id: "corner.dismiss.\(modal.id)"),
                    below: AnyView(below), titleLineLimit: modal.isAgentQuestion ? 1 : nil,
                    titleID: "corner.title.\(modal.id)")
      .padding(.horizontal, NeedsYouCard.insets.width)
      .padding(.vertical, NeedsYouCard.insets.height)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background { HintCardSurface(shape: shape, outline: true, lightFillOpacity: NeedsYouCard.lightFillOpacity,
                                                lightTintDarken: NeedsYouCard.lightTintDarken,
                                                lightTintHueShift: NeedsYouCard.lightTintHueShift, darkOutline: true) }
      .contentShape(shape)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier(Self.accessibilityID(modal))
      .e2eFrame("corner.card.\(modal.id)")
      .reportsNeedsYouFrame()
  }

  @ViewBuilder private var below: some View {
    VStack(alignment: .leading, spacing: 8) {
      if modal.isAgentQuestion {
        CornerAgentBox(modal: modal, answers: { answers }, settle: settle)
      } else {
        // The rows of what it asks only where its line introduces them ("would like to:"); a line that says it whole
        // isn't said again under it.
        CornerAnswers(modal: modal, idPrefix: "promptModal", listsKinds: Self.listsKinds(modal) || text?.hasSuffix(":") ?? true,
                      answers: { answers }, settle: settle)
      }
    }
    .padding(.top, 3)
  }

  /// The page that asks (its favicon, its name in split view).
  private var page: BrowserTab? { presenter.asker(of: modal).flatMap(app.library.tab(withID:)) }

  /// The asking site's real favicon, as its page row shows it (never fetched for the card); none for an agent's box.
  private var favicon: NSImage? { modal.isAgentQuestion ? nil : NeedsYouCard.favicon(of: page) }

  /// An agent's box: "<Agent> needs you", as the needs-you card of an agent's ask (its box under it, bare); a page's
  /// question: the centred card's own title.
  private var title: String {
    if let ask = Self.agentAsk(modal) { return "\(AppExtras.needsYouAgents?.agentName(ask) ?? "An agent") needs you" }
    return Self.title(modal)
  }

  /// An agent's box: what it wants, as a needs-you card's line ("Wants to control github.com"; the title names the
  /// agent), under its task where it has one. A box here has no chat (an ask with one is drawn in it), so no Go to it.
  private var text: String? {
    if let ask = Self.agentAsk(modal) {
      var task: String?
      if let thread = ask.threadID, let chat: AgentThread = app.library.agentThread(thread) { task = chat.title }
      return NeedsYou.Entry(id: modal.id, kind: .agentAsk, created: Date(), agent: "", task: task, need: AppExtras.needsYouAgents?.cardNeed(ask) ?? AgentPermissions.historyTitle(ask)).line
    }
    // Split view: which page asks, named once: "On White" over the rows of a permission, or leading the line.
    guard namesPage, let page else { return Self.text(modal) }
    let on = "On \(page.titleForTabRow)"
    return Self.text(modal).map { "\(on): \($0)" } ?? on
  }

  private func close() {
    guard !AgentInput.refuse(AgentPresence.onlyYouAnswer), answers, settle() else { return }
    ModalPresenter.answerDefault(modal)
  }

  /// A site's permission and the camera show the rows of what they ask: they're its words.
  static func listsKinds(_ modal: ModalPresenter.Modal) -> Bool {
    switch modal {
    case .permission, .mediaCapture: return true
    default: return false
    }
  }

  static func agentAsk(_ modal: ModalPresenter.Modal) -> AgentAsk? {
    switch modal {
    case .agentPermission(let question): return question
    case .agentFiles(let question): return question
    case .agentSwitch(let question): return question
    default: return nil
    }
  }

  /// The centred card's own id, so what VoiceOver and the AX checks find stays the same.
  static func accessibilityID(_ modal: ModalPresenter.Modal) -> String {
    switch modal {
    case .permission: return "modal.permission"
    case .mediaCapture: return "modal.mediaCapture"
    case .externalProtocol: return "modal.externalProtocol"
    case .deviceChooser: return "modal.deviceChooser"
    case .fileAccess: return "modal.fileAccess"
    case .agentPermission: return "modal.agentPermission"
    case .agentSwitch: return "modal.agentSwitch"
    case .agentFiles: return "modal.agentFiles"
    default: return "corner.card"
    }
  }

  /// The centred card's title: the site, the app it opens, the chooser's or the file question's own.
  static func title(_ modal: ModalPresenter.Modal) -> String {
    switch modal {
    case .permission(let request, _): return PromptCopy.host(request.origin)
    case .mediaCapture(let request, _, _): return PromptCopy.host(request.origin)
    case .externalProtocol(let request): return "Open \(appName(request))?"
    // The site, as every permission card's title; "Wants to connect to:" is its line.
    case .deviceChooser(let request): return deviceAsk(request.state).site
    case .fileAccess(let question): return FileAccessModalView(question: question, onDismiss: {}).title
    default: return ""
    }
  }

  static func text(_ modal: ModalPresenter.Modal) -> String? {
    switch modal {
    // A site's permission and the camera: what it asks is the rows under the site's name (no lead line
    // saying again who asks).
    case .permission, .mediaCapture: return nil
    case .externalProtocol(let request): return "Do you want to allow this page to open “\(appName(request))”?"
    case .deviceChooser(let request): return deviceAsk(request.state).line
    // The files it opened before are listed whole under it (`CornerAnswers`), not cut at the body's end.
    case .fileAccess(let question) where question.kind == .restore: return "You allowed it before:"
    case .fileAccess(let question): return FileAccessModalView(question: question, onDismiss: {}).text
    default: return nil
    }
  }

  /// Chromium's chooser title ("shop.example.com wants to connect") as a permission card's: the site, and its line.
  static func deviceAsk(_ state: DeviceChooserState) -> (site: String, line: String?) {
    let whole = DeviceChooserModalView.title(state)
    guard let range = whole.range(of: " wants to ") else { return (whole, nil) }
    let what = String(whole[range.upperBound...])
    return (String(whole[..<range.lowerBound]), what == "connect" ? "Wants to connect to:" : "Wants to \(what):")
  }

  static func appName(_ request: any ExternalProtocolRequest) -> String {
    PromptCopy.appName(at: NSWorkspace.shared.urlForApplication(toOpen: request.url)) ?? "another app"
  }
}

/// A page question's answers in a corner card (a moved page card's, or a held one's in its needs-you card): what it
/// asks (the page card's rows, a device list, the files) and its buttons in one row (design rule K3), the lasting answers in their
/// button's ⌄. `settle` takes the question from its owner first and says whether it was
/// still open there; only then is it answered (once). Every control is the person's alone.
struct CornerAnswers: View {
  let modal: ModalPresenter.Modal
  /// `needsYou` (a held question's card) or `promptModal` (a moved page card, the centred card's ids).
  let idPrefix: String
  /// The card's line introduces what it asks ("This website would like to:"): its rows show under it. Off where the line
  /// says it whole (a held question's "kayak.com wants your location").
  var listsKinds = true
  let answers: () -> Bool
  let settle: () -> Bool
  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  /// The card's body ink, for its rows.
  private var ink: Color { NeedsYouCard.ink(palette, increasedContrast: contrast == .increased).body }
  @State private var selected: Set<Int> = []
  @State private var device: DeviceChooserState?

  /// A chooser's rows: the person's picks alone.
  private var selection: Binding<Set<Int>> {
    Binding(get: { selected }, set: { value in
      if AgentInput.refuse(AgentPresence.onlyYouAnswer) { return }
      selected = value
    })
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      switch modal {
      case .permission(let request, _):
        rowsView(listsKinds ? PromptCopy.rows(for: request.kinds) : [])
        if request.canAllowOnce {
          // Design rule A10: Don't allow asks again next visit, Never allow (its ⌄) is the lasting block (R7-1); Allow once, with
          // Always allow in its ⌄. No Remember row (design rule K5).
          row([split("Don't allow", role: .cancelAction, { request.respond(.deny, remember: false) },
                     rows: [("Never allow", false, { request.respond(.deny, remember: true) })], label: "More ways to refuse"),
               split("Allow once", role: .mainAction, { request.respond(.allow, remember: false) },
                     rows: [("Allow once", true, { request.respond(.allow, remember: false) }), nil,
                            ("Always allow", false, { request.respond(.allow, remember: true) })])])
        } else {
          // PromptCopy's labels and lengths: Not now (asked again), Always allow; no ⌄.
          let copy = PromptCopy.permissionAnswers(canAllowOnce: false)
          row([button(copy.refuseTitle, role: .cancelAction) { request.respond(copy.refusal, remember: copy.remember(allow: false, toggle: false)) },
               button(copy.allowTitle, role: .mainAction) { request.respond(.allow, remember: copy.remember(allow: true, toggle: false)) }])
        }
      case .mediaCapture(let request, _, let isPrivate):
        let screenShare = PromptCopy.isScreenShare(request.kinds)
        // The centred camera card's System Settings note (D).
        rowsView(listsKinds ? PromptCopy.rows(for: request.kinds) : [], note: MediaCaptureModalView.macOSNote(for: request))
        if screenShare {
          // Plain Don't allow and Allow, neither kept; no ⌄ until the engine can keep what to share.
          row([button("Don't allow", role: .cancelAction) { request.respond(allowed: [], remember: false) },
               button("Allow", role: .mainAction) { request.respond(allowed: request.kinds, remember: false) }])
        } else if request.canAllowOnce {
          row([split("Don't allow", role: .cancelAction, { request.respond(allowed: [], remember: false) },
                     rows: [("Never allow", false, { request.respond(allowed: [], remember: true) })], label: "More ways to refuse"),
               split("Allow once", role: .mainAction, { request.respond(allowed: request.kinds, remember: false) },
                     rows: [("Allow once", true, { request.respond(allowed: request.kinds, remember: false) }), nil,
                            ("Always allow", false, { request.respond(allowed: request.kinds, remember: true) })])])
        } else {
          let copy = PromptCopy.mediaAnswers(screenShare: false, canAllowOnce: false, isPrivate: isPrivate)
          row([button(copy.refuseTitle, role: .cancelAction) { request.respond(allowed: [], remember: copy.remember(allow: false, toggle: false)) },
               button(copy.allowTitle, role: .mainAction) { request.respond(allowed: request.kinds, remember: copy.remember(allow: true, toggle: false)) }])
        }
      case .externalProtocol(let request):
        let name = CornerPageCard.appName(request)
        // Design rule A10: Cancel and Open asked again next time; Always open <App> (its ⌄) kept. The checkbox goes.
        row([button("Cancel", role: .cancelAction) { request.respond(open: false, remember: false) },
             split("Open \(name)", role: .mainAction, { request.respond(open: true, remember: false) },
                   rows: [("Open \(name)", true, { request.respond(open: true, remember: false) }), nil,
                          ("Always open \(name)", false, { request.respond(open: true, remember: true) })])])
      case .fileAccess(let question):
        fileAccess(question)
      case .deviceChooser(let request):
        deviceChooser(request)
      default:
        EmptyView()
      }
    }
    // The card's line to its first row of answers: 10, as a page card's line to its rows.
    .padding(.top, listsKinds ? 0 : 2)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// The rows of what it asks and the macOS note, only when there's one of them: an empty list would add a second gap
  /// between the card's line and its buttons (18 pt on a held card, 10 on a page's). No Remember row: a lasting
  /// answer is in its button's ⌄.
  @ViewBuilder private func rowsView(_ rows: [PromptCopy.Row], note: String? = nil) -> some View {
    if !rows.isEmpty || note != nil {
      PermissionRowsView(rows: rows, remember: nil, note: note, bodyInk: ink)
    }
  }

  /// A site's question about files: the file it names, or every file it opened before in a well that scrolls inside the
  /// clamped card (none hidden while it offers every visit); its own answers (`FileAccessModalView`'s).
  @ViewBuilder private func fileAccess(_ question: any FileAccessQuestion) -> some View {
    let view = FileAccessModalView(question: question, onDismiss: {})
    if question.kind == .restore {
      NeedsYouWell(text: question.files.map(\.name).joined(separator: "\n"), id: "\(idPrefix).fileAccess.files")
    } else if question.kind == .access, let name = question.files.first?.name {
      Text(verbatim: name).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    }
    row(fileButtons(view, kind: question.kind))
  }

  /// A file question's own answers (`FileAccessModalView`'s), behind the card's checks. Three don't sit in one row at
  /// 128 each (design rule K3): a restore's this time is the main answer, every visit the rarer one in its list, as an agent's Allow
  /// carries its lengths.
  private func fileButtons(_ view: FileAccessModalView, kind: FileAccessQuestionKind) -> [ContentModalButton] {
    let made = view.buttons.map { source in button(source.title, role: source.role, source.action) }
    guard kind == .restore, let every = made.first(where: { $0.role == .mainAction }),
          var main = made.first(where: { $0.role == .secondaryAction }), let deny = made.first(where: { $0.role == .cancelAction }) else {
      return made
    }
    main.role = .mainAction
    // Its own action, behind the card's checks (`button`); the list runs it on the main actor, where it was made.
    nonisolated(unsafe) let everyVisit = every.action
    main.more = [DewMenuItem.button(every.title) { everyVisit() }]
    main.moreLabel = "More ways to allow"
    main.morePersonOnly = AgentPresence.onlyYouAnswer
    return [deny, main]
  }

  /// The chooser's list as it is now (it follows the engine's), its rows clicked, never the arrow keys.
  @ViewBuilder private func deviceChooser(_ request: any DeviceChooserRequest) -> some View {
    let state = device ?? request.state
    let message = DeviceChooserModalView.message(state)
    Group {
      if let message {
        HStack(spacing: 6) {
          if state.isScanning && DeviceChooserModalView.note(state) == nil { ProgressView().controlSize(.small) }
          Text(verbatim: message).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(state.options.enumerated()), id: \.offset) { index, option in
              DeviceChooserRow(index: index, option: option, state: state, selected: selection)
            }
          }
        }
        .frame(maxHeight: 150)
        .fixedSize(horizontal: false, vertical: true)
        // The rows' circles on the text edge the title and buttons share; their highlight reaches past it.
        .padding(.horizontal, -6)
        if state.isScanning {
          HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(state.scanningLabel).font(.system(size: 12)).foregroundStyle(.secondary)
          }
        }
      }
      if state.canRescan && !state.isScanning {
        Button("Look again") {
          guard !AgentInput.refuse(AgentPresence.onlyYouAnswer) else { return }
          request.rescan()
        }
        .buttonStyle(.link).dewButtonPointer()
        .accessibilityIdentifier("modal.deviceChooser.rescan")
      }
    }
    .onAppear {
      request.onChange = { [request] in
        let previous = (device ?? request.state).options
        let next = request.state
        selected = DeviceChooserModalView.keep(selected, from: previous, in: next)
        device = next
      }
    }
    let canConnect = state.isPrompt || !selected.isEmpty
    if state.isPrompt || !state.options.isEmpty {
      row([button(state.cancelLabel, role: .cancelAction) { request.cancel() },
           button(state.okLabel, role: .mainAction, enabled: canConnect) { request.select(state.isPrompt ? [] : selected.sorted()) }])
    } else {
      row([button(state.cancelLabel, role: .cancelAction) { request.cancel() }])
    }
  }

  /// The needs-you cards' row (design rule K3) (side by side, one width, at least 128 each, trailing, the way out first); a page card
  /// has no Go to it to fall back on, so when they don't fit they share the row.
  private func row(_ buttons: [ContentModalButton]) -> some View {
    NeedsYouButtonRow(buttons: buttons, sharesRow: true)
  }

  /// A split button: its answer, and the source's other answers in its ⌄ list (nil: a divider), each behind
  /// the card's checks (`button`), the list's rows shown whole (A12).
  private func split(_ title: String, role: ActionButtonStyle.Role, _ action: @escaping () -> Void,
                     rows: [(title: String, checked: Bool, action: () -> Void)?], label: String = "More ways to allow") -> ContentModalButton {
    var main = button(title, role: role, action)
    main.more = rows.map { row in
      guard let row else { return DewMenuItem.divider }
      // Its own action, behind the card's checks; the list runs it on the main actor, where it was made.
      nonisolated(unsafe) let perform = button(row.title, role: role, row.action).action
      return AgentDialogDropdown.item(row.title, checked: row.checked) { perform() }
    }
    main.moreLabel = label
    main.morePersonOnly = AgentPresence.onlyYouAnswer
    main.moreWholeRows = true
    return main
  }

  /// Clicks only, the person's alone, not in the guard after the card came up, and once: its owner gives it up first.
  private func button(_ title: String, role: ActionButtonStyle.Role, enabled: Bool = true, _ action: @escaping () -> Void) -> ContentModalButton {
    ContentModalButton(title: title, role: role, shortcutEnabled: false, testID: "\(idPrefix).button.\(title)") {
      guard enabled, !AgentInput.refuse(AgentPresence.onlyYouAnswer), answers(), settle() else { return }
      action()
    }
  }
}

/// An agent's box moved to the corner: its inline controls, drawn bare under the card's title, answered by clicks
/// only once its owner gives it up.
private struct CornerAgentBox: View {
  let modal: ModalPresenter.Modal
  let answers: () -> Bool
  let settle: () -> Bool

  var body: some View {
    let permissions = (NSApp.delegate as? AppDelegate)?.agentPermissions
    Group {
      switch modal {
      case .agentPermission(let question):
        AgentPermissionModalView(question: question, inline: true) { answer, everySite in
          guard !AgentInput.refuse(AgentPermissionModalView.onlyYou), answers(), settle() else { return }
          permissions?.answer(question, answer, everySite: everySite)
        }
        .id(question.id)
      case .agentFiles(let question):
        AgentFileModalView(question: question, inline: true) { allow in
          guard !AgentInput.refuse(AgentPermissionModalView.onlyYou), answers(), settle() else { return }
          permissions?.answer(question, allow: allow)
        }
        .id(question.id)
      case .agentSwitch(let question):
        AgentSwitchModalView(question: question, answer: { allow in
          guard !AgentInput.refuse(AgentPermissionModalView.onlyYou), answers(), settle() else { return }
          permissions?.answer(question, allow: allow)
        }, inline: true)
      default:
        EmptyView()
      }
    }
    .environment(\.agentDialogBare, true)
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
  /// A card moved in place, on either axis (a resize slides the column sideways, a card above it grew or went:
  /// `NeedsYouPlacement.shifted`), waits its guard again, as one that came up or changed places does.
  @MainActor func restartsGuardWhenMoved(_ id: String) -> some View {
    modifier(GuardRestartOnMove(id: id))
  }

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

/// `restartsGuardWhenMoved`: the card's top-left corner in the layer, watched.
private struct GuardRestartOnMove: ViewModifier {
  let id: String
  @Environment(AppState.self) private var app

  func body(content: Content) -> some View {
    let space = NeedsYouCornerView.coordinateSpace
    return content.onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(space)).origin } action: { old, new in
      if NeedsYouPlacement.shifted(from: old, to: new) { app.services.needsYou.shifted(id) }
    }
  }
}

extension EnvironmentValues {
  /// An agent dialog drawn inside another card (a needs-you card): its inline layout without a surface of its own.
  @Entry var agentDialogBare = false
}

/// A needs-you card's Go to it on its title's line, just left of the ✕: `arrow.up.forward` 12 semibold in
/// design rule K25's 24 x 24 squircle at radius 6, the secondary ink, the plate primary 8 % under the pointer and 14 % pressed (design rule M2),
/// Dew's tooltip and VoiceOver's "Go to it". The person's alone.
struct NeedsYouGoToArrow: View {
  let id: String
  let perform: () -> Void

  var body: some View {
    Button {
      guard !AgentInput.refuse(AgentPresence.onlyYouAnswer) else { return }
      perform()
    } label: {
      Image(systemName: "arrow.up.forward")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Color.secondary)
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(NeedsYouPlateStyle())
    .dewToolTip("Go to it")
    .accessibilityLabel("Go to it")
    .accessibilityIdentifier(id)
    // Its whole 24 x 24 squircle, before the line takes it at the ✕'s height.
    .e2eFrame(id)
    // The ✕'s line height (22): the squircle reaches 1 past it each way.
    .padding(.vertical, -1)
  }
}

/// Design rule K25's plate: primary 8 % under the pointer, 14 % pressed, radius 6, the flat button's press.
private struct NeedsYouPlateStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    NeedsYouPlate(configuration: configuration)
  }
}

private struct NeedsYouPlate: View {
  let configuration: ButtonStyleConfiguration
  @State private var hovering = false

  var body: some View {
    configuration.label
      .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
        .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : hovering ? 0.08 : 0)))
      .animation(Motion.scaled(.easeOut(duration: 0.1)), value: hovering)
      // Pointer action: none — the hover plate (design rule K25)
      .onHover { hovering = $0 }
      .dewButtonPointer()
  }
}
