#!/usr/bin/env python3
"""`make lint`: the rules that need the source text alone, checked on Linux or the Mac with no build.

1. No system tooltips. Every tooltip in the app is Dew's own and follows the new design: no source file brings
   back macOS's `.help` tooltip or an AppKit `toolTip`. The menu bar
   item keeps macOS's (AgentStatusItem.swift, and the AppKit twin's TwinAgentStatusItem.swift: it sits in the system's
   menu bar, beside every other app's). Use `.dewToolTip`. Was DewToolTipSourceTests.testNoSystemTooltipsInTheSources.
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
   folder peek are non-activating panels: made key while Dew is behind another app, they take the Mac's keyboard
   without bringing Dew forward, so they take it only as `PanelKeyboard` decides.
   In a file that shows one of them, every `makeKey()`, `makeKeyAndOrderFront(` or `makeKeyWindow()`
   carries `// Key: <why>` on its line or in the comment lines right above it: `// Key: PanelKeyboard decided` at
   those panels' own show (DewPopover.swift, QuickSearch.swift, FolderPeek+SwiftUI.swift, nowhere else), or why the
   window it makes key isn't one of them (a regular window, one that has the keyboard already).

5. The test harness's launch switches are read only through `TestLaunch` (Sources/DewCore/Launch/TestLaunch.swift),
   which a build without the harness turns into constants. Outside Sources/DewApp/Testing and that file, no code has a
   `"--e2e…"`, `"--ui-…"`, `"selftest-…"` or `"perf-…"` string, no line reading the process's arguments
   (`ProcessInfo.processInfo.arguments`, `CommandLine.arguments`) has a string starting e2e, ui-, selftest or perf, and
   none reads one dashless the way `LaunchOptions.parse` hands it on: a `case "e2e…"` / `case "ui-…"`, or
   `passthroughSwitches["e2e…"]` / `["ui-…"]` / `.keys.contains("ui-…")`.
6. No harness file sits deeper than `Sources/DewApp/Testing/*/*` (or the AppKit twin's `Sources/DewTwin/Testing/*/*`):
   Release leaves out exactly those two levels (project.yml's `DEW_HARNESS_EXCLUDES_Release`, Config/Twin.xcconfig's
   for the twin; Xcode's `*` stops at `/`), so a deeper file would ship.
7. The DRM routing table (Sources/DewCore/Engine/WebKitRouting/DRMRouteList.swift) is what docs/drm/drm-sites.json
   compiles to (`scripts/generate-drm-routes.py --check`: the list's lint and generator, docs/drm/README.md). Checked
   for the checkout's own root only.
8. Once the AppKit twin lives on main, `scripts/twin-sources.py
   --lint`: twin.yml is current (a Swift file added, renamed or removed, or its `import SwiftUI` changed, needs it
   regenerated), no twin file imports SwiftUI, no open type, and every commit that changes a file the twin leaves out
   has its line in the twin's ledger (`ported in`, `n/a: <why>` or `pending`). Nothing on a main without the
   twin, or on the twin's own branch (its gate is `--check --strict`).
9. Not run by `make lint` (run it by hand after adding icons, ~4 s): every SF Symbol the sources draw is on the twin's
   outline tables' name list (`tools/twin-symbols/names.py --check`),
   so a symbol main starts drawing can't miss TwinSymbolOutlines-26/27.txt unseen (the AppKit twin would draw it as
   AppKit's bitmap, on macOS 27 a point off SwiftUI's frame; 25 such names slipped in between 19 and 26 Nov). Scanned:
   the code (not comments or multi-line strings) of every .swift under Sources/DewCore, DewShared, DewTwinCore, DewApp
   and DewTwin, plus names.py's built set (`"\\(n).circle.fill"` …). An SF Symbol is a name in macOS 26's own names and
   aliases (tools/twin-symbols/sf-symbols-26.txt.gz). Many are English words ("pause", "return", "left"), so a one-word
   name counts only where it is drawn: the value of a symbol call site (`systemName:`, `systemSymbolName:`,
   `systemImage:`, `symbol:`, `icon:`, `.symbol(`, `TwinSymbols.image(`, a `…Symbol(` initializer …, either ternary
   branch), beside a dotted symbol in a list, ternary or dictionary's values, or returned from a property or function
   named for a symbol, icon, glyph or image; a dotted name counts anywhere in code. Not seen: names put together at run
   time beyond `"base\\(flag ? "a" : "b")"` and the built set, a one-word name passed through a plain variable, names
   new in macOS 27. A listed name the tables leave out by design passes, and a word that isn't an icon can go on the list
   without remaking the tables. Checked for the checkout's own tools.
10. No harness function body declares a type (`struct`, `enum`, `class`, `actor`) under Sources/DewApp/Testing or
   Sources/DewTwin/Testing: it goes at file scope, `private`. Every build type-checks the app module's declarations
   (Swift's emit-module job), and that job skips function bodies only when they declare no type, so one local
   `final class Flag` kept a whole 3,000-line suite function, closures and all, in every build. Hoisting the suites'
   102 local types took a one-line edit's emit-module, in today's app and the twin, from 50–110 s to 19–38 s (a test Mac,
   2026-11-26, the range moving with the host's load). A type nested in a type or an extension is fine. Text inside
   `\"\"\"` strings (the suites' JavaScript) and `/* */` comments isn't code.
11. Every harness file (Sources/DewApp/Testing, Sources/DewTwin/Testing) sees the app through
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

15. Every clear-glass site is listed with its reason: a setting of `maxGlassOverDesktop` or `maxGlassOverFrostedUnderlay`
   that isn't a literal `false` (an `.environment(…)` over several lines too, an assignment, an argument), and in the
   AppKit app `overDesktop` / `maxGlassOverDesktop` / `overFrostedUnderlay` and a `.clear` kind made outside the glass's
   own choice. The lists (CLEAR_OVER_THE_FRAME and the rest, below) hold the file, the type the site sits in and how many
   sites that type has, so a new site, even in a listed file, is a choice made there; a site over Dew's own content lays
   a `MaxGlassFrameUnderlay` under itself. Comments and strings aren't sites. Was MaxGlassClearGlassListTests and
   MaxGlassClearGlassListTwinTests, whose scanners this ports rule for rule. The lists are this checkout's, so checked
   for its own root only.
16. Every animation length goes through `Motion` (`AnimationPolicy`, a `Motion` helper) or says why it plays as designed
   (`// motion: <why>` on its line or the one above), and the first-launch intro's files take nothing from `Motion`. Was
   the two source scans of MotionCoverageTests (its intro-timing test stays there).

All read every `.swift` under Sources/. The run fails when it reads 100 files or fewer, or finds 50 marks or fewer (the
tests' floors), so a wrong root can't pass by reading nothing.

scripts/lint-known.txt lists findings main has on purpose until their own fix lands: they print as "known" and don't
fail the run. An entry is the finding's path and its code line, so it follows the line if the file moves around it.
One entry per finding: list a repeated line once per copy. Rules 15 and 16 can't be listed there: their own lists
here are the only way out.

Run: python3 scripts/lint.py [--root <checkout>]   (exit 0 clean, 1 findings, 2 usage)
Tests: python3 -m unittest discover -s scripts/tests
"""
import argparse
import collections
import os
import re
import subprocess
import sys
import unicodedata

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KNOWN = "scripts/lint-known.txt"

