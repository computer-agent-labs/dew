import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'dew-bench-reports-'));
const tools = path.dirname(fileURLToPath(import.meta.url));
let checks = 0;
try {
  for (const script of ['perf-aggregate.mjs', 'realworld-report.mjs']) {
    for (const scenario of ['clean', 'missing-run', 'incomplete', 'blocked', 'nonzero', 'forced', 'skipped-shutdown', 'undrained', 'missing-drain']) {
      const work = path.join(root, script, scenario);
      const dir = path.join(work, script.startsWith('perf-') ? 'run1' : 'run1-scale');
      fs.mkdirSync(dir, {recursive: true});
      const result = {
        complete: scenario !== 'incomplete', exitCode: scenario === 'nonzero' ? 4 : 0,
        environment: {engine: 'fixture'}, crashReports: [],
        tests: [{name: 'measurement', status: scenario === 'blocked' ? 'env-blocked' : 'passed',
          durationMs: 1, assertions: [], metrics: [{name: 'probe', unit: 'ms', value: 42}]}],
      };
      fs.writeFileSync(path.join(dir, 'results.json'), JSON.stringify(result));
      if (scenario !== 'missing-drain') fs.writeFileSync(path.join(dir, 'process-drain.json'), JSON.stringify({remainingCount: scenario === 'undrained' ? 1 : 0}));
      if (scenario === 'forced') fs.writeFileSync(path.join(dir, 'shutdown-forced'), 'timeout');
      if (scenario === 'skipped-shutdown') fs.writeFileSync(path.join(dir, 'shutdown-skipped'), 'skipped');
      const out = path.join(work, 'report');
      const run = spawnSync(process.execPath, [path.join(tools, script), '--work', work, '--out', out,
        '--runs', scenario === 'missing-run' ? '2' : '1', '--phases', 'scale'], {encoding: 'utf8'});
      assert.equal(run.status, scenario === 'clean' ? 0 : 1, `${script}/${scenario}: ${run.stderr}`);
      const report = JSON.parse(fs.readFileSync(out + '.json'));
      assert.equal('probe' in report.metrics, ['clean', 'missing-run'].includes(scenario), `${script}/${scenario} metric eligibility`);
      checks++;
    }
  }
  console.log(`PASS: ${checks} performance report integrity cases`);
} finally {
  fs.rmSync(root, {recursive: true, force: true});
}
