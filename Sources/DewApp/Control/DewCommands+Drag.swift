import AppKit
import DewCore

/// `dew drag <from> <to>` (`DewDrag`): one press, the pointer moved, one release, as a person's drag. It goes through what
/// a click goes through (`pageInput`: the page awake, its dialogs, the agent's access to the page, a copy of the person's
/// page unless `--in-place`), and each end is checked as a click's target is before anything is pressed: a ref that's
/// stale, covered or no longer reads as it did is refused, as is an extension's frame at either end. The events are the
/// browser's own input (DevTools `Input`), never events made up in the page's script.
///
/// A page that drags with the pointer (most sortable lists and boards) sees the press, the moves and the release. One
/// that uses the browser's own drag and drop (`draggable`) starts its drag from those moves; the browser hands it over
/// instead of starting a drag of the Mac's own (`Input.setInterceptDrags`), and the drop is the browser's drag input at
/// the second end.
///
/// The drag is held to the document it began on (`documentPin`): a press that takes the page away ends it, with the
/// pointer let go and nothing dropped on the page after.
extension DewCommands {
  /// Time between pointer moves: a page that follows the pointer once a frame sees each.
  static let dragMoveGap: Duration = .milliseconds(16)

  func drag(_ args: DewArguments) async throws -> Output {
    let ends: DewDrag.Ends
    do { ends = try DewDrag.ends(args.positionals) } catch { throw Failure("\(error)", code: 2) }
    return try await pageInput(args, command: "drag") { [self] browser, page, progress in
      let pin = try await pinDocument(browser)
      return try await Self.$documentPin.withValue(pin) { try await drag(ends, browser: browser, page: page, progress: progress) }
    }
  }

