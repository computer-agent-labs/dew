#!/bin/zsh
# Runs this checkout's dev build as an isolated instance: its own profile and settings, and its own mock Dew
# backend on a free port (scripts/mock-dew), signed in to a demo account. Every checkout, and every --name within
# one, is a separate instance, so checkouts never share data, sessions or ports, and nothing reaches
# the real backend. The mock keeps its data in memory: each start is a fresh demo account with an empty sync.
# The app opens behind whatever the user is working in and never makes itself the active app (`open -g`,
# `--no-activate`), so a scripted run doesn't take the user's focus; --foreground brings it in front instead.
#
# Usage: scripts/dev-app.sh [start] [--name N] [--signed-out] [--reset] [--foreground] [--release] [-- app args...]
#        scripts/dev-app.sh stop [--name N|--all] [--purge]   quit the instance and its mock (--all: every instance of
#                                                          this checkout; --purge: delete their data too)
#        scripts/dev-app.sh status [--name N]             profile, backend URL and pids
#        scripts/dev-app.sh list                          every instance on this Mac, running or not
#   --name N       a second (third, …) instance of the same checkout
#   --signed-out   start signed out (the mock still runs, so signing in by email works against it)
#   --reset        start from an empty profile
#   --foreground   open in front and let the app activate itself, as when the user opens it
#   --release      the Release build (build/DerivedData/Build/Products/Release; CONFIG=Release make build)
# Env: DEW_DEV_HOME (default /tmp/dew-dev) holds one folder per instance.
setopt no_unset pipe_fail
ROOT="${0:A:h:h}"
HOME_DIR="${DEW_DEV_HOME:-/tmp/dew-dev}"
DEMO_EMAIL=demo@example.com
DEMO_ID=DE000000-0000-4000-8000-000000000001

cmd=start
[[ $# -gt 0 && "$1" != -* ]] && { cmd="$1"; shift }
name="" signed_out=0 reset=0 purge=0 all=0 foreground=0 config=Debug
typeset -a app_args
while (( $# )); do
  case "$1" in
    --name) name="${2:?--name needs a value}"; shift ;;
    --name=*) name="${1#*=}" ;;
    --signed-out) signed_out=1 ;;
    --reset) reset=1 ;;
    --foreground) foreground=1 ;;
    --purge) purge=1 ;;
    --all) all=1 ;;
    --release) config=Release ;;
    --) shift; app_args=("$@"); break ;;
    *) print -u2 "unknown option: $1"; exit 2 ;;
  esac
  shift
done

# <checkout folder>-<hash of its path>[-<name>]: readable, and unique even for two checkouts with the same folder name.
instance_id() { print -r -- "${ROOT:t}-$(print -rn -- "$ROOT" | shasum -a 256 | cut -c1-8)${name:+-$name}" }
INSTANCE="$HOME_DIR/$(instance_id)"
PROFILE="$INSTANCE/profile"
APP="$ROOT/build/DerivedData/Build/Products/$config/Dew.app"
# The app's per-profile defaults suite (AppDelegate.defaultsSuiteName: SHA-256 of the path, first 12 bytes).
suite_for() { print -r -- "com.dewbrowser.macos.profile.$(print -rn -- "$1" | shasum -a 256 | cut -c1-24)" }
# A profile and its settings (`defaults delete` leaves an empty plist behind; as in run-e2e.sh, the file goes too).
delete_profile() {
  defaults delete "$(suite_for "$1")" >/dev/null 2>&1
  rm -f "$HOME/Library/Preferences/$(suite_for "$1").plist"
  rm -rf "$1"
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
  rm -f "$dir/app.pid" "$dir/mock.pid" "$dir/mock.json"
}

