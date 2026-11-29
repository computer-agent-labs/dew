"""Tests for scripts/lint.py, on small made-up Sources folders.

Run: python3 -m unittest discover -s scripts/tests
"""
import contextlib
import gzip
import importlib.util
import io
import os
from pathlib import Path
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parent.parent / "lint.py"
spec = importlib.util.spec_from_file_location("dew_lint", SCRIPT)
lint = importlib.util.module_from_spec(spec)
spec.loader.exec_module(lint)


class LintTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = self.temp.name

    def tearDown(self):
        self.temp.cleanup()

    def write(self, rel, text):
        path = os.path.join(self.root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)

    def findings(self, rel, text, raw=False):
        """The findings for one file, as (line, code), floors off. A harness file gets rule 11's guarded import on top
        (its lines don't count) unless `raw`."""
        head = ""
        if not raw and rel.startswith(lint.HARNESS_ROOTS):
            head = "".join(line + "\n" for line in lint.HARNESS_IMPORT)
        self.write("Sources/" + rel, head + text)
        new, _, _, problems, _, _ = lint.lint(self.root, min_files=0, min_marks=-1)
        self.assertEqual(problems, [])
        shift = len(lint.HARNESS_IMPORT) if head else 0
        return [(line - shift if line > shift else line, code) for _, line, code, _ in new]

    # 1. Tooltips.

    def test_a_system_tooltip_fails(self):
        for code in ('Button("x") {}.help("Close")', "view.toolTip = name", "view.toolTip=name", "addToolTip(rect, owner: self)"):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewApp/A.swift", f"struct A {{\n  {code}\n}}\n"), [(2, code)])

    def test_a_tooltip_in_a_comment_or_the_menu_bar_item_is_fine(self):
        self.assertEqual(self.findings("DewApp/A.swift", '  // no .help("x") here\n'), [])
        self.assertEqual(self.findings("DewApp/Agents/AgentStatusItem.swift", "button.toolTip = title\n"), [])
        self.assertEqual(self.findings("DewApp/A.swift", "x.dewToolTip(\"Close\")\n"), [])

    # 2. Pointer actions.

    def test_a_handler_without_a_mark_fails(self):
        for code in (".contextMenu {", "DragGesture(minimumDistance: 0)", "override func mouseDown(with event: NSEvent) {",
                     ".onHover { inside in", "NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { e in",
                     "(NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.option)"):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewApp/A.swift", f"func f() {{\n  {code}\n}}\n"), [(2, code)])

    def test_a9b934530s_monitor_fails(self):
        code = ("monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .leftMouseDown, "
                ".rightMouseDown, .otherMouseDown]) { [weak self] event in")
        self.assertEqual(self.findings("DewApp/Suggestions/SiteSuggestionToaster.swift", f"  {code}\n"), [(1, code)])

    def test_a_key_only_monitor_is_no_handler(self):
        for matching in (".keyDown", ".keyUp", ".flagsChanged", "[.flagsChanged]"):
            with self.subTest(matching=matching):
                self.assertEqual(self.findings("DewApp/A.swift", f"NSEvent.addLocalMonitorForEvents(matching: {matching}) {{ e in\n"), [])

    def test_the_mark_on_the_line_or_in_the_comments_right_above(self):
        self.assertEqual(self.findings("DewApp/A.swift", ".contextMenu { // Pointer action: sidebar.menu\n"), [])
        self.assertEqual(self.findings("DewApp/A.swift", (
            "  // Pointer action: sidebar.menu, page.menu\n  // what it shows\n  .contextMenu {\n")), [])
        self.assertEqual(self.findings("DewApp/A.swift", "  // Pointer action: none — the press look\n  .onHover { _ in\n"), [])

    def test_a_mark_past_code_or_a_blank_line_does_not_count(self):
        self.assertEqual(self.findings("DewApp/A.swift", "// Pointer action: x\nlet a = 1\n.contextMenu {\n"), [(3, ".contextMenu {")])
        self.assertEqual(self.findings("DewApp/A.swift", "// Pointer action: x\n\n.contextMenu {\n"), [(3, ".contextMenu {")])

    def test_a_handler_in_a_comment_is_none(self):
        self.assertEqual(self.findings("DewApp/A.swift", "  // .contextMenu { would go here\n"), [])

    def test_none_says_why(self):
        for mark in ("// Pointer action: none", "// Pointer action: none —", "// Pointer action: none: "):
            with self.subTest(mark=mark):
                self.assertEqual(self.findings("DewApp/A.swift", f"{mark}\n.contextMenu {{\n"), [(1, mark.strip())])

    def test_where_the_person_isnt_is_skipped(self):
        for rel in ("DewApp/Testing/Driver.swift", "DewApp/DevTools/X.swift", "DewApp/E2E/Y.swift",
                    "DewApp/Control/WindowInput.swift", "DewCore/Engine/MockBrowserEngine.swift", "DewApp/E2EVirtualPointer.swift"):
            with self.subTest(rel=rel):
                self.assertEqual(self.findings(rel, ".contextMenu {\n"), [])
        # Tooltips have no skips.
        self.assertEqual(self.findings("DewApp/Testing/Driver.swift", 'x.help("y")\n'), [(1, 'x.help("y")')])

    # Floors and the known list.

    # 3. Button-style menus.

    def test_dewplain_on_a_button_style_menu_fails(self):
        # Above or below `.menuStyle(.button)` in its chain, past a comment: as on the + tile and Shelves' ⋯.
        for chain in ("    .menuStyle(.button)\n    // why\n    .buttonStyle(.dewPlain)\n",
                      "    .buttonStyle(.dewPlain)\n    .menuIndicator(.hidden)\n    .menuStyle(.button)\n"):
            with self.subTest(chain=chain):
                text = f"Menu {{\n}} label: {{\n  x\n}}\n{chain}"
                line = 5 + chain.split("\n").index("    .buttonStyle(.dewPlain)")
                self.assertEqual(self.findings("DewApp/A.swift", text), [(line, ".buttonStyle(.dewPlain)")])

    def test_plain_on_a_button_style_menu_or_dewplain_elsewhere_is_fine(self):
        self.assertEqual(self.findings("DewApp/A.swift", "Menu {\n}\n.menuStyle(.button)\n.buttonStyle(.plain)\n"), [])
        # A Button's `.dewPlain` after the Menu's chain ended, or a Menu with no button style.
        self.assertEqual(self.findings("DewApp/A.swift", ".menuStyle(.button)\n.buttonStyle(.plain)\nButton(\"x\") {}\n"
                                                         "  .buttonStyle(.dewPlain)\n"), [])
        self.assertEqual(self.findings("DewApp/A.swift", "Menu {\n}\n.menuStyle(.borderlessButton)\n.buttonStyle(.dewPlain)\n"), [])

    # 4. Keyboard-taking panels.

    def test_an_unmarked_make_key_beside_a_panel_fails(self):
        # The translator's old extra make-key on its popover's window, and the others.
        for code in ("popover.contentViewController?.view.window?.makeKey()", "panel.makeKeyAndOrderFront(nil)",
                     "window.makeKeyWindow()"):
            with self.subTest(code=code):
                text = f"let popover = DewPopover()\nfunc f() {{\n  {code}\n}}\n"
                self.assertEqual(self.findings("DewApp/A.swift", text), [(3, code)])

    def test_a_marked_make_key_or_one_in_a_file_without_a_panel_is_fine(self):
        self.assertEqual(self.findings("DewApp/A.swift", "let p = DewPopover()\n// Key: a regular window\nmain.makeKey()\n"), [])
        self.assertEqual(self.findings("DewApp/A.swift", "let p = DewPopover()\nmain.makeKey()  // Key: a regular window\n"), [])
        self.assertEqual(self.findings("DewApp/A.swift", "window.makeKeyAndOrderFront(nil)\n"), [])
        self.assertEqual(self.findings("DewApp/Testing/A.swift", "let p = DewPopover()\np.window?.makeKey()\n"), [])

    def test_a_make_key_after_a_url_string_is_still_code(self):
        code = 'open("https://example.com"); p.window?.makeKey()'
        self.assertEqual(self.findings("DewApp/A.swift", f"let p = DewPopover()\n{code}\n"), [(2, code)])
        # A make-key in the comment itself isn't a call.
        os.remove(os.path.join(self.root, "Sources/DewApp/A.swift"))
        self.assertEqual(self.findings("DewApp/B.swift", "let p = DewPopover()\nlet x = 1 // p.window?.makeKey()\n"), [])

    def test_panel_keyboard_decided_only_at_the_panels_own_show(self):
        text = "let p = DewPopover()\n// Key: PanelKeyboard decided\np.window?.makeKey()\n"
        self.assertEqual(self.findings("DewApp/A.swift", text), [(2, "// Key: PanelKeyboard decided")])
        os.remove(os.path.join(self.root, "Sources/DewApp/A.swift"))
        self.assertEqual(self.findings("DewCore/UI/Popover/DewPopover.swift", text), [])
        os.remove(os.path.join(self.root, "Sources/DewCore/UI/Popover/DewPopover.swift"))
        # Another file with the same name elsewhere isn't one of them.
        self.assertEqual(self.findings("DewApp/Other/DewPopover.swift", text), [(2, "// Key: PanelKeyboard decided")])

    # 5. Test switches.

    def test_a_test_switch_read_outside_testlaunch_fails(self):
        for code in ('let bg = ProcessInfo.processInfo.arguments.contains("--e2e-background")',
                     'args.contains { $0.hasPrefix("--ui-") }', 'let s = "selftest-env"', 'run("perf-switch")',
                     'let x = CommandLine.arguments.contains("--" + "e2e")',
                     # Dashless, as LaunchOptions.parse hands them on.
                     'case "e2e-output": o.out = value', 'case "use-mock-keychain", "e2e": o.e = true',
                     'if let s = options.passthroughSwitches["ui-import-browser"].flatMap({ $0 }) {',
                     'quit: options.passthroughSwitches.keys.contains("ui-import-browser-quit"))'):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewCore/A.swift", f"enum A {{\n  {code}\n}}\n"), [(2, code)])

    def test_test_switches_in_the_harness_the_shim_or_a_comment_are_fine(self):
        code = 'let bg = ProcessInfo.processInfo.arguments.contains("--e2e-background")\n'
        for rel in ("DewApp/Testing/Suites/A.swift", "DewCore/Launch/TestLaunch.swift", "DewApp/Testing/Engine/SelfTestSuites.swift"):
            with self.subTest(rel=rel):
                self.assertEqual(self.findings(rel, code), [])
        self.assertEqual(self.findings("DewApp/A.swift", '/// `--e2e-background`, as "--e2e" says\n'
                                                         'let a = TestLaunch.isBackground  // not "--e2e-background"\n'
                                                         'let b = ProcessInfo.processInfo.arguments.contains("--no-flight-recorder")\n'
                                                         'let c = ProcessInfo.processInfo.arguments.count  // performance\n'
                                                         'let d = TestLaunch.value("ui-import-browser")\n'
                                                         'case "use-mock-keychain": o.k = true\n'
                                                         'case TestLaunch.Parsed.suite: o.s = value\n'), [])

    def test_a_glass_that_works_out_its_way_up_or_a_content_painting_its_popover_fails(self):
        # The + menu's glass in 0.0.156.
        for code in ("glass.outline = .path { rect in shape.path(in: rect) }", "let up = MaxGlassOutline.liesTopDown(layer)",
                     "mask.path = MaxGlassOutline.mask(path, in: bounds, for: root)",
                     "frameView.layer?.backgroundColor = color", "content.superview?.layer?.masksToBounds = false"):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewTwin/A.swift", f"enum A {{\n  {code}\n}}\n"), [(2, code)])

    def test_a_flip_read_where_glass_and_popovers_are_cut_fails(self):
        code = "if root.isGeometryFlipped { flip() }"
        for rel in ("DewTwinCore/MaxGlass/A.swift", "DewTwin/Support/DewPopover+Twin.swift"):
            with self.subTest(rel=rel):
                self.assertEqual(self.findings(rel, f"enum A {{\n  {code}\n}}\n"), [(2, code)])
                os.remove(os.path.join(self.root, "Sources", rel))

    def test_a_flip_set_a_flip_read_elsewhere_or_the_popover_painting_itself_is_fine(self):
        self.assertEqual(self.findings("DewTwinCore/MaxGlass/A.swift", "enum A {\n  root.isGeometryFlipped = true\n"
                                       "  // liesTopDown was here\n}\n"), [])
        self.assertEqual(self.findings("DewTwin/Shell/A.swift", "enum A {\n  let down = layer.isGeometryFlipped\n}\n"), [])
        self.assertEqual(self.findings("DewTwin/Support/DewPopover+Twin.swift",
                                       "enum A {\n  clip.superview?.layer?.backgroundColor = nil\n}\n"), [])
        self.assertEqual(self.findings("DewApp/A.swift", "enum A {\n  frameView.layer?.backgroundColor = c\n}\n"), [])

    def test_a_harness_file_outside_testing_is_no_longer_allowed(self):
        # Every harness file lives in Testing/: one left elsewhere fails like product code.
        code = 'let bg = ProcessInfo.processInfo.arguments.contains("--e2e-background")'
        self.assertEqual(self.findings("DewApp/Engine/SelfTestSuites.swift", f"{code}\n"), [(1, code)])

    # 6. Harness depth.

    def test_a_harness_file_deeper_than_releases_excludes_fails(self):
        for deep in ("DewApp/Testing/Suites/Deep/A.swift", "DewTwin/Testing/Suites/Deep/A.swift"):
            with self.subTest(deep=deep):
                self.assertEqual(self.findings(deep, "let a = 1\n"), [(1, deep)])
                os.remove(os.path.join(self.root, "Sources", deep))
        for rel in ("DewApp/Testing/A.swift", "DewApp/Testing/Suites/B.swift", "DewApp/Other/Deep/C.swift",
                    "DewTwin/Testing/A.swift", "DewTwin/Other/Deep/C.swift"):
            with self.subTest(rel=rel):
                self.assertEqual(self.findings(rel, "let a = 1\n"), [])

    # 10. Local types in the harness.

    def test_a_type_in_a_harness_function_or_closure_body_fails(self):
        text = ("extension UISuites {\n"
                "  func addTests(_ s: E2ESuite) {\n"
                "    s.test(\"a\") { ctx in\n"
                "      @MainActor final class Seen { var on = false }\n"
                "    }\n"
                "    struct Step {\n"
                "      var x = 1\n"
                "    }\n"
                "  }\n"
                "}\n")
        for root in ("DewApp/Testing/Suites/A.swift", "DewTwin/Testing/A.swift"):
            with self.subTest(root=root):
                self.assertEqual(self.findings(root, text),
                                 [(4, "@MainActor final class Seen { var on = false }"), (6, "struct Step {")])
                os.remove(os.path.join(self.root, "Sources", root))

    def test_a_raw_string_or_a_class_member_doesnt_hide_a_local_type(self):
        # A line that is only `#"""` opens a raw string: its text isn't code, and its closing `"""#` doesn't open one.
        raw = ("func run() {\n"
               "  let js = \n"
               "  #\"\"\"\n"
               "  class Foo { constructor() {} }\n"
               "  \"\"\"#\n"
               "  struct After {}\n"
               "}\n")
        self.assertEqual(self.findings("DewApp/Testing/Suites/A.swift", raw), [(6, "struct After {}")])
        os.remove(os.path.join(self.root, "Sources", "DewApp/Testing/Suites/A.swift"))
        member = ("final class Suite: Base {\n"
                  "  class override func run() {\n"
                  "    struct Inside {}\n"
                  "  }\n"
                  "  class required init() {\n"
                  "    enum Step { case a }\n"
                  "  }\n"
                  "}\n")
        self.assertEqual(self.findings("DewApp/Testing/Suites/B.swift", member),
                         [(3, "struct Inside {}"), (6, "enum Step { case a }")])

    def test_types_at_file_scope_nested_in_types_or_outside_the_harness_are_fine(self):
        text = ("private final class Flag { var on = false }\n"
                "extension UISuites where Base == Int {\n"
                "  struct CommitPass { var time: Double }\n"
                "  enum Way { case a\n"
                "    struct Inner {}\n"
                "  }\n"
                "  class var shared: Int { 1 }\n"
                "  func run() {\n"
                "    let js = \"\"\"\n"
                "    class Foo { constructor() {} }\n"
                "    \"\"\"\n"
                "  }\n"
                "}\n")
        self.assertEqual(self.findings("DewApp/Testing/Suites/A.swift", text), [])
        comment = ("func run() {\n"
                   "  /* A note:\n"
                   "  class Foo { }\n"
                   "  */\n"
                   "}\n")
        self.assertEqual(self.findings("DewApp/Testing/Suites/D.swift", comment), [])
        local = "func run() {\n  struct Box {}\n}\n"
        self.assertEqual(self.findings("DewApp/Sidebar/B.swift", local), [])
        self.assertEqual(self.findings("DewApp/Testing/C.swift", local), [(2, "struct Box {}")])
    # 11. The harness's view of the app.

    def test_a_harness_file_without_the_guarded_import_fails(self):
        for rel in ("DewApp/Testing/Suites/A.swift", "DewTwin/Testing/B.swift"):
            with self.subTest(rel=rel):
                self.assertEqual(self.findings(rel, "import AppKit\nlet a = 1\n", raw=True), [(1, "import AppKit")])
                os.remove(os.path.join(self.root, "Sources", rel))
        late = "import AppKit\n#if DEW_HARNESS_BUNDLE\n@testable import Dew\n#endif\n"
        self.assertEqual(self.findings("DewApp/Testing/C.swift", late, raw=True), [(1, "import AppKit")])

    def test_the_guarded_import_above_the_others_or_outside_the_harness_is_fine(self):
        ok = "#if DEW_HARNESS_BUNDLE\n@testable import Dew\n#endif\nimport AppKit\n"
        self.assertEqual(self.findings("DewApp/Testing/Suites/A.swift", ok, raw=True), [])
        self.assertEqual(self.findings("DewApp/Sidebar/B.swift", "import AppKit\n", raw=True), [])

    # 12. The right panel opens and closes outside an animated transaction.
    def test_a_panel_toggle_in_an_animated_block_fails(self):
        text = (
            "withAppAnimation(.fastSnap) { rightPanel.toggleShowing() }\n"
            "withAnimation {\n"
            "  if wide { app.rightPanel.showing = false }\n"
            "}\n"
            "withAnimationWrapper(policy, .snappy) { app.toggleSplitScreen() }\n"
        )
        self.assertEqual(self.findings("DewApp/A.swift", text), [
            (1, "withAppAnimation(.fastSnap) { rightPanel.toggleShowing() }"), (2, "withAnimation {"),
            (5, "withAnimationWrapper(policy, .snappy) { app.toggleSplitScreen() }"),
        ])

    def test_a_panel_toggle_outside_one_or_a_read_in_one_is_fine(self):
        text = (
            "rightPanel.toggleShowing()\n"
            "withAppAnimation(.fastSnap) { layout.showLeftPanel = true }\n"
            "withAnimation { if app.rightPanel.showing == false { x = 1 } }\n"
            "withAnimation { y = 2 }  // rightPanel.toggleShowing()\n"
            "withAnimation {\n"
            "  y = 3\n"
            "}\n"
            "rightPanel.showing = false\n"
        )
        self.assertEqual(self.findings("DewApp/A.swift", text), [])
        self.assertEqual(self.findings("DewApp/Testing/Suites/T.swift", "withAnimation { rightPanel.showing = false }\n"), [])

    # 13. The shortcut style is never called Traditional.
    def test_the_old_shortcut_style_name_fails(self):
        self.assertEqual([line for line, _ in self.findings("DewCore/A.swift",
                                                             'let a = "Allow Traditional Shortcuts"\n'
                                                             "// D in Modern, ⌘W in traditional.\n")], [1, 2])
        self.write("Sources/DewApp/Resources/Help/guide.json", '{\n  "note": "Traditional uses ⌘ keys."\n}\n')
        self.write("Sources/DewApp/Resources/Help/page.md", "# Shortcuts\nPick Modern or Traditional keys.\n")
        new = lint.lint(self.root, min_files=0, min_marks=-1)[0]
        self.assertEqual(sorted((f[0], f[1]) for f in new if f[0].endswith((".json", ".md"))),
                         [("DewApp/Resources/Help/guide.json", 2), ("DewApp/Resources/Help/page.md", 2)])

    def test_the_old_shortcut_style_name_where_it_is_meant(self):
        swift = ('TranslationLanguage(name: "Chinese (Traditional)", keywords: "chinese traditional taiwan")\n'
                 '"shortcut-mapping": "keyboard classic traditional",  // Old name: still searched for\n'
                 "/// Saved as the old name (Old name: commands.json, sync),\n"
                 "/// so earlier builds read it.\n"
                 'case classic = "traditional"\n')
        self.assertEqual(self.findings("DewCore/A.swift", swift), [])
        self.write("Sources/DewApp/Resources/Help/guide.json", '{\n  "keywords": "chrome traditional modern"\n}\n')
        self.write("Sources/DewApp/Resources/Help/page.md", "# Shortcuts\nkeywords: keys traditional modern\n")
        self.assertEqual(lint.lint(self.root, min_files=0, min_marks=-1)[0], [])

    # 14. Labels.

    def test_a_label_ending_in_an_ellipsis_fails(self):
        for code in ('Button("Export…") { export() }', 'Label("Move to...", systemImage: "arrow")',
                     'items += [.button("New Profile…") { make() }]', 'NSMenuItem(title: "Find…", action: nil, keyEquivalent: "")',
                     'submenu.addItem(withTitle: "Import…", action: nil, keyEquivalent: "")',
                     'CommandRow(title: "Add applet…", subtitle: "Pin a web app")', 'toast(actionTitle: "Review…")',
                     'TextField("Search \\(name)…", text: $q)', 'Button("Settings for \\(host ?? "this website")…") {}',
                     'row(index: 1, icon: "key", title: "More Passwords…", subtitle: "x")', '.dewToolTip("Ask about a folder…")',
                     'ContextMenuAction(id: "a", title: "Ask…")', 'LinkRulesRow(buttonTitle: "Set waypoints…") {}',
                     # The AppKit app's.
                     'let more = TextButton(title: "View more…", style: .link)', 'TwinModalOption(title: "Add a card…", subtitle: "x")',
                     'control: .button(title: "Export…", prominent: false, id: "x") {}', 'TwinSettingsButton.make(app: app, title: "Add Folder…", id: "x") {}',
                     'rows.append(TwinSuggestionList.Row(icon: "key", title: "More Passwords…", subtitle: "x"))',
                     'slimButton("\\(blocker.title)…", color: c, id: "x")', 'field.placeholderString = "Workspace…"'):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewApp/A.swift", f"func f() {{\n  {code}\n}}\n"), [(2, code)])

    def test_a_status_line_or_a_label_without_one_is_fine(self):
        for code in ('Button("Export") { export() }', 'Text("Downloading…")', 'Toast(title: "Downloading…", text: name)',
                     'Button(sending ? "Sending…" : "Send") { send() }', 'Button("Settings for \\(host ?? "x…")") {}',
                     'Button("…and more") {}', '// Button("Export…") in a comment', 'Button("Open") {}  // was "Open…"',
                     # The two kinds that keep it: a question the person finishes, a list that goes on.
                     'CommandRow(title: "How do I…", subtitle: "ask Dew")', 'TextField("A way to…", text: $t)',
                     'PrefSearchField(placeholder: "Search by website, username, label…", text: $q)',
                     'row(index: 2, icon: "square.and.arrow.down", title: "From Safari, Chrome…", subtitle: nil)',
                     # The AppKit app's status lines: a Settings row's title, a button's title while it waits.
                     'rows.append(TwinSettings.Row(title: "Looking for agents…"))', 'TextButton(title: waiting ? "Reading…" : "Send")'):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewApp/A.swift", f"func f() {{\n  {code}\n}}\n"), [])
    # 15. Clear glass, site by site (MaxGlassClearGlassListTests' and its twin's scanner cases).

    def glass(self, text):
        return [f"{anchor}: {form}" for _, anchor, form in lint.clear_glass_sites(text)]

    def twin_glass(self, text):
        return [f"{anchor}: {form}" for _, anchor, form in lint.twin_clear_glass_sites(text)]

    def test_a_clear_glass_mark_on_one_line_or_several_is_a_site(self):
        self.assertEqual(self.glass("struct A: View {\n  var body: some View { G().environment(\\.maxGlassOverDesktop, true) }\n}\n"),
                         ["A: environment true"])
        self.assertEqual(self.glass("struct A {\n  var body: some View {\n    G().environment(\n      \\.maxGlassOverDesktop,\n"
                                    "      true\n    )\n  }\n}\n"), ["A: environment true"])
        self.assertEqual(self.twin_glass("final class A {\n  func f() { view.overDesktop = true }\n}\n"), ["A: overDesktop = true"])
        self.assertEqual(self.twin_glass("final class A {\n  func f() {\n    view.overDesktop =\n      true\n  }\n}\n"),
                         ["A: overDesktop = true"])
        self.assertEqual(self.twin_glass("struct B {\n  let g = TwinPanelGlass(app: app,\n    maxGlassOverDesktop:\n      true)\n}\n"),
                         ["B: maxGlassOverDesktop: true"])

    def test_a_conditional_or_variable_clear_glass_mark_is_a_site(self):
        self.assertEqual(self.glass("struct A { var body: some View { G().environment(\\.maxGlassOverDesktop, onFrame ? true : false) } }"),
                         ["A: environment onFrame ? true : false"])
        self.assertEqual(self.glass("struct A { var body: some View { G().environment(\\.maxGlassOverDesktop, flag) } }"),
                         ["A: environment flag"])
        self.assertEqual(self.glass("struct A { func f() { env.maxGlassOverDesktop = isOnFrame } }"), ["A: = isOnFrame"])
        self.assertEqual(self.glass("struct A { func f() { make(maxGlassOverDesktop: isOnFrame) } }"), ["A: : isOnFrame"])
        self.assertEqual(self.twin_glass("class A { func f() { view.overDesktop = onFrame ? true : false } }"),
                         ["A: overDesktop = onFrame ? true : false"])
        self.assertEqual(self.twin_glass("class A { func f() { glass.maxGlassOverDesktop = flag } }"), ["A: maxGlassOverDesktop = flag"])
        self.assertEqual(self.twin_glass("class A { func f() { glass.overFrostedUnderlay = frosted } }"),
                         ["A: overFrostedUnderlay = frosted"])
        self.assertEqual(self.twin_glass("class A { func f() { make(overDesktop: isOnFrame) } }"), ["A: overDesktop: isOnFrame"])

    def test_false_declarations_reads_comments_and_strings_are_no_clear_glass_sites(self):
        self.assertEqual(self.glass(
            "public extension EnvironmentValues {\n  var maxGlassOverDesktop: Bool {\n    get { self[OverDesktopKey.self] }\n"
            "    set { self[OverDesktopKey.self] = newValue }\n  }\n}\n"
            "struct A: View {\n  @Environment(\\.maxGlassOverDesktop) private var overDesktop\n  var body: some View {\n"
            "    G().environment(\\.maxGlassOverDesktop, false)\n    if env.maxGlassOverDesktop == true {}\n"
            "    // G().environment(\\.maxGlassOverDesktop, true)\n    /* G().environment(\\.maxGlassOverDesktop, true) */\n"
            "    log(\".environment(\\\\.maxGlassOverDesktop, true)\")\n  }\n}\n"), [])
        self.assertEqual(self.twin_glass(
            "final class A {\n  var overDesktop = false { didSet {} }\n  init(overDesktop: Bool = false) {}\n  func f() {\n"
            "    view.overDesktop = false\n    make(overDesktop: false)\n    if view.overDesktop == true {}\n"
            "    // view.overDesktop = true\n    /* view.overDesktop = true */\n    log(\"view.overDesktop = true\")\n"
            "    let js = \"\"\"\n      view.overDesktop = true\n      \"\"\"\n  }\n}\n"), [])

    def test_a_clear_kind_made_outside_the_glass_is_a_site(self):
        self.assertEqual(self.twin_glass("struct A { func f() { glass.force(TwinMaxGlassView.Kind.clear) } }"), ["A: kind .clear"])
        self.assertEqual(self.twin_glass("struct A { func f() { kind = .clear } }"), ["A: kind .clear"])
        # An NSColor `.clear` returned elsewhere is not the glass's kind; inside the glass it's its choice.
        self.assertEqual(self.twin_glass("struct A { var c: NSColor { return .clear } }"), [])
        self.assertEqual(self.twin_glass("final class TwinMaxGlassView { var wanted: Kind { return .clear } }"),
                         ["TwinMaxGlassView: kind .clear"])

    def test_the_anchor_is_the_enclosing_type_and_a_second_site_counts(self):
        self.assertEqual(self.glass(
            "struct Outer {\n  struct Inner {\n"
            "    var body: some View { G().environment(\\.maxGlassOverDesktop, true).environment(\\.maxGlassOverDesktop, a) }\n"
            "  }\n  var body: some View { G().environment(\\.maxGlassOverDesktop, true) }\n}\n"
            "extension Outer.Inner { func h() -> some View { G().environment(\\.maxGlassOverDesktop, true) } }\n"),
            ["Outer.Inner: environment true", "Outer.Inner: environment a", "Outer: environment true", "Outer.Inner: environment true"])
        self.assertEqual(self.twin_glass(
            "final class Outer {\n  final class Inner {\n    func f() { a.overDesktop = true; b.overDesktop = true }\n  }\n"
            "  func g() { c.overDesktop = true }\n}\nextension Outer.Inner { func h() { d.overDesktop = true } }\n"),
            ["Outer.Inner: overDesktop = true", "Outer.Inner: overDesktop = true", "Outer: overDesktop = true",
             "Outer.Inner: overDesktop = true"])

    def test_every_clear_glass_site_is_listed_with_its_count(self):
        frame = {("DewApp/Root.swift", "Root"): (1, "the frame")}
        underlay = {("DewApp/Row.swift", "Row"): (1, "over its underlay")}
        frosted = {("DewApp/Card.swift", "Card"): (1, "on the frosted page")}
        twin = {("DewTwin/TwinRoot.swift", "TwinRoot"): (2, "the frame and its focus glass")}
        lists = (frame, underlay, frosted, twin, {}, {})
        self.write("Sources/DewApp/Root.swift", "struct Root { var body: some View { G().environment(\\.maxGlassOverDesktop, true) } }\n")
        self.write("Sources/DewApp/Row.swift", "struct Row { var body: some View { MaxGlassFrameUnderlay()\n"
                   "  G().environment(\\.maxGlassOverDesktop, MaxGlassFrameUnderlay.canShow(in: w)) } }\n")
        self.write("Sources/DewApp/Card.swift", "struct Card { var body: some View { G().environment(\\.maxGlassOverFrostedUnderlay, true) } }\n")
        self.write("Sources/DewTwin/TwinRoot.swift", "final class TwinRoot {\n  func f() { a.overDesktop = true\n"
                   "    b.overDesktop = focused }\n}\n")
        for i in range(lint.MIN_FILES + 1):
            self.write(f"Sources/DewApp/F{i}.swift", "// Pointer action: none — plumbing\n" if i <= lint.MIN_MARKS else "let x = 1\n")

        def found():
            new, _, _, problems, _, _ = lint.lint(self.root, glass_lists=lists)
            self.assertEqual(problems, [])
            return [(rel, line, why.split(":")[0]) for rel, line, _, why in new]
        self.assertEqual(found(), [])
        # Outside this checkout the rule runs only with lists given.
        self.write("Sources/DewApp/New.swift", "struct New { var body: some View { G().environment(\\.maxGlassOverDesktop, true) } }\n")
        self.assertEqual(lint.lint(self.root)[0], [])
        # A new type, a second site in a listed one, a site gone, a frosted site on its own, the AppKit app's.
        self.assertEqual(found(), [("DewApp/New.swift", 1, "clear glass in `New`, a site no list in scripts/lint.py (rule 15) holds")])
        self.write("Sources/DewApp/Root.swift", "struct Root { var body: some View {\n  G().environment(\\.maxGlassOverDesktop, true)\n"
                   "  H().environment(\\.maxGlassOverDesktop, true) } }\n")
        self.write("Sources/DewApp/Card.swift", "struct Card {}\nstruct Other { func f() { make(maxGlassOverFrostedUnderlay: true) } }\n")
        self.write("Sources/DewTwin/TwinRoot.swift", "final class TwinRoot {\n  func f() { a.overDesktop = true }\n}\n"
                   "final class TwinMore { func f() { kind = .clear } }\n")
        self.assertEqual(sorted(found()), sorted([
            ("DewApp/New.swift", 1, "clear glass in `New`, a site no list in scripts/lint.py (rule 15) holds"),
            ("DewApp/Root.swift", 2, "`Root` has 2 clear glass site(s), 1 listed (the frame)"),
            ("DewApp/Card.swift", 2, "glass without its backdrop over a frosted picture in `Other`, a site no list in "
                                     "scripts/lint.py (rule 15) holds"),
            ("DewApp/Card.swift", 1, "`Card` no longer sets glass without its backdrop over a frosted picture"),
            ("DewTwin/TwinRoot.swift", 2, "`TwinRoot` has 1 the AppKit app's clear glass site(s), 2 listed (the frame and its focus glass)"),
            ("DewTwin/TwinRoot.swift", 4, "the AppKit app's clear glass in `TwinMore`, a site no list in scripts/lint.py (rule 15) holds"),
        ]))

    def test_clear_glass_over_dews_content_lays_its_underlay(self):
        lists = ({}, {("DewApp/Row.swift", "Row"): (1, "over its underlay")}, {}, {}, {}, {})
        for body, missing in (("MaxGlassFrameUnderlay()\n  G().environment(\\.maxGlassOverDesktop, MaxGlassFrameUnderlay.canShow(in: w))", []),
                              ("G().environment(\\.maxGlassOverDesktop, MaxGlassFrameUnderlay.canShow(in: w))", ["lays no"]),
                              # a mention in a comment isn't the underlay
                              ("// MaxGlassFrameUnderlay()\n  G().environment(\\.maxGlassOverDesktop, MaxGlassFrameUnderlay.canShow(in: w))", ["lays no"]),
                              ("MaxGlassFrameUnderlay()\n  G().environment(\\.maxGlassOverDesktop, onFrame)", ["clear only where"])):
            with self.subTest(body=body):
                found = lint.clear_glass({"DewApp/Row.swift": f"struct Row {{ var body: some View {{\n  {body} }} }}\n"}, lists)
                self.assertEqual(len(found), len(missing), found)
                for f, why in zip(found, missing):
                    self.assertIn(why, f[3])

    def test_this_checkouts_clear_glass_is_listed(self):
        sources = os.path.join(lint.REPO, "Sources")
        texts = {rel: "\n".join(lint.read_lines(os.path.join(sources, rel))) for rel in lint.swift_files(sources)}
        self.assertEqual(lint.clear_glass(texts), [])

    # 16. Animation lengths through Motion.

    def test_an_animation_length_that_skips_motion_fails(self):
        for code in ("withAnimation(.easeOut(duration: 0.2)) {", ".animation(.spring(), value: x)", "anim.duration = 0.3",
                     "context.duration = length", "KeyframeTrack { Keyframe(1, duration: 0.4) }",
                     'let css = "transition: opacity 200ms ease"'):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewApp/A.swift", f"func f() {{\n  {code}\n}}\n"), [(2, code)])

    def test_an_animation_length_through_motion_or_saying_why_is_fine(self):
        for text in ("withAppAnimation(.easeOut(duration: 0.2)) {\n", "withAnimation(Motion.scaled(.easeOut(duration: 0.2))) {\n",
                     "anim.duration = Motion.duration(0.3)\n", "withAnimation(nil) {\n", "anim.duration = 0\n",
                     "anim.duration = 0.3 // motion: a loop\n", "// motion: a loop, as designed\nanim.duration = 0.3\n",
                     "// withAnimation(.easeOut(duration: 0.2))\n"):
            with self.subTest(text=text):
                self.assertEqual(self.findings("DewApp/A.swift", text), [])
        # Test and dev-only code, and the logs, aren't what people see.
        for rel in ("DewApp/Testing/Suites/A.swift", "DewApp/DevTools/A.swift", "DewCore/Control/DewLogs.swift"):
            with self.subTest(rel=rel):
                self.assertEqual(self.findings(rel, "anim.duration = 0.3\n"), [])

    def test_the_first_launch_intro_takes_nothing_from_motion(self):
        rel = lint.MOTION_INTRO_FILES[0]
        # Its own lengths need no mark; Motion and the policy's helpers fail.
        self.assertEqual(self.findings(rel, "anim.duration = 0.3\n"), [])
        for code in ("let t = Motion.duration(0.4)", "withAppAnimation(.easeOut) {", "animationWrapper(.easeOut) {",
                     "AnimationPolicy.app(.easeOut)", "x.animationPolicy(.app)"):
            with self.subTest(code=code):
                self.assertEqual(self.findings(rel, f"func f() {{\n  {code}\n}}\n"), [(2, code)])

    def test_reading_too_little_fails(self):
        for i in range(3):
            self.write(f"Sources/DewApp/F{i}.swift", "// Pointer action: none — plumbing\n")
        new, _, _, problems, files, marks = lint.lint(self.root)
        self.assertEqual((new, files, marks), ([], 3, 3))
        self.assertEqual(len(problems), 2)
        self.assertIn("read 3 .swift files", problems[0])
        self.assertIn("found 3", problems[1])
        self.assertEqual(lint.main(["--root", self.root]), 1)
        # Just over both floors: 101 files, 51 marks.
        for i in range(3, 101):
            self.write(f"Sources/DewApp/F{i}.swift", "// Pointer action: none — plumbing\n" if i < 51 else "let x = 1\n")
        self.assertEqual(lint.lint(self.root)[3], [])
        self.assertEqual(lint.main(["--root", self.root]), 0)
        os.remove(os.path.join(self.root, "Sources/DewApp/F100.swift"))
        self.assertEqual(lint.main(["--root", self.root]), 1)

    def test_no_sources_folder_fails(self):
        self.assertEqual(lint.main(["--root", self.root]), 1)

    def test_a_known_finding_is_shown_not_counted(self):
        self.write("scripts/lint-known.txt", "# why\nDewApp/A.swift: .contextMenu {\nDewApp/Gone.swift: .onHover {\n")
        self.write("Sources/DewApp/A.swift", "struct A {\n  .contextMenu {\n}\n")
        new, old, unused, _, _, _ = lint.lint(self.root, min_files=0, min_marks=-1)
        self.assertEqual(new, [])
        self.assertEqual([(rel, line) for rel, line, _, _ in old], [("DewApp/A.swift", 2)])
        self.assertEqual(unused, [("DewApp/Gone.swift", ".onHover {", 1, 1)])
        # Another unmarked handler in the same file still fails.
        self.write("Sources/DewApp/A.swift", "struct A {\n  .contextMenu {\n  .onDrop(of: types) {\n}\n")
        self.assertEqual([line for _, line, _, _ in lint.lint(self.root, min_files=0, min_marks=-1)[0]], [3])

    def test_the_known_list_doesnt_silence_rules_15_and_16(self):
        # Their own lists in lint.py are the only way out (the unit tests they replaced had none).
        code = "withAnimation(.easeOut(duration: 0.2)) {"
        self.write("scripts/lint-known.txt", f"DewApp/A.swift: {code}\n")
        self.write("Sources/DewApp/A.swift", f"func f() {{\n  {code}\n}}\n")
        new, old, _, _, _, _ = lint.lint(self.root, min_files=0, min_marks=-1)
        self.assertEqual([(rel, line) for rel, line, _, _ in new], [("DewApp/A.swift", 2)])
        self.assertEqual(old, [])

    def test_a_known_entry_covers_one_finding_only(self):
        # A copy of the known line in the same file is a new finding.
        self.write("scripts/lint-known.txt", "DewApp/A.swift: .contextMenu {\n")
        self.write("Sources/DewApp/A.swift", "struct A {\n  .contextMenu {\n  .contextMenu {\n}\n")
        new, old, _, _, _, _ = lint.lint(self.root, min_files=0, min_marks=-1)
        self.assertEqual([line for _, line, _, _ in old], [2])
        self.assertEqual([line for _, line, _, _ in new], [3])
        # Listing it three times with two copies: the note says to take one off.
        self.write("scripts/lint-known.txt", "DewApp/A.swift: .contextMenu {\n" * 3)
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            lint.main(["--root", self.root])
        self.assertIn("3 times and it matches 2: take 1 off", out.getvalue())
        # Listing it twice covers both.
        self.write("scripts/lint-known.txt", "DewApp/A.swift: .contextMenu {\nDewApp/A.swift: .contextMenu {\n")
        self.assertEqual(lint.lint(self.root, min_files=0, min_marks=-1)[0], [])

    # 9. SF Symbols on the twin's outline tables' name list.

    def symbols_checkout(self, catalog, listed):
        self.write("tools/twin-symbols/names.py", (SCRIPT.parent.parent / "tools/twin-symbols/names.py").read_text())
        with gzip.open(os.path.join(self.root, "tools/twin-symbols/sf-symbols-26.txt.gz"), "wt") as f:
            f.write("\n".join(catalog) + "\n")
        self.write("Sources/DewApp/Testing/Suites/PixelSymbolsNames.swift",
                   'let all = """\n    ' + " ".join(listed) + '\n    """\n')

    def test_an_sf_symbol_off_the_tables_name_list_fails(self):
        self.symbols_checkout(["bell", "suitcase", "tray", "xmark.rectangle"], ["bell", "tray"])
        # Not drawn (a query item's name, a key): fine.
        self.write("Sources/DewApp/A.swift", 'let a = ["language": "bell", "id": "tray"]\nlet c = "suitcase"\n')
        self.assertEqual(lint.twin_symbols(self.root), [])
        # A symbol main starts drawing that the tables never considered, at a call site or anywhere when dotted.
        self.write("Sources/DewTwin/B.swift", 'let b = Image(systemName: "bell")\n'
                   'let c = Label("Pack", systemImage: "suitcase")\nlet d = MenuItem(title: "Separate", image: x)\n'
                   'let e = ["xmark.rectangle"]\n')
        problems = lint.twin_symbols(self.root)
        self.assertEqual(len(problems), 2, problems)
        self.assertIn('Sources/DewTwin/B.swift:2: the SF Symbol "suitcase"', problems[0])
        self.assertIn('Sources/DewTwin/B.swift:4: the SF Symbol "xmark.rectangle"', problems[1])
        self.assertIn("Adding it to the list without remaking the tables is fine", problems[0])
        # On the list (whether or not the tables carry a line for it): fine.
        self.symbols_checkout(["bell", "suitcase", "tray", "xmark.rectangle"], ["bell", "suitcase", "tray", "xmark.rectangle"])
        self.assertEqual(lint.twin_symbols(self.root), [])

    def test_words_that_are_sf_symbols_pass_where_nothing_draws_them(self):
        words = ["pause", "italic", "power", "return", "left", "bonjour", "play", "stop", "flag", "message"]
        self.symbols_checkout(words + ["pause.fill", "play.fill", "bell.fill"], ["pause.fill", "play.fill", "bell.fill"])
        self.write("Sources/DewApp/A.swift", "\n".join([
            'let events = ["pause", "italic", "power"]',                       # event names
            'case "\\r", "return": key = .enter',                              # key names
            'if keys == ["left", "return"] { move() }',
            'let json: [String: Any] = ["stop": true, "message": text]',       # JSON fields
            'let body = ["flag": "bonjour", "mode": "power"]',
            'send(event: "pause", id: "play")',
            'Image(systemName: on ? "pause.fill" : "play.fill").help("pause")',  # a call site's next call
            'control(playing ? "pause.fill" : "play.fill", id: "play")',
            'let zen = ["bell": "bell.fill", "flag": "play.fill"]',            # a dictionary's keys
            '// Image(systemName: "power") once drew it',                     # comments
            'let x = 1 /* systemImage: "italic" */',
            'let script = """',                                                # a multi-line string's text
            '  Image(systemName: "stop")',
            '  """',
        ]) + "\n")
        self.assertEqual(lint.twin_symbols(self.root), [])
        # The same words where they're drawn fail: a call site, a ternary there, a list or dictionary beside a drawn
        # one, a symbol property's return, an interpolated name's branches.
        self.write("Sources/DewApp/B.swift", "\n".join([
            'Image(systemName: "power")',
            'Label("Pause", systemImage: running ? "pause" : "italic")',
            'let catalog = ["bell.fill", "bonjour"]',
            'let icons = ["Stop it": "stop", "Ring": "bell.fill"]',
            'var symbol: String {',
            '  switch self { case .a: return "flag" }',
            '}',
            'Image(systemName: "message\\(on ? ".fill" : "")")',
        ]) + "\n")
        problems = lint.twin_symbols(self.root)
        self.assertEqual(sorted(p.split('"')[1] for p in problems),
                         ["bonjour", "flag", "italic", "message", "pause", "power", "stop"], problems)

    def test_a_missing_catalog_or_list_is_one_line(self):
        self.symbols_checkout(["bell"], ["bell"])
        os.remove(os.path.join(self.root, "tools/twin-symbols/sf-symbols-26.txt.gz"))
        problems = lint.twin_symbols(self.root)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("sf-symbols-26.txt.gz is missing", problems[0])

    def test_a_run_time_name_off_the_list_says_where_it_comes_from(self):
        self.symbols_checkout(["bell", "a.circle.fill"], ["bell"])
        problems = lint.twin_symbols(self.root)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn('(built at run time, names.py): the SF Symbol "a.circle.fill"', problems[0])

    def test_this_checkout_is_over_the_floors(self):
        _, _, _, problems, files, marks = lint.lint(lint.REPO)
        self.assertEqual(problems, [], (files, marks))


    # 17. Files outside Private/ name nothing only Private/ declares.

    def private_names(self):
        spec = importlib.util.spec_from_file_location("dew_public_private", SCRIPT.parent / "check-public-private.py")
        check = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(check)
        self.assertEqual(len(lint.private_names(self.root)), len(check.findings(self.root)), "lint runs the check")
        return [(rel, line, name) for rel, line, name, _ in check.findings(self.root)]

    def test_a_public_file_naming_a_private_type_fails(self):
        self.write("Private/Sources/DewApp/Chat.swift", "final class ChatPanel {}\nfunc askModel() {}\n")
        self.write("Sources/DewApp/Home.swift", "// ChatPanel draws here\nlet a = ChatPanel()\nlet b = \"askModel\"\naskModel()\n")
        self.assertEqual(self.private_names(), [("Sources/DewApp/Home.swift", 2, "ChatPanel"), ("Sources/DewApp/Home.swift", 4, "askModel")])

    def test_a_name_public_code_declares_too_or_a_tree_without_private_passes(self):
        self.write("Sources/DewApp/Home.swift", "enum Kind {\n  case wrapped\n}\nlet k = Kind.wrapped\n")
        self.assertEqual(self.private_names(), [], "no Private/")
        self.write("Private/Tests/Helpers.swift", "func wrapped() {}\n")
        self.assertEqual(self.private_names(), [], "an enum case of the same name")

if __name__ == "__main__":
    unittest.main()
