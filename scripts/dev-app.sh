#!/bin/zsh
# Runs this checkout's dev build as an isolated instance: its own profile and settings, and its own mock Dew
# backend on a free port (scripts/mock-dew), signed in to a demo account. Every checkout, and every --name within
# one, is a separate instance, so checkouts never share data, sessions or ports, and nothing reaches
# the real backend. The mock keeps its data in memory: each start is a fresh demo account with an empty sync. Each
# account signed in to has its own data in the profile (`profile/Accounts/`), as on a Mac.
# An instance lives entirely in the checkout's build/dev-app/<name> (`default` without --name), its settings included
# (`--settings-in-profile`): removing the worktree, or `make clean`, removes it too.
# The app opens behind whatever the user is working in and never makes itself the active app (`open -g`,
# `--no-activate`), so a scripted run doesn't take the user's focus; --foreground brings it in front instead.
#
# Usage: scripts/dev-app.sh [start] [--name N] [--try] [--signed-out] [--setup] [--reset] [--foreground] [--release] [--sigmaos-offer] [--search-from-any-app]
#                          [--first-launch] [--real-profile [--title T]] [--backend dev|URL] [--billing FIXTURE] [-- app args...]
#        scripts/dev-app.sh stop [--name N|--all] [--purge]   quit the instance and its mock (--all: every instance of
#                                                          this checkout; --purge: delete their data too)
#        scripts/dev-app.sh status [--name N]             profile, backend URL and pids
#        scripts/dev-app.sh list                          every instance in this repository's worktrees, running or not
#   --name N       a second (third, …) instance of the same checkout
#   A signed-in copy opens past Dew's setup: the demo account's folder in the profile says setup is finished
#   (onboarding.json, as finishing setup writes it), made before a fresh profile's first start.
#   --signed-out   start signed out (the mock still runs, so signing in by email works against it), on setup when the
#                  profile hasn't finished it
#   --setup        signed in, but on Dew's setup (from its start if the demo account had finished it)
#   --reset        start from an empty profile
#   --foreground   open in front and let the app activate itself, as when the user opens it
#   --this-desktop open on the desktop in use, behind the app in front, not on the last other desktop (a Debug build's
#                  default: `--dev-space`, only the windows' placement)
#   --first-launch a brand-new user's first launch, as they see it: an empty profile, signed out, in front, with the
#                  first-launch intro in real time (`--intro`; a dev copy holds it back otherwise), then the sign-in card
#                  and setup. Instance `first-launch` unless --name, so the default instance's profile stays. It takes
#                  the screen while the intro plays (clicks and keys go nowhere, ⌘Q quits): on a person's Mac only
#                  when they ask to see it. Sign up with any email: the start output prints the `curl` that reads the
#                  code from the mock. Setup's "Make Dew my default" makes this build the Mac's real default browser,
#                  and --reset doesn't undo it (LaunchServices keeps it): the next run's default page then isn't a
#                  new user's, and links from other apps open this dev id's copy. The start warns when it's so; put
#                  it back in System Settings › Desktop & Dock › Default web browser. Setup's import reads this Mac's
#                  real browsers (it may ask for a browser's Safe Storage password) and copies what it brings into
#                  the instance's profile: pick Start fresh to keep real data out; `stop --name first-launch --purge`
#                  deletes the profile. It runs the build from build/DerivedData, not an Applications folder, so
#                  the welcome card has no "Keep Dew in the Dock" tick (an installed Dew in /Applications shows it).
#                  Add `-- --intro-reduce-motion` for Reduce Motion's fade.
#   --backend dev|URL  a real Dew server instead of the mock: give its URL, or `dev` for Dew's dev server (Dew's own
#                  build only: Private/scripts/dev-app-server.zsh says where it is). Signed out (the server has no demo
#                  account), so signing in makes a real account on that server: "Continue with Google" through it, for
#                  one. Never production: api.dewbrowser.com is refused, and so are the hosts in
#                  Private/scripts/dev-app-production-hosts when the checkout has it.
#   --try          (Dew's own build only, as `--backend dev`) the copy to hand someone trying a change: the app as
#                  people get it, on the dev server (real Dew Agent), in front (`--foreground`), signed in to a
#                  throwaway account of its own there and past the welcome, sign-in and setup, with tips and hints on
#                  and Classic sidebar off as a new account has them. Not a tool launch (no --skip-onboarding): setup is
#                  skipped by the account's onboarding.json, as for the demo account. The account
#                  (dew-try+<time>@example.com, named "Dew Tester", setup finished) is made at the first start (signed
#                  in by email on the dev server) and kept in build/dev-app/<name>/try-account.json; `stop --purge`
#                  deletes it on the server. A Log out in the copy ends its session: the next start signs in to the same
#                  account again. Instance `try` unless --name. With --app, another worktree's build (`--try --app
#                  <worktree>/build/DerivedData/Build/Products/Debug/Dew.app`); a second build open at the same time
#                  needs its own --name (each instance has its own account).
#   --billing FIXTURE  billing on for the demo account, as one of the mock's fixtures (Private/scripts/mock-dew/billing.mjs;
#                  a checkout without Private/ has no billing and refuses it):
#                  free, free-ceiling, pro, pro-low, max, out, canceling, max-to-pro. Plan & usage, the credit prompts and a test checkout page
#                  then show. Without it billing is off, as on the real server today.
#   --release      the Release build (build/DerivedData/Build/Products/Release; CONFIG=Release make build)
#   --app PATH     another copy of the build (scripts/permission-trial.sh's, with its own bundle id)
#   --glass-lab    the developer-only glass lab (`make build GLASS=lab`, in build/DerivedData-maxglass; every build
#                  draws our own glass, the lab also reads its switches), named "Glass Lab" unless --title says
#                  otherwise. App args `--dew-glass=…` pick its arm (MaxGlass.swift). `--max-glass` is its old name.
#   --sigmaos-offer  offer SigmaOS's data as the real app does (the passwords sheet's SigmaOS source, setup's SigmaOS
#                  account). Dev copies never do otherwise: it would copy this Mac's real SigmaOS data into the dev profile.
#   --search-from-any-app  start with "Search from anywhere" on (⌥⌘N from another app, a system-wide key). Dev copies
#                  start with it off (Settings › Shortcuts turns it on): macOS gives the key to every app that asks, so a
#                  copy would take ⌥⌘N from the Dew in front.
#   --real-profile the copy to hand someone who asks for "the app to test": this build on a snapshot of the
#                  Mac's real Dew profile (scripts/profile-snapshot.sh: their workspaces, pages, applets, settings and
#                  website data; sites show signed out, a copy can't read the installed app's logins), signed out of
#                  Dew so it never syncs, past the welcome screen. Instance `real-profile` unless --name; the snapshot
#                  is taken at its first start and kept, --reset takes a fresh one. Only a build with a dev bundle id
#                  (Config/identity.local.xcconfig): one with the real app's shares its Dock tile, icon, settings and
#                  saved windows, and permission prompts come back per id. It starts with --skip-onboarding, which the
#                  app takes for an automated run: the permission guide's "Open System Settings" does nothing, and it
#                  doesn't offer to translate pages by itself.
#                  The Dock shows the copy as "Dew <Feature> (Dev)", never "Dew": it opens a copy of the build with
#                  that name (build/dev-app/<name>/Dew <Feature> (Dev).app, remade and signed at each start). <Feature> is the
#                  checkout folder's name in words (worktree `workspace-row`: "Dew Workspace Row (Dev)"), or --title T
#                  (scripts/dev-name.sh; every dev build shows that name, the folder's, as its own).
#                  Their pick of Dew's icon isn't copied either, so the Dock tile keeps the dev icon.
setopt no_unset pipe_fail
ROOT="${0:A:h:h}"
INSTANCES="$ROOT/build/dev-app"
# Dew's own build: its dev server, for --backend dev and --try (the helper has `dev_app_dev_backend`, `make_try_account`).
[[ -f "$ROOT/Private/scripts/dev-app-server.zsh" ]] && source "$ROOT/Private/scripts/dev-app-server.zsh"
DEMO_EMAIL=demo@example.com
DEMO_ID=DE000000-0000-4000-8000-000000000001

