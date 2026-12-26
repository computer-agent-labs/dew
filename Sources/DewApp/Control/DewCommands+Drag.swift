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
/// A page can show another place to drop once the drag has begun (a Delete bin that comes up where a folder was), so what's
/// at the second end is looked at again right before anything is let go there, when a gate judged the drag (`dropRefusal`).
/// A drag that stops partway is put back where it began, never let go where the pointer happens to be.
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
    var points: [String: ReadyTarget] = [:]
    for target in [ends.from, ends.to] where DewArguments.coordinates(target) != .none {
      points[target] = try await heldPoint(try await point(of: target, in: browser, page: page), in: browser, progress: progress)
      progress.clickKey = nil
    }
    defer { Task { @MainActor [self, points] in for held in points.values { await releaseClick(held.key, in: browser) } } }
    // The drop first, then the press: the press's look is the last before the pointer goes down. Either look can
    // scroll its end into view; the checks just before the press see whether the other moved.
    // Each end is held to what a gate judged there: the press `clickExpectation`, the drop `dropExpectation`.
    let to = try await Self.$clickExpectation.withValue(Self.dropExpectation) { try await dragEnd(ends.to, held: points[ends.to], in: browser, page: page, progress: progress) }
    // Keep `toKey` held in `self.__dewClick` across `dragEnd(ends.from)` and the final `pressCheck` for both ends;
    // this `defer` runs only when the `pageInput` closure exits after the drag ends (or throws).
    let toKey = progress.clickKey
    progress.clickKey = nil
    defer { if let toKey { Task { @MainActor [self] in await releaseClick(toKey, in: browser) } } }
    let from = try await dragEnd(ends.from, held: points[ends.from], in: browser, page: page, progress: progress)
    for end in [from, to] where points[end.target] != nil {
      guard try await evaluateInDewWorld(browser, Self.stillAtPointScript(end.ready)) as? Bool == true else {
        throw Failure("finding the other end moved the page under \(end.point.label), so nothing was pressed: give both ends as refs, "
                        + "selectors or text=, or scroll first (dew scroll), then look again")
      }
    }

    var said = "dragged \(from.point.label) at \(Int(from.point.x)),\(Int(from.point.y)) to \(to.point.label) at \(Int(to.point.x)),\(Int(to.point.y))"
    var data: [String: Any] = [
      "from": ["x": from.point.x, "y": from.point.y, "target": from.point.label],
      "to": ["x": to.point.x, "y": to.point.y, "target": to.point.label],
    ]
    if let why = from.ready.waitedFor {
      let state = ["disabled": "enabled", "hidden": "shown", "gone": "shown", "covered": "uncovered", "moving": "still"][why] ?? why
      said += " after waiting \(String(format: "%.1f", from.ready.waited)) s for it to be \(state)"
      data["waitedMs"] = Int((from.ready.waited * 1000).rounded())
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
    await noteBeforePress(from.ready, in: browser)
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
    _ = try await evaluateInDewWorld(browser, Self.dropNoteScript([from.ready, to.ready]))
    for (end, judged) in [(to, Self.dropExpectation), (from, Self.clickExpectation)] {
      try await refuseExtensionFrame(atX: end.point.x, y: end.point.y, in: browser)
      let changed = try await Self.$clickExpectation.withValue(judged) {
        try await pressCheck(end.ready, ref: end.ref, page: page, nothing: nothing, in: browser)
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
    var overPage: [String: any Sendable]?
    // Still the page the drag began on, before each move and above all before anything is let go there.
    func samePage() async throws { if try await leftDocument(browser) { throw Self.pageMoved } }
    func mayDrop() async throws {
      if let why = try await dropRefusal(at: to, dragging: from, in: browser) { throw Failure(why) }
    }
    var sendDrop = false
    do {
      for step in DewDrag.path(from: (from.point.x, from.point.y), to: (to.point.x, to.point.y)) {
        try await Task.sleep(for: Self.dragMoveGap)
        try await samePage()
        try await send(browser, "Input.dispatchMouseEvent", at(step.x, step.y, ["type": "mouseMoved", "buttons": 1]), progress: progress)
        last = step
      }
      // What the last move made the page show is there by then.
      try await Task.sleep(for: Self.dragMoveGap)
      sendDrop = dragKind.element || dragged != nil
      if sendDrop {
        let drop: [String: any Sendable] = dragged?.mapValues(Self.sendable)
          ?? ["items": [[String: any Sendable]](), "dragOperationsMask": 1 | 2 | 16]
        for type in ["dragEnter", "dragOver", "drop"] {
          try await samePage()
          if type == "drop" { try await mayDrop() }
          overPage = type == "drop" ? nil : drop
          try await send(browser, "Input.dispatchDragEvent", ["type": type, "x": to.point.x, "y": to.point.y, "data": drop], progress: progress)
        }
      }
      // A drop of the browser's own can take the page elsewhere: that's what it did, and the pointer is only let go.
      if !sendDrop {
        try await samePage()
        try await mayDrop()
      }
    } catch {
      // Stopped or not, in a task of its own: the pointer is let go before this answers.
      let (at, carried) = (last, overPage)
      let end = await Task { @MainActor [self] in await putBack(from, at: at, carried: carried, in: browser) }.value
      if error is CancellationError { throw error }
      throw Failure("the drag stopped partway, after the press (\((error as? Failure)?.message ?? "\(error)")); the pointer was let go at "
                      + "\(Int(end.x)),\(Int(end.y)), so part of it reached the page: look before trying again")
    }
    if dragKind.element || dragged != nil { data["browserDrag"] = true }
    let output = Output(said, data: data)
    progress.output = output
    // The browser's own drop is over by now, and the page may have drawn anything there since: the button only comes up.
    let end = sendDrop ? Self.outsidePage : (x: to.point.x, y: to.point.y)
    try await send(browser, "Input.dispatchMouseEvent", at(end.x, end.y, ["type": "mouseReleased", "buttons": 0, "clickCount": 1]), progress: progress)
    let key = from.ready.key
    progress.unchanged = { [self] in
      guard (try? app)?.tabs.count == pagesBefore, pageDialog(of: page) == nil else { return false }
      return await unchangedSincePress(key, in: browser)
    }
    return output
  }

  /// One end of a drag, found as a click finds its target: a point as what's there; a ref, a selector or `text=` once it's
  /// actionable (`actionablePoint`). Held for the checks before the press and before it's let go.
  struct DragEnd {
    var target: String
    var ready: ReadyTarget
    var point: (x: Double, y: Double, label: String) { (ready.x, ready.y, ready.label) }
    var ref: Int? { target.hasPrefix("@") ? Int(target.dropFirst()) : nil }
  }

  private func dragEnd(_ target: String, held: ReadyTarget?, in browser: any BrowserHandle, page: TabSummary, progress: InputProgress) async throws -> DragEnd {
    if let held { return DragEnd(target: target, ready: held) }
    return DragEnd(target: target, ready: try await actionablePoint(of: target, in: browser, page: page, progress: progress))
  }

  // MARK: Letting go

  /// Where the pointer is let go so that nothing gets what it holds.
  private static let outsidePage = (x: -10.0, y: -10.0)

  /// Why what's dragged may not be let go at `end` now; nil: it may, and nothing was awaited since the page said so. The
  /// place itself must still be there, or a box it was in (a list moves its rows aside for what's dragged). Anything there
  /// that wasn't as the drag began, but for what's dragged and the picture of it that follows the pointer, is judged by the
  /// gate that judged the end (`dropJudge`): a Delete bin that came up there is never dropped on. With no gate, nothing.
  private func dropRefusal(at end: DragEnd, dragging from: DragEnd, in browser: any BrowserHandle) async throws -> String? {
    guard let judge = Self.dropJudge else { return nil }
    try await refuseExtensionFrame(atX: end.point.x, y: end.point.y, in: browser)
    for _ in 0..<5 {
      let look = try await evaluateInDewWorld(browser, Self.dropLookScript(end.ready, dragging: from.ready)) as? [String: Any]
      if let why = look?["why"] as? String { return "\(end.point.label): \(why)" }
      guard let new = (look?["new"] as? NSNumber)?.intValue else { return "Dew couldn't look at \(end.point.label) before letting go" }
      guard new > 0 else { return nil }
      for i in 0..<new {
        if let why = await judge(browser, "self.__dewClick[\(Self.jsString(end.ready.key))].fresh[\(i)][0]") { return why }
      }
      // Each may have what's dragged, as it was judged: looked at again, since judging took time.
    }
    return "\(end.point.label) kept changing"
  }

  /// Ends a drag that may not go on: what's dragged goes back where it began and is let go there, or outside the page when
  /// something else is there now. Letting go where the press was is a click to a page: that click is kept from it
  /// (`swallowClickScript`). Where the pointer was let go.
  private func putBack(_ from: DragEnd, at last: (x: Double, y: Double), carried: [String: any Sendable]?, in browser: any BrowserHandle) async -> (x: Double, y: Double) {
    func mouse(_ type: String, _ at: (x: Double, y: Double)) async {
      _ = try? await browser.devToolsMethod("Input.dispatchMouseEvent", params: [
        "type": type, "x": at.x, "y": at.y, "button": "left", "pointerType": "mouse", "buttons": type == "mouseMoved" ? 1 : 0,
        "clickCount": type == "mouseMoved" ? 0 : 1] as [String: any Sendable])
    }
    var end = last
    // Another page since: nothing of the drag is in it.
    if (try? await leftDocument(browser)) == false {
      if let carried {
        _ = try? await browser.devToolsMethod("Input.dispatchDragEvent", params: ["type": "dragCancel", "x": last.x, "y": last.y, "data": carried] as [String: any Sendable])
      }
      end = (from.point.x, from.point.y)
      await mouse("mouseMoved", end)
      try? await Task.sleep(for: Self.dragMoveGap)
      if (try? await evaluateInDewWorld(browser, Self.swallowClickScript(from.ready))) as? Bool != true {
        end = Self.outsidePage
        await mouse("mouseMoved", end)
      }
    }
    await mouse("mouseReleased", end)
    // Over now: that click has come, or none does (the browser's own drag ends in none), and the next one is the page's.
    _ = try? await evaluateInDewWorld(browser, Self.passClicksScript(from.ready))
    return end
  }

  /// Keeps the next click from the page, for a drag let go where it was pressed, until `passClicksScript`: whether what was
  /// pressed is still what's there (else nothing is kept).
  static func swallowClickScript(_ from: ReadyTarget) -> String {
    #"""
    ((key, x, y) => {
      \#(pageHelpers)
      const P = self.__dewClick && self.__dewClick[key];
      if (!P || !P.el.isConnected || !landsOn(deepHit(x, y), P.el)) return false;
      const views = [...new Set([window, P.el.ownerDocument.defaultView])].filter(Boolean);
      const keep = e => { if (e.isTrusted) { e.preventDefault(); e.stopImmediatePropagation(); done(); } };
      const done = () => views.forEach(v => v.removeEventListener('click', keep, true));
      views.forEach(v => v.addEventListener('click', keep, true));
      P.passClicks = done;
      setTimeout(done, 500);
      return true;
    })(\#(jsString(from.key)), \#(from.x), \#(from.y))
    """#
  }

  static func passClicksScript(_ from: ReadyTarget) -> String {
    "(() => { const P = self.__dewClick && self.__dewClick[\(jsString(from.key))]; if (P && P.passClicks) P.passClicks(); return 1; })()"
  }

  /// Whether what was held at a point is still what's there.
  static func stillAtPointScript(_ held: ReadyTarget) -> String {
    "(() => { \(pageHelpers) const P = self.__dewClick && self.__dewClick[\(jsString(held.key))]; return !!P && P.el === deepHit(\(held.x), \(held.y)); })()"
  }

  /// `stackAt(x, y)`: everything there that takes the pointer, top first, into shadow roots and frames Dew can see into.
  private static let dropHelpers = #"""
    const stackAt = (x, y) => {
      const out = [], roots = new Set();
      const walk = (root, x, y) => {
        if (roots.has(root) || roots.size > 30) return;
        roots.add(root);
        for (const el of root.elementsFromPoint(x, y)) {
          if (out.includes(el)) continue;
          const inner = shadowOf(el);
          if (inner) walk(inner, x, y);
          if ((el.tagName === 'IFRAME' || el.tagName === 'FRAME') && el.contentDocument) {
            const o = contentOrigin(el);
            walk(el.contentDocument, x - o.x, y - o.y);
          }
          if (!out.includes(el)) out.push(el);
        }
      };
      walk(document, x, y);
      return out;
    };
    const printOf = el => JSON.stringify(gateFacts(el));
    const called = el => nameOf(el, roleOf(el));
    """#

  /// Keeps what each end is as the drag begins, for `dropLookScript`.
  static func dropNoteScript(_ ends: [ReadyTarget]) -> String {
    #"""
    (() => {
      \#(pageHelpers)
      \#(gateFacts)
      \#(dropHelpers)
      for (const [key, x, y] of [\#(ends.map { "[\(jsString($0.key)), \($0.x), \($0.y)]" }.joined(separator: ", "))]) {
        const P = self.__dewClick && self.__dewClick[key];
        if (!P) continue;
        P.under = new Map(stackAt(x, y).filter(el => landsOn(el, P.el)).map(el => [el, printOf(el)]));
        // The boxes it's in: all of them, and the few that would still be there with the place moved aside.
        P.round = [];
        for (let e = P.el, r; (e = e.parentElement || ((r = e.getRootNode && e.getRootNode()) && r.host)) && e !== document.body;) P.round.push(e);
        P.called = called(P.el);
      }
      return 1;
    })()
    """#
  }

  /// One look at where a drag would be let go: `{why}` (the place is gone), or `{new}`: how many things there aren't what
  /// the place was as the drag began, from the top down to it (kept as `P.fresh`). What the last look found was judged, and
  /// counts as the place.
  static func dropLookScript(_ end: ReadyTarget, dragging from: ReadyTarget) -> String {
    #"""
    ((key, from, x, y) => {
      \#(pageHelpers)
      \#(gateFacts)
      \#(dropHelpers)
      const S = self.__dewClick || {}, P = S[key], F = S[from];
      if (!P || !P.under || !F) return { why: 'it went from the page' };
      for (const [el, print] of P.fresh || []) P.under.set(el, print);
      P.fresh = [];
      const now = stackAt(x, y);
      if (!now.some(el => landsOn(el, P.el)) && !P.round.slice(0, 4).some(el => now.includes(el))) return { why: "it isn't there any more" };
      // A box round the place is no more than what was judged.
      const round = el => el === document.documentElement || el === document.body || P.round.includes(el) || (el !== P.el && composedContains(el, P.el));
      // What's dragged, and a picture of it the page draws under the pointer: new there, and called the same.
      const ghosts = [F.el, ...now.filter(el => F.called && !P.under.has(el) && !round(el) && called(el) === F.called)];
      for (const el of now) {
        if (round(el) || (el !== P.el && ghosts.some(g => composedContains(g, el)))) continue;
        const print = printOf(el);
        if (P.under.get(el) !== print) P.fresh.push([el, print]);
        // What's under the place is covered by it.
        if (el === P.el) break;
      }
      return { new: P.fresh.length };
    })(\#(jsString(end.key)), \#(jsString(from.key)), \#(end.x), \#(end.y))
    """#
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
