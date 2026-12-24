#!/usr/bin/env python3
"""Judge `engine-guard-refuse`, launch 3 of `scripts/run-e2e.sh engine-guard`, from outside the app.

The app was opened with `--engine-data-guard` on the data root launch 2 (`engine-guard-kill`) was killed on, after
the script set `Engine.json` to a newer Chromium major (one above what launch 2 left: this build's, as launch 1 wrote
it). The guard runs in `main` before the E2E runner, so the app never writes its pid or results: this tool finds the
app by its executable and `--user-data-dir`, then checks
- no engine: no process of the app's helpers for this profile, nothing the app started, no engine log,
- the decision and the alert: the app writes them to `<out>/engine-guard-refused.json` just before the alert (the
  data's major, the major it read from the loaded framework, the alert's text and buttons),
- the alert: a window of the app on screen (the window server's list, CoreGraphics through osascript's ObjC bridge:
  no Apple Events, no System Events, nothing macOS asks consent for); run in front (`--expect-front`, the app started
  with --no-activate) it is the front app (lsappinfo); then a scripted dismissal (SIGTERM) ends it,
- the app ends within 10 s, and the marker is still the newer one (a refusal writes nothing),
- nothing opened the data: while the alert is up the app holds no file of the data root's databases open (`lsof`;
  Dew keeps its database open for the life of the app once opened), and
- nothing wrote the data: every database file under the data root (Dew's *.sqlite/-wal/-shm, everything under
  Chromium/ and Accounts/) has the size and modification time the script listed just before this launch started
  (`--data-before`, `stat` lines: size, mtime, path), and no such file appeared or went away. The list can be empty
  (the killed launch before this one can stop before any database exists): then no database file may appear.
Writes `<out>/results.json` in the runner's format. Exit 0 pass, 1 a check failed, 3 only ENV (no window list here).
Python 3.9 (the Macs' /usr/bin/python3); never prints other processes' arguments.
"""
import argparse
import datetime
import json
import os
from pathlib import Path
import platform
import re
import signal
import stat as stat_module
import subprocess
import sys
import time

MESSAGE = "Your data needs a newer version of Dew"
INFORMATIVE = "This version can't open it safely"


def profile_paths(profile):
    return {str(profile.absolute()), str(profile.resolve())}


def in_profile(command, paths):
    return any(re.search(r'(?:^| )--user-data-dir=' + re.escape(p) + r'(?:/[^ ]*)?(?: |$)', command) for p in paths)


def processes():
    """[(pid, ppid, command)] of every process."""
    out = []
    for line in subprocess.check_output(['ps', '-axww', '-o', 'pid=,ppid=,command='], encoding='utf-8', errors='replace').splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) == 3 and parts[0].isdigit() and parts[1].isdigit():
            out.append((int(parts[0]), int(parts[1]), parts[2]))
    return out


def app_processes(app, paths):
    """(main pids, helper pids) of this app bundle for this profile."""
    roots = {str(app.absolute()), str(app.resolve())}
    main, helpers = [], []
    for pid, _ppid, command in processes():
        if not in_profile(command, paths):
            continue
        if any(command.startswith(r + '/Contents/MacOS/') for r in roots):
            main.append(pid)
        elif any(command.startswith(r + '/Contents/') for r in roots):
            helpers.append(pid)
    return main, helpers


