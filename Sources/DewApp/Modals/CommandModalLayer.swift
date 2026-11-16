import DewCore
import SwiftUI

/// The command system's modal layer: backdrop, then the current modal
/// centred horizontally at its width / top offset (`ModalLayout`) below the top bar, with `glassPanelShadow()`
/// (`withElevation(.high)` before macOS 26).
/// Put it above the window content (below toasts). Popups are rendered by the shell's own modal layer.
struct CommandModalLayer: View {
  let system: CommandSystem
  let windowSize: CGSize
  var topBarHeight: CGFloat = 0
  /// The mini-window (by its page's tab) whose page card this layer covers; nil: the main window.
  var miniWindowTabID: UUID?

  /// Whether the layer shows a modal: popups are the shell's; a modal presented from a mini-window shows there
  /// (`ModalCenter.showingInMiniWindowTabID`), the others in the main window; ⌥⌘N's bar only in its own panel
  /// (`QuickSearchPanel`).
  static func showsContent(_ modals: ModalCenter, miniWindowTabID: UUID? = nil) -> Bool {
    guard let modal = modals.modal, !modal.isPopup, !modal.isQuickSearch else { return false }
    return modals.showingInMiniWindowTabID == miniWindowTabID
  }

  var body: some View {
    let modals = system.env.modals
    let shows = modals.modal != nil && Self.showsContent(modals, miniWindowTabID: miniWindowTabID)
    ZStack(alignment: .top) {
      ModalBackdropLayer(shown: shows, blur: system.env.settings.settings.allowBlurBehindModals && modals.blurBackground) {
        modals.clickOut(keyboardShortcut: false)
      }
      if miniWindowTabID == nil, system.env.recentPages.isVisible {
        Color.clear.contentShape(Rectangle()).onTapGesture { system.env.recentPages.cancel() }
        RecentPagesSwitcherView(env: system.env, maxHeight: windowSize.height - 32)
          .frame(width: min(620, windowSize.width - 32))
          .glassPanelShadow()
          .padding(.top, max(16, (windowSize.height - min(CGFloat(system.env.recentPages.pages.count * 45 + 44), windowSize.height - 32)) / 2))
      }
      if let modal = modals.modal, shows {

        let dimensions = ModalLayout.dimensions(for: modal)
        CommandModalContent(system: system, modal: modal, modalID: modals.modalID, windowSize: windowSize, topBarHeight: topBarHeight)
          .id(modals.modalID)
          .frame(width: dimensions.width.map { min($0, windowSize.width) }, height: dimensions.height)
          .compositingGroup()
          .glassPanelShadow()
          .padding(.top, ModalLayout.topOffset(for: modal, windowHeight: windowSize.height))
          .padding(.top, ModalLayout.addsTopBarHeight(modal) ? topBarHeight : 0)
      }
    }
    .frame(width: windowSize.width, height: windowSize.height, alignment: .top)
    .environment(\.commandEnvironment, system.env)
    .environment(\.commandImageCache, system.imageCache)
  }
}

/// Hosts `CommandModalLayer` in its own `NSHostingView`, placed where the layer sits in the window's root view.
///
/// The command bar re-renders on every keystroke. Inside the window's root hosting view each of those updates also ran
/// the root's layout, hover hit-testing and display-list passes over the whole shell (sidebar, top bar, pages); its own
/// hosting view keeps that work proportional to the modal. While no command modal shows, the view is transparent to
/// clicks and hover. The environment the modals read (palette, colour scheme, animation policy) is forwarded.
struct CommandModalLayerHost: NSViewRepresentable {
  let system: CommandSystem
  let windowSize: CGSize
  var topBarHeight: CGFloat = 0
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.animationPolicy) private var animationPolicy

  private var root: CommandModalLayerRoot {
    CommandModalLayerRoot(system: system, windowSize: windowSize, topBarHeight: topBarHeight, palette: palette, colorScheme: colorScheme,
                          animationPolicy: animationPolicy)
  }

  func makeNSView(context: Context) -> CommandModalHostingView {
    let view = CommandModalHostingView(rootView: root)
    view.sizingOptions = []
    view.safeAreaRegions = []
    let modals = system.env.modals
    let recentPages = system.env.recentPages
    view.receivesEvents = { [weak modals, weak recentPages] in
      recentPages?.isVisible == true || (modals.map { CommandModalLayer.showsContent($0) } ?? false)
    }
    system.modalHostingViewInRoot = view
    return view
  }

  func updateNSView(_ view: CommandModalHostingView, context: Context) {
    view.rootView = root
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: CommandModalHostingView, context: Context) -> CGSize? { windowSize }
}

