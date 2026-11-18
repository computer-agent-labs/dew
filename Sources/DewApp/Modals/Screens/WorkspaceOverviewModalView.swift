import AppKit
import DewCore
import SwiftUI

/// "Workspaces" (`Modal.workspaceOverview`; Arc's Library "Space viewer"), a workspace viewer that pages can be
/// dragged between: a sheet in the Archived Workspaces family with every open workspace as a card listing its
/// pages (`WorkspaceOverview`). A click anywhere on a card goes to its workspace (the card rises under the pointer); a
/// page dragged onto another card moves there (with its subpages), the sheet staying up and the move's toast offering
/// Undo; a page's right-click menu moves it without a drag. Typing searches every workspace; the arrows walk the cards
/// (← / → only while nothing is typed; ⇥ / ⇧⇥ always), ↩ goes to the card's workspace, ⎋ clears the search, then
/// closes.
///
/// The cards are a plain row, not a lazy one: every card has a frame to drop on, wherever the strip is. The strip opens
/// on this window's card in its first layout, and only that card's pages are drawn in the first frame; the cards beside
/// it draw theirs on the frames after it, and the others only as the strip brings them near (drawing every card's pages, then the strip's start before its own card, made the sheet slow to open and close).
struct WorkspaceOverviewModalView: View {
  let env: CommandEnvironment
  let size: CGSize
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  private var theme: CommandTheme { CommandTheme(palette) }
  @State private var state: WorkspaceOverviewState

  /// The opening fan's slides (`WorkspaceOverviewFan`), by card; empty when it's off.
  private let fanSlides: [UUID: WorkspaceOverviewFan.Slide]

  init(app: AppState, env: CommandEnvironment, size: CGSize) {
    self.env = env
    self.size = size
    var slides: [UUID: WorkspaceOverviewFan.Slide] = [:]
    if WorkspaceOverviewFan.isOn, let current = app.currentWorkspace {
      let workspaces = WorkspaceOverview.workspaces(in: app.library)
      let index = workspaces.firstIndex { $0.id == current.id } ?? 0
      let opening = WorkspaceOverview.stripOpening(count: workspaces.count, current: index, stripWidth: size.width,
                                                   inset: Self.horizontalInset, cardWidth: WorkspaceOverviewLayout.cardWidth,
                                                   spacing: WorkspaceOverviewLayout.cardSpacing)
      // The strip's cards start 6 pt down and leave 24 pt under them (the raised card's shadow); its height is the
      // sheet's less its header (18 + 38 + 8).
      let height = size.height - 64 - 6 - 24
      for (i, slide) in WorkspaceOverviewFan.slides(opening: opening, current: index, inset: Self.horizontalInset,
                                                     cardWidth: WorkspaceOverviewLayout.cardWidth,
                                                     spacing: WorkspaceOverviewLayout.cardSpacing, top: 6, height: height) {
        slides[workspaces[i].id] = slide
      }
    }
    fanSlides = slides
    _state = State(initialValue: WorkspaceOverviewState(app: app, modals: env.modals, fan: Set(slides.keys)))
  }

  static let cornerRadius: CGFloat = 18
  static let horizontalInset: CGFloat = 28
  /// The strip's fade at a side with more cards past it: long enough that a card cut close to the sheet's edge (its
  /// name a few points in) reads as fading out, not as cut: at 40 pt its name stayed mostly whole (`wsoverviewend`).
  static let stripFadeLength: CGFloat = 64

