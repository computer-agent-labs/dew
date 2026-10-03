#!/usr/bin/env python3
"""Crash reports written for the app process recorded in <out>/app.pid (or its helpers).

Prints them with the engine's shutdown log lines, appends a `process/no-crash-report` check to any
engine-selftest-*.json in <out>, and exits 1 if a report exists."""
import datetime, glob, json, os, sys

out = sys.argv[1]
try:
    pid = int(open(os.path.join(out, 'app.pid')).read().strip())
except Exception:
    print('no app.pid in', out)
    sys.exit(1)
# Wall-clock marks written by the self-tests right before they crash a renderer on purpose (CDP Page.crash).
marks = []
try:
    marks = [float(x) for x in open(os.path.join(out, 'intentional-renderer-crashes.txt')).read().split()]
except Exception:
    pass
crashes = []
for f in sorted(glob.glob(os.path.expanduser('~/Library/Logs/DiagnosticReports/Dew*.ips'))):
    try:
        head, rest = open(f).read().split('\n', 1)
        header, body = json.loads(head), json.loads(rest)
    except Exception:
        continue
    if body.get('pid') == pid or body.get('parentPid') == pid:
        t = body['threads'][body.get('faultingThread', 0)]
        allsyms = [fr.get('symbol', '?') for fr in t['frames'] if not fr.get('symbol', '').startswith('<dedup')]
        # Renderer crashes the self-tests trigger on purpose (chrome://crash, CDP Page.crash): recognised by symbol when
        # the report is symbolicated, else by a self-test mark within 15 s (stripped framework, no symbols).
        if any('CrashIntentionally' in x or 'DevToolsSession::IOSession::DispatchProtocolCommand' in x for x in allsyms[:12]):
            print('intentional renderer crash (test):', os.path.basename(f))
            continue
        if 'Renderer' in os.path.basename(f) and marks:
            try:
                ts = datetime.datetime.strptime(header.get('timestamp', ''), '%Y-%m-%d %H:%M:%S.%f %z').timestamp()
            except Exception:
                ts = None
            near = [m for m in marks if ts is not None and -2 <= ts - m <= 15]
            if near:
                marks.remove(near[0])
                print('intentional renderer crash (test, self-test mark %+.1f s):' % (ts - near[0]), os.path.basename(f))
                continue
        crashes.append('%s: %s' % (os.path.basename(f), ' < '.join(allsyms[:4])))
logf = os.path.join(out, 'dew-engine.log')
log = open(logf, errors='replace').read() if os.path.exists(logf) else ''
shut = [l for l in log.splitlines() if 'shutdown' in l][-4:]
for c in crashes:
    print('CRASH REPORT', c)
print('pid %d: %s; shutdown log: %s' % (pid, 'CRASHED' if crashes else 'no crash report', ' | '.join(shut) or '(none)'))
for jf in glob.glob(os.path.join(out, 'engine-selftest-*.json')):
    d = json.load(open(jf))
    if any(c['name'] == 'no-crash-report' for c in d['checks']):
        continue
    d['checks'].append({'suite': 'process', 'name': 'no-crash-report', 'status': 'fail' if crashes else 'pass',
                        'detail': '; '.join(crashes) or ('no crash report found; ' + ' | '.join(shut)), 'ms': 0})
    d['fail' if crashes else 'pass'] += 1
    json.dump(d, open(jf, 'w'), indent=2, sort_keys=True)
sys.exit(1 if crashes else 0)
