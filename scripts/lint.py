#!/usr/bin/env python3
"""`make lint`: the rules that need the source text alone, checked on Linux or the Mac with no build.

1. No system tooltips. Every tooltip in the app is Dew's own, in its current design: no source file brings back
   macOS's `.help` tooltip or an AppKit `toolTip`. The menu bar item keeps macOS's (AgentStatusItem.swift: it sits in
   the system's menu bar, beside every other app's). Use Dew's own tooltip. Was
   DewToolTipSourceTests.testNoSystemTooltipsInTheSources.
2. Every pointer handler says which action it is: a click, drag, drop, swipe, scroll, hover or menu handler in Sources
   carries `// Pointer action: <id>` (an action in DewPointerActions.all) or `// Pointer action: none — why`, on its
   line or in the comment lines right above it. Was the `unmarked == []` assertion of
   DewPointerActionsTests.testEveryPointerHandlerSaysWhichActionItIs, whose `scan()` this ports rule for rule; that a
   mark names a real action, and that every action is marked somewhere, stay in that test (they need the compiled list).
3. No `.dewPlain` on a button-style Menu. A `.menuStyle(.button)` Menu takes only a `ButtonStyle`; `.dewPlain` is a
   primitive one, so the Menu keeps its default bezel (the workspace settings' + tile got one back in a `.plain` →
   `.dewPlain` sweep). Such a Menu uses `.plain` and `.dewPointerStyle(.link)`. Checked across the Menu's modifier
   chain: the lines next to `.menuStyle(.button)` that start with `.` or `//`.
4. Dew's keyboard-taking panels take the keyboard in one place each. A popover (`DewPopover`), Quick Search and the
   folder peek are non-activating panels: made key while Dew is behind another app, they take the Mac's keyboard without
   bringing Dew forward, so they take it only as `PanelKeyboard` decides. In a file that shows one of them, every
   `makeKey()`, `makeKeyAndOrderFront(` or `makeKeyWindow()` carries `// Key: <why>` on its line or in the comment lines
   right above it: `// Key: PanelKeyboard decided` at those panels' own show (DewPopover.swift, QuickSearch.swift,
   FolderPeekPanel.swift, nowhere else), or why the window it makes key isn't one of them (a regular window, one that
   has the keyboard already).

5. The test harness's launch switches are read only through `TestLaunch` (Sources/DewCore/Launch/TestLaunch.swift),
   which a build without the harness turns into constants. Outside Sources/DewApp/Testing and that file, no code has a
   `"--e2e…"`, `"--ui-…"`, `"selftest-…"` or `"perf-…"` string, no line reading the process's arguments
   (`ProcessInfo.processInfo.arguments`, `CommandLine.arguments`) has a string starting e2e, ui-, selftest or perf, and
   none reads one dashless the way `LaunchOptions.parse` hands it on: a `case "e2e…"` / `case "ui-…"`, or
   `passthroughSwitches["e2e…"]` / `["ui-…"]` / `.keys.contains("ui-…")`.
6. No harness file sits deeper than `Sources/DewApp/Testing/*/*`: Release leaves out
   exactly those two levels (project.yml's `DEW_HARNESS_EXCLUDES_Release`; Xcode's `*` stops at `/`), so a deeper file
   would ship.
7. The DRM routing table (Sources/DewCore/Engine/WebKitRouting/DRMRouteList.swift) is what docs/drm/drm-sites.json
   compiles to (`scripts/generate-drm-routes.py --check`: the list's lint and generator, docs/drm/README.md). Checked
   for the checkout's own root only.
8. No SwiftUI. Dew's UI is AppKit (docs/app-ui.md): no Swift file under Sources/ or Tests/ imports SwiftUI,
   SwiftUICore or Charts (Swift Charts is SwiftUI), in any form: attributes (`@_exported`, `@preconcurrency`,
   `@_spi(…)`), an access level (`public import`), `import struct SwiftUI.X`, or after a `;`. The iOS app has its own UI and isn't read. The built app's side is
   scripts/check-no-swiftui.sh, which `make build` runs: no binary links or imports from SwiftUI.
9. Retired: the SF Symbol outline tables' name check went with the tables (the app draws AppKit's own symbols).
10. No harness function body declares a type (`struct`, `enum`, `class`, `actor`) under Sources/DewApp/Testing or
   Sources/DewApp/Testing: it goes at file scope, `private`. Every build type-checks the app module's declarations
   (Swift's emit-module job), and that job skips function bodies only when they declare no type, so one local
   `final class Flag` kept a whole 3,000-line suite function, closures and all, in every build. Hoisting the suites'
   102 local types took a one-line edit's emit-module, in the app, from 50–110 s to 19–38 s (a test Mac,
   2026-11-26, the range moving with the host's load). A type nested in a type or an extension is fine. Text inside
   `\"\"\"` strings (the suites' JavaScript) and `/* */` comments isn't code.
11. Every harness file (Sources/DewApp/Testing) sees the app through
   `#if DEW_HARNESS_BUNDLE` / `@testable import Dew` / `#endif`, above its other imports: Debug compiles the harness
   as a module of its own (project.yml's DewHarness), and ReleaseE2E into the app, where the import can't be.
12. The right panel opens and closes outside an animated transaction. No write that opens or closes it
   (`rightPanel.showing =`, `.toggleShowing()`, `.toggleSideView(`, `.showExtensionSidePanel(`,
   `.hideExtensionSidePanel(`, `toggleSplitScreen()`) sits in a `withAppAnimation`, `withAnimation` or
   `withAnimationWrapper` block: on macOS 26 a hosting view in the window that watches the panel's state made SwiftUI
   flush the root's waiting update inside the change, and the root missed it (⌘→ every half second left the window
   open). The root's own animation for the panel's width moves it. Tests are skipped.
13. The shortcut style is Modern or Classic, never Traditional, its old name, anywhere in the app. No .swift, .json
   or .md under Sources says "traditional", in any case, code and comments alike, but where it means something else
   (the language "Chinese (Traditional)") or keeps the old name on purpose: a line saying `Old name:` (or a .swift
   line under comment lines that do), such as the style's saved value and the words search still finds it by, and a
   Help page's or guide's `keywords` line.
14. No label ends in "…". A button, menu item, picker choice,
    command, toast action, field placeholder or tooltip whose title is a string literal doesn't end in "…" or "...":
    `Button("Export")`, not `Button("Export…")`. A status line that means "in progress" ("Downloading…") is not a label:
    it goes through `Text`, a toast's title or a ternary (`sending ? "Sending…" : "Send"`), which this rule doesn't read.
    Two kinds keep it: words the person finishes, a question's start ("How do I…"), and a list that goes on
    ("Search by website, username, label…").

15. Every clear-glass site is listed with its reason: a setting of `overDesktop` / `maxGlassOverDesktop` /
   `overFrostedUnderlay` that isn't a literal `false` (an assignment over several lines too, an argument), and a `.clear`
   kind made outside the glass's own choice. The lists (CLEAR_OVER_THE_FRAME and the rest, below) hold the file, the
   type the site sits in and how many sites that type has, so a new site, even in a listed file, is a choice made there;
   a site over Dew's own content lays a `MaxGlassFrameUnderlay` under itself. Comments and strings aren't sites. Was
   MaxGlassClearGlassListTests, whose scanner this ports rule for rule. The lists are this checkout's, so checked
   for its own root only.
16. Every animation length goes through `Motion` (`AnimationPolicy`, a `Motion` helper) or says why it plays as designed
   (`// motion: <why>` on its line or the one above), and the first-launch intro's files take nothing from `Motion`. Was
   the two source scans of MotionCoverageTests (its intro-timing test stays there).
17. No licensed font outside Private/. The brand font is licensed and stays out of the repository's own files:
   outside Private/ (which Dew's own builds bundle it from) and site/, `git ls-files` lists no font file
   (.ttf, .otf, .ttc, .woff, .woff2, in any case) but the openly licensed ones in OPEN_FONTS.
18. Files outside Private/ name nothing that only Private/ declares (docs/public-repo.md): no Swift file under
   Sources/ or Tests/ names a type or top-level function declared only in Private/ (scripts/check-public-private.py). A
   checkout without the optional Private/ folder passes. Members of private extensions are left to
   `make build PUBLIC=1`.
19. The renderer helper's page-language sample is the app's: `kLangSampleScript` (Sources/Helper/helper_app.mm) is
   `PageLanguageSample.script` (Sources/DewCore/Engine/PageLanguageSample.swift) character for character, so the
   translator reads the same sample whether the helper or the DevTools fallback runs it.
20. Files outside Private/ point into it only at its hooks (docs/public-repo.md): in a checkout whose Private/ is its
   own checkout (or a checkout without the optional Private/ folder), no text file git lists, new ones too, names a
   Private/ path past a hook point (check-public-private.py's PRIVATE_POINTS: the folders the build adds, the server
   settings, the optional scripts, helpers and fixtures) or an internal doc listed in the optional private file. A
   checkout that tracks Private/ passes.
21. Every set of live-sync records a migration applies again (`applyLearnedRecords(db, keys: …)` in
   Sources/DewCore/Persistence/AppDatabase.swift) is in `AppDatabase.learnedRecordSets`, in the same order: a set left
   off is never applied again after an older build ran on the data (LiveSyncLedger.applyLearnedAgain), with nothing to
   say so. Checked on the file itself, wherever it is (a root without it has nothing to check).
22. American spelling everywhere in Swift: no name, comment or string literal under Sources/ (the harness too) or
   Tests/, and no Help page line but its `keywords:`, holds a British spelling ("colour", "cancelled", "centre",
   "grey", "licence", "catalogue", "organise"…: SPELLINGS). Names keep Apple's "cancelled" (`Task.isCancelled`,
   `URLError.cancelled`), and a name in backticks in a comment is read as one. A literal that also holds the American
   form passes (search words that list both), and so do outside names as their owners write them (SPELLING_NAMES: the
   Open Government Licence). A stored key, wire value, outside file name or E2E capture name that must stay says why
   with `// lint: spelling-ok <why>` on its line or in the comment lines right above it.
23. No `Float16` outside Half.swift and HalfTests (FLOAT16_ALLOWED): Swift doesn't have it on Intel Macs, so another
   Swift file under Sources/ or Tests/ that names it doesn't build there. Use `Half` (Sources/DewCore/DesignSystem/
   Half.swift): `Float16` on Apple silicon, behind `#if arch(arm64)`, and the software `SoftHalf` on Intel Macs, bit for
   bit the same. HalfTests compares the two on Apple silicon only.
24. No code for Apple silicon alone: an `#if arch(arm64)` or `#if !arch(x86_64)` (or `#elseif`) in a Swift file under
   Sources/ has an `#else`, or an `arch(x86_64)` branch, in its chain, so the Intel build has its own code there rather
   than none. `#if !arch(arm64)` is fine.
25. Every accessibility element the app makes answers enabled. A plain `NSAccessibilityElement` answers AXEnabled false
   unless told, and VoiceOver reads it "dimmed" (a drawn view that answers nothing has no AXEnabled at all, which it
   reads as nothing). An `NSAccessibilityElement()` or `NSAccessibilityElement.element(…)` is kept in a name that calls
   `<name>.setAccessibilityEnabled(` in the same block, and a subclass overrides `isAccessibilityEnabled()` or calls
   `setAccessibilityEnabled(` in its body, as ViewRectElement does. The harness is skipped.

26. Colors come from the design system (design rules C7, C9, C16 to C18): outside Sources/DewCore/DesignSystem/ and the
   harness, no Swift line names macOS's label colors (`labelColor`, `secondaryLabelColor`, `tertiaryLabelColor`,
   `quaternaryLabelColor`), its system colors (`systemRed` …, `controlAccentColor`, `controlBackgroundColor`,
   `windowBackgroundColor`, `textBackgroundColor`, `accentColor`) or a raw color literal (`hexLiteral:`, `NSColor(hex:`,
   an `NSColor(` / `Color(` / `CGColor(` made from numbers), and fades none of the system's colors by hand (a text or
   background level, a line, white or black, a role's or the accent's color `.opacity(` / `.withAlphaComponent(`): a
   view takes the token for what each thing is (design rule C18's map), a recipe's white or black
   (`raisedWhite`, `keycapTop`, `scrim`, `shadowBlack` …), a tint step (`.tint(.soft)`). Any `.opacity(` /
   `.withAlphaComponent(` on a color is a hand-set fade, but the codified ones (the frame glass's fill, the recipes',
   the lines', the top bar's band: COLOR_FADE_CODIFIED), and any color made from components (`NSColor(srgbRed:` …) is
   a raw one. A place that must keep one (an engine-facing color, a picture's own pixels, a mask's coverage)
   says why with `// color: <why>` on its line or in the comment lines right above it.
27. Every unit test that times something is in its repository's timing list, `timing-tests.txt` at the root of its
   tests (Tests/, and Private/Tests for the tests there), so a test run can give those tests a quiet pass of their own
   instead of running them beside other work that slows them. A test times something when it
   - asserts a bound on a time it measured: an ordering assert (`XCTAssertLessThan` and the like, or `XCTAssert` with
     `<` or `>`) on a clock read (`Date()`, `ContinuousClock.now`, `DispatchTime.now()`, `performance.now()` in a page
     script and the like), a value made from one in the test, a helper in the test files that reads one and returns a
     time, a `.timeIntervalSince(` difference, a `Duration`, or an elapsed-time name (`elapsed`, `took`, `delay`, `cpu`,
     `wall`, `p95` …) in a test that reads a clock; a bound of 60 s or more on seconds no slow Mac reaches and doesn't
     count; or
   - asserts a measured difference to within a set accuracy (`XCTAssertEqual(… .timeIntervalSince(…), …, accuracy:)`)
     in a test that reads a clock; or
   - gives the code it tests a deadline of 5 s or less: a `timeout:`, `deadline:`, `grace:` or `…Wait:` argument
     (`probeTimeout:`, `replyWait:` and the like too) of seconds, `.seconds(…)`, `.milliseconds(…)` or
     `Date().addingTimeInterval(…)`, passed to code outside the test files (the test's own waits, `wait(for:)`,
     `fulfillment(of:)`, `asyncAfter` and helpers declared only in the tests, don't count).
   It reads Swift only, and only what a test's own body passes: the Objective-C tests (Tests/DewEngineTests) and a
   test whose helper hands the code a short deadline are listed by hand. A test this reads wrongly says why with
   `// not timing: <why>` on its `func` line or in the comment lines right above it. Each list is one
   `Target/Class/testName` a line, as `xcodebuild -only-testing:` takes them, read as a test run reads it (`#` starts a
   comment anywhere on a line, a trailing `()` is dropped): an id that names no test, Swift or Objective-C, fails, and
   so does a listed test marked not timing.
28. No file found through `#filePath`: under Sources/ and Tests/ (Private/'s too), `#filePath` is only an assertion
   helper's `file:` (`file: StaticString = #filePath`, or passed on as `file: #filePath`), and no path is made from
   such a `file` (`fileURLWithPath: "\\(file)"`, `URL(filePath: "\\(file)")`, `file.description`). Anything else
   compiles the checkout's path into the build, so a build tree moved to another folder can't reuse its compiled
   objects, and with Xcode's prefix mapping on the path is a placeholder no file is at. Tests find the checkout at run
   time: `TestCheckout` (Tests/DewCoreTests) in the unit tests, `E2ECheckout` (Sources/DewApp/Testing/Core) in the
   harness.
29. Input through the window server goes through `E2ERealInput` (Sources/DewApp/Testing/Core/E2ERealInput.swift): no
   other Swift file under Sources/ or Tests/ posts a `CGEvent` (`post(tap:`, with or without a dot or a space, `tap:`
   on the next line too; `postToPid`, `postToPSN`, `tapPostEvent`), warps the cursor (`CGWarpMouseCursorPosition`,
   `CGDisplayMoveCursorToPoint`) or ties it back to the mouse (`CGAssociateMouseAndMouseCursorPosition`), called or
   named as a function value. That input
   moves the Mac's one pointer and keyboard state, shared with whoever else uses the Mac; `E2ERealInput` posts none of it
   in a background run and fails the test that tried, so a background run can share the Mac with a person, a
   foreground run and other background runs. Code, not comments.
30. A test's own settings suite is named by `TestDefaults.name("label-")` (Tests/DewCoreTests/TestDefaults.swift), a
   file in a temp folder, never by a literal with a UUID in it (`UserDefaults(suiteName: "label-\\(UUID())")`, or a
   name kept in a variable the file passes as `suiteName:` or `forName:`), and is emptied with `TestDefaults.clear`,
   never `removePersistentDomain(forName:)`, which leaves a suite named by a path as it was. The settings service keeps
   a file in `~/Library/Preferences` for every suite with a plain name, and removing the domain leaves it there empty,
   so each unit run leaves thousands behind for good, and a Mac that runs the tests daily piles up hundreds of
   thousands. Tests/ and Private/Tests/, code, not comments.

All read every `.swift` under Sources/. The run fails when it reads 100 files or fewer, or finds 50 marks or fewer (the
tests' floors), so a wrong root can't pass by reading nothing.

scripts/lint-known.txt lists findings main has on purpose until their own fix lands: they print as "known" and don't
fail the run. An entry is the finding's path and its code line, so it follows the line if the file moves around it.
One entry per finding: list a repeated line once per copy. Rules 15 and 16 can't be listed there: their own lists
here are the only way out. Findings in Private/'s own files go in Private/scripts/lint-known.txt, read the same way
when the checkout has it.

Run: python3 scripts/lint.py [--root <checkout>]   (exit 0 clean, 1 findings, 2 usage)
Tests: python3 -m unittest discover -s scripts/tests
"""
import argparse
import collections
import functools
import os
import re
import subprocess
import sys
import unicodedata

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KNOWN = "scripts/lint-known.txt"
PRIVATE_KNOWN = "Private/scripts/lint-known.txt"

