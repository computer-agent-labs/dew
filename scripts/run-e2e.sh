#!/bin/zsh
# Dew E2E: build, start the fixture server, run the in-app runner under the GUI lock, collect results.
#
# Usage: scripts/run-e2e.sh [SPEC] [options]
#   SPEC            selftest | engine | ui | perf | all | relaunch | covered-windows | "engine/popup*" | "engine,selftest"
#                   (default: all)
#                   relaunch = three launches on one profile: persist-write, persist-verify, quit-clean (real ⌘Q;
#                   the script asserts exit ≤ 10 s and no crash report for the pid)
#                   window-relaunch = four launches on one profile: a seed leaves two windows at known frames, then
#                   three relaunches check they come back unmoved, the active one key, the shell laid out for its window
#                   sidebar-stuck-relaunch = four launches on one profile: a seed leaves a long workspace scrolled to its
#                   page in front (its line and New Page stuck on top), then three relaunches check the pages under them
#                   are hidden from the first frame; all runs the seed as its third launch
#                   sidebar-relaunch = three launches on one profile: drag the sidebar to 255 pt and close the window,
#                   collapse it and ⌘Q, then reopen it: the width comes back each time
#                   quit-marks = the quit timing pass: seven launches on one profile with DEW_QUIT_MARKS=1, a seed with
#                   ten live pages, then six that find them back and quit via ⌘Q (Tests/E2E/tools/quit-split.mjs reads them)
#                   quit-stress = fifty launches, a fresh profile each, quit via ⌘Q with two DevTools windows,
#                   Picture in Picture, a page loading, a download and an extension's service worker under way; odd
#                   ones with quit-clean's windows, even ones with quit-two-windows' (each checked as those are)
#                   launch-stress-b1 … -b4 = 25 launches each (of 100), a fresh profile each, that wait for the main
#                   window and check the early database prefetch started under the malloc zone the app ends with
#                   (DEW_LAUNCH_SERIAL=1 in DEW_E2E_APP_ENV: that nothing started early); a launch past --timeout
#                   (default 90 s here) is sampled (hang-sample.txt) and ended, and the next launch goes on
#                   launch-lock-unavailable = one launch whose profile lock can't be taken (a folder where
#                   Dew.lock goes): it must read its database serially, with no early start
#                   account-migration = two launches on one profile: account-migration-seed (data as a build from
#                   before accounts keeps it, --account-data=off), then account-migration-verify (this build's update
#                   with --account-data: everything is in the account's folder and profiles)
#                   webkit-store-relaunch = three launches on one profile: webkit-store-write (a protected-video page
#                   makes a profile's WebKit store), then webkit-store-delete (no WebKit page yet, Delete Profile),
#                   then webkit-store-deleted (relaunched: the store's folder hasn't come back); pass
#                   --extra "--webkit-store-team=E2ETEST" for the app group's folder
#                   webkit-store-group = four launches on one profile: webkit-store-group-old (no app group: a
#                   page's HttpOnly cookie in WebKit's own place), webkit-store-group-move (an app group claimed,
#                   --webkit-store-team: the store moves into the group's folder, the cookie comes along),
#                   webkit-store-group-kept (relaunched: both cookies and local storage kept; Delete Profile clears
#                   the store), webkit-store-group-gone (relaunched: the deleted store's folder is removed)
#                   webkit-cookie-relaunch = two launches on one profile: webkit-cookie-write (a WebKit page sets a
#                   cookie), then webkit-cookie-read (no WebKit page yet: the store lists it and keeps an imported one);
#                   pass --extra "--webkit-store-team=E2ETEST" for the app group's folder
#                   webkit-cookie-relaunch-move = the same, the write in WebKit's own place and the read with an app
#                   group claimed: the store moves into the group's folder before the read's first use of it
#                   sync-webkit-cookies-relaunch = two launches on one profile: sync-webkit-cookies-seed (a WebKit
#                   page's cookie goes up, and another's sign-out there just before the quit), then
#                   sync-webkit-cookies-relaunched (no WebKit page yet: the first cookie check opens WebKit's store and
#                   sends the sign-out)
#                   sync-cookies-at-quit = two launches on one profile: sync-cookies-at-quit-seed (a WebKit page and a
#                   Chromium page sign out just before a real quit), then sync-cookies-at-quit-check (both sign-outs
#                   reached the mock at the quit, before the second launch began)
#                   media-merge-relaunch = two launches on one profile with account data: media-merge-seed (a
#                   microphone Never kept in a separate-cookies workspace's profile only), then media-merge-verify
#                   (that workspace's page shown: the Never is the site's row)
#                   after-show-restored = two launches on one profile: after-show-restored-seed (a web page in front),
#                   then "ui/after show: a restored web page*", which restores it
#                   extensions-first-frame = three launches on one profile: extensions-first-frame-seed (the probe
#                   extension pinned), then extensions-first-frame-check (the pin and the puzzle drawn as the window
#                   first shows, before the engine lists the extensions), then extensions-first-frame-removed (one
#                   removed while Dew wasn't running leaves the bar once listed; early clicks)
#                   webkit-blocker-relaunch = two launches on one profile: webkit-blocker-relaunch-seed (uBlock Origin
#                   Lite installed, blocking on a WebKit page), then webkit-blocker-relaunch-back (it blocks again, and a
#                   pause and resume of a site take effect at once)
#                   engine-guard = three launches on one profile, all with --engine-data-guard: engine-guard-write
#                   (a fresh root starts and Engine.json holds this build's Chromium, written before Chromium's first
#                   file), engine-guard-kill (a fresh root again, SIGKILLed the moment Engine.json appears; judged by
#                   Tests/E2E/tools/engine-guard-kill.py: the file is whole and holds this major), then engine-guard-refuse
#                   (the script sets Engine.json to a newer major; judged from outside by
#                   Tests/E2E/tools/engine-guard-refusal.py: no engine, the alert on screen (and in front, run in front
#                   with --no-activate), a SIGTERM ends the app; pressing Quit is a hand check)
#                   dew-agent-crash = two launches on one profile: dew-agent-crash-write (a Dew Agent run mid-step, its run journal
#                   written; the test asks for the kill and the script SIGKILLs the app: no quit, no save on the way out),
#                   then dew-agent-crash-verify (the chat comes back from its journal with what was cut off and Continue,
#                   and nothing resumes by itself; "Continue agents after restarts" off)
#                   dew-agent-restart = two launches on one profile, that setting on: dew-agent-restart-write (a run mid-step, a
#                   chat on its card, an allowed "Place order" whose step is still going; then the SIGKILL), then
#                   dew-agent-restart-verify (the run carries on by itself, the card waits, the order asks the person to
#                   check first and carries on on their "I checked. Carry on", placed once)
#                   dew-agent-quit = three launches on one profile, that setting on: dew-agent-quit-write (a run mid-step when Dew
#                   quits), dew-agent-quit-verify (it carries on by itself; then more are mid-step at the SIGKILL), then
#                   dew-agent-quit-crashed (those carry on too, but for one whose step may have gone out)
#                   setup-kept = five launches on one profile, Tips on: onboarding's Set Up with Dew kept across a quit
#                   (setup-kept-ready: its plan written; setup-kept-restore: back as Ready at the tour's step, quit there;
#                   setup-kept-at-step: Ready there at once, then a run left going; setup-kept-fresh: the run starts
#                   again by itself, the two-launch end drops it, and one is stopped; setup-kept-stopped: nothing again)
# Options:
#   --no-build      use the existing build
#   --app APP       test this exact packaged app (implies --no-build)
#   --release       ReleaseE2E configuration: Release with the test harness compiled in (default Debug)
#   --mock          force the MockBrowserEngine (--mock-engine)
#   --no-capture    do not pass --in-process-gpu (production GPU mode; pixel checks are skipped)
#   --screen-capture  pass --e2e-screen-capture: tests may also capture the screen (a region, other apps' windows), not
#                   only Dew's own windows. Off by default: on macOS 27 that raises the Screen Recording request or the
#                   "bypass the system private window picker" prompt, which takes the keyboard. DEW_E2E_SCREEN_CAPTURE=1
#                   in this script's environment does the same.
#   --timeout SEC   timeout for each app launch (default: 20 s for each test it runs, at least 900 s; the count comes
#                   from the runner's progress once its first test starts, so a full ui run of 429 tests gets 8580 s)
#   --extra "ARGS"  extra app arguments (space separated)
#   --keep-profile  keep the throwaway --user-data-dir
#   --profile DIR   run on a PRIVATE CLONE of a real profile (e.g. someone's imported SigmaOS data): the whole
#                   directory (pages, Chromium cookies / extensions / site data) is APFS-cloned into a private temp dir
#                   with its preferences suite, never reset, and deleted afterwards. The source must not be open.
#   --open          open the artifacts folder afterwards
#   --screenshots-appear-active  background mode draws Dew as in front, for captures that are for people (shots in a PR
#                   or a write-up): Dew's own reads of key window, main window and app-active say yes (app:
#                   --e2e-screenshots-appear-active). Never for tests that check focus or activity (refused with
#                   --foreground-tests only). It also takes the stills --shots takes
#   --shots         take the pictures for people (light and dark stills of the same screen),
#                   which a routine run skips with their theme flips and waits (app: --e2e-shots); --screen-capture
#                   takes them too
#   --foreground-tests only|skip  only the tests that require .foreground, or only the others (app: --e2e-foreground;
#                   refused for a spec that is several launches):
#                   a runner can run a mixed spec's untagged tests as a background pass and only the tagged ones in the
#                   foreground. A side with no test passes (exit 0). DEW_E2E_FOREGROUND_TESTS=only|skip does the same
#   --shard i/N     deterministic 1-based shard i of N (app: --e2e-shard=i/N; refused for multi-launch specs). Composes
#                   with --foreground-tests and globs. DEW_E2E_SHARD=i/N does the same.
#   --shard-timings PATH  optional JSON timings file (flat {"suite/name": ms} or prior results.json) for duration-balanced
#                   LPT sharding (app: --e2e-shard-timings=PATH). Requires --shard. DEW_E2E_SHARD_TIMINGS=PATH does the same.
#   SPEC "A;;B"     separate launches, in order, each on a fresh profile ("A,B" is one launch running A's tests then B's);
#                   each part one plain launch (relaunch, all, sync-cookie-signout… are refused there: run them alone).
#                   ";;", not ";": a single ";" is in many test names ("…; Wait hides it…"), so it stays part of the glob
#   --list-phases   print the app launches SPEC takes (one suite spec a line) and exit: relaunch is persist-write,
#                   persist-verify and quit-clean; most specs are themselves
#   --strict-foreground  don't run tests while a system alert (UserNotificationCenter/SecurityAgent) keeps the app
#                   inactive (default: run; failures in that state are reported as ENV-BLOCKED)
#   DEW_E2E_DEW_API=URL  the Dew server the app signs in to instead of the mock (the `sync-convex` runs)
#   DEW_E2E_PROFILE_DIR=DIR  launch on DIR and keep it, with its preferences: a later run on the same DIR is the same Mac
#                   again (the `sync-convex-cookies` runs, two Macs in turn). DIR is an absolute folder that is missing,
#                   empty, or one this option made (its `.dew-e2e-kept-profile` mark), never a profile in use: never a
#                   real profile. Only a launch on an empty DIR resets the app's state. Not with --profile. The caller
#                   removes DIR.
#   DEW_E2E_APP_ENV="A=1 B=2"  the app's environment (e.g. DEW_ENGINE_EXTENSION_BROAD_VOTER=1 for an A/B arm)
#   DEW_E2E_AS_LAUNCHED=1  speed runs: no keep-showing switches and no probe extension, as a person's launch
#   DEW_E2E_SCRATCH_ROOT=DIR  make the run's scratch folder and throwaway profile inside DIR (default /tmp). DIR is an
#                   absolute path to an existing folder. A job runner passes its own folder, so it can remove exactly
#                   the folders this script made (the app's own temp files are outside it).
# Exit: 0 pass · 1 test failures · 2 usage/build error · 3 only ENV-BLOCKED problems · 4 app crash/timeout
set -u
setopt no_nomatch
zmodload zsh/datetime zsh/mathfunc
ROOT="${0:A:h:h}"
cd "$ROOT"
source "$ROOT/scripts/e2e-background.sh"

