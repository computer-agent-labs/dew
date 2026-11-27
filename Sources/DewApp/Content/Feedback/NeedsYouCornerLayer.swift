import AppKit
import DewCore
import SwiftUI

/// The cards at a window's top right: the window's own page questions moved
/// there (a site's permission, camera, opening an app, a device, files, an agent's box) and the needs-you cards, in
/// their own `NSHostingView` beside the window's root, above the modal layer and under the command layer, as the toast
/// layer is (`ToastLayer`): a card's change lays out only this layer. It takes clicks and hover only inside the
/// cards' frames (`NeedsYouHitBox`, as `ToastHitBox`), so a page under it gets every click beside them and none through
/// them; the engine asks it what a page's mouse event is over (`dewLayerOverContent`).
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
                         avoiding: ToastPlacement.areas(Array(app.toastAvoids.values)), yields: yields, presenter: app.modals,
                         namesPages: app.displayedSecondaryTab != nil)
    }
    .coordinateSpace(.named(NeedsYouCornerView.coordinateSpace))
    .onPreferenceChange(NeedsYouCornerView.FramesKey.self) { [hitArea, app] rects in
      MainActor.assumeIsolated {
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
  /// setup: the corner gives way, its input and hit areas included.
  private var yields: Bool {
    if app.requiresSignIn || app.onboarding != nil || app.showsWelcomeCard { return true }
    if app.modals.current != nil { return true }
    if let commands = app.commandSystem, CommandModalLayer.showsContent(commands.env.modals) { return true }
    return false
  }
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

  static let width = NeedsYouPlacement.width
  static let gap = NeedsYouPlacement.gap
  static let shownAtOnce = 3
  static let trailingInset = NeedsYouPlacement.inset
  static let coordinateSpace = "dew.needsYouLayer"

  struct FramesKey: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value.append(contentsOf: nextValue()) }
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
    let pages = (presenter?.corner ?? []).reversed().map { Item(id: "page.\($0.id)", page: $0) }
    return pages + app.services.needsYou.cards(for: host).map { Item(id: $0.id, entry: $0) }
  }

  var body: some View {
    let all = cards
    let shown = expanded ? all : Array(all.prefix(Self.shownAtOnce))
    let more = all.count - shown.count
    let limit = Self.maxHeight(area: area, avoiding: avoiding, width: width)
    ZStack(alignment: .topLeading) {
      if !all.isEmpty {
        ScrollView(.vertical, showsIndicators: false) {
          VStack(alignment: .trailing, spacing: Self.gap) {
            ForEach(shown) { item in
              Group {
                if let modal = item.page, let presenter {
                  CornerPageCard(modal: modal, presenter: presenter, namesPage: namesPages)
                } else if let entry = item.entry {
                  NeedsYouCard(entry: entry)
                }
              }
              .frame(width: width)
              // No slide under Reduce Motion.
              .transition(Motion.reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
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
        // Moved by padding, not an offset, so the frames that take clicks move with what's drawn.
        .padding(.top, area.minY)
        .padding(.leading, max(0, area.maxX - width))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }
    }
    .animationWrapper(.spring(response: 0.4, dampingFraction: 0.85), value: shown.map(\.id))
    .accessibilityIdentifier("needsYou.stack")
    .onChange(of: all.count) { _, count in if count <= Self.shownAtOnce { expanded = false } }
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
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  /// When it came up or last moved: answers ignore presses for the double-click interval after (as Chromium's
  /// bubbles), so a click meant for what was there doesn't answer it.
  @State private var appeared = Date()

  private var needsYou: NeedsYou { app.services.needsYou }

  /// A press now answers (the guard's over).
  private var answers: Bool { Date().timeIntervalSince(appeared) >= NSEvent.doubleClickInterval }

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
    .answerGuard($appeared)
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
      CornerAnswers(modal: modal, idPrefix: "needsYou", answers: { answers }) { needsYou.answeredInCard(modal) }
    } else if let open = needsYou.lookAsks[entry.id] ?? entry.ask.flatMap({ ask in
      entry.thread.flatMap { (NSApp.delegate as? AppDelegate)?.agentPermissions?.openAsk(id: ask, in: $0) }
    }) {
      NeedsYouAgentAsk(ask: open, answers: { answers })
    }
  }

  /// ✕: a held question's is the person's own dismissal, as on its page; a chat's ask's only hides its card.
  private func close() {
    if let modal = needsYou.heldModal(entry) {
      // An answer: not in the guard after the card came up.
      guard answers, needsYou.answeredInCard(modal) else { return }
      ModalPresenter.answerDefault(modal)
    } else {
      needsYou.closeCard(entry.id)
    }
  }
}

/// A page question moved to the window's top right: a site's permission, camera / microphone, opening another app,
/// a device chooser, a question about files, or an agent's box, in the needs-you card's chrome (350 wide, the toast's
/// surface). No dim, no backdrop and no window-wide keys: its buttons answer clicks only, the person's alone, and not in
/// the double-click interval after it came up or moved. ✕ is the question's safe answer (a site permission's: the
/// person's own dismissal, which counts toward Chromium's block as in Chrome).
struct CornerPageCard: View {
  let modal: ModalPresenter.Modal
  let presenter: ModalPresenter
  /// Split view: it says which page asks.
  var namesPage = false
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var appeared = Date()

  private var answers: Bool { Date().timeIntervalSince(appeared) >= NSEvent.doubleClickInterval }

  /// The question is still this presenter's: it settles once, here.
  private func settle() -> Bool {
    guard presenter.owns(modal.id) else { return false }
    presenter.remove(id: modal.id)
    return true
  }

  var body: some View {
    Group {
      if modal.isAgentQuestion {
        agentBox
      } else {
        pageCard
      }
    }
    .padding(.top, 15)
    .padding(.horizontal, 18)
    .padding(.bottom, 15)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background { ToastCardBackground() }
    .contentShape(Rectangle())
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier(Self.accessibilityID(modal))
    .e2eFrame("corner.card.\(modal.id)")
    .reportsNeedsYouFrame()
    .answerGuard($appeared)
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

  private var pageCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Image(systemName: Self.icon(modal))
          .font(.system(size: 16, weight: .semibold, design: .rounded))
          .foregroundStyle(palette.accent)
          .frame(width: 30, alignment: .leading)
        // Whole, however long: a page's question names its site in full, as the centred card did (a long host can't
        // hide its end).
        Text(verbatim: Self.title(modal))
          .font(.body.weight(.semibold))
          .fixedSize(horizontal: false, vertical: true)
          .e2eFrame("corner.title.\(modal.id)")
        Spacer(minLength: 8)
        closeButton
      }
      if namesPage, let page = presenter.asker(of: modal).flatMap(app.library.tab(withID:)) {
        Text(verbatim: "On \(page.titleForTabRow)")
          .font(.callout)
          .foregroundStyle(.tertiary)
          .lineLimit(1)
          .truncationMode(.middle)
          .padding(.leading, 30)
          .e2eFrame("corner.page.\(modal.id)")
      }
      if let text = Self.text(modal) {
        Text(verbatim: text)
          .font(.body)
          .foregroundStyle(.secondary)
          .lineLimit(4)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.leading, 30)
      }
      CornerAnswers(modal: modal, idPrefix: "promptModal", answers: { answers }, settle: settle)
        .padding(.leading, 30)
        .padding(.top, 4)
    }
  }

  /// An agent's box: its inline layout, bare on the card's chrome, with ✕ at the top right.
  private var agentBox: some View {
    CornerAgentBox(modal: modal, answers: { answers }, settle: settle)
      .padding(.trailing, 22)
      .overlay(alignment: .topTrailing) { closeButton }
  }

  private var closeButton: some View {
    Button {
      guard !AgentInput.refuse(AgentPresence.onlyYouAnswer), answers, settle() else { return }
      ModalPresenter.answerDefault(modal)
    } label: {
      Image(systemName: "multiply")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(Color.secondary.opacity(0.9))
        .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .accessibilityLabel("Dismiss")
    .accessibilityIdentifier("corner.dismiss.\(modal.id)")
    .e2eFrame("corner.dismiss.\(modal.id)")
  }

  static func icon(_ modal: ModalPresenter.Modal) -> String {
    switch modal {
    case .permission(let request, _): return PromptCopy.permissionIcon(for: request.kinds)
    case .mediaCapture(let request, _, _): return PromptCopy.mediaCaptureIcon(for: request.kinds)
    case .externalProtocol: return "arrow.up.forward.app.fill"
    case .deviceChooser: return "cable.connector"
    case .fileAccess(let question): return FileAccessModalView(question: question, onDismiss: {}).icon
    default: return "hand.raised.fill"
    }
  }

  /// The centred card's title: the site, the app it opens, the chooser's or the file question's own.
  static func title(_ modal: ModalPresenter.Modal) -> String {
    switch modal {
    case .permission(let request, _): return PromptCopy.host(request.origin)
    case .mediaCapture(let request, _, _): return PromptCopy.host(request.origin)
    case .externalProtocol(let request): return "Open \(appName(request))?"
    case .deviceChooser(let request): return DeviceChooserModalView.title(request.state)
    case .fileAccess(let question): return FileAccessModalView(question: question, onDismiss: {}).title
    default: return ""
    }
  }

  static func text(_ modal: ModalPresenter.Modal) -> String? {
    switch modal {
    case .permission(let request, _): return PromptCopy.permissionText(for: request.kinds)
    case .mediaCapture: return "This website would like to:"
    case .externalProtocol(let request): return "Do you want to allow this page to open “\(appName(request))”?"
    case .deviceChooser: return nil
    case .fileAccess(let question): return FileAccessModalView(question: question, onDismiss: {}).text
    default: return nil
    }
  }

  static func appName(_ request: any ExternalProtocolRequest) -> String {
    PromptCopy.appName(at: NSWorkspace.shared.urlForApplication(toOpen: request.url)) ?? "another app"
  }
}