# Swift's `.whitespaces`: tabs and the Unicode space separators, not newlines or carriage returns.
WHITESPACES = "\t" + "".join(c for c in map(chr, range(0x3000 + 1)) if unicodedata.category(c) == "Zs")

MIN_FILES = 100  # more than this many .swift files, as testNoSystemTooltipsInTheSources had it
MIN_MARKS = 50   # more than this many marks, as testEveryPointerHandlerSaysWhichActionItIs has it

# 1. Tooltips.
TOOLTIP_NEEDLES = (".help(", ".toolTip =", ".toolTip=", "addToolTip(")
TOOLTIP_ALLOWED_FILES = ("AgentStatusItem.swift", "TwinAgentStatusItem.swift")  # the twin's menu bar item is the same item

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
KEY_DECIDED_FILES = ("DewCore/UI/Popover/DewPopover.swift", "DewApp/Window/QuickSearch.swift", "DewApp/Sidebar/FolderPeek+SwiftUI.swift",
                     # the AppKit twin's own popover and folder peek (the same panels)
                     "DewTwin/Support/DewPopover+Twin.swift", "DewTwin/Sidebar/TwinFolderPeek.swift")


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
# 6. Harness depth: Release leaves out `Testing/*` and `Testing/*/*` (project.yml), nothing deeper.
HARNESS_ROOT = "DewApp/Testing/"
# The AppKit twin's own harness (Config/Twin.xcconfig's DEW_HARNESS_EXCLUDES_Release), left out of its Release the same way.
HARNESS_ROOTS = (HARNESS_ROOT, "DewTwin/Testing/")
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
    # The AppKit app's: its buttons and options (`TextButton`, `TwinModalOption`, …), Settings' `.button(title:)` and
    # `TwinSettingsButton.make`, a suggestion list's rows, and a field's placeholder.
    r'\b\w+(Button|Option)\((id: "[^"]*", )?title: "', r'\.(button|make)\((app: \w+, )?title: "',
    r'\.Row\(icon: "[^"]*", title: "', r'\bslimButton\(\s*"', r'\bplaceholderString = "',
]))
TRAILING_DOTS = ("…", "...")
# 14. ...unless the "…" means "you finish it" (a question's start) or "and so on" (a list, with a comma).
SENTENCE_START = re.compile(r"^(How|What|Why|Where|When|Who|Which|Can|Should|Is|Are|Do|Does|A way to)\b")