log() { print -r -- "[run-e2e $(date +%H:%M:%S)] $*" }

SPEC="all"; BUILD=1; CONFIG=Debug; MOCK=0; CAPTURE=1; TIMEOUT=900; TIMEOUT_SET=0; EXTRA=""; KEEP=0; OPEN=0; PHASE_ARGS=(); STRICT_FG=0; SOURCE_PROFILE=""
FG_TESTS="${DEW_E2E_FOREGROUND_TESTS:-}"; SHARD="${DEW_E2E_SHARD:-}"; SHARD_TIMINGS="${DEW_E2E_SHARD_TIMINGS:-}"; LIST_PHASES=0
APP_OVERRIDE="${DEW_E2E_APP:-}"
while (( $# )); do
  case "$1" in
    --no-build) BUILD=0 ;;
    --app) APP_OVERRIDE="${2:A}"; BUILD=0; shift ;;
    --release) CONFIG=ReleaseE2E ;;
    --mock) MOCK=1 ;;
    --no-capture) CAPTURE=0 ;;
    --screen-capture) export DEW_E2E_SCREEN_CAPTURE=1 ;;
    --timeout) TIMEOUT="$2"; TIMEOUT_SET=1; shift ;;
    --extra) EXTRA="${EXTRA:+$EXTRA }$2"; shift ;;
    --keep-profile) KEEP=1 ;;
    --profile) SOURCE_PROFILE="${2:A}"; shift ;;
    --open) OPEN=1 ;;
    --screenshots-appear-active) EXTRA="${EXTRA:+$EXTRA }--e2e-screenshots-appear-active" ;;
    --shots) EXTRA="${EXTRA:+$EXTRA }--e2e-shots" ;;
    --foreground-tests) FG_TESTS="${2:-}"; (( $# >= 2 )) && shift ;;
    --shard) SHARD="${2:-}"; (( $# >= 2 )) && shift ;;
    --shard-timings) SHARD_TIMINGS="${2:-}"; (( $# >= 2 )) && shift ;;
    --list-phases) LIST_PHASES=1 ;;
    --strict-foreground) STRICT_FG=1 ;;   # never run while another process's alert keeps the app inactive
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    --launch-phase) PHASE_ARGS=("$2" "$3" "$4"); shift 3 ;;   # internal: one app launch inside the GUI lock
    --*) echo "unknown option $1" >&2; exit 2 ;;
    *) SPEC="$1" ;;
  esac
  shift
done

[[ "$FG_TESTS" == (|only|skip) ]] || { echo "--foreground-tests takes only or skip, not '$FG_TESTS'" >&2; exit 2 }
if [[ -n "$SHARD" ]]; then
  if [[ ! "$SHARD" =~ '^[1-9][0-9]*/[1-9][0-9]*$' ]] || (( ${SHARD%/*} > ${SHARD#*/} )); then
    echo "--shard takes 1-based i/N with 1 <= i <= N, not '$SHARD'" >&2
    exit 2
  fi
fi
if [[ -n "$SHARD_TIMINGS" ]]; then
  [[ -n "$SHARD" ]] || { echo "--shard-timings requires --shard i/N" >&2; exit 2; }
  [[ -r "$SHARD_TIMINGS" && -f "$SHARD_TIMINGS" ]] || { echo "--shard-timings: unreadable file '$SHARD_TIMINGS'" >&2; exit 2; }
  SHARD_TIMINGS="${SHARD_TIMINGS:A}"
fi
# Drawing Dew as in front makes its own reads of key window and app-active say yes: the foreground tests are the ones
# that check those with Dew really in front, so with only them it would fake exactly what they check. The flag or the
# app argument through --extra.
if [[ "$FG_TESTS" == only && " $EXTRA " == *" --e2e-screenshots-appear-active "* ]]; then
  echo "--screenshots-appear-active is for background captures; --foreground-tests only runs the tests that need Dew really in front (and check focus or activity): leave one out" >&2
  exit 2
fi

# The app's --e2e-background-real-input lets a background run post real input (the held-input suite's ⌘ held for the
# whole Mac). Only a run that has the Mac to itself may: a test Mac's exclusive run says so with DEW_E2E_EXCLUSIVE=1,
# and in background mode this script passes the switch itself. Asked for any other way, it's refused.
if [[ " $EXTRA " == *" --e2e-background-real-input "* && "${DEW_E2E_EXCLUSIVE:-}" != 1 ]]; then
  echo "--e2e-background-real-input posts real input for the whole Mac: only a run that has the Mac to itself (DEW_E2E_EXCLUSIVE=1, a test Mac's exclusive run) passes it" >&2
  exit 2
fi