# Swift's `.whitespaces`: tabs and the Unicode space separators, not newlines or carriage returns.
WHITESPACES = "\t" + "".join(c for c in map(chr, range(0x3000 + 1)) if unicodedata.category(c) == "Zs")

MIN_FILES = 100  # more than this many .swift files, as testNoSystemTooltipsInTheSources had it
MIN_MARKS = 50   # more than this many marks, as testEveryPointerHandlerSaysWhichActionItIs has it

# 1. Tooltips.
TOOLTIP_NEEDLES = (".help(", ".toolTip =", ".toolTip=", "addToolTip(")
TOOLTIP_ALLOWED_FILES = ("AgentStatusItem.swift",)  # the menu bar item

# 2. Pointer actions: DewPointerActionsTests's `skipped`, `handler` and `mark`, verbatim.
# Where the person isn't: tests, dev tools, the input `dew ui` and E2E send, the mock engine.
SKIPPED = re.compile(r"/(Testing|DevTools|E2E)/|E2EVirtualPointer|WindowInput\.swift|MockBrowserEngine|HarnessSupport|SelfTest")
HANDLER = re.compile("|".join([
    r"\.contextMenu( \{|\()", r"override func menu\(for", r"contextMenuProviders\[[^\]]*\] =",
    r"TapGesture\(count: [2-9]", r"clickCount (>=|==|>) [12]", r"DragGesture\(", r"\.onDrop\(", r"\.onDrag( \{|\()",
    r"\.draggable\(", r"\.dropDestination\(", r"beginDraggingSession", r"registerForDraggedTypes", r"func performDragOperation",
    r"NS(Click|Pan|Press|Magnification|Rotation)GestureRecognizer\(",
    r"override func (scrollWheel|rightMouseDown|otherMouseDown|mouseDown|mouseDragged|mouseUp|otherMouseUp|mouseEntered|mouseMoved|mouseExited|swipe|magnify|rotate|pressureChange)\(with",
    r"NSTrackingArea\(", r"\.onHover( \{|\(perform)", r"\.onContinuousHover",
    r"add(Local|Global)MonitorForEvents\(matching: (?!(\.keyDown|\.keyUp|\.flagsChanged|\[\.flagsChanged\])[,)])",
    r"trackSwipeEvent\(", r"currentEvent\??\.modifierFlags", r"linkClickModifiers\(\)", r"onLongPressGesture",
    r"LinkClickModifiers\.shared\.current", r"override func sendEvent\(",
]))
MARK = "// Pointer action: "

# 3. Button-style menus.
BUTTON_MENU = ".menuStyle(.button)"
PRIMITIVE_PLAIN = ".buttonStyle(.dewPlain)"
NONE_WITHOUT_REASON = "none without a reason"


# 4. Keyboard-taking panels.
PANEL_NEEDLES = ("DewPopover", "dewPopover(", "QuickSearchPanel", "QuickSearchNSPanel", "FolderPeekWindow")
MAKE_KEY = re.compile(r"\bmakeKey(\(\)|AndOrderFront\(|Window\(\))")
KEY_MARK = "// Key: "
KEY_DECIDED = "PanelKeyboard decided"
KEY_DECIDED_FILES = ("DewApp/Window/QuickSearch.swift", "DewApp/UI/DewPopover.swift",
                     "DewApp/Sidebar/FolderPeekPanel.swift")


def code_of(line):
    """The line without its `//` comment: a `//` inside a string literal (a URL) is code."""
    quoted, i = False, 0
    while i < len(line):
        c = line[i]
        if quoted and c == "\\":
            i += 2
            continue
        if c == '"':
            quoted = not quoted
        elif not quoted and line.startswith("//", i):
            return line[:i]
        i += 1
    return line


# 5. Test switches.
TEST_SWITCH = re.compile(r'"(--e2e|--ui-|selftest-|perf-)')
ARGUMENT_READ = re.compile(r"ProcessInfo\.processInfo\.arguments|CommandLine\.arguments")
ARGUMENT_TEST = re.compile(r'"(--)?(e2e|ui-|selftest|perf)')
# The parser's switch names come without the `--`.
DASHLESS_SWITCH = re.compile(r'(\bcase\b[^:]*?|passthroughSwitches(\.keys\.contains\(|\[)\s*)"(e2e|ui-)')
SWITCH_ALLOWED = re.compile(r"^DewApp/Testing/|^DewCore/Launch/TestLaunch\.swift$")
# 6. Harness depth: Release leaves out `Testing/*` and `Testing/*/*` of both harness folders (project.yml), nothing deeper.
HARNESS_ROOT = "DewApp/Testing/"
PRIVATE_SOURCES = "Private/Sources"
HARNESS_ROOTS = (HARNESS_ROOT,)
# 8. No SwiftUI: an import of SwiftUI, SwiftUICore or Charts, whole module or one symbol (`import struct SwiftUI.Color`),
# with or without attributes. Read in Sources/ and Tests/; the iOS app is its own UI.
# An import statement at a line's start or after a `;`: any attributes (`@preconcurrency`, `@_spi(A, B)`), an access
# level (`public import`, Swift 6), a kind (`import struct SwiftUI.Color`), then the module, ended by `.`, space, `;` or
# the line's end.
SWIFTUI_IMPORT = re.compile(r"(?:^|;)\s*(?:@\w+(?:\([^)]*\))?\s*)*(?:(?:public|package|internal|fileprivate|private|open)\s+)?"
                            r"import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?"
                            r"(?:SwiftUI|SwiftUICore|Charts)(?:[.\s;]|$)")
TESTS_DIR = "Tests"
# 23. No Float16 (not on Intel Macs): code, not comments.
FLOAT16 = re.compile(r"\bFloat16\b")
FLOAT16_ALLOWED = (
    "DewCore/DesignSystem/Half.swift",  # Half is Float16 on arm64
    "../Tests/DewCoreTests/DesignSystem/HalfTests.swift",  # SoftHalf against Float16, on arm64 only
)
HARNESS_DEPTH = 2
# 10. Local types in the harness: a type declaration, and a declaration that opens a type's scope (members inside it
# aren't in a body). `class var`, `class func`, `class override func` and the like are members, not types.
NOT_A_TYPE = r"(?!(?:var|let|func|subscript|init|override|required|convenience|final|dynamic|nonisolated)\b)"
DECL_PREFIX = r"(?:@[\w.]+(?:\([^)]*\))?\s+)*(?:(?:public|internal|private|fileprivate|package|final|open|indirect|nonisolated|static)\s+)*"
LOCAL_TYPE = re.compile(r"^\s*" + DECL_PREFIX + r"(struct|enum|class|actor)\s+" + NOT_A_TYPE + r"([A-Z_]\w*)")
TYPE_SCOPE = re.compile(r"^\s*" + DECL_PREFIX + r"(struct|enum|class|actor|extension|protocol)\s+" + NOT_A_TYPE + r"[\w.]")


def indent_of(line):
    return len(line) - len(line.lstrip(" "))


def harness_local_types(rel, lines):
    """Types declared inside a function, closure or accessor body in a harness file: (rel, line, code, why)."""
    if not any(rel.startswith(r) for r in HARNESS_ROOTS):
        return []
    found = []
    scopes = []  # (indent, opens a type's scope) of the code lines still open above
    in_string = in_comment = False
    for i, line in enumerate(lines):
        if in_string:
            in_string = line.count('"""') % 2 == 0
            continue
        if in_comment:
            in_comment = "*/" not in line
            continue
        code = line.strip(WHITESPACES)
        if code.startswith("/*"):
            in_comment = "*/" not in code[2:]
            continue
        # Compiler directives (`#if`, `#endif`); a raw string's `#"""` is code, and opens the string below.
        if not code or code.startswith("//") or re.match(r"#[A-Za-z]", code):
            continue
        ind = indent_of(line)
        while scopes and scopes[-1][0] >= ind:
            scopes.pop()
        m = LOCAL_TYPE.match(line)
        if m and scopes and not scopes[-1][1]:
            found.append((rel, i + 1, code, f"a type declared inside a function body (`{m.group(2)}`): put it at file "
                          "scope as `private`. Swift's emit-module skips a body only when it declares no type, so this "
                          "body is type-checked in every build"))
        scopes.append((ind, bool(TYPE_SCOPE.match(line))))
        if code_of(line).count('"""') % 2 == 1:
            in_string = True
    return found

# 13. The shortcut style's old name.
OLD_STYLE_NAME = re.compile(r"traditional", re.IGNORECASE)
OLD_STYLE_OTHER = re.compile(r"Chinese \(Traditional\)|chinese traditional")  # the language and its search words
OLD_NAME_MARK = "Old name:"
OLD_NAME_KEYWORDS = re.compile(r'^\s*("keywords"\s*:|keywords:)')  # a guide's or Help page's search words
OLD_NAME_TEXT_FILES = (".json", ".md")


def old_style_name(rel, lines):
    """Lines that say "Traditional" for the shortcut style (rule 13)."""
    swift = rel.endswith(".swift")
    found = []
    for i, line in enumerate(lines):
        if not OLD_STYLE_NAME.search(OLD_STYLE_OTHER.sub("", line)) or OLD_NAME_MARK in line:
            continue
        if not swift and OLD_NAME_KEYWORDS.match(line):
            continue
        if swift:
            above = i - 1
            while above >= 0 and lines[above].strip(WHITESPACES).startswith("//"):
                if OLD_NAME_MARK in lines[above]:
                    break
                above -= 1
            if above >= 0 and OLD_NAME_MARK in lines[above]:
                continue
        found.append((rel, i + 1, line.strip(WHITESPACES), "the shortcut style is Classic now, not Traditional: say "
                      "Classic (`ShortcutMappingMode.classic`), or mark a line that keeps the old name on purpose with "
                      f"`{OLD_NAME_MARK} why`"))
    return found


def text_files(sources):
    """Every .json and .md file under `sources` (Help pages, guides), as paths from it."""
    out = []
    for folder, dirs, files in os.walk(sources):
        dirs.sort()
        out += [os.path.relpath(os.path.join(folder, name), sources).replace(os.sep, "/")
                for name in sorted(files) if name.endswith(OLD_NAME_TEXT_FILES)]
    return out


# 11. The harness's view of the app.
HARNESS_IMPORT = ["#if DEW_HARNESS_BUNDLE", "@testable import Dew", "#endif"]
OTHER_IMPORT = re.compile(r"^\s*(?:@[\w()]+\s+)*import\s")

def harness_import(rel, lines):
    """A harness file without the guarded `@testable import Dew` above its other imports."""
    if not any(rel.startswith(r) for r in HARNESS_ROOTS):
        return []
    first = next((i for i, line in enumerate(lines) if OTHER_IMPORT.match(line) and line.strip() != HARNESS_IMPORT[1]), len(lines))
    head = [line.strip() for line in lines[:first]]
    if any(head[i:i + 3] == HARNESS_IMPORT for i in range(len(head))):
        return []
    return [(rel, first + 1 if first < len(lines) else 1, lines[first].strip() if first < len(lines) else rel,
             "a harness file sees the app through `#if DEW_HARNESS_BUNDLE` / `@testable import Dew` / `#endif`, above "
             "its other imports: Debug compiles the harness as a module of its own (DewHarness)")]

# 14. Labels: a literal right after one of these is the control's own title.
LABEL_START = re.compile("|".join([
    r'\b(Button|Label|Menu|TextField|SecureField|Toggle|Picker|SettingsButton|DewChoice)\(\s*"',
    r'\.(button|menu)\(\s*"',
    r'\b(NSMenuItem|CommandRow|ModalOption|ModalButton|ContentModalButton|ContextMenuAction)\((id: "[^"]*", )?title: "',
    r'\baddItem\(withTitle: "', r'\b(actionTitle|buttonTitle|placeholder): "', r'\b[dD]ewToolTip\(\s*"',
    r'\brow\(.*?\btitle: "',
    # The AppKit app's: its buttons and options (`TextButton`, `ModalOption`, …), Settings' `.button(title:)` and
    # `SettingsButton.make`, a suggestion list's rows, and a field's placeholder.
    r'\b\w+(Button|Option)\((id: "[^"]*", )?title: "', r'\.(button|make)\((app: \w+, )?title: "',
    r'\.Row\(icon: "[^"]*", title: "', r'\bslimButton\(\s*"', r'\bplaceholderString = "',
]))
TRAILING_DOTS = ("…", "...")
# 14. ...unless the "…" means "you finish it" (a question's start) or "and so on" (a list, with a comma).
SENTENCE_START = re.compile(r"^(How|What|Why|Where|When|Who|Which|Can|Should|Is|Are|Do|Does|A way to)\b")


def keeps_dots(text):
    """A label whose "…" isn't a dialog's: a question the person finishes, or a list that goes on."""
    return bool(SENTENCE_START.match(text)) or "," in text