def keeps_dots(text):
    """A label whose "…" isn't a dialog's: a question the person finishes, or a list that goes on."""
    return bool(SENTENCE_START.match(text)) or "," in text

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
FLIP_READ_SCOPE = ("DewTwinCore/MaxGlass/", "DewTwin/Support/DewPopover+Twin.swift")
# A popover's colour painted by anyone but the popover: it goes through `DewPopoverFill.paint`.
POPOVER_PAINT = re.compile(r"\b(superview\??|frameView)\.layer\??\.(backgroundColor|masksToBounds)\s*=[^=]")


def glass_cuts(rel, lines):
    """In the AppKit app: a glass cut by a guessed way up, a read of a layer's flip where glass and popovers are cut,
    or a popover's colour painted on its frame by the content."""
    if not (rel.startswith("DewTwin/") or rel.startswith("DewTwinCore/")):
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
        if rel != "DewTwin/Support/DewPopover+Twin.swift" and POPOVER_PAINT.search(code):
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


# 15. Clear glass, site by site. Our glass is clear where it's marked `maxGlassOverDesktop` (`MaxGlassModifier`; the
# AppKit app's `overDesktop`, `TwinMaxGlassView`) in a window lying over the desktop picture: only its fill is drawn, and
# whatever Dew draws under it reads through at 35 % (light) / 15 % (dark). That's right only where nothing but the frame
# (or the desktop) can ever be under it. Over Dew's own rows or pages the surface lays the frame's own picture under
# itself first (`MaxGlassFrameUnderlay`; without it the open workspace row lets the page rows read
# through) and is clear only where that underlay can show (`MaxGlassFrameUnderlay.canShow`), live glass otherwise.
# Every site is listed below: (file from Sources, the type it sits in, nested types joined by ".") → (how many sites
# that type has, why). A new site, even in a file already listed, is a choice made here (a per-file string match
# would let multiline, conditional and second sites through). On screen: the E2E
# `glass legibility:` table (UIGlassLegibilityTests), in both apps.

