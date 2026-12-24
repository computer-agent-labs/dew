#!/usr/bin/env python3
"""Judge `engine-guard-kill`, launch 2 of `scripts/run-e2e.sh engine-guard`, from outside the app.

The app was opened with `--engine-data-guard --reset-state` on launch 1's data root, after the script moved launch 1's
`Engine.json` into the output (`--launch-1`): the app empties the root and writes the marker just before its engine
starts (`NewerEngineGuard.markBeforeStart`). The script starts this tool first and opens the app only once it has
written `<out>/kill-armed` (the root holds no marker then, and it is watching). It SIGKILLs the app the moment
`Engine.json` appears, as a start that crashes or hangs inside CefInitialize would end, then checks
- the app was killed (it was still running when the file appeared),
- `Engine.json` is whole and holds this build's Chromium: the same major and whole version launch 1 wrote,
- nothing of the app is left running for this profile (helpers still up 10 s later are killed and counted).
Launch 3 (`engine-guard-refuse`) then runs on this root with the marker one major higher: it must still refuse.
Writes `<out>/results.json` in the runner's format. Exit 0 pass, 1 a check failed.
Python 3.9 (the Macs' /usr/bin/python3); never prints other processes' arguments.
"""
import argparse
import ctypes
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


def profile_paths(profile):
    return {str(profile.absolute()), str(profile.resolve())}


def in_profile(command, paths):
    return any(re.search(r'(?:^| )--user-data-dir=' + re.escape(p) + r'(?:/[^ ]*)?(?: |$)', command) for p in paths)


def app_processes(app, paths):
    """(main pids, helper pids) of this app bundle for this profile."""
    roots = {str(app.absolute()), str(app.resolve())}
    main, helpers = [], []
    for line in subprocess.check_output(['ps', '-axww', '-o', 'pid=,command='], encoding='utf-8', errors='replace').splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) != 2 or not parts[0].isdigit() or not in_profile(parts[1], paths):
            continue
        if any(parts[1].startswith(r + '/Contents/MacOS/') for r in roots):
            main.append(int(parts[0]))
        elif any(parts[1].startswith(r + '/Contents/') for r in roots):
            helpers.append(int(parts[0]))
    return main, helpers


class ProcessTable:
    """The app's main process for this profile, found from the kernel's process table (libproc and sysctl) in a few
    milliseconds, so the watcher can look between its marker checks: `ps` reads every process's arguments in a process of
    its own, which takes long enough on a loaded Mac for the app to get past its engine's start meanwhile. None when
    libproc can't be loaded: then `app_processes` (ps) answers."""
    CTL_KERN, KERN_ARGMAX, KERN_PROCARGS2, PATH_MAX = 1, 8, 49, 4096

    def __init__(self, app, paths):
        self.roots = tuple(r + '/Contents/MacOS/' for r in {str(app.absolute()), str(app.resolve())})
        self.paths = paths
        self.lib = ctypes.CDLL('/usr/lib/libSystem.B.dylib', use_errno=True)
        self.lib.proc_listallpids.argtypes = [ctypes.c_void_p, ctypes.c_int]
        self.lib.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
        self.lib.sysctl.argtypes = [ctypes.POINTER(ctypes.c_int), ctypes.c_uint, ctypes.c_void_p,
                                    ctypes.POINTER(ctypes.c_size_t), ctypes.c_void_p, ctypes.c_size_t]
        argmax, size = ctypes.c_int(0), ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
        mib = (ctypes.c_int * 2)(self.CTL_KERN, self.KERN_ARGMAX)
        if self.lib.sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0 or argmax.value <= 0:
            raise OSError(ctypes.get_errno(), 'sysctl KERN_ARGMAX')
        self.argmax = argmax.value
        self.checked = set()   # pids of the app's executable already found on another profile

    def pids(self):
        n = self.lib.proc_listallpids(None, 0)
        buf = (ctypes.c_int * (n + 64))()
        n = self.lib.proc_listallpids(buf, ctypes.sizeof(buf))
        return [buf[i] for i in range(max(n, 0)) if buf[i] > 0]

    def path(self, pid):
        buf = ctypes.create_string_buffer(self.PATH_MAX)
        n = self.lib.proc_pidpath(pid, buf, self.PATH_MAX)
        return buf.raw[:n].decode('utf-8', 'replace') if n > 0 else None

    def command(self, pid):
        """Its arguments joined by spaces, as `ps -o command=` shows them (None if they can't be read)."""
        buf = ctypes.create_string_buffer(self.argmax)
        size = ctypes.c_size_t(self.argmax)
        mib = (ctypes.c_int * 3)(self.CTL_KERN, self.KERN_PROCARGS2, pid)
        if self.lib.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0 or size.value < 4:
            return None
        raw = buf.raw[:size.value]
        argc = int.from_bytes(raw[:4], sys.byteorder)
        # argc, the executable's path, NUL padding, then argv.
        rest = raw[4:].split(b'\0', 1)[1] if b'\0' in raw[4:] else b''
        rest = rest.lstrip(b'\0')
        return ' '.join(a.decode('utf-8', 'replace') for a in rest.split(b'\0')[:argc])

    def main_pid(self):
        for pid in self.pids():
            if pid in self.checked:
                continue
            path = self.path(pid)
            if not path or not path.startswith(self.roots):
                continue
            command = self.command(pid)
            if command is not None and in_profile(command, self.paths):
                return pid
            if command is not None:
                self.checked.add(pid)
        return None


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def kill(pids):
    for p in pids:
        try:
            os.kill(p, signal.SIGKILL)
        except ProcessLookupError:
            pass