def swiftui_imports(rel, lines):
    """An import of SwiftUI or Swift Charts: Dew's UI is AppKit."""
    return [(rel, i + 1, line.strip(WHITESPACES), "imports SwiftUI or Swift Charts: Dew's UI is AppKit only (docs/app-ui.md)")
            for i, line in enumerate(lines) if SWIFTUI_IMPORT.search(line.split("//")[0])]


# 29. Input through the window server: only E2ERealInput posts it.
REAL_INPUT = re.compile(r"\bpost\s*\(\s*tap\s*:|\bpostTo(Pid|PSN)\b|\btapPostEvent\b|"
                        r"\b(CGWarpMouseCursorPosition|CGDisplayMoveCursorToPoint|CGAssociateMouseAndMouseCursorPosition)\b")
REAL_INPUT_GATE = "DewApp/Testing/Core/E2ERealInput.swift"


def real_input(rel, lines):
    """Input posted through the window server anywhere but `E2ERealInput` (rule 29). The file's code is read as one
    text, so a call split over lines (`post(` here, `tap:` on the next) is still one."""
    if rel == REAL_INPUT_GATE:
        return []
    code = "\n".join(unquoted(code_of(line)) for line in lines)
    hit = sorted({code.count("\n", 0, m.start()) for m in REAL_INPUT.finditer(code)})
    return [(rel, i + 1, lines[i].strip(WHITESPACES), "posts input through the window server (the Mac's one pointer "
             "and keyboard): go through `E2ERealInput` (post / warp / associateMouse), which a background run refuses")
            for i in hit]


# 30. Test settings suites: named by `TestDefaults.name`, never by a literal with a UUID.
UUID_LITERAL = r'"(?:[^"\\]|\\.)*\\\(\s*UUID\(\)'
SUITE_LITERAL = re.compile(r"\bsuiteName:\s*" + UUID_LITERAL)
PATH_SUITE_REMOVED = re.compile(r"\bremovePersistentDomain\(forName:\s*(?:self\.)?(\w+)\s*\)")
UUID_NAME_ASSIGNED = re.compile(r"\b(\w+)\s*(?::\s*String\s*)?=\s*" + UUID_LITERAL)


def uuid_suite_names(rel, lines):
    """A test's settings suite named by a literal with a UUID in it, rather than by `TestDefaults.name` (rule 30)."""
    codes = [code_of(line) for line in lines]
    text = "\n".join(codes)
    found = []
    for i, code in enumerate(codes):
        named = SUITE_LITERAL.search(code)
        if not named:
            for m in UUID_NAME_ASSIGNED.finditer(code):
                if re.search(r"\b(?:suiteName|forName):\s*(?:self\.)?" + re.escape(m.group(1)) + r"\b", text):
                    named = m
                    break
        for m in PATH_SUITE_REMOVED.finditer(code):
            if re.search(r"\b" + re.escape(m.group(1)) + r"\s*(?::\s*String\s*)?=\s*TestDefaults\.name\b", text):
                found.append((rel, i + 1, lines[i].strip(WHITESPACES),
                              "removes the domain of a TestDefaults suite, which a suite named by a path doesn't empty "
                              "(its objects keep the old values): use TestDefaults.clear(name)"))
        if named:
            found.append((rel, i + 1, lines[i].strip(WHITESPACES),
                          "names a settings suite with a UUID, which leaves a file in ~/Library/Preferences for every "
                          "run (removing the domain leaves it empty): use TestDefaults.name(\"label-\"), a file in a "
                          "temp folder"))
    return found


def float16(rel, lines):
    """Swift's `Float16`, which Intel Macs don't have."""
    if rel in FLOAT16_ALLOWED:
        return []
    return [(rel, i + 1, line.strip(WHITESPACES), "names Swift's Float16, which Intel Macs don't have: use `Half` "
             "(Sources/DewCore/DesignSystem/Half.swift), bit for bit the same")
            for i, line in enumerate(lines) if FLOAT16.search(code_of(line))]


# 28. No file found through `#filePath`.
FILE_PATH = re.compile(r"#filePath\b")
# The one use left: an assertion helper's `file:` default, or passing its own `file:` on.
FILE_PATH_ASSERTION = re.compile(r"\bfile:\s*(?:StaticString\s*=\s*)?#filePath\b")
# A path made from such a `file`: `fileURLWithPath:` or `URL(filePath:)` given `"\(file)"`, `String(describing: file)`,
# `String("\(file)")` or `file.description`, on the same line or the next.
FILE_PATH_LABEL = re.compile(r"\b(?:fileURLWithPath|filePath):\s*")
FILE_PATH_OF_FILE = re.compile(
    r"(?:String\(\s*)?\"\\\(\s*file\s*\)\"|String\(describing:\s*file\s*\)|\bfile\.description\b")


def path_from_file(code, next_code):
    for m in FILE_PATH_LABEL.finditer(code):
        rest = code[m.end():] or next_code.lstrip()
        if FILE_PATH_OF_FILE.match(rest):
            return True
    return False


def file_path_lookups(rel, lines):
    """A `#filePath` that isn't an assertion's `file:`, or a path made from that `file`."""
    found = []
    for i, line in enumerate(lines):
        code = code_of(line)
        next_code = code_of(lines[i + 1]) if i + 1 < len(lines) else ""
        if FILE_PATH.search(FILE_PATH_ASSERTION.sub("", code)) or path_from_file(code.rstrip(), next_code):
            found.append((rel, i + 1, line.strip(WHITESPACES),
                          "finds a file through #filePath, which compiles the checkout's path into the build: use "
                          "TestCheckout (unit tests) or E2ECheckout (the harness), which find it when the tests run"))
    return found


# 24. Apple silicon's code needs an Intel counterpart.
CONDITIONAL = re.compile(r"^\s*#(if|elseif|else|endif)\b(.*)")
# Apple silicon's code: `arch(arm64)`, or `!arch(x86_64)` (the same, said the other way). An Intel branch:
# `arch(x86_64)` not negated. A `!` may have spaces after it.
ARM64_ARCH = re.compile(r"\barch\(\s*arm64\s*\)")
X86_ARCH = re.compile(r"\barch\(\s*x86_64\s*\)")


def arch_named(pattern, condition, negated):
    """Whether `condition` names the arch `pattern` matches, negated (`!arch(…)`, `! arch(…)`) or not."""
    return any(bool(re.search(r"!\s*$", condition[:m.start()])) == negated for m in pattern.finditer(condition))


def apple_silicon_branch(condition):
    return arch_named(ARM64_ARCH, condition, False) or arch_named(X86_ARCH, condition, True)


def intel_branch(condition):
    return arch_named(X86_ARCH, condition, False)


def arm64_only(rel, lines):
    """An `#if`/`#elseif arch(arm64)` whose chain has no `#else` and no `arch(x86_64)` branch."""
    found, chains = [], []  # chains: [line, code, names arm64, Intel has a branch] for each open `#if`
    for i, line in enumerate(lines):
        m = CONDITIONAL.match(code_of(line))
        if not m:
            continue
        kind, condition = m.groups()
        if kind == "if":
            chains.append([i + 1, line.strip(WHITESPACES), False, False])
        if not chains:
            continue
        chain = chains[-1]
        if kind in ("if", "elseif"):
            chain[2] = chain[2] or apple_silicon_branch(condition)
            chain[3] = chain[3] or intel_branch(condition)
        elif kind == "else":
            chain[3] = True
        else:
            at, code, arm64, intel = chains.pop()
            if arm64 and not intel:
                found.append((rel, at, code, "code for Apple silicon with nothing for Intel: add an `#else` (or an "
                              "`#elseif arch(x86_64)`) with the Intel code, so the Intel build has it too"))
    return found


def swift_files(sources):
    """Every .swift file under `sources` (hidden folders too, symlinked folders not followed), as paths from it."""
    out = []
    for folder, dirs, files in os.walk(sources):
        dirs.sort()
        for name in sorted(files):
            if name.endswith(".swift"):
                out.append(os.path.relpath(os.path.join(folder, name), sources).replace(os.sep, "/"))
    return out


def read_lines(path):
    with open(path, encoding="utf-8") as f:
        return f.read().split("\n")


def marked(text):
    """The ids a line's mark names; [] for `none — why`; None without a mark."""
    at = text.find(MARK)
    if at < 0:
        return None
    rest = text[at + len(MARK):]
    # `none` says why: "none — the press look".
    if rest.startswith("none"):
        return [NONE_WITHOUT_REASON] if not rest[4:].strip(" —-:") else []
    return [part.strip(WHITESPACES) for part in rest.split(",")]


def tooltips(rel, lines):
    if os.path.basename(rel) in TOOLTIP_ALLOWED_FILES:
        return []
    found = []
    for i, line in enumerate(lines):
        code = line.strip(WHITESPACES)
        if not code.startswith("//") and any(needle in code for needle in TOOLTIP_NEEDLES):
            found.append((rel, i + 1, code, "a system tooltip: use `.dewToolTip`"))
    return found


def pointer_actions(rel, lines):
    """(marks, findings) for one file: DewPointerActionsTests.scan() for that file."""
    if SKIPPED.search("/" + rel):
        return 0, []
    marks, found = 0, []
    for i, line in enumerate(lines):
        ids = marked(line)
        if ids is not None:
            marks += 1
            if ids == [NONE_WITHOUT_REASON]:
                found.append((rel, i + 1, line.strip(WHITESPACES), "`Pointer action: none` says why: `none — the press look`"))
        code = line.strip(WHITESPACES)
        if code.startswith("//") or not HANDLER.search(line):
            continue
        # The mark: on the line, or in the comments right above it.
        has = ids is not None
        j = i - 1
        while not has and j >= 0 and lines[j].strip(WHITESPACES).startswith("//"):
            has = marked(lines[j]) is not None
            j -= 1
        if not has:
            found.append((rel, i + 1, code, f"a pointer handler without `{MARK}<id>` (an action in DewPointerActions.all, "
                                            f"added there if it's new, so Help lists it) or `{MARK}none — why` "
                                            "(a press look, plumbing)"))
    return marks, found


def button_menus(rel, lines):
    """A `.dewPlain` in the modifier chain of a `.menuStyle(.button)` Menu."""
    def chain(code):
        return code.startswith(".") or code.startswith("//")

    found = set()
    for i, line in enumerate(lines):
        code = line.strip(WHITESPACES)
        if code.startswith("//") or BUTTON_MENU not in code:
            continue
        span = [i]
        for step in (-1, 1):
            j = i + step
            while 0 <= j < len(lines) and chain(lines[j].strip(WHITESPACES)):
                span.append(j)
                j += step
        for j in span:
            other = lines[j].strip(WHITESPACES)
            if not other.startswith("//") and PRIMITIVE_PLAIN in other:
                found.add(j)
    return [(rel, j + 1, lines[j].strip(WHITESPACES), "`.dewPlain` on a `.menuStyle(.button)` Menu draws its bezel: use "
             "`.buttonStyle(.plain)` and `.dewPointerStyle(.link)`") for j in sorted(found)]


def panel_keys(rel, lines):
    """A make-key call without `// Key: <why>` in a file that shows a keyboard-taking panel, and a `PanelKeyboard
    decided` mark outside those panels' own show."""
    if SKIPPED.search("/" + rel):
        return []
    found = []
    shows_panel = any(needle in line for line in lines for needle in PANEL_NEEDLES)
    decided_here = rel in KEY_DECIDED_FILES
    for i, line in enumerate(lines):
        code = line.strip(WHITESPACES)
        at = line.find(KEY_MARK)
        if at >= 0 and line[at + len(KEY_MARK):].startswith(KEY_DECIDED) and not decided_here:
            found.append((rel, i + 1, code, f"`{KEY_MARK}{KEY_DECIDED}` belongs to a keyboard-taking panel's own show "
                                            f"({', '.join(KEY_DECIDED_FILES)}): show it through `DewPopover.show` or "
                                            "`QuickSearchPanel.show`, which ask `PanelKeyboard`"))
        if not shows_panel or code.startswith("//") or not MAKE_KEY.search(code_of(line)):
            continue
        has = at >= 0
        j = i - 1
        while not has and j >= 0 and lines[j].strip(WHITESPACES).startswith("//"):
            has = KEY_MARK in lines[j]
            j -= 1
        if not has:
            found.append((rel, i + 1, code, f"a make-key call in a file that shows a popover, Quick Search or the folder peek, "
                                            f"without `{KEY_MARK}<why>`: those panels take the Mac's keyboard while Dew is "
                                            "behind, so they take it only where `PanelKeyboard` decides (their own show); "
                                            "say why this window isn't one of them"))
    return found


def test_switches(rel, lines):
    """A test switch read anywhere but through `TestLaunch`."""
    if SWITCH_ALLOWED.search(rel):
        return []
    found = []
    for i, line in enumerate(lines):
        code = code_of(line).strip(WHITESPACES)
        if (TEST_SWITCH.search(code) or DASHLESS_SWITCH.search(code)
                or (ARGUMENT_READ.search(code) and ARGUMENT_TEST.search(code))):
            found.append((rel, i + 1, line.strip(WHITESPACES), "a test harness switch read outside `TestLaunch`: ask "
                          "`TestLaunch` (Sources/DewCore/Launch/TestLaunch.swift), which a build without the harness folds"))
    return found


# A glass that works out its own way up: `MaxGlassView` cut its free path once by counting flipped
# layers up to the window, before the window had them, and the + menu's glass lay upside down for good (0.0.156). The
# AppKit app cuts a tipped or free shape with a flipped layer-backed host's `layer.mask` and the path as it is.
GLASS_GUESS = re.compile(r"\bliesTopDown\b|\bMaxGlassOutline\.mask\b|\boutline\s*=\s*\.path\b")
FLIP_READ = re.compile(r"\bisGeometryFlipped\b(?!\s*=[^=])")
FLIP_READ_SCOPE = ("DewCore/DesignSystem/MaxGlass/", "DewApp/UI/DewPopover.swift")
# A popover's color painted by anyone but the popover: it goes through `DewPopoverFill.paint`.
POPOVER_PAINT = re.compile(r"\b(superview\??|frameView)\.layer\??\.(backgroundColor|masksToBounds)\s*=[^=]")


def glass_cuts(rel, lines):
    """In the AppKit app: a glass cut by a guessed way up, a read of a layer's flip where glass and popovers are cut,
    or a popover's color painted on its frame by the content."""
    if not (rel.startswith("DewApp/") or rel.startswith("DewCore/DesignSystem/")):
        return []
    found = []
    for i, line in enumerate(lines):
        code = code_of(line)
        if GLASS_GUESS.search(code):
            found.append((rel, i + 1, line.strip(WHITESPACES), "a glass cut by working out its own way up: cut a tipped or "
                          "free shape with a flipped layer-backed host's `layer.mask` and its top-down path as it is "
                          "(DewPopoverFrameView's glassHost, HintCardView's glassClip)"))
        if rel.startswith(FLIP_READ_SCOPE) and FLIP_READ.search(code):
            found.append((rel, i + 1, line.strip(WHITESPACES), "a read of `isGeometryFlipped` where glass and popovers are "
                          "cut: AppKit resets a hosted layer's flag under a flipped view and a layer's chain isn't whole "
                          "before its window takes it in; don't decide a cut from it"))
        if rel != "DewApp/UI/DewPopover.swift" and POPOVER_PAINT.search(code):
            found.append((rel, i + 1, line.strip(WHITESPACES), "a popover's colour painted by its content: name its rule "
                          "with `DewPopoverFill.paint` (the popover paints it)"))
    return found


