#!/bin/zsh
# The AppKit twin's "no SwiftUI" gate on a built bundle: every Mach-O in the app
# (ours, Sparkle, SQLCipher, CEF, the helpers, `dew`) must neither link SwiftUI, SwiftUICore or AttributeGraph
# (`otool -L`) nor import a symbol from them (`nm -u`, Swift-mangled names of those modules). The source side (no twin
# file imports SwiftUI or Charts) is scripts/twin-sources.py --check.
#   scripts/twin-no-swiftui.sh <path/to/Dew.app> [--report]   --report: list offenders, exit 0 (today's app, step 0)
set -u
APP="${1:?usage: twin-no-swiftui.sh <app> [--report]}"
REPORT="${2:-}"
[[ -d "$APP" ]] || { print -u2 "no such app: $APP"; exit 2; }

bad=0 checked=0
LINKS='/(SwiftUI|SwiftUICore|AttributeGraph)\.framework/'
# Swift symbols of those modules: s7SwiftUI / s11SwiftUICore (and $s… forms), and AttributeGraph's AG… C API.
SYMS='(\$?s7SwiftUI|\$?s11SwiftUICore|_AGGraph|_AGAttribute|_AGSubgraph)'
while IFS= read -r -d '' f; do
  file -b "$f" | grep -q 'Mach-O' || continue
  checked=$((checked + 1))
  links=$(otool -L "$f" 2>/dev/null | tail -n +2 | grep -E "$LINKS")
  syms=$(nm -u "$f" 2>/dev/null | grep -E "$SYMS" | head -5)
  if [[ -n "$links" || -n "$syms" ]]; then
    bad=$((bad + 1))
    print "SwiftUI in: ${f#$APP/}"
    [[ -n "$links" ]] && print "$links" | sed 's/^/    links /'
    [[ -n "$syms" ]] && print "$syms" | sed 's/^/    uses  /'
  fi
done < <(find "$APP" -type f \( -perm -u+x -o -name '*.dylib' \) -print0)

print "checked $checked Mach-O files in ${APP:t}; $bad use SwiftUI"
[[ "$REPORT" == --report ]] && exit 0
(( bad == 0 ))
