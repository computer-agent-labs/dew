"""Unit tests for E2E sharding (scripts/merge-e2e-shards.py, scripts/run-e2e-sharded.sh, and --shard in scripts/run-e2e.sh)."""
import ast
import importlib.util
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
MERGE_SCRIPT = ROOT / "scripts/merge-e2e-shards.py"
RUN_E2E = ROOT / "scripts/run-e2e.sh"
RUN_SHARDED = ROOT / "scripts/run-e2e-sharded.sh"


def load_merger():
    spec = importlib.util.spec_from_file_location("merge_e2e_shards", MERGE_SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def write_results(phase_dir: Path, tests, *, complete=True, exit_code=0, duration_ms=1000.0,
                  requested="ui", shard=None, crash_reports=None, external_tests=None,
                  external_crashes=None):
    phase_dir.mkdir(parents=True, exist_ok=True)
    payload = {
        "schema": 1,
        "requested": requested,
        "startedAt": "2026-12-20T10:00:00Z",
        "finishedAt": "2026-12-20T10:00:01Z",
        "durationMs": duration_ms,
        "environment": {
            "appVersion": "0.0.0 (0)",
            "engine": "Chromium 140",
            "engineIsMock": False,
            "macOS": "15.0",
            "arguments": [],
            "pid": 123,
            "inProcessGPU": True,
            "hardware": "Mac14,2",
        },
        "tests": tests,
        "crashReports": crash_reports or [],
        "launch": {"runnerStarted": 500.0},
        "summary": {"total": len(tests)},
        "exitCode": exit_code,
        "complete": complete,
    }
    if shard is not None:
        payload["shard"] = shard
    (phase_dir / "results.json").write_text(json.dumps(payload), encoding="utf-8")
    if external_tests is not None:
        (phase_dir / "external-results.json").write_text(
            json.dumps({"tests": external_tests}), encoding="utf-8"
        )
    if external_crashes:
        crash_dir = phase_dir / "crash-external"
        crash_dir.mkdir(parents=True, exist_ok=True)
        for name in external_crashes:
            (crash_dir / name).write_text("crash", encoding="utf-8")


def make_test(suite, name, status="passed", duration_ms=500.0, reason=None, tags=None,
              fixed_sleep_ms=None, fixed_sleep_count=None):
    entry = {
        "suite": suite,
        "name": name,
        "status": status,
        "reason": reason,
        "startedAt": "2026-12-20T10:00:00Z",
        "durationMs": duration_ms,
        "assertions": [],
        "steps": [],
        "metrics": [],
        "artifacts": [],
        "log": [],
        "tags": tags or [],
    }
    if fixed_sleep_ms is not None:
        entry["fixedSleepMs"] = fixed_sleep_ms
    if fixed_sleep_count is not None:
        entry["fixedSleepCount"] = fixed_sleep_count
    return entry


class MergeShardsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.merger = load_merger()

    def test_python39_syntax(self):
        ast.parse(MERGE_SCRIPT.read_text(encoding="utf-8"), feature_version=(3, 9))

    def test_merges_clean_partition_and_computes_speedup(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            entries = []
            for i in range(1, 5):
                sdir = base / f"shard-{i}"
                write_results(
                    sdir / "ui",
                    [make_test("ui", f"t-{i}-a", duration_ms=1000.0), make_test("ui", f"t-{i}-b", duration_ms=1500.0)],
                    duration_ms=2500.0,
                    shard=f"{i}/4",
                )
                entries.append((f"shard-{i}/4", 0, sdir))

            merged, md, out, rc = self.merger.merge_shards("ui", entries, wall_ms=2800.0)
            self.assertEqual(rc, 0)
            self.assertTrue(merged["complete"])
            self.assertEqual(merged["summary"]["total"], 8)
            self.assertEqual(merged["summary"]["passed"], 8)
            self.assertEqual(merged["duplicateTests"], [])
            self.assertAlmostEqual(merged["balanceRatio"], 1.0, places=2)
            self.assertAlmostEqual(merged["speedup"], 10000.0 / 2800.0, places=2)
            self.assertIn("shard-1/4", md)
            self.assertIn("8 tests: 8 passed", out)

    def test_empty_shard_when_n_exceeds_test_count_still_passes(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            s1, s2, s3 = base / "s1", base / "s2", base / "s3"
            write_results(s1 / "ui", [make_test("ui", "only-one")], duration_ms=900.0, shard="1/3")
            write_results(s2 / "ui", [], duration_ms=200.0, shard="2/3")
            write_results(s3 / "ui", [], duration_ms=200.0, shard="3/3")

            merged, _, _, rc = self.merger.merge_shards(
                "ui/only-one",
                [("shard-1/3", 0, s1), ("shard-2/3", 0, s2), ("shard-3/3", 0, s3)],
                wall_ms=950.0,
            )
            self.assertEqual(rc, 0)
            self.assertTrue(merged["complete"])
            self.assertEqual(merged["summary"]["total"], 1)

    def test_exit_code_precedence_and_incomplete_detection(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            ok = base / "ok"
            env = base / "env"
            fail = base / "fail"
            crash = base / "crash"
            missing = base / "missing"
            incomplete = base / "incomplete"
            usage = base / "usage"
            paused = base / "paused"

            write_results(ok / "ui", [make_test("ui", "a")], exit_code=0)
            write_results(env / "ui", [make_test("ui", "b", status="env-blocked", reason="bg")], exit_code=3)
            write_results(fail / "ui", [make_test("ui", "c", status="failed", reason="boom")], exit_code=1)
            write_results(crash / "ui", [make_test("ui", "d")], complete=False, exit_code=4)
            write_results(incomplete / "ui", [make_test("ui", "e")], complete=False, exit_code=0)
            write_results(usage / "ui", [], exit_code=2)
            missing.mkdir()
            paused.mkdir()

            cases = [
                ("env-only -> 3", [("shard-1/2", 0, ok), ("shard-2/2", 3, env)], 3),
                ("fail outranks env -> 1", [("shard-1/2", 3, env), ("shard-2/2", 1, fail)], 1),
                ("crash outranks fail -> 4", [("shard-1/2", 1, fail), ("shard-2/2", 4, crash)], 4),
                ("missing results.json even with rc 0 -> 4", [("shard-1/2", 0, ok), ("shard-2/2", 0, missing)], 4),
                ("complete=false even with rc 0 -> 4", [("shard-1/2", 0, ok), ("shard-2/2", 0, incomplete)], 4),
                ("usage/no-match outranks crash -> 2", [("shard-1/2", 4, crash), ("shard-2/2", 2, usage)], 2),
                ("gui lock paused outranks all -> 75", [("shard-1/2", 2, usage), ("shard-2/2", 75, paused)], 75),
            ]
            for label, entries, expected in cases:
                with self.subTest(label):
                    _, _, _, rc = self.merger.merge_shards("ui", entries)
                    self.assertEqual(rc, expected)

    def test_folds_external_results_and_external_crashes(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            s1, s2 = base / "s1", base / "s2"
            write_results(s1 / "ui", [make_test("ui", "a")], exit_code=0)
            write_results(
                s2 / "ui",
                [make_test("ui", "b")],
                exit_code=0,
                external_tests=[
                    make_test("process", "all dedicated test-app processes exit", status="failed", tags=["external"])
                ],
                external_crashes=["Dew-2026-12-20.ips"],
            )
            merged, md, _, rc = self.merger.merge_shards("ui", [("shard-1/2", 0, s1), ("shard-2/2", 0, s2)])
            self.assertEqual(rc, 1)
            self.assertEqual(merged["summary"]["failed"], 1)
            self.assertIn("Dew-2026-12-20.ips", merged["crashReports"])
            self.assertIn("Dew-2026-12-20.ips", md)

    def test_detects_duplicate_regular_tests_but_allows_synthetic_checks(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            s1, s2 = base / "s1", base / "s2"
            ghost = make_test("engine", "no engine-owned window became key", status="passed", tags=["ghost-key"])
            write_results(s1 / "engine", [make_test("engine", "t1"), ghost], exit_code=0)
            write_results(s2 / "engine", [make_test("engine", "t2"), ghost], exit_code=0)
            merged, _, _, rc = self.merger.merge_shards("engine", [("shard-1/2", 0, s1), ("shard-2/2", 0, s2)])
            self.assertEqual(rc, 0)
            self.assertEqual(merged["duplicateTests"], [])

            # Regular test duplicated across two shards must fail the merge invariant.
            write_results(s2 / "engine", [make_test("engine", "t1")], exit_code=0)
            merged2, _, out2, rc2 = self.merger.merge_shards("engine", [("shard-1/2", 0, s1), ("shard-2/2", 0, s2)])
            self.assertEqual(rc2, 1)
            self.assertEqual(len(merged2["duplicateTests"]), 1)
            self.assertIn("DUPLICATE TESTS ACROSS SHARDS", out2)

    def test_preserves_and_summarizes_fixed_sleep_telemetry(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            s1, s2 = base / "s1", base / "s2"
            write_results(
                s1 / "ui",
                [
                    make_test("ui", "small-sleep", duration_ms=1000.0, fixed_sleep_ms=200.4, fixed_sleep_count=1),
                    make_test("ui", "zero-sleep", duration_ms=800.0, fixed_sleep_ms=0.0, fixed_sleep_count=0),
                ],
                duration_ms=1800.0,
                shard="1/2",
            )
            write_results(
                s2 / "ui",
                [
                    make_test("ui", "big-sleep", duration_ms=4000.0, fixed_sleep_ms=2500.6, fixed_sleep_count=5),
                    make_test("ui", "legacy-no-field", duration_ms=500.0),
                ],
                duration_ms=4500.0,
                shard="2/2",
            )

            merged, md, out, rc = self.merger.merge_shards(
                "ui", [("shard-1/2", 0, s1), ("shard-2/2", 0, s2)], wall_ms=4600.0
            )
            self.assertEqual(rc, 0)
            by_name = {t["name"]: t for t in merged["tests"]}
            self.assertAlmostEqual(by_name["big-sleep"]["fixedSleepMs"], 2500.6, places=1)
            self.assertEqual(by_name["big-sleep"]["fixedSleepCount"], 5)
            self.assertEqual(by_name["zero-sleep"]["fixedSleepMs"], 0.0)
            self.assertNotIn("fixedSleepMs", by_name["legacy-no-field"])
            self.assertAlmostEqual(merged["fixedSleepMs"], 2701.0, places=1)
            self.assertEqual(merged["fixedSleepCount"], 6)
            self.assertIn("fixed sleeps: 2701ms", out)
            self.assertIn("## Fixed sleeps", md)
            # Offenders must be sorted descending by fixedSleepMs and exclude zero-sleep tests.
            big_pos = md.index("| ui/big-sleep | 2501 | 5 | 4000 | 62.5% |")
            small_pos = md.index("| ui/small-sleep | 200 | 1 | 1000 | 20.0% |")
            self.assertLess(big_pos, small_pos)
            self.assertNotIn("| ui/zero-sleep | 0 |", md)

            # Legacy shards without fixedSleepMs omit top-level sleep fields and the Fixed sleeps section.
            legacy = base / "legacy"
            write_results(legacy / "ui", [make_test("ui", "plain", duration_ms=1000.0)], shard="1/1")
            merged_legacy, md_legacy, out_legacy, rc_legacy = self.merger.merge_shards(
                "ui", [("shard-1/1", 0, legacy)]
            )
            self.assertEqual(rc_legacy, 0)
            self.assertNotIn("fixedSleepMs", merged_legacy)
            self.assertNotIn("## Fixed sleeps", md_legacy)
            self.assertNotIn("fixed sleeps:", out_legacy)

    @unittest.skipUnless(shutil.which("node"), "node is not installed")
    def test_report_mjs_surfaces_fixed_sleeps(self):
        report_script = ROOT / "Tests/E2E/tools/report.mjs"
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            write_results(
                base,
                [
                    make_test("ui", "fast", duration_ms=500.0, fixed_sleep_ms=0.0, fixed_sleep_count=0),
                    make_test("ui", "sleepy", duration_ms=2000.0, fixed_sleep_ms=1200.4, fixed_sleep_count=3),
                ],
                duration_ms=2500.0,
            )
            md_path = base / "summary.md"
            proc = subprocess.run(
                ["node", str(report_script), str(base / "results.json"), "--md", str(md_path)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            self.assertIn("fixed sleeps: 1200ms", proc.stdout)
            md = md_path.read_text(encoding="utf-8")
            self.assertIn("## Fixed sleeps", md)
            self.assertIn("| ui/sleepy | 1200 | 3 | 2000 | 60.0% |", md)
            self.assertNotIn("| ui/fast | 0 |", md)


@unittest.skipUnless(shutil.which("zsh"), "zsh is not installed")
class RunE2EShardFlagsTests(unittest.TestCase):
    def test_run_e2e_validates_shard_flags_and_rejects_multiphase(self):
        env = dict(os.environ, DEW_E2E_BACKGROUND="1")
        invalid_cases = [
            (["ui", "--shard", "0/4", "--no-build"], "1-based"),
            (["ui", "--shard", "5/4", "--no-build"], "1-based"),
            (["ui", "--shard", "1/0", "--no-build"], "1-based"),
            (["ui", "--shard", "bad", "--no-build"], "1-based"),
            (["ui", "--shard-timings", "/nonexistent.json", "--no-build"], "requires --shard"),
            (["relaunch", "--shard", "1/4", "--no-build"], "one launch"),
            (["all", "--shard", "1/4", "--no-build"], "one launch"),
            (["ui/a*;;ui/b*", "--shard", "1/4", "--no-build"], "one launch"),
        ]
        for args, needle in invalid_cases:
            with self.subTest(args=args):
                proc = subprocess.run(["zsh", str(RUN_E2E), *args], env=env, capture_output=True, text=True)
                self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
                self.assertIn(needle, proc.stderr)


@unittest.skipUnless(shutil.which("zsh"), "zsh is not installed")
class RunE2EShardedOrchestratorTests(unittest.TestCase):
    def _make_fake_env(self, root: Path, fake_runner_body: str):
        app = root / "Fake.app"
        exe = app / "Contents/MacOS/Dew"
        exe.parent.mkdir(parents=True, exist_ok=True)
        exe.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        exe.chmod(0o755)
        runner = root / "fake-run-e2e.sh"
        runner.write_text(fake_runner_body, encoding="utf-8")
        runner.chmod(0o755)
        scratch = root / "scratch"
        scratch.mkdir()
        out_dir = root / "out"
        return app, runner, scratch, out_dir

    def test_rejects_multiphase_exclusive_and_profile_options(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            env = dict(os.environ, DEW_E2E_BACKGROUND="1", DEW_E2E_SCRATCH_ROOT=str(base))
            cases = [
                (["relaunch", "--shards", "4", "--no-build"], "one launch"),
                (["all", "--shards", "4", "--no-build"], "one launch"),
                (["ui/a*;;ui/b*", "--shards", "4", "--no-build"], "one launch"),
                (["stress", "--shards", "4", "--no-build"], "exclusive/timing"),
                (["perf-pump", "--shards", "4", "--no-build"], "exclusive/timing"),
                (["intro", "--shards", "4", "--no-build"], "exclusive/timing"),
                (["ui,uiperf-drag", "--shards", "4", "--no-build"], "exclusive/timing"),
                (["ui*", "--shards", "4", "--no-build"], "suite-name glob"),
                (["*", "--shards", "4", "--no-build"], "suite-name glob"),
                (["dew-agent*", "--shards", "4", "--no-build"], "suite-name glob"),
                (["ui?", "--shards", "4", "--no-build"], "suite-name glob"),
                (["ui[a-z]", "--shards", "4", "--no-build"], "suite-name glob"),
                (["ui,ui*/foo", "--shards", "4", "--no-build"], "suite-name glob"),
                (["ui", "--shards", "0", "--no-build"], "positive integer"),
                (["ui", "--shards", "4", "--profile", str(base), "--no-build"], "--profile"),
                (["ui", "--shards", "4", "--foreground-tests", "only", "--no-build"], "DEW_E2E_BACKGROUND=1"),
            ]
            for args, needle in cases:
                with self.subTest(args=args):
                    proc = subprocess.run(["zsh", str(RUN_SHARDED), *args], env=env, capture_output=True, text=True)
                    self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
                    self.assertIn(needle, proc.stderr)

            # Kept profile and hidden-display env vars must also be refused.
            for var, val in [
                ("DEW_E2E_PROFILE_DIR", str(base / "kept")),
                ("DEW_E2E_HIDDEN_DISPLAY", "11111111-2222-3333-4444-555555555555"),
                ("DEW_E2E_DISPLAY_EVIDENCE_DIR", str(base / "evidence")),
            ]:
                with self.subTest(env_var=var):
                    env_refused = dict(env, **{var: val})
                    proc = subprocess.run(
                        ["zsh", str(RUN_SHARDED), "ui", "--shards", "4", "--no-build"],
                        env=env_refused, capture_output=True, text=True,
                    )
                    self.assertEqual(proc.returncode, 2, proc.stdout + proc.stderr)
                    self.assertIn(var, proc.stderr)

    def test_runs_shards_concurrently_with_isolated_scratch_and_merges_results(self):
        # Fake runner sleeps 0.35s per shard so 4 parallel shards finish well under 1.1s (vs >=1.4s serial),
        # records its env/args, and emits shard-specific tests.
        fake_runner = """#!/bin/zsh
set -u
if [[ "${1:-}" == "--list-phases" ]]; then
  print -r -- "${2:-ui}"
  exit 0
fi
SPEC="$1"; shift
SHARD=""; FG=""
while (( $# )); do
  case "$1" in
    --shard) SHARD="$2"; shift ;;
    --foreground-tests) FG="$2"; shift ;;
    --app|--timeout|--extra|--shard-timings) shift ;;
  esac
  shift
done
sleep 0.35
OUT="$DEW_E2E_OUTPUT_DIR/ui"
mkdir -p "$OUT"
python3 - "$OUT" "$SPEC" "$SHARD" "$FG" "$DEW_E2E_SCRATCH_ROOT" "${DEW_E2E_BACKGROUND:-0}" "${DEW_GUI_SLOTS:-}" <<'PY'
import json, pathlib, sys
out, spec, shard, fg, scratch, bg, slots = sys.argv[1:]
tests = []
if fg == "only":
    tests.append({"suite": "ui", "name": "fg-test", "status": "passed", "reason": None,
                  "startedAt": "2026-12-20T10:00:00Z", "durationMs": 350.0,
                  "assertions": [], "steps": [], "metrics": [], "artifacts": [], "log": [], "tags": []})
else:
    idx, total = [int(x) for x in shard.split("/")]
    # 6 tests partitioned across `total` shards by round-robin.
    for k in range(6):
        if k % total == idx - 1:
            tests.append({"suite": "ui", "name": f"bg-test-{k}", "status": "passed", "reason": None,
                          "startedAt": "2026-12-20T10:00:00Z", "durationMs": 350.0,
                          "assertions": [], "steps": [], "metrics": [], "artifacts": [], "log": [], "tags": []})
meta = {"shard": shard, "fg": fg, "scratch": scratch, "bg": bg, "slots": slots}
pathlib.Path(out, "meta.json").write_text(json.dumps(meta))
res = {
    "schema": 1, "requested": spec, "shard": shard or None,
    "startedAt": "2026-12-20T10:00:00Z", "finishedAt": "2026-12-20T10:00:01Z",
    "durationMs": 350.0,
    "environment": {"appVersion": "0", "engine": "mock", "engineIsMock": True, "macOS": "15",
                    "arguments": [], "pid": 1, "inProcessGPU": False, "hardware": "Mac"},
    "tests": tests, "crashReports": [], "launch": {}, "summary": {"total": len(tests), "passed": len(tests)},
    "exitCode": 0, "complete": True,
}
pathlib.Path(out, "results.json").write_text(json.dumps(res))
PY
exit 0
"""
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            app, runner, scratch, out_dir = self._make_fake_env(base, fake_runner)
            env = dict(os.environ, DEW_E2E_BACKGROUND="1", DEW_E2E_SCRATCH_ROOT=str(scratch))
            env.pop("DEW_GUI_SLOTS", None)

            proc = subprocess.run(
                [
                    "zsh", str(RUN_SHARDED), "ui",
                    "--shards", "4",
                    "--app", str(app),
                    "--runner", str(runner),
                    "--foreground-tests", "skip",
                    "--output-dir", str(out_dir),
                ],
                env=env, capture_output=True, text=True,
            )
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            merged = json.loads((out_dir / "results.json").read_text(encoding="utf-8"))
            self.assertTrue(merged["complete"])
            self.assertEqual(merged["summary"]["total"], 6)
            self.assertEqual(sorted(t["name"] for t in merged["tests"]), [f"bg-test-{k}" for k in range(6)])
            self.assertTrue((out_dir / "summary.md").is_file())
            self.assertFalse((out_dir / "foreground").exists(), "DEW_E2E_BACKGROUND=1 must never run foreground pass")

            # Verify every shard got a distinct scratch root and DEW_GUI_SLOTS was NOT silently raised when unset.
            self.assertIn("concurrency=2, gui_slots=2 (default)", proc.stdout)
            scratches = set()
            for i in range(1, 5):
                meta = json.loads((out_dir / f"shard-{i}/ui/meta.json").read_text(encoding="utf-8"))
                self.assertEqual(meta["shard"], f"{i}/4")
                self.assertEqual(meta["bg"], "1")
                self.assertEqual(meta["fg"], "skip")
                self.assertEqual(meta["slots"], "", "unset DEW_GUI_SLOTS must not be silently overridden upward")
                scratches.add(meta["scratch"])
            self.assertEqual(len(scratches), 4)

            # Explicit --concurrency 4 without DEW_GUI_SLOTS must still not raise DEW_GUI_SLOTS in child shards;
            # explicit DEW_GUI_SLOTS=4 is preserved and raises default concurrency to 4.
            out_slots4 = base / "out-slots4"
            env_slots4 = dict(env, DEW_GUI_SLOTS="4")
            proc_slots4 = subprocess.run(
                [
                    "zsh", str(RUN_SHARDED), "ui/sidebar*",
                    "--shards", "4",
                    "--app", str(app),
                    "--runner", str(runner),
                    "--foreground-tests", "skip",
                    "--output-dir", str(out_slots4),
                ],
                env=env_slots4, capture_output=True, text=True,
            )
            self.assertEqual(proc_slots4.returncode, 0, proc_slots4.stdout + proc_slots4.stderr)
            self.assertIn("concurrency=4, gui_slots=4", proc_slots4.stdout)
            for i in range(1, 5):
                meta = json.loads((out_slots4 / f"shard-{i}/ui/meta.json").read_text(encoding="utf-8"))
                self.assertEqual(meta["slots"], "4")

            out_conc4 = base / "out-conc4"
            proc_conc4 = subprocess.run(
                [
                    "zsh", str(RUN_SHARDED), "ui",
                    "--shards", "4",
                    "--concurrency", "4",
                    "--app", str(app),
                    "--runner", str(runner),
                    "--foreground-tests", "skip",
                    "--output-dir", str(out_conc4),
                ],
                env=env, capture_output=True, text=True,
            )
            self.assertEqual(proc_conc4.returncode, 0, proc_conc4.stdout + proc_conc4.stderr)
            self.assertIn("concurrency=4, gui_slots=2 (default)", proc_conc4.stdout)
            for i in range(1, 5):
                meta = json.loads((out_conc4 / f"shard-{i}/ui/meta.json").read_text(encoding="utf-8"))
                self.assertEqual(meta["slots"], "", "--concurrency must not override unset DEW_GUI_SLOTS")

            # Now run with DEW_E2E_BACKGROUND=0 and no --foreground-tests: auto-splits into 4 bg shards + 1 fg pass.
            out_mixed = base / "out-mixed"
            env_mixed = dict(os.environ, DEW_E2E_BACKGROUND="0", DEW_E2E_SCRATCH_ROOT=str(scratch))
            env_mixed.pop("DEW_GUI_SLOTS", None)
            proc2 = subprocess.run(
                [
                    "zsh", str(RUN_SHARDED), "ui",
                    "--shards", "4",
                    "--app", str(app),
                    "--runner", str(runner),
                    "--screenshots-appear-active",
                    "--output-dir", str(out_mixed),
                ],
                env=env_mixed, capture_output=True, text=True,
            )
            self.assertEqual(proc2.returncode, 0, proc2.stdout + proc2.stderr)
            merged2 = json.loads((out_mixed / "results.json").read_text(encoding="utf-8"))
            self.assertEqual(merged2["summary"]["total"], 7)
            self.assertEqual(
                sorted(t["name"] for t in merged2["tests"]),
                [f"bg-test-{k}" for k in range(6)] + ["fg-test"],
            )
            fg_meta = json.loads((out_mixed / "foreground/ui/meta.json").read_text(encoding="utf-8"))
            self.assertEqual(fg_meta["bg"], "0")
            self.assertEqual(fg_meta["fg"], "only")

    def test_propagates_shard_failure_exit_code(self):
        fake_runner = """#!/bin/zsh
if [[ "${1:-}" == "--list-phases" ]]; then print -r -- "ui"; exit 0; fi
SHARD=""
while (( $# )); do [[ "$1" == "--shard" ]] && { SHARD="$2"; shift }; shift; done
OUT="$DEW_E2E_OUTPUT_DIR/ui"; mkdir -p "$OUT"
if [[ "$SHARD" == "2/3" ]]; then
  cat > "$OUT/results.json" <<'JSON'
{"schema":1,"requested":"ui","shard":"2/3","startedAt":"2026-12-20T10:00:00Z","finishedAt":"2026-12-20T10:00:01Z","durationMs":100,"environment":{"appVersion":"0","engine":"m","engineIsMock":true,"macOS":"15","arguments":[],"pid":1,"inProcessGPU":false,"hardware":"Mac"},"tests":[{"suite":"ui","name":"bad","status":"failed","reason":"boom","startedAt":"2026-12-20T10:00:00Z","durationMs":100,"assertions":[],"steps":[],"metrics":[],"artifacts":[],"log":[],"tags":[]}],"crashReports":[],"launch":{},"summary":{"total":1,"failed":1},"exitCode":1,"complete":true}
JSON
  exit 1
fi
cat > "$OUT/results.json" <<JSON
{"schema":1,"requested":"ui","shard":"$SHARD","startedAt":"2026-12-20T10:00:00Z","finishedAt":"2026-12-20T10:00:01Z","durationMs":100,"environment":{"appVersion":"0","engine":"m","engineIsMock":true,"macOS":"15","arguments":[],"pid":1,"inProcessGPU":false,"hardware":"Mac"},"tests":[{"suite":"ui","name":"ok-$SHARD","status":"passed","reason":null,"startedAt":"2026-12-20T10:00:00Z","durationMs":100,"assertions":[],"steps":[],"metrics":[],"artifacts":[],"log":[],"tags":[]}],"crashReports":[],"launch":{},"summary":{"total":1,"passed":1},"exitCode":0,"complete":true}
JSON
exit 0
"""
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            app, runner, scratch, out_dir = self._make_fake_env(base, fake_runner)
            env = dict(os.environ, DEW_E2E_BACKGROUND="1", DEW_E2E_SCRATCH_ROOT=str(scratch))
            proc = subprocess.run(
                [
                    "zsh", str(RUN_SHARDED), "ui",
                    "--shards", "3",
                    "--app", str(app),
                    "--runner", str(runner),
                    "--foreground-tests", "skip",
                    "--output-dir", str(out_dir),
                ],
                env=env, capture_output=True, text=True,
            )
            self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
            merged = json.loads((out_dir / "results.json").read_text(encoding="utf-8"))
            self.assertEqual(merged["summary"]["failed"], 1)
            self.assertEqual(merged["summary"]["passed"], 2)


if __name__ == "__main__":
    unittest.main()
