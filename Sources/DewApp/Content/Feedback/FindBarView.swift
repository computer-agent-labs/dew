import AppKit
import DewCore
import SwiftUI

/// Find-in-page bar. The shell places
/// it above the page content and slides it in from the top; this view owns its own background (`tint`) and the
/// right-aligned field/count/step/Done row. From macOS 26 the background is the frame's glass with that fill, the page's
/// top blurring through it (2026-10-29). A mini-window and a Peek show it over the top of their page too.
struct FindBarView: View {
  /// Whose find it is: a page's (in a pane or a mini-window), or a Peek's, whose page has no tab.
  private let tab: BrowserTab?
  private let peek: (any BrowserHandle)?
  private let find: any FindInPageState
  /// Under a mini-window's header or at the top of a Peek's card: on the frame's colour, not under a page's band.
  private let onFrame: Bool

  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @FocusState private var isFocused: Bool
  @State private var pendingFind: Task<Void, Never>?
  /// Done or Esc: the bar is going, its field has let the keys go and doesn't ask for them again (`askForFocusAgain`).
  @State private var closing = false

  init(tab: BrowserTab, inMiniWindow: Bool = false) {
    self.tab = tab; peek = nil; find = tab.liveState; onFrame = inMiniWindow
  }

  init(peek: any BrowserHandle, find: PeekFindState) {
    tab = nil; self.peek = peek; self.find = find; onFrame = true
  }

  private var browser: (any BrowserHandle)? { peek ?? tab.flatMap { app.runtime.browser(for: $0) } }

  /// In Magic the bar is this page's: it sits under the toolbar band, so it takes the band's look. The palette's title
  /// bar is the focused pane's, and until the page's top is sampled (a few seconds) it has only the Mac's or the
  /// previous page's colours, while the band already has the page's `theme-color`.
  private var followsBand: Bool { !onFrame && palette.setting == .magic && !palette.incognito }

  private var tint: PaneToolbarTint {
    if onFrame { return .frame(palette) }
    return followsBand ? PaneToolbarTint(tab: tab, palette: palette) : PaneToolbarTint(color: palette.titleBar, colorScheme: palette.titleBarColorScheme)
  }

  private var queryBinding: Binding<String> {
    Binding(
      get: { find.findQuery },
      set: { newValue in
        // Return ends the field's editing, which sets its text again: the same text is a step (`onSubmit`), not a new
        // search. Taken for one, it held Return's step back as a search from the top, which the engine left unanswered:
        // Return did nothing.
        guard newValue != find.findQuery else { return }
        find.findQuery = newValue
        scheduleFind()
      })
  }