def harness_depth(rel):
    """A harness file deeper than Release's excludes reach: it would ship."""
    root = next((r for r in HARNESS_ROOTS if rel.startswith(r)), None)
    if root is not None and rel[len(root):].count("/") >= HARNESS_DEPTH:
        return [(rel, 1, rel, f"deeper than Release's harness excludes reach (`Testing/*` and `Testing/*/*`, project.yml's "
                 "DEW_HARNESS_EXCLUDES_Release), so Release would compile it: move it up a folder or add a pattern")]
    return []


def string_from(code, start):
    """The literal whose text starts at `start` (just past its opening quote), up to its closing quote: `\\(…)`
    interpolations, with their own strings, are read through. None when the line ends first (a multi-line literal)."""
    i, depth = start, 0
    while i < len(code):
        c = code[i]
        if c == "\\":
            if depth == 0 and code.startswith("\\(", i):
                depth, i = 1, i + 2
                continue
            i += 2
            continue
        if depth:
            if c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
            elif c == '"':
                end = code.find('"', i + 1)
                if end < 0:
                    return None
                i = end
        elif c == '"':
            return code[start:i]
        i += 1
    return None


def label_dots(rel, lines):
    """A control's title literal that ends in "…" or "..."."""
    found = []
    for i, line in enumerate(lines):
        code = code_of(line)
        if code.strip(WHITESPACES).startswith("//"):
            continue
        for m in LABEL_START.finditer(code):
            text = string_from(code, m.end())
            if text is not None and text.endswith(TRAILING_DOTS) and not keeps_dots(text):
                found.append((rel, i + 1, line.strip(WHITESPACES), 'a label ending in "…": drop it; a status line '
                              'that means "in progress" goes through `Text` '
                              "or a toast's title instead"))
                break
    return found


# 25. Accessibility elements answer enabled.
ELEMENT_MADE = re.compile(r"\bNSAccessibilityElement\s*(\(\s*\)|\.element\s*\()")
ELEMENT_NAMED = re.compile(r"\b(?:let|var)\s+(\w+)\s*(?::[^=]*)?=\s*NSAccessibilityElement\s*(\(\s*\)|\.element\s*\()")
ELEMENT_SUBCLASS = re.compile(r"\bclass\s+\w+\s*:\s*NSAccessibilityElement\b")
ENABLED_ANSWER = re.compile(r"\bfunc\s+isAccessibilityEnabled\s*\(\s*\)|(?<![\w.])(?:self\.)?setAccessibilityEnabled\(")


def unquoted(code):
    """A code line with its string literals emptied."""
    return re.sub(r'"(?:\\.|[^"\\])*"', '""', code)


def block_from(codes, i):
    """Lines i… up to the end of the block line i sits in: until the braces close below line i's own depth."""
    depth, out = 0, []
    for j in range(i, len(codes)):
        out.append(codes[j])
        for c in codes[j]:
            if c == "{":
                depth += 1
            elif c == "}":
                depth -= 1
        if depth < 0:
            break
    return out


def body_from(codes, i):
    """Lines i… to the close of the first brace opened from line i (a type's body)."""
    depth, opened, out = 0, False, []
    for j in range(i, len(codes)):
        out.append(codes[j])
        for c in codes[j]:
            if c == "{":
                depth += 1
                opened = True
            elif c == "}":
                depth -= 1
        if opened and depth <= 0:
            break
    return out


def element_enabled(rel, lines):
    """An NSAccessibilityElement made, or subclassed, with no answer for enabled."""
    if "/Testing/" in "/" + rel:
        return []
    codes = [unquoted(code_of(line)) for line in lines]
    found = []
    for i, code in enumerate(codes):
        if ELEMENT_SUBCLASS.search(code):
            if not any(ENABLED_ANSWER.search(c) for c in body_from(codes, i)):
                found.append((rel, i + 1, lines[i].strip(WHITESPACES), "an accessibility element with no answer for "
                              "enabled reads \"dimmed\": override `isAccessibilityEnabled()` (or subclass ViewRectElement)"))
            continue
        if not ELEMENT_MADE.search(code):
            continue
        named = ELEMENT_NAMED.search(code)
        rest = block_from(codes, i)
        if named and any(re.search(r"\b" + re.escape(named.group(1)) + r"\s*\.\s*setAccessibilityEnabled\(", c) for c in rest):
            continue
        found.append((rel, i + 1, lines[i].strip(WHITESPACES), "an accessibility element with no answer for enabled "
                      "reads \"dimmed\": keep it in a name and call `<name>.setAccessibilityEnabled(…)` in the same block "
                      "(or use ViewRectElement)"))
    return found


# 12. The right panel opens and closes outside an animated transaction.
ANIMATED_BLOCK = re.compile(r"\bwith(AppAnimation|Animation|AnimationWrapper)\s*[({]")
PANEL_WRITE = re.compile(r"rightPanel\s*\.\s*(showing\s*=(?!=)|toggleShowing\(|toggleSideView\(|showExtensionSidePanel\(|"
                         r"hideExtensionSidePanel\()|\btoggleSplitScreen\(\)")


def animated_panel_writes(rel, lines):
    """A write that opens or closes the right panel inside an animated transaction's block."""
    if SKIPPED.search("/" + rel):
        return []
    found = []
    for i, line in enumerate(lines):
        code = code_of(line)
        start = ANIMATED_BLOCK.search(code)
        if not start:
            continue
        brace = code.find("{", start.end() - 1)
        if brace < 0:
            continue
        # The block: from its `{` to the matching `}`, over as many lines as it takes (code only, no comments).
        depth, j, text = 0, i, code[brace:]
        block = []
        while True:
            for c in text:
                if c == "{":
                    depth += 1
                elif c == "}":
                    depth -= 1
                    if depth == 0:
                        break
                block.append(c)
            if depth == 0 or j + 1 >= len(lines):
                break
            j += 1
            block.append("\n")
            text = code_of(lines[j])
        if PANEL_WRITE.search("".join(block)):
            found.append((rel, i + 1, line.strip(WHITESPACES), "the right panel opened or closed in an animated transaction: "
                          "write it outside one (the root's width animation moves it); in one, on macOS 26, a hosting view "
                          "watching the panel made SwiftUI flush the root mid-change and the window missed it"))
    return found


# 15. Clear glass, site by site. Our glass is clear where it's marked `overDesktop` (`MaxGlassSurfaceView`) in a window lying over the desktop picture: only its fill is drawn, and
# whatever Dew draws under it reads through at 35 % (light) / 15 % (dark). That's right only where nothing but the frame
# (or the desktop) can ever be under it. Over Dew's own rows or pages the surface lays the frame's own picture under
# itself first (`MaxGlassFrameUnderlay`; without it the open workspace row lets the page rows read
# through) and is clear only where that underlay can show (`MaxGlassFrameUnderlay.canShow`), live glass otherwise.
# Every site is listed below: (file from Sources, the type it sits in, nested types joined by ".") → (how many sites
# that type has, why). A new site, even in a file already listed, is a choice made here (a per-file string match
# would let multiline, conditional and second sites through). On screen: the E2E
# `glass legibility:` table (UIGlassLegibilityTests).
#
# Sources/DewApp and DewCore: the glass is kind `.clear` where it's marked
# `overDesktop` (or `maxGlassOverDesktop` on a `PanelGlass`), or `overFrostedUnderlay`, or a `.clear` kind is made
# outside the glass's own choice.
CLEAR_OVER_THE_FRAME = {
    ("DewApp/Shell/FrameBackground.swift", "FrameBackground"):
        (2, "the frame itself and its focus glass, the window's bottom layer"),
    ("DewApp/Window/MiniWindow.swift", "MiniWindowBackground"):
        (1, "a mini-window's frame glass, the window's bottom layer right on the desktop: clear only while it lies on the "
            "desktop picture over a playing video (`MiniWindowVideoGlass`), live otherwise"),
    ("DewApp/Shell/ContentPages.swift", "IncognitoNewPage"):
        (1, "the incognito new page: the page card's own background, on the frame"),
    ("DewApp/Onboarding/SetupPieces.swift", "SetupCard"):
        (1, "the setup card is the window, right on the desktop (the shell is hidden under it)"),
    ("DewApp/Onboarding/SignInIntro.swift", "SignInIntroGlass"):
        (2, "the sign-in card is the window, right on the desktop (its rest and its glass); its dark frost comes in over "
            "the intro's ripple sheet only during the intro, which stays as it is"),
    ("DewApp/Sidebar/UpdateReadyCard.swift", "EmbossedCard"):
        (2, "the sidebar's embossed cards (update, its restart circle, crash note): laid in the column, they push the list "
            "up; in a mini-window there's no picture, so live. And over the new page's frosted picture "
            "(`overFrostedUnderlay`: the Agents hub's cards and chips): the page under it is "
            "blurred already, and the transcript is masked clear before the composer, so its fill alone (Reduce "
            "Transparency keeps the flat colour)"),
    ("DewApp/Sidebar/NowPlayingCard.swift", "NowPlayingCard"): (1, "the player card, laid in the column under the list"),
    ("DewApp/Sidebar/WorkspaceRowTitle.swift", "WorkspaceRowTitle.Bubble"):
        (1, "the workspace title's circle, round its own icon in the title row"),
}
CLEAR_OVER_ITS_UNDERLAY = {
    ("DewApp/Sidebar/WorkspaceRowView.swift", "WorkspaceRowView.RestBackground"):
        (1, "the open workspace row at rest, over the page rows (its drip's material is a fill over the same underlay)"),
    ("DewApp/Sidebar/FloatingPanel.swift", "FloatingPanel"):
        (1, "the top strip's panel revealed from the top edge, over the top bar (`showsFramePicture`; the floating "
            "sidebar's panel keeps live glass)"),
}
# The glass's own machinery: not a surface, each read for what it passes on.
GLASS_MACHINERY = {
    ("DewApp/UI/Glass.swift", "MaxGlassSurfaceView"):
        (3, "the choice itself (`wanted`): no glass for --dew-glass=off, clear for a marked glass in a backed window, and "
            "clear on a picture the page has already frosted (`overFrostedUnderlay`) unless Reduce Transparency is on"),
    ("DewApp/Shell/PanelGlass.swift", "PanelGlass"):
        (1, "passes the panel's own maxGlassOverDesktop to its glass: its sites are the maxGlassOverDesktop sites listed here"),
}
GLASS_ROOTS = ("DewApp/", "DewCore/DesignSystem/")


# A comment, a multi-line string or a string, in the order ClearGlassScan.stripped looked for them at each place.
SWIFT_TOKEN = re.compile(r'//[^\n]*|/\*[\s\S]*?(?:\*/|\Z)|"""[\s\S]*?(?:"""|\Z)|"(?:\\[\s\S]?|[^"\\\n])*(?:["\n]|\Z)')


def stripped(text):
    """`text` with its comments and the insides of its string literals blanked to spaces (newlines kept), so every
    offset and line stays where it was."""
    out, at = [], 0
    for m in SWIFT_TOKEN.finditer(text):
        start, end = m.span()
        if text[start] == '"':  # a string keeps its quotes
            start = start + 1
            end = max(start, end - 1)
        out.append(text[at:start])
        out.append(re.sub(r"[^\n]", " ", text[start:end]))
        at = end
    out.append(text[at:])
    return "".join(out)


GLASS_DECLARATION = re.compile(r"\b(class|struct|enum|extension|actor|protocol)\s+([A-Za-z_][A-Za-z0-9_.]*)")
GLASS_NOT_TYPE_NAMES = {"func", "var", "let", "override", "final", "private", "public", "internal", "fileprivate", "static",
                        "case", "open", "required", "convenience"}


def glass_anchors(s):
    """A function from an offset in `s` (stripped) to the types around it, outermost first, joined by "." ("(file)" at
    the top level)."""
    bodies = []
    for m in GLASS_DECLARATION.finditer(s):
        name = m.group(2)
        if name in GLASS_NOT_TYPE_NAMES:
            continue
        start = s.find("{", m.end())
        if start < 0:
            continue
        depth, k = 0, start
        while k < len(s):
            if s[k] == "{":
                depth += 1
            elif s[k] == "}":
                depth -= 1
                if depth == 0:
                    break
            k += 1
        bodies.append((start, k, name))
    bodies.sort(key=lambda b: b[0])

    def anchor(at):
        names = [name for start, end, name in bodies if start < at < end]
        return ".".join(names) if names else "(file)"
    return anchor


GLASS_ASSIGNMENT = re.compile(r"\b(overDesktop|maxGlassOverDesktop|overFrostedUnderlay)\s*=(?!=)\s*([^\n;{}]*)")
GLASS_LABEL = re.compile(r"\b(overDesktop|maxGlassOverDesktop)\s*:\s*([^\n,)]*)")
GLASS_KIND = re.compile(r"\bKind\s*\.\s*clear\b|\bkind\s*=\s*\.clear\b")
GLASS_RETURNED = re.compile(r"\breturn\s+\.clear\b")  # inside the glass itself: its choice of kind


def clear_glass_sites(text):
    """The sites in Swift source, in order: (offset, anchor, form). `x.overDesktop = …` (not `==`, over
    several lines too, `maxGlassOverDesktop` and `overFrostedUnderlay` too), `overDesktop: …` as an argument (a
    parameter's type, `: Bool`, isn't one), a `.clear` kind named outright, and `return .clear` in `MaxGlassSurfaceView`."""
    s = stripped(text)
    anchor = glass_anchors(s)
    found = []
    for m in GLASS_ASSIGNMENT.finditer(s):
        v = m.group(2).strip()
        if v != "false":
            found.append((m.start(), anchor(m.start()), f"{m.group(1)} = {v}"))
    for m in GLASS_LABEL.finditer(s):
        v = m.group(2).strip()
        if v != "false" and not v.startswith("Bool"):
            found.append((m.start(), anchor(m.start()), f"{m.group(1)}: {v}"))
    for m in GLASS_KIND.finditer(s):
        found.append((m.start(), anchor(m.start()), "kind .clear"))
    for m in GLASS_RETURNED.finditer(s):
        a = anchor(m.start())
        if "MaxGlassSurfaceView" in a.split("."):
            found.append((m.start(), a, "kind .clear"))
    return sorted(found)