/// `CommandModalLayerHost`'s root view.
struct CommandModalLayerRoot: View {
  let system: CommandSystem
  let windowSize: CGSize
  let topBarHeight: CGFloat
  let palette: Palette?
  let colorScheme: ColorScheme
  let animationPolicy: AnimationPolicy

  var body: some View {
    CommandModalLayer(system: system, windowSize: windowSize, topBarHeight: topBarHeight)
      .environment(palette)
      .environment(\.colorScheme, colorScheme)
      .environment(\.animationPolicy, animationPolicy)
      // Over the shell's own modals (Lazy Search opened over Peek): its tooltips show while one of those is up.
      .dewToolTipLayer(.modal)
      .ignoresSafeArea()
  }
}

/// Passes clicks / hover through to the window's content while no command modal shows.
final class CommandModalHostingView: NSHostingView<CommandModalLayerRoot> {
  var receivesEvents: () -> Bool = { false }

  override func layout() {
    super.layout()
    CommandLayerHostingView.layouts += 1
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    receivesEvents() ? super.hitTest(point) : nil
  }
}

/// The main window's command modal layer (⌘K, Lazy Search, the ⌘T card, the command system's alerts and sheets) in its
/// own `NSHostingView`, over the window's root view, with the inactive window's dim on top.
///
/// The command bar re-renders on every keystroke. Hosted by a representable in the root (`CommandModalLayerHost`), its
/// hosting view was made during the root's update, and SwiftUI tied it to the root's layout: every update of the bar
/// laid out the whole shell too (the toast layer's finding). This one is made by the window's controller, outside
/// any SwiftUI update, and sits beside the root in the window's frame view, so the bar's updates stay in it. The look is
/// the same: above everything the root draws (a Peek, the theme picker, an extension's pop-up), under the toasts' layer;
/// and the inactive window's dim, drawn on top of the root before, is drawn here, so it still covers the command modals
/// (it moved with them, on the same curve). Clicks and hover pass through while no command modal shows; the "what's
/// under the pointer" checks hit-test from the frame view, as a click goes.
/// `DEW_COMMAND_LAYER_IN_ROOT=1` keeps the layer and the dim in the root (`AppState.commandLayerInRoot`).
@MainActor
enum CommandLayer {
  /// Puts the command layer right above `content` (the window's root hosting view) in its frame view, on its frame: under
  /// the toast layer when there is one (`ToastLayer.install`, which goes first).
  static func install(above content: NSView, app: AppState) -> CommandLayerHostingView? {
    guard !AppState.commandLayerInRoot, let frameView = content.superview else { return nil }
    let host = CommandLayerHostingView(rootView: CommandLayerRoot(app: app))
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.receivesEvents = { [weak app] in
      guard let app, !app.requiresSignIn, app.isActiveWindow, let system = app.commandSystem else { return false }
      return system.env.recentPages.isVisible || CommandModalLayer.showsContent(system.env.modals)
    }
    host.frame = content.frame
    host.autoresizingMask = [.width, .height]
    frameView.addSubview(host, positioned: .above, relativeTo: content)
    app.commandLayerView = host
    return host
  }
}

/// The command layer's root view: what the root drew for the command modals (the active window's, not on the sign-in
/// card), with the environment the root gave them (palette, colour scheme, animation policy), then the inactive window's
/// dim.
struct CommandLayerRoot: View {
  let app: AppState

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .topLeading) {
        if !app.requiresSignIn, app.isActiveWindow, let commands = app.commandSystem {
          CommandModalLayer(system: commands, windowSize: proxy.size, topBarHeight: topBarHeight(commands, size: proxy.size))
            // Over the shell's own modals (Lazy Search opened over Peek): its tooltips show while one of those is up.
            .dewToolTipLayer(.modal)
        }
        KeyWindowDim(app: app)
      }
      .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
    }
    .environment(app.palette)
    .environment(\.colorScheme, app.showsWelcomeCard ? app.palette.signInColorScheme : app.palette.resolvedColorScheme)
    .sidebarAnimationPolicy(app)
    .ignoresSafeArea()
  }

  /// The top bar's bottom, as the root lays it out (modals sit below the top bar strip's laid-out height whether
  /// or not the URL row shows). Worked out only while a modal shows: the shell's geometry inputs (the sidebar's width
  /// as it's dragged, the window's) don't update the layer otherwise.
  private func topBarHeight(_ commands: CommandSystem, size: CGSize) -> CGFloat {
    guard CommandModalLayer.showsContent(commands.env.modals) else { return 0 }
    return ShellGeometry(ShellGeometry.Input(app: app, size: size)).topBar.maxY
  }
}

