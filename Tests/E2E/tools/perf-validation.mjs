import fs from 'node:fs';
import path from 'node:path';

// Assertion success alone cannot certify a completed, clean measurement launch.
export function launchProblems(result, directory) {
  const problems = [];
  if (!result || result.missing) return ['missing results'];
  if (result.complete !== true) problems.push('incomplete results');
  if (result.exitCode !== 0) problems.push('nonzero or missing exit code');
  if (!result.tests?.length) problems.push('no tests');
  if (result.tests?.some(t => t.status !== 'passed')) problems.push('non-passing tests');
  if (result.crashReports?.length) problems.push('crash reports');
  for (const marker of ['killed', 'shutdown-forced', 'shutdown-skipped', 'resource-stop']) {
    if (fs.existsSync(path.join(directory, marker))) problems.push(marker);
  }
  try {
    const drain = JSON.parse(fs.readFileSync(path.join(directory, 'process-drain.json'), 'utf8'));
    if (drain.remainingCount !== 0) problems.push('remaining owned processes');
  } catch { problems.push('missing or invalid process drainage evidence'); }
  return problems;
}

export function expectedRuns(value, discovered) {
  if (value === undefined) return discovered;
  const count = Number(value);
  if (!Number.isSafeInteger(count) || count < 1 || count > 1000) throw new Error('Invalid --runs');
  return Array.from({length: count}, (_, i) => i + 1);
}