def clear_glass(texts, lists=None):
    """Rule 15 over `texts` ({path from Sources: text}, every .swift file): a site no list holds, a place whose count
    isn't its listed one, a listed place with no site, and an over-its-underlay place without its underlay. `lists`:
    (frame, underlay, machinery), the module's own by default."""
    frame_sites, underlay_sites, machinery = lists or (CLEAR_OVER_THE_FRAME, CLEAR_OVER_ITS_UNDERLAY,
                                                     GLASS_MACHINERY)
    found = []

    def check(scan, listed, what, add):
        sites = collections.defaultdict(list)  # (file, anchor) → [(line, code)]
        for rel in sorted(texts):
            text = texts[rel]
            if not scan[0](rel) or not any(needle in text for needle in scan[2]):
                continue
            lines = text.split("\n")
            for offset, anchor, _ in scan[1](text):
                line = text.count("\n", 0, offset) + 1
                sites[(rel, anchor)].append((line, lines[line - 1].strip(WHITESPACES)))
        for place, at in sorted(sites.items()):
            rel, anchor = place
            if place not in listed:
                for line, code in at:
                    found.append((rel, line, code, f"{what} in `{anchor}`, a site no list in scripts/lint.py (rule 15) "
                                  f"holds: {add}"))
            elif len(at) != listed[place][0]:
                found.append((rel, at[0][0], at[0][1], f"`{anchor}` has {len(at)} {what} site(s), {listed[place][0]} listed "
                              f"({listed[place][1]}): a new one is a choice made in scripts/lint.py's list (rule 15)"))
        for place in sorted(listed):
            if place not in sites:
                found.append((place[0], 1, place[0], f"`{place[1]}` no longer sets {what}: take it out of scripts/lint.py's "
                              "list (rule 15)"))

    def in_glass_scope(rel):
        return rel.startswith(GLASS_ROOTS)

    add_clear = ("list it as over the frame only if nothing but the frame can ever be under it, else leave the glass live "
                 "(glass on glass) or lay a MaxGlassFrameUnderlay under it and list it as over its underlay, and add the "
                 "surface to the E2E glass legibility table")
    check((in_glass_scope, clear_glass_sites, ["overDesktop", "OverDesktop", "overFrostedUnderlay", ".clear"]), {**machinery, **underlay_sites, **frame_sites}, "clear glass",
          add_clear)
    for place in sorted(underlay_sites):
        text = stripped(texts.get(place[0], ""))
        for needle, why in (("MaxGlassFrameUnderlay()", "floats over Dew's content with clear glass but lays no "
                             "MaxGlassFrameUnderlay under it: its rows read through"),
                            ("MaxGlassFrameUnderlay.canShow(", "must be clear only where its underlay shows "
                             "(MaxGlassFrameUnderlay.canShow), live glass otherwise")):
            if needle not in text:
                found.append((place[0], 1, place[0], f"`{place[1]}` {why}"))
    return found


# 16. Every animation 25 % shorter (`Motion`), kept that way: a line in Sources that gives an
# animation a length of its own goes through `AnimationPolicy` or a `Motion` helper, or says why it plays as designed
# (`// motion: <why>`, on its line or the one above: loops, the first-launch intro). And the first-launch intro takes
# nothing from `Motion` (the intro plays exactly as designed): its files never mention
# `Motion.` or animate through the policy. That the intro plays the same at every length stays in
# MotionCoverageTests (it needs the compiled clock).
MOTION_INTRO_FILES = (
    "DewApp/Onboarding/GlassIntro.swift", "DewApp/Onboarding/SignInIntroShader.swift",
    "DewApp/Onboarding/Intro/IntroStage.swift",
    "DewCore/Onboarding/FirstLaunchIntro.swift", "DewCore/Onboarding/IntroTiming.swift",
)
# Test and dev-only code (E2E suites, UI scenarios' clips) isn't what people see; the logs' `duration` is a request's;
# Safari's page after Sign in with Apple plays the intro's sunrise (as designed).
MOTION_SKIPPED = ("DewApp/Testing/", "DewApp/DevTools/", "DewCore/Control/DewLogs.swift", "DewCore/Backend/AppleReturnPage.swift")
MOTION_LENGTH = [re.compile(p) for p in (
    r"\bwithAnimation\((?!nil\b)",                              # a raw withAnimation
    r"\.animation\(\s*\.",                                      # .animation(.easeOut(…)…)
    r"\b(duration|beginTime)\s*=\s*(0?\.[0-9]+|[1-9][0-9.]*)",  # CA / NSAnimationContext lengths (0 is no animation)
    r"Keyframe\([^)]*duration:\s*[0-9.]",                       # keyframe tracks
    r"\.(duration|beginTime)\s*=\s*(?!0\s*$)[A-Za-z(]",         # CA lengths from a named value
    r"(transition|animation(-delay|-duration)?)\s*:[^;\"]*[0-9.]+m?s\b",  # CSS in a page Dew draws on
)]
MOTION_THROUGH = re.compile(r"Motion\.|AnimationPolicy|animationPolicy\(|policy\(|// motion:|/\* motion:")
MOTION_INTRO_NEEDLES = ("Motion.", "animationWrapper(", "withAppAnimation(", "AnimationPolicy.app(", "animationPolicy(")
MOTION_MIN_LENGTHS = 60  # more than this many length lines in the checkout, as MotionCoverageTests had it


def motion(rel, lines):
    """(length lines read, findings) for one file: an animation length that skips `Motion`, or the intro taking from it."""
    if rel in MOTION_INTRO_FILES:
        return 0, [(rel, i + 1, line.strip(WHITESPACES), f"the first-launch intro takes nothing from Motion, "
                    f"but this line has `{needle}`, which plays at Motion's length")
                   for i, line in enumerate(lines) for needle in MOTION_INTRO_NEEDLES if needle in line]
    if rel.startswith(MOTION_SKIPPED):
        return 0, []
    scanned, found = 0, []
    for i, line in enumerate(lines):
        code = line.split("//")[0]
        if not any(p.search(code) for p in MOTION_LENGTH):
            continue
        scanned += 1
        above = lines[i - 1] if i > 0 else ""
        if MOTION_THROUGH.search(line) or "// motion:" in above or "/* motion:" in above:
            continue
        found.append((rel, i + 1, line.strip(WHITESPACES), "an animation with its own length that skips the app's "
                      "(Motion.factor): give it to `animationWrapper` / `withAppAnimation`, or wrap it in "
                      "`Motion.scaled(_:)` / `Motion.duration(_:)` / `Motion.response(_:)`; for a loop or anything that "
                      "must play as designed, add `// motion: <why>` above it"))
    return scanned, found


# 18. Text size (Settings › Appearance, `DewType`): Dew's own text follows the person's size, so in a folder that has
# moved to it, a line that makes a font at a fixed size (`NSFont.systemFont(ofSize:)`, monospaced, bold, preferred)
# goes through `DewType.font` / `DewType.track` instead, or says why it stays (`// text-size: <why>`, on its line or the
# one above: keycaps, the slider's A marks). The first-launch intro never takes the size (it plays as designed): its
# files never mention `DewType.`. All of Sources/DewApp but its test code.
TEXT_SIZE_FOLDERS = (
    "DewApp/",
)
# Test and QA-only code isn't what people see.
TEXT_SIZE_SKIPPED = ("DewApp/Testing/",)
TEXT_SIZE_INTRO_FILES = MOTION_INTRO_FILES + (
    "DewApp/Onboarding/SignInIntro.swift", "DewApp/Onboarding/SignInAppPreview.swift",
    "DewApp/Onboarding/SetupStandInDesktop.swift", "DewApp/Onboarding/MemberCard.swift",
    "DewApp/Onboarding/PreviewOverlays.swift", "DewApp/Onboarding/SignInIntroShader.swift",
)
TEXT_SIZE_RAW = re.compile(r"\b(systemFont|monospacedSystemFont|monospacedDigitSystemFont|boldSystemFont|messageFont|"
                           r"menuFont|labelFont|titleBarFont|toolTipsFont|controlContentFont)\(ofSize:"
                           r"|\.preferredFont\(|\bNSFont\(name:|\bNSFont\(descriptor:[^)]*size:\s*[0-9]"
                           r"|\bDewFont\.display\(|\bMetrics\.(tabPillHeight|tabRowPitch|workspaceTitleHeight|faviconSize)\b")


COLOR_FREE = ("DewCore/DesignSystem/", "DewApp/Testing/")
# Rule 26 reads the views: the app and DewCore's UI. The engine, search, runtime and backend handle a page's own colors.
COLOR_VIEWS = ("DewApp/", "DewCore/UI/")
COLOR_SYSTEM = re.compile(r"\b(labelColor|secondaryLabelColor|tertiaryLabelColor|quaternaryLabelColor|controlAccentColor|"
                          r"controlBackgroundColor|windowBackgroundColor|textBackgroundColor|accentColor|"
                          r"system(Red|Green|Orange|Yellow|Blue|Gray|Pink|Purple|Teal|Mint|Brown|Indigo|Cyan|Fill))\b|"
                          r"\.(separatorColor|placeholderTextColor|disabledControlTextColor|linkColor|controlTextColor|"
                          r"selectedContentBackgroundColor|unemphasizedSelectedContentBackgroundColor|keyboardFocusIndicatorColor|"
                          r"selectedTextBackgroundColor|findHighlightColor|underPageBackgroundColor|selectedControlColor|"
                          r"selectedMenuItemTextColor|alternateSelectedControlTextColor|gridColor|headerTextColor)\b")
COLOR_LITERAL = re.compile(r"hexLiteral:|\bNSColor\(hex:|\b(NSColor|CGColor|Color)\((srgbRed|red|calibratedRed|deviceRed|"
                           r"displayP3Red|white|calibratedWhite|deviceWhite|hue|calibratedHue|gray):")
# Any color faded by hand: a level is never faded, the recipes' whites and blacks are tokens (`raisedWhite`, `keycapTop`,
# `scrim` …), a tint is `.tint(.faint|.soft|.medium|.strong)`. The codified opacities pass: the frame glass's fill
# (`glassFillOpacity`), the recipes' (`GlassRecipe`), the lines' (`lineOpacity`) and the top bar's band (`ToolbarInk`).
COLOR_FADED = re.compile(r"\.(opacity|withAlphaComponent)\(")
# Colors made by mixing (`blended(withFraction:of:)`, `darken`/`lighten`/`saturate(by:)`), from components in a theme
# struct (`RGBA(r:` / `RGBA(hex:`) or a color space, AppKit's named colors, and plain white or black outside a shadow or
# a mask: each is a color the system didn't give.
COLOR_MADE = re.compile(r"\.(blended\(withFraction|darken\(by|lighten\(by|saturate\(by)|\bRGBA\((r:|hex:)|"
                        r"\b(NSColor|CGColor)\(colorSpace:|"
                        r"\bNSColor\.(gray|red|green|blue|orange|yellow|brown|purple|cyan|magenta|lightGray|darkGray)\b")
COLOR_PLAIN = re.compile(r"\bNSColor\.(white|black)\b|(?<![\w.])\.(white|black)\b(?!\s*\()(?!:)")
# A font's or a symbol's `.black` weight isn't a color: taken out of the line before it's read.
COLOR_WEIGHT = re.compile(r"[wW]eight[^,)]*\.black\b")
COLOR_PLAIN_OK = re.compile(r"[sS]hadow|[mM]ask")
COLOR_FADE_CODIFIED = re.compile(r"[gG]lassFillOpacity|GlassRecipe|lineOpacity|lineStrongOpacity|[pP]lateOpacity|disabledIconOpacity")
# Light's and Dark's written-out backgrounds and the recipe's plain white face: a themed view draws its theme's
# (`palette.levels.background2Glass`, `levels.raised`), or they read as a gray or white patch on a Magic or Personal
# window. Onboarding and sign-in keep neutral glass (design rule C8). Levels "of" a fixed token aren't a theme's.
COLOR_FIXED_LEVEL = re.compile(r"\bNSColor\.(background[1-4](Glass)?|raisedWhite(Hover|Selected)?)\b|"
                               r"(?<![\w.)\]?!])\.(background[1-4](Glass)?|raisedWhite(Hover|Selected)?)\b|"
                               r"\bThemeLevels\.of\(\s*NSColor\.")
COLOR_NEUTRAL_VIEWS = ("DewApp/Onboarding/",)
# An emboss's light with no face: it falls back to Light's white (design rule G2). Every call names the theme's light for
# the face it lies on (`rim: levels.rim(dark:on:)`).
EMBOSS_CALL = re.compile(r"(\w*[Ee]mboss\w*\.update|\.lightImage)\(")
# An icon drawn in the accent: on Magic and Personal the accent is the theme's own color, so an icon takes the words'
# level there (design rule C9): `accentIcon` / `accentAltIcon` (the accent on Light, Dark and System). A glyph on an
# accent fill (`readable(on: accent)`) is the fill's words, not the accent.
ICON_CALL = re.compile(r"\b(SymbolImages\.image|IconGlyph\.draw|ComposerDraw\.symbol)\(")
ICON_ACCENT = re.compile(r"(?<![\w])(?:[\w?!]+\.)*(accent|accentAlt)\b(?!\s*:)(?!\s*\?[^?])")


def colors(rel, lines):
    """Rule 26: a color that isn't the design system's: macOS's label or system colors, or a raw literal."""
    if rel.startswith(COLOR_FREE) or not rel.startswith(COLOR_VIEWS):
        return []
    found = []
    for i, line in enumerate(lines):
        code = code_of(line)
        faded = COLOR_FADED.search(code)
        plain = COLOR_PLAIN.search(COLOR_WEIGHT.sub("", code))
        fixed = None if rel.startswith(COLOR_NEUTRAL_VIEWS) else COLOR_FIXED_LEVEL.search(code)
        hit = (COLOR_SYSTEM.search(code) or COLOR_LITERAL.search(code) or COLOR_MADE.search(code)
               or (faded if faded and not COLOR_FADE_CODIFIED.search(code) else None)
               or (plain if plain and not COLOR_PLAIN_OK.search(code) else None) or fixed)
        if not hit:
            continue
        above = i
        while above > 0 and lines[above - 1].strip(WHITESPACES).startswith("//"):
            above -= 1
        if any("// color:" in l for l in lines[above:i + 1]):
            continue
        if hit is fixed:
            found.append((rel, i + 1, line.strip(WHITESPACES), f"`{hit.group(0)}` is Light's and Dark's fixed value: a themed "
                          "view takes its theme's (`palette.levels.background2Glass`, `levels.raised` …), or says why "
                          "nothing is themed here with `// color: no theme here: <why>`"))
            continue
        found.append((rel, i + 1, line.strip(WHITESPACES), f"`{hit.group(0)}` is not a design-system color: take the token for "
                      "what it is (design rule C18's map: a text level, a background level by state, `line`, a "
                      "role's), or say why it stays with `// color: <why>`"))
    # Every emboss light names its face (design rule G2): a call with no `rim:`, or `rim: nil` with no reason.
    text = "\n".join(code_of(line) for line in lines)
    for match in EMBOSS_CALL.finditer(text):
        end, depth = match.end(), 1
        while depth and end < len(text):
            depth += (text[end] == "(") - (text[end] == ")")
            end += 1
        call = text[match.start():end]
        if "cornerRadius" not in call or "fill:" in call:
            continue
        line_no = text.count("\n", 0, match.start())
        last = text.count("\n", 0, end)
        if any("// color:" in l for l in lines[max(0, line_no - 1):last + 1]):
            continue
        if "rim:" not in call or re.search(r"\brim:\s*nil\b", call):
            found.append((rel, line_no + 1, lines[line_no].strip(WHITESPACES), "an emboss light with no face falls back to "
                          "Light's white on every theme: pass the theme's light for the face it lies on "
                          "(`rim: levels.rim(dark: dark, on: face)`, design rule G2)"))
    # An icon in the accent (design rule C9): `accentIcon`, or a reason.
    if not rel.startswith(COLOR_NEUTRAL_VIEWS):
        for match in ICON_CALL.finditer(text):
            end, depth = match.end(), 1
            while depth and end < len(text):
                depth += (text[end] == "(") - (text[end] == ")")
                end += 1
            call = text[match.start():end]
            color = re.search(r"\bcolor:\s*", call)
            if not color:
                continue
            # The color argument alone: up to its top-level comma or the call's end.
            arg, depth, k = "", 0, color.end()
            while k < len(call) - 1:
                ch = call[k]
                if ch in "([":
                    depth += 1
                elif ch in ")]":
                    depth -= 1
                elif ch == "," and depth == 0:
                    break
                arg += ch
                k += 1
            arg = re.sub(r"\bon:\s*[\w.?!]+", "", arg)
            if not ICON_ACCENT.search(arg):
                continue
            line_no = text.count("\n", 0, match.start())
            last = text.count("\n", 0, end)
            if any("// color:" in l for l in lines[max(0, line_no - 1):last + 1]):
                continue
            found.append((rel, line_no + 1, lines[line_no].strip(WHITESPACES), "an icon in the accent sits in the theme's own "
                          "color on Magic and Personal: take `accentIcon` / `accentAltIcon` (design rule C9), or say why "
                          "with `// color: <why>`"))
    return found