case "$cmd" in
  start) ;;
  stop)
    typeset -a dirs=("$INSTANCE"(N/))
    (( all )) && { name=""; dirs=("$HOME_DIR/$(instance_id)"(N/) "$HOME_DIR/$(instance_id)"-*(N/)) }
    (( ${#dirs} )) || { print "no instance to stop"; exit 0 }
    for dir in $dirs; do
      stop_instance "$dir"
      if (( purge )); then
        delete_profile "$dir/profile"
        rm -rf "$dir"
        print "stopped and deleted ${dir:t}"
      else
        print "stopped ${dir:t} (its profile stays in $dir/profile; --purge deletes it)"
      fi
    done
    exit 0 ;;
  status)
    [[ -d "$INSTANCE" ]] || { print "no instance $(instance_id)"; exit 1 }
    print "instance: $(instance_id)"
    print "profile:  $PROFILE"
    print "app:      $(app_pid "$INSTANCE" || print 'not running')"
    print "backend:  $(mock_pid "$INSTANCE" >/dev/null && print -r -- "$(mock_url "$INSTANCE")/mock-api (mock)" || print 'not running')"
    exit 0 ;;
  list)
    for dir in "$HOME_DIR"/*(N/); do
      state=stopped
      app_pid "$dir" >/dev/null && state="running, pid $(app_pid "$dir")"
      print -r -- "${dir:t}  ($state)"
    done
    exit 0 ;;
  *) print -u2 "unknown command: $cmd (start, stop, status, list)"; exit 2 ;;
esac

build_cmd="make build"; [[ $config == Release ]] && build_cmd="CONFIG=Release make build"
[[ -x "$APP/Contents/MacOS/Dew" ]] || { print -u2 "no build at $APP: run \`$build_cmd\` first"; exit 2 }
command -v node >/dev/null || { print -u2 "the mock backend needs Node.js (brew install node)"; exit 2 }
if pid="$(app_pid "$INSTANCE")"; then
  print "$(instance_id) is already running (pid $pid); \`scripts/dev-app.sh stop${name:+ --name $name}\` quits it"
  exit 0
fi
# A mock left behind by an app that crashed or was killed.
stop_instance "$INSTANCE" 2>/dev/null || true
(( reset )) && delete_profile "$PROFILE"
mkdir -p "$PROFILE"

node "$ROOT/scripts/fixture-server.mjs" --port 0 --alt-port 0 --port-file "$INSTANCE/mock.json" \
  --log "$INSTANCE/mock.log" --quiet >/dev/null 2>&1 &!
print -r -- $! > "$INSTANCE/mock.pid"
for i in {1..100}; do [[ -s "$INSTANCE/mock.json" ]] && break; sleep 0.1; done
URL="$(mock_url "$INSTANCE")" || { print -u2 "the mock backend did not start (see $INSTANCE/mock.log)"; stop_instance "$INSTANCE"; exit 1 }

# The app reads a file token store for copies with another bundle id or a mock backend (BackendWiring): a token
# written there is a signed-in session. The id stays the same across starts, so the profile always belongs to one user.
TOKEN_FILE="$PROFILE/dew-account.token"
rm -f "$TOKEN_FILE"
if (( ! signed_out )); then
  token="$(curl -sf -X POST "$URL/mock-api/__mock/user" -H 'Content-Type: application/json' \
    -d "{\"email\":\"$DEMO_EMAIL\",\"id\":\"$DEMO_ID\",\"name\":\"Demo User\",\"plan\":\"Pro\",\"withToken\":true}" \
    | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>console.log(JSON.parse(s).token))')" \
    || { print -u2 "could not create the demo account"; stop_instance "$INSTANCE"; exit 1 }
  print -rn -- "$token" > "$TOKEN_FILE"
  chmod 600 "$TOKEN_FILE"
fi

# Through LaunchServices (a direct exec makes Chromium treat the window as occluded). The Keychain is never used, even
# by a build with the production bundle id: Chromium's mock keychain and the in-memory password store. Saved window
# state is per bundle id, shared by every instance, so it is ignored; component downloads stay in the foreground
# because the background downloader shares one session per bundle id and stalls while another instance runs.
typeset -a open_flags=(-n -g) behind=(--no-activate)
(( foreground )) && { open_flags=(-n); behind=() }
open $open_flags "$APP" --args $behind -ApplePersistenceIgnoreState YES --use-mock-keychain --passwords-test-store "--user-data-dir=$PROFILE" \
  "--dew-api=$URL/mock-api" "--dew-files=$URL/mock-files" --component-updater=disable-background-downloads \
  "${app_args[@]}"
pid=""
for i in {1..300}; do
  pid="$(ps -axo pid=,command= | awk -v app="$APP/Contents/MacOS/Dew " -v dir="--user-data-dir=$PROFILE" \
    'index($0, app) && index($0, dir) && !/awk/ {print $1; exit}')"
  [[ -n "$pid" ]] && break
  sleep 0.1
done
[[ -n "$pid" ]] || { print -u2 "the app did not start"; stop_instance "$INSTANCE"; exit 1 }
print -r -- "$pid" > "$INSTANCE/app.pid"
# The mock lives as long as the app.
mock="$(<"$INSTANCE/mock.pid")"
nohup zsh -c "while kill -0 $pid 2>/dev/null; do sleep 2; done; kill $mock 2>/dev/null" >/dev/null 2>&1 &!

print "started $(instance_id) (pid $pid)"
print "profile:  $PROFILE"
print "backend:  $URL/mock-api (mock)"
print "account:  $( (( signed_out )) && print 'signed out' || print "$DEMO_EMAIL (Pro)")"
print "stop:     scripts/dev-app.sh stop${name:+ --name $name}"
