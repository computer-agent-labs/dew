import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of MiniWindows (MiniWindows.swift): kept apart so the AppKit twin compiles the
// rest without SwiftUI.

struct MiniWindowRootView: View {
  let tab: BrowserTab
  /// This mini-window's id (`MiniWindowController.id`): its page shows here while it is the page's mini-window.
  let miniWindowID: UUID
  let prompt: MiniWindowPrompt
  let modals: ModalPresenter
  let window: MiniWindowState
  /// A link's ⌄ list (`MiniWindowController.workspaceList`).
  var workspaceList: MiniWindowWorkspaceList?
  /// HTML fullscreen in a pop-out: the mini-window goes full screen with the page edge to edge.
  var setFullScreen: (Bool) -> Void = { _ in }
  /// A question came up over the page (true) or the last one went away.
  var questionDidChange: (Bool) -> Void = { _ in }
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  /// "Open subpage?", a card of the window's (a Peek) or of the page (`PageCards`).
  private var pageQuestionShowing: Bool { prompt.request != nil || modals.current != nil || PageCards.hasCard(tab.id) }

  private var commandModalShowing: Bool {
    app.commandSystem.map { CommandModalLayer.showsContent($0.env.modals, miniWindowTabID: tab.id) } ?? false
  }

  /// A Peek over the page (a link of its shown here, 2026-11-06), as in the main window: the page card cut back a
  /// gutter and blurred, the Peek's card on it, its buttons beside it.
  private var peek: (handle: any BrowserHandle, sourceID: UUID)? {
    guard case .popup(let handle, let sourceID)? = modals.current, app.runtime.isPeek(handle) else { return nil }
    return (handle, sourceID)
  }