def text_size(rel, lines):
    """A fixed-size font in a folder that follows Text size, or the intro taking it."""
    if rel in TEXT_SIZE_INTRO_FILES:
        return [(rel, i + 1, line.strip(WHITESPACES), "the first-launch intro keeps its own sizes (it plays as designed), "
                 "but this line takes the person's Text size (`DewType.`, or a shared piece without `fixed: true`)")
                for i, line in enumerate(lines)
                if "DewType." in line.split("//")[0]
                or ("WorkspaceRowTile.tint(" in line.split("//")[0]
                    and "fixed: true" not in " ".join(l.split("//")[0] for l in lines[i:i + 4]))]
    if not rel.startswith(TEXT_SIZE_FOLDERS) or rel.startswith(TEXT_SIZE_SKIPPED):
        return []
    found = []
    for i, line in enumerate(lines):
        # A base size handed to DewType (`DewType.height(Metrics.tabPillHeight)`) already follows the size.
        code = re.sub(r"DewType\.(height|icon|size|font)\(\s*Metrics\.\w+", "", line.split("//")[0])
        if not TEXT_SIZE_RAW.search(code):
            continue
        above = lines[i - 1] if i > 0 else ""
        if "// text-size:" in line or "// text-size:" in above:
            continue
        found.append((rel, i + 1, line.strip(WHITESPACES), "a font at a fixed size where Dew's text follows the person's "
                      "Text size: use `DewType.font(_:weight:design:)`, or `DewType.track(_:_:weight:design:)` for a "
                      "label set once; for one that must stay its size (a keycap), add `// text-size: <why>`"))
    return found


# 22. American spelling. A British spelling is a whole word in any case; SPELLINGS says how to make the American one
# from it (lowercase in, lowercase out: `american` puts the case back).
OUR_STEMS = ("colo|behavio|favo|hono|flavo|neighbo|labo|humo|rumo|savo|vapo|endeavo|armo|odo|harbo|vigo|rigo|clamo|"
             "parlo|splendo|tumo|demeano|cando|ardo|fervo|savio|valo")
IZE_STEMS = ("organ|recogn|custom|personal|summar|priorit|optim|minim|maxim|synchron|author|initial|apolog|real|"
             "visual|categor|final|normal|memor|util|special|standard|critic|sanit|local|capital|material|familiar|"
             "character|symbol|central|digit|item|mobil|neutral|penal|stabil|token|vector|serial|random|anonym|"
             "steril|harmon|jeopard|legitim|modern|monet|patron|public|scrutin|sympath|theor|trivial")
LL_STEMS = ("cancel|travel|label|model|signal|level|marshal|total|tunnel|channel|fuel|quarrel|unravel|counsel|jewel|"
            "dial|equal|rival|panel|pedal|shovel|funnel|libel|marvel|parcel|pencil|enamel|duel|bevel|yodel")
RE_ENDS = {"re": "er", "res": "ers", "red": "ered", "ring": "ering"}
UE_ENDS = {"e": "", "es": "s", "ed": "ed", "ing": "ing"}
WORDS = {"whilst": "while", "amongst": "among", "judgement": "judgment", "judgements": "judgments", "learnt": "learned",
         "spelt": "spelled", "enrolment": "enrollment", "enrolments": "enrollments", "fulfil": "fulfill",
         "fulfils": "fulfills", "fulfilment": "fulfillment", "artefact": "artifact", "artefacts": "artifacts",
         "tyre": "tire", "tyres": "tires", "kerb": "curb", "kerbs": "curbs", "storey": "story", "storeys": "stories",
         "cheque": "check", "cheques": "checks", "aeroplane": "airplane", "aeroplanes": "airplanes",
         "jewellery": "jewelry", "skilful": "skillful", "skilfully": "skillfully", "wilful": "willful",
         "wilfully": "willfully", "instalment": "installment", "instalments": "installments", "ageing": "aging",
         "speciality": "specialty", "cosy": "cozy", "programme": "program", "programmes": "programs",
         "licence": "license", "licences": "licenses", "licenced": "licensed", "defence": "defense",
         "defences": "defenses", "offence": "offense", "offences": "offenses"}
SPELLINGS = [
    (r"((?:un|dis|mis)?(?:" + OUR_STEMS + r"))ur(\w*)", lambda m: m[1] + "r" + m[2]),
    (r"((?:un|re|de)?(?:" + IZE_STEMS + r"))is(e|ed|es|ing|er|ers|able|ation|ations)", lambda m: m[1] + "iz" + m[2]),
    (r"((?:para|ana|cata)ly)s(e|ed|er|ers|ing)", lambda m: m[1] + "z" + m[2]),
    (r"((?:epi)?(?:cent|met|lit|theat|fib|calib|somb|lust))(re|res|red|ring)", lambda m: m[1] + RE_ENDS[m[2]]),
    (r"grey(s|ed|ing|er|est|ish|ness|scale)?", lambda m: "gray" + (m[1] or "")),
    (r"((?:" + LL_STEMS + r"))l(ed|ing|er|ers|or|ors)", lambda m: m[1] + m[2]),
    (r"(catalog|dialog|analog)u(e|es|ed|ing)", lambda m: m[1] + UE_ENDS[m[2]]),
    (r"manoeuvr(e|es|ed|ing|able)", lambda m: "maneuver" + {"e": "", "es": "s"}.get(m[1], m[1].lstrip("e"))),
    (r"scepti(c|cs|cal|cally|cism)", lambda m: "skepti" + m[1]),
    (r"practis(e|ed|es|ing)", lambda m: "practic" + m[1]),
    (r"mould(s|ed|ing|y)?", lambda m: "mold" + (m[1] or "")),
    (r"plough(s|ed|ing)?", lambda m: "plow" + (m[1] or "")),
    (r"focuss(ed|es|ing)", lambda m: "focus" + m[1]),
    ("(" + "|".join(sorted(WORDS, key=len, reverse=True)) + ")", lambda m: WORDS[m[1]]),
]
SPELLING_FIXES = [(re.compile(p), fix) for p, fix in SPELLINGS]
BRITISH = re.compile(r"(?i)\b(?:" + "|".join(p for p, _ in SPELLINGS) + r")\b")
# What every British spelling holds, as plain text: a file with none of these, in any case, has nothing for rule 22 to
# read (a regex over every position of every file took most of `make lint`'s time).
BRITISH_PARTS = tuple(sorted({s + "ur" for s in OUR_STEMS.split("|")} | {s + "is" for s in IZE_STEMS.split("|")}
                             | {s + "l" for s in LL_STEMS.split("|")} | {"lys", "grey", "catalogu", "dialogu", "analogu"}
                             | {s + "r" for s in ("cent", "met", "lit", "theat", "fib", "calib", "somb", "lust")}
                             | {"manoeuvr", "scepti", "practis", "mould", "plough", "focuss"} | set(WORDS)))


def has_british_part(text):
    low = text.lower()
    return any(part in low for part in BRITISH_PARTS)
# Outside names that keep their own spelling, as their owners write them.
SPELLING_NAMES = re.compile(r"Open Government Licence|open-government-licence|National Theatre|Digital Theatre|EndeavourOS")
SPELLING_MARK = "lint: spelling-ok"


def american(word):
    """The American spelling of a British `word` BRITISH matched, in its case (`Colour` → `Color`)."""
    low = word.lower()
    for pattern, fix in SPELLING_FIXES:
        m = pattern.fullmatch(low)
        if m:
            out = fix(m)
            break
    else:
        return word
    if word.isupper() and len(word) > 1:
        return out.upper()
    return out[0].upper() + out[1:] if word[0].isupper() else out


def british_words(text, both_pass=True):
    """The British words in `text` (outside names left out), each once; with `both_pass`, not those `text` also holds
    in American (a search keyword list that says both is fine)."""
    if not has_british_part(text):
        return []
    text = SPELLING_NAMES.sub("", text)
    low = text.lower()
    out = []
    for m in BRITISH.finditer(text):
        word = m.group(0)
        if (not both_pass or re.search(r"\b" + re.escape(american(word).lower()) + r"\b", low) is None) and word not in out:
            out.append(word)
    return out


# Runs swift_pieces copies as they are: in code, up to a comment, string, parenthesis or line's start; in a literal, up
# to its end, an escape or the line's end.
CODE_PLAIN = re.compile(r'[^/#"()\n]*')
STRING_PLAIN = re.compile(r'[^"\\\n#]*')


def swift_pieces(text):
    """(line, first line, kind, text) for each piece of Swift source, 0-based lines: `literal` (one piece per line of
    a string literal, interpolations (`\\(…)`) left out but read as code), `comment` (a `//` comment, or a line of a
    block comment, nested ones too) and `code` (the rest of a line). `first line` is the line a literal starts on (a
    piece's own line otherwise)."""
    out, buf, code = [], [], []
    stack = [["code", 0, 0, 0]]  # kind, #s, open parens (code) or first line (a literal)
    i, n, line = 0, len(text), 0

    def flush():
        if buf:
            out.append((line, stack[-1][3], "literal", "".join(buf)))
            buf.clear()

    def flush_code():
        if code:
            out.append((line, line, "code", "".join(code)))
            code.clear()

    while i < n:
        top, c = stack[-1], text[i]
        if top[0] == "code":
            if text.startswith("//", i):
                j = text.find("\n", i)
                j = n if j < 0 else j
                out.append((line, line, "comment", text[i:j]))
                i = j
                continue
            if text.startswith("/*", i):
                depth, j = 1, i + 2
                while j < n and depth:
                    if text.startswith("/*", j):
                        depth, j = depth + 1, j + 2
                    elif text.startswith("*/", j):
                        depth, j = depth - 1, j + 2
                    else:
                        j += 1
                for k, part in enumerate(text[i:j].split("\n")):
                    out.append((line + k, line + k, "comment", part))
                line += text.count("\n", i, j)
                i = j
                continue
            if c in '#"':
                m = re.compile(r'(#*)("""|")').match(text, i)
                if m:
                    stack.append(["mstr" if m.group(2) == '"""' else "str", len(m.group(1)), 0, line])
                    i = m.end()
                    code.append(" ")
                    if stack[-1][0] == "mstr" and text.startswith("\n", i):
                        flush_code()
                        line, i = line + 1, i + 1
                    continue
            elif c == "(":
                top[2] += 1
            elif c == ")":
                if len(stack) > 1 and top[2] == 0:
                    stack.pop()
                    i += 1
                    continue
                top[2] -= 1
            elif c == "\n":
                flush_code()
                line += 1
                i += 1
                continue
            code.append(c)
            i += 1
            m = CODE_PLAIN.match(text, i)
            if m.end() > i:
                code.append(m.group(0))
                i = m.end()
            continue
        closing = ('"""' if top[0] == "mstr" else '"') + "#" * top[1]
        if text.startswith(closing, i):
            flush()
            stack.pop()
            i += len(closing)
            continue
        escape = "\\" + "#" * top[1]
        if text.startswith(escape, i):
            j = i + len(escape)
            if text.startswith("(", j):
                flush()
                stack.append(["code", 0, 0, 0])
                code.append(" ")
                i = j + 1
                continue
            if text.startswith("\n", j):  # a multi-line literal's line that goes on (`\` at its end)
                flush()
                flush_code()
                line += 1
            else:
                buf.append(" ")  # `\n`, `\"`: not a letter of a word
            i = j + 1
            continue
        if c == "\n":
            flush()
            flush_code()
            line += 1
            if top[0] == "str":  # an unclosed literal: read on as code
                stack.pop()
            i += 1
            continue
        buf.append(c)
        i += 1
        m = STRING_PLAIN.match(text, i)
        if m.end() > i:
            buf.append(m.group(0))
            i = m.end()
    flush()
    flush_code()
    return out


def swift_literals(text):
    """(line, first line, text) for each piece of string-literal text in Swift source (`swift_pieces`)."""
    return [(at, first, piece) for at, first, kind, piece in swift_pieces(text) if kind == "literal"]


# Names in code keep Apple's "cancelled" (`Task.isCancelled`, `URLError.cancelled`, `CancellationError`) beside them;
# what people read says "canceled".
CODE_KEEPS = re.compile(r"(?i)^cancell(ed|ing)$")
IDENT_PART = re.compile(r"[A-Z]+(?=[A-Z][a-z])|[A-Z]?[a-z]+|[A-Z]+")


@functools.lru_cache(maxsize=None)
def british_part(part):
    """Whether a name's part is a British spelling a name may not keep (names repeat: asked once each)."""
    return bool(BRITISH.fullmatch(part)) and not CODE_KEEPS.match(part)


def british_names(code):
    """The British parts of the names in a piece of code (`maxGlassColour` → `Colour`), Apple's "cancelled" left out."""
    out = []
    for m in re.finditer(r"[A-Za-z_][A-Za-z0-9_]*", code):
        for part in IDENT_PART.findall(m.group(0)):
            if british_part(part) and part not in out:
                out.append(part)
    return out


def spelling_marked(lines, at, first):
    """Whether line `at` or the comment lines right above line `first` carry `// lint: spelling-ok`."""
    if SPELLING_MARK in lines[at]:
        return True
    above = first - 1
    if SPELLING_MARK in lines[first]:
        return True
    while above >= 0 and lines[above].strip(WHITESPACES).startswith("//"):
        if SPELLING_MARK in lines[above]:
            return True
        above -= 1
    return False


def british_spelling(rel, lines):
    """Rule 22: a British spelling in Swift (a name, a comment, a string literal), or in a Help page's text."""
    why = ("British spelling {words}: say {american} (American spelling, like the rest of Dew). An outside name keeps "
           f"its own; a stored key, wire value or file name that must stay says why with `// {SPELLING_MARK} <why>`")
    found = []
    if rel.endswith(".md"):
        for i, line in enumerate(lines):
            words = [] if OLD_NAME_KEYWORDS.match(line) else british_words(line, both_pass=False)
            if words:
                found.append((rel, i + 1, line.strip(WHITESPACES), why.format(
                    words=", ".join(words), american=", ".join(american(w) for w in words))))
        return found
    text = "\n".join(lines)
    if not has_british_part(text):
        return []
    by_line = {}
    for at, first, kind, piece in swift_pieces(text):
        if kind == "code":
            words = british_names(piece)
        elif kind == "comment":  # a name in backticks is code's, the rest prose
            words = british_words(re.sub(r"`[^`]*`", " ", piece), both_pass=False)
            words += [w for w in british_names(" ".join(re.findall(r"`([^`]*)`", piece))) if w not in words]
        else:
            words = british_words(piece)
        if not words or spelling_marked(lines, at, first):
            continue
        got = by_line.setdefault(at, [])
        got += [w for w in words if w not in got]
    for at in sorted(by_line):
        words = by_line[at]
        found.append((rel, at + 1, lines[at].strip(WHITESPACES), why.format(
            words=", ".join(words), american=", ".join(american(w) for w in words))))
    return found