  private func drag(_ ends: DewDrag.Ends, browser: any BrowserHandle, page: TabSummary, progress: InputProgress) async throws -> Output {
    // A point (`x,y`) is a place in the view, and finding a named end can scroll the view: what's at each point is held
    // first, and the drag is refused if something else is there once both ends are found.
    let held = "d" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
    for (target, key) in [(ends.from, held + "f"), (ends.to, held + "t")] {
      guard case .point(let x, let y) = DewArguments.coordinates(target) else { continue }
      _ = try await evaluateInDewWorld(browser, Self.dragPointScript(key: key, x: x, y: y, hold: true))
    }
    let letGo = "(() => { const S = self.__dewDragAt; if (S) { delete S[\(Self.jsString(held + "f"))]; delete S[\(Self.jsString(held + "t"))]; } return 1; })()"
    defer { Task { @MainActor [self] in _ = try? await evaluateInDewWorld(browser, letGo) } }
    // The drop first, then the press: the press's look is the last before the pointer goes down. Either look can
    // scroll its end into view; the checks just before the press see whether the other moved.
    // Each end is held to what a gate judged there: the press `clickExpectation`, the drop `dropExpectation`.
    let to = try await Self.$clickExpectation.withValue(Self.dropExpectation) { try await dragEnd(ends.to, in: browser, page: page, progress: progress) }
    // Keep `toKey` held in `self.__dewClick` across `dragEnd(ends.from)` and the final `pressCheck` for both ends;
    // this `defer` runs only when the `pageInput` closure exits after the drag ends (or throws).
    let toKey = progress.clickKey
    progress.clickKey = nil
    defer { if let toKey { Task { @MainActor [self] in await releaseClick(toKey, in: browser) } } }
    let from = try await dragEnd(ends.from, in: browser, page: page, progress: progress)
    for (end, key) in [(from, held + "f"), (to, held + "t")] where end.ready == nil {
      let judged = key.hasSuffix("t") ? Self.dropExpectation : Self.clickExpectation
      let still = try await evaluateInDewWorld(browser, Self.dragPointScript(key: key, x: end.point.x, y: end.point.y, hold: false, expect: judged))
      if still as? String == "changed" { throw Failure("what's at \(end.point.label) changed before the drag began, so nothing was pressed: look again") }
      guard still as? Bool == true else {
        throw Failure("finding the other end moved the page under \(end.point.label), so nothing was pressed: give both ends as refs, "
                        + "selectors or text=, or scroll first (dew scroll), then look again")
      }
    }

    var said = "dragged \(from.point.label) at \(Int(from.point.x)),\(Int(from.point.y)) to \(to.point.label) at \(Int(to.point.x)),\(Int(to.point.y))"
    var data: [String: Any] = [
      "from": ["x": from.point.x, "y": from.point.y, "target": from.point.label],
      "to": ["x": to.point.x, "y": to.point.y, "target": to.point.label],
    ]
    if let ready = from.ready, let why = ready.waitedFor {
      let state = ["disabled": "enabled", "hidden": "shown", "gone": "shown", "covered": "uncovered", "moving": "still"][why] ?? why
      said += " after waiting \(String(format: "%.1f", ready.waited)) s for it to be \(state)"
      data["waitedMs"] = Int((ready.waited * 1000).rounded())
      data["waitedFor"] = state
    }

    await showTarget(.click, at: from.point, in: browser, page: page)
    let base: [String: any Sendable] = ["button": "left", "pointerType": "mouse"]
    func at(_ x: Double, _ y: Double, _ extra: [String: any Sendable]) -> [String: any Sendable] {
      base.merging(["x": x, "y": y]) { $1 }.merging(extra) { $1 }
    }
    progress.pressing = true
    try Task.checkCancellation()
    progress.started = true
    _ = try await browser.devToolsMethod("Input.dispatchMouseEvent", params: at(from.point.x, from.point.y, ["type": "mouseMoved", "button": "none"]))
    try await startSettleWatch(progress)
    if let ready = from.ready { await noteBeforePress(ready, in: browser) }
    // A page's own drag and drop is handed to Dew by the browser, never started as the Mac's (which would follow the
    // person's real pointer, not this one): asked for on every drag, before the press, since selected text drags too.
    // A press that would start one the browser can't hand over is refused.
    let intercepting = (try? await browser.devToolsMethod("Input.setInterceptDrags", params: ["enabled": true])) != nil
    defer { if intercepting { Task { @MainActor in _ = try? await browser.devToolsMethod("Input.setInterceptDrags", params: ["enabled": false]) } } }
    let dragKind = await startsBrowserDrag(at: from.point, in: browser)
    let draggable = dragKind.element || dragKind.selection
    if draggable, !intercepting {
      throw Failure("\(from.point.label) starts the page's own drag and drop, which this Dew can't take over, so nothing was pressed")
    }

    // The last looks before the press: both ends still where they were found, still what they were, no extension's
    // frame at either. The press's own end last.
    let nothing = "nothing was pressed"
    for (end, judged) in [(to, Self.dropExpectation), (from, Self.clickExpectation)] {
      try await refuseExtensionFrame(atX: end.point.x, y: end.point.y, in: browser)
      guard let ready = end.ready else { continue }
      let changed = try await Self.$clickExpectation.withValue(judged) {
        try await pressCheck(ready, ref: end.ref, page: page, nothing: nothing, in: browser)
      }
      if let why = changed {
        if why == Self.unreadRef { throw Failure("Dew couldn't read \(end.target) to check it, so \(nothing) (\(DewRefCheck.again(tab: Self.tabArgument(page))))") }
        throw Failure("\(end.point.label) changed before the drag began (\(why)), so \(nothing). Both ends must show at once: "
                        + "scroll so they do (dew scroll), then look again")
      }
    }

    // What the page's drag carries (`dataTransfer`), as the browser hands it over once the move starts it, so the drop
    // reads what was dragged. Kept until the drag ends; a drag none was handed for drops with nothing.
    var dragged: [String: Any]?
    let dragWatch = draggable ? browser.observeDevToolsEvents { method, params in
      if method == "Input.dragIntercepted", dragged == nil { dragged = params["data"] as? [String: Any] }
    } : nil
    defer { withExtendedLifetime(dragWatch) {} }

    // Counted as it goes, with nothing awaited between the last check and the press.
    let pagesBefore = (try? app)?.tabs.count
    try Task.checkCancellation()
    progress.presses += 1
    try refuseMovedPage(browser)
    _ = try await browser.devToolsMethod("Input.dispatchMouseEvent", params: at(from.point.x, from.point.y, ["type": "mousePressed", "buttons": 1, "clickCount": 1]))
    // Pressed: from here on the pointer is always let go, wherever the drag stopped.
    var last = (x: from.point.x, y: from.point.y)
    // Still the page the drag began on, before each move and above all before anything is let go there.
    func samePage() async throws { if try await leftDocument(browser) { throw Self.pageMoved } }
    do {
      for step in DewDrag.path(from: (from.point.x, from.point.y), to: (to.point.x, to.point.y)) {
        try await Task.sleep(for: Self.dragMoveGap)
        try await samePage()
        try await send(browser, "Input.dispatchMouseEvent", at(step.x, step.y, ["type": "mouseMoved", "buttons": 1]), progress: progress)
        last = step
      }
      let sendDrop = dragKind.element || dragged != nil
      if sendDrop {
        let drop: [String: any Sendable] = dragged?.mapValues(Self.sendable)
          ?? ["items": [[String: any Sendable]](), "dragOperationsMask": 1 | 2 | 16]
        for type in ["dragEnter", "dragOver", "drop"] {
          try await samePage()
          try await send(browser, "Input.dispatchDragEvent", ["type": type, "x": to.point.x, "y": to.point.y, "data": drop], progress: progress)
        }
      }
      // A drop of the browser's own can take the page elsewhere: that's what it did, and the pointer is only let go.
      if !sendDrop { try await samePage() }
    } catch {
      _ = try? await browser.devToolsMethod("Input.dispatchMouseEvent", params: at(last.x, last.y, ["type": "mouseReleased", "buttons": 0, "clickCount": 1]))
      if error is CancellationError { throw error }
      throw Failure("the drag stopped partway, after the press (\((error as? Failure)?.message ?? "\(error)")); the pointer was let go at \(Int(last.x)),\(Int(last.y)), "
                      + "so part of it reached the page: look before trying again")
    }
    if dragKind.element || dragged != nil { data["browserDrag"] = true }
    let output = Output(said, data: data)
    progress.output = output
    try await send(browser, "Input.dispatchMouseEvent", at(to.point.x, to.point.y, ["type": "mouseReleased", "buttons": 0, "clickCount": 1]), progress: progress)
    if let ready = from.ready {
      let key = ready.key
      progress.unchanged = { [self] in
        guard (try? app)?.tabs.count == pagesBefore, pageDialog(of: page) == nil else { return false }
        return await unchangedSincePress(key, in: browser)
      }
    }
    return output
  }