  var body: some View {
    let app = state.app
    let workspaces = WorkspaceOverview.workspaces(in: app.library)
    let searching = !WorkspaceOverview.Query(state.query).isEmpty
    // A search is one pass over every workspace, here; without one each card lists its own workspace (and follows it).
    let found: [UUID: WorkspaceOverview.Card]? = searching
      ? Dictionary(WorkspaceOverview.cards(in: app.library, current: state.current, query: state.query).map { ($0.id, $0) },
                   uniquingKeysWith: { a, _ in a })
      : nil
    let archived = app.library.archivedWorkspaces.count
    VStack(spacing: 0) {
      header(archived: archived)
      ZStack {
        strip(workspaces, found: found)
        if let found, found.isEmpty {
          Text("No pages match “\(state.query.trimmingCharacters(in: .whitespacesAndNewlines))”")
            .foregroundColor(.secondary)
            .e2eFrame("workspaceOverview.noMatch")
        }
      }
    }
    .frame(width: size.width, height: size.height)
    .background {  // the Lazy Search glass from macOS 26, like Archived Workspaces
      if LiquidGlass.isAvailable { PanelGlass(cornerRadius: Self.cornerRadius, rimInset: 1) } else { theme.background }
    }
    .panelOverlay(showOverlay: true, cornerRadius: Self.cornerRadius)
    .overlay(alignment: .topLeading) { WorkspaceOverviewDragPreview(state: state) }
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.sheetFrame = $0 }
    .onAppear {
      env.modals.escapeOverride = { [state] in state.escape() }
      WorkspaceOverviewState.shown = state
    }
    .onDisappear {
      state.cancelDrag()
      // Its views are down: the modal layer, hidden as it closed, shows again after this frame.
      state.app.commandSystem?.modalLayerShowsAfterCommit()
    }
    .onChange(of: state.query) { _, _ in state.queryChanged() }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Workspaces")
  }

  // MARK: Header

  /// One line over the cards (the centred title over a line of words over the search was "bulky"):
  /// the sheet's name at the left, the search in the middle, the way to the archived workspaces at the right.
  private func header(archived: Int) -> some View {
    ZStack {
      HStack(spacing: 12) {
        title
        Spacer(minLength: 0)
        archivedButton(archived)
      }
      // Room at its sides for the name and the button, whatever the sheet's width.
      searchField.frame(maxWidth: 380).padding(.horizontal, 178)
    }
    .frame(height: 38)
    .padding(.top, 18)
    .padding(.horizontal, Self.horizontalInset)
    .padding(.bottom, 8)
  }

  private var title: some View {
    HStack(alignment: .center, spacing: 7) {
      // The box its button in the sidebar opens (`ClutterBoxGlyph`), standing still.
      DewImage.symbol(.clutterBox).font(.system(size: 15, weight: .bold)).foregroundColor(theme.accent)
      Text("Workspaces").foregroundColor(.primary)
    }
    .font(.system(size: 19, weight: .bold))
    .lineLimit(1)
    .fixedSize()
  }

  @ViewBuilder private func archivedButton(_ archived: Int) -> some View {
    if archived > 0 {
      Button { env.modals.present(.archivedWorkspaces) } label: {
        HStack(spacing: 6) {
          Image(systemName: "tray.full")
          Text("Archived")
          Text("\(archived)").foregroundColor(.secondary)
        }
        .font(.system(size: 13, weight: .medium))
        .fixedSize()
      }
      .buttonStyle(.standard(color: Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06),
                             hoveredColor: Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.1), radius: 10))
      .dewToolTip("Show archived workspaces")
      .accessibilityLabel("Archived workspaces, \(archived)")
      .e2eFrame("workspaceOverview.archived")
    }
  }

  private var searchField: some View {
    HStack(spacing: 9) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 14, weight: .medium))
        .foregroundColor(.secondary)
      NavigableTextField(
        placeholder: "Search pages", text: $state.query, fontSize: 15, insertionColor: theme.accent,
        // The pages aren't counted here (that would list every workspace at every update): the keys ask the state.
        options: .init(numberOfOptions: Int.max / 2, wrapAround: false, highlightedIndex: state.fieldHighlight, allowComplete: false,
                       choose: { _ in state.openHighlight() },
                       verticalMove: { _, down in state.moveHighlight(down: down) },
                       horizontalMove: { right in state.moveCard(right: right) }),
        cancel: { if !state.escape() { env.modals.dismiss() } },
        onUndoWhenEmpty: { state.undo() })
    }
    .padding(.horizontal, 12)
    .frame(height: 38)
    .frame(maxWidth: .infinity)
    .background(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
    )
    .uiAnchor("workspaceOverview.search")
  }

  // MARK: Strip

  private func strip(_ workspaces: [Workspace], found: [UUID: WorkspaceOverview.Card]?) -> some View {
    // The workspaces a page's menu offers, by kind (a page moves among its own kind).
    let normal = WorkspaceOverview.moveTargets(among: workspaces, incognito: false)
    let incognito = WorkspaceOverview.moveTargets(among: workspaces, incognito: true)
    // The cards the strip shows (a search hides the ones without a match), in its order.
    let order = found.map { found in workspaces.filter { found[$0.id] != nil }.map(\.id) } ?? workspaces.map(\.id)
    // The strip opens on this window's card, centred (clamped at the strip's ends), in its first layout: no frame shows
    // the strip's start first, and the cards in view are known before any geometry is.
    let currentIndex = workspaces.firstIndex { $0.id == state.current?.id } ?? 0
    let opening = WorkspaceOverview.stripOpening(count: workspaces.count, current: currentIndex, stripWidth: size.width,
                                                 inset: Self.horizontalInset, cardWidth: WorkspaceOverviewLayout.cardWidth,
                                                 spacing: WorkspaceOverviewLayout.cardSpacing)
    return ScrollViewReader { proxy in
      // Faded left and right only: the raised card's shadow room above and below stays whole.
      WorkspaceOverviewFadingScroll(axis: .horizontal, leading: Self.stripFadeLength, trailing: Self.stripFadeLength) {
        HStack(alignment: .top, spacing: WorkspaceOverviewLayout.cardSpacing) {
          ForEach(Array(workspaces.enumerated()), id: \.element.id) { index, workspace in
            WorkspaceOverviewCardSlot(state: state, workspace: workspace, searching: found != nil, found: found?[workspace.id],
                                      moveTargets: workspace.isPrivate ? incognito : normal,
                                      inViewAtOpening: opening.inView.contains(index))
              .id(workspace.id)
          }
        }
        .padding(.horizontal, Self.horizontalInset)
        // Room over the cards for the raised one's shadow (the strip clips).
        .padding(.top, 6)
        .padding(.bottom, 24)
        .frame(maxHeight: .infinity, alignment: .top)
        .modifier(WorkspaceOverviewPointerHold(state: state))
      }
      .defaultScrollAnchor(UnitPoint(x: opening.anchorX, y: 0), for: .initialOffset)
      // The opening's fan: flat shapes behind the cards, coming out from under this window's card.
      .background(alignment: .topLeading) {
        WorkspaceOverviewFanLayer(state: state, slides: Array(fanSlides.values),
                                  cornerRadius: ShellGeometry.cardCornerRadius(windowCornerRadius: state.app.layout.windowCornerRadius))
      }
      // One reading of where the strip is (not one per card): which cards are wanted follows it.
      .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.x }) { _, offset in state.stripScrolled(to: offset) }
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { state.stripFrame = $0 }
      .e2eFrame("workspaceOverview.strip")
      .onAppear { state.beginDrawing(order: order, stripWidth: size.width, offset: opening.offset) }
      .onDisappear { state.endDrawing() }
      .onChange(of: order) { _, order in state.stripChanged(order: order, stripWidth: size.width) }
      .onChange(of: size.width) { _, width in state.stripChanged(order: order, stripWidth: width) }
      .onChange(of: state.highlight) { _, card in
        guard let card else { return }
        reveal(card, proxy: proxy)
      }
      .onChange(of: state.scrollStep) { _, step in
        guard let step else { return }
        let fraction = cardAnchor(toEnd: step.towardEnd)
        withAnimation(Motion.scaled(.easeInOut(duration: 0.22))) {
          proxy.scrollTo(step.card, anchor: fraction.map { UnitPoint(x: $0, y: 0.5) } ?? (step.towardEnd ? .trailing : .leading))
        }
      }
    }
  }

  /// The anchor that brings a card in just inside the strip's fade at that side.
  private func cardAnchor(toEnd: Bool) -> CGFloat? {
    WorkspaceOverviewEdgeFade.anchor(item: WorkspaceOverviewLayout.cardWidth, viewport: state.stripFrame.width,
                                     inset: Self.stripFadeLength, toEnd: toEnd)
  }

  /// Scrolls the card the keys moved to in clear of the strip's fades: wholly in view between them, it stays put;
  /// otherwise it comes in at the side it was past, just inside that side's fade. Near the strip's own end the scroll
  /// stops at the end, where there's no fade (the end card's inset is less than a fade, and the scroll doesn't move).
  private func reveal(_ card: UUID, proxy: ScrollViewProxy) {
    let strip = state.stripFrame
    guard let frame = state.cardFrames[card], strip.width > 0 else {
      withAnimation(Motion.scaled(.easeOut(duration: 0.15))) { proxy.scrollTo(card) }
      return
    }
    let left = strip.minX + Self.stripFadeLength, right = strip.maxX - Self.stripFadeLength
    if frame.minX >= left - 0.5 && frame.maxX <= right + 0.5 { return }
    let toEnd = frame.maxX > right
    let fraction = cardAnchor(toEnd: toEnd)
    withAnimation(Motion.scaled(.easeOut(duration: 0.15))) {
      proxy.scrollTo(card, anchor: fraction.map { UnitPoint(x: $0, y: 0.5) })
    }
  }
}