/// The inactive window's dim, over the whole window, fading with its key state (easeInOut 0.2 s, the root's curve for it).
struct KeyWindowDim: View {
  let app: AppState

  var body: some View {
    ZStack {
      if !app.isKeyWindow {
        Color(white: 0.37).opacity(0.12)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .allowsHitTesting(false)
    .animationWrapper(.easeInOut(duration: 0.2), value: app.isKeyWindow)
  }
}

/// `CommandLayer`'s hosting view: passes clicks and hover through to the window's content while no command modal shows.
final class CommandLayerHostingView: NSHostingView<CommandLayerRoot> {
  var receivesEvents: () -> Bool = { false }
  /// Layout passes of the command layer, in its own hosting view either way (perf harness: what the root's
  /// `SidebarCellCounters.rootLayouts` doesn't count).
  static var layouts = 0

  override func layout() {
    super.layout()
    Self.layouts += 1
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    receivesEvents() ? super.hitTest(point) : nil
  }
}

/// `ModalBackdrop` fading in (slowSmooth) and out (fastSnap) on Core Animation, as the opacity transition it replaces.
/// Faded by SwiftUI, the backdrop's opacity changed the modal layer's hosting view on each of the ~77 frames of a ⌘T's
/// fade, and the window laid out and committed for every one: about 80 ms of main-thread time a ⌘T, sharing the thread
/// with the first letters typed (shell-perf). Here it's in a hosting view of its own, kept while no modal
/// shows (hidden then, and transparent to clicks), whose alpha the render server animates; it's made afresh at each
/// showing (its peek state starts over, as when the transition inserted it).
struct ModalBackdropLayer: NSViewRepresentable {
  let shown: Bool
  var blur: Bool
  let tap: () -> Void
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.animationPolicy) private var animationPolicy

  func makeNSView(context: Context) -> ModalBackdropNSView { ModalBackdropNSView() }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: ModalBackdropNSView, context: Context) -> CGSize? {
    proposal.replacingUnspecifiedDimensions()
  }

  func updateNSView(_ view: ModalBackdropNSView, context: Context) {
    let (blur, tap, palette, colorScheme, policy) = (blur, tap, palette, colorScheme, animationPolicy)
    view.update(shown: shown) { showing in
      AnyView(ModalBackdrop(blur: blur, tap: tap)
        .id(showing)
        .environment(palette)
        .environment(\.colorScheme, colorScheme)
        .environment(\.animationPolicy, policy))
    }
  }
}

final class ModalBackdropNSView: NSView {
  private let host = NSHostingView(rootView: AnyView(EmptyView()))
  private var shown = false
  /// Counts showings: the backdrop's identity, so each starts afresh.
  private var showing = 0
  /// Counts fades: only the latest one's completion may hide the host (a replaced fade's completion runs too: Esc
  /// during the fade in).
  private var fade = 0

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.alphaValue = 0
    host.isHidden = true
    addSubview(host)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layout() {
    super.layout()
    host.frame = bounds
  }

  override func hitTest(_ point: NSPoint) -> NSView? { shown ? super.hitTest(point) : nil }

  func update(shown: Bool, content: (Int) -> AnyView) {
    if shown, !self.shown { showing += 1 }
    host.rootView = content(showing)
    guard shown != self.shown else { return }
    self.shown = shown
    if shown { host.isHidden = false }
    fade += 1
    let generation = fade
    let host = host
    NSAnimationContext.animate(shown ? .slowSmooth : .fastSnap) {
      host.animator().alphaValue = shown ? 1 : 0
    } completion: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.fade == generation, !self.shown else { return }
        host.isHidden = true
      }
    }
  }
}

/// Backdrop: luminosity tone + darken, or (Preferences › Advanced "Blur Background behind the Lazy Search") the frame's
/// frost (`PageFrost`; before macOS 26 a 60 pt blur) that clears while the pointer rests on it (peek), restored on exit.
/// Click → click-out.
struct ModalBackdrop: View {
  var blur: Bool
  let tap: () -> Void
  @State private var peeking = false
  @State private var peekEnabled = false
  @State private var hoverTask: Task<Void, Never>?