def load_known(root):
    """Counter of (path, code line) from scripts/lint-known.txt and, when the checkout has it,
    Private/scripts/lint-known.txt: `<path from Sources>: <code, trimmed>`; # starts a comment. Each entry covers one
    finding: a second identical line in the same file needs its own entry."""
    return read_known(os.path.join(root, KNOWN)) + read_known(os.path.join(root, PRIVATE_KNOWN))


def read_known(path):
    """One known list's entries, as load_known counts them; none when the file isn't there."""
    known = collections.Counter()
    if not os.path.exists(path):
        return known
    for raw in read_lines(path):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        rel, sep, code = line.partition(": ")
        if sep:
            known[(rel.strip(), code.strip())] += 1
    return known


def lint(root, min_files=MIN_FILES, min_marks=MIN_MARKS, glass_lists=None):
    """(findings, known findings, unused known entries, problems, files, marks). Problems are floors not reached.
    Rule 15's lists, and rule 16's intro files and floor, describe this script's own checkout, so they're checked
    there only (or with `glass_lists` given: rule 15 against those)."""
    sources = os.path.join(root, "Sources")
    # Private/Sources (docs/public-repo.md) is the same app's code, laid out the same way: every rule reads it too.
    trees = [t for t in (sources, os.path.join(root, PRIVATE_SOURCES)) if os.path.isdir(t)]
    where = {rel: tree for tree in reversed(trees) for rel in swift_files(tree)}
    files = sorted(where)
    own = os.path.realpath(root) == os.path.realpath(REPO)
    findings, strict, marks, lengths, texts = [], [], 0, 0, {}
    for rel in files:
        lines = read_lines(os.path.join(where[rel], rel))
        texts[rel] = "\n".join(lines)
        findings += tooltips(rel, lines)
        findings += button_menus(rel, lines)
        findings += panel_keys(rel, lines)
        findings += test_switches(rel, lines)
        findings += harness_depth(rel)
        findings += harness_local_types(rel, lines)
        findings += harness_import(rel, lines)
        findings += animated_panel_writes(rel, lines)
        findings += glass_cuts(rel, lines)
        findings += old_style_name(rel, lines)
        findings += label_dots(rel, lines)
        findings += british_spelling(rel, lines)
        n, found = motion(rel, lines)
        lengths += n
        strict += found
        findings += swiftui_imports(rel, lines)
        findings += float16(rel, lines)
        findings += file_path_lookups(rel, lines)
        findings += real_input(rel, lines)
        findings += arm64_only(rel, lines)
        findings += element_enabled(rel, lines)
        findings += text_size(rel, lines)
        findings += colors(rel, lines)
        n, found = pointer_actions(rel, lines)
        marks += n
        findings += found
    for tree in trees:
        for rel in text_files(tree):
            text_lines = read_lines(os.path.join(tree, rel))
            findings += old_style_name(rel, text_lines)
            if rel.endswith(".md"):
                findings += british_spelling(rel, text_lines)
    if own or glass_lists is not None:
        strict += clear_glass(texts, glass_lists)
    for tests_dir in (TESTS_DIR, "Private/" + TESTS_DIR):
        tests = os.path.join(root, tests_dir)
        for rel in (swift_files(tests) if os.path.isdir(tests) else []):
            test_lines = read_lines(os.path.join(tests, rel))
            findings += swiftui_imports("../" + tests_dir + "/" + rel, test_lines)
            findings += british_spelling("../" + tests_dir + "/" + rel, test_lines)
            findings += float16("../" + tests_dir + "/" + rel, test_lines)
            findings += file_path_lookups("../" + tests_dir + "/" + rel, test_lines)
            findings += real_input("../" + tests_dir + "/" + rel, test_lines)
            findings += uuid_suite_names("../" + tests_dir + "/" + rel, test_lines)
    problems = []
    if own:
        problems += [f"{rel} is gone: take it off MOTION_INTRO_FILES (rule 16)" for rel in MOTION_INTRO_FILES if rel not in texts]
        if lengths <= MOTION_MIN_LENGTHS:
            problems.append(f"found {lengths} animation lengths under {sources}, expected more than {MOTION_MIN_LENGTHS}")
    if len(files) <= min_files:
        problems.append(f"read {len(files)} .swift files under {sources}, expected more than {min_files}: is that the checkout?")
    if marks <= min_marks:
        problems.append(f"found {marks} `{MARK.strip()}` marks under {sources}, expected more than {min_marks}")
    known = load_known(root)
    left = collections.Counter(known)
    new, old = [], []
    for f in findings:
        key = (f[0], f[2])
        if left[key] > 0:
            left[key] -= 1
            old.append(f)
        else:
            new.append(f)
    # Rules 15 and 16 aren't silenced by the known list: their own lists in this script are the only way out, as the
    # unit tests they replaced had none.
    new += strict
    unused = sorted((k[0], k[1], n, known[k]) for k, n in left.items() if n > 0)
    return new, old, unused, problems, len(files), marks


def drm_routes(root):
    """Rule 7: the committed DRM routing table matches the list (only for this script's own checkout)."""
    if os.path.realpath(root) != os.path.realpath(REPO):
        return []
    import importlib.util
    spec = importlib.util.spec_from_file_location("dew_drm_routes", os.path.join(REPO, "scripts/generate-drm-routes.py"))
    gen = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(gen)
    return [] if gen.main(["--check", "--quiet"]) == 0 else ["the DRM routing table is stale (scripts/generate-drm-routes.py)"]


# Rule 17: the only font files outside Private/ and site/, each under an open license (Licenses/manual.json).
OPEN_FONTS = {"Sources/DewCore/DesignSystem/Resources/Fonts/PressStart2P-Regular.ttf"}  # SIL Open Font License


def brand_font_tracked(root):
    """Rule 17: no tracked font file outside Private/ and site/ but the openly licensed ones (OPEN_FONTS), so the
    licensed brand font can't be tracked outside Private/ under any name or form (.ttf, .woff2 and so on)."""
    proc = subprocess.run(["git", "-C", root, "ls-files", "-z"], capture_output=True)
    if proc.returncode != 0:
        return []
    tracked = [name.decode("utf-8", "replace") for name in proc.stdout.split(b"\0") if name]
    fonts = (".ttf", ".otf", ".ttc", ".woff", ".woff2")
    # Private/ never goes public, and site/ (dewbrowser.com's source) isn't published with the app.
    return [f"{name} is a font file outside Private/ and not an openly licensed one: keep licensed fonts under Private/, "
            "or add an open one to OPEN_FONTS with its licence (rule 17)"
            for name in tracked if not name.startswith(("Private/", "site/"))
            and name.lower().endswith(fonts) and name not in OPEN_FONTS]


def private_names(root):
    """Rules 18 and 20: public files name nothing only Private/ declares, and point into it only at its hooks."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("dew_public_private", os.path.join(REPO, "scripts/check-public-private.py"))
    check = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(check)
    return [f"{rel}:{line}: names {name}, which only {where} declares (docs/public-repo.md, rule 18)"
            for rel, line, name, where in check.findings(root)] + \
        [f"{rel}:{line}: points into the private side ({what}): name the hook, not the private file or doc "
         "(docs/public-repo.md, rule 20)" for rel, line, what in check.pointer_findings(root)]


LANG_SAMPLE_HELPER = "Sources/Helper/helper_app.mm"
LANG_SAMPLE_SWIFT = "Sources/DewCore/Engine/PageLanguageSample.swift"


def lang_sample_scripts(root):
    """Rule 19: the helper's `kLangSampleScript` is `PageLanguageSample.script` (a Swift multi-line string, indented
    two spaces)."""
    try:
        with open(os.path.join(root, LANG_SAMPLE_HELPER), encoding="utf-8") as f:
            helper = f.read()
        with open(os.path.join(root, LANG_SAMPLE_SWIFT), encoding="utf-8") as f:
            swift = f.read()
    except FileNotFoundError:
        return []
    h = re.search(r'kLangSampleScript\[\] = R"JS\((.*?)\)JS";', helper, re.S)
    w = re.search(r'public static let script = """\n(.*?)\n  """', swift, re.S)
    if not h or not w:
        return [f"rule 19: kLangSampleScript ({LANG_SAMPLE_HELPER}) or PageLanguageSample.script ({LANG_SAMPLE_SWIFT}) "
                "is gone: update lint.py with them"]
    script = "\n".join(line[2:] if line.startswith("  ") else line for line in w.group(1).split("\n"))
    if h.group(1) != script:
        return [f"rule 19: kLangSampleScript ({LANG_SAMPLE_HELPER}) differs from PageLanguageSample.script "
                f"({LANG_SAMPLE_SWIFT}): copy the Swift one into the helper"]
    return []


WIDTH_FIT_SWIFT = "Sources/DewCore/Engine/PageWidthFitScript.swift"


def width_fit_scripts(root):
    """Rule 22: the helper's `kPageWidthFit` is `PageWidthFitScript.script` (a Swift raw multi-line string, indented two
    spaces), which a WebKit page runs."""
    try:
        with open(os.path.join(root, LANG_SAMPLE_HELPER), encoding="utf-8") as f:
            helper = f.read()
        with open(os.path.join(root, WIDTH_FIT_SWIFT), encoding="utf-8") as f:
            swift = f.read()
    except FileNotFoundError:
        return []
    h = re.search(r'kPageWidthFit\[\] = R"JS\((.*?)\)JS";', helper, re.S)
    w = re.search(r'public static let script = #"""\n(.*?)\n  """#', swift, re.S)
    if not h or not w:
        return [f"rule 22: kPageWidthFit ({LANG_SAMPLE_HELPER}) or PageWidthFitScript.script ({WIDTH_FIT_SWIFT}) "
                "is gone: update lint.py with them"]
    script = "\n".join(line[2:] if line.startswith("  ") else line for line in w.group(1).split("\n"))
    if h.group(1) != script:
        return [f"rule 22: kPageWidthFit ({LANG_SAMPLE_HELPER}) differs from PageWidthFitScript.script "
                f"({WIDTH_FIT_SWIFT}): change both together"]
    return []


LEARNED_FILE = "Sources/DewCore/Persistence/AppDatabase.swift"
LEARNED_CALL = re.compile(r"\btry applyLearnedRecords\(db, keys: (\w+)\)")
LEARNED_LIST = re.compile(r"\blearnedRecordSets: \[String\] = \[(.*?)\n\s*\]", re.S)


def learned_record_sets(root):
    """Rule 21: the migrations' `applyLearnedRecords` keys are `learnedRecordSets`, in order."""
    path = os.path.join(root, LEARNED_FILE)
    if not os.path.exists(path):
        return []
    text = "\n".join(code_of(line) for line in read_lines(path))
    calls = LEARNED_CALL.findall(text)
    found = LEARNED_LIST.search(text)
    listed = re.findall(r"\b(\w+)\s*,", found.group(1)) if found else []
    if not calls or not found:
        return [f"{LEARNED_FILE}: no `applyLearnedRecords(db, keys:)` calls or no `learnedRecordSets` list found (rule 21)"]
    if calls != listed:
        return [f"{LEARNED_FILE}: `learnedRecordSets` is {listed}, but the migrations apply again {calls}: each migration's "
                f"keys go at the end of the list, in the same change (rule 21)"]
    return []


# 27. Timing tests: (tests root, its targets' folders, source folder) per repository, each root with its own list. A
# list covers its own repository's tests, so public's never names a private one; the private tests see public's helpers
# and sources too, as their build does.
TIMING_LIST = "timing-tests.txt"
TIMING_ROOTS = (
    (TESTS_DIR, ("DewCoreTests", "DewEngineTests"), "Sources"),
    ("Private/" + TESTS_DIR, ("DewCoreTests",), PRIVATE_SOURCES),
)
TIMING_CLOCK = re.compile(
    r"\bDate\(\)|\bDate\.now\b|\.timeIntervalSinceNow\b|\bDate\(timeIntervalSinceNow:|\bContinuousClock\b|"
    r"\bSuspendingClock\b|\bDispatchTime\.now\(\)|\bCFAbsoluteTimeGetCurrent\(\)|\bsystemUptime\b|\bmach_absolute_time\(\)|"
    r"\bclock_gettime(?:_nsec_np)?\(|\bgetrusage\(|\bCACurrentMediaTime\(\)|\buptimeNanoseconds\b|\bthread_info\(|"
    r"/\*page clock\*/")
TIMING_PAGE_CLOCK = re.compile(r"\bperformance\.now\(\)|\bDate\.now\(\)")  # in a page script's string
TIMING_RETURNS = re.compile(r"->\s*[^{]*\b(?:TimeInterval|Duration|Clocks?|Instant|CFAbsoluteTime|UInt64)\b")
TIMING_WORD = re.compile(r"\.(?:seconds|milliseconds)\(|\b(?:elapsed\w*|took|delay|duration|wall|cpu|longestSlice|latency"
                         r"|p\d\d|median)\b")
TIMING_TYPE = re.compile(r"^\s*" + DECL_PREFIX + r"(?:class|struct|enum|actor|extension)\s+([A-Za-z_][\w.]*)")
TIMING_FUNC = re.compile(r"^\s*(?:@[\w.]+(?:\([^)]*\))?\s+)*(?:(?:public|internal|private|fileprivate|static|class|final|"
                         r"override|nonisolated|mutating)\s+)*func\s+(\w+)\s*(\(\))?")
TIMING_DECL = re.compile(r"\b(?:func|class|struct|enum|actor)\s+(\w+)")
TIMING_ASSIGN = re.compile(r"(?:\b(?:let|var)\s+|^\s*|;\s*)(\(?[\w, ]+\)?)\s*(?::\s*[^=]+?)?\s*=(?!=)\s*(.+)")
# A clock read handed over as a labeled argument (`LocalPageError(time: Date(), …)`) makes a fixture, not a time.
TIMING_STAMP = re.compile(r"\b\w+:\s*(?:Date\(\)|Date\.now)(?![.\w(])")
TIMING_ORDER_ASSERT = re.compile(r"\bXCTAssert(?:LessThan|LessThanOrEqual|GreaterThan|GreaterThanOrEqual)\s*\(")
TIMING_EQUAL_ASSERT = re.compile(r"\bXCTAssertEqual\s*\(")
TIMING_BOOL_ASSERT = re.compile(r"\bXCTAssert(?:True|False)?\s*\(")
TIMING_ORDER = re.compile(r"[^<>=!-]([<>]=?)[^<>=]")
TIMING_LABEL = re.compile(r"\b(?:\w*[Tt]imeout|deadline|\w*Deadline|grace|\w*Grace|\w+Wait)\s*:\s*")
TIMING_WAITS = {"wait", "fulfillment", "waitForExpectations", "asyncAfter", "sleep", "usleep", "expectation", "XCTWaiter"}
TIMING_NUMBER = r"([0-9][0-9_]*(?:\.[0-9]+)?(?:\s*\*\s*[0-9][0-9_]*(?:\.[0-9]+)?)*)"  # `2 * 60` too
TIMING_VALUES = (
    (re.compile(r"\.?(?:Duration\.)?seconds\(" + TIMING_NUMBER + r"\)"), 1),
    (re.compile(r"\.?(?:Duration\.)?milliseconds\(" + TIMING_NUMBER + r"\)"), 0.001),
    (re.compile(r"Date\(\)\.addingTimeInterval\(" + TIMING_NUMBER + r"\)"), 1),
    (re.compile(r"Date\(timeIntervalSinceNow:\s*" + TIMING_NUMBER + r"\)"), 1),
    (re.compile(r"\.now\(\)\s*\+\s*" + TIMING_NUMBER + r"\b"), 1),
    (re.compile(r"(?:\.now|ContinuousClock\.now)\s*\+\s*\.seconds\(" + TIMING_NUMBER + r"\)"), 1),
    (re.compile(r"(?:\.now|ContinuousClock\.now)\s*\+\s*\.milliseconds\(" + TIMING_NUMBER + r"\)"), 0.001),
    (re.compile(TIMING_NUMBER + r"(?=\s*(?:[,)\]}]|$))"), 1),
)
TIMING_NOT = "// not timing:"
TIMING_OBJC_CLASS = re.compile(r"^@implementation\s+(\w+)")
TIMING_OBJC_TEST = re.compile(r"^-\s*\(void\)\s*(test\w*)\s*\{?\s*$")