cmd=start
[[ $# -gt 0 && "$1" != -* ]] && { cmd="$1"; shift }
name="" signed_out=0 setup=0 reset=0 purge=0 all=0 foreground=0 this_desktop=0 config=Debug app_override="" sigmaos_offer=0 search_any_app=0 real=0 title="" first=0 maxglass=0 backend="" try=0 billing=""
typeset -a app_args
while (( $# )); do
  case "$1" in
    --name) name="${2:?--name needs a value}"; shift ;;
    --name=*) name="${1#*=}" ;;
    --signed-out) signed_out=1 ;;
    --setup) setup=1 ;;
    --reset) reset=1 ;;
    --foreground) foreground=1 ;;
    --this-desktop) this_desktop=1 ;;
    --purge) purge=1 ;;
    --all) all=1 ;;
    --release) config=Release ;;
    --app) app_override="${2:?--app needs a path}"; shift ;;
    --glass-lab|--max-glass) maxglass=1 ;;
    --own-glass) print -u2 "--own-glass is gone: every build draws our own glass (plain \`make build\`)"; exit 2 ;;
    --sigmaos-offer) sigmaos_offer=1 ;;
    --search-from-any-app) search_any_app=1 ;;
    --real-profile) real=1 ;;
    --first-launch) first=1 ;;
    --title) title="${2:?--title needs a value}"; shift ;;
    --title=*) title="${1#*=}" ;;
    --backend) backend="${2:?--backend needs dev or a URL}"; shift ;;
    --backend=*) backend="${1#*=}" ;;
    --try) try=1 ;;
    --billing) billing="${2:?--billing needs a fixture}"; shift ;;
    --billing=*) billing="${1#*=}" ;;
    --) shift; app_args=("$@"); break ;;
    *) print -u2 "unknown option: $1"; exit 2 ;;
  esac
  shift