/// The cards take no hover or click while the strip moves under a still pointer (`WorkspaceOverviewState.pointerHeld`).
/// Only this modifier reads the hold, so its turning on and off doesn't make the strip's cards again.
private struct WorkspaceOverviewPointerHold: ViewModifier {
  let state: WorkspaceOverviewState

  func body(content: Content) -> some View {
    content.allowsHitTesting(!state.pointerHeld)
  }
}

/// A workspace's place in the strip: its card, or nothing while a search finds nothing in it.
///
/// What it draws depends on where it is: far from the view, only the card's frame (so a
/// page can still be dropped on it, the keys and VoiceOver still find it), with no rows built; wanted (in view, or
/// about to be), the card with its name and page count; once its turn comes (`WorkspaceOverviewState.drawFlag`), its
/// pages too, kept until the sheet closes.
struct WorkspaceOverviewCardSlot: View {
  let state: WorkspaceOverviewState
  let workspace: Workspace
  let searching: Bool
  let found: WorkspaceOverview.Card?
  let moveTargets: [Workspace]
  /// The strip shows the card as it opens (`WorkspaceOverview.stripOpening`).
  let inViewAtOpening: Bool

  var body: some View {
    if !searching || found != nil {
      // Hidden while the fan runs; the click, key or scroll that ends it lands on the real card (`armFan`).
      content
        .modifier(WorkspaceOverviewFanHidden(flag: state.drawFlag(workspace.id)))
        .background(WorkspaceOverviewCardProbe(state: state, id: workspace.id))
    }
  }

