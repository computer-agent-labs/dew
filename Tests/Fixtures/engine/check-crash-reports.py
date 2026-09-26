#!/usr/bin/env python3
"""Crash reports written for the app process recorded in <out>/app.pid (or its helpers).

Prints them with the engine's shutdown log lines, appends a `process/no-crash-report` check to any
engine-selftest-*.json in <out>, and exits 1 if a report exists."""
import glob, json, os, sys

out = sys.argv[1]
try:
    pid = int(open(os.path.join(out, 'app.pid')).read().strip())
except Exception:
    print('no app.pid in', out)
    sys.exit(0)
crashes = []
for f in glob.glob(os.path.expanduser('~/Library/Logs/DiagnosticReports/Dew*.ips')):
    try:
        body = json.loads(open(f).read().split('\n', 1)[1])
    except Exception:
        continue
    if body.get('pid') == pid or body.get('parentPid') == pid:
        t = body['threads'][body.get('faultingThread', 0)]
        allsyms = [fr.get('symbol', '?') for fr in t['frames'] if not fr.get('symbol', '').startswith('<dedup')]
        # Renderer crashes the self-tests trigger on purpose (chrome://crash, CDP Page.crash).
        if any('CrashIntentionally' in x or 'DevToolsSession::IOSession::DispatchProtocolCommand' in x for x in allsyms[:12]):
            print('intentional renderer crash (test):', os.path.basename(f))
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
                        'detail': '; '.join(crashes) or ('clean exit; ' + ' | '.join(shut)), 'ms': 0})
    d['fail' if crashes else 'pass'] += 1
    json.dump(d, open(jf, 'w'), indent=2, sort_keys=True)
sys.exit(1 if crashes else 0)