done

[[ -n "$billing" && ! -f "$ROOT/Private/scripts/mock-dew/billing.mjs" ]] && { print -u2 -r -- "--billing needs Private/ (its mock billing, docs/public-repo.md)"; exit 2 }

# <checkout folder>/<instance name>, as messages and `list` show it.
label() { print -r -- "${1:h:h:h:t}/${1:t}" }
(( real )) && [[ -z "$name" ]] && name=real-profile
(( real )) && signed_out=1
(( real && first )) && { print -u2 "--first-launch and --real-profile don't go together"; exit 2 }
(( first )) && [[ -z "$name" ]] && name=first-launch
(( first )) && { signed_out=1 reset=1 foreground=1 }
if (( try )); then
  (( real || first || setup || signed_out )) && { print -u2 -r -- "--try doesn't go with --real-profile, --first-launch, --setup or --signed-out"; exit 2 }
  [[ -z "$backend" || "$backend" == dev ]] || { print -u2 -r -- "--try runs on the dev server only (no --backend URL)"; exit 2 }
  (( ${app_args[(I)--skip-onboarding]} )) && { print -u2 -r -- "--try is past setup without --skip-onboarding (a tool launch: no tips)"; exit 2 }
  [[ -z "$name" ]] && name=try
  backend=dev foreground=1
fi
if [[ "$backend" == dev ]]; then
  (( $+functions[dev_app_dev_backend] )) || { print -u2 -r -- "--try and --backend dev need Dew's own build (docs/public-repo.md), which this checkout isn't: leave them out for the mock, or give --backend URL"; exit 2 }
  backend="$(dev_app_dev_backend)" || exit 2