  @ViewBuilder private var content: some View {
    let flag = state.drawFlag(workspace.id)
    if searching, let found {
      WorkspaceOverviewCardView(state: state, card: found, moveTargets: moveTargets, drawsRows: flag.on)
    } else if flag.on, let card = WorkspaceOverview.card(for: workspace, current: state.current) {
      WorkspaceOverviewCardView(state: state, card: card, moveTargets: moveTargets, drawsRows: true)
    } else if flag.near || inViewAtOpening {
      WorkspaceOverviewCardView(state: state, card: WorkspaceOverview.header(for: workspace, current: state.current),
                                moveTargets: moveTargets, drawsRows: false)
    } else {
      // Far from the view: its frame alone, as tall as a card, under the same id.
      let count = workspace.tabs.filter { WorkspaceOverview.lists($0) }.count
      Color.clear
        .frame(width: WorkspaceOverviewLayout.cardWidth)
        .frame(maxHeight: .infinity)
        .accessibilityElement()
        .accessibilityLabel("\(workspace.displayTitle), \(count) \("page".pluralize(count: count))")
        .uiAnchor("workspaceOverview.card.\(workspace.id.uuidString)")
    }
  }
}

/// A card hidden under the opening fan's shape (`WorkspaceOverviewFan`). Only this modifier reads `fanned`: read in the
/// slot's body, the fan's end made every fanned card again.
private struct WorkspaceOverviewFanHidden: ViewModifier {
  let flag: WorkspaceOverviewState.DrawFlag

  func body(content: Content) -> some View {
    content.opacity(flag.fanned ? 0 : 1)
  }
}

/// A card's own view, behind it: the state reads the card's frame from it while a page is dragged (`cardFrames`).
private struct WorkspaceOverviewCardProbe: NSViewRepresentable {
  let state: WorkspaceOverviewState
  let id: UUID

  func makeNSView(context: Context) -> ProbeView { ProbeView() }
  func updateNSView(_ view: ProbeView, context: Context) {
    view.state = state
    view.id = id
    state.setCardView(view, for: id)
  }

  /// Takes no clicks. Signs in again whenever it lands in a window: a card changing what it draws (its frame alone, its
  /// name, its pages) can bring a new probe in without an update, and a drag reads where every card is from these.
  final class ProbeView: NSView {
    weak var state: WorkspaceOverviewState?
    var id: UUID?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil, let id { state?.setCardView(self, for: id) }
    }
  }
}

/// The page being dragged, under the pointer: its row as a small card, and how many subpages go with it.
private struct WorkspaceOverviewDragPreview: View {
  let state: WorkspaceOverviewState
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    if let dragging = state.dragging {
      let theme = CommandTheme(palette)
      let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
      let location = state.dragLocation
      HStack(spacing: 8) {
        Image(systemName: state.dropTarget == nil ? "arrow.up.and.down.and.arrow.left.and.right" : "arrow.right.circle.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundColor(state.dropTarget == nil ? .secondary : theme.accent)
        Text(dragging.title).lineLimit(1)
        if dragging.subpages > 0 {
          Text("+\(dragging.subpages)")
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(Color.white.readable(on: theme.accent, minimum: Contrast.icon))
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(Capsule().fill(theme.accent))
            .accessibilityLabel("and \(dragging.subpages) \("subpage".pluralize(count: dragging.subpages))")
        }
      }
      .font(.system(size: 13))
      .padding(.horizontal, 10)
      .frame(height: 32)
      .frame(maxWidth: 220, alignment: .leading)
      .fixedSize()
      .background(shape.fill(theme.background))
      .overlay(shape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.1), lineWidth: 0.5))
      .shadow(color: .black.opacity(colorScheme == .dark ? 0.4 : 0.16), radius: 8, y: 3)
      // Its leading edge a little right of the pointer, its middle on the pointer's height (the pointer is in the
      // hosting view's space, this overlay in the sheet's).
      .offset(x: location.x - state.sheetFrame.minX + 10, y: location.y - state.sheetFrame.minY - 16)
      .allowsHitTesting(false)
      .e2eFrame("workspaceOverview.dragPreview")
    }
  }
}