# Today's app (every Sources file outside DewTwin*): sites with only the frame (or the desktop) under their clear glass.
CLEAR_OVER_THE_FRAME = {
    ("DewApp/Shell/RootView.swift", "RootView"): (1, "the frame itself, the window's bottom layer"),
    ("DewApp/Account/SignInCard.swift", "SignInCard"): (1, "the sign-in card is the window, right on the desktop"),
    ("DewApp/Onboarding/SetupPieces.swift", "SetupCard"): (1, "the setup card is the window, right on the desktop"),
    ("DewApp/Content/NewPage/NewPageBackgroundView.swift", "IncognitoNewPageView"):
        (1, "the incognito new page: the page card's own background, on the frame"),
    ("DewApp/Sidebar/Rows/Embossed.swift", "EmbossedCardBackground"):
        (1, "the sidebar's cards (update, crash note, now playing): laid in the column, they push the list up; in a "
            "mini-window there's no picture, so live"),
    ("DewApp/Sidebar/WorkspaceRow/WorkspaceRowTitleView.swift", "WorkspaceTitleBubbleArtwork"):
        (1, "the workspace title's circle, round its own icon in the title row"),
    ("DewApp/Updates/UpdateReadyCard.swift", "EmbossedGlassCircle"): (1, "the update card's arrow, on the card"),
}
# Sites that float over Dew's content yet may be clear, because their surface lays the frame's own picture under itself
# (`MaxGlassFrameUnderlay()` in the file) and is clear only where it can show (`MaxGlassFrameUnderlay.canShow(`).
CLEAR_OVER_ITS_UNDERLAY = {
    ("DewApp/Sidebar/WorkspaceRow/WorkspaceRowView.swift", "WorkspaceRowRestBackground"):
        (1, "the open workspace row at rest, over the page rows (its drip's material is a fill over the same underlay)"),
}
# Sites whose glass lies on the new page's frosted picture (`maxGlassOverFrostedUnderlay`) and so draws its fill alone.
CLEAR_OVER_THE_FROSTED_PICTURE = {
    ("DewApp/Sidebar/Rows/Embossed.swift", "EmbossedCardBackground"):
        (1, "cards and chips on a frosted page (Agents' pages, a Dew Agent chat's tab): the picture under them is already "
            "blurred 28 pt under its veil, and the transcript is masked clear before it reaches the composer (review "
            "2026-11-25)"),
}
# The AppKit app (Sources/DewTwin, DewTwinCore): its glass is kind `.clear` where it's marked
# `overDesktop` (or `maxGlassOverDesktop` on a `TwinPanelGlass`), or `overFrostedUnderlay`, or a `.clear` kind is made
# outside the glass's own choice.
TWIN_CLEAR_OVER_THE_FRAME = {
    ("DewTwin/Shell/TwinFrameBackground.swift", "TwinFrameBackground"):
        (2, "the frame itself and its focus glass, the window's bottom layer (today's RootView)"),
    ("DewTwin/Shell/TwinContentPages.swift", "TwinIncognitoNewPage"):
        (1, "the incognito new page: the page card's own background, on the frame"),
    ("DewTwin/Group456/TwinSetupPieces.swift", "TwinSetupCard"):
        (1, "the setup card is the window, right on the desktop (the shell is hidden under it)"),
    ("DewTwin/Group456/TwinSignInIntro.swift", "TwinSignInIntroGlass"):
        (2, "the sign-in card is the window, right on the desktop (its rest and its glass); its dark frost comes in over "
            "the intro's ripple sheet only during the intro, which stays as it is"),
    ("DewTwin/Sidebar/TwinUpdateReadyCard.swift", "TwinEmbossedCard"):
        (2, "the sidebar's embossed cards (update, its restart circle, crash note): laid in the column, they push the list "
            "up; in a mini-window there's no picture, so live. And over the new page's frosted picture "
            "(`overFrostedUnderlay`: the Agents hub's cards and chips): the page under it is "
            "blurred already, and the transcript is masked clear before the composer, so its fill alone (Reduce "
            "Transparency keeps the flat colour)"),
    ("DewTwin/Sidebar/TwinNowPlayingCard.swift", "TwinNowPlayingCard"): (1, "the player card, laid in the column under the list"),
    ("DewTwin/Group2/TwinWorkspaceRowTitle.swift", "TwinWorkspaceRowTitle.Bubble"):
        (1, "the workspace title's circle, round its own icon in the title row"),
}
TWIN_CLEAR_OVER_ITS_UNDERLAY = {
    ("DewTwin/Group2/TwinWorkspaceRowView.swift", "TwinWorkspaceRowView.RestBackground"):
        (1, "the open workspace row at rest, over the page rows (its drip's material is a fill over the same underlay)"),
}
# The glass's own machinery: not a surface, each read for what it passes on.
TWIN_GLASS_MACHINERY = {
    ("DewTwin/Support/TwinGlass.swift", "TwinMaxGlassView"):
        (3, "the choice itself (`wanted`): no glass for --dew-glass=off, clear for a marked glass in a backed window, and "
            "clear on a picture the page has already frosted (`overFrostedUnderlay`) unless Reduce Transparency is on"),
    ("DewTwin/Shell/TwinPanelGlass.swift", "TwinPanelGlass"):
        (1, "passes the panel's own maxGlassOverDesktop to its glass: its sites are the maxGlassOverDesktop sites listed here"),
}
TWIN_ROOTS = ("DewTwin/", "DewTwinCore/")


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