# The app launches SPEC takes, in order ("SUITE-SPEC:RESET", RESET 1 for a fresh profile), and their own arguments.
# `--list-phases` prints the specs: a runner can classify a spec that is several launches (relaunch, quit-marks…) by
# the suites those launches run.
typeset -a PHASES
typeset -A PHASE_EXTRA   # spec → app arguments for that launch alone
# spec → 1 for a launch that ends in a SIGKILL its test asks for (E2ERunner.requestKill → kill-requested): a crash or a
# force quit, judged by the next launch on the profile. One that ends any other way fails.
typeset -A PHASE_KILL
phases_of() {   # SPEC → PHASES, PHASE_EXTRA (one spec, no ";;": a single ";" is part of a test name)
  local spec="$1"
  case "$spec" in
    relaunch) PHASES=("persist-write:1" "persist-verify:0" "quit-clean:0") ;;
    window-relaunch) PHASES=("window-relaunch-seed:1" "window-relaunch-1:0" "window-relaunch-2:0" "window-relaunch-3:0") ;;
    sidebar-relaunch)
      PHASES=("sidebar-relaunch-resize:1" "sidebar-relaunch-collapse:0" "sidebar-relaunch-reopen:0")
      PHASE_EXTRA=(sidebar-relaunch-resize "--account-data" sidebar-relaunch-collapse "--account-data"
                   sidebar-relaunch-reopen "--account-data") ;;
    sidebar-stuck-relaunch)
      PHASES=("sidebar-stuck-relaunch-seed:1" "sidebar-stuck-relaunch-1:0" "sidebar-stuck-relaunch-2:0" "sidebar-stuck-relaunch-3:0") ;;
    webkit-store-relaunch) PHASES=("webkit-store-write:1" "webkit-store-delete:0" "webkit-store-deleted:0") ;;   # WebKitStoreRelaunchE2ESuites
    webkit-cookie-relaunch) PHASES=("webkit-cookie-write:1" "webkit-cookie-read:0") ;;   # WebKitStoreRelaunchE2ESuites
    webkit-cookie-relaunch-move)   # WebKitStoreRelaunchE2ESuites: the read after the store moved into the group's folder
      PHASES=("webkit-cookie-write:1" "webkit-cookie-read:0")
      PHASE_EXTRA=(webkit-cookie-write "--webkit-store-team=none" webkit-cookie-read "--webkit-store-team=E2ETEST") ;;
    webkit-store-group)   # WebKitStoreRelaunchE2ESuites: WebKit's place with no group, then the app group's folder
      PHASES=("webkit-store-group-old:1" "webkit-store-group-move:0" "webkit-store-group-kept:0" "webkit-store-group-gone:0")
      PHASE_EXTRA=(webkit-store-group-old "--webkit-store-team=none" webkit-store-group-move "--webkit-store-team=E2ETEST"
                   webkit-store-group-kept "--webkit-store-team=E2ETEST" webkit-store-group-gone "--webkit-store-team=E2ETEST") ;;
    security-warnings-lookalike)   # SecurityWarningE2ESuites: the lookalike names to the fixture server (Chromium skips
      # the rules list's first and last items, which carry the quotes that keep its spaces in one argument)
      PHASES=("security-warning-lookalike-seed:1" "security-warning-lookalike-check:0")
      PHASE_EXTRA=(security-warning-lookalike-check "--host-resolver-rules='x,MAP google.com 127.0.0.1,MAP google.com.dew-warm-up.net 127.0.0.1,MAP google.com.dew-lookalike.net 127.0.0.1,MAP xn--ggle-0nda.com 127.0.0.1,MAP xn--dwtest-3of.com 127.0.0.1,y'") ;;
    lookalike-hint)   # LookalikeHintE2ESuites: the seed as above, then the lookalike names to the fixture server
      PHASES=("security-warning-lookalike-seed:1" "lookalike-hint-check:0")
      PHASE_EXTRA=(lookalike-hint-check "--host-resolver-rules='x,MAP google.com 127.0.0.1,MAP google.com.dew-warm-up.net 127.0.0.1,MAP goolge.com 127.0.0.1,MAP login-google.com 127.0.0.1,y'") ;;
    sync-webkit-cookies-relaunch) PHASES=("sync-webkit-cookies-seed:1" "sync-webkit-cookies-relaunched:0") ;;   # DewSyncSuites
    sync-cookies-at-quit) PHASES=("sync-cookies-at-quit-seed:1" "sync-cookies-at-quit-check:0") ;;   # DewSyncSuites
    app-icon-relaunch) PHASES=("app-icon-pick:1" "app-icon-kept:0") ;;   # AppIconE2ESuites
    app-icon-relaunch-accounts)   # the same with account data, as for its users
      PHASES=("app-icon-pick:1" "app-icon-kept:0")
      PHASE_EXTRA=(app-icon-pick "--account-data" app-icon-kept "--account-data") ;;
    media-merge-relaunch)   # MediaMergeRelaunchE2ESuites: the engine notes camera / microphone origins with an account open
      PHASES=("media-merge-seed:1" "media-merge-verify:0")
      PHASE_EXTRA=(media-merge-seed "--account-data" media-merge-verify "--account-data") ;;
    quit-marks)
      PHASES=("quit-marks-seed:1" "quit-marks-1:0" "quit-marks-2:0" "quit-marks-3:0" "quit-marks-4:0" "quit-marks-5:0" "quit-marks-6:0")
      [[ " ${DEW_E2E_APP_ENV:-} " == *" DEW_QUIT_MARKS=1 "* ]] || export DEW_E2E_APP_ENV="${DEW_E2E_APP_ENV:+$DEW_E2E_APP_ENV }DEW_QUIT_MARKS=1" ;;
    quit-stress) PHASES=(); for n in {1..50}; do PHASES+=("quit-stress-$n:1"); done ;;   # QuitSuites.quitStressLaunches
    launch-stress-b[1-4])   # a batch of 25 of LaunchStressSuites' 100 launches (short jobs on a shared Mac)
      # A hung launch is sampled and ended after 90 s, not the 900 s default (a fixed limit: not scaled to its tests).
      (( TIMEOUT_SET )) || { DEW_E2E_TIMEOUT=90; DEW_E2E_TIMEOUT_GIVEN=1; }
      PHASES=(); b=${spec#launch-stress-b}; for n in {$(( (b - 1) * 25 + 1 ))..$(( b * 25 ))}; do PHASES+=("launch-stress-$n:1"); done ;;
    # covered-windows: a launch of its own, see keep_showing. sidebar-stuck-relaunch-seed: a fresh launch whose list comes
    # up scrolled, the one place its page mask is made before the window flips its layer (its relaunches stay explicit).
    all) PHASES=("all:1" "covered-windows:1" "sidebar-stuck-relaunch-seed:1") ;;
    account-migration)
      PHASES=("account-migration-seed:1" "account-migration-verify:0")
      PHASE_EXTRA=(account-migration-seed "--account-data=off" account-migration-verify "--account-data") ;;
    sync-cookie-signout*|dew-agent-mcp-accounts*)   # each account's data in its own folder, as for its users (automated runs keep one by default)
      PHASES=("$spec:1"); PHASE_EXTRA=("$spec" "--account-data") ;;
    engine-guard)
      PHASES=("engine-guard-write:1" "engine-guard-kill:1" "engine-guard-refuse:0")
      PHASE_EXTRA=(engine-guard-write "--engine-data-guard" engine-guard-kill "--engine-data-guard"
                   engine-guard-refuse "--engine-data-guard") ;;
    dew-agent-crash) PHASES=("dew-agent-crash-write:1" "dew-agent-crash-verify:0"); PHASE_KILL=(dew-agent-crash-write 1) ;;
    dew-agent-restart) PHASES=("dew-agent-restart-write:1" "dew-agent-restart-verify:0"); PHASE_KILL=(dew-agent-restart-write 1) ;;
    dew-agent-quit)
      PHASES=("dew-agent-quit-write:1" "dew-agent-quit-verify:0" "dew-agent-quit-crashed:0"); PHASE_KILL=(dew-agent-quit-verify 1) ;;
    setup-kept)   # Set Up with Dew's plan kept across a relaunch, with Tips on
      PHASES=("setup-kept-ready:1" "setup-kept-restore:0" "setup-kept-at-step:0" "setup-kept-fresh:0" "setup-kept-stopped:0")
      PHASE_EXTRA=(setup-kept-ready "--hints" setup-kept-restore "--hints" setup-kept-at-step "--hints" setup-kept-fresh "--hints"
                   setup-kept-stopped "--hints") ;;
    webkit-held-pause-relaunch)   # WebKitHeldPauseRelaunchE2ESuites: fixture hosts on WebKit from the launch on
      PHASES=("webkit-held-pause-seed:1" "webkit-held-pause-restored:0")
      PHASE_EXTRA=(webkit-held-pause-seed "--e2e-drm-routes=localhost,127.0.0.1"
                   webkit-held-pause-restored "--e2e-drm-routes=localhost,127.0.0.1") ;;
    webkit-blocker-relaunch) PHASES=("webkit-blocker-relaunch-seed:1" "webkit-blocker-relaunch-back:0") ;;   # WebKitBlockerRelaunchE2ESuites
    after-show-restored) PHASES=("after-show-restored-seed:1" "ui/after show: a restored web page*:0") ;;   # UILaunchAfterShowTests
    extensions-first-frame)   # ExtensionsFirstFrameRelaunchE2ESuites: the first launch saves the list itself (no seed)
      PHASES=("extensions-first-frame-seed:1" "extensions-first-frame-check:0" "extensions-first-frame-removed:0")
      PHASE_EXTRA=(extensions-first-frame-seed "--e2e-no-profile-seed") ;;
    extension-new-page-relaunch) PHASES=("extension-new-page-seed:1" "extension-new-page-back:0") ;;   # ExtensionNewPageRelaunchE2ESuites
    extension-pages-relaunch)   # ExtensionPagesRelaunchE2ESuites, with Tips on
      PHASES=("extension-pages-held:1" "extension-pages-back:0")
      PHASE_EXTRA=(extension-pages-held "--hints" extension-pages-back "--hints") ;;
    # Sites' notifications through macOS, as for its users (test launches keep them in Chromium's own pop-ups):
    # UIDesktopNotificationTests.
    "ui/desktop: a click on a site's notification"*)
      PHASES=("$spec:1"); PHASE_EXTRA=("$spec" "--system-notifications") ;;
    pixel-kit|pixel-kit/*)   # PixelKitSuites: its states are the mock engine's (downloads, extensions), as its doc says
      PHASES=("$spec:1"); PHASE_EXTRA=("$spec" "--mock-engine") ;;
    intro|intro/*)   # IntroLaunchSuites: each test watches a second copy play its whole intro, 20 s or more a test, so
      # the launch's timeout gives each 30 s, not the 20 s other tests get (a hung one still ends it).
      (( ${DEW_E2E_TIMEOUT_PER_TEST:-20} >= 30 )) || DEW_E2E_TIMEOUT_PER_TEST=30
      PHASES=("$spec:1") ;;
    *) PHASES=("$spec:1") ;;
  esac
}
# "A;;B": launches of their own, in that order, each on a fresh profile (order isolation without --exec). Two
# semicolons: about a third of the tests' names have a ";" in them, and a glob reaching past one must stay one spec (no
# name has ";;"). Each part is one plain launch: a spec that is several launches or a launch with arguments of its own
# (relaunch, all, sync-cookie-signout…) is refused there rather than expanded. A spec with no launch at all (";;") is
# refused too, and so is ";;;" or more: splitting it at ";;" would leave a ";" stuck to a part.
resolve_phases() {
  setopt local_options extended_glob
  typeset -ga PHASES; typeset -gA PHASE_EXTRA PHASE_KILL
  if [[ "$SPEC" == *\;\;\;* ]]; then
    echo "'$SPEC' has three or more \";\" in a row: separate launches with exactly \";;\"" >&2
    exit 2
  fi
  if [[ "$SPEC" == *\;\;* ]]; then
    local part; local -a parts=()
    for part in ${(s:;;:)SPEC}; do
      part="${${part##[[:space:]]#}%%[[:space:]]#}"
      [[ -n "$part" ]] || continue
      phases_of "$part"
      if (( ${#PHASES} != 1 || ${#PHASE_EXTRA} || ${#PHASE_KILL} )) || [[ "${PHASES[1]}" != "$part:1" ]]; then
        echo "'$part' is several launches or a launch with arguments of its own: run it on its own, not inside \"A;;B\" ('$SPEC')" >&2
        exit 2
      fi
      parts+=("$part:1")
    done
    PHASES=("${parts[@]}"); PHASE_EXTRA=(); PHASE_KILL=()
  else
    phases_of "$SPEC"
  fi
  (( ${#PHASES} )) || { echo "no launch in '$SPEC'" >&2; exit 2 }
  # A spec that is several launches isn't split: its launches depend on each other (persist-verify reads what
  # persist-write left), and a filter could keep one and drop the other.
  if [[ -n "$FG_TESTS" ]] && (( ${#PHASES} > 1 )); then
    echo "--foreground-tests only filters a spec that is one launch; '$SPEC' is ${#PHASES}" >&2
    exit 2
  fi
  if [[ -n "$SHARD" ]] && (( ${#PHASES} > 1 )); then
    echo "--shard only partitions a spec that is one launch; '$SPEC' is ${#PHASES}" >&2
    exit 2
  fi
}
# A spec refused here is refused before anything is built or launched (a subshell: the launches are resolved for real
# further down, where their settings apply). Not in the internal per-launch call (--launch-phase): it gets its launch's
# spec as an argument, SPEC stays "all", and it inherits DEW_E2E_FOREGROUND_TESTS, which "all" (3 launches) refuses.
(( ${#PHASE_ARGS} )) || ( resolve_phases ) || exit 2
(( LIST_PHASES )) && { resolve_phases; for p in "${PHASES[@]}"; do print -r -- "${p%:*}"; done; exit 0 }

# A hidden-display run uses a sealed app of its own, no profile and no whole-screen capture.
HIDDEN_DISPLAY=0
if [[ -n ${DEW_E2E_HIDDEN_DISPLAY:-} ]]; then
  HIDDEN_DISPLAY=1
  if (( ${#PHASE_ARGS} )); then
    SPEC="${PHASE_ARGS[1]}"
    BUILD=0
  fi
  if [[ $BUILD != 0 || $OPEN != 0 || $KEEP != 0 || $MOCK != 0 || -z "$APP_OVERRIDE" || -n "$SOURCE_PROFILE$EXTRA" ||
        ${DEW_E2E_SCREEN_CAPTURE:-} == 1 || ${DEW_E2E_APP_ENV:-} != "" || $SPEC != (ai-controls|dew-agent-tidy-design) ||
        $FG_TESTS == only ]]; then   # 'only' would run zero tests of the two specs above and pass
    log "background test waits: the display canary needs a sealed bare app and a reviewed background spec"
    exit 75
  fi
  APP_OVERRIDE="${APP_OVERRIDE:A}"
  app_plist="$APP_OVERRIDE/Contents/Info.plist"
  # The plist key holds DEW_E2E_CONDITION: DEW_E2E only where the harness (and so the guard) is compiled in, empty in
  # Release and E2E=off builds.
  if [[ $(/usr/libexec/PlistBuddy -c 'Print :DewE2EHiddenDisplayVersion' "$app_plist" 2>/dev/null) != DEW_E2E ||
        $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_plist" 2>/dev/null) != com.dewbrowser.macos.dev.hiddendisplay ]]; then
    log "background test waits: app does not implement the display guard or has the wrong bundle ID"
    exit 75
  fi
  if (( ${#PHASE_ARGS} )) && ! /usr/bin/codesign --verify --deep --strict "$APP_OVERRIDE"; then
    log "background test waits: background app signature does not seal the bundle"
    exit 75
  fi
fi
if [[ -n ${DEW_E2E_DISPLAY_EVIDENCE_DIR:-} && ( $DEW_E2E_DISPLAY_EVIDENCE_DIR != /* || ! -d $DEW_E2E_DISPLAY_EVIDENCE_DIR ) ]]; then
  log "display evidence directory unavailable"
  exit 75
fi

DERIVED="$ROOT/build/DerivedData"
APP="$DERIVED/Build/Products/$CONFIG/Dew.app"
[[ -n "$APP_OVERRIDE" ]] && APP="$APP_OVERRIDE"

# The launch timeout for TOTAL tests when no --timeout was given: DEW_E2E_TIMEOUT_PER_TEST each, at least the default.
e2e_timeout_for() { print -r -- $(( $1 * DEW_E2E_TIMEOUT_PER_TEST > DEW_E2E_TIMEOUT ? $1 * DEW_E2E_TIMEOUT_PER_TEST : DEW_E2E_TIMEOUT )) }

# The phase output path identifies this invocation even if the app never wrote its pid.
stop_unconfirmed_display_launch() {
  local out="$1" pid command waiting i
  local -a pids=()
  while read -r pid command; do
    [[ $command == "$APP/Contents/MacOS/Dew "* && " $command " == *" --e2e-output=$out "* ]] || continue
    kill -TERM "$pid" 2>/dev/null && pids+=("$pid")
  done < <(ps -ww -axo pid=,command=)
  (( ${#pids} )) || return 0
  for i in {1..30}; do
    waiting=0
    for pid in "${pids[@]}"; do kill -0 "$pid" 2>/dev/null && waiting=1; done
    (( waiting )) || return 0
    sleep 0.1
  done
  for pid in "${pids[@]}"; do
    command="$(ps -ww -o command= -p "$pid" 2>/dev/null)"
    if [[ $command == "$APP/Contents/MacOS/Dew "* && " $command " == *" --e2e-output=$out "* ]]; then
      kill -KILL "$pid" 2>/dev/null
    fi
  done
}

# ---- one app launch (runs inside the GUI lock) ----
# $1 = e2e spec, $2 = output dir, $3 = 1 to reset the profile
run_app() {
  local spec="$1" out="$2" reset="$3"
  mkdir -p "$out"
  local -a args
  # Pages keep running in a covered window or a hidden app, which no real launch does: the suite about that goes without.
  local -a keep_showing=(--disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-background-timer-throttling)
  # So does the shell perf suite: what the app costs is what it measures, the profile's pages behind it throttled as in
  # a real launch.
  [[ "$spec" == covered-windows* || "$spec" == shell-perf/* ]] && keep_showing=()
  # A speed run launches the app as a person does: Chromium's backgrounding on, no probe extension.
  local -a probe_ext=("--load-extension=$ROOT/Tests/Fixtures/extension/probe")
  (( ${DEW_E2E_AS_LAUNCHED:-0} )) && { keep_showing=(); probe_ext=(); }
  args=(--use-mock-keychain "--user-data-dir=$PROFILE" "--e2e=$spec" "--e2e-output=$out" "--fixtures-url=$FX_URL"
        --use-fake-device-for-media-stream
        "${keep_showing[@]}"
        "${probe_ext[@]}"
        "--dew-api=${DEW_E2E_DEW_API:-$FX_URL/mock-api}")
  # A cloned real profile is never reset (that would wipe the data the run is meant to exercise), nor one kept from an
  # earlier launch (DEW_E2E_PROFILE_DIR, anything in it but its mark: that Mac again).
  local kept=0
  [[ -n "${DEW_E2E_PROFILE_DIR:-}" && -n "$(print -l "$PROFILE"/*(N))" ]] && kept=1
  (( reset )) && [[ -z "$DEW_E2E_REAL_PROFILE" ]] && (( ! kept )) && args+=(--reset-state)
  [[ -n "$DEW_E2E_REAL_PROFILE" ]] && args+=(--e2e-private)
  (( DEW_E2E_STRICT_FG )) || args+=(--e2e-allow-inactive)
  [[ -n "${DEW_E2E_FOREGROUND_TESTS:-}" ]] && args+=("--e2e-foreground=$DEW_E2E_FOREGROUND_TESTS")
  [[ -n "${DEW_E2E_SHARD:-}" ]] && args+=("--e2e-shard=$DEW_E2E_SHARD")
  [[ -n "${DEW_E2E_SHARD_TIMINGS:-}" ]] && args+=("--e2e-shard-timings=$DEW_E2E_SHARD_TIMINGS")
  (( DEW_E2E_CAPTURE )) && args+=(--in-process-gpu)
  [[ "${DEW_E2E_SCREEN_CAPTURE:-}" == 1 ]] && args+=(--e2e-screen-capture)
  (( DEW_E2E_MOCK )) && args+=(--mock-engine)
  [[ -n "$DEW_E2E_EXTRA" ]] && args+=(${(z)DEW_E2E_EXTRA})
  [[ -n "${DEW_E2E_PHASE_EXTRA:-}" ]] && args+=(${(z)DEW_E2E_PHASE_EXTRA})
  # Real input in background mode: only in a run that has the Mac to itself (above), never through another way in.
  args=(${args:#--e2e-background-real-input})
  [[ "${DEW_E2E_EXCLUSIVE:-}" == 1 ]] && (( ${#BG_ARGS} )) && args+=(--e2e-background-real-input)
  # A test Mac's own 2x screen (its runner sets these on a Mac that has one; a spec run gets the same arguments through
  # --extra, which come first): the screen in every run, its hidden desktop in a background one. Only a 2x pixel run
  # uses them (PixelScreen.hostScreen).
  [[ -n "${DEW_E2E_PIXEL_DISPLAY:-}" ]] && args+=("--e2e-pixel-display=$DEW_E2E_PIXEL_DISPLAY")
  [[ -n "${DEW_E2E_PIXEL_SPACE:-}" ]] && (( ${#BG_ARGS} )) && args+=("--e2e-pixel-space=$DEW_E2E_PIXEL_SPACE")
  # A launch that ends in the kill its test asks for: the app honors E2ERunner.requestKill only then.
  (( ${DEW_E2E_PHASE_KILL:-0} )) && args+=(--e2e-kill-expected)
  if [[ -n ${DEW_E2E_DISPLAY_EVIDENCE_DIR:-} ]]; then
    args+=(--e2e-display-evidence)
    (( HIDDEN_DISPLAY )) || args+=("--e2e-front-display=${DEW_E2E_FRONT_DISPLAY:-}")
  fi
  print -r -- "${args[*]}" > "$out/arguments.txt"
  # The profile lock made unavailable (a folder where its file goes): that launch must read its database serially.
  if [[ "$spec" == launch-lock-unavailable ]]; then rm -f "$PROFILE/Dew.lock"; mkdir -p "$PROFILE/Dew.lock"; fi
  local marker="$out/.launch-marker"; : > "$marker"
  # A launch that ends in the SIGKILL its test asks for: the external check below fails it if it ends any other way.
  local expect_kill="${DEW_E2E_PHASE_KILL:-0}" sigkilled=0
  (( expect_kill )) && : > "$out/kill-expected"
  # A cloned real profile can contain old shutdown errors; never attribute them to this launch.
  rm -f "$PROFILE/Chromium/dew-engine.log" "$PROFILE/Chromium/chromium.log"
  [[ -f "$LOCK_OWNER" ]] && log "GUI lock: $(cat "$LOCK_OWNER")"
  log "launch: --e2e=$spec"
  local -a app_env=()
  for kv in ${=DEW_E2E_APP_ENV:-}; do app_env+=(--env "$kv"); done
  [[ -n "${DEW_E2E_APP_ENV:-}" ]] && log "app environment: $DEW_E2E_APP_ENV"
  # The checkout's fixtures, for the specs that load them by path (EngineSuite.checkoutFile).
  app_env+=(--env "DEW_E2E_CHECKOUT=$ROOT")
  # Launch or quit marks on: the app's stderr (their `dew launch:` / `dew quit:` lines) is kept with the launch's output.
  local -a app_out=() helpers=()
  local quit_marks=0 quit_seen=0
  [[ " ${DEW_E2E_APP_ENV:-} " == *" DEW_QUIT_MARKS=1 "* ]] && quit_marks=1
  if [[ " ${DEW_E2E_APP_ENV:-} " == *" DEW_"(QUIT|LAUNCH)"_MARKS=1 "* ]]; then
    : > "$out/app-stderr.txt"; app_out=(--stderr "$out/app-stderr.txt")
  fi
  # The newer-engine marker, written just before the engine starts: this launch (--reset-state, a fresh root) is
  # SIGKILLed the moment Engine.json appears, and judged from outside. Launch 1's file is moved out first, so the one
  # that appears is this launch's, and the watcher is armed (it says so in kill-armed) before the app is opened.
  if [[ "$spec" == engine-guard-kill ]]; then
    local launch1="$out/engine-json-launch-1.json"
    [[ -f "$PROFILE/Engine.json" ]] && mv "$PROFILE/Engine.json" "$launch1"
    python3 "$ROOT/Tests/E2E/tools/engine-guard-kill.py" "$APP" "$PROFILE" "$out" --launch-1 "$launch1" &
    local watcher=$!
    for i in {1..200}; do [[ -f "$out/kill-armed" ]] && break; kill -0 $watcher 2>/dev/null || break; sleep 0.05; done
    # Not armed: its checks failed (a marker already in the root: see its results.json) or it didn't start. The later
    # launches would mean nothing, so this stops them.
    [[ -f "$out/kill-armed" ]] || { kill $watcher 2>/dev/null; wait $watcher; log "the kill watcher didn't arm (exit $?): see $out/results.json"; return 4; }
    open -n "${app_env[@]}" "${BG_OPEN[@]}" "$APP" --args "${args[@]}" "${BG_ARGS[@]}" || { log "open failed"; kill $watcher; return 4; }
    wait $watcher
    return $?
  fi
  # The newer-engine refusal stops the app in main, before its E2E runner: this launch is judged from outside.
  if [[ "$spec" == engine-guard-refuse ]]; then
    local launch1="$out/engine-json-launch-1.json"
    [[ -f "$PROFILE/Engine.json" ]] && cp "$PROFILE/Engine.json" "$launch1"
    # One above what the killed launch left (the engine this build runs), so the test holds on any engine version.
    local newer=$(( $(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["chromiumMajor"])' "$launch1" 2>/dev/null || echo 999) + 1 ))
    # A run can ask for a given newer major (`--env DEW_E2E_GUARD_NEWER=158`: the release engine's), not one above.
    local kv; for kv in ${=DEW_E2E_APP_ENV:-}; do [[ "$kv" == DEW_E2E_GUARD_NEWER=<1-> && "$kv" != DEW_E2E_GUARD_NEWER=0* ]] && newer=${kv#*=}; done
    print -r -- "{\"chromiumMajor\": $newer}" > "$PROFILE/Engine.json"
    # Run in front, the app is started behind the front app (open -g) with --no-activate, so only the guard's own
    # activation can bring its alert forward: the alert must be the front app.
    local -a front=() front_open=()
    (( ${#BG_ARGS} )) || { front=(--expect-front); front_open=(-g); args+=(--no-activate); }
    # Every database file under the data root just before this launch starts (Dew's *.sqlite/-wal/-shm, Chromium/,
    # Accounts/; none yet when the killed launch stopped before them): the checker compares them after it, since a
    # refusal must write none of them, nor make one.
    find "$PROFILE" -type f \( -name '*.sqlite' -o -name '*.sqlite-wal' -o -name '*.sqlite-shm' -o -name '*.sqlite-journal' \
      -o -path "$PROFILE/Chromium/*" -o -path "$PROFILE/Accounts/*" \) -exec stat -f '%z%t%Fm%t%N' {} + > "$out/data-before.tsv" 2>/dev/null
    open -n "${app_env[@]}" "${BG_OPEN[@]}" "${front_open[@]}" "$APP" --args "${args[@]}" "${BG_ARGS[@]}" || { log "open failed"; return 4; }
    python3 "$ROOT/Tests/E2E/tools/engine-guard-refusal.py" "$APP" "$PROFILE" "$out" --newer "$newer" --launch-1 "$launch1" "${front[@]}" \
      --data-before "$out/data-before.tsv"
    return $?
  fi
  if (( HIDDEN_DISPLAY )) && [[ -e "$GUI_LOCK_DIR/.gui-paused" ]]; then
    log "background test waits: GUI runs are paused"
    return 75
  fi
  open -n "${app_env[@]}" "${app_out[@]}" "${BG_OPEN[@]}" "$APP" --args "${args[@]}" "${BG_ARGS[@]}" || { log "open failed"; return 4; }
  # Wait for the runner to write its pid.
  local pid=""
  for i in {1..600}; do
    [[ -s "$out/pid" ]] && { pid="$(<"$out/pid")"; break; }
    # The app stopped at launch because its test harness didn't load (Harness.load): no runner is coming.
    [[ -s "$out/harness-load-failure.txt" ]] && break
    if (( HIDDEN_DISPLAY )) && [[ -s "$out/hidden-display-blocked" ]]; then
      log "background test waits: $(<"$out/hidden-display-blocked")"
      return 75
    fi
    sleep 0.1
  done
  if [[ -z "$pid" ]]; then
    if [[ -s "$out/harness-load-failure.txt" ]]; then
      log "app did not start: $(<"$out/harness-load-failure.txt")"
      return 4
    fi
    if (( HIDDEN_DISPLAY )); then
      stop_unconfirmed_display_launch "$out"
      log "background test waits: app did not confirm a guarded launch"
      return 75
    fi
    log "app did not start (no pid file after 60s)"
    # Launch stress: a launch stuck before the runner starts is sampled and ended too (none of it is left running).
    if [[ "$spec" == launch-stress-* ]]; then
      local stuck; for stuck in $(pgrep -f -- "--e2e-output=$out"); do
        sample "$stuck" 3 -file "$out/hang-sample-$stuck.txt" >/dev/null 2>&1
        [[ -s "$out/hang-sample-$stuck.txt" ]] && log "HANG before the runner, sampled: $out/hang-sample-$stuck.txt"
        kill -KILL "$stuck" 2>/dev/null
      done
      echo no-pid > "$out/killed"
    fi
    return 4
  fi
  log "app pid $pid"
  local start=$SECONDS last="" limit=$DEW_E2E_TIMEOUT scaled=$DEW_E2E_TIMEOUT_GIVEN
  if (( HIDDEN_DISPLAY )) && [[ ! -s "$out/hidden-display-ready" ]]; then
    stop_unconfirmed_display_launch "$out"
    log "background test waits: the app did not confirm display isolation"
    return 75
  fi
  while kill -0 "$pid" 2>/dev/null; do
    if (( SECONDS - start > limit )); then
      log "TIMEOUT after ${limit}s — terminating pid $pid"
      if [[ "$spec" == launch-stress-* ]]; then
        sample "$pid" 3 -file "$out/hang-sample.txt" >/dev/null 2>&1
        [[ -s "$out/hang-sample.txt" ]] && log "HANG sampled: $out/hang-sample.txt" || log "HANG: sample failed (a Release build can't be sampled)"
      fi
      kill -TERM "$pid" 2>/dev/null; sleep 3
      kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null; sleep 1
      echo timeout > "$out/killed"
      break
    fi
    # The test asked for the kill (E2ERunner.requestKill, after its results): SIGKILL, as a crash or a force quit ends
    # the app. Only this launch's own app: the pid it wrote, still this build's Dew with this launch's output folder
    # (never by name, never another run's or the installed copy).
    if (( ! sigkilled )) && [[ -s "$out/kill-requested" ]]; then
      local command="$(ps -ww -o command= -p "$pid" 2>/dev/null)"
      if [[ "$command" == "$APP/Contents/MacOS/Dew "* && " $command " == *" --e2e-output=$out "* ]] && kill -KILL "$pid" 2>/dev/null; then
        print -r -- "$(( int(EPOCHREALTIME * 1000) ))" > "$out/sigkilled"
        log "SIGKILL pid $pid: its test asked for the kill"
      else
        log "kill-requested, but pid $pid isn't this launch's app any more: not killed"
      fi
      sigkilled=1
      sleep 0.05; continue
    fi
    # Quit marks: once the real quit is requested, the exit is watched closely (nothing else runs meanwhile); before,
    # the app's helpers are noted each turn, so the quit's are known.
    if (( quit_marks )) && [[ -s "$out/quit-requested" ]]; then
      (( quit_seen )) || { quit_seen=1; print -r -- "${#helpers}" > "$out/quit-helpers"; }
      sleep 0.02; continue
    fi
    (( quit_marks )) && helpers=($(pgrep -P "$pid"))
    if [[ -s "$out/progress.json" ]]; then
      local cur="$(node -e 'const p=JSON.parse(require("fs").readFileSync(process.argv[1]));console.log(`${Math.ceil(p.timeout||0)} ${p.index}/${p.total} ${p.current}`)' "$out/progress.json" 2>/dev/null)"
      # The test's own timeout leads the line (0 from an app that doesn't give it).
      local test_timeout="${cur%% *}"; cur="${cur#* }"
      if [[ "$cur" != "$last" ]]; then
        log "  $cur"; last="$cur"
        # No --timeout given: a test starting late in the run still gets its own timeout and a minute more before the
        # launch's limit (a run of long tests, such as relays left idle for minutes, outlasts 20 s a test). The app
        # ends a test at its timeout, so a hung app still ends within that.
        if (( ! DEW_E2E_TIMEOUT_GIVEN )) && [[ "$test_timeout" == <-> ]] && (( SECONDS - start + test_timeout + 60 > limit )); then
          limit=$(( SECONDS - start + test_timeout + 60 ))
          log "timeout: ${limit}s, for ${cur#* } (its own ${test_timeout}s)"
        fi
      fi
      # No --timeout given: once the runner says how many tests it has, the launch gets DEW_E2E_TIMEOUT_PER_TEST (20 s)
      # for each, never less than the 900 s default. A full ui run is ~10 s a test on a test Mac; a hung one still ends.
      if (( ! scaled )) && [[ "$cur" == <->/<->\ * ]]; then
        scaled=1
        local total="${${cur%% *}#*/}"
        local scaled_limit=$(e2e_timeout_for "$total")
        (( scaled_limit > limit )) && limit=$scaled_limit
        log "timeout: ${limit}s for $total tests (${DEW_E2E_TIMEOUT_PER_TEST}s each, at least ${DEW_E2E_TIMEOUT}s)"
      fi
    fi
    sleep 0.5
  done
  local exit_ms=$(( int(EPOCHREALTIME * 1000) ))
  if (( quit_marks )); then
    print -r -- "$exit_ms" > "$out/quit-exit-epoch-ms"
    # The process tree: the helpers seen last before the quit, until every one has gone (at most 10 s more).
    if (( quit_seen && ${#helpers} )); then
      local alive h
      for i in {1..500}; do
        alive=0; for h in $helpers; do kill -0 "$h" 2>/dev/null && { alive=1; break; }; done
        (( alive )) || break
        sleep 0.02
      done
      (( alive )) && print -r -- "still running" > "$out/quit-tree-gone-epoch-ms" \
        || print -r -- "$(( int(EPOCHREALTIME * 1000) ))" > "$out/quit-tree-gone-epoch-ms"
    fi
  fi
  # A real profile's run keeps only the marks' lines: the rest of the app's stderr is the engine's private log.
  if (( ${#app_out} )) && [[ -n "$DEW_E2E_REAL_PROFILE" && -f "$out/app-stderr.txt" ]]; then
    grep -E '^dew (launch|quit)' "$out/app-stderr.txt" > "$out/app-stderr.marks"
    mv -f "$out/app-stderr.marks" "$out/app-stderr.txt"
  fi
  # Helpers exit with the browser process; ReportCrash writes .ips files a few seconds after a crash.
  local crash_wait=10; [[ -s "$out/quit-requested" ]] && crash_wait=12   # ReportCrash can take several seconds
  [[ "$spec" == launch-stress-* ]] && crash_wait=5   # a launch that only shows its window: a shorter crash watch
  mkdir -p "$out/crash-external"
  local waited=0 found=0
  while (( waited < crash_wait * 2 )); do
    sleep 0.5; (( waited++ ))
    # Keep waiting the full window unless a report for our pid already appeared (then give it 1 s to settle).
    for f in ~/Library/Logs/DiagnosticReports/Dew*(N); do
      [[ "$f" -nt "$marker" ]] || continue
      node -e 'const t=require("fs").readFileSync(process.argv[1],"utf8");const b=JSON.parse(t.slice(t.indexOf("\n")+1));process.exit(String(b.pid)===process.argv[2]||String(b.parentPid)===process.argv[2]?0:1)' "$f" "$pid" 2>/dev/null && { found=1; break; }
    done
    (( ${found:-0} )) && { sleep 1; break; }
  done
  local crash_count=0
  local -a crash_names=()
  for f in ~/Library/Logs/DiagnosticReports/Dew*(N); do
    [[ -f "$out/acknowledged-crashes.txt" ]] && grep -qxF "${f:t}" "$out/acknowledged-crashes.txt" && continue   # intended (chrome://crash test)
    [[ "${f:t}" == *Renderer* ]] && grep -q "CrashIntentionally" "$f" 2>/dev/null && continue   # chrome://crash test
    if [[ "${f:t}" == *Renderer* && -f "$out/acknowledged-crash-windows.txt" ]]; then
      local m=$(stat -f %m "$f") ack=0
      while read -r a b; do (( m >= a && m <= b )) && ack=1; done < "$out/acknowledged-crash-windows.txt"
      (( ack )) && continue
    fi
    [[ "$f" -nt "$marker" ]] || continue
    # Only reports of this app instance or its helpers (other Dew builds write same-named reports).
    node -e 'const t=require("fs").readFileSync(process.argv[1],"utf8");const b=JSON.parse(t.slice(t.indexOf("\n")+1));process.exit(String(b.pid)===process.argv[2]||String(b.parentPid)===process.argv[2]?0:1)' "$f" "$pid" 2>/dev/null \
      && { (( crash_count++ )); crash_names+=("${f:t}"); [[ -z "$DEW_E2E_REAL_PROFILE" ]] && cp "$f" "$out/crash-external/"; }
  done
  python3 "$ROOT/Tests/E2E/tools/check-process-drain.py" "$APP" "$out/process-drain.json" --profile "$PROFILE"
  # After the kill, helpers still up (counted as failures above: they end with the app) would hold the profile the next
  # launch opens. Each is checked again as the app was before its kill: still this build's, naming this launch's profile
  # (or a folder in it) in --user-data-dir, as /tmp or /private/tmp.
  if [[ -s "$out/sigkilled" ]]; then
    local left left_command p ours
    for left in $(node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).remainingPIDs.join(" "))' "$out/process-drain.json" 2>/dev/null); do
      left_command="$(ps -ww -o command= -p "$left" 2>/dev/null)"
      [[ "$left_command" == "$APP/Contents/"* ]] || continue
      ours=0
      for p in "${PROFILE#/private}" "/private${PROFILE#/private}"; do
        [[ " $left_command " == *" --user-data-dir=$p"[/\ ]* ]] && ours=1
      done
      (( ours )) && kill -KILL "$left" 2>/dev/null
    done
  fi
  # Second copies a test opened through LaunchServices (the intro suite's) aren't this launch's children, and their
  # profiles aren't in it: a launch that ended before the test's clean-up (a timeout's kill) leaves them up, holding
  # the screen for the next run. The app lists each copy's profile as it opens it; whatever still names one of those
  # in --user-data-dir (the copy, its helpers) is ended here.
  if [[ -s "$out/started-copies.txt" ]]; then
    local copy_profile copy_pid copy_command p i
    local -a copy_pids=()
    while IFS= read -r copy_profile; do
      [[ -n "$copy_profile" ]] || continue
      while read -r copy_pid copy_command; do
        for p in "${copy_profile#/private}" "/private${copy_profile#/private}"; do
          [[ " $copy_command " == *" --user-data-dir=$p"[/\ ]* ]] && { copy_pids+=("$copy_pid"); break; }
        done
      done < <(ps -axww -o pid=,command=)
    done < "$out/started-copies.txt"
    copy_pids=(${(u)copy_pids})
    if (( ${#copy_pids} )); then
      log "ending ${#copy_pids} process(es) of second copies this launch opened and didn't end"
      kill -TERM "${copy_pids[@]}" 2>/dev/null
      for i in {1..30}; do kill -0 "${copy_pids[@]}" 2>/dev/null || break; sleep 0.1; done
      kill -KILL "${copy_pids[@]}" 2>/dev/null
    fi
  fi
  # quit-logout / quit-event: the sender (osascript) writes the reply it got once it has it.
  if [[ -s "$out/quit-event-sent" ]]; then
    for i in {1..150}; do [[ -s "$out/quit-event-reply.json" ]] && break; sleep 0.1; done
  fi
  # External assertions (things the app can't judge about itself): clean exit after a real quit, no crash reports.
  local crashes=($out/crash-external/*(N))
  node -e '
    const [out, quitFile, exitMs, crashCount, crashNames, engineLog] = process.argv.slice(1);
    const fs = require("fs"); const tests = [];
    const forced = fs.existsSync(out + "/shutdown-forced") || fs.existsSync(out + "/killed");
    const engineText = fs.existsSync(engineLog) ? fs.readFileSync(engineLog, "utf8") : "";
    const skippedShutdown = engineText.includes("skipping CefShutdown");
    // Counts only: retain proof that the extension-download shutdown guard ran without copying private engine logs.
    const cancelled = [...engineText.matchAll(/shutdown: cancell?ing (\d+) pending Web Store downloads/g)]
      .reduce((sum, match) => sum + Number(match[1]), 0);
    const focus = [...engineText.matchAll(/background-install focus: automatic=[01] parent=[A-Za-z0-9_]+ sheet=[A-Za-z0-9_]+ parentOwner=[01] sheetOwner=[01] guarded=[01]/g)].map(m => m[0]);
    fs.writeFileSync(out + "/shutdown-diagnostics.json", JSON.stringify({cancelledWebStoreDownloads: cancelled, backgroundInstallFocus: focus}, null, 1));
    if (forced || skippedShutdown) {
      tests.push({suite: "process", name: "engine shuts down without a watchdog or skipped CefShutdown", status: "failed",
        reason: forced ? "forced shutdown" : "CefShutdown skipped with live engine objects", durationMs: 0,
        assertions: [], steps: [], metrics: [], artifacts: [], log: [], tags: ["external"]});
    }
    // A launch that ends in the SIGKILL its test asked for (kill-expected: the spec says it must): killed by the script
    // at the marker, not quit, not ended by the app’s own watchdog.
    const killExpected = fs.existsSync(out + "/kill-expected"), killAsked = fs.existsSync(out + "/kill-requested");
    if (killExpected || killAsked) {
      const read = f => fs.existsSync(out + "/" + f) ? fs.readFileSync(out + "/" + f, "utf8").trim() : null;
      const askedMs = Number(read("kill-requested")), killedMs = Number(read("sigkilled")), missed = read("kill-not-received");
      const killed = killAsked && killedMs > 0 && !missed;
      tests.push({suite: "process", name: "the app is SIGKILLed where its test asked (no quit, nothing saved on the way out)",
        status: killed ? "passed" : "failed",
        reason: killed ? null : !killAsked ? "the launch ended without asking for the kill" : missed ? missed : "not killed",
        startedAt: new Date().toISOString(), durationMs: killed ? killedMs - askedMs : 0,
        assertions: [{description: "SIGKILL after kill-requested", passed: killed, detail: killed ? `${killedMs - askedMs} ms after the request` : null, atMs: 0}],
        steps: [], metrics: killed ? [{name: "kill.after_request_ms", unit: "ms", value: killedMs - askedMs}] : [], artifacts: [], log: [], tags: ["external"]});
    }
    const remaining = JSON.parse(fs.readFileSync(out + "/process-drain.json", "utf8")).remainingCount;
    if (remaining) tests.push({suite: "process", name: "all dedicated test-app processes exit", status: "failed",
      reason: `${remaining} process(es) remain`, durationMs: 0, assertions: [], steps: [], metrics: [], artifacts: [], log: [], tags: ["external"]});
    const quitMs = fs.existsSync(quitFile) ? Number(fs.readFileSync(quitFile, "utf8")) : null;
    // A quit Apple event instead of ⌘Q (quit-logout: as macOS logs out; quit-event: none, as the Dock or a script).
    const eventReason = fs.existsSync(out + "/quit-event-sent") ? fs.readFileSync(out + "/quit-event-sent", "utf8").trim() : null;
    // The close light of the last browser window instead (quit-close-light): it closes everything and AppKit quits.
    const systemClose = fs.existsSync(out + "/quit-system-close-sent");
    const closeLight = fs.existsSync(out + "/quit-close-light-sent") || systemClose;
    const namedSuite = fs.existsSync(out + "/quit-suite") ? fs.readFileSync(out + "/quit-suite", "utf8").trim() : "";
    // Private pages at quit (quit-private*): their off-the-record profiles stay referenced once the engine starts
    // closing browsers, and are let go together just before CefShutdown, not as the last page of each closes (DewEngineCore
    // releaseIncognitoContextIfUnused). Read from the last "closing N browsers" line (not the later leftover-window
    // lines). Counts only: no log text is kept.
    if (namedSuite.startsWith("quit-private")) {
      const starts = [...engineText.matchAll(/shutdown: closing \d+ browsers/g)];
      const closing = starts.length ? starts[starts.length - 1].index : -1;
      const after = closing < 0 ? "" : engineText.slice(closing);
      const released = new Set([...after.matchAll(/incognito context (\S+) released/g)].map(m => m[1])).size;
      const kept = new Set([...after.matchAll(/incognito context (\S+) kept for shutdown/g)].map(m => m[1])).size;
      const ok = closing >= 0 && released === 0;
      tests.push({suite: namedSuite, name: "no private profile is let go while quit closes its pages", status: ok ? "passed" : "failed",
        reason: ok ? null : closing < 0 ? "no engine shutdown in the log" : `${released} private profile(s) let go during quit`,
        startedAt: new Date().toISOString(), durationMs: 0,
        assertions: [{description: "no private profile released after the engine began closing browsers", passed: ok,
                      detail: `${released} released, ${kept} kept until CefShutdown`, atMs: 0}],
        steps: [], metrics: [{name: "quit.private_profiles_kept", unit: "count", value: kept}], artifacts: [], log: [], tags: ["external"]});
    }
    const quitSuite = namedSuite.startsWith("quit-") ? namedSuite
      : closeLight ? "quit-close-light" : eventReason === null ? "quit-clean" : eventReason === "none" ? "quit-event" : "quit-logout";
    const quitWhat = systemClose ? "the window’s own close request" : closeLight ? "the close light" : eventReason === null ? "⌘Q" : "the quit Apple event";
    if (eventReason !== null) {
      let reply = null;
      try { reply = JSON.parse(fs.readFileSync(out + "/quit-event-reply.json", "utf8")); } catch {}
      // macOS reads an error in the reply as a cancel: loginwindow shows "Dew interrupted logout". The plain quit gets
      // answer AppKit gave before: userCanceledErr (-128), the first request being cancelled.
      const expected = eventReason === "none" ? -128 : 0;
      const ok = reply !== null && reply.sendError === null && reply.replyError === expected;
      tests.push({suite: quitSuite, name: eventReason === "none" ? "a quit Apple event without a reason gets the same answer from AppKit as before"
                                                                 : "the quit macOS sends as the Mac logs out is answered with no error",
        status: ok ? "passed" : "failed", reason: ok ? null : `reply: ${reply ? JSON.stringify(reply) : "none"}`,
        startedAt: new Date().toISOString(), durationMs: reply ? reply.replyMs : 0,
        assertions: [{description: `reply error ${expected}`, passed: ok, detail: reply ? JSON.stringify(reply) : "no reply file", atMs: 0}],
        steps: [], metrics: reply && reply.replyMs != null ? [{name: "quit.reply_ms", unit: "ms", value: reply.replyMs}] : [],
        artifacts: [], log: [], tags: ["external"]});
    }
    if (quitMs) {
      const dt = Number(exitMs) - quitMs;
      const ok = dt <= 10000 && Number(crashCount) === 0;
      tests.push({suite: quitSuite, name: `app exits within 10 s of ${quitWhat} with no crash report`, status: ok ? "passed" : "failed",
        reason: ok ? null : (Number(crashCount) ? `crash report(s): ${crashNames}` : `exit took ${dt} ms`), startedAt: new Date().toISOString(), durationMs: dt,
        assertions: [{description: "exit within 10 s of the quit request", passed: dt <= 10000, detail: `${dt} ms`, atMs: 0},
                     {description: "no crash report for this pid", passed: Number(crashCount) === 0, detail: crashNames || null, atMs: 0}],
        steps: [], metrics: [{name: "quit.exit_ms", unit: "ms", value: dt}], artifacts: [], log: [], tags: ["external"]});
      // Once the quit starts every window leaves the screen and the app hides (AppDelegate.leaveScreenForQuit), before
      // the teardown of the engine, which can hold the main thread for seconds. The app writes what it saw then.
      let hidden = null;
      try { hidden = JSON.parse(fs.readFileSync(out + "/quit-hidden.json", "utf8")); } catch {}
      const gone = hidden !== null && hidden.visibleWindows === 0 && hidden.hidden === true;
      tests.push({suite: quitSuite, name: `nothing of Dew stays on screen once ${quitWhat} starts the quit`, status: gone ? "passed" : "failed",
        reason: gone ? null : (hidden ? `${hidden.visibleWindows} window(s) visible, hidden ${hidden.hidden}` : "no quit-hidden.json"),
        startedAt: new Date().toISOString(), durationMs: hidden ? hidden.ms : 0,
        assertions: [{description: "no visible window and the app hidden", passed: gone, detail: hidden ? JSON.stringify(hidden) : null, atMs: 0}],
        steps: [], metrics: hidden ? [{name: "quit.hidden_ms", unit: "ms", value: hidden.ms}] : [], artifacts: [], log: [], tags: ["external"]});
      // A window becoming key as the others leave the screen must not become the active one: the session saves the
      // current workspace once more as the app terminates, and the next launch opens its first window on it.
      let kept = null;
      try { kept = JSON.parse(fs.readFileSync(out + "/quit-kept.json", "utf8")); } catch {}
      const same = kept !== null && kept.workspaceKept === true && kept.activeKept === true;
      tests.push({suite: quitSuite, name: `the active window and current workspace stay as they were when ${quitWhat} started the quit`,
        status: same ? "passed" : "failed",
        reason: same ? null : (kept ? `workspace kept ${kept.workspaceKept}, active window kept ${kept.activeKept}` : "no quit-kept.json"),
        startedAt: new Date().toISOString(), durationMs: 0,
        assertions: [{description: "same active window and current workspace at termination", passed: same, detail: kept ? JSON.stringify(kept) : null, atMs: 0}],
        steps: [], metrics: kept ? [{name: "quit.key_changes_while_quitting", unit: "count", value: kept.keyChanges}] : [],
        artifacts: [], log: [], tags: ["external"]});
    } else if (Number(crashCount)) {
      tests.push({suite: "process", name: "no crash report for the app process (incl. teardown after the run)", status: "failed",
        reason: `crash report(s): ${crashNames}`, startedAt: new Date().toISOString(), durationMs: 0,
        assertions: [{description: "no crash report for this pid", passed: false, detail: crashNames, atMs: 0}],
        steps: [], metrics: [], artifacts: [], log: [], tags: ["external"]});
    }
    fs.writeFileSync(out + "/external-results.json", JSON.stringify({tests}, null, 1));
    process.exit(tests.some(t => t.status === "failed") ? 1 : 0);
  ' "$out" "$out/quit-requested" "$exit_ms" "$crash_count" "${(j:, :)crash_names}" "$PROFILE/Chromium/dew-engine.log"
  local ext=$?
  if (( HIDDEN_DISPLAY )) && { [[ -e "$out/hidden-display-blocked" ]] || [[ ! -s "$out/hidden-display-window" ]]; }; then
    log "background test waits: $(cat "$out/hidden-display-blocked" 2>/dev/null || print 'no verified background window')"
    return 75
  fi
  if [[ -s "$out/done" ]]; then
    local rc="$(<"$out/done")"
    (( ext && rc < 1 )) && rc=1
    return $rc
  fi
  log "app exited without completing (crash?)"
  return 4
}

# Internal phase: invoked as `with-gui-lock.sh run-e2e.sh --launch-phase SPEC OUT RESET` with env from the parent.
if (( ${#PHASE_ARGS} )); then
  LOCK_OWNER="$GUI_LOCK_DIR/.gui.lock/owner"
  PROFILE="$DEW_E2E_PROFILE"; FX_URL="$DEW_E2E_FX_URL"
  run_app "${PHASE_ARGS[1]}" "${PHASE_ARGS[2]}" "${PHASE_ARGS[3]}"
  exit $?
fi

# Where this run's scratch goes; checked before anything is made.
SCRATCH="${DEW_E2E_SCRATCH_ROOT:-/tmp}"
[[ "$SCRATCH" == /* && -d "$SCRATCH" && -w "$SCRATCH" && -x "$SCRATCH" ]] || { print -u2 -- "DEW_E2E_SCRATCH_ROOT: not an absolute path to a writable folder: $SCRATCH"; exit 2; }
SCRATCH="${SCRATCH:a}"   # no doubled or trailing slashes: the app and the process check compare the profile path as text
TS="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$ROOT/artifacts/e2e"
# Runs can start in the same second: background runs go side by side, from one checkout too.
if [[ -n "${DEW_E2E_OUTPUT_DIR:-}" ]]; then
  DEST="${DEW_E2E_OUTPUT_DIR:a}"
  mkdir -p "$DEST" || exit 2
else
  DEST="$ROOT/artifacts/e2e/$TS"
  for n in {2..100}; do
    mkdir "$DEST" 2>/dev/null && break
    DEST="$ROOT/artifacts/e2e/$TS-$n"
  done
fi
WORK="$(mktemp -d "$SCRATCH/dew-e2e-$TS-XXXX")" || exit 2
[[ -z ${DEW_E2E_DISPLAY_EVIDENCE_DIR:-} ]] || print -r -- "$DEST" > "$DEW_E2E_DISPLAY_EVIDENCE_DIR/artifacts"
PROFILE="$(mktemp -d "$SCRATCH/dew-e2e-profile-$TS-XXXX")" || exit 2

# ---- real-profile mode: a private clone of the source profile + its preferences suite ----
suite_for() { print -r -- "com.dewbrowser.macos.profile.$(print -rn -- "$1" | shasum -a 256 | cut -c1-24)" }
FX_PID=""
cleanup() {
  [[ -n "$FX_PID" ]] && kill "$FX_PID" 2>/dev/null
  if (( ! KEEP )); then
    for p in "${PROFILE#/private}" "/private${PROFILE#/private}"; do
      defaults delete "$(suite_for "$p")" >/dev/null 2>&1
      rm -f "$HOME/Library/Preferences/$(suite_for "$p").plist"
    done
    rm -rf "$PROFILE"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
if [[ -n "$SOURCE_PROFILE" ]]; then
  SOURCE_DB="$SOURCE_PROFILE/Dew.sqlite"
  [[ -f "$SOURCE_DB" ]] || { log "--profile: no Dew.sqlite in $SOURCE_PROFILE"; exit 2; }
  pgrep -f -- "--user-data-dir=$SOURCE_PROFILE" >/dev/null && { log "--profile: the source profile is open in an app; quit it first"; exit 2; }
  rmdir "$PROFILE"
  PROFILE="$(mktemp -d "$SCRATCH/dew-e2e-real-$TS-XXXX")" && chmod 700 "$PROFILE" || exit 2
  cp -cR "$SOURCE_PROFILE/." "$PROFILE/" || { log "--profile: clone failed"; rm -rf "$PROFILE"; exit 2; }
  for p in "${PROFILE#/private}" "/private${PROFILE#/private}"; do
    defaults export "$(suite_for "$SOURCE_PROFILE")" - 2>/dev/null | defaults import "$(suite_for "$p")" - 2>/dev/null
  done
  log "real profile: private clone of $(basename "$SOURCE_PROFILE") (deleted afterwards)"
fi
# ---- a profile kept across runs (DEW_E2E_PROFILE_DIR): the same Mac again ----
# Only a folder this option made (its mark) or an empty one: never a real profile, which would get test data, and a sync
# suite's test account, with neither a reset nor a private run's guard. Never one an app has open.
if [[ -n "${DEW_E2E_PROFILE_DIR:-}" ]]; then
  [[ "$DEW_E2E_PROFILE_DIR" == /* && -z "$SOURCE_PROFILE" ]] || { log "DEW_E2E_PROFILE_DIR: an absolute folder, and not with --profile"; exit 2; }
  kept_dir="${DEW_E2E_PROFILE_DIR:a}"
  mkdir -p "$kept_dir" && chmod 700 "$kept_dir" || exit 2
  if [[ ! -f "$kept_dir/.dew-e2e-kept-profile" && -n "$(print -l "$kept_dir"/*(DN))" ]]; then
    log "DEW_E2E_PROFILE_DIR: $kept_dir isn't empty and wasn't made by this option (no .dew-e2e-kept-profile): refusing"; exit 2
  fi
  pgrep -f -- "--user-data-dir=$kept_dir" >/dev/null && { log "DEW_E2E_PROFILE_DIR: $kept_dir is open in an app; quit it first"; exit 2; }
  : > "$kept_dir/.dew-e2e-kept-profile" || exit 2
  rmdir "$PROFILE"
  PROFILE="$kept_dir"
  KEEP=1
fi

if (( BUILD )); then
  log "building $CONFIG…"
  { xcodegen generate --quiet && xcodebuild -project Dew.xcodeproj -scheme Dew -configuration "$CONFIG" \
      -derivedDataPath "$DERIVED" build -quiet; } > "$WORK/build.log" 2>&1
  if (( $? )); then log "BUILD FAILED (see $DEST/build.log)"; cp "$WORK/build.log" "$DEST/"; grep -E "error:" "$WORK/build.log" | head -20; exit 2; fi
fi
[[ -x "$APP/Contents/MacOS/Dew" ]] || { log "app not found: $APP"; exit 2; }
python3 "$ROOT/Tests/E2E/tools/build-manifest.py" "$APP" "$ROOT" "$DEST/build-identity.json" || exit 2

# ---- fixture server (free ports; dies with this script) ----
node "$ROOT/scripts/fixture-server.mjs" --port-file "$WORK/fixtures.json" --log "$WORK/fixture-server.log" --quiet --parent-pid $$ >/dev/null &
FX_PID=$!
for i in {1..100}; do [[ -s "$WORK/fixtures.json" ]] && break; sleep 0.1; done
[[ -s "$WORK/fixtures.json" ]] || { log "fixture server did not start"; exit 2; }
FX_URL="$(node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).url)' "$WORK/fixtures.json")"
export DEW_E2E_REAL_PROFILE="$SOURCE_PROFILE"
export DEW_E2E_APP="$APP"
export DEW_E2E_PROFILE="$PROFILE" DEW_E2E_FX_URL="$FX_URL" DEW_E2E_MOCK="$MOCK" DEW_E2E_CAPTURE="$CAPTURE" \
       DEW_E2E_TIMEOUT="$TIMEOUT" DEW_E2E_TIMEOUT_GIVEN="$TIMEOUT_SET" DEW_E2E_TIMEOUT_PER_TEST="${DEW_E2E_TIMEOUT_PER_TEST:-20}" \
       DEW_E2E_EXTRA="$EXTRA" DEW_E2E_STRICT_FG="$STRICT_FG" DEW_E2E_FOREGROUND_TESTS="$FG_TESTS" \
       DEW_E2E_SHARD="$SHARD" DEW_E2E_SHARD_TIMINGS="$SHARD_TIMINGS"
log "fixtures at $FX_URL"

# Short, filesystem-safe directory name for a spec (long globs → prefix + checksum).
phase_dir() {
  local clean="${1//[^A-Za-z0-9_-]/_}"
  if (( ${#clean} > 48 )); then print -r -- "${clean[1,40]}-$(print -rn -- "$1" | cksum | cut -d' ' -f1)"; else print -r -- "$clean"; fi
}

resolve_phases

# Each launch's folder: the spec's, with -2, -3… for the same spec again ("A;A" reruns back to back).
typeset -a PHASE_DIRS; typeset -A dir_seen
for phase in "${PHASES[@]}"; do
  d="$(phase_dir "${phase%:*}")"; (( dir_seen[$d]++ )); (( dir_seen[$d] > 1 )) && d="$d-${dir_seen[$d]}"; PHASE_DIRS+=("$d")
done

RC=0
RESULTS=()
for (( pi = 1; pi <= ${#PHASES}; pi++ )); do
  phase="${PHASES[$pi]}"
  spec="${phase%:*}"; reset="${phase##*:}"
  out="$WORK/out-${PHASE_DIRS[$pi]}"
  # Only the app launch holds its place in the GUI queue (shared with other runs via scripts/with-gui-lock.sh): alone
  # in the foreground, side by side with other background runs in background mode. Stress and perf suites run alone
  # either way (`all` has stress in it).
  queue_mode=(); [[ "$DEW_BG" != 0 && ",$spec," != *,(all|stress|perf|uiperf)* ]] && queue_mode=(--background)
  (( ! HIDDEN_DISPLAY )) || queue_mode=(--hidden-display)
  [[ -z ${DEW_E2E_DISPLAY_EVIDENCE_DIR:-} ]] || print -r -- "$out" > "$DEW_E2E_DISPLAY_EVIDENCE_DIR/phase"
  DEW_E2E_PHASE_EXTRA="${PHASE_EXTRA[$spec]:-}" DEW_E2E_PHASE_KILL="${PHASE_KILL[$spec]:-0}" \
    "$ROOT/scripts/with-gui-lock.sh" $queue_mode "$0" --launch-phase "$spec" "$out" "$reset" ${${CONFIG:#Debug}:+--release}; prc=$?
  # A kept profile's mark again: a launch's reset of an empty folder takes it with the rest.
  [[ -n "${DEW_E2E_PROFILE_DIR:-}" && -d "$PROFILE" ]] && : > "$PROFILE/.dew-e2e-kept-profile"
  RESULTS+=("$out/results.json")
  # A failed launch outranks a later one that was only ENV-blocked (3).
  (( prc > RC && !(RC == 1 && prc == 3) || (RC == 3 && prc == 1) )) && RC=$prc
  # Launch stress counts hung launches: a timeout ends that launch only.
  [[ $prc == 75 || ( $prc == 4 && "$SPEC" != launch-stress-b* ) ]] && break
done

# ---- collect ----
for (( pi = 1; pi <= ${#PHASES}; pi++ )); do
  out="$WORK/out-${PHASE_DIRS[$pi]}"
  [[ -d "$out" ]] && rsync -a "$out/" "$DEST/${PHASE_DIRS[$pi]}/"
done
cp "$WORK/fixture-server.log" "$WORK/fixtures.json" "$DEST/" 2>/dev/null
[[ -f "$WORK/build.log" ]] && cp "$WORK/build.log" "$DEST/"
# History strings and external diagnostics are outside the in-app library scrub. Redact and verify the collected
# private output before report.mjs can print any assertion or log text. Fail closed if the privacy gate cannot run.
if [[ -n "$SOURCE_PROFILE" ]]; then
  if ! python3 "$ROOT/Tests/E2E/tools/profile-leak-check.py" --redact "$SOURCE_DB" "$DEST"; then
    log "private output withheld: privacy check failed"
    chmod -R go-rwx "$DEST"
    exit 4
  fi
fi
# Input a test left held (a modifier key, a drag's button), let go by the runner after that test (E2EHeldModifiers), and
# browser windows a test left open, closed after it (E2ELeftoverWindows).
for f in "$DEST"/*/(held-input|left-windows).txt(N); do
  while IFS= read -r line; do log "⚠︎ ${line#* }"; done < "$f"
done
REPORTS=()
for r in "${RESULTS[@]}"; do
  rel="${r#$WORK/out-}"; f="$DEST/${rel%%/*}/results.json"; [[ -f "$f" ]] && REPORTS+=("$f")
done
if (( ${#REPORTS} )); then
  node "$ROOT/Tests/E2E/tools/report.mjs" "${REPORTS[@]}" --md "$DEST/summary.md"
else
  log "no results.json produced"
fi
EXT_CRASH=($DEST/*/crash-external/*(N))
(( ${#EXT_CRASH} )) && { log "CRASH REPORTS: ${EXT_CRASH[*]}"; (( RC < 1 )) && RC=1; }
[[ -n "${DEW_E2E_OUTPUT_DIR:-}" ]] || ln -sfn "${DEST:t}" "$ROOT/artifacts/e2e/latest"
log "artifacts: $DEST (exit $RC)"
(( OPEN )) && open "$DEST"
rm -rf "$WORK"
exit $RC
