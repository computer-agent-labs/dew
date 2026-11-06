import AppKit
import DewCore
import SwiftUI

/// Find-in-page bar. The shell places
/// it above the page content and slides it in from the top; this view owns its own background (`tint`) and the
/// right-aligned field/count/step/Done row. From macOS 26 the background is the frame's glass with that fill, the page's
/// top blurring through it (2026-10-29).
struct FindBarView: View {
  let tab: BrowserTab

  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @FocusState private var isFocused: Bool
  @State private var pendingFind: Task<Void, Never>?

  private var browser: (any BrowserHandle)? { app.runtime.browser(for: tab) }

  /// In Magic the bar is this page's: it sits under the toolbar band, so it takes the band's look. The palette's title
  /// bar is the focused pane's, and until the page's top is sampled (a few seconds) it has only the Mac's or the
  /// previous page's colours, while the band already has the page's `theme-color`.
  private var followsBand: Bool { palette.setting == .magic && !palette.incognito }

  private var tint: PaneToolbarTint {
    followsBand ? PaneToolbarTint(tab: tab, palette: palette) : PaneToolbarTint(color: palette.titleBar, colorScheme: palette.titleBarColorScheme)
  }

  private var queryBinding: Binding<String> {
    Binding(
      get: { tab.liveState.findQuery },
      set: { newValue in
        tab.liveState.findQuery = newValue
        scheduleFind()
      })
  }

  var body: some View {
    HStack(spacing: 0) {
      Spacer(minLength: 0)

      HStack(alignment: .firstTextBaseline, spacing: 5) {
        // An empty field has nothing to count (the engine answers "no matches" for it).
        if hasQuery, let label = FindInPageCopy.matchLabel(for: tab.liveState.findResult) {
          Text(label)
            .font(.system(size: 10, weight: .light))
            .foregroundStyle(.secondary)
            .padding(.trailing, 20)
        }

        TextField("Search", text: queryBinding)
          .textFieldStyle(.roundedBorder)
          .frame(minWidth: 0, maxWidth: 200)
          .focused($isFocused)
          .onSubmit {
            guard hasQuery else { return }
            // Not searched yet (typed within the debounce, or the bar opened with a query): search now, from the top.
            if pendingFind != nil || tab.liveState.findResult == nil { return findNow() }
            step(forward: NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
          }
          .accessibilityIdentifier("findBar.field")

        if hasQuery, let result = tab.liveState.findResult {
          let canStep = FindInPageCopy.canStep(result)
          HStack(spacing: 0) {
            Button { step(forward: false) } label: {
              Image(systemName: "chevron.left").frame(width: 25, height: 30)
            }
            .help("Previous match")
            .accessibilityLabel("Previous match")
            .buttonStyle(TopBarButtonStyle(options: canStep ? [.useSystemIcon] : [.useSystemIcon, .disabled]))
            .disabled(!canStep)
            .accessibilityIdentifier("findBar.previous")

            Divider().padding(.vertical, 5).opacity(0.5)

            Button { step(forward: true) } label: {
              Image(systemName: "chevron.right").frame(width: 25, height: 30)
            }
            .help("Next match")
            .accessibilityLabel("Next match")
            .buttonStyle(TopBarButtonStyle(options: canStep ? [.useSystemIcon] : [.useSystemIcon, .disabled]))
            .disabled(!canStep)
            .accessibilityIdentifier("findBar.next")
          }
          .frame(height: 30)
        }

        ContentNavigationButton(title: "Done", style: followsBand ? .cancelOn(tint.color) : .cancel, inModal: true, action: done)
          .frame(width: 60)
          .accessibilityIdentifier("findBar.done")
          .e2eFrame("findBar.done.\(tab.id.uuidString)")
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
    .onAppear {
      isFocused = true
      // Opened with a query (the Find pasteboard's, or this page's last search): its matches at once, so Return steps
      // through them. A page shown again with the bar still open keeps its place.
      if hasQuery, tab.liveState.findResult == nil { findNow(writesPasteboard: false) }
    }
    // Opened by Find Previous: from the first match its search lands on, one back (the last).
    .onChange(of: tab.liveState.findResult) { _, result in
      guard tab.liveState.findOpensBackward, let result, result.isFinal else { return }
      tab.liveState.findOpensBackward = false
      if FindInPageCopy.canStep(result) { step(forward: false) }
    }
    // ⌘F with the bar already open (the keys in the page): back to the field. Only for this page's ⌘F: the pane shows
    // another page's bar in this view, and that page's count isn't a ⌘F (the field took the keys from the page).
    .onChange(of: FocusRequest(tab: tab.id, count: tab.liveState.findFocusRequests)) { old, new in
      if old.tab == new.tab { isFocused = true }
    }
    .onDisappear {
      pendingFind?.cancel()
      pendingFind = nil
    }
    .accessibilityIdentifier("findBar")
  }

  private var hasQuery: Bool { !tab.liveState.findQuery.isEmpty }

  private struct FocusRequest: Equatable {
    let tab: UUID
    let count: Int
  }

  private func step(forward: Bool) {
    browser?.find(tab.liveState.findQuery, forward: forward, matchCase: false, findNext: true)
  }

  /// Done, Esc: the search ends with the bar (a debounced one too, which ran after the bar had closed), its count goes
  /// (it showed again, stale, on the next ⌘F).
  private func done() {
    pendingFind?.cancel()
    pendingFind = nil
    browser?.stopFinding(clearSelection: true)
    tab.liveState.findResult = nil
    tab.liveState.findOpensBackward = false
    tab.liveState.isFinding = false
  }

  /// 0.2 s cancellable debounce before re-running the search from the top.
  private func scheduleFind() {
    pendingFind?.cancel()
    // This page's: the pane can show another page's bar in this view before the search runs.
    let tab = self.tab, query = self.tab.liveState.findQuery
    pendingFind = Task { @MainActor in
      do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
      pendingFind = nil
      search(query, in: tab, writesPasteboard: true)
    }
  }

  /// The field's query searched now, from the top, in place of any debounced search.
  private func findNow(writesPasteboard: Bool = true) {
    pendingFind?.cancel()
    pendingFind = nil
    search(tab.liveState.findQuery, in: tab, writesPasteboard: writesPasteboard)
  }

  /// An empty field ends the search and its count, and leaves the Find pasteboard as it was.
  private func search(_ query: String, in tab: BrowserTab, writesPasteboard: Bool) {
    let browser = app.runtime.browser(for: tab)
    guard !query.isEmpty else {
      browser?.stopFinding(clearSelection: true)
      tab.liveState.findResult = nil
      return
    }
    if writesPasteboard { writeFindPasteboard(query, from: tab) }
    browser?.find(query, forward: true, matchCase: false, findNext: false)
  }

  /// The system-wide Find pasteboard (other apps' ⌘G, the next find here) gets the query, not from a private page.
  private func writeFindPasteboard(_ query: String, from tab: BrowserTab) {
    guard !app.runtime.isPrivate(tab) else { return }
    let pasteboard = NSPasteboard(name: .find)
    pasteboard.clearContents()
    pasteboard.setString(query, forType: .string)
  }
}
