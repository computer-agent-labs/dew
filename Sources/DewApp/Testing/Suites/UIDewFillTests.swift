#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// `dew fill` on a form whose fields care how a value arrives (`Tests/Fixtures/dew/fill.html`), and `dew drag` in a page
/// that drags with the pointer and one that uses the browser's own drag and drop.
extension UISuites {
  /// What an action's `--json` answer says it changed on the page (`postAction`).
  static func changesAfter(_ result: DewResult) -> [String: Any]? {
    let after = (result.json as? [String: Any])?["postAction"] as? [String: Any]
    return (after?["diff"] as? [String: Any])?["diff"] as? [String: Any]
  }

  func addDewFillTests(_ s: E2ESuite) {
    s.test("dew cli: fill puts each value in its own field, reads it back, never submits, and stops at the first field that doesn't take its value",
           timeout: 150, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      let (dewTextArgs, _) = try await dewTool(ctx, delegate, json: false)
      let ws = await d.e2eCreateWorkspace(title: "Dew fill")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let opened = await dewArgs(["open", try ctx.fixture("/dew/fill.html").absoluteString, "--wait", "--timeout", "15"])
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the page's id")
      @MainActor func js(_ script: String) async -> Any? { await dewArgs(["js", script, "--tab", id]).json }
      @MainActor func value(_ field: String) async -> String? { await js("document.getElementById('\(field)').value") as? String }
      @MainActor func fill(_ words: String...) async -> DewResult { await dewArgs(["fill"] + words + ["--tab", id]) }
      func statuses(_ result: DewResult) -> [String?] {
        ((result.json as? [String: Any])?["fields"] as? [[String: Any]] ?? []).map { $0["status"] as? String }
      }
      try await ctx.waitUntil("the page set itself up", timeout: 10) { await js("window.__ready === true") as? Bool == true }

      // A ref, a selector and a label's text; a list, a date, a time, a text area and an editable box, in one step.
      let items = ((await dewArgs(["snapshot", "--all", "--tab", id])).json as? [String: Any])?["items"] as? [[String: Any]] ?? []
      let name = try ctx.unwrap(items.first { $0["name"] as? String == "Name" }?["ref"] as? Int, "a ref for Name")
      let windows = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
      let notes = "First line \u{2713}\nSecond line"
      let all = await fill("@\(name)", "Ann Lee", "#day", "2026-11-29", "#time", "14:30", "#tool", "mal", "#size", "Large", "#notes", notes, "#message", "New words")
      ctx.expect(all.status == 0 && statuses(all) == Array(repeating: "accepted", count: 7), "seven fields in one step", all.stdout + all.stderr)
      for (field, want) in [("name", "Ann Lee"), ("day", "2026-11-29"), ("time", "14:30"), ("tool", "mal"), ("size", "l"), ("notes", notes)] {
        ctx.expectEqual(await value(field), want, "\(field) holds its new value, not added to the old one")
      }
      ctx.expectEqual(await js("document.getElementById('message').innerText.trim()") as? String, "New words", "the editable box too")
      ctx.expectEqual(await js("window.__result.toolsShown") as? [String], ["Mallet"], "a box that filters on keys got them")
      ctx.expectEqual((all.json as? [String: Any]).flatMap { $0["postAction"] as? [String: Any] }?["status"] as? String, "observed", "one look at the page after")
      ctx.expectEqual(Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber)).subtracting(windows), [], "no date chooser opened")

      // The page's own format is said; a secret's value never is, the old one or the new.
      let shown = await dewTextArgs(["fill", "#phone", "5550104", "#reference", "none", "#password", "new-secret", "--tab", id])
      ctx.expect(shown.status == 0 && shown.stdout.contains("555-0104"), "the mask's format is read back", shown.stdout + shown.stderr)
      ctx.expect(!["4111", "old-secret", "new-secret"].contains { shown.stdout.contains($0) }, "no secret's value is said", shown.stdout)
      ctx.expectEqual((await js("window.__result.keys[0]") as? [Any]).map { "\($0[0]) \($0[1]) \($0[2])" }, "5 53 Digit5", "keys as a US keyboard gives them")
      let emptied = await fill("#name", "")
      ctx.expect(emptied.status == 0, "an empty value", emptied.stdout + emptied.stderr)
      ctx.expectEqual(await value("name"), "", "empties the field")

