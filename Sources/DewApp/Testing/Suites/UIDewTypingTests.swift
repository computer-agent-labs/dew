#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// `dew type` on a form whose fields care how text arrives (`Tests/Fixtures/dew/typing.html`): bootstrap-datepicker 1.9.0
/// keeps a date typed key by key through a real Tab and the submit, native date and time fields are set without their
/// chooser window, a key-only mask, a keyup combo box and code boxes get their keys, a chat box sends on Enter, what a
/// field took is read back without a secret's value, focus a page sends elsewhere stops the typing, and calendar cells
/// get refs while read-only tables get none.
extension UISuites {
  func addDewTypingTests(_ s: E2ESuite) {
    s.test("dew cli: type goes key by key into short fields, sets date fields without their picker, says what each field took, and calendar cells have refs",
           timeout: 180, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      @MainActor func dew(_ args: String...) async -> DewResult { await dewArgs(args) }
      let ws = await d.e2eCreateWorkspace(title: "Dew typing")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let opened = await dew("open", try ctx.fixture("/dew/typing.html").absoluteString, "--wait", "--timeout", "15")
      let id = try ctx.unwrap((opened.json as? [String: Any])?["id"] as? String, "the page's id")
      try await ctx.waitUntil("the page set itself up", timeout: 10) { await dew("js", "window.__ready === true", "--tab", id).json as? Bool == true }
      @MainActor func type(_ args: String...) async -> DewResult { await dewArgs(["type"] + args + ["--tab", id]) }
      @MainActor func js(_ script: String) async -> Any? { await dew("js", script, "--tab", id).json }
      @MainActor func value(_ selector: String) async -> String? { await js("document.querySelector(\(DewCommands.jsString(selector))).value") as? String }
      func answer(_ result: DewResult) -> [String: Any] { result.json as? [String: Any] ?? [:] }
      @MainActor func controls() async -> [[String: Any]] {
        ((await dew("snapshot", "--all", "--tab", id)).json as? [String: Any])?["items"] as? [[String: Any]] ?? []
      }

      // Read-only tables, plain and positioned, stay text: no refs for their cells.
      let before = await controls().filter { $0["kind"] as? String == "control" }
      let tableWords: Set<String> = ["Name", "Qty", "Bolts", "12", "Nuts", "30", "Total", "42"]
      ctx.expectEqual(before.compactMap { $0["name"] as? String }.filter(tableWords.contains), [], "no refs in read-only tables")
      // An ARIA grid's cells: one that can take focus or says it's picked has a ref; a disabled one and one holding a button don't.
      let cells = before.filter { $0["role"] as? String == "gridcell" }
      ctx.expectEqual(cells.compactMap { $0["name"] as? String }, ["1", "2"], "the grid's enabled cells, not the disabled one or the one holding a button")
      ctx.expect((cells.last?["states"] as? [String])?.contains("selected") == true, "the picked cell says so")

      // bootstrap-datepicker (Selenium's web form): typed key by key, it parses the date as it comes and keeps it.
      let picker = await type("11/29/2026", "--into", "#picker")
      ctx.expect(picker.status == 0 && answer(picker)["status"] as? String == "accepted", "dew type into the date picker's field", picker.stdout + picker.stderr)
      ctx.expectEqual(await dew("key", "tab", "--tab", id).status, 0, "a real Tab out of it")
      ctx.expectEqual(await value("#picker"), "11/29/2026", "the typed date stays after the picker parses it on blur")
      // Its calendar, opened again.
      ctx.expectEqual(await dew("click", "#picker", "--tab", id).status, 0, "back into the date field")
      try await ctx.waitUntil("its calendar is open", timeout: 5) { await js("!!document.querySelector('.datepicker-dropdown')") as? Bool == true }
      let open = await controls().filter { $0["kind"] as? String == "control" }
      let days = await js("document.querySelectorAll('.datepicker-days td.day:not(.disabled)').length") as? Int ?? -1
      ctx.expectEqual(open.filter { $0["role"] as? String == "gridcell" }.count, days + 2, "one ref per day of the calendar (and the grid's two)")
      ctx.expect(open.contains { $0["role"] as? String == "gridcell" && $0["name"] as? String == "29" && ($0["states"] as? [String])?.contains("selected") == true },
                 "the typed day is the calendar's picked one", "\(open.filter { $0["role"] as? String == "gridcell" })")
      for arrow in ["«", "»"] { ctx.expect(open.contains { $0["role"] as? String == "button" && $0["name"] as? String == arrow }, "the calendar's \(arrow) has a ref") }
      let thirty = try ctx.unwrap(open.first { $0["role"] as? String == "gridcell" && $0["name"] as? String == "30" && ($0["states"] as? [String] ?? []).isEmpty }?["ref"] as? Int,
                                  "a ref for the 30th")
      ctx.expectEqual(await dew("click", "@\(thirty)", "--tab", id).status, 0, "a click on a day's ref")
      ctx.expectEqual(await value("#picker"), "11/30/2026", "picks that day")
      ctx.expectEqual(await dew("key", "tab", "--tab", id).status, 0, "Tab out again")
      ctx.expectEqual(await value("#picker"), "11/30/2026", "and the picked date stays")

      // Native date and time fields: set to their value, never clicked, so Chromium's own chooser window never opens.
      @MainActor func shownWindows() -> Set<Int> { Set(NSApp.windows.filter { $0.isVisible }.map(\.windowNumber)) }
      let windows = shownWindows()
      for (field, text) in [("#date", "2026-11-29"), ("#time", "14:30"), ("#when", "2026-11-29T14:30"), ("#month", "2026-11"), ("#week", "2026-W48")] {
        let set = await type(text, "--into", field)
        ctx.expect(set.status == 0 && answer(set)["status"] as? String == "accepted", "dew type \(text) into \(field)", set.stdout + set.stderr)
        ctx.expectEqual(await value(field), text, "\(field) holds it")
      }
      try await Task.sleep(for: .milliseconds(500))
      ctx.expectEqual(shownWindows().subtracting(windows), [], "no new window on screen (no date chooser)")
      let wrong = await type("29/11/2026", "--into", "#date")
      ctx.expect(wrong.status == 2 && wrong.stderr.contains("YYYY-MM-DD"), "a date the field can't take is refused with its format", wrong.stderr)
      ctx.expectEqual(await value("#date"), "2026-11-29", "and the field keeps what it had")
      // Focused by the page (a click would open the chooser), then typed into without --into.
      ctx.expectEqual(await js("document.getElementById('date').focus(); document.activeElement.id") as? String, "date", "the date field has focus")
      let plain = await type("2027-01-02")
      ctx.expect(plain.status == 0 && answer(plain)["status"] as? String == "accepted", "a focused date field without --into", plain.stdout + plain.stderr)
      ctx.expectEqual(await value("#date"), "2027-01-02", "it holds the new date")
      ctx.expectEqual(shownWindows().subtracting(windows), [], "still no new window on screen")

      // A mask that only reads keys: the page changed the value, and as the typing was all of it, it's shown.
      let phone = await type("5551234567", "--into", "#phone")
      ctx.expect(phone.status == 0 && answer(phone)["status"] as? String == "modified" && phone.stdout.contains("(555) 123-4567"),
                 "the mask's own format is read back", phone.stdout + phone.stderr)
      // A combo box that filters on keyup.
      ctx.expectEqual(await type("ban", "--into", "#fruit").status, 0, "dew type into the combo box")
      ctx.expectEqual(await js("window.__result.fruitShown") as? [String], ["Banana"], "it filtered as the keys came")
      ctx.expectEqual(await type("x", "--keys", "--paste").status, 2, "--keys and --paste together are a usage error")
      // Code boxes: the page moves on to the next box as each fills, and the typing follows.
      let code = await type("123456", "--into", "input[name=c1]")
      ctx.expect(code.status == 0 && answer(code)["status"] as? String == "accepted" && answer(code)["advanced"] as? Int == 5,
                 "the code went across the six boxes", code.stdout + code.stderr)
      ctx.expectEqual(await js("[...document.querySelectorAll('.otp input')].map(i => i.value).join('')") as? String, "123456", "")

      // Each character's own US key: "." is Period (190), "-" Minus (189), "(" Shift+9, never their ASCII codes.
      ctx.expectEqual(await type("a.-(Z", "--into", "#keys").status, 0, "")
      let keys = await js("window.__result.keys") as? [[Any]] ?? []
      ctx.expectEqual(keys.map { "\($0[0]) \($0[1]) \($0[2]) \($0[3])" }, ["a 65 KeyA 0", ". 190 Period 0", "- 189 Minus 0", "( 57 Digit9 1", "Z 90 KeyZ 1"],
                      "the page saw each key as a US keyboard gives it")
      ctx.expectEqual(await dew("key", ".", "--tab", id).status, 0, "dew key .")
      ctx.expectEqual((await js("window.__result.keys.at(-1)") as? [Any]).map { "\($0[0]) \($0[1]) \($0[2])" }, ". 190 Period", "dew key . is Period too")

      // 64 characters key by key, timed in the page: well under half a second.
      ctx.expectEqual(await type(String(repeating: "x", count: 64), "--into", "#long").status, 0, "")
      let keyCount = await js("window.__result.longKeys") as? Int
      let took = await js("window.__result.longLast - window.__result.longFirst") as? Double ?? .infinity
      ctx.expectEqual(keyCount, 64, "64 keys")
      ctx.expect(took < 500, "64 keys took \(Int(took)) ms (under 500)")

      // Multiline Unicode in a text area: at once, line breaks as text, never as keys.
      let notes = "Line one ✓\nLíne two 🎉\n日本語"
      let typedNotes = await type(notes, "--into", "#notes")
      ctx.expect(typedNotes.status == 0 && answer(typedNotes)["status"] as? String == "accepted", "dew type multiline Unicode", typedNotes.stdout + typedNotes.stderr)
      ctx.expectEqual(await value("#notes"), notes, "the text area has it all")

      // Secrets: a prefilled card-like number (a secret by its value, until the edit replaces it with "9") and a password
      // are never shown. All of it selected first, so the typing is the whole value: only the first read keeps it hidden.
      for (field, secret) in [("#reference", "4111"), ("#password", "hunter2")] {
        ctx.expectEqual(await dew("click", field, "--tab", id).status, 0, "into \(field)")
        ctx.expectEqual(await dew("key", "cmd+a", "--tab", id).status, 0, "all of it selected")
        let typed = await type("9")
        ctx.expect(typed.status == 0 && answer(typed)["status"] as? String == "accepted" && answer(typed)["value"] == nil
                   && !(typed.stdout + typed.stderr).contains(secret), "typing over \(field) never shows what it holds", typed.stdout)
        ctx.expectEqual(await value(field), "9", "\(field) holds what was typed")
      }

      // An editor in a frame of its own, its body editable (TinyMCE, CKEditor 4): a field to type into.
      let rich = await type("Rich text here", "--into", "#rich")
      ctx.expect(rich.status == 0 && answer(rich)["status"] as? String == "accepted", "dew type into the editor frame", rich.stdout + rich.stderr)
      ctx.expectEqual(await js("document.getElementById('rich').contentDocument.body.innerText.trim()") as? String, "Rich text here", "the editor has it")

      // Focus the page sends elsewhere: nothing typed into the other field, or only what went before it moved.
      let trap = await type("oops", "--into", "#trap")
      ctx.expect(trap.status == 1 && trap.stderr.contains("input#elsewhere") && trap.stderr.contains("nothing was typed"),
                 "focus redirected on the click: refused", trap.stderr)
      let hijack = await type("abcdef", "--into", "#hijack")
      ctx.expect(hijack.status == 1 && hijack.stderr.contains("typed 3 of 6"), "focus moved after three keys: stopped there", hijack.stderr)
      ctx.expectEqual(await value("#elsewhere"), "", "the other field got nothing")
      ctx.expectEqual(await value("#hijack"), "abc", "")
      _ = await dew("js", "document.activeElement.blur(); 1", "--tab", id)
      let nowhere = await type("x")
      ctx.expect(nowhere.status == 1 && nowhere.stderr.contains("nothing on the page that takes text has focus"), "nothing focused: refused", nowhere.stderr)

      // A chat box that sends on Enter: the text, then Return to the box that took it.
      let chat = await type("hello there", "--into", "#chat", "--submit")
      ctx.expect(chat.status == 0 && answer(chat)["submitted"] as? Bool == true, "dew type --submit into the chat box", chat.stdout + chat.stderr)
      ctx.expectEqual(await js("window.__result.sent") as? [String], ["hello there"], "it sent the message")

      // The form's submit carries what each field kept.
      ctx.expectEqual(await dew("click", "#submit", "--tab", id).status, 0, "submit")
      let submitted = try ctx.unwrap(await js("window.__result.submitted") as? [String: Any], "what the form sent")
      for (name, want) in [("picker", "11/30/2026"), ("date", "2027-01-02"), ("time", "14:30"), ("when", "2026-11-29T14:30"), ("month", "2026-11"),
                           ("week", "2026-W48"), ("phone", "(555) 123-4567"), ("fruit", "ban"), ("c6", "6"), ("notes", notes), ("elsewhere", "")] {
        ctx.expectEqual(submitted[name] as? String, want, "the form sent \(name)")
      }
    }
  }
}