  /// One end of a drag, found as a click finds its target: a point as it is; a ref, a selector or `text=` once it's
  /// actionable (`actionablePoint`), held for the checks before the press.
  struct DragEnd {
    var target: String
    var point: (x: Double, y: Double, label: String)
    var ready: ReadyTarget?
    var ref: Int? { target.hasPrefix("@") ? Int(target.dropFirst()) : nil }
  }

  private func dragEnd(_ target: String, in browser: any BrowserHandle, page: TabSummary, progress: InputProgress) async throws -> DragEnd {
    guard DewArguments.coordinates(target) == .none else {
      let found = try await point(of: target, in: browser, page: page)
      return DragEnd(target: target, point: found, ready: nil)
    }
    let found = try await actionablePoint(of: target, in: browser, page: page, progress: progress)
    return DragEnd(target: target, point: (found.x, found.y, found.label), ready: found)
  }

  /// Holds what's at a point of the view in Dew's world (`hold`), or says whether it's still what's there (`changed`: it
  /// is, and no longer what a gate judged it by), letting go of it.
  static func dragPointScript(key: String, x: Double, y: Double, hold: Bool, expect: ClickExpectation? = nil) -> String {
    """
      (() => {
        \(Self.pageHelpers)
        \(Self.gateFacts)
        const S = self.__dewDragAt || (self.__dewDragAt = {});
        const k = \(Self.jsString(key));
        const now = deepHit(\(x), \(y));
        if (\(hold)) { S[k] = now || null; return true; }
        const same = !!now && S[k] === now;
        delete S[k];
        const print = \(expect.map { Self.jsString($0.print) } ?? "null");
        if (same && print !== null && JSON.stringify(gateFacts(now)) !== print) return 'changed';
        return same;
      })()
      """
  }

  /// Whether a press and move at `point` starts the browser's own drag and drop: `element` when what's there, or a box
  /// round it, is `draggable` (a link and a picture are unless they say otherwise); `selection` when `point` sits inside
  /// currently selected text. Read in Dew's world; nothing of the page is changed.
  private func startsBrowserDrag(at point: (x: Double, y: Double, label: String), in browser: any BrowserHandle) async -> (element: Bool, selection: Bool) {
    let script = """
      (() => {
        \(Self.pageHelpers)
        const x = \(point.x), y = \(point.y);
        for (let el = deepHit(x, y); el && el.nodeType === 1; el = el.parentElement) {
          if (el.getAttribute('draggable') === 'false') break;
          if (el.draggable) return 'element';
        }
        const sel = window.getSelection();
        if (sel && !sel.isCollapsed) {
          for (let i = 0; i < sel.rangeCount; i++) {
            for (const r of sel.getRangeAt(i).getClientRects()) {
              if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) return 'selection';
            }
          }
        }
        return 'none';
      })()
      """
    let kind = (try? await evaluateInDewWorld(browser, script)) as? String ?? "none"
    return (kind == "element", kind == "selection")
  }
}