  var body: some View {
    HStack(spacing: 0) {
      Spacer(minLength: 0)

      HStack(alignment: .firstTextBaseline, spacing: 5) {
        // An empty field has nothing to count (the engine answers "no matches" for it). Always there, empty until the
        // count: added as the search answered, it showed at its place while the bar was still sliding in.
        let count = hasQuery ? FindInPageCopy.matchLabel(for: find.findResult) ?? "" : ""
        Text(count)
          .font(.system(size: 10, weight: .light))
          .foregroundStyle(.secondary)
          .padding(.trailing, 20)
          .accessibilityHidden(count.isEmpty)

        TextField("Search", text: queryBinding)
          .textFieldStyle(.roundedBorder)
          .frame(minWidth: 0, maxWidth: 200)
          .focused($isFocused)
          // For the keyboard: this field is typed in like the page's own (`FindFieldRegistry`).
          .background(FindFieldProbe(tabID: tab?.id).allowsHitTesting(false))
          .onSubmit {
            guard hasQuery else { return }
            // Not searched yet (typed within the debounce, or the bar opened with a query): search now, from the top.
            if pendingFind != nil || find.findResult == nil { return findNow() }
            // Pointer action: find-shift-click
            step(forward: NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
          }
          .accessibilityIdentifier("findBar.field")
          .e2eFrame("findBar.field.\(tab?.id.uuidString ?? "peek")")

        // Always there, off until there's a match to step to: they came in with the search's first answer, between the
        // field and Done, so the field moved left by their width just after ⌘F's bar appeared (and the row grew
        // taller), and back as Done ended the search while the bar left.
        HStack(spacing: 0) {
          Button { step(forward: false) } label: {
            Image(systemName: "chevron.left").frame(width: 25, height: 30)
          }
          .accessibilityLabel("Previous match")
          .buttonStyle(TopBarButtonStyle(options: canStep ? [.useSystemIcon] : [.useSystemIcon, .disabled]))
          .disabled(!canStep)
          // Outside `disabled`: a disabled button still says what it is.
          .dewToolTip("Previous match")
          .accessibilityIdentifier("findBar.previous")

          Divider().padding(.vertical, 5).opacity(0.5)

          Button { step(forward: true) } label: {
            Image(systemName: "chevron.right").frame(width: 25, height: 30)
          }
          .accessibilityLabel("Next match")
          .buttonStyle(TopBarButtonStyle(options: canStep ? [.useSystemIcon] : [.useSystemIcon, .disabled]))
          .disabled(!canStep)
          .dewToolTip("Next match")
          .accessibilityIdentifier("findBar.next")
          .e2eFrame("findBar.next.\(tab?.id.uuidString ?? "peek")")
        }
        .frame(height: 30)

        ContentNavigationButton(title: "Done", style: followsBand ? .cancelOn(tint.color) : .cancel, inModal: true, action: done)
          .frame(width: 60)
          .accessibilityIdentifier("findBar.done")
          .e2eFrame("findBar.done.\(tab?.id.uuidString ?? "peek")")
      }
      .padding(.trailing, 10)
      .padding(.vertical, 10)
    }
    .background {
      if LiquidGlass.isAvailable {
        FrameGlass(fill: tint.color, shape: Rectangle(),
                   fillOpacity: palette.incognito ? InkGlass.glassFillOpacity : nil)
      } else {
        tint.color
      }
    }
    // On its colour, in that colour's appearance: in Magic it is the page's (a white page's on a dark Mac, under the dark
    // frame), so the frame's appearance left the count and the arrows light on white.
    .colorScheme(ifSet: tint.colorScheme)
    .onExitCommand(perform: done)
    .task { await askForFocusAgain() }
    .onAppear {
      isFocused = true
      // Opened with a query (the Find pasteboard's, or this page's last search): its matches at once, so Return steps
      // through them. A page shown again with the bar still open keeps its place.
      if hasQuery, find.findResult == nil { findNow(writesPasteboard: false) }
    }
    // Opened by Find Previous: from the first match its search lands on, one back (the last).
    .onChange(of: find.findResult) { _, result in
      guard find.findOpensBackward, let result, result.isFinal else { return }
      find.findOpensBackward = false
      if FindInPageCopy.canStep(result) { step(forward: false) }
    }
    // ⌘F with the bar already open (the keys in the page): back to the field. Only for this page's ⌘F: the pane shows
    // another page's bar in this view, and that page's count isn't a ⌘F (the field took the keys from the page).
    .onChange(of: FocusRequest(owner: ObjectIdentifier(find), count: find.findFocusRequests)) { old, new in
      if old.owner == new.owner { isFocused = true }
    }
    .onDisappear {
      pendingFind?.cancel()
      pendingFind = nil
    }
    .accessibilityIdentifier("findBar")
    .uiAnchor("findBar")
  }

  private var hasQuery: Bool { !find.findQuery.isEmpty }
  /// ‹ › step through the matches of the field's text, once the engine has counted some.
  private var canStep: Bool { hasQuery && FindInPageCopy.canStep(find.findResult) }

  private struct FocusRequest: Equatable {
    /// Whose find: a page's or a Peek's.
    let owner: ObjectIdentifier
    let count: Int
  }

  private func step(forward: Bool) {
    browser?.find(find.findQuery, forward: forward, matchCase: false, findNext: true)
  }

  /// How many times, and how far apart, the field asks for the keys again after the bar appears.
  static let focusRetries = 5
  static let focusRetryInterval: Duration = .milliseconds(30)

  /// ⌘F's field asks for the keys as the bar appears (`onAppear`), but SwiftUI can drop a focus asked for in the turn its
  /// view comes in, while the field isn't in the window's focus loop yet: on a busy Mac the page kept the keys and the
  /// typing went there (measured on a test Mac after heavy pages: a Peek's bar every time, a pane's sometimes). It asks
  /// again a few frames later, until it has them. A click meanwhile is the person's own choice of where the keys go and
  /// ends it.
  private func askForFocusAgain() async {
    // Only a click stops it. A focus move made from the keyboard within its ~150 ms on a busy Mac (⌘L right after ⌘F,
    // say) isn't caught, and the field could take the keys back; stopping on a key press too would close that gap.
    let clicks = ClickWatch()
    defer { clicks.stop() }
    for _ in 0..<Self.focusRetries {
      try? await Task.sleep(for: Self.focusRetryInterval)
      // Closing: the view stays for its slide out, and the field taking the keys back would bring its glow over the band.
      guard !Task.isCancelled, !closing, !isFocused, !clicks.clicked else { return }
      isFocused = true
    }
  }

  /// Done, Esc: the search ends with the bar (a debounced one too, which ran after the bar had closed), its count goes
  /// (it showed again, stale, on the next ⌘F). The field lets the keys go first and the bar slides out a turn later:
  /// the field's focus glow is AppKit's, drawn outside the bar's clip, and sliding out with it it went up over the band
  /// or a mini-window's header after the bar had gone under it. (`focusEffectDisabled` leaves it.)
  private func done() {
    pendingFind?.cancel()
    pendingFind = nil
    browser?.stopFinding(clearSelection: true)
    find.findResult = nil
    find.findOpensBackward = false
    closing = true
    isFocused = false
    let find = find
    Task { @MainActor in Self.setShown(false, for: find) }
  }

  /// The bar's slide in and out, the same over a page in a pane, a mini-window's page and a Peek.
  static let slide: Animation = .easeInOut(duration: 0.2)

  /// Opens or closes `find`'s bar, sliding (as the app's animations allow). Only opening and closing slide: a pane showing
  /// another page's bar, or none, swaps it at once (the bar's view is the pane's, kept across its pages).
  static func setShown(_ shown: Bool, for find: any FindInPageState) {
    withAppAnimation(slide) { find.isFinding = shown }
  }

  /// 0.2 s cancellable debounce before re-running the search from the top.
  private func scheduleFind() {
    pendingFind?.cancel()
    // This page's: the pane can show another page's bar in this view before the search runs.
    let target = searchTarget, query = find.findQuery
    pendingFind = Task { @MainActor in
      do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
      pendingFind = nil
      search(query, in: target, writesPasteboard: true)
    }
  }

  /// The field's query searched now, from the top, in place of any debounced search.
  private func findNow(writesPasteboard: Bool = true) {
    pendingFind?.cancel()
    pendingFind = nil
    search(find.findQuery, in: searchTarget, writesPasteboard: writesPasteboard)
  }

  /// The bar's find and page as they are now, for a search that runs later.
  private struct SearchTarget {
    let find: any FindInPageState
    let browser: (any BrowserHandle)?
    let isPrivate: Bool
  }

  private var searchTarget: SearchTarget {
    let isPrivate = tab.map { app.runtime.isPrivate($0) } ?? peek?.profile.isIncognito ?? false
    return SearchTarget(find: find, browser: browser, isPrivate: isPrivate)
  }

  /// An empty field ends the search and its count, and leaves the Find pasteboard as it was.
  private func search(_ query: String, in target: SearchTarget, writesPasteboard: Bool) {
    guard !query.isEmpty else {
      target.browser?.stopFinding(clearSelection: true)
      target.find.findResult = nil
      return
    }
    // The system-wide Find pasteboard (other apps' ⌘G, the next find here) gets the query, not from a private page.
    if writesPasteboard, !target.isPrivate {
      let pasteboard = NSPasteboard(name: .find)
      pasteboard.clearContents()
      pasteboard.setString(query, forType: .string)
    }
    target.browser?.find(query, forward: true, matchCase: false, findNext: false)
  }
}

/// Notes a click in the app while the find field asks for the keys again (`FindBarView.askForFocusAgain`).
@MainActor
private final class ClickWatch {
  private(set) var clicked = false
  private var monitor: Any?

  init() {
    // Pointer action: none — a click only ends the find field's asking for the keys again; the click goes on as it is
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
      MainActor.assumeIsolated { self?.clicked = true }
      return event
    }
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }
}

/// The probe under the find field (`FindFieldRegistry`): an AppKit view with the field's frame, naming its page.
private struct FindFieldProbe: NSViewRepresentable {
  let tabID: UUID?
  func makeNSView(context: Context) -> FindFieldProbeView {
    let view = FindFieldProbeView()
    view.tabID = tabID
    FindFieldRegistry.register(view)
    return view
  }
  func updateNSView(_ view: FindFieldProbeView, context: Context) { view.tabID = tabID }
}