  var body: some View {
    ZStack {
      if blur && LiquidGlass.isAvailable {
        PageFrost()
          .opacity(peeking ? 0 : 1)
          .animationWrapper(peeking ? .slowSmooth : .fastSnap, value: peeking)
      } else if blur {
        GlassEffect(blendingMode: .withinWindow, toned: false, blurRadius: 60)
          .saturation(1.4)
          .opacity(peeking ? 0 : 1)
          .animationWrapper(peeking ? .slowSmooth : .fastSnap, value: peeking)
      } else {
        Color.dynamic(light: Color(white: 0.6), dark: Color(white: 0.4)).opacity(0.3).blendMode(.luminosity)
        DarkerSurface()
      }
    }
    .contentShape(Rectangle())
    .onTapGesture(perform: tap)
    // Pointer action: dialog-blur
    .onHover { hovering in
      hoverTask?.cancel()
      guard blur, peekEnabled else { return }
      if hovering {
        hoverTask = Task { @MainActor in
          do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return }
          peeking = true
        }
      } else {
        peeking = false
      }
    }
    .task {
      try? await Task.sleep(nanoseconds: 100_000_000)
      peekEnabled = true
    }
  }
}

/// `ModalSwitch`: the view for each modal case.
struct CommandModalContent: View {
  let system: CommandSystem
  let modal: Modal
  let modalID: UUID
  let windowSize: CGSize
  /// The top bar above the layer's modals (the report sheet keeps clear of it: `ReportSheetRoom`; the Workspaces sheet
  /// sizes itself from the window less it).
  var topBarHeight: CGFloat = 0

  private var env: CommandEnvironment { system.env }