      // The first field that doesn't take its value stops the rest, and says what was filled.
      let fixed = await fill("#name", "Bo", "#fixed", "changed", "#notes", "never")
      ctx.expect(fixed.status == 1 && fixed.stderr.contains("filled 1 of 3") && fixed.stderr.contains("didn't take its value"), "a field that undoes it", fixed.stderr)
      ctx.expectEqual(await value("name"), "Bo", "the one before keeps its value")
      ctx.expectEqual(await value("notes"), notes, "the one after wasn't touched")
      let refused: [(field: String, value: String, says: String)] = [
        ("#locked", "x", "read-only"), ("#missing", "x", "#missing"), ("#submit", "x", "isn't a field"), ("#size", "Huge", "no option"), ("#day", "29/11/2026", "YYYY-MM-DD"),
        ("#trap", "oops", "input#elsewhere"), ("#leaves", "abcdef", "after 3 of 6"),
      ]
      for row in refused {
        let result = await dewArgs(["fill", row.field, row.value, "--timeout", "3", "--tab", id])
        ctx.expect(result.status != 0 && result.stderr.contains(row.says), "\(row.field) says why", result.stdout + result.stderr)
      }
      ctx.expectEqual(await value("day"), "2026-11-29", "a date it can't take leaves the field as it was")
      ctx.expectEqual(await value("elsewhere"), "", "text never follows the focus into another field")