/// A page question's answers in a corner card (a moved page card's, or a held one's in its needs-you card): what it
/// asks (the page card's rows, the app it opens, a device list) and its buttons, with "Remember for this site" where the
/// page's card has it. `settle` takes the question from its owner first and says whether it was still open there; only
/// then is it answered (once).
struct CornerAnswers: View {
  let modal: ModalPresenter.Modal
  /// `needsYou` (a held question's card) or `promptModal` (a moved page card, the centred card's ids).
  let idPrefix: String
  let answers: () -> Bool
  let settle: () -> Bool
  @State private var remember = false
  @State private var selected: Set<Int> = []
  @State private var device: DeviceChooserState?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      switch modal {
      case .permission(let request, _):
        let copy = PromptCopy.permissionAnswers(canAllowOnce: request.canAllowOnce)
        PermissionRowsView(rows: PromptCopy.rows(for: request.kinds), remember: copy.asksRemember ? $remember : nil)
        buttons([(copy.refuseTitle, .cancelAction, { request.respond(copy.refusal, remember: copy.remember(allow: false, toggle: remember)) }),
                 (copy.allowTitle, .mainAction, { request.respond(.allow, remember: copy.remember(allow: true, toggle: remember)) })])
      case .mediaCapture(let request, _, let isPrivate):
        let copy = PromptCopy.mediaAnswers(screenShare: PromptCopy.isScreenShare(request.kinds), canAllowOnce: request.canAllowOnce,
                                           isPrivate: isPrivate)
        PermissionRowsView(rows: PromptCopy.rows(for: request.kinds), remember: copy.asksRemember ? $remember : nil,
                           note: MediaCaptureModalView.macOSNote(for: request))
        buttons([(copy.refuseTitle, .cancelAction, { request.respond(allowed: [], remember: copy.remember(allow: false, toggle: remember)) }),
                 (copy.allowTitle, .mainAction, { request.respond(allowed: request.kinds, remember: copy.remember(allow: true, toggle: remember)) })])
      case .externalProtocol(let request):
        let name = CornerPageCard.appName(request)
        Toggle("Always allow opening \(name)", isOn: $remember).toggleStyle(.checkbox)
        buttons([("Cancel", .cancelAction, { request.respond(open: false, remember: remember) }),
                 ("Open \(name)", .mainAction, { request.respond(open: true, remember: remember) })])
      case .fileAccess(let question):
        let view = FileAccessModalView(question: question, onDismiss: {})
        if question.kind == .access, let name = question.files.first?.name {
          Text(verbatim: name).font(.callout).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
        }
        // Its own answers, the way out first (the centred card's, `FileAccessModalView`).
        buttons(view.buttons.reversed().map { button in (button.title, button.role, button.action) })
      case .deviceChooser(let request):
        deviceChooser(request)
      default:
        EmptyView()
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// The chooser's list as it is now (it follows the engine's), its rows clicked, never the arrow keys.
  @ViewBuilder private func deviceChooser(_ request: any DeviceChooserRequest) -> some View {
    let state = device ?? request.state
    let message = DeviceChooserModalView.message(state)
    Group {
      if let message {
        HStack(spacing: 6) {
          if state.isScanning && DeviceChooserModalView.note(state) == nil { ProgressView().controlSize(.small) }
          Text(verbatim: message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(state.options.enumerated()), id: \.offset) { index, option in
              DeviceChooserRow(index: index, option: option, state: state, selected: $selected)
            }
          }
        }
        .frame(maxHeight: 150)
        .fixedSize(horizontal: false, vertical: true)
        if state.isScanning {
          HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(state.scanningLabel).font(.callout).foregroundStyle(.tertiary)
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
      buttons([(state.cancelLabel, .cancelAction, { request.cancel() }),
               (state.okLabel, .mainAction, { request.select(state.isPrompt ? [] : selected.sorted()) })], mainEnabled: canConnect)
    } else {
      buttons([(state.cancelLabel, .cancelAction, { request.cancel() })])
    }
  }

  /// The way out first, the main one last (macOS order), at the trailing edge; stacked when they don't fit in a row.
  private func buttons(_ list: [(String, ActionButtonStyle.Role, () -> Void)], mainEnabled: Bool = true) -> some View {
    let made = list.map { title, role, action in button(title, role: role, enabled: role != .mainAction || mainEnabled, action) }
    return ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        ForEach(Array(made.enumerated()), id: \.offset) { _, button in styled(button) }
      }
      VStack(alignment: .trailing, spacing: 8) {
        ForEach(Array(made.reversed().enumerated()), id: \.offset) { _, button in styled(button) }
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
    }
  }

  @ViewBuilder private func styled(_ button: ContentModalButton) -> some View {
    if button.role == .cancelAction {
      AgentDialogDecline(button: button)
    } else {
      ContentModalActionButton(button: button, minWidth: 0, showsShortcuts: false)
        .fixedSize(horizontal: true, vertical: false)
    }
  }

  /// Clicks only, the person's alone, not in the guard after the card came up, and once: its owner gives it up first.
  private func button(_ title: String, role: ActionButtonStyle.Role, enabled: Bool, _ action: @escaping () -> Void) -> ContentModalButton {
    ContentModalButton(title: title, role: role, shortcutEnabled: false, testID: "\(idPrefix).button.\(title)") {
      guard enabled, !AgentInput.refuse(AgentPresence.onlyYouAnswer), answers(), settle() else { return }
      action()
    }
  }
}

/// An agent's box moved to the corner: its inline controls, drawn bare, answered by clicks only once its owner gives
/// it up.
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
  /// Answers wait out the double-click interval after the card comes up or moves: `appeared` is reset then.
  @MainActor func answerGuard(_ appeared: Binding<Date>) -> some View {
    let space = NeedsYouCornerView.coordinateSpace
    return onAppear { appeared.wrappedValue = Date() }
      .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(space)).minY } action: { _ in
        appeared.wrappedValue = Date()
      }
  }

  /// The frame that takes clicks (`NeedsYouHitBox`, the layer's coordinates).
  func reportsNeedsYouFrame() -> some View {
    background {
      GeometryReader { proxy in
        Color.clear.preference(key: NeedsYouCornerView.FramesKey.self,
                               value: [proxy.frame(in: .named(NeedsYouCornerView.coordinateSpace))])
      }
    }
  }
}

extension EnvironmentValues {
  /// An agent dialog drawn inside another card (a needs-you card): its inline layout without a surface of its own.
  @Entry var agentDialogBare = false
}