  var body: some View {
    switch modal {
    case .lazySearch(let request):
      LazySearchView(model: system.lazySearchModel(modalID: modalID, request: request), sessionID: modalID)
        // A link in the bar (a rates credit's licence) opens as a Dew page, as Dew Agent's links do, and the bar closes
        // (not the default browser).
        .barLinks { [env] url in
          guard let app = env.context as? AppState, let web = DewAgentLinkPolicy.webURL(url) else { return .discarded }
          env.modals.dismiss()
          _ = app.actions.createTab(in: app.currentWorkspace, url: web, switchToTab: true, displayInSideView: false)
          return .handled
        }

    case .sensitiveOperation(let operation):
      ModalDialogView(title: operation.presentedTitle, icon: operation.presentedIcon, text: operation.message,
                      buttons: operation.presentedButtons { [env] in env.modals.dismiss() },
                      style: operation.large ? .wide : .skinny)

    case .accountPreferences(let category):
      PreferencesModalView(env: env, selected: category, sites: system.sitePreferences,
                           passwords: system.passwords.map { passwords in { AnyView(passwords.managerView()) } },
                           profiles: (env.context as? AppState).map { app in { AnyView(ProfilesPreferencesView(app: app, env: env)) } },
                           // The Lazy Search glass from macOS 26 (2026-10-29).
                           surface: LiquidGlass.isAvailable ? AnyView(PanelGlass(cornerRadius: SettingsMetrics.sheetRadius, rimInset: 1)) : nil,
                           // Theme's cards show the setup's pictures of each look, on its example app (2026-10-30).
                           lookThumbnail: { look, width in
                             AnyView(SetupLookThumbnail(look: look, spec: .example, magicTint: SetupLookThumbnail.defaultMagicTint, width: width))
                           },
                           appIcons: AppIconController.shared.choices)

    case .preferencesList:
      if let sites = system.sitePreferences {
        SitePreferencesModalView(sites: sites, env: env)
          .glassPanelFrame(cornerRadius: SettingsMetrics.sheetRadius, inset: 1)  // still solid, under panelOverlay
      } else {
        ModalStubView(title: modal.screenName)
      }

    case .archivedWorkspaces:
      ArchivedWorkspacesModalView(env: env)

    case .workspaceOverview:
      if let app = env.context as? AppState {
        WorkspaceOverviewModalView(app: app, env: env, size: WorkspaceOverviewLayout.size(in: windowSize, topBarHeight: topBarHeight))
      }

    case .shelves:
      ShelvesModalView(env: env)

    case .shelfPicker(let request):
      ShelfPickerModalView(request: request)

    case .appletPicker:
      AppletPickerModalView(env: env)

    case .modalAlert(let content, let large):
      ModalDialogView(title: content.title, icon: content.icon, text: content.text, horizontalFlipIcon: content.horizontalFlipIcon,
                      buttons: content.buttons, style: large ? .wide : .skinny)

    case .quitting:
      ModalDialogView(title: "Quitting Dew?", icon: .symbol("👋"), text: "Hold or double tap ⌘Q to quit the app.",
                      keyboardShortcuts: ["command", "Q"])

    case .setSearchEngine(let engine):
      ModalDialogView(title: "Change default search engine", icon: engine.icon, text: "Set **\(engine.name)** as your default search engine?",
                      buttons: [
                        ModalButton(title: "Use \(engine.name) as default!", style: .mainAction) { [env] in
                          env.settings.settings.preferredSearchEngine = engine
                          env.modals.dismiss()
                        },
                        ModalButton(title: "Cancel", style: .cancelAction) { [env] in env.modals.dismiss() },
                      ])

    case .displayCapturePermissionPrompt(let host, let share, let deny):
      ModalDialogView(title: "Share your screen?", icon: .symbol("rectangle.inset.filled.on.rectangle"),
                      text: "\(host) is requesting to share your screen",
                      buttons: [
                        ModalButton(title: share.title, style: .mainAction, action: share.injecting { [env] in env.modals.dismiss() }.action),
                        ModalButton(title: deny.title, style: .cancelAction, action: deny.injecting { [env] in env.modals.dismiss() }.action),
                      ])

    case .deleteWorkspace(let selection):
      let copy = AlertCatalogue.deleteWorkspace(selection, context: env.context)
      ModalDialogView(title: "Are you sure?", icon: .symbol("trash.fill"), iconColor: .mildDanger, text: copy.text, buttons: [
        ModalButton(title: copy.mainTitle, style: .mildDanger) { [env] in Self.deleteWorkspaces(selection, env: env) },
        ModalButton(title: "Cancel", style: .cancelAction) { [env] in env.modals.present(.archivedWorkspaces) },
      ])

    // MARK: - Ported list/dialog modals

    case .renameTab(let tabID):
      RenameTabModalView(tabID: tabID, initialText: env.context.tab(tabID)?.overriddenTitle ?? "")
        .glassPanelFrame(cornerRadius: RenameTabModalView.cornerRadius, inset: 1)  // still solid, under panelOverlay

    case .editLockedUrl(let tabID):
      EditLockedUrlModalView(tabID: tabID)

    case .clearTabs:
      ClearTabsModalView()

    case .changeSearchEngine:
      ChooseSearchEngineModalView()

    case .editCustomSearchEngine:
      EditCustomSearchEngineModalView()

    case .changePreferredColorScheme:
      ChangePreferredColorSchemeModalView()

    case .changeNotificationSetting:
      ChangeNotificationSettingModalView()

    case .help:
      HelpModalView()

    case .report(let request):
      ReportSheetView(request: request, room: ReportSheetRoom(windowHeight: windowSize.height, topBar: topBarHeight,
                                                              top: ModalLayout.topOffset(for: modal, windowHeight: windowSize.height)))

    case .reports(let code):
      ReportsModalView(code: code)

    case .workspaceMoveView(let target):
      WorkspaceMoveModalView(target: target)

    case .moveLinkRules(let workspaceID):
      if let app = env.context as? AppState { MoveLinkRulesModalView(app: app, workspaceID: workspaceID) }

    case .extensionLauncher:
      ExtensionLauncherModalView()

    case .spinner(let reason):
      SpinnerModalView(reason: reason)

    // MARK: - Backend/extension-runtime stubs (clearly labelled; no network, no real feature)

    case .workspaceInvite:
      BackendStubModalView(title: "Share workspace", icon: .symbol("person.2.fill"))

    case .profileView:
      ProfileModalView()

    case .signIn:
      SignInModalView()

    case .askForName:
      AskForNameModalView()

    case .planUpdated:
      BackendStubModalView(title: "You're in!", icon: .symbol("🎉"))

    case .proFallbackModal:
      BackendStubModalView(title: "You found a Pro feature! 🧡", icon: .symbol("star.fill"))

    case .autoSyncPreferences:
      AutoSyncPreferencesModalView()

    case .syncBrowserView(let importTypes):
      if let importer = system.importer {
        SyncBrowserModalView(importer: importer, flow: importer.flow(modalID: modalID, importTypes: importTypes))
      } else {
        BackendStubModalView(title: "Migrate browser", icon: .symbol("arrow.triangle.2.circlepath.circle.fill"))
      }

    case .importView(let kind):
      if case .passwords = kind {
        if let passwords = system.passwords {
          ImportPasswordsView(system: passwords)
        } else {
          BackendStubModalView(title: "Import your passwords into Dew!", icon: .symbol("key.fill"))
        }
      }

    case let .viewCredentials(host, username, action):
      if let passwords = system.passwords {
        ViewCredentialsModalView(system: passwords, host: host, username: username, action: action)
      } else {
        BackendStubModalView(title: "Search credentials", icon: .symbol("key.fill"))
      }

    case .viewCardCredentials(let action):
      if let autofill = system.passwords?.autofill {
        ViewCardsModalView(system: autofill, action: action)
      } else {
        BackendStubModalView(title: "View cards", icon: .symbol("creditcard.fill"))
      }

    case let .savePassword(host, username, password, editing):
      SavePasswordModalView(system: system.passwords, host: host, username: username, password: password, editing: editing)

    case .saveCardDetails(let tabID):
      SaveCardModalView(system: system.passwords?.autofill, tabID: tabID)

    case .saveAddress(let tabID):
      SaveAddressModalView(system: system.passwords?.autofill, tabID: tabID)

    case .addNewCreditCard:
      AddCardModalView(system: system.passwords?.autofill)

    case .downloadingUpdateModal:
      BackendStubModalView(title: "An update was found!", icon: .symbol("🙌"))

    case .chooseDefaultAdBlocker:
      if let extensions = system.extensions {
        ExtensionDefaultChooserView(system: extensions, kind: .adBlocker)
      } else {
        BackendStubModalView(title: "Choose an ad blocker", icon: .symbol("shield.checkerboard"), reason: .extensionRuntime)
      }

    case .chooseDefaultPasswordManager:
      if let extensions = system.extensions {
        ExtensionDefaultChooserView(system: extensions, kind: .passwordManager)
      } else {
        BackendStubModalView(title: "Choose a password manager", icon: .symbol("key.fill"), reason: .extensionRuntime)
      }

    case .openOtherApp(_, _, let appName):
      BackendStubModalView(title: "Opening \(appName)", icon: .symbol("arrow.up.forward.app.fill"), reason: .notPorted)

    case .installExtensionPrompt(let extensionName, let icon, _):
      if let extensions = system.extensions {
        ExtensionInstallPromptView(system: extensions, name: extensionName, icon: icon)
      } else {
        BackendStubModalView(title: "Install \(extensionName)", icon: icon, reason: .extensionRuntime)
      }

    case .extensionRequestPrompt:
      if let extensions = system.extensions, let request = extensions.pendingPrompt {
        ExtensionRequestPromptView(system: extensions, request: request)
      }

    case .extensionPermissionsPrompt(let extensionID):
      if let extensions = system.extensions {
        ExtensionPermissionsPromptView(system: extensions, extensionID: extensionID)
      }

    case .extensionPopup(let extensionID):
      if let extensions = system.extensions {
        ExtensionPopupCard(system: extensions, extensionID: extensionID, windowSize: windowSize)
      }

    default:
      ModalStubView(title: modal.screenName)
    }
  }