  var body: some View {
    GeometryReader { proxy in
      // Not when the engine shows the fullscreen in its own window (WebKit's): the mini-window stays as it is.
      let fullscreen = tab.liveState.isFullscreen && !tab.liveState.inEngineFullscreenWindow
      let header = MiniWindowHeaderView.height
      let cardFrame = fullscreen ? CGRect(origin: .zero, size: proxy.size)
        : CGRect(x: 8, y: header, width: proxy.size.width - 16, height: proxy.size.height - header - 8)
      // The page card sits 8 pt in from the window's edges and is built like the main window's (`PaneCard`): rounded by
      // the same rule (11 pt in macOS 26's 16 pt window; it was 8), its page 1 pt inside a faint outline, concentric.
      let radius = fullscreen ? 0 : ShellGeometry.cardCornerRadius(windowCornerRadius: app.layout.windowCornerRadius)
      let inset: CGFloat = fullscreen ? 0 : ShellGeometry.cardOutlineInset
      let pageFrame = cardFrame.insetWithin(dx: inset, dy: inset)
      let pageRadius = max(0, radius - inset)
      let peek = fullscreen ? nil : self.peek
      let peekInset = peek == nil ? 0 : ShellGeometry.margin
      ZStack(alignment: .topLeading) {
        if fullscreen {
          Color.black
        } else {
          MiniWindowBackground(cornerRadius: app.layout.windowCornerRadius)
          MiniWindowHeaderView(tab: tab, window: window, workspaceList: workspaceList)
            .frame(width: proxy.size.width, height: header)
        }
        // Behind a Peek the page and its outline close in on the Peek's spring, run by Core Animation: the page's own
        // view by its mask (`BrowserContainerView.cutBack`), the outline by `PeekCardEdges`. Draw the resting 1 pt
        // outline behind the inset page so the front overlay stays hidden at rest (WindowServer overlay promotion).
        if !fullscreen {
          PeekCardEdges(role: .fill, color: .clear, cornerRadius: radius, inset: peekInset,
                        borderColor: Color.primary.opacity(0.05), borderWidth: peekInset == 0 ? 1 : 0)
            .frame(width: cardFrame.width, height: cardFrame.height)
            .offset(x: cardFrame.minX, y: cardFrame.minY)
        }
        BrowserHostView(tab: tab, runtime: app.runtime, contentFrame: CGRect(origin: .zero, size: pageFrame.size),
                        cornerRadius: pageRadius, isMiniWindow: true, miniWindowID: miniWindowID, cutBack: peekInset,
                        browserGeneration: tab.liveState.browserGeneration)
          .frame(width: pageFrame.width, height: pageFrame.height)
          .overlay {
            // Over the engine's placeholder while its own window shows the page (as in a pane, `PaneCard`).
            if tab.liveState.inEngineFullscreenWindow {
              PoppedOutPlaceholderView(tab: tab)
                .background(palette.background)
                .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
            }
          }
          .withElevation(fullscreen ? .base : .low)
          .offset(x: pageFrame.minX, y: pageFrame.minY)
        if !fullscreen {
          PeekCardEdges(role: .outline, color: Color.primary.opacity(0.05), lineWidth: 1, cornerRadius: radius,
                        inset: peekInset, restingHidden: peekInset == 0)
            .frame(width: cardFrame.width, height: cardFrame.height)
            .offset(x: cardFrame.minX, y: cardFrame.minY)
        }
        // Saved logins and addresses under the focused field (page coordinates → the page's frame, top-left), as over a
        // pane's page (`PaneCard.pageOverlays`).
        if let passwords = app.passwords {
          passwords.suggestionsOverlay(tabID: tab.id)
            .frame(width: pageFrame.width, height: pageFrame.height)
            .offset(x: pageFrame.minX, y: pageFrame.minY)
          if let autofill = passwords.autofill {
            autofill.suggestionsOverlay(tabID: tab.id)
              .frame(width: pageFrame.width, height: pageFrame.height)
              .offset(x: pageFrame.minX, y: pageFrame.minY)
          }
        }
        // "This video can't play in Dew" (WebKit routing's bar): the page's glass toast while it shows here.
        ProtectedVideoBarOverlay(tab: tab).id(tab.id)
        // "Still waiting for <host>…" once a navigation has committed nothing for 20 s (`TabRuntime` owns the 20 s
        // timer; mounted only once `currentSlowPage` is active so normal navigations pay zero SwiftUI overlay churn).
        if tab.liveState.trouble == nil && tab.liveState.currentSlowPage != nil {
          SlowPageOverlay(tab: tab)
            .id(tab.id)
            .frame(width: pageFrame.width, height: pageFrame.height)
            .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
            .offset(x: pageFrame.minX, y: pageFrame.minY)
        }
        // Dew's card, as in a pane (`ErrorPageContent.showsInMiniWindow`): a WebKit page's every failure (WebKit keeps the
        // page it had), and a Chromium page Dew can't open (blocked, `DewBlockedPages.h`; a certificate warning) over
        // Chromium's error page. A Chromium page's other errors keep Chromium's page, which retries by itself.
        if let error = tab.liveState.loadError, ErrorPageContent.showsInMiniWindow(code: error.code, engine: tab.liveState.pageEngine) {
          ErrorPageView(tab: tab, error: error)
            .id(error)
            .frame(width: pageFrame.width, height: pageFrame.height)
            .background(palette.background)
            .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
            .offset(x: pageFrame.minX, y: pageFrame.minY)
        }
        // Stuck or crashed: only this page frosts over, with its card.
        PageTroubleOverlay(tab: tab, contentFrame: CGRect(origin: .zero, size: pageFrame.size))
          .frame(width: pageFrame.width, height: pageFrame.height)
          .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
          .offset(x: pageFrame.minX, y: pageFrame.minY)
        // ⌘F: the find bar over the top of the page, as in a pane (it slides in from under the header).
        ZStack(alignment: .top) {
          if tab.liveState.isFinding && !fullscreen {
            FindBarView(tab: tab, inMiniWindow: true).transition(.move(edge: .top))
          }
        }
        .frame(width: pageFrame.width, height: pageFrame.height, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
        .offset(x: pageFrame.minX, y: pageFrame.minY)
        .animationWrapper(FindBarView.slide, value: tab.liveState.isFinding)
        // A question or a modal over the page covers the find bar too (not the header, whose tooltips stay).
        .dewToolTipsHidden(pageQuestionShowing || commandModalShowing)
        // The page's own cards (its pop-up, its questions, its alerts: `PageCards`), over the page, as in a pane.
        // Only while this is the page's mini-window: one closing as the page pops out again keeps its hands off.
        PageCardsLayer(tabID: tab.liveState.miniWindowID == miniWindowID ? tab.id : nil, cornerRadius: pageRadius, style: .miniWindow,
                       keysBlocked: prompt.request != nil || modals.current != nil || commandModalShowing)
          .frame(width: pageFrame.width, height: pageFrame.height)
          .offset(x: pageFrame.minX, y: pageFrame.minY)
        // Persistent container: it takes clicks only while a question shows (SwiftUI hit-tests views in their removal
        // transition — the first click after answering would otherwise hit the fading scrim, see r6 notes).
        ZStack {
          if let request = prompt.request {
            ZStack {
              Color.black.opacity(0.1)
                .contentShape(Rectangle())
                .onTapGesture { prompt.answer(false) }
              ConfirmationModalView(request: request)
                .glassPanelShadow()
            }
            .transition(.opacity)
          } else if let modal = modals.current, peek == nil {
            // One of this window's own cards (not a Peek's): the page's own are in its card layer, below.
            ZStack {
              Color.black.opacity(0.1)
                .contentShape(Rectangle())
                .onTapGesture { ModalLayer.backdropTapped(modal, in: modals, app: app) }
              PresentedModalView(modal: modal, presenter: modals, popupSize: popupSize(in: pageFrame.size),
                                 popupLimit: PresentedModalView.popupLimit(in: pageFrame.size))
            }
            .transition(.opacity)
          }
        }
        .environment(\.modalCardRoom, pageFrame.width - 40)
        .frame(width: pageFrame.width, height: pageFrame.height)
        .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
        .offset(x: pageFrame.minX, y: pageFrame.minY)
        .allowsHitTesting(pageQuestionShowing)
        .animationWrapper(.easeInOut(duration: 0.2), value: pageQuestionShowing)
        // Peek: the page blurred behind it; a click beside it (on the page) closes it, as in the main window.
        if let peek, prompt.request == nil {
          let blurred = ShellGeometry.peekShrunk(cardFrame)
          Color.clear
            .contentShape(Rectangle())
            .frame(width: cardFrame.width, height: cardFrame.height)
            .offset(x: cardFrame.minX, y: cardFrame.minY)
            .onTapGesture { if let modal = modals.current { ModalLayer.backdropTapped(modal, in: modals, app: app) } }
          PeekBlurView(cornerRadius: radius, size: blurred.size)
            .frame(width: blurred.width, height: blurred.height)
            .offset(x: blurred.minX, y: blurred.minY)
            .allowsHitTesting(false)
          PeekModalContainer(handle: peek.handle, sourceTabID: peek.sourceID, presenter: modals,
                             frames: ShellGeometry.peek(over: cardFrame, buttons: 2), inMiniWindow: true)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            // The handle, not its id: a Peek made after its card shows changes id once Chromium makes its browser.
            .id(ObjectIdentifier(peek.handle))
            .transition(.opacity)
        }
        // Command modals presented while this was the key mini-window (Save password?, credentials, …).
        if let commands = app.commandSystem {
          CommandModalLayer(system: commands, windowSize: pageFrame.size, miniWindowTabID: tab.id)
            .environment(\.modalCardRoom, pageFrame.width - 40)
            .frame(width: pageFrame.width, height: pageFrame.height)
            .clipShape(RoundedRectangle(cornerRadius: pageRadius, style: .continuous))
            .offset(x: pageFrame.minX, y: pageFrame.minY)
            .allowsHitTesting(commandModalShowing)
        }
        // The page's own corner cards (a site's permission and co.), and needs-you cards while this is
        // the key window: the main window's corner view at the page's top right, at most the page's width less 24.
        let column = NeedsYouPlacement.miniWindowColumn(page: pageFrame)
        NeedsYouCornerView(host: .miniWindow(tab.id), area: column, yields: pageQuestionShowing || commandModalShowing,
                           width: column.width, presenter: modals)
          .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        // Old `ExternalTabWindowView`: toasts over the page while this is the key window (the main window hides its
        // own then), so "Copied link" and co. show where the click was.
        ToastStackView()
          .frame(width: cardFrame.width, height: cardFrame.height, alignment: .bottom)
          .offset(x: cardFrame.minX, y: cardFrame.minY)
          .opacity(window.looksKey ? 1 : 0)
          .allowsHitTesting(window.looksKey)
          .animationWrapper(.easeInOut(duration: 0.2), value: window.looksKey)
        // The first link from another app: under the header's right end, pointing at its ways out. Back once a card or
        // question over the page is gone: it would cover the card's ✓ / pop out / send to side.
        // Uses the same observable visibility rule as `MiniWindowController.canShowOverlayTip`.
        let canShowTip = tab.liveState.miniWindowOnScreen && !fullscreen && !pageQuestionShowing && !commandModalShowing && !window.showWorkspaceList
          && app.services.needsYou.cards(for: .miniWindow(tab.id)).isEmpty && modals.corner.isEmpty
        if window.showsTip, canShowTip {
          MiniWindowExternalTip(tab: tab) { window.showsTip = false }
            .frame(width: proxy.size.width - 10, alignment: .trailing)
            .offset(y: header + 4)
            .transition(.opacity)
        } else if window.offersSearchTip, canShowTip, !app.effects.miniWindows.hasActiveIntroTip,
                  let tip = app.hints?.miniWindowSearchTip() {
          // It never times out (2026-11-27): it stays until its ✓, Turn off tips, or the mini window goes.
          SidebarTipCardView(model: tip, gotIt: {
            window.offersSearchTip = false
            app.hints?.retireContextualTip(.lazyAnywhere, mastered: false)
          }, turnOffTips: { app.hints?.turnOffTips(in: app) })
            .frame(width: 264)
            .shadow(color: Color.black.opacity(0.22), radius: 14, y: 6)
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .transition(.opacity)
        }
      }
      .coordinateSpace(.named(NeedsYouCornerView.coordinateSpace))
      .onPreferenceChange(NeedsYouCornerView.FramesKey.self) { [app, tab] frames in
        MainActor.assumeIsolated { app.services.needsYou.cardFrames[.miniWindow(tab.id)] = frames.visible }
      }
      // Mission Control is open: the whole window lightly blurred under the overlay's card.
      .overlay { MissionControlBlurLayer { window.missionControlBlur } }
      .clipShape(RoundedRectangle(cornerRadius: fullscreen ? 0 : app.layout.windowCornerRadius, style: .continuous))
      .onChange(of: fullscreen) { _, on in setFullScreen(on) }
      .onChange(of: pageQuestionShowing || commandModalShowing) { _, showing in questionDidChange(showing) }
      .onAppear { if pageQuestionShowing || commandModalShowing { questionDidChange(true) } }
    }
    .ignoresSafeArea()
    // The chrome, toasts and lists follow the
    // theme like the main window (a dark theme under a light system drew dark text on the dark toast cards).
    .preferredColorScheme(palette.resolvedColorScheme)
    .onAppear {
      if !app.deferMainPaneUntilExternalLink {
        app.refreshDisplayedTabs(immediately: true)
      }
    }
  }

  /// The popup modal (548 × 548 in the main window) fits the page card with its action bar.
  private func popupSize(in card: CGSize) -> CGSize {
    CGSize(width: min(Metrics.popupModalSize.width, card.width - 32),
           height: min(Metrics.popupModalSize.height, card.height - 32 - 38))
  }
}

extension MiniWindowController {
  /// The window's content: the page, its bar and its overlays (`MiniWindowRootView`).
  func makeRootView(tab: BrowserTab) -> NSView {
    let root = MiniWindowRootView(tab: tab, miniWindowID: id, prompt: prompt, modals: modals, window: state, workspaceList: workspaceList,
                                  setFullScreen: { [weak self] on in
                                    guard let window = self?.window, window.styleMask.contains(.fullScreen) != on else { return }
                                    window.toggleFullScreen(nil)
                                  },
                                  questionDidChange: { [weak self] showing in self?.questionDidChange(showing: showing) })
      .environment(app)
      .environment(app.palette)
      .sidebarAnimationPolicy(app)
    let hosting = MiniWindowHostingView(rootView: root)
    hosting.sizingOptions = []
    return hosting
  }
}

/// The mini-window's root, as the main window's (`RootHostingView.opaqueRectForWindowMoveWhenInTitlebar`): the window
/// server moves the window from none of its title-bar strip. Unanswered, the strip (its top 32 pt, over the header's
/// buttons) was the window server's to drag: a click on ⌄, back or ✓ with a normal click's small wobble moved the window a
/// few points while the button acted. The header's empty strip (`TopBarChromeNSView`) drags the window and zooms it on a
/// double-click itself. It answers although the window is movable by its background (the main window's answers nothing
/// then): that covers the background, not this strip. AppKit's question is private: if a later macOS stops asking it,
/// the strip goes back to being draggable everywhere.
final class MiniWindowHostingView<Content: View>: NSHostingView<Content> {
  @objc(_opaqueRectForWindowMoveWhenInTitlebar) func opaqueRectForWindowMoveWhenInTitlebar() -> NSRect { bounds }
}