class Results:
    def __init__(self):
        self.tests = []

    def check(self, name, passed, detail=None, metrics=()):
        self.tests.append({'suite': 'engine-guard-kill', 'name': name, 'status': 'passed' if passed else 'failed',
                           'reason': None if passed else detail,
                           'startedAt': datetime.datetime.utcnow().isoformat() + 'Z', 'durationMs': 0,
                           'assertions': [{'description': name, 'passed': bool(passed), 'detail': detail, 'atMs': 0}],
                           'steps': [], 'metrics': list(metrics), 'artifacts': [], 'log': [], 'tags': ['external']})


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('app', type=Path)
    ap.add_argument('profile', type=Path)
    ap.add_argument('out', type=Path)
    ap.add_argument('--launch-1', type=Path, required=True, help="launch 1's Engine.json, moved out of the root")
    args = ap.parse_args()
    paths = profile_paths(args.profile)
    marker = args.profile / 'Engine.json'
    log = open(args.out / 'engine-guard-kill.log', 'a')

    def note(msg):
        line = '[engine-guard %s] %s' % (time.strftime('%H:%M:%S'), msg)
        print(line, flush=True)
        log.write(line + '\n')

    r = Results()
    try:
        before = json.loads(args.launch_1.read_text())
    except (OSError, ValueError):
        before = None
    absent = not marker.exists()
    r.check("launch 1's Engine.json was moved out before this launch (the root holds none until the app writes it)",
            isinstance(before, dict) and isinstance(before.get('chromiumMajor'), int) and before['chromiumMajor'] > 0
            and absent, 'launch 1 marker: %r, in the root before the launch: %r' % (before, not absent))
    if not absent:
        return finish(r, args, note)
    (args.out / 'kill-armed').write_text('armed\n')   # the script opens the app now

    # The marker is watched from before the app opens, every millisecond. The app's process is looked up between those
    # checks from the kernel's process table (`ProcessTable`, a few ms; found long before its engine starts, it loads
    # the framework for the guard first), never with `ps`, whose slowness on a loaded Mac once let the app reach its E2E
    # runner before the kill. The moment the marker appears (renamed into place whole) the app is SIGKILLed: no clean
    # exit, no CefShutdown.
    try:
        table = ProcessTable(args.app, paths)
    except (OSError, AttributeError) as e:
        table = None
        note('no process table (%s): looking the app up with ps' % e)

    def find_pid():
        if table is not None:
            return table.main_pid()
        main_pids, _ = app_processes(args.app, paths)
        return main_pids[0] if main_pids else None

    t0 = time.monotonic()
    pid, appeared = None, None
    while time.monotonic() - t0 < 60 and (pid is None or alive(pid)):
        if marker.exists():
            appeared = time.monotonic()
            if pid is None:
                pid = find_pid()
            if pid is not None:
                kill([pid])
            break
        if pid is None:
            pid = find_pid()
            if pid is not None:
                note('app pid %d' % pid)
        time.sleep(0.001)
    if pid is None:
        r.check('the app starts (its process for this profile)', False, 'no process after 60 s')
        return finish(r, args, note)
    killed_ms = int(((appeared or time.monotonic()) - t0) * 1000)
    engine_root = [d for d in (args.profile / 'Chromium', args.profile / 'Accounts' / 'Chromium') if d.is_dir()]
    made = sorted(n for d in engine_root for n in ('Local State', 'chromium.log') if (d / n).exists())
    note('Engine.json appeared %d ms after the watcher was armed; killed; Chromium had made: %s' % (killed_ms, made or 'nothing'))
    r.check('the app was still starting when Engine.json appeared, and was SIGKILLed then', appeared is not None,
            'the app ended (or 60 s passed) with no Engine.json', metrics=[
                {'name': 'engine_guard.kill_after_launch_ms', 'unit': 'ms', 'value': killed_ms},
                {'name': 'engine_guard.chromium_files_at_kill', 'unit': 'count', 'value': len(made)}])
    t1 = time.monotonic()
    while alive(pid) and time.monotonic() - t1 < 10:
        time.sleep(0.05)
    r.check('the app ended at once (SIGKILL)', not alive(pid), 'pid %d still running' % pid)

    # Its helpers end with it (they watch the browser process); any still up after 10 s are killed and counted.
    t2 = time.monotonic()
    while time.monotonic() - t2 < 10:
        main_pids, helpers = app_processes(args.app, paths)
        if not main_pids and not helpers:
            break
        time.sleep(0.2)
    main_pids, helpers = app_processes(args.app, paths)
    left = len(main_pids) + len(helpers)
    if left:
        note('%d process(es) still up 10 s after the kill: killing them' % left)
        kill(main_pids + helpers)
        time.sleep(1)
    main_pids, helpers = app_processes(args.app, paths)
    r.check('nothing of the app is left running for this profile', not main_pids and not helpers,
            '%d main, %d helper process(es)' % (len(main_pids), len(helpers)),
            metrics=[{'name': 'engine_guard.left_after_kill', 'unit': 'count', 'value': left}])

    # The marker is whole: one rename put it there, so the kill can't leave half a file.
    try:
        text = marker.read_text()
        now = json.loads(text)
    except (OSError, ValueError) as e:
        text, now = None, None
        note('Engine.json: %s' % e)
    note('Engine.json: %s' % (text or '').replace('\n', ' '))
    r.check('Engine.json is whole (it parses) and holds this build\'s Chromium major (launch 1\'s)',
            isinstance(now, dict) and isinstance(before, dict) and now.get('chromiumMajor') == before.get('chromiumMajor'),
            'Engine.json now: %r, launch 1: %r' % (now, before))
    r.check("Engine.json's whole version is launch 1's",
            isinstance(now, dict) and isinstance(before, dict) and now.get('chromiumVersion') == before.get('chromiumVersion'),
            'now %r, launch 1 %r' % (now.get('chromiumVersion') if isinstance(now, dict) else None,
                                     before.get('chromiumVersion') if isinstance(before, dict) else None))
    r.check('the E2E runner never started (the kill came first)', not (args.out / 'pid').exists(), 'pid file written')
    return finish(r, args, note)


def finish(r, args, note):
    code = 1 if any(t['status'] == 'failed' for t in r.tests) else 0
    mac = platform.mac_ver()[0]
    try:
        hw = subprocess.check_output(['sysctl', '-n', 'machdep.cpu.brand_string'], text=True).strip()
    except (OSError, subprocess.CalledProcessError):
        hw = platform.machine()
    results = {'requested': 'engine-guard-kill', 'complete': True, 'exitCode': code,
               'environment': {'engine': 'killed as it started', 'engineIsMock': False, 'macOS': mac, 'hardware': hw,
                               'inProcessGPU': False},
               'tests': r.tests}
    (args.out / 'results.json').write_text(json.dumps(results, indent=1) + '\n')
    (args.out / 'done').write_text(str(code))
    for t in r.tests:
        note('%s %s%s' % (t['status'].upper(), t['name'], (' — ' + t['reason']) if t['reason'] else ''))
    return code


if __name__ == '__main__':
    sys.exit(main())