def clear_glass_sites(text, mark="maxGlassOverDesktop"):
    """Today's app's sites of `mark` in Swift source, in order: (offset, anchor, form). A site is any setting of the
    mark that isn't a literal `false`: `.environment(\\.<mark>, …)` (over several lines too), `….<mark> = …` (not `==`),
    or `<mark>: …` as an argument (a property's type, `: Bool`, isn't one)."""
    s = stripped(text)
    anchor = glass_anchors(s)

    def value(m):
        return " ".join(m.group(1).split())

    found = []
    for pattern, form in ((r"\.environment\(\s*\\\." + mark + r"\s*,\s*([^)]*?)\s*\)", "environment {}"),
                          (r"\b" + mark + r"\s*=(?!=)\s*([^\n;{}]*)", "= {}"),
                          (r"\b" + mark + r"\s*:\s*([^\n,)]*)", ": {}")):
        for m in re.finditer(pattern, s):
            v = value(m)
            if v == "false" or (form == ": {}" and v.startswith("Bool")):
                continue
            found.append((m.start(), anchor(m.start()), form.format(v)))
    return sorted(found)


TWIN_GLASS_ASSIGNMENT = re.compile(r"\b(overDesktop|maxGlassOverDesktop|overFrostedUnderlay)\s*=(?!=)\s*([^\n;{}]*)")
TWIN_GLASS_LABEL = re.compile(r"\b(overDesktop|maxGlassOverDesktop)\s*:\s*([^\n,)]*)")
TWIN_GLASS_KIND = re.compile(r"\bKind\s*\.\s*clear\b|\bkind\s*=\s*\.clear\b")
TWIN_GLASS_RETURNED = re.compile(r"\breturn\s+\.clear\b")  # inside the glass itself: its choice of kind


def twin_clear_glass_sites(text):
    """The AppKit app's sites in Swift source, in order: (offset, anchor, form). `x.overDesktop = …` (not `==`, over
    several lines too, `maxGlassOverDesktop` and `overFrostedUnderlay` too), `overDesktop: …` as an argument (a
    parameter's type, `: Bool`, isn't one), a `.clear` kind named outright, and `return .clear` in `TwinMaxGlassView`."""
    s = stripped(text)
    anchor = glass_anchors(s)
    found = []
    for m in TWIN_GLASS_ASSIGNMENT.finditer(s):
        v = m.group(2).strip()
        if v != "false":
            found.append((m.start(), anchor(m.start()), f"{m.group(1)} = {v}"))
    for m in TWIN_GLASS_LABEL.finditer(s):
        v = m.group(2).strip()
        if v != "false" and not v.startswith("Bool"):
            found.append((m.start(), anchor(m.start()), f"{m.group(1)}: {v}"))
    for m in TWIN_GLASS_KIND.finditer(s):
        found.append((m.start(), anchor(m.start()), "kind .clear"))
    for m in TWIN_GLASS_RETURNED.finditer(s):
        a = anchor(m.start())
        if "TwinMaxGlassView" in a.split("."):
            found.append((m.start(), a, "kind .clear"))
    return sorted(found)


def clear_glass(texts, lists=None):
    """Rule 15 over `texts` ({path from Sources: text}, every .swift file): a site no list holds, a place whose count
    isn't its listed one, a listed place with no site, and an over-its-underlay place without its underlay. `lists`:
    (frame, underlay, frosted, twin frame, twin underlay, twin machinery), the module's own by default."""
    frame, underlay, frosted, twin_frame, twin_underlay, machinery = lists or (
        CLEAR_OVER_THE_FRAME, CLEAR_OVER_ITS_UNDERLAY, CLEAR_OVER_THE_FROSTED_PICTURE,
        TWIN_CLEAR_OVER_THE_FRAME, TWIN_CLEAR_OVER_ITS_UNDERLAY, TWIN_GLASS_MACHINERY)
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

    def todays(rel):
        return not rel.startswith("DewTwin")

    def twins(rel):
        return rel.startswith(TWIN_ROOTS)

    add_clear = ("list it as over the frame only if nothing but the frame can ever be under it, else leave the glass live "
                 "(glass on glass) or lay a MaxGlassFrameUnderlay under it and list it as over its underlay, and add the "
                 "surface to the E2E glass legibility table")
    check((todays, clear_glass_sites, ["maxGlassOverDesktop"]), {**underlay, **frame}, "clear glass", add_clear)
    check((todays, lambda text: clear_glass_sites(text, "maxGlassOverFrostedUnderlay"), ["maxGlassOverFrostedUnderlay"]), frosted,
          "glass without its backdrop over a frosted picture",
          "list it as over the frosted picture only if what's under it is the frosted picture alone")
    check((twins, twin_clear_glass_sites, ["overDesktop", "OverDesktop", "overFrostedUnderlay", ".clear"]), {**machinery, **twin_underlay, **twin_frame}, "the AppKit app's clear glass",
          add_clear)
    for place in sorted({**underlay, **twin_underlay}):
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
    "DewApp/Onboarding/GlassIntro.swift", "DewApp/Onboarding/GlassIntroShader.swift", "DewApp/Onboarding/SignInIntroShader.swift",
    "DewApp/Onboarding/Intro/IntroStage.swift", "DewApp/Onboarding/Intro/SignInIntro.swift", "DewApp/Account/SignInCard.swift",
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