def children(pid):
    return [p for p, ppid, _c in processes() if ppid == pid]


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def jxa(script, timeout=20):
    """(ok, stdout or error) of a JavaScript for Automation script."""
    try:
        r = subprocess.run(['osascript', '-l', 'JavaScript', '-e', script], capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return False, 'osascript timed out'
    return (r.returncode == 0, r.stdout.strip() if r.returncode == 0 else r.stderr.strip()[-300:])


WINDOWS_JS = """
ObjC.import('CoreGraphics');
const all = ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo(0, 0))) || [];
JSON.stringify({total: all.length, mine: all.filter(w => w.kCGWindowOwnerPID == %d).map(w => ({
  layer: w.kCGWindowLayer, onscreen: !!w.kCGWindowIsOnscreen, alpha: w.kCGWindowAlpha,
  width: (w.kCGWindowBounds || {}).Width, height: (w.kCGWindowBounds || {}).Height}))});
"""


class Results:
    def __init__(self):
        self.tests = []

    def add(self, name, status, reason=None, assertions=(), metrics=(), ms=0):
        self.tests.append({'suite': 'engine-guard-refuse', 'name': name, 'status': status, 'reason': reason,
                           'startedAt': datetime.datetime.utcnow().isoformat() + 'Z', 'durationMs': ms,
                           'assertions': list(assertions), 'steps': [], 'metrics': list(metrics), 'artifacts': [],
                           'log': [], 'tags': ['external']})

    def check(self, name, passed, detail=None, metrics=()):
        self.add(name, 'passed' if passed else 'failed', None if passed else detail,
                 [{'description': name, 'passed': bool(passed), 'detail': detail, 'atMs': 0}], metrics)

    def env(self, name, why):
        self.add(name, 'env-blocked', why)


def front_app_pid():
    """The pid of the front app, from Launch Services (lsappinfo: no Apple Events), or None."""
    try:
        asn = subprocess.check_output(['lsappinfo', 'front'], text=True, timeout=10).strip()
        out = subprocess.check_output(['lsappinfo', 'info', '-only', 'pid', asn], text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return None
    m = re.search(r'pid"?\s*=\s*(\d+)', out)
    return int(m.group(1)) if m else None


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('app', type=Path)
    ap.add_argument('profile', type=Path)
    ap.add_argument('out', type=Path)
    ap.add_argument('--newer', type=int, required=True, help='the major the script wrote into Engine.json')
    ap.add_argument('--launch-1', type=Path,
                    help="the Engine.json the launches before left (this build's major), before the script changed it")
    ap.add_argument('--data-before', type=Path,
                    help="the script's list of the data root's database files just before this launch (size, mtime, path)")
    ap.add_argument('--expect-front', action='store_true',
                    help='run in front with --no-activate: the alert must make the app the front app')
    args = ap.parse_args()
    paths = profile_paths(args.profile)
    log = open(args.out / 'engine-guard-refusal.log', 'a')

    def note(msg):
        line = '[engine-guard %s] %s' % (time.strftime('%H:%M:%S'), msg)
        print(line, flush=True)
        log.write(line + '\n')

    r = Results()
    before = None
    if args.launch_1 and args.launch_1.is_file():
        try:
            before = json.loads(args.launch_1.read_text())
        except ValueError:
            before = None
    r.check('the killed launch left Engine.json in the data root (the marker this launch finds, set newer)',
            isinstance(before, dict) and isinstance(before.get('chromiumMajor'), int) and before['chromiumMajor'] > 0
            and before['chromiumMajor'] < args.newer, 'marker before: %r' % (before,))

    # The app's process (it never writes the E2E pid file).
    t0 = time.monotonic()
    pid = None
    while time.monotonic() - t0 < 60:
        main_pids, _ = app_processes(args.app, paths)
        if main_pids:
            pid = main_pids[0]
            break
        time.sleep(0.2)
    if pid is None:
        r.check('the app starts (its process for this profile)', False, 'no process after 60 s')
        return finish(r, args, note)
    note('app pid %d' % pid)

    # Wait for its alert window while watching that no engine starts.
    helper_max, child_max, samples = 0, 0, 0
    windows, window_error, seen_at = [], None, None
    while time.monotonic() - t0 < 60 and alive(pid):
        _m, helpers = app_processes(args.app, paths)
        helper_max = max(helper_max, len(helpers))
        child_max = max(child_max, len(children(pid)))
        samples += 1
        ok, text = jxa(WINDOWS_JS % pid)
        if ok:
            info = json.loads(text)
            if info['total'] == 0:
                window_error = 'empty window list (no window server access)'
            windows = [w for w in info['mine'] if w['onscreen'] and (w['width'] or 0) > 100 and (w['height'] or 0) > 50]
            if windows and seen_at is None:
                seen_at = time.monotonic()
        else:
            window_error = text
        if seen_at is not None and time.monotonic() - seen_at > 5:
            break   # 5 s more with the alert up: an engine would have started its helpers by now
        time.sleep(0.5)
    shown_ms = int(((seen_at or time.monotonic()) - t0) * 1000)

    r.check('the app stays up, waiting on the alert (it doesn\'t crash or quit by itself)', alive(pid), 'pid %d gone' % pid)
    if alive(pid):
        held = open_data_files(pid, args.profile)
        if held is None:
            r.env('nothing opened the data: no database file of the data root is open while the alert is up', 'lsof gave no answer')
        else:
            r.check('nothing opened the data: no database file of the data root is open while the alert is up', not held,
                    'open: %s' % ', '.join(held[:5]))
    if windows:
        r.check('a window of the app is on screen (the alert)', True, metrics=[
            {'name': 'engine_guard.alert_shown_ms', 'unit': 'ms', 'value': shown_ms}])
    elif window_error:
        r.env('a window of the app is on screen (the alert)', 'window list: %s' % window_error)
    else:
        r.check('a window of the app is on screen (the alert)', False, 'no on-screen window for pid %d in 60 s' % pid)
    if args.expect_front:
        # The alert is the whole launch: it comes forward even though the app was started with --no-activate. Read with
        # lsappinfo (Launch Services, no Apple Events).
        front_pid = front_app_pid()
        note('front app pid: %r (app %d)' % (front_pid, pid))
        if front_pid is None:
            r.env('the alert is the front app (started with --no-activate)', 'lsappinfo gave no front app')
        else:
            r.check('the alert is the front app (started with --no-activate)', front_pid == pid,
                    'front app pid %d, not the app\'s %d' % (front_pid, pid))
    r.check('no engine: no helper process for this profile while the alert is up', helper_max == 0,
            '%d helper(s) seen' % helper_max, metrics=[{'name': 'engine_guard.helpers', 'unit': 'count', 'value': helper_max},
                                                       {'name': 'engine_guard.samples', 'unit': 'count', 'value': samples}])
    r.check('no engine: the app started no process of its own', child_max == 0, '%d child process(es)' % child_max)
    engine_log = args.profile / 'Chromium' / 'dew-engine.log'
    accounts_log = list(args.profile.glob('Accounts/Chromium/dew-engine.log'))
    r.check('no engine: no engine log was written', not engine_log.exists() and not accounts_log, 'an engine log exists')
    r.check('the E2E runner never started (the check runs before it)', not (args.out / 'pid').exists(), 'pid file written')

    # What the app decided and what its alert shows: it writes them to the E2E output just before the alert
    # (NewerEngineGuard.e2eRefusalFile), since it never reaches its E2E runner.
    expected_major = before.get('chromiumMajor') if isinstance(before, dict) else None
    try:
        shown = json.loads((args.out / 'engine-guard-refused.json').read_text())
    except (OSError, ValueError):
        shown = None
    note('the app wrote: %r' % (shown,))
    shown = shown if isinstance(shown, dict) else {}
    r.check('the app refused: the data\'s %d is newer than the major it read from the loaded framework (the marker\'s before)'
            % args.newer, shown and (shown.get('dataMajor'), shown.get('engineMajor')) == (args.newer, expected_major),
            'refusal file: %r, expected (%r, %r)' % (shown or None, args.newer, expected_major))
    r.check('the alert says the data needs a newer Dew', shown.get('messageText') == MESSAGE,
            'messageText: %r' % shown.get('messageText'))
    r.check('the alert says this version can\'t open it safely', INFORMATIVE in str(shown.get('informativeText')),
            'informativeText: %r' % shown.get('informativeText'))
    r.check('the alert offers Quit', 'Quit' in (shown.get('buttons') or []), 'buttons: %r' % shown.get('buttons'))

    if alive(pid):
        # A scripted dismissal: macOS's quit signal, as a logout or `kill` sends it, ends the waiting app.
        note('ending pid %d (SIGTERM)' % pid)
        os.kill(pid, signal.SIGTERM)
        term_t = time.monotonic()
        while alive(pid) and time.monotonic() - term_t < 10:
            time.sleep(0.1)
        term_ms = int((time.monotonic() - term_t) * 1000)
        r.check('a scripted dismissal (SIGTERM) ends the waiting app within 10 s', not alive(pid),
                'still running %d ms after SIGTERM' % term_ms,
                metrics=[{'name': 'engine_guard.term_exit_ms', 'unit': 'ms', 'value': term_ms}])
        if alive(pid):
            os.kill(pid, signal.SIGKILL)
            time.sleep(1)

    main_pids, helpers = app_processes(args.app, paths)
    r.check('nothing of the app is left running', not main_pids and not helpers,
            '%d main, %d helper process(es)' % (len(main_pids), len(helpers)))
    marker = args.profile / 'Engine.json'
    try:
        now = json.loads(marker.read_text())
    except (OSError, ValueError):
        now = None
    r.check('the refusal left Engine.json as it was (still the newer major)',
            isinstance(now, dict) and now.get('chromiumMajor') == args.newer, 'Engine.json now: %r' % (now,))
    if args.data_before:
        listed = args.data_before.exists()
        before = read_data_list(args.data_before) if listed else {}
        changed, appeared, gone = data_changes(before, data_files(args.profile))
        shown = lambda paths: ', '.join(os.path.relpath(p, str(args.profile)) for p in paths[:5])
        r.check('nothing wrote the data: its %d database file(s) kept their size and time, none appeared or went away'
                % len(before), listed and not (changed or appeared or gone),
                'no list from before the launch' if not listed else
                'changed: %s; appeared: %s; gone: %s' % (shown(changed) or '-', shown(appeared) or '-', shown(gone) or '-'),
                metrics=[{'name': 'engine_guard.data_files', 'unit': 'count', 'value': len(before)}])
    return finish(r, args, note)


DATABASE_SUFFIXES = ('.sqlite', '.sqlite-wal', '.sqlite-shm', '.sqlite-journal')


def data_files(profile):
    """The data root's database files as the script lists them: Dew's SQLite files anywhere, and every regular file
    under Chromium/ and Accounts/. {path: (size, mtime)}."""
    found = {}
    root = str(profile)
    for folder, dirs, files in os.walk(root):
        rel = os.path.relpath(folder, root)
        top = rel.split(os.sep)[0]
        for name in files:
            path = os.path.join(folder, name)
            if not (name.endswith(DATABASE_SUFFIXES) or top in ('Chromium', 'Accounts')):
                continue
            try:
                st = os.lstat(path)
            except OSError:
                continue
            if stat_module.S_ISREG(st.st_mode):
                found[path] = (st.st_size, st.st_mtime)
    return found


def is_data_file(path, profile):
    """A file of the data root's databases: Dew's SQLite files anywhere under it, or anything under Chromium/ or Accounts/."""
    for root in profile_paths(profile):
        if path.startswith(root + os.sep):
            rel = path[len(root) + 1:]
            return rel.endswith(DATABASE_SUFFIXES) or rel.split(os.sep)[0] in ('Chromium', 'Accounts')
    return False


def open_data_files(pid, profile):
    """The data root's database files the process holds open (`lsof`); None when lsof can't say."""
    try:
        out = subprocess.run(['lsof', '-n', '-P', '-Fn', '-p', str(pid)], capture_output=True, encoding='utf-8', errors='replace', timeout=20).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    names = [line[1:] for line in out.splitlines() if line.startswith('n')]
    if not names:
        return None   # lsof saw nothing at all (not even the executable): no answer
    return sorted({n for n in names if is_data_file(n, profile)})


def read_data_list(path):
    before = {}
    for line in path.read_text(errors='replace').splitlines():
        parts = line.split('\t', 2)
        if len(parts) == 3:
            before[parts[2]] = (int(parts[0]), float(parts[1]))
    return before


def data_changes(before, after):
    """What differs: (changed, appeared, gone) paths. Modification times match within 1 ms (`stat`'s text vs float)."""
    changed = sorted(p for p in before.keys() & after.keys()
                     if before[p][0] != after[p][0] or abs(before[p][1] - after[p][1]) > 0.001)
    return changed, sorted(after.keys() - before.keys()), sorted(before.keys() - after.keys())


def finish(r, args, note):
    statuses = [t['status'] for t in r.tests]
    code = 1 if 'failed' in statuses else 3 if 'env-blocked' in statuses else 0
    mac = platform.mac_ver()[0]
    try:
        hw = subprocess.check_output(['sysctl', '-n', 'machdep.cpu.brand_string'], text=True).strip()
    except (OSError, subprocess.CalledProcessError):
        hw = platform.machine()
    results = {'requested': 'engine-guard-refuse', 'complete': True, 'exitCode': code,
               'environment': {'engine': 'not started (refused)', 'engineIsMock': False, 'macOS': mac, 'hardware': hw,
                               'inProcessGPU': False},
               'tests': r.tests}
    (args.out / 'results.json').write_text(json.dumps(results, indent=1) + '\n')
    (args.out / 'done').write_text(str(code))
    for t in r.tests:
        note('%s %s%s' % (t['status'].upper(), t['name'], (' — ' + t['reason']) if t['reason'] else ''))
    return code


if __name__ == '__main__':
    sys.exit(main())
