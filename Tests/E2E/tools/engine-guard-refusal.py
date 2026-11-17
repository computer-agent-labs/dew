#!/usr/bin/env python3
"""Judge `engine-guard-refuse`, launch 2 of `scripts/run-e2e.sh engine-guard`, from outside the app.

The app was opened with `--engine-data-guard` on the data root launch 1 (`engine-guard-write`) started, after the
script set `Engine.json` to a newer Chromium major. The guard runs in `main` before the E2E runner, so the app never
writes its pid or results: this tool finds the app by its executable and `--user-data-dir`, then checks
- no engine: no process of the app's helpers for this profile, nothing the app started, no engine log,
- the decision: the app's own log line names the data's major and the major it read from the loaded framework,
- the alert: a window of the app on screen; with DEW_E2E_AX=1 (a Mac where System Events may be scripted with
  accessibility access) its text and buttons through the accessibility tree, then Quit is pressed; otherwise a
  scripted dismissal (SIGTERM) ends it,
- the app ends within 10 s, and the marker is still the newer one (a refusal writes nothing).
Writes `<out>/results.json` in the runner's format. Exit 0 pass, 1 a check failed, 3 only ENV (no window list or log
here). Python 3.9 (the Macs' /usr/bin/python3); never prints other processes' arguments.
"""
import argparse
import datetime
import json
import os
from pathlib import Path
import platform
import re
import signal
import subprocess
import sys
import time

MESSAGE = "Your data was last opened by a newer version of Dew"
INFORMATIVE = "This version can't open it safely"


def profile_paths(profile):
    return {str(profile.absolute()), str(profile.resolve())}


def in_profile(command, paths):
    return any(re.search(r'(?:^| )--user-data-dir=' + re.escape(p) + r'(?:/[^ ]*)?(?: |$)', command) for p in paths)


def processes():
    """[(pid, ppid, command)] of every process."""
    out = []
    for line in subprocess.check_output(['ps', '-axww', '-o', 'pid=,ppid=,command='], text=True).splitlines():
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

AX_READ_JS = """
const p = Application('System Events').processes.whose({unixId: %d})[0];
const out = [];
for (const w of p.windows()) {
  const texts = [];
  for (const e of w.entireContents()) {
    let role = ''; try { role = e.role(); } catch (_) {}
    if (role === 'AXStaticText' || role === 'AXTextField') { try { texts.push(String(e.value())); } catch (_) {} }
  }
  out.push({subrole: (() => { try { return w.subrole(); } catch (_) { return null; } })(), texts, buttons: w.buttons.name()});
}
JSON.stringify(out);
"""

AX_PRESS_JS = """
const p = Application('System Events').processes.whose({unixId: %d})[0];
let pressed = false;
for (const w of p.windows()) {
  for (const b of w.buttons()) { if (b.name() === %s) { b.actions.byName('AXPress').perform(); pressed = true; break; } }
  if (pressed) break;
}
String(pressed);
"""