      // Checked before anything is typed: a word without its pair.
      ctx.expectEqual(await fill("#name", "Cy", "#notes").status, 2, "a field without a value is a usage error")
      ctx.expectEqual(await value("name"), "Bo", "and fills nothing")
      ctx.expectEqual(await js("window.__result.submits") as? Int, 0, "nothing was ever submitted")
    }

    s.test("dew cli: fill reaches a wrapped field, goes on when only the address changes, and stops with what went in when the page becomes another one; a drag drops nothing there",
           timeout: 120, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      let ws = await d.e2eCreateWorkspace(title: "Dew fill, wrapped")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let start = try ctx.fixture("/dew/fill-wrapped.html").absoluteString
      let opened = await dewArgs(["open", start, "--wait", "--timeout", "15"])
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the page's id")
      @MainActor func js(_ script: String) async -> Any? { await dewArgs(["js", script, "--tab", id]).json }
      @MainActor func value(_ field: String) async -> String? { await js("document.getElementById('\(field)').value") as? String }
      @MainActor func fill(_ words: String...) async -> DewResult { await dewArgs(["fill"] + words + ["--tab", id]) }
      try await ctx.waitUntil("the page set itself up", timeout: 10) { await js("window.__ready === true") as? Bool == true }
      let host = await js("location.hostname") as? String

      // Page kits wrap their fields: a box that passes its click on, one that names its field, a frame, a month in a box.
      let wrapped = await fill("#plain-box", "Oslo", "#owner", "Main St 1", "#frame-box", "Hello", "#month-box", "2026-11")
      ctx.expect(wrapped.status == 0, "four wrapped fields", wrapped.stdout + wrapped.stderr)
      for (field, want) in [("plain", "Oslo"), ("owned", "Main St 1"), ("month", "2026-11")] { ctx.expectEqual(await value(field), want, field) }
      ctx.expectEqual(await js("document.getElementById('frame').contentDocument.getElementById('inner').value") as? String, "Hello", "the one in the frame")
      // Nobody judged this fill: a secret field takes its value, which is never said.
      let secret = await fill("#secret-box", "open-sesame", "#expiry-box", "2027-01")
      ctx.expect(secret.status == 0 && !(secret.stdout + secret.stderr).contains("open-sesame"), "a person's own fill of a password", secret.stdout + secret.stderr)
      ctx.expectEqual(await value("secret"), "open-sesame", "it went in")
      ctx.expectEqual(await value("expiry"), "2027-01", "the card's month too")

      let stays = await fill("#stays", "ab", "#amount", "5")
      ctx.expect(stays.status == 0, "the same page at another address", stays.stdout + stays.stderr)
      ctx.expectEqual(await js("location.search + ' ' + document.getElementById('amount').value") as? String, "?q=ab 5", "both went in")

      // The first field takes the page to another host, whose page has a field of the second's name.
      let left = await fill("#leaves", "go", "#amount", "999")
      ctx.expect(left.status == 1 && (left.stdout + left.stderr).contains("filled 1 of 2") && (left.stdout + left.stderr).contains("another page"), "stopped, with what went in", left.stdout + left.stderr)
      try await ctx.waitUntil("the other host's page", timeout: 10) { await js("window.__ready === true && location.hostname !== '\(host ?? "")'") as? Bool == true }
      ctx.expectEqual(await value("amount"), "", "nothing was typed in it")

      // A press that takes the page away: what it was dragging isn't let go on the page after it as if it were the same.
      _ = await js("""
        document.getElementById('row').addEventListener('mousedown', () => {
          const next = new URL(location.href); next.hostname = '\(host ?? "")'; next.search = '?dragged'; location.href = next.href;
          setTimeout(() => { const until = performance.now() + 1500; while (performance.now() < until); }, 0); }); 1
        """)
      let dragged = await dewArgs(["drag", "#row", "#later", "--tab", id])
      ctx.expect(dragged.status == 1 && (dragged.stdout + dragged.stderr).contains("another page"), "the drag says the page moved", dragged.stdout + dragged.stderr)
    }

    s.test("dew cli: drag moves a row a page drags by pointer and drops what the browser's own drag carries, and refuses a covered end with nothing pressed",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      let ws = await d.e2eCreateWorkspace(title: "Dew drag")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let opened = await dewArgs(["open", try ctx.fixture("/dew/fill.html").absoluteString, "--wait", "--timeout", "15"])
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the page's id")
      _ = await dewArgs(["js", Self.dragBoxes, "--tab", id])
      @MainActor func seen() async -> [String: Any] { await dewArgs(["js", "window.__drag", "--tab", id]).json as? [String: Any] ?? [:] }

      let pointer = await dewArgs(["drag", "#card", "#done", "--tab", id])
      ctx.expect(pointer.status == 0, "dew drag", pointer.stdout + pointer.stderr)
      var drag = await seen()
      ctx.expect(drag["downs"] as? Int == 1 && (drag["moves"] as? Int ?? 0) > 1, "one press, then the moves", "\(drag)")
      ctx.expectEqual(drag["dropped"] as? String, "done", "let go on the other box")

      let native = await dewArgs(["drag", "#note", "#done", "--tab", id])
      ctx.expect(native.status == 0, "dew drag of a draggable box", native.stdout + native.stderr)
      drag = await seen()
      ctx.expectEqual(drag["carried"] as? String, "note-7", "the drop got what the page's drag carries")

      let before = drag["downs"] as? Int
      _ = await dewArgs(["js", "document.body.insertAdjacentHTML('beforeend', '<div id=\"cover\" style=\"position:fixed;inset:0;z-index:99999\"></div>'); 1", "--tab", id])
      let covered = await dewArgs(["drag", "#card", "#done", "--timeout", "2", "--tab", id])
      ctx.expect(covered.status != 0 && covered.stderr.contains("cover"), "a covered end is refused", covered.stderr)
      ctx.expectEqual(await seen()["downs"] as? Int, before, "and nothing was pressed")
    }
  }

  /// A card the page moves itself from the pointer (a move that says no button is held isn't the drag's), a note that uses
  /// the browser's drag and drop, and the box both are dropped on.
  static let dragBoxes = """
    (() => {
      window.__drag = { downs: 0, moves: 0, dropped: null, carried: null };
      document.body.insertAdjacentHTML('beforeend', '<div style="position:fixed;left:20px;top:20px;z-index:9999;display:flex;gap:80px;background:#fff">'
        + '<div id="card" style="width:80px;height:40px;background:#ccc;user-select:none;-webkit-user-select:none">Card</div>'
        + '<div id="note" draggable="true" style="width:80px;height:40px;background:#ddd">Note</div>'
        + '<div id="done" style="width:140px;height:80px;background:#eee">Done</div></div>');
      let held = false;
      const at = id => document.getElementById(id), card = at('card');
      card.addEventListener('mousedown', () => { held = true; __drag.downs++; });
      document.addEventListener('mousemove', e => {
        if (!held || e.which !== 1) return;
        __drag.moves++;
        card.style.pointerEvents = 'none';
      });
      document.addEventListener('mouseup', e => {
        if (held && __drag.moves) __drag.dropped = document.elementFromPoint(e.clientX, e.clientY)?.id;
        held = false;
        card.style.pointerEvents = '';
      });
      at('note').addEventListener('dragstart', e => e.dataTransfer.setData('text/plain', 'note-7'));
      at('done').addEventListener('dragover', e => e.preventDefault());
      at('done').addEventListener('drop', e => { e.preventDefault(); __drag.carried = e.dataTransfer.getData('text/plain'); });
      return 1;
    })()
    """
}