def load_known(root):
    """Counter of (path, code line) from scripts/lint-known.txt: `<path from Sources>: <code, trimmed>`; # starts a
    comment. Each entry covers one finding: a second identical line in the same file needs its own entry."""
    known = collections.Counter()
    path = os.path.join(root, KNOWN)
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
        n, found = motion(rel, lines)
        lengths += n
        strict += found
        n, found = pointer_actions(rel, lines)
        marks += n
        findings += found
    for tree in trees:
        for rel in text_files(tree):
            findings += old_style_name(rel, read_lines(os.path.join(tree, rel)))
    if own or glass_lists is not None:
        strict += clear_glass(texts, glass_lists)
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


def twin_ledger(root):
    """Rule 8: the AppKit twin's main-resident check, from the checkout's own scripts/twin-sources.py (nothing without
    the twin, or while it lives on its branch)."""
    script = os.path.join(root, "scripts", "twin-sources.py")
    if not os.path.exists(script) or not os.path.exists(os.path.join(root, "twin.yml")):
        return []
    proc = subprocess.run([sys.executable, script, "--lint"], capture_output=True, text=True)
    if proc.returncode == 0:
        return []
    lines = [line for line in proc.stderr.splitlines() if line.strip()] or [f"exit {proc.returncode}"]
    return ["twin: " + (line[len("error: "):] if line.startswith("error: ") else line) for line in lines]


def twin_symbols(root):
    """Rule 9: every SF Symbol named in Sources is on the twin's outline tables' name list (the checkout's own
    tools/twin-symbols/names.py --check; nothing without it)."""
    script = os.path.join(root, "tools", "twin-symbols", "names.py")
    if not os.path.exists(script):
        return []
    proc = subprocess.run([sys.executable, script, "--check", root], capture_output=True, text=True)
    if proc.returncode == 0:
        return []
    lines = [line for line in (proc.stdout + proc.stderr).splitlines() if line.strip()] or [f"exit {proc.returncode}"]
    return ["twin symbols: " + line for line in lines]


def main(argv=None):
    parser = argparse.ArgumentParser(description="Dew's source-text rules (no system tooltips, pointer-action marks, "
                                                 "no `.dewPlain` on button-style menus, keyboard-taking panels take the keyboard where "
                                                 "`PanelKeyboard` decides, test switches only through TestLaunch, no harness file deeper than "
                                                 "Release leaves out, the twin's ledger, every SF Symbol on the twin's outline tables' name list, "
                                                 "no type declared in a harness function body, harness files import the app guarded, the shortcut style "
                                                 "never called Traditional, no label ending in an ellipsis, every clear-glass site listed, "
                                                 "every animation length through Motion).")
    parser.add_argument("--root", default=REPO, help="the checkout (default: this script's)")
    args = parser.parse_args(argv)
    new, old, unused, problems, nfiles, nmarks = lint(args.root)
    for rel, line, code, why in new:
        print(f"Sources/{rel}:{line}: {why}\n    {code[:120]}")
    for rel, line, code, _ in old:
        print(f"known (in {KNOWN}, not counted): Sources/{rel}:{line}: {code[:120]}")
    for rel, code, spare, listed in unused:
        if spare < listed:
            print(f"note: {KNOWN} lists Sources/{rel}: {code[:80]} {listed} times and it matches "
                  f"{listed - spare}: take {spare} off")
        else:
            print(f"note: {KNOWN} lists Sources/{rel}: {code[:80]}, which is gone or fixed now: take it off the list")
    problems += drm_routes(args.root)
    problems += twin_ledger(args.root)
    # Rule 9 isn't run here: a source-text scan can't tell every drawn symbol from a word (it can still err both
    # ways), a false failure would block other PRs, and it costs ~4 s a run.
    for problem in problems:
        print(f"lint: {problem}")
    ok = not new and not problems
    print(f"lint: {'ok' if ok else 'FAILED'}: {nfiles} .swift files, {nmarks} pointer-action marks, "
          f"{len(new)} findings{f', {len(old)} known' if old else ''}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
