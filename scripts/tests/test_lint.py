"""Tests for scripts/lint.py, on small made-up Sources folders.

Run: python3 -m unittest discover -s scripts/tests
"""
import contextlib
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
        self.assertEqual(self.findings("DewApp/UI/DewPopover.swift", text), [])
        os.remove(os.path.join(self.root, "Sources/DewApp/UI/DewPopover.swift"))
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
                self.assertEqual(self.findings("DewApp/A.swift", f"enum A {{\n  {code}\n}}\n"), [(2, code)])

    def test_a_flip_read_where_glass_and_popovers_are_cut_fails(self):
        code = "if root.isGeometryFlipped { flip() }"
        for rel in ("DewCore/DesignSystem/MaxGlass/A.swift", "DewApp/UI/DewPopover.swift"):
            with self.subTest(rel=rel):
                self.assertEqual(self.findings(rel, f"enum A {{\n  {code}\n}}\n"), [(2, code)])
                os.remove(os.path.join(self.root, "Sources", rel))

    def test_a_flip_set_a_flip_read_elsewhere_or_the_popover_painting_itself_is_fine(self):
        self.assertEqual(self.findings("DewCore/DesignSystem/MaxGlass/A.swift", "enum A {\n  root.isGeometryFlipped = true\n"
                                       "  // liesTopDown was here\n}\n"), [])
        self.assertEqual(self.findings("DewApp/Shell/A.swift", "enum A {\n  let down = layer.isGeometryFlipped\n}\n"), [])
        self.assertEqual(self.findings("DewApp/UI/DewPopover.swift",
                                       "enum A {\n  clip.superview?.layer?.backgroundColor = nil\n}\n"), [])

    def test_a_harness_file_outside_testing_is_no_longer_allowed(self):
        # Every harness file lives in Testing/: one left elsewhere fails like product code.
        code = 'let bg = ProcessInfo.processInfo.arguments.contains("--e2e-background")'
        self.assertEqual(self.findings("DewApp/Engine/SelfTestSuites.swift", f"{code}\n"), [(1, code)])

    # 6. Harness depth.

    def test_a_harness_file_deeper_than_releases_excludes_fails(self):
        for deep in ("DewApp/Testing/Suites/Deep/A.swift",):
            with self.subTest(deep=deep):
                self.assertEqual(self.findings(deep, "let a = 1\n"), [(1, deep)])
                os.remove(os.path.join(self.root, "Sources", deep))
        for rel in ("DewApp/Testing/A.swift", "DewApp/Testing/Suites/B.swift", "DewApp/Other/Deep/C.swift"):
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
        for root in ("DewApp/Testing/Suites/A.swift", "DewApp/Testing/A.swift"):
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
        for rel in ("DewApp/Testing/Suites/A.swift", "DewApp/Testing/B.swift"):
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
    # 8. No SwiftUI.

    def test_a_swiftui_or_charts_import_fails(self):
        for code in ("import SwiftUI", "import Charts", "import SwiftUICore", "@preconcurrency import SwiftUI",
                     "@_exported import SwiftUI", "import struct SwiftUI.Color", "  import SwiftUI // the old view",
                     "public import SwiftUI", "internal import SwiftUI", "package import Charts", "private import SwiftUI",
                     "fileprivate import SwiftUICore", "import SwiftUI;", "@_spi(A, B) import SwiftUI",
                     "@preconcurrency public import SwiftUI", "import Foundation; import SwiftUI"):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewCore/A.swift", f"import AppKit\n{code}\n"), [(2, code.strip())])

    def test_a_swiftui_import_in_the_unit_tests_fails_too(self):
        self.write("Tests/DewCoreTests/A.swift", "import XCTest\nimport SwiftUI\n")
        new, _, _, _, _, _ = lint.lint(self.root, min_files=0, min_marks=-1)
        self.assertEqual([(rel, line) for rel, line, _, _ in new], [("../Tests/DewCoreTests/A.swift", 2)])

    def test_private_sources_and_tests_are_read_too(self):
        self.write("Private/Sources/DewCore/A.swift", "import AppKit\nimport SwiftUI\n")
        self.write("Private/Tests/DewCoreTests/B.swift", "import XCTest\nimport SwiftUI\n")
        new, _, _, _, files, _ = lint.lint(self.root, min_files=0, min_marks=-1)
        self.assertEqual([(rel, line) for rel, line, _, _ in new], [("DewCore/A.swift", 2), ("../Private/Tests/DewCoreTests/B.swift", 2)])
        self.assertEqual(files, 1)

    def test_other_imports_or_swiftui_in_a_comment_or_name_are_fine(self):
        self.assertEqual(self.findings("DewCore/A.swift", "import AppKit\nimport SwiftUIKit\nimport ChartsLib\n"
                                                         "// import SwiftUI\nlet swiftUI = 1\n"
                                                         "import AppKit // see: import SwiftUI\n"
                                                         "let s = \"public import SwiftUIKit\"\n"), [])

    # 23. No Float16.

    def test_float16_fails_in_sources_and_tests(self):
        for code in ("var stops: [Float16] = []", "let h = Float16(t)", "x = Float(Float16(bitPattern: 0x3C00))"):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewApp/A.swift", f"import Metal\n{code}\n"), [(2, code)])
        self.write("Tests/DewCoreTests/A.swift", "import XCTest\nlet n = Float16(1)\n")
        new, _, _, _, _, _ = lint.lint(self.root, min_files=0, min_marks=-1)
        self.assertIn(("../Tests/DewCoreTests/A.swift", 2), [(rel, line) for rel, line, _, _ in new])

    def test_float16_in_a_comment_a_longer_name_half_swift_or_the_half_test_is_fine(self):
        self.assertEqual(self.findings("DewCore/A.swift", "/// as `Float16` rounds\nlet h = Half(t) // not Float16\n"
                                                         "let myFloat16Table = 1\n"), [])
        self.write("Tests/DewCoreTests/DesignSystem/HalfTests.swift", "import XCTest\nlet n = Float16(1)\n")
        self.write("Sources/DewCore/DesignSystem/Half.swift", "#if arch(arm64)\npublic typealias Half = Float16\n"
                   "#else\npublic typealias Half = SoftHalf\n#endif\n")
        new, _, _, _, _, _ = lint.lint(self.root, min_files=0, min_marks=-1)
        self.assertEqual(new, [])

    # 28. No file found through #filePath.

    def test_a_file_found_through_file_path_fails_in_sources_and_tests(self):
        for code in ("let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()",
                     "let here = \"\\(#filePath)\"",
                     "URL(fileURLWithPath: \"\\(file)\").deletingLastPathComponent()",
                     "let p = URL(fileURLWithPath: String(describing: file))",
                     "let p = URL(filePath: \"\\(file)\")",
                     "let p = URL(fileURLWithPath: file.description)",
                     "let p = URL(fileURLWithPath: String(\"\\(file)\"))",
                     "func f(file: StaticString = #filePath) { g(#filePath) }"):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewApp/A.swift", f"import Foundation\n{code}\n"), [(2, code)])
        # The path given on the next line.
        self.assertEqual(self.findings("DewApp/A.swift", "import Foundation\nlet p = URL(fileURLWithPath:\n"
                                       "  \"\\(file)\")\n"), [(2, "let p = URL(fileURLWithPath:")])
        # Paths from anything but that `file` are fine.
        self.assertEqual(self.findings("DewApp/A.swift", "import Foundation\nlet p = URL(filePath: \"\\(dir)/a\")\n"
                                       "let q = URL(fileURLWithPath: profile.description)\n"), [])
        self.write("Tests/DewCoreTests/A.swift", "import XCTest\nlet u = URL(fileURLWithPath: #filePath)\n")
        self.write("Private/Tests/DewCoreTests/B.swift", "import XCTest\nlet u = URL(fileURLWithPath: #filePath)\n")
        new, _, _, _, _, _ = lint.lint(self.root, min_files=0, min_marks=-1)
        self.assertEqual([(rel, line) for rel, line, _, _ in new if rel.startswith("../")],
                         [("../Tests/DewCoreTests/A.swift", 2), ("../Private/Tests/DewCoreTests/B.swift", 2)])

    def test_an_assertions_file_or_file_path_in_a_comment_is_fine(self):
        self.assertEqual(self.findings("DewApp/A.swift", "import XCTest\n"
                                       "func check(_ v: Int, file: StaticString = #filePath, line: UInt = #line) {\n"
                                       "  XCTAssertEqual(v, 1, file: file, line: line); other(file: #filePath)\n}\n"
                                       "/// Never from `#filePath`.\nlet x = 1 // not URL(fileURLWithPath: #filePath)\n"), [])
    # 29. Input through the window server goes through E2ERealInput.

    def test_real_input_outside_the_gate_fails_in_sources_and_tests(self):
        for code in ("CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)",
                     "event.post(tap: .cgSessionEventTap)", "e?.postToPid(pid)", "CGWarpMouseCursorPosition(p)",
                     "CGAssociateMouseAndMouseCursorPosition(1)", "CGDisplayMoveCursorToPoint(id, p)",
                     "post(tap: .cghidEventTap)", "event.post (tap: .cghidEventTap)", "e.tapPostEvent(proxy)",
                     "let warp = CGWarpMouseCursorPosition", "let f = e.postToPSN"):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewApp/Testing/Suites/A.swift", f"import AppKit\n{code}\n"), [(2, code)])
        self.findings("DewApp/Testing/Suites/A.swift", "import AppKit\n")   # the last case above, gone
        # A helper on CGEvent, its call split over two lines: the line the call starts on.
        text = "import AppKit\nextension CGEvent {\n  func send() {\n    post(\n      tap: .cghidEventTap)\n  }\n}\n"
        self.assertEqual(self.findings("DewApp/Testing/Suites/B.swift", text), [(4, "post(")])
        self.write("Tests/DewCoreTests/A.swift", "import XCTest\nlet _ = CGWarpMouseCursorPosition(.zero)\n")
        new, _, _, _, _, _ = lint.lint(self.root, min_files=0, min_marks=-1)
        self.assertIn(("../Tests/DewCoreTests/A.swift", 2), [(rel, line) for rel, line, _, _ in new])

    def test_real_input_in_the_gate_through_it_or_in_a_comment_is_fine(self):
        self.assertEqual(self.findings("DewApp/Testing/Core/E2ERealInput.swift",
                                       "import AppKit\nevent.post(tap: tap)\nCGWarpMouseCursorPosition(point)\n"), [])
        self.assertEqual(self.findings("DewApp/Testing/Suites/A.swift",
                                       "import AppKit\nE2ERealInput.post(event)\nE2ERealInput.warp(p)\n"
                                       "// was event?.post(tap: .cghidEventTap)\nlet s = \"CGWarpMouseCursorPosition(\" // a name\n"
                                       "NotificationCenter.default.post(\n  name: .a, object: nil)\n"
                                       "let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap,\n"
                                       "  options: .listenOnly, eventsOfInterest: 0, callback: c, userInfo: nil)\n"), [])

    # 30. Test settings suites are named by TestDefaults.name and emptied with TestDefaults.clear.

    def findings_in_tests(self, rel, text):
        """Rule 30's findings for one test file, as (line, code)."""
        self.write("Sources/DewApp/A.swift", "import Foundation\n")
        self.write(rel, text)
        new, _, _, problems, _, _ = lint.lint(self.root, min_files=0, min_marks=-1)
        self.assertEqual(problems, [])
        return [(line, code) for path, line, code, _ in new if path == "../" + rel]

    def test_a_uuid_suite_name_or_a_removed_testdefaults_domain_fails(self):
        for code in ('let d = UserDefaults(suiteName: "a-\\(UUID().uuidString)")!',
                     'let d = UserDefaults(suiteName: "a-\\( UUID())")!'):
            with self.subTest(code=code):
                self.assertEqual(self.findings_in_tests("Tests/DewCoreTests/A.swift", f"import XCTest\n{code}\n"),
                                 [(2, code)])
        # The name kept in a variable that names the suite: the line it's made on.
        text = ('import XCTest\nfinal class A {\n  let name = "a-\\(UUID().uuidString)"\n'
                '  lazy var d = UserDefaults(suiteName: name)!\n}\n')
        self.assertEqual(self.findings_in_tests("Private/Tests/DewCoreTests/B.swift", text),
                         [(3, 'let name = "a-\\(UUID().uuidString)"')])
        # Removing the domain of a TestDefaults suite, which leaves a suite named by a path as it was.
        text = ('import XCTest\nfinal class C {\n  private var name: String = TestDefaults.name("c-")\n'
                '  func tearDown() { UserDefaults().removePersistentDomain(forName: self.name) }\n}\n')
        self.assertEqual(self.findings_in_tests("Tests/DewCoreTests/C.swift", text),
                         [(4, "func tearDown() { UserDefaults().removePersistentDomain(forName: self.name) }")])

    def test_testdefaults_suites_and_uuids_that_name_no_suite_are_fine(self):
        text = ('import XCTest\nfinal class A {\n  let name = TestDefaults.name("a-")\n'
                '  lazy var d = UserDefaults(suiteName: name)!\n  let id = "row-\\(UUID().uuidString)"\n'
                '  // was UserDefaults(suiteName: "a-\\(UUID())")\n'
                '  func tearDown() { TestDefaults.clear(name) }\n'
                '  func other() { UserDefaults.standard.removePersistentDomain(forName: "com.example.plain") }\n}\n')
        self.assertEqual(self.findings_in_tests("Tests/DewCoreTests/A.swift", text), [])
        # Outside the test folders the rule doesn't look.
        self.assertEqual(self.findings("DewApp/A.swift", 'import Foundation\nlet d = UserDefaults(suiteName: "a-\\(UUID())")\n'),
                         [])

    # 24. Apple silicon's code has an Intel counterpart.

    def test_arm64_code_without_an_intel_branch_fails(self):
        for head in ("#if arch(arm64)", "#if os(macOS) && arch(arm64)", "  #if arch( arm64 )", "#if !arch(x86_64)",
                     "#if ! arch(x86_64)"):
            with self.subTest(head=head):
                self.assertEqual(self.findings("DewApp/A.swift", f"import Darwin\n{head}\nlet a = 1\n#endif\n"),
                                 [(2, head.strip())])
        self.write("Sources/DewApp/A.swift", "")
        text = "#if DEBUG\nlet d = 1\n#elseif arch(arm64)\nlet a = 1\n#endif\n"
        self.assertEqual(self.findings("DewApp/B.swift", text), [(1, "#if DEBUG")])
        self.write("Sources/DewApp/B.swift", "")
        # A nested chain is its own: the outer `#else` doesn't cover it.
        text = "#if arch(arm64)\n#if DEBUG\nlet a = 1\n#endif\n#elseif arch(x86_64)\nlet b = 1\n#endif\n" \
               "#if DEBUG\n#if arch(arm64)\nlet c = 1\n#endif\n#else\nlet d = 1\n#endif\n"
        self.assertEqual(self.findings("DewApp/C.swift", text), [(9, "#if arch(arm64)")])

    def test_arm64_code_with_an_intel_branch_or_none_needed_is_fine(self):
        self.assertEqual(self.findings("DewApp/A.swift", "#if arch(arm64)\nlet a = 1\n#else\nlet b = 2\n#endif\n"
                                                        "#if arch(arm64)\nlet c = 1\n#elseif arch(x86_64)\nlet d = 2\n#endif\n"
                                                        "#if !arch(arm64)\nlet e = 1\n#endif\n"
                                                        "#if ! arch(arm64)\nlet i = 1\n#endif\n"
                                                        "#if !arch(x86_64)\nlet g = 1\n#else\nlet h = 2\n#endif\n"
                                                        "// #if arch(arm64)\n#if DEBUG\nlet f = 1\n#endif\n"), [])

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
                     'let more = TextButton(title: "View more…", style: .link)', 'ModalOption(title: "Add a card…", subtitle: "x")',
                     'control: .button(title: "Export…", prominent: false, id: "x") {}', 'SettingsButton.make(app: app, title: "Add Folder…", id: "x") {}',
                     'rows.append(SuggestionList.Row(icon: "key", title: "More Passwords…", subtitle: "x"))',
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
                     'rows.append(Settings.Row(title: "Looking for agents…"))', 'TextButton(title: waiting ? "Reading…" : "Send")'):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewApp/A.swift", f"func f() {{\n  {code}\n}}\n"), [])
    # 25. Accessibility elements answer enabled.

    def test_an_element_with_no_enabled_answer_fails(self):
        cases = {
            # Made and kept, never told.
            "let e = NSAccessibilityElement()\n  e.setAccessibilityRole(.button)\n  return e": 2,
            # The factory, inline: nothing can tell it.
            "return [NSAccessibilityElement.element(withRole: .button, frame: r, label: t, parent: self) as AnyObject]": 2,
            # Another element told, not this one; or told only in another block.
            "let e = NSAccessibilityElement()\n  other.setAccessibilityEnabled(true)": 2,
        }
        for body, line in cases.items():
            with self.subTest(body=body):
                found = self.findings("DewApp/A.swift", f"func f() -> Any {{\n  {body}\n}}\n")
                self.assertEqual([n for n, _ in found], [line])
        sub = "final class Dot: NSAccessibilityElement {\n  override func accessibilityRole() -> NSAccessibility.Role? { .button }\n}\n"
        self.assertEqual([n for n, _ in self.findings("DewApp/A.swift", sub)], [1])

    def test_an_element_that_answers_enabled_is_fine(self):
        for text in (
            "func f() -> Any {\n  let e = NSAccessibilityElement()\n  e.setAccessibilityEnabled(item.enabled)\n  return e\n}\n",
            "func f() -> Any {\n  let e = NSAccessibilityElement.element(withRole: .button, frame: r, label: t, parent: self) as! NSAccessibilityElement\n"
            "  e.setAccessibilityEnabled(true)\n  return e\n}\n",
            "final class Dot: NSAccessibilityElement {\n  override func isAccessibilityEnabled() -> Bool { true }\n}\n",
            "final class Dot: NSAccessibilityElement {\n  init(x: Int) {\n    super.init()\n    setAccessibilityEnabled(true)\n  }\n}\n",
            # A subclass that answers, a type in a declaration, a comment or a string: nothing made here.
            "func f() -> Any { ViewRectElement() }\n", "var e: NSAccessibilityElement?\n",
            "// an NSAccessibilityElement() reads dimmed\n", 'let s = "NSAccessibilityElement()"\n',
        ):
            with self.subTest(text=text):
                self.assertEqual(self.findings("DewApp/A.swift", text), [])
        # The harness's own elements aren't read.
        self.assertEqual(self.findings("DewApp/Testing/Suites/A.swift", "func f() -> Any { NSAccessibilityElement() }\n"), [])

    # 15. Clear glass, site by site (MaxGlassClearGlassListTests' scanner cases).

    def glass(self, text):
        return [f"{anchor}: {form}" for _, anchor, form in lint.clear_glass_sites(text)]

    def test_a_clear_glass_mark_on_one_line_or_several_is_a_site(self):
        self.assertEqual(self.glass("final class A {\n  func f() { view.overDesktop = true }\n}\n"), ["A: overDesktop = true"])
        self.assertEqual(self.glass("final class A {\n  func f() {\n    view.overDesktop =\n      true\n  }\n}\n"),
                         ["A: overDesktop = true"])
        self.assertEqual(self.glass("struct B {\n  let g = PanelGlass(app: app,\n    maxGlassOverDesktop:\n      true)\n}\n"),
                         ["B: maxGlassOverDesktop: true"])

    def test_a_conditional_or_variable_clear_glass_mark_is_a_site(self):
        self.assertEqual(self.glass("class A { func f() { view.overDesktop = onFrame ? true : false } }"),
                         ["A: overDesktop = onFrame ? true : false"])
        self.assertEqual(self.glass("class A { func f() { glass.maxGlassOverDesktop = flag } }"), ["A: maxGlassOverDesktop = flag"])
        self.assertEqual(self.glass("class A { func f() { glass.overFrostedUnderlay = frosted } }"),
                         ["A: overFrostedUnderlay = frosted"])
        self.assertEqual(self.glass("class A { func f() { make(overDesktop: isOnFrame) } }"), ["A: overDesktop: isOnFrame"])

    def test_false_declarations_reads_comments_and_strings_are_no_clear_glass_sites(self):
        self.assertEqual(self.glass(
            "final class A {\n  var overDesktop = false { didSet {} }\n  init(overDesktop: Bool = false) {}\n  func f() {\n"
            "    view.overDesktop = false\n    make(overDesktop: false)\n    if view.overDesktop == true {}\n"
            "    // view.overDesktop = true\n    /* view.overDesktop = true */\n    log(\"view.overDesktop = true\")\n"
            "    let js = \"\"\"\n      view.overDesktop = true\n      \"\"\"\n  }\n}\n"), [])

    def test_a_clear_kind_made_outside_the_glass_is_a_site(self):
        self.assertEqual(self.glass("struct A { func f() { glass.force(MaxGlassSurfaceView.Kind.clear) } }"), ["A: kind .clear"])
        self.assertEqual(self.glass("struct A { func f() { kind = .clear } }"), ["A: kind .clear"])
        # An NSColor `.clear` returned elsewhere is not the glass's kind; inside the glass it's its choice.
        self.assertEqual(self.glass("struct A { var c: NSColor { return .clear } }"), [])
        self.assertEqual(self.glass("final class MaxGlassSurfaceView { var wanted: Kind { return .clear } }"),
                         ["MaxGlassSurfaceView: kind .clear"])

    def test_the_anchor_is_the_enclosing_type_and_a_second_site_counts(self):
        self.assertEqual(self.glass(
            "final class Outer {\n  final class Inner {\n    func f() { a.overDesktop = true; b.overDesktop = true }\n  }\n"
            "  func g() { c.overDesktop = true }\n}\nextension Outer.Inner { func h() { d.overDesktop = true } }\n"),
            ["Outer.Inner: overDesktop = true", "Outer.Inner: overDesktop = true", "Outer: overDesktop = true",
             "Outer.Inner: overDesktop = true"])

    def test_every_clear_glass_site_is_listed_with_its_count(self):
        frame = {("DewApp/Root.swift", "Root"): (2, "the frame and its focus glass")}
        underlay = {("DewApp/Row.swift", "Row"): (1, "over its underlay")}
        lists = (frame, underlay, {})
        self.write("Sources/DewApp/Root.swift", "final class Root {\n  func f() { a.overDesktop = true\n"
                   "    b.overDesktop = focused }\n}\n")
        self.write("Sources/DewApp/Row.swift", "final class Row {\n  let under = MaxGlassFrameUnderlay()\n"
                   "  func f() { glass.overDesktop = MaxGlassFrameUnderlay.canShow(in: w) }\n}\n")
        for i in range(lint.MIN_FILES + 1):
            self.write(f"Sources/DewApp/F{i}.swift", "// Pointer action: none — plumbing\n" if i <= lint.MIN_MARKS else "let x = 1\n")

        def found():
            new, _, _, problems, _, _ = lint.lint(self.root, glass_lists=lists)
            self.assertEqual(problems, [])
            return [(rel, line, why.split(":")[0]) for rel, line, _, why in new]
        self.assertEqual(found(), [])
        # Outside this checkout the rule runs only with lists given.
        self.write("Sources/DewApp/New.swift", "final class New { func f() { view.overDesktop = true } }\n")
        self.assertEqual(lint.lint(self.root)[0], [])
        # A new type, a second site in a listed one, a site gone.
        self.assertEqual(found(), [("DewApp/New.swift", 1, "clear glass in `New`, a site no list in scripts/lint.py (rule 15) holds")])
        self.write("Sources/DewApp/Root.swift", "final class Root {\n  func f() { a.overDesktop = true }\n}\n"
                   "final class More { func f() { kind = .clear } }\n")
        self.write("Sources/DewApp/Row.swift", "final class Row {}\n")
        self.assertEqual(sorted(found()), sorted([
            ("DewApp/New.swift", 1, "clear glass in `New`, a site no list in scripts/lint.py (rule 15) holds"),
            ("DewApp/Root.swift", 2, "`Root` has 1 clear glass site(s), 2 listed (the frame and its focus glass)"),
            ("DewApp/Root.swift", 4, "clear glass in `More`, a site no list in scripts/lint.py (rule 15) holds"),
            ("DewApp/Row.swift", 1, "`Row` no longer sets clear glass"),
            ("DewApp/Row.swift", 1, "`Row` floats over Dew's content with clear glass but lays no MaxGlassFrameUnderlay under it"),
            ("DewApp/Row.swift", 1, "`Row` must be clear only where its underlay shows (MaxGlassFrameUnderlay.canShow), live glass otherwise"),
        ]))

    def test_clear_glass_over_dews_content_lays_its_underlay(self):
        lists = ({}, {("DewApp/Row.swift", "Row"): (1, "over its underlay")}, {})
        for body, missing in (("let u = MaxGlassFrameUnderlay()\n  func f() { g.overDesktop = MaxGlassFrameUnderlay.canShow(in: w) }", []),
                              ("func f() { g.overDesktop = MaxGlassFrameUnderlay.canShow(in: w) }", ["lays no"]),
                              # a mention in a comment isn't the underlay
                              ("// MaxGlassFrameUnderlay()\n  func f() { g.overDesktop = MaxGlassFrameUnderlay.canShow(in: w) }", ["lays no"]),
                              ("let u = MaxGlassFrameUnderlay()\n  func f() { g.overDesktop = onFrame }", ["clear only where"])):
            with self.subTest(body=body):
                found = lint.clear_glass({"DewApp/Row.swift": f"final class Row {{\n  {body}\n}}\n"}, lists)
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

    # 21. The learned record sets.

    def test_the_learned_record_sets_follow_the_migrations(self):
        migrations = ('m.registerMigration("v8") { db in\n  try applyLearnedRecords(db, keys: tweakRecordKeys)\n}\n'
                      'm.registerMigration("v9") { db in\n  try applyLearnedRecords(db, keys: commandRecordKeys)\n}\n')
        cases = [
            ("both, in order", "    tweakRecordKeys,   // v8\n    commandRecordKeys, // v9\n", True),
            ("one left off", "    tweakRecordKeys,   // v8\n", False),
            ("out of order", "    commandRecordKeys,\n    tweakRecordKeys,\n", False),
        ]
        for name, listed, ok in cases:
            with self.subTest(name):
                self.write(lint.LEARNED_FILE, migrations + "static let learnedRecordSets: [String] = [\n" + listed + "  ]\n"
                           "static func applyLearnedRecords(_ db: Database, keys: String) throws {}\n")
                self.assertEqual(lint.learned_record_sets(self.root) == [], ok)
        os.remove(os.path.join(self.root, lint.LEARNED_FILE))
        self.assertEqual(lint.learned_record_sets(self.root), [], "a root without the file has nothing to check")

    # 22. American spelling.

    def test_a_british_spelling_in_a_literal_fails(self):
        for code in ('let t = "Pick a colour"', 'Toast(title: "Import cancelled")', 'label("Centred, grey")',
                     'note = "the \\(name) catalogue"', '"a licence: \\(n)"', 'x(y ? "a" : "Organise it")'):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewApp/A.swift", f"func f() {{\n  {code}\n}}\n"), [(2, code)])

    def test_each_line_of_a_multi_line_literal_counts_on_its_own_line(self):
        text = 'let s = """\n  One line, \\\n  then a colour.\n  """\n'
        self.assertEqual(self.findings("DewApp/A.swift", text), [(3, "then a colour.")])

    def test_a_british_name_or_comment_fails_in_sources_the_harness_and_tests(self):
        for code in ('let colour = theme.color', 'func applyColours() {}', 'struct MaxGlassColour {}', '// a grey box',
                     '/* centred */', 'Text("\\(theme.colour) dots")', '// set by `colourAsked`', 'let LICENCE_NAME = 1'):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewApp/A.swift", f"func f() {{\n  {code}\n}}\n"), [(2, code)])
        self.write("Sources/DewApp/A.swift", "")
        self.assertEqual(self.findings("DewApp/Testing/Suites/A.swift", '  s.test("the colour") { _ in }\n'),
                         [(1, 's.test("the colour") { _ in }')])
        self.write("Tests/DewCoreTests/ATests.swift", "func testGreyRows() {}\n")
        new = lint.lint(self.root, min_files=0, min_marks=-1)[0]
        self.assertIn(("../Tests/DewCoreTests/ATests.swift", 1), [(rel, line) for rel, line, _, _ in new])

    def test_apples_cancelled_in_names_outside_names_and_both_spellings_are_fine(self):
        for code in ('guard !Task.isCancelled else { return }', 'case .cancelled: stop()  // `.cancelled`, Apple\'s',
                     'var cancelling = false', 'keywords: "colour color theme"', 'let n = "Open Government Licence v3.0"',
                     'let c = "Color"', 'let s = "cancellation"', 'let k = "user_cancelled_authorize"',
                     'let u = "https://example.gov.uk/doc/open-government-licence/version/3/"'):
            with self.subTest(code=code):
                self.assertEqual(self.findings("DewApp/A.swift", f"func f() {{\n  {code}\n}}\n"), [])

    def test_a_marked_line_is_fine(self):
        self.assertEqual(self.findings("DewApp/A.swift", 'let a = "cancelled"  // lint: spelling-ok ACP\'s value\n'), [])
        self.assertEqual(self.findings("DewApp/A.swift", '// lint: spelling-ok ACP\'s value\n// more\nlet a = "cancelled"\n'), [])
        self.assertEqual(self.findings("DewApp/A.swift", '// lint: spelling-ok why\n\nlet a = "cancelled"\n'), [(3, 'let a = "cancelled"')])

    def test_a_help_page_line_but_its_keywords(self):
        self.write("Sources/DewApp/Resources/Help/page.md", "# Theme\nkeywords: colour color\nPick a colour.\n")
        new = lint.lint(self.root, min_files=0, min_marks=-1)[0]
        self.assertEqual([(rel, line) for rel, line, _, _ in new], [("DewApp/Resources/Help/page.md", 3)])

    def test_the_american_spelling_keeps_the_case(self):
        cases = {"colour": "color", "Colours": "Colors", "CANCELLED": "CANCELED", "centred": "centered", "Centre": "Center",
                 "grey": "gray", "greyed": "grayed", "licence": "license", "catalogues": "catalogs", "organise": "organize",
                 "Recognisable": "Recognizable", "analysed": "analyzed", "behaviour": "behavior", "favourite": "favorite",
                 "labelled": "labeled", "minimised": "minimized", "programme": "program", "whilst": "while"}
        for british, american in cases.items():
            with self.subTest(british):
                self.assertEqual(lint.american(british), american)
                self.assertIsNotNone(lint.BRITISH.fullmatch(british))
        for word in ("color", "analyses", "glamour", "cancellation", "advertise", "realism", "controlled", "acre"):
            with self.subTest(word):
                self.assertIsNone(lint.BRITISH.fullmatch(word))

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
        # Private/'s own list counts the same way, when the checkout has it.
        self.write("Private/scripts/lint-known.txt", "DewApp/A.swift: .onDrop(of: types) {\n")
        self.assertEqual(lint.lint(self.root, min_files=0, min_marks=-1)[0], [])
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            lint.main(["--root", self.root])
        self.assertIn("known (in Private/scripts/lint-known.txt, not counted): Sources/DewApp/A.swift:3", out.getvalue())
        self.assertIn("note: scripts/lint-known.txt lists Sources/DewApp/Gone.swift", out.getvalue())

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

    def test_a_tracked_font_fails_unless_it_is_an_open_one(self):
        import subprocess
        subprocess.run(["git", "init", "-q", self.root], check=True)
        for rel in ("Sources/DewCore/DesignSystem/Resources/Fonts/PressStart2P-Regular.ttf", "assets/brand-vf.woff2",
                    "Fonts/Display-Bold.OTF", "Sources/Fonts/PressStart2P-Regular.ttf", "docs/font-notes.md",
                    "site/assets/brand-vf.woff2", "Private/Sources/Fonts/BrandDisplay.ttf"):
            self.write(rel, "bytes")
        self.write("Sources/DewCore/DesignSystem/Resources/Fonts/BrandDisplay.ttf", "bytes")
        subprocess.run(["git", "-C", self.root, "add", "Sources/DewCore/DesignSystem/Resources/Fonts/PressStart2P-Regular.ttf",
                        "Sources/Fonts", "assets", "Fonts", "docs", "site", "Private"], check=True)
        problems = lint.brand_font_tracked(self.root)
        # Any font file, any name, case and form, even an open font's copy away from its listed path; the listed open
        # font, an untracked copy, a doc, the copy in Private/ (never public) and the website's web font (site/, which
        # isn't published with the app) pass.
        self.assertEqual(sorted(p.split(" ", 1)[0] for p in problems),
                         ["Fonts/Display-Bold.OTF", "Sources/Fonts/PressStart2P-Regular.ttf", "assets/brand-vf.woff2"])
        with tempfile.TemporaryDirectory() as elsewhere:
            self.assertEqual(lint.brand_font_tracked(elsewhere), [], "not a checkout: nothing to read")

    def test_the_helper_and_app_language_samples_must_match(self):
        q = '"' * 3
        self.write(lint.LANG_SAMPLE_SWIFT,
                   f"public struct PageLanguageSample {{\n  public static let script = {q}\n  (function(){{\n    return 1;\n"
                   f"  }})()\n  {q}\n}}\n")
        helper = 'const char kLangSampleScript[] = R"JS((function(){{\n  return {};\n}})())JS";\n'
        self.write(lint.LANG_SAMPLE_HELPER, helper.format(1))
        self.assertEqual(lint.lang_sample_scripts(self.root), [])
        self.write(lint.LANG_SAMPLE_HELPER, helper.format(2))
        self.assertIn("differs", lint.lang_sample_scripts(self.root)[0])
        self.assertEqual(lint.lang_sample_scripts(lint.REPO), [], "this checkout's helper and app agree")

    def test_this_checkout_is_over_the_floors(self):
        _, _, _, problems, files, marks = lint.lint(lint.REPO)
        self.assertEqual(problems, [], (files, marks))


    # 27. Timing tests.

    def timing(self, tests, listed=None, private=None, private_listed=None):
        """Rule 27's problems for one public test file (and one private one), with its list (none: the file's missing)."""
        self.write("Sources/DewCore/Code.swift", "public func load(timeout: TimeInterval) {}\npublic func stop(grace: Double) {}\n"
                   "public func send(replyWait: TimeInterval) {}\n")
        self.write("Tests/DewCoreTests/ATests.swift", "final class ATests: XCTestCase {\n" + tests + "}\n")
        if listed is not None:
            self.write("Tests/timing-tests.txt", "# the list\n" + "".join(f"DewCoreTests/{n}\n" for n in listed))
        if private is not None:
            self.write("Private/Tests/DewCoreTests/BTests.swift", "extension ATests {\n" + private + "}\n")
            self.write("Private/Tests/timing-tests.txt", "".join(f"DewCoreTests/{n}\n" for n in private_listed or []))
        return [p.split(": ", 1)[1].split(" ", 1)[0] if p.split(":", 1)[0].endswith(".swift") else p
                for p in lint.timing_tests(self.root)]

    def test_a_test_that_times_something_is_listed(self):
        timed = {
            "a clock bound": "let start = Date()\n    load(timeout: 60)\n    XCTAssertLessThan(Date().timeIntervalSince(start), 2)",
            "a value made from a clock": "let t0 = ContinuousClock.now\n    work()\n    let took = ContinuousClock.now - t0\n"
                                         "    XCTAssertLessThan(took, .seconds(1))",
            "a boolean assert": "let began = CFAbsoluteTimeGetCurrent()\n    XCTAssert(CFAbsoluteTimeGetCurrent() - began < 0.5)",
            "a stored time's difference": "XCTAssertGreaterThan(panel.closedAt.timeIntervalSince(closed), 0.25)",
            "an elapsed name the code measured": "let now = Date()\n    let r = run(now)\n    XCTAssertLessThan(r.longestSlice.cpu, 1)",
            "a page script's clock": 'let d = try js("performance.now() - window.t")\n    XCTAssertLessThan(d, 50)',
            "a short deadline": "load(timeout: 0.5)",
            "a deadline in milliseconds": "load(timeout: .milliseconds(300))",
            "a deadline as a date": "load(timeout: Date().addingTimeInterval(5))",
            "a short grace": "stop(grace: 1)",
            "a short reply wait": "send(replyWait: 0.3)",
            "a measured difference to within a second": "let left = Date()\n"
                                                        "    XCTAssertEqual(due.timeIntervalSince(left), 180, accuracy: 1)",
        }
        for name, body in timed.items():
            with self.subTest(name):
                test = f"  func testIt() {{\n    {body}\n  }}\n"
                self.assertEqual(self.timing(test, listed=[]), ["DewCoreTests/ATests/testIt"])
                self.assertEqual(self.timing(test, listed=["ATests/testIt"]), [])
                self.assertEqual(self.timing("  // not timing: it only gets later\n" + test, listed=[]), [])

    def test_a_test_that_times_nothing_needs_no_line(self):
        untimed = {
            "a count": "let start = Date()\n    XCTAssertLessThan(rows.count, 5)",
            "a minute's bound on seconds": "let start = Date()\n    XCTAssertLessThan(Date().timeIntervalSince(start), 60)",
            "a day's bound": "XCTAssertLessThan(Date().timeIntervalSince(launched), 24 * 3600)",
            "a fixture's date": 'let e = Event(time: Date(), text: "x")\n    XCTAssertLessThan(e.text.count, 10)',
            "a long deadline": "load(timeout: 30)",
            "a long deadline multiplied": "load(timeout: 2 * 60)",
            "a deadline this can't read": "load(timeout: 2 * slack)",
            "a stored time to within a second": "let old = Date()\n    XCTAssertEqual(stored.timeIntervalSince1970, "
                                                "old.timeIntervalSince1970, accuracy: 1)",
            "a difference of set times": "XCTAssertEqual(end.timeIntervalSince(start), 3, accuracy: 0.001)",
            "the test's own wait": "wait(for: [done], timeout: 1)\n    await fulfillment(of: [done], timeout: 2)",
            "a helper of the test's": "until(timeout: 1) { done }",
            "a stamp, no clock": "XCTAssertEqual(stamp, 3)",
        }
        helper = "  func until(timeout: Double, _ ok: () -> Bool) {}\n"
        for name, body in untimed.items():
            with self.subTest(name):
                self.assertEqual(self.timing(helper + f"  func testIt() {{\n    {body}\n  }}\n", listed=[]), [])

    def test_a_helper_that_reads_a_clock_and_gives_a_time_counts(self):
        helper = "  static func clocks() -> Clocks {\n    Clocks(wall: CFAbsoluteTimeGetCurrent())\n  }\n"
        test = "  func testIt() {\n    let start = Self.clocks()\n    let spent = Self.clocks().since(start)\n" \
               "    XCTAssertLessThan(spent.total, 1)\n  }\n"
        self.assertEqual(self.timing(helper + test, listed=[]), ["DewCoreTests/ATests/testIt"])
        waits = "  func settle() {\n    let end = Date() + 1\n    while Date() < end {}\n  }\n"
        self.assertEqual(self.timing(waits + test.replace("Self.clocks()", "settle()"), listed=[]), [],
                         "a helper that only waits gives no time")

    def test_a_listed_id_names_a_test(self):
        test = "  func testIt() {\n    stop(grace: 1)\n  }\n"
        self.assertEqual(self.timing(test, listed=["ATests/testIt", "ATests/testGone", "ATests/testIt"]),
                         ["Tests/timing-tests.txt:3: DewCoreTests/ATests/testGone names no test under Tests/DewCoreTests: "
                          "take it off, or correct it to Target/Class/testName (rule 27)",
                          "Tests/timing-tests.txt:4: DewCoreTests/ATests/testIt is listed twice (rule 27)"])
        marked = "  // not timing: it only gets later\n" + test
        self.assertEqual(self.timing(marked, listed=["ATests/testIt"]), ["DewCoreTests/ATests/testIt"],
                         "listed and marked not timing: one or the other")
        self.assertEqual(self.timing("  // not timing:\n" + test, listed=[]), ["DewCoreTests/ATests/testIt"],
                         "a mark says why")
        os.remove(os.path.join(self.root, "Tests/timing-tests.txt"))
        self.assertTrue(self.timing(test)[0].startswith("Tests/timing-tests.txt is missing"))

    def test_a_list_reads_as_the_test_run_reads_it(self):
        test = "  func testIt() {\n    stop(grace: 1)\n  }\n"
        self.write("Tests/timing-tests.txt", "DewCoreTests/ATests/testIt()  # its stop\n  # a note\n")
        self.assertEqual(self.timing(test), [], "a trailing () and a comment after the id")

    def test_an_objective_c_test_is_listed_by_hand(self):
        self.write("Tests/DewEngineTests/PumpTests.mm", "@interface PumpTests : XCTestCase\n@end\n\n"
                   "@implementation PumpTests\n\n- (void)testItFires {\n  XCTAssertLessThan(late, 25);\n}\n\n"
                   "// not timing: it counts\n- (void)testItCounts {\n}\n\n- (void)helper {\n}\n@end\n")
        self.assertEqual(self.timing("", listed=[]), [], "not scanned")
        self.write("Tests/timing-tests.txt", "DewEngineTests/PumpTests/testItFires\nDewEngineTests/PumpTests/testGone\n"
                   "DewEngineTests/PumpTests/helper\nDewEngineTests/PumpTests/testItCounts\n")
        self.assertEqual(self.timing(""), [
            "Tests/timing-tests.txt:2: DewEngineTests/PumpTests/testGone names no test under Tests/DewCoreTests, "
            "Tests/DewEngineTests: take it off, or correct it to Target/Class/testName (rule 27)",
            "Tests/timing-tests.txt:3: DewEngineTests/PumpTests/helper names no test under Tests/DewCoreTests, "
            "Tests/DewEngineTests: take it off, or correct it to Target/Class/testName (rule 27)",
            "Tests/DewEngineTests/PumpTests.mm:11: DewEngineTests/PumpTests/testItCounts is in Tests/timing-tests.txt and "
            "says `// not timing:`: one or the other (rule 27)"])

    def test_a_dotted_extension_names_its_class(self):
        self.write("Tests/DewCoreTests/CTests.swift", "extension DewCoreTests.ATests {\n  func testThere() {\n"
                   "    stop(grace: 1)\n  }\n}\n")
        self.assertEqual(self.timing("", listed=[]), ["DewCoreTests/ATests/testThere"])

    def test_each_repository_has_its_own_list(self):
        public = "  func testPublic() {\n    stop(grace: 1)\n  }\n"
        private = "  func testPrivate() {\n    stop(grace: 1)\n  }\n"
        self.assertEqual(self.timing(public, ["ATests/testPublic"], private, ["ATests/testPrivate"]), [])
        self.assertEqual(self.timing(public, ["ATests/testPublic", "ATests/testPrivate"], private, []),
                         ["Tests/timing-tests.txt:3: DewCoreTests/ATests/testPrivate names no test under Tests/DewCoreTests: "
                          "take it off, or correct it to Target/Class/testName (rule 27)", "DewCoreTests/ATests/testPrivate"],
                         "public's list never names a private test")

    # 18 and 20. Files outside Private/ name nothing only Private/ declares, and point into Private/ only at its hooks.

    def check(self):
        spec = importlib.util.spec_from_file_location("dew_public_private", SCRIPT.parent / "check-public-private.py")
        check = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(check)
        self.assertEqual(len(lint.private_names(self.root)),
                         len(check.findings(self.root)) + len(check.pointer_findings(self.root)), "lint runs the check")
        return check

    def private_names(self):
        return [(rel, line, name) for rel, line, name, _ in self.check().findings(self.root)]

    def test_a_public_file_naming_a_private_type_fails(self):
        self.write("Private/Sources/DewApp/Chat.swift", "final class ChatPanel {}\nfunc askModel() {}\n")
        # The private repository's other Swift (its own app, experiments) isn't what the public build links.
        self.write("Private/ios/App/Phone.swift", "final class PhoneOnly {}\n")
        self.write("Private/experiments/Try.swift", "func tryIt() {}\n")
        self.write("Sources/DewApp/Home.swift", "// ChatPanel draws here\nlet a = ChatPanel()\nlet b = \"askModel\"\naskModel()\n"
                   "let c = PhoneOnly()\ntryIt()\n")
        self.assertEqual(self.private_names(), [("Sources/DewApp/Home.swift", 2, "ChatPanel"), ("Sources/DewApp/Home.swift", 4, "askModel")])

    def test_a_name_public_code_declares_too_or_a_tree_without_private_passes(self):
        self.write("Sources/DewApp/Home.swift", "enum Kind {\n  case wrapped\n}\nlet k = Kind.wrapped\n")
        self.assertEqual(self.private_names(), [], "no Private/")
        self.write("Private/Tests/Helpers.swift", "func wrapped() {}\n")
        self.assertEqual(self.private_names(), [], "an enum case of the same name")

    # Every hook point the build uses, as public files name them.
    HOOKS = ["Private/", "Private/Sources", "Private/Sources/DewCore", "Private/Sources/DewApp/",
             "Private/Sources/DewApp/Testing", "Private/Sources/DewApp/App/DewAppPrivateExtras+<Area>.swift",
             "Private/Sources/DewCLI", "Private/Sources/DewShared", "Private/Sources/DewCore/DesignSystem/Resources/Fonts/BrandDisplay.ttf",
             "Private/Tests", "Private/Tests/DewCoreTests", "Private/Tests/Fixtures", "Private/Config/",
             "Private/Config/Server.xcconfig", "Private/Helpers", "Private/Helpers/PasswordsExport/prebuilt/PasswordsExport.app",
             "Private/scripts/", "Private/scripts/lint-known.txt", "Private/scripts/unit_test_paths.py",
             "Private/scripts/check-passwords-helper.sh", "Private/scripts/embed-parts.sh", "Private/scripts/dev-app-production-hosts",
             "Private/scripts/dev-app-server.zsh", "Private/scripts/mock-dew",
             "Private/scripts/mock-dew/billing.mjs", "Private/scripts/mock-dew/areas.mjs", "Private/server", "Private/server/.env.local",
             "Private/server/convex/live.ts", "Private/private.mk", "Private/ios", "Private/gate/internal-docs.txt",
             "Private/.git"]  # whether Private/ is a checkout of its own (unit-tests-for-change.py)

    def pointers(self):
        return [(rel, line, what) for rel, line, what in self.check().pointer_findings(self.root)]

    def test_a_public_file_points_into_private_only_at_a_hook(self):
        import subprocess
        subprocess.run(["git", "init", "-q", self.root], check=True)
        self.write("docs/hooks.md", "".join(f"- `{hook}`, and {hook}.\n" for hook in self.HOOKS) +
                   '#include? "../Private/Config/Server.xcconfig"\n'
                   'new URL(`../../Private/scripts/mock-dew/${file}`, import.meta.url)\n')
        self.write("Makefile", "-include Private/private.mk\n")
        subprocess.run(["git", "-C", self.root, "add", "-A"], check=True)
        self.assertEqual(self.pointers(), [], "every hook point passes")
        # Past a hook by a folder, a file, or a dot and a suffix; and the same from `../`.
        refused = ["Private/Sources/DewApp/DewAgent/Chat/X.swift", "Private/scripts/mock-dew/other.mjs",
                   "Private/Config/Secrets.xcconfig", "Private/Tests/DewCoreTests/ChatTests.swift",
                   "Private/.env.production", "Private/.git/config", "Private/server.secret.md",
                   "../Private/Sources/DewApp/Chat/X.swift"]
        self.write("Sources/DewApp/Home.swift", "".join(f"// see {path}\n" for path in refused))
        subprocess.run(["git", "-C", self.root, "add", "Sources"], check=True)
        # A new file counts before it's added; Private/'s own files, the checker's tests and ignored files don't. The
        # internal docs are the ones listed in the optional private file.
        self.write("Private/gate/internal-docs.txt", "# its docs\ndocs/[\\w-]*-notes\\.md\n\\bLOG\\.md\ndocs/diary/\n")
        self.write("scripts/new.sh", "# docs/sync-notes.md, LOG.md and docs/diary/today.md say why\n")
        self.write("Private/docs/notes.md", "Private/Sources/DewApp/DewAgent/Chat/X.swift\n")
        self.write("scripts/tests/test_x.py", "# Private/Sources/DewApp/DewAgent/Chat/X.swift\n")
        self.write(".gitignore", "/scratch/\n")
        self.write("scratch/note.md", "LOG.md\n")
        self.assertEqual(self.pointers(), [("Sources/DewApp/Home.swift", i + 1, path.removeprefix("../"))
                                           for i, path in enumerate(refused)] + [
            ("scripts/new.sh", 1, "docs/sync-notes.md"), ("scripts/new.sh", 1, "LOG.md"),
            ("scripts/new.sh", 1, "docs/diary/")])
        self.assertTrue(any("rule 20" in p for p in lint.private_names(self.root)))
        # A checkout that tracks Private/ itself isn't read.
        subprocess.run(["git", "-C", self.root, "add", "Private"], check=True)
        self.assertEqual(self.pointers(), [])
        with tempfile.TemporaryDirectory() as elsewhere:
            self.assertEqual(self.check().pointer_findings(elsewhere), [], "not a checkout: nothing to read")

if __name__ == "__main__":
    unittest.main()