  static func deleteWorkspaces(_ selection: DeleteWorkspaceSelection, env: CommandEnvironment) {
    let ctx = env.context
    switch selection {
    case .single(let id):
      ctx.deleteWorkspace(id, undoable: false)
      if ctx.archivedWorkspaces.isEmpty { env.modals.dismiss() } else { env.modals.present(.archivedWorkspaces) }
    case .multiple:
      for workspace in ctx.archivedWorkspaces { ctx.deleteWorkspace(workspace.id, undoable: false) }
      env.modals.dismiss()
    }
  }
}

/// Placeholder for modals not ported yet (clearly labelled; replaced one by one).
struct ModalStubView: View {
  @Environment(\.commandEnvironment) private var env
  let title: String
  var body: some View {
    ModalDialogView(title: title, icon: .symbol("hammer.fill"), text: "This screen isn't in this build.",
                    buttons: [ModalButton(title: "Got it!", style: .mainAction) { [env] in env?.modals.dismiss() }])
  }
}

private extension View {
  /// A link in the bar (a rates credit's licence) goes through `open` instead of the system URL handler.
  func barLinks(_ open: @escaping @MainActor (URL) -> OpenURLAction.Result) -> some View {
    environment(\.openURL, OpenURLAction { url in open(url) })
  }
}