def refusal_log_line(pid):
    """(the app's refusal line from the unified log, None) or (None, why not)."""
    try:
        r = subprocess.run(['log', 'show', '--last', '5m', '--style', 'compact', '--predicate',
                            'processIdentifier == %d AND eventMessage CONTAINS "not starting the engine"' % pid],
                           capture_output=True, text=True, timeout=90)
    except (OSError, subprocess.TimeoutExpired) as e:
        return None, str(e)
    for line in r.stdout.splitlines():
        if 'not starting the engine' in line:
            # Only the decision: the data root's path, the rest of the line, stays out.
            return line[line.index('last opened by'):], None
    return None, 'no refusal line for pid %d (exit %d)' % (pid, r.returncode)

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


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('app', type=Path)
    ap.add_argument('profile', type=Path)
    ap.add_argument('out', type=Path)
    ap.add_argument('--newer', type=int, required=True, help='the major the script wrote into Engine.json')
    ap.add_argument('--launch-1', type=Path, help="launch 1's Engine.json, as it was before the script changed it")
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
    r.check('launch 1 left Engine.json in the data root (the marker this launch finds, set newer)',
            isinstance(before, dict) and isinstance(before.get('chromiumMajor'), int) and before['chromiumMajor'] > 0
            and before['chromiumMajor'] < args.newer, 'launch 1 marker: %r' % (before,))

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
    if windows:
        r.check('a window of the app is on screen (the alert)', True, metrics=[
            {'name': 'engine_guard.alert_shown_ms', 'unit': 'ms', 'value': shown_ms}])
    elif window_error:
        r.env('a window of the app is on screen (the alert)', 'window list: %s' % window_error)
    else:
        r.check('a window of the app is on screen (the alert)', False, 'no on-screen window for pid %d in 60 s' % pid)
    r.check('no engine: no helper process for this profile while the alert is up', helper_max == 0,
            '%d helper(s) seen' % helper_max, metrics=[{'name': 'engine_guard.helpers', 'unit': 'count', 'value': helper_max},
                                                       {'name': 'engine_guard.samples', 'unit': 'count', 'value': samples}])
    r.check('no engine: the app started no process of its own', child_max == 0, '%d child process(es)' % child_max)
    engine_log = args.profile / 'Chromium' / 'dew-engine.log'
    accounts_log = list(args.profile.glob('Accounts/Chromium/dew-engine.log'))
    r.check('no engine: no engine log was written', not engine_log.exists() and not accounts_log, 'an engine log exists')
    r.check('the E2E runner never started (the check runs before it)', not (args.out / 'pid').exists(), 'pid file written')

    # What the app decided, from its own log line (NewerEngineGuard.checkBeforeStart), while the alert is up.
    expected_major = before.get('chromiumMajor') if isinstance(before, dict) else None
    if alive(pid):
        line, log_error = refusal_log_line(pid)
        if line is not None:
            m = re.search(r'last opened by Chromium (\d+), newer than this build\'s (\d+): not starting the engine', line)
            got = (int(m.group(1)), int(m.group(2))) if m else None
            r.check('the app refused: the data\'s %d is newer than the loaded framework\'s major, read before the engine'
                    % args.newer, got == (args.newer, expected_major),
                    'logged (data, build) = %r, expected %r' % (got, (args.newer, expected_major)))
        else:
            r.env('the app refused: the data\'s %d is newer than the loaded framework\'s major, read before the engine'
                  % args.newer, 'unified log: %s' % log_error)

    # The alert through the accessibility tree, then Quit: only where System Events may be scripted and the runner has
    # accessibility access (DEW_E2E_AX=1). Elsewhere macOS would ask for it with a consent window of its own.
    pressed, ax_error = False, None
    use_ax = os.environ.get('DEW_E2E_AX') == '1'
    if alive(pid) and use_ax:
        ok, text = jxa(AX_READ_JS % pid)
        if ok:
            found = json.loads(text)
            note('accessibility: %d window(s); buttons %s' % (len(found), [w['buttons'] for w in found]))
            alert = next((w for w in found if any(MESSAGE in t for t in w['texts'])), None)
            r.check('the alert says the data was last opened by a newer Dew', alert is not None,
                    'texts: %s' % [w['texts'] for w in found])
            if alert is not None:
                r.check('the alert says this version can\'t open it safely',
                        any(INFORMATIVE in t for t in alert['texts']), 'texts: %s' % alert['texts'])
                r.check('the alert offers Quit', 'Quit' in alert['buttons'], 'buttons: %s' % alert['buttons'])
            ok, text = jxa(AX_PRESS_JS % (pid, json.dumps('Quit')))
            pressed = ok and text == 'true'
            if not ok:
                ax_error = text
        else:
            ax_error = text
        if ax_error:
            note('accessibility unavailable: %s' % ax_error)
            r.env('the alert says the data was last opened by a newer Dew', 'accessibility: %s' % ax_error)
    elif not use_ax:
        r.add('the alert\'s text and Quit, through the accessibility tree', 'skipped',
              'DEW_E2E_AX=1 not set (needs System Events scripting and accessibility access granted on this Mac)')

    if pressed:
        quit_t = time.monotonic()
        while alive(pid) and time.monotonic() - quit_t < 10:
            time.sleep(0.1)
        exit_ms = int((time.monotonic() - quit_t) * 1000)
        r.check('Quit ends the app within 10 s', not alive(pid), 'still running %d ms after Quit' % exit_ms,
                metrics=[{'name': 'engine_guard.quit_exit_ms', 'unit': 'ms', 'value': exit_ms}])
    elif ax_error:
        r.env('Quit ends the app within 10 s', 'Quit not pressed (no accessibility access)')
    elif use_ax and alive(pid):
        r.check('Quit ends the app within 10 s', False, 'the Quit button wasn\'t found')
    if alive(pid):
        # A scripted dismissal: macOS's quit signal, as a logout or `kill` sends it, ends the waiting app.
        note('ending pid %d (SIGTERM)' % pid)
        os.kill(pid, signal.SIGTERM)
        term_t = time.monotonic()
        while alive(pid) and time.monotonic() - term_t < 10:
            time.sleep(0.1)
        term_ms = int((time.monotonic() - term_t) * 1000)
        if not pressed:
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
    return finish(r, args, note)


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
