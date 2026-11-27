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
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if more > 0 || (expanded && all.count > Self.shownAtOnce) {
              NeedsYouMoreRow(more: more, expanded: expanded) {
                if AgentInput.refuse(AgentPresence.onlyYouAnswer) { return }
                expanded.toggle()
              }
              .frame(width: width, alignment: .trailing)
            }
          }
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollDisabled(height <= limit)
        .frame(width: width, height: min(height, limit), alignment: .top)
        // What of the column can show: a card scrolled below it takes no clicks (G). The column's room, not the scroll
        // view's measured frame, which can trail what's drawn by a row.
        // (A background's preference adds to the cards' rather than replacing them.)
        .background {
          Color.clear.preference(key: FramesKey.self,
                                 value: Frames(viewport: CGRect(x: max(0, area.maxX - width), y: area.minY, width: width, height: limit)))
        }
        // Moved by padding, not an offset, so the frames that take clicks move with what's drawn.
        .padding(.top, area.minY)
        .padding(.leading, max(0, area.maxX - width))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }
    .animationWrapper(.spring(response: 0.4, dampingFraction: 0.85), value: shown.map(\.id))
    .accessibilityIdentifier("needsYou.stack")
    .onChange(of: all.count) { _, count in if count <= Self.shownAtOnce { expanded = false } }
    // A card that came up or moved (another on top, the list reordered, another window) waits its guard again (C).
    .onAppear { app.services.needsYou.placed(shown.map(\.id), after: []) }
    .onChange(of: shown.map(\.id)) { old, new in app.services.needsYou.placed(new, after: old) }
  }
}

/// "+N more", or "Show fewer" when they're open.
private struct NeedsYouMoreRow: View {
  let more: Int
  let expanded: Bool
  let toggle: () -> Void
  @Environment(Palette.self) private var palette

  var body: some View {
    Button(action: toggle) {
      Text(expanded ? "Show fewer" : "+\(more) more")
        .font(.system(size: 12, weight: .semibold, design: .rounded))
        .foregroundStyle(palette.accent)
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background { ToastCardBackground() }
        .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .accessibilityIdentifier("needsYou.more")
    .e2eFrame("needsYou.more")
    .reportsNeedsYouFrame()
  }
}

/// One needs-you card: the toast's chrome (350, radius 10, 30 pt icon column), "<Agent> needs you", "<task>: <what it
/// needs>", its answers when they can be given here (a held page question's, an outside agent's Dew ask's), Go to it
/// and ✕ . Every control is the person's alone.
struct NeedsYouCard: View {
  let entry: NeedsYou.Entry
  /// The window it shows in: a press re-checks its ask is still this card's there (C).
  let host: NeedsYou.Host
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  private var needsYou: NeedsYou { app.services.needsYou }

  /// A press now answers: out of the guard after the card came up or last moved, and its ask still this card's, by id,
  /// when the click is handled (`NeedsYou.answerable`).
  private var answers: Bool { needsYou.answerable(entry, in: host) }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .center, spacing: 0) {
        Image(systemName: icon)
          .font(.system(size: 16, weight: .semibold, design: .rounded))
          .foregroundStyle(palette.accent)
          .frame(width: 30, alignment: .leading)
        Text(verbatim: entry.title)
          .font(.body.weight(.semibold))
          .lineLimit(1)
          .e2eFrame("needsYou.title.\(entry.id)")
        Spacer(minLength: 8)
        Button {
          guard !AgentInput.refuse(AgentPresence.onlyYouAnswer) else { return }
          close()
        } label: {
          Image(systemName: "multiply")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.secondary.opacity(0.9))
        }
        .buttonStyle(.dewPlain)
        .accessibilityLabel("Dismiss")
        .accessibilityIdentifier("needsYou.dismiss.\(entry.id)")
        .e2eFrame("needsYou.dismiss.\(entry.id)")
      }
      Text(verbatim: entry.line)
        .font(.body)
        .foregroundStyle(.secondary)
        .lineLimit(3)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 30)
      content
        .padding(.leading, 30)
      HStack(spacing: 16) {
        Button {
          guard !AgentInput.refuse(AgentPresence.onlyYouAnswer) else { return }
          needsYou.goTo(entry)
        } label: {
          HStack(spacing: 4) {
            Text("Go to it").font(.system(size: 12, weight: .semibold, design: .rounded))
            Image(systemName: "arrow.right").font(.system(size: 12, weight: .semibold))
          }
          .foregroundStyle(palette.accent)
          .contentShape(Rectangle())
        }
        .buttonStyle(.dewPlain)
        .accessibilityIdentifier("needsYou.goTo.\(entry.id)")
        .e2eFrame("needsYou.goTo.\(entry.id)")
      }
      .padding(.leading, 30)
      .padding(.top, 2)
    }
    .padding(.top, 15)
    .padding(.horizontal, 18)
    .padding(.bottom, 15)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background { ToastCardBackground() }
    .contentShape(Rectangle())
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("needsYou.card.\(entry.id)")
    .e2eFrame("needsYou.card.\(entry.id)")
    .reportsNeedsYouFrame()
  }

  private var icon: String {
    switch entry.kind {
    case .heldPage: return "globe"
    case .agentAsk, .prompt: return "hand.raised.fill"
    case .chatAsk, .askHuman: return "hand.raised.fill"
    }
  }

  /// Its own answers: a held page question's (its page card's, `PromptCopy`'s honest labels), an outside agent's Dew ask
  /// (the dialog's inline controls, bare: no surface of their own inside the card). Go to it only for the rest.
  @ViewBuilder private var content: some View {
    if let modal = needsYou.heldModal(entry) {
      NeedsYouHeldAnswers(modal: modal, answers: { answers }) { needsYou.answeredInCard(modal) }
    } else if let ask = entry.ask, let thread = entry.thread,
              let open = (NSApp.delegate as? AppDelegate)?.agentPermissions?.openAsk(id: ask, in: thread) {
      NeedsYouAgentAsk(ask: open, answers: { answers })
    }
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
    }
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