fi
if [[ -n "$backend" ]]; then
  backend="${backend%/}"
  [[ "$backend" == https://* || "$backend" == http://127.0.0.1:* ]] || { print -u2 -r -- "--backend: an https URL (or http://127.0.0.1:PORT)"; exit 2 }
  # Production's other addresses, in Dew's own build: one host a line in Private/scripts/dev-app-production-hosts.
  typeset -a production_hosts=(api.dewbrowser.com)
  [[ -f "$ROOT/Private/scripts/dev-app-production-hosts" ]] &&
    production_hosts+=(${(f)"$(grep -v -e '^#' -e '^[[:space:]]*$' "$ROOT/Private/scripts/dev-app-production-hosts")"})
  (( ${production_hosts[(Ie)${${${backend#*://}%%[/:]*}:l}]} )) && { print -u2 -r -- "--backend: never production ($backend)"; exit 2 }
  (( real )) && { print -u2 -r -- "--backend and --real-profile don't go together"; exit 2 }
  (( try )) || signed_out=1
fi
INSTANCE="$INSTANCES/${name:-default}"
PROFILE="$INSTANCE/profile"
derived="$ROOT/build/DerivedData"
(( maxglass )) && { derived="$ROOT/build/DerivedData-maxglass"; [[ -n "$title" ]] || title="Glass Lab" }
APP="${app_override:-$derived/Build/Products/$config/Dew.app}"
PRODUCTION_ID=com.dewbrowser.macos
# A profile, its settings included (<profile>/settings.plist; a real-profile snapshot's through profile-snapshot.sh, which
# also clears macOS's cached copy of them).
delete_profile() {
  if [[ -f "$1/.profile-snapshot" ]]; then "$ROOT/scripts/profile-snapshot.sh" drop "$1"; else rm -rf "$1"; fi
}

# A recorded pid counts only while it is still this instance's process (pids are reused).
app_pid() {
  local pid; [[ -s "$1/app.pid" ]] || return 1; pid="$(<"$1/app.pid")"
  ps -p "$pid" -o command= 2>/dev/null | grep -qF -- "--user-data-dir=$1/profile" && print -r -- "$pid"
}
mock_pid() {
  local pid; [[ -s "$1/mock.pid" ]] || return 1; pid="$(<"$1/mock.pid")"
  ps -p "$pid" -o command= 2>/dev/null | grep -qF -- "--port-file $1/mock.json" && print -r -- "$pid"
}
mock_url() { [[ -s "$1/mock.json" ]] && node -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).url)' "$1/mock.json" }

stop_instance() {
  local dir="$1" pid
  if pid="$(app_pid "$dir")"; then
    kill -TERM "$pid" 2>/dev/null
    for i in {1..100}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
    kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null
  fi
  if pid="$(mock_pid "$dir")"; then kill "$pid" 2>/dev/null; fi
  rm -f "$dir/app.pid" "$dir/mock.pid" "$dir/mock.json" "$dir/backend"
}

# --try's throwaway account on the dev server (try-account.json: server, email, id, session token; 0600) is made by
# `make_try_account FILE SERVER [EMAIL]`, from Private/scripts/dev-app-server.zsh: kept across starts, so the copy stays
# signed in to it; deleted on the server by `stop --purge`. With an email: a new session for that account (its session
# ended: Log out in the copy ends it on the server).
try_field() { node -p 'JSON.parse(require("fs").readFileSync(process.argv[1]))[process.argv[2]]' "$1" "$2" 2>/dev/null }
# A session that ended is renewed first (sign in to the account again), so its token can delete it. `drop`: the caller
# removes the file whatever happens, so a failure doesn't say it stays.
delete_try_account() {
  local file="$1/try-account.json" kept=""
  [[ "${2:-}" == drop ]] || kept=" (its details stay in $1/try-account.json)"
  [[ -s "$file" ]] || return 0
  if try_session_ended "$file"; then
    make_try_account "$file" "$(try_field "$file" backend)" "$(try_field "$file" email)" \
      || { print -u2 -r -- "could not sign in to $(try_field "$file" email) again to delete it$kept"; return 1 }
  fi
  node - "$file" <<'JS' || { print -u2 -r -- "could not delete the try account on its server$kept"; return 1 }
const a = JSON.parse(require('fs').readFileSync(process.argv[2], 'utf8'))
fetch(`${a.backend}/v1/me`, { method: 'DELETE', headers: { Authorization: `Bearer ${a.token}` } })
  .then((r) => { if (r.status >= 300) throw new Error(`HTTP ${r.status}`); console.log(`deleted ${a.email} on the dev server`) })
  .catch((e) => { console.error(String(e.message ?? e)); process.exit(1) })
JS
  rm -f "$file"
}
# True when the stored session ended (HTTP 401). False while it works, or when the server couldn't say (a start goes on
# with it).
try_session_ended() {
  node - "$1" <<'JS'
const a = JSON.parse(require('fs').readFileSync(process.argv[2], 'utf8'))
fetch(`${a.backend}/v1/me`, { headers: { Authorization: `Bearer ${a.token}` } })
  .then((r) => process.exit(r.status === 401 ? 0 : 1), () => process.exit(1))
JS
}

case "$cmd" in
  start) ;;
  stop)
    typeset -a dirs=("$INSTANCE"(N/))
    (( all )) && dirs=("$INSTANCES"/*(N/))
    (( ${#dirs} )) || { print "no instance to stop"; exit 0 }
    for dir in $dirs; do
      stop_instance "$dir"
      if (( purge )); then
        delete_try_account "$dir" || continue
        delete_profile "$dir/profile"
        rm -rf "$dir"
        print "stopped and deleted $(label "$dir")"
      else
        print "stopped $(label "$dir") (its profile stays in $dir/profile; --purge deletes it)"
      fi
    done
    exit 0 ;;
  status)
    [[ -d "$INSTANCE" ]] || { print "no instance $(label "$INSTANCE")"; exit 1 }
    print "instance: $(label "$INSTANCE")"
    print "profile:  $PROFILE"
    print "app:      $(app_pid "$INSTANCE" || print 'not running')"
    if [[ -s "$INSTANCE/backend" ]]; then print -r -- "backend:  $(<"$INSTANCE/backend")"
    else print "backend:  $(mock_pid "$INSTANCE" >/dev/null && print -r -- "$(mock_url "$INSTANCE")/mock-api (mock)" || print 'not running')"; fi
    exit 0 ;;
  list)
    for worktree in ${(f)"$(git -C "$ROOT" worktree list --porcelain | sed -n 's/^worktree //p')"}; do
      for dir in "$worktree/build/dev-app"/*(N/); do
        state=stopped
        app_pid "$dir" >/dev/null && state="running, pid $(app_pid "$dir")"
        print -r -- "$(label "$dir")  ($state)  $dir"
      done
    done
    exit 0 ;;
  *) print -u2 "unknown command: $cmd (start, stop, status, list)"; exit 2 ;;
esac

build_cmd="make build"; (( maxglass )) && build_cmd="make build GLASS=lab"
[[ $config == Release ]] && build_cmd="CONFIG=Release $build_cmd"
[[ -x "$APP/Contents/MacOS/Dew" ]] || { print -u2 "no build at $APP: run \`$build_cmd\` first"; exit 2 }
[[ -n "$backend" ]] || command -v node >/dev/null || { print -u2 "the mock backend needs Node.js (brew install node)"; exit 2 }
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null)"
if [[ "$bundle_id" == "$PRODUCTION_ID" ]]; then
  fix="give the checkout a dev id (\`print 'DEW_BUNDLE_ID = com.dewbrowser.macos.dev' > Config/identity.local.xcconfig\`), then \`$build_cmd\`"
  if (( real )); then
    print -u2 "this build has the real app's bundle id ($PRODUCTION_ID): $fix"
    exit 2
  fi
  print -u2 "note: this build has the real app's bundle id, so the Dock shows it on the installed Dew's tile with its icon; $fix"
fi
if (( real )) && [[ -n "$(ls -A "$PROFILE" 2>/dev/null)" && ! -f "$PROFILE/.profile-snapshot" ]] \
   && { (( ! reset )) || app_pid "$INSTANCE" >/dev/null }; then
  print -u2 "$(label "$INSTANCE") isn't a real-profile copy (an ordinary instance, or a snapshot that was cut off): stop it and add --reset to replace its data with a snapshot, or pick another --name"
  exit 2
fi
if pid="$(app_pid "$INSTANCE")"; then
  print "$(label "$INSTANCE") is already running (pid $pid); \`scripts/dev-app.sh stop${name:+ --name $name}\` quits it"
  exit 0
fi
# A mock left behind by an app that crashed or was killed.
stop_instance "$INSTANCE" 2>/dev/null || true
(( reset )) && delete_profile "$PROFILE"
if (( real )) && [[ ! -f "$PROFILE/.profile-snapshot" ]]; then
  delete_profile "$PROFILE"
  print "taking a snapshot of this Mac's real Dew profile…"
  "$ROOT/scripts/profile-snapshot.sh" make "$PROFILE" --settings-file >/dev/null || exit 1
fi
mkdir -p "$PROFILE"
fresh=0; [[ -z "$(ls -A "$PROFILE")" ]] && fresh=1

rm -f "$INSTANCE/backend"
typeset -a backend_args
if [[ -n "$backend" ]]; then
  print -r -- "$backend (real server)" > "$INSTANCE/backend"
  backend_args=("--dew-api=$backend")
else
  node "$ROOT/scripts/fixture-server.mjs" --port 0 --alt-port 0 --port-file "$INSTANCE/mock.json" \
    --log "$INSTANCE/mock.log" --quiet >/dev/null 2>&1 &!
  print -r -- $! > "$INSTANCE/mock.pid"
  for i in {1..100}; do [[ -s "$INSTANCE/mock.json" ]] && break; sleep 0.1; done
  URL="$(mock_url "$INSTANCE")" || { print -u2 "the mock backend did not start (see $INSTANCE/mock.log)"; stop_instance "$INSTANCE"; exit 1 }
  backend_args=("--dew-api=$URL/mock-api")
fi

# The app reads a file token store for copies with another bundle id or a mock backend (BackendWiring): a token written
# there is a signed-in session. The id and the token stay the same across starts, so the profile's account folder is the
# demo account's (--try: its throwaway account's) every time.
TOKEN_FILE="$PROFILE/dew-account.token"
account_token=dew_dev_demo account_id=$DEMO_ID account_email=$DEMO_EMAIL
rm -f "$TOKEN_FILE"
if (( try )); then
  ACCOUNT_FILE="$INSTANCE/try-account.json"
  # Another server's account (the dev server changed): deleted there if it can be, and never sent to this one.
  if [[ -s "$ACCOUNT_FILE" ]] && [[ "$(node -p 'JSON.parse(require("fs").readFileSync(process.argv[1])).backend' "$ACCOUNT_FILE" 2>/dev/null)" != "$backend" ]]; then
    delete_try_account "$INSTANCE" drop || print -u2 -r -- "note: it stays on its server; this start makes one on $backend"
    rm -f "$ACCOUNT_FILE"
  fi
  # A session that ended (Log out in the copy ends it on the server) would open the copy on the sign-in: the same
  # account is signed in to again, so its folder and data stay. A new account if that fails.
  if [[ -s "$ACCOUNT_FILE" ]] && try_session_ended "$ACCOUNT_FILE"; then
    again="$(try_field "$ACCOUNT_FILE" email)"
    print "$again's session ended (Log out?): signing in to it again…"
    make_try_account "$ACCOUNT_FILE" "$backend" "$again" \
      || { print -u2 "could not: $again stays on the dev server; making a new account"; rm -f "$ACCOUNT_FILE" }
  fi
  if [[ ! -s "$ACCOUNT_FILE" ]]; then
    print "making a throwaway account on the dev server…"
    make_try_account "$ACCOUNT_FILE" "$backend" || { print -u2 "could not make the try account on $backend"; exit 1 }
  fi
  IFS=$'\t' read -r account_id account_email account_token < <(node -e \
    'const a = JSON.parse(require("fs").readFileSync(process.argv[1])); console.log([a.id, a.email, a.token].join("\t"))' "$ACCOUNT_FILE")
  [[ -n "$account_token" ]] || { print -u2 "unreadable $ACCOUNT_FILE: \`stop --name $name --purge\` and start again"; exit 1 }
elif (( ! signed_out )); then
  curl -sf -o /dev/null -X POST "$URL/mock-api/__mock/user" -H 'Content-Type: application/json' \
    -d "{\"email\":\"$DEMO_EMAIL\",\"id\":\"$DEMO_ID\",\"name\":\"Demo User\",\"plan\":\"Pro\",\"tokens\":[\"$account_token\"]${billing:+,\"billing\":\"$billing\"}}" \
    || { print -u2 "could not create the demo account"; stop_instance "$INSTANCE"; exit 1 }
fi
if (( ! signed_out )); then
  print -rn -- "$account_token" > "$TOKEN_FILE"
  chmod 600 "$TOKEN_FILE"
  # Past setup (--setup: on it): the account's folder's onboarding.json, as OnboardingStateStore.markCompleted
  # writes it (a plain JSONEncoder: the date in seconds from 2001; the registry's are ISO 8601). A fresh profile gets
  # the folder first, registered as the app registers one (AccountDataFolders: the registry, the folder's account.json,
  # the Mac signed in under the token's digest), so its first start opens it. --try does the same in a profile that
  # already has data (a new account after a Log out, or a mock instance's profile): its folder joins the registry, as
  # a new account's does when it signs in on a Mac, and the Mac is signed in to it. Prints the folder's name.
  if folder="$(node - "$PROFILE/Accounts" "$account_id" "$account_email" "$(print -rn -- "$account_token" | shasum -a 256 | cut -c1-32)" $fresh $setup $try <<'JS'
const fs = require('fs'), path = require('path'), [dir, id, email, digest, fresh, setup, tryMode] = process.argv.slice(2)
const registryFile = path.join(dir, 'accounts.json'), write = (file, value) => fs.writeFileSync(file, JSON.stringify(value, null, 2))
const registry = fs.existsSync(registryFile) ? JSON.parse(fs.readFileSync(registryFile, 'utf8')) : null
let folder = registry?.folders?.find(f => f.accountID === id && (f.state ?? 'ready') === 'ready')?.name
const signedIn = { accountID: id, email, tokenDigest: digest }
if (!folder && (fresh === '1' || (tryMode === '1' && registry))) {
  folder = require('crypto').randomUUID().toUpperCase()
  fs.mkdirSync(path.join(dir, folder), { recursive: true })
  write(path.join(dir, folder, 'account.json'), { accountID: id, email })
  const now = new Date().toISOString().replace(/\.\d+Z$/, 'Z')
  const entry = { name: folder, accountID: id, email, state: 'ready', created: now, claimed: now }
  write(registryFile, registry ? { ...registry, folders: [...registry.folders, entry], signedIn } : { version: 1, folders: [entry], signedIn })
} else if (folder && tryMode === '1') {
  write(registryFile, { ...registry, signedIn })
}
if (!folder) process.exit(0)
const file = path.join(dir, folder, 'onboarding.json')
const completed = fs.existsSync(file) && JSON.parse(fs.readFileSync(file, 'utf8')).completed === true
if (setup === '1') { if (completed) fs.rmSync(file) }
else if (!completed) write(file, { completed: true, completedAt: Date.now() / 1000 - 978307200 }) // Foundation's Date: from 2001
console.log(folder)
JS
)"; then
    (( try )) && [[ -z "$folder" ]] \
      && print -u2 -r -- "note: the profile has no account registry to add the try account to, so the copy may open on setup: add --reset"
  else
    folder="" && print -u2 "note: could not mark setup finished; the copy may open on setup"
  fi
  # --try: Classic sidebar as a new account's (off: AppServices stores it as setup finishes). With nothing stored, the
  # app's launch reads an account that finished setup as one from before the switch and keeps it on.
  if (( try )) && [[ -n "$folder" ]]; then
    settings="$PROFILE/Accounts/$folder/settings.plist"
    /usr/libexec/PlistBuddy -c 'Print :classicSidebar' "$settings" >/dev/null 2>&1 \
      || /usr/libexec/PlistBuddy -c 'Add :classicSidebar bool false' "$settings" >/dev/null \
      || print -u2 "note: could not set Classic sidebar off; it may start on"
  fi
fi

# Through LaunchServices (a direct exec makes Chromium treat the window as occluded). The Keychain is never used, even
# by a build with the production bundle id: Chromium's mock keychain and the in-memory password store. Saved window
# state is per bundle id, shared by every instance, so it is ignored; component downloads stay in the foreground
# because the background downloader shares one session per bundle id and stalls while another instance runs.
typeset -a open_flags=(-n -g) behind=(--no-activate)
(( foreground )) && { open_flags=(-n); behind=() }
# The last desktop that isn't the one in use (`scripts/e2e-background.sh` picks it: the marker file's desktop number, if
# someone set one, is where their tests run, not where they work): every window of the copy opens and stays there
# (`--dev-space`: the placement alone, not E2E's background mode, so it is still an ordinary dev copy: sign-in card,
# onboarding, its account's data, sound). Only a Debug build has the harness code that moves windows. Not for a copy the
# person is meant to try (--foreground, --real-profile, --first-launch) or with --this-desktop.
typeset -a desktop_args=()
if (( ! foreground && ! this_desktop && ! real )) && [[ "$config" == Debug ]]; then
  picked="$(unset DEW_E2E_DESKTOP DEW_E2E_HIDDEN_DISPLAY DEW_E2E_PRIMARY_DISPLAY; export DEW_E2E_BACKGROUND=1; source "$ROOT/scripts/e2e-background.sh" 2>&1; print -r -- "$BG_ARGS_STR")"
  if [[ "$picked" == *--e2e-space=* ]]; then
    desktop_args=("--dev-space=${${picked##*--e2e-space=}%% *}")
  else
    print -u2 -r -- "dev-app: no desktop to open the copy on ($picked): it opens on the desktop in use, behind the app in front"
  fi
fi
typeset -a launch_args=($behind $desktop_args -ApplePersistenceIgnoreState YES --use-mock-keychain --passwords-test-store
  "--user-data-dir=$PROFILE" --settings-in-profile
  $backend_args --component-updater=disable-background-downloads
  "${app_args[@]}")
(( sigmaos_offer )) && launch_args+=(--sigmaos-offer)
(( search_any_app )) && launch_args+=(--search-from-any-app)
(( first )) && launch_args+=(--intro)
# A dev copy lets agents in without asking (Settings › AI "Allow agents" on, no site asks; a Debug build only:
# `TestLaunch.letsAgentsIn`), so its `dew` runs go on unasked. A copy someone tries (--try, --real-profile,
# --first-launch) asks as the released app does.
(( ! try && ! real && ! first )) && launch_args+=(--agent-permissions=off)
if (( real )); then
  # Their pick of Dew's icon (Settings › App icon) stays behind, at every start (a snapshot from before this line has
  # it too): the app puts a pick on the Dock tile at launch, over the dev icon that tells this copy from the installed Dew.
  defaults delete "$PROFILE/settings" appIcon >/dev/null 2>&1
  # Its name in the Dock, the menu bar and System Settings' lists: a copy of the build with that file name and bundle
  # name, signed again as scripts/permission-trial.sh signs its copy (the app itself; helpers and frameworks keep their
  # signatures), with a designated requirement on its identifier, so a permission granted to one copy holds for the
  # next. The name is scripts/dev-name.sh's, letters and digits only.
  source "$ROOT/scripts/dev-name.sh"
  source "$ROOT/scripts/app-group-entitlements.sh"
  named="$INSTANCE/$(dew_dev_name "$title").app"
  rm -rf "$INSTANCE"/*.app(N)
  identity="${DEW_SIGN_IDENTITY:-}"
  [[ -z "$identity" && -f "$ROOT/Config/signing.local" ]] \
    && identity="$(sed -n '1{s/^[[:space:]]*//;s/[[:space:]]*$//;p;}' "$ROOT/Config/signing.local")"
  name_copy() {
    local key plist="$named/Contents/Info.plist"
    cp -cR "$APP" "$named" || return 1
    for key in CFBundleName CFBundleDisplayName; do
      /usr/libexec/PlistBuddy -c "Set :$key ${named:t:r}" "$plist" 2>/dev/null \
        || /usr/libexec/PlistBuddy -c "Add :$key string ${named:t:r}" "$plist" || return 1
    done
    # The build's own shown name (an English localization, scripts/embed-cef.sh) would win over the copy's: it goes.
    rm -f "$named/Contents/Resources/en.lproj/InfoPlist.strings"
    /usr/libexec/PlistBuddy -c "Delete :LSHasLocalizedDisplayName" "$plist" 2>/dev/null || true
    codesign --force --sign "${identity:--}" --timestamp=none --entitlements "$ROOT/Config/Dew.entitlements" \
      -r="designated => identifier \"$bundle_id\"" "$named" 2>&1 | grep -v ': replacing existing signature$' >&2
    (( ${pipestatus[1]} == 0 )) || return 1
    # The build's app group claim, which its WebKit stores are in (scripts/app-group-entitlements.sh).
    local entitlements="$(mktemp -t dew-entitlements)" signed=0
    if dew_group_entitlements "$named" "$entitlements"; then
      codesign --force --sign "$identity" --timestamp=none --entitlements "$entitlements" \
        -r="designated => identifier \"$bundle_id\"" "$named" 2>&1 | grep -v ': replacing existing signature$' >&2
      signed=${pipestatus[1]}
    fi
    rm -f "$entitlements"
    return $signed
  }
  name_copy || { print -u2 "could not make the named copy $named"; stop_instance "$INSTANCE"; exit 1 }
  APP="$named"
fi
# Signed out of Dew (a copy can't use the installed app's login), so past the welcome and sign-in screens.
(( real )) && launch_args+=(--skip-onboarding)
# The arguments, one per line, for a copy that reopens itself with them (scripts/permission-trial.sh).
print -rl -- $launch_args > "$INSTANCE/launch-args"
open $open_flags "$APP" --args $launch_args
# The instance's app process, by its executable and profile.
FIND_APP="ps -axo pid=,command= | awk -v app='$APP/Contents/MacOS/Dew ' -v dir='--user-data-dir=$PROFILE' 'index(\$0, app) && index(\$0, dir) && !/awk/ {print \$1; exit}'"
pid=""
for i in {1..300}; do
  pid="$(eval "$FIND_APP")"
  [[ -n "$pid" ]] && break
  sleep 0.1
done
[[ -n "$pid" ]] || { print -u2 "the app did not start"; stop_instance "$INSTANCE"; exit 1 }
print -r -- "$pid" > "$INSTANCE/app.pid"
# The mock lives as long as the app. The app relaunches itself into another account's data (signing in to another
# account, Log out): the new process takes over app.pid, and the mock stays while one comes back within a few seconds.
# It ends with its mock (`stop` kills the mock), so a stop and a new start never leave it watching the next instance.
# On a real server (--backend) it ends with the app.
if [[ -z "$backend" ]]; then
  mock="$(<"$INSTANCE/mock.pid")"
  nohup zsh -c "missing=0; while kill -0 $mock 2>/dev/null && (( missing < 5 )); do p=\$($FIND_APP); if [[ -n \$p ]]; then missing=0; print -r -- \$p > '$INSTANCE/app.pid'; else (( missing++ )); fi; sleep 2; done; kill -0 $mock 2>/dev/null && kill $mock" >/dev/null 2>&1 &!
else
  nohup zsh -c "missing=0; while (( missing < 5 )); do p=\$($FIND_APP); if [[ -n \$p ]]; then missing=0; print -r -- \$p > '$INSTANCE/app.pid'; else (( missing++ )); fi; sleep 2; done" >/dev/null 2>&1 &!
fi

print "started $(label "$INSTANCE") (pid $pid)"
print "profile:  $PROFILE"
if [[ -n "$backend" ]]; then print -r -- "backend:  $backend (real server)"; else print "backend:  $URL/mock-api (mock)"; fi
[[ -z "$backend" ]] && (( signed_out )) && print -r -- "code:     curl -s \"$URL/mock-api/__mock/magic-link?email=EMAIL\" (after asking to sign in with EMAIL)"
if (( first )) && [[ -n "$bundle_id" ]]; then
  # The Mac's default browser (LaunchServices' http handler) is this build's id already: an earlier run's setup made it so.
  handlers="$(plutil -convert json -o - "$HOME/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist" 2>/dev/null)"
  if [[ -n "$handlers" ]] && node -e 'const h=(JSON.parse(require("fs").readFileSync(0,"utf8")).LSHandlers||[]).find(x=>x.LSHandlerURLScheme==="http"); process.exit(h&&String(h.LSHandlerRoleAll||"").toLowerCase()===process.argv[1].toLowerCase()?0:1)' "$bundle_id" <<< "$handlers"; then
    print -u2 "note: this build ($bundle_id) is the Mac's default browser (an earlier run's setup): its default page won't look like a new user's. Put it back in System Settings › Desktop & Dock › Default web browser."
  fi
fi
account="$DEMO_EMAIL (Pro)"
[[ -n "$billing" ]] && account="$DEMO_EMAIL (billing on: $billing)"
(( signed_out )) && account="signed out"
(( real )) && account="signed out, on a snapshot of this Mac's real Dew profile"
(( try )) && account="$account_email (throwaway, on the dev server; Settings › Account)"
print -r -- "account:  $account"
print "app:      ${APP:t:r} (${bundle_id:-unknown})"
print "stop:     scripts/dev-app.sh stop${name:+ --name $name}"
(( try )) && print "          scripts/dev-app.sh stop --name $name --purge   also deletes the account on the dev server"