def timing_code(lines):
    """Each line's code, without its comments and string literals; a page script's clock read in a literal is kept as
    `/*page clock*/` at the line's end."""
    out, page = [""] * len(lines), [""] * len(lines)
    for at, _, kind, piece in swift_pieces("\n".join(lines)):
        if kind == "code":
            out[at] += piece
        elif kind == "literal" and TIMING_PAGE_CLOCK.search(piece):
            page[at] = " /*page clock*/"
    return [code + clock for code, clock in zip(out, page)]


def timing_functions(codes):
    """(type, name, takes nothing, first line, last line) of each function with a body: `type` is the type a member is
    declared in at the file's top level, else None."""
    out, open_bodies, pending, depth, top, parens = [], [], None, 0, None, 0
    for i, code in enumerate(codes):
        if depth == 0:
            m = TIMING_TYPE.match(code)
            top = m.group(1).rsplit(".", 1)[-1] if m else top  # `extension Module.ATests`: ATests
        m = TIMING_FUNC.match(code)
        if m:
            pending, parens = (m.group(1), bool(m.group(2)), top if depth == 1 else None, depth, i), 0
        for c in code:
            if c in "([":
                parens += 1
            elif c in ")]":
                parens -= 1
            elif c == "{":
                if pending and parens <= 0 and depth == pending[3]:
                    open_bodies.append(pending)
                    pending = None
                depth += 1
            elif c == "}":
                depth -= 1
                if pending and depth < pending[3]:
                    pending = None  # a requirement without a body
                if open_bodies and depth == open_bodies[-1][3]:
                    name, bare, owner, _, start = open_bodies.pop()
                    out.append((owner, name, bare, start, i))
    return out


def timing_call(text, at):
    """The name of the function whose argument list `at` is in, or None."""
    depth = 0
    for j in range(at - 1, -1, -1):
        if text[j] in ")]}":
            depth += 1
        elif text[j] in "([{":
            if depth == 0:
                m = re.search(r"([\w.]+)\s*$", text[:j]) if text[j] == "(" else None
                return m.group(1).split(".")[-1] if m else None
            depth -= 1
    return None


def timing_args(text, start):
    """The arguments of the call whose `(` is at `start`, split at its own commas."""
    args, depth, begin = [], 0, start + 1
    for j in range(start, len(text)):
        if text[j] in "([{":
            depth += 1
        elif text[j] in ")]}":
            depth -= 1
            if depth == 0:
                return args + [text[begin:j]]
        elif text[j] == "," and depth == 1:
            args.append(text[begin:j])
            begin = j + 1
    return args + [text[begin:]]


def timing_seconds(text):
    """The seconds a deadline argument's value gives, or None when it isn't a constant this reads."""
    for pattern, unit in TIMING_VALUES:
        m = pattern.match(text)
        if m:
            return timing_product(m.group(1)) * unit
    return None


def timing_product(text):
    """The value of a number, or of numbers multiplied (`2 * 60`)."""
    return functools.reduce(lambda a, b: a * b, (float(x.replace("_", "")) for x in text.split("*")), 1.0)


def timing_long_bound(args):
    """An ordering assert whose bound is a minute or more on seconds (a `.timeIntervalSince(` difference, or a
    `.seconds(…)` / `.minutes(…)` / `.hours(…)` bound): no slow Mac reaches it."""
    pair = [a.strip() for a in args[:2]]
    for k, part in enumerate(pair):
        if re.fullmatch(r"\.?(?:minutes|hours)\(.*\)", part):
            return True
        m = re.fullmatch(r"\.?seconds\(([0-9_. *]+)\)", part) or re.fullmatch(r"([0-9_. *]+)", part)
        if not m or not re.fullmatch(r"[0-9_.]+(?:\s*\*\s*[0-9_.]+)*", m.group(1).strip()):
            continue
        value = timing_product(m.group(1))
        seconds = part.startswith((".seconds", "seconds")) or "timeIntervalSince" in pair[1 - k]
        if seconds and value >= 60:
            return True
    return False


def timing_scan(files, sources_declared):
    """{id: (path, line, why)} for the tests in `files` that time something, and {id: (path, line, opted out)} for every
    test. `files` is [(path, target, lines, codes, functions, own)]: the scope's files, `own` marking the list's own."""
    test_declared = {name for *_, codes, _, _ in files for code in codes for name in TIMING_DECL.findall(code)}
    test_only = test_declared - sources_declared
    helpers = {name for _, _, _, codes, funcs, _ in files for owner, name, _, start, end in funcs
               if not name.startswith("test") and TIMING_RETURNS.search(codes[start])
               and TIMING_CLOCK.search("\n".join(codes[start + 1:end + 1]))}
    helper_call = re.compile(r"\b(?:" + "|".join(map(re.escape, sorted(helpers))) + r")\s*[({]") if helpers else None
    timed, tests = {}, {}
    for path, target, lines, codes, funcs, own in files:
        if not own:
            continue
        for owner, name, bare, start, end in funcs:
            if not (owner and bare and name.startswith("test")):
                continue
            test_id = f"{target}/{owner}/{name}"
            above = start
            while above > 0 and lines[above - 1].strip().startswith(("//", "@")):  # its comment lines and attributes
                above -= 1
            marks = [line for line in lines[above:start + 1] if TIMING_NOT in line]
            opted = any(line.split(TIMING_NOT, 1)[1].strip() for line in marks)
            tests[test_id] = (path, start + 1, opted)
            body = codes[start + 1:end + 1]
            text = "\n".join(body)
            reads = bool(TIMING_CLOCK.search(text) or (helper_call and helper_call.search(text)))
            names = set()

            def timey(t):
                return bool(TIMING_CLOCK.search(t) or (helper_call and helper_call.search(t)) or ".timeIntervalSince(" in t
                            or (reads and TIMING_WORD.search(t))
                            or (names and re.search(r"\b(?:" + "|".join(map(re.escape, sorted(names))) + r")\b", t)))

            while reads:
                more = {n for line in body for m in TIMING_ASSIGN.finditer(line) for n in re.findall(r"\w+", m.group(1))
                        if n not in names and n not in ("let", "var", "_") and timey(TIMING_STAMP.sub("", m.group(2)))}
                if not more:
                    break
                names |= more
            why = None
            for m in list(TIMING_ORDER_ASSERT.finditer(text)) + list(TIMING_BOOL_ASSERT.finditer(text)):
                args = timing_args(text, m.end() - 1)
                ordered = TIMING_ORDER_ASSERT.match(m.group(0)) or TIMING_ORDER.search(args[0])
                if ordered and timey(",".join(args[:2])) and not timing_long_bound(args):
                    why = why or "asserts a bound on a time it measured: `" + " ".join(m.group(0).split()) + \
                        ", ".join(" ".join(a.split()) for a in args[:2])[:80] + ")`"
            for m in TIMING_EQUAL_ASSERT.finditer(text):
                args = timing_args(text, m.end() - 1)
                within = [timing_seconds(a.strip()[len("accuracy:"):].strip()) for a in args[2:]
                          if a.strip().startswith("accuracy:")]
                pair = ",".join(args[:2])
                if reads and within and (within[0] is None or within[0] < 60) and (
                        ".timeIntervalSince(" in pair or TIMING_CLOCK.search(pair)):
                    why = why or "asserts a time it measured to within `" + " ".join(m.group(0).split()) + \
                        ", ".join(" ".join(a.split()) for a in args[:3])[:80] + ")`"
            for m in TIMING_LABEL.finditer(text):
                call = timing_call(text, m.start())
                value = timing_seconds(text[m.end():])
                if call and call not in TIMING_WAITS and call not in test_only and value is not None and 0 < value <= 5:
                    why = why or f"gives `{call}` a deadline of {value:g} s (`{m.group(0).strip()} …`)"
            if why:
                timed[test_id] = (path, start + 1, why)
    return timed, tests


def timing_objc_tests(path, target, lines):
    """{id: (path, line, opted out)} of the test methods in an Objective-C test file: `- (void)test…` inside
    `@implementation Class`. These are listed by hand; the scan reads only Swift."""
    tests, owner = {}, None
    for i, line in enumerate(lines):
        m = TIMING_OBJC_CLASS.match(line)
        if m:
            owner = m.group(1)
        elif line.startswith("@end"):
            owner = None
        m = TIMING_OBJC_TEST.match(line)
        if owner and m:
            above = i
            while above > 0 and lines[above - 1].strip().startswith("//"):
                above -= 1
            marks = [text for text in lines[above:i + 1] if TIMING_NOT in text]
            tests[f"{target}/{owner}/{m.group(1)}"] = (path, i + 1, any(t.split(TIMING_NOT, 1)[1].strip() for t in marks))
    return tests


def timing_list(path):
    """[(line, id)] of a timing list, or None when there's no list. Read as the test run reads it: `#` starts a comment
    anywhere on a line, the id is the line's first word, and a trailing `()` is dropped."""
    if not os.path.exists(path):
        return None
    out = []
    for n, raw in enumerate(read_lines(path), 1):
        words = raw.split("#", 1)[0].split()
        if words:
            out.append((n, words[0].removesuffix("()")))
    return out


def timing_tests(root):
    """Rule 27: every test that times something is in its repository's list, every listed id names a test, and no
    listed test says it isn't timing."""
    problems, scope, sources_declared = [], [], set()
    for tests_root, targets, sources_rel in TIMING_ROOTS:
        list_rel = f"{tests_root}/{TIMING_LIST}"
        trees = [f"{tests_root}/{t}" for t in targets if os.path.isdir(os.path.join(root, tests_root, t))]
        if not trees:
            continue
        sources = os.path.join(root, sources_rel)
        for rel in (swift_files(sources) if os.path.isdir(sources) else []):
            if not rel.startswith(HARNESS_ROOT):  # the E2E harness isn't what the unit tests test
                for line in read_lines(os.path.join(sources, rel)):
                    sources_declared.update(TIMING_DECL.findall(code_of(line)))
        scope = [(p, t, ls, cs, fs, False) for p, t, ls, cs, fs, _ in scope]
        for tree in trees:
            for rel in swift_files(os.path.join(root, tree)):
                lines = read_lines(os.path.join(root, tree, rel))
                codes = timing_code(lines)
                scope.append((f"{tree}/{rel}", tree.rsplit("/", 1)[-1], lines, codes, timing_functions(codes), True))
        timed, tests = timing_scan(scope, sources_declared)
        for tree in trees:
            for folder, dirs, files in os.walk(os.path.join(root, tree)):
                dirs.sort()
                for name in sorted(files):
                    if name.endswith((".m", ".mm")):
                        rel = os.path.relpath(os.path.join(folder, name), root).replace(os.sep, "/")
                        tests.update(timing_objc_tests(rel, tree.rsplit("/", 1)[-1], read_lines(os.path.join(root, rel))))
        listed = timing_list(os.path.join(root, list_rel))
        if listed is None:
            problems.append(f"{list_rel} is missing: list the tests that time something there, one Target/Class/testName "
                            "a line (rule 27)")
            listed = []
        seen = set()
        for n, test_id in listed:
            if test_id in seen:
                problems.append(f"{list_rel}:{n}: {test_id} is listed twice (rule 27)")
            seen.add(test_id)
            if test_id not in tests:
                problems.append(f"{list_rel}:{n}: {test_id} names no test under {', '.join(trees)}: take it off, or "
                                "correct it to Target/Class/testName (rule 27)")
            elif tests[test_id][2]:
                path, line, _ = tests[test_id]
                problems.append(f"{path}:{line}: {test_id} is in {list_rel} and says `{TIMING_NOT}`: one or the other "
                                "(rule 27)")
        for test_id, (path, line, why) in sorted(timed.items()):
            if test_id not in seen and not tests[test_id][2]:
                problems.append(f"{path}:{line}: {test_id} {why}, but isn't in {list_rel}: add it there, or say "
                                f"`{TIMING_NOT} <why>` above the function (rule 27)")
    return problems


def main(argv=None):
    parser = argparse.ArgumentParser(description="Dew's source-text rules (no system tooltips, pointer-action marks, "
                                                 "no `.dewPlain` on button-style menus, keyboard-taking panels take the keyboard where "
                                                 "`PanelKeyboard` decides, test switches only through TestLaunch, no harness file deeper than "
                                                 "Release leaves out, no SwiftUI, "
                                                 "no type declared in a harness function body, harness files import the app guarded, the shortcut style "
                                                 "never called Traditional, no label ending in an ellipsis, every clear-glass site listed, "
                                                 "every animation length through Motion, no brand font outside Private/, American spelling, no Float16, "
                                                 "no Apple-silicon-only code).")
    parser.add_argument("--root", default=REPO, help="the checkout (default: this script's)")
    args = parser.parse_args(argv)
    new, old, unused, problems, nfiles, nmarks = lint(args.root)
    for rel, line, code, why in new:
        print(f"{os.path.normpath("Sources/" + rel)}:{line}: {why}\n    {code[:120]}")
    private_known = read_known(os.path.join(args.root, PRIVATE_KNOWN))

    def where(rel, code):
        return PRIVATE_KNOWN if (rel, code.strip()) in private_known else KNOWN

    for rel, line, code, _ in old:
        print(f"known (in {where(rel, code)}, not counted): {os.path.normpath("Sources/" + rel)}:{line}: {code[:120]}")
    for rel, code, spare, listed in unused:
        if spare < listed:
            print(f"note: {where(rel, code)} lists Sources/{rel}: {code[:80]} {listed} times and it matches "
                  f"{listed - spare}: take {spare} off")
        else:
            print(f"note: {where(rel, code)} lists Sources/{rel}: {code[:80]}, which is gone or fixed now: take it off "
                  "the list")
    problems += drm_routes(args.root)
    problems += brand_font_tracked(args.root)
    problems += private_names(args.root)
    problems += lang_sample_scripts(args.root)
    problems += width_fit_scripts(args.root)
    problems += learned_record_sets(args.root)
    problems += timing_tests(args.root)
    for problem in problems:
        print(f"lint: {problem}")
    ok = not new and not problems
    print(f"lint: {'ok' if ok else 'FAILED'}: {nfiles} .swift files, {nmarks} pointer-action marks, "
          f"{len(new)} findings{f', {len(old)} known' if old else ''}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
