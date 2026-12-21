"""Unit tests for scripts/run-perf.sh (seed-once + APFS clone, alternating A/B mode) and perf-ab-aggregate.mjs."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
RUN_PERF = ROOT / "scripts/run-perf.sh"
AB_AGGREGATE = ROOT / "Tests/E2E/tools/perf-ab-aggregate.mjs"


def profile_suite(path_str: str) -> str:
    digest = hashlib.sha256(path_str.encode("utf-8")).hexdigest()[:24]
    return f"com.dewbrowser.macos.profile.{digest}"


def profile_path_variants(path_str: str) -> list:
    out = [path_str]
    if path_str.startswith("/private/"):
        out.append(path_str[len("/private"):])
    elif path_str.startswith(("/tmp/", "/var/")):
        out.append("/private" + path_str)
    return out


def make_fake_app(bundle_dir: Path, *, marker: str, opt_mode: str = None) -> Path:
    """Create a minimal fake Dew.app bundle that satisfies build-manifest.py and exe_sha."""
    macos = bundle_dir / "Contents" / "MacOS"
    fw = bundle_dir / "Contents" / "Frameworks" / "Chromium Embedded Framework.framework"
    fw_res = fw / "Resources"
    macos.mkdir(parents=True, exist_ok=True)
    fw_res.mkdir(parents=True, exist_ok=True)

    exe = macos / "Dew"
    exe.write_text(f"#!/bin/sh\n# marker={marker}\nexit 0\n", encoding="utf-8")
    exe.chmod(0o755)

    (bundle_dir / "Contents" / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleExecutable": "Dew",
        "CFBundleShortVersionString": "0.1.0",
        "CFBundleVersion": "1",
    }))
    (fw / "Chromium Embedded Framework").write_bytes(f"fake-cef-{marker}".encode("utf-8"))
    (fw_res / "Info.plist").write_bytes(plistlib.dumps({
        "DewChromiumPatches": ["0001-test"],
        "DewEngineBuild": "dev",
        "DewSourceStateSHA256": "deadbeef",
    }))
    if opt_mode is not None:
        (bundle_dir.parent / "app-identity").write_text(f"OPT_MODE={opt_mode}\n", encoding="utf-8")
    return bundle_dir


def make_fake_open(bin_dir: Path, log_path: Path, *, fail_spec: str = "", metric_by_marker: dict = None) -> Path:
    """Create a fake `open` executable on PATH that simulates Dew launches cleanly."""
    metric_by_marker = metric_by_marker or {}
    script = bin_dir / "open"
    script.write_text(
        f"""#!{sys.executable}
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys

METRIC_BY_MARKER = {json.dumps(metric_by_marker)}
FAIL_SPEC = {json.dumps(fail_spec)}
LOG_PATH = Path({json.dumps(str(log_path))})

argv = sys.argv[1:]
# Expected shape: open -n [-g] <app> --args <app args...>
if "--args" not in argv:
    sys.exit(2)
idx = argv.index("--args")
app_path = Path(argv[idx - 1])
app_args = argv[idx + 1:]

kv = {{}}
flags = set()
for a in app_args:
    if a.startswith("--") and "=" in a:
        k, v = a[2:].split("=", 1)
        kv[k] = v
    elif a.startswith("--"):
        flags.add(a[2:])

spec = kv["e2e"]
out_dir = Path(kv["e2e-output"])
profile_dir = Path(kv["user-data-dir"])
reset_state = "reset-state" in flags

exe_text = (app_path / "Contents" / "MacOS" / "Dew").read_text(encoding="utf-8")
marker = "default"
for line in exe_text.splitlines():
    if line.startswith("# marker="):
        marker = line.split("=", 1)[1].strip()
        break

def suite_for(p):
    return "com.dewbrowser.macos.profile." + hashlib.sha256(p.encode("utf-8")).hexdigest()[:24]

suite = suite_for(str(profile_dir))

# Spawn a short-lived dummy child so run-perf.sh's pid wait loop sees a real process that exits cleanly.
proc = subprocess.Popen(["/bin/sleep", "0.15"])
out_dir.mkdir(parents=True, exist_ok=True)
(out_dir / "pid").write_text(str(proc.pid), encoding="utf-8")

record = {{
    "app": str(app_path),
    "marker": marker,
    "spec": spec,
    "profile": str(profile_dir),
    "out": str(out_dir),
    "reset": reset_state,
    "suite": suite,
}}

if spec == "perf-seed":
    profile_dir.mkdir(parents=True, exist_ok=True)
    (profile_dir / "Dew.sqlite").write_text(f"seeded-by-{{marker}}", encoding="utf-8")
    (profile_dir / "Chromium").mkdir(parents=True, exist_ok=True)
    (profile_dir / "Chromium" / "dew-engine.log").write_text("historical seed log\\n", encoding="utf-8")
    (profile_dir / "Chromium" / "chromium.log").write_text("historical chromium log\\n", encoding="utf-8")
    subprocess.run(["defaults", "write", suite, "PerfSeedMarker", "-string", marker], check=True)
    rc = 1 if FAIL_SPEC == "perf-seed" else 0
else:
    db_file = profile_dir / "Dew.sqlite"
    record["has_db"] = db_file.is_file()
    record["db_content"] = db_file.read_text(encoding="utf-8") if db_file.is_file() else None
    record["had_engine_log"] = (profile_dir / "Chromium" / "dew-engine.log").exists()
    record["had_chromium_log"] = (profile_dir / "Chromium" / "chromium.log").exists()
    record["had_mutation_leak"] = (profile_dir / "run-mutation.txt").exists()
    rd = subprocess.run(["defaults", "read", suite, "PerfSeedMarker"], capture_output=True, text=True)
    record["defaults_marker"] = rd.stdout.strip() if rd.returncode == 0 else None
    # Mutate this run's cloned profile to prove isolation across runs.
    (profile_dir / "run-mutation.txt").write_text(out_dir.name, encoding="utf-8")
    subprocess.run(["defaults", "write", suite, "RunMutation", "-string", out_dir.name], check=True)
    rc = 1 if (FAIL_SPEC and spec.startswith(FAIL_SPEC)) else 0

base_val = METRIC_BY_MARKER.get(marker, 100.0)
# Slight variation across runs so min/max/median are nontrivial.
run_num = 1
for part in out_dir.name.replace("run", " ").split():
    if part.isdigit():
        run_num = int(part)
val = base_val + (run_num - 1) * 10.0

results = {{
    "schema": 1,
    "complete": rc == 0,
    "exitCode": rc,
    "environment": {{
        "engine": "CEF-test",
        "engineIsMock": False,
        "inProcessGPU": False,
        "hardware": "TestMac",
        "macOS": "15.0",
    }},
    "crashReports": [],
    "summary": {{"total": 1, "passed": 1 if rc == 0 else 0}},
    "tests": [{{
        "name": "launch: test" if spec != "perf-seed" else "seed profile",
        "status": "passed" if rc == 0 else "failed",
        "durationMs": 50,
        "assertions": [],
        "metrics": [] if spec == "perf-seed" else [
            {{"name": "launch.open_to_firstPageDisplayed", "unit": "ms", "value": val}},
            {{"name": "switch.mouseup_to_displayed", "unit": "ms", "p50": base_val / 10.0 + run_num, "p95": base_val / 5.0 + run_num, "min": base_val / 20.0, "max": base_val / 4.0 + run_num}},
        ],
    }}],
}}
(out_dir / "results.json").write_text(json.dumps(results), encoding="utf-8")
(out_dir / "done").write_text(str(rc), encoding="utf-8")

with LOG_PATH.open("a", encoding="utf-8") as fh:
    fh.write(json.dumps(record) + "\\n")
""",
        encoding="utf-8",
    )
    script.chmod(script.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return script


@unittest.skipUnless(shutil.which("node"), "needs node")
class PerfABAggregateTests(unittest.TestCase):
    def write_run(self, work: Path, arm: str, n: int, metrics, *, complete=True, exit_code=0,
                  status="passed", drain_count=0, marker_file=None):
        d = work / f"{arm}-run{n}"
        d.mkdir(parents=True, exist_ok=True)
        res = {
            "complete": complete,
            "exitCode": exit_code,
            "environment": {
                "engine": "CEF-158",
                "engineIsMock": False,
                "inProcessGPU": False,
                "hardware": "Mac14,12",
                "macOS": "26.6",
            },
            "crashReports": [],
            "tests": [{
                "name": "launch",
                "status": status,
                "durationMs": 100,
                "metrics": metrics,
            }],
        }
        (d / "results.json").write_text(json.dumps(res), encoding="utf-8")
        if drain_count is not None:
            (d / "process-drain.json").write_text(json.dumps({"remainingCount": drain_count}), encoding="utf-8")
        if marker_file:
            (d / marker_file).write_text("stopped", encoding="utf-8")

    def run_agg(self, work: Path, out: Path, extra_args=None):
        cmd = [
            "node", str(AB_AGGREGATE),
            "--work", str(work),
            "--out", str(out),
            "--name-a", "main",
            "--name-b", "pr",
            "--order", "ab",
            "--config", "ReleaseE2E",
            "--git", "abc1234",
            "--sha-a", "111111111111",
            "--sha-b", "222222222222",
            "--mode-a", "perf",
            "--mode-b", "perf",
            *(extra_args or []),
        ]
        return subprocess.run(cmd, capture_output=True, text=True)

    def test_ab_summary_math_scalar_and_sampled(self):
        with tempfile.TemporaryDirectory() as td:
            work = Path(td) / "work"
            out = Path(td) / "out" / "ab"
            out.parent.mkdir(parents=True)
            work.mkdir()
            (work / "apps.txt").write_text("A main: /a\nB pr: /b\n", encoding="utf-8")

            # 2 rounds (even count -> average of middle two)
            self.write_run(work, "main", 1, [
                {"name": "launch.fcp", "unit": "ms", "value": 100},
                {"name": "launch.zero", "unit": "count", "value": 0},
                {"name": "switch.lat", "unit": "ms", "p50": 10, "p95": 20, "p99": 30, "max": 40},
            ])
            self.write_run(work, "main", 2, [
                {"name": "launch.fcp", "unit": "ms", "value": 120},
                {"name": "launch.zero", "unit": "count", "value": 0},
                {"name": "switch.lat", "unit": "ms", "p50": 14, "p95": 24, "p99": 34, "max": 44},
            ])
            self.write_run(work, "pr", 1, [
                {"name": "launch.fcp", "unit": "ms", "value": 90},
                {"name": "launch.zero", "unit": "count", "value": 1},
                {"name": "switch.lat", "unit": "ms", "p50": 8, "p95": 18, "p99": 28, "max": 38},
            ])
            self.write_run(work, "pr", 2, [
                {"name": "launch.fcp", "unit": "ms", "value": 108},
                {"name": "launch.zero", "unit": "count", "value": 3},
                {"name": "switch.lat", "unit": "ms", "p50": 10, "p95": 22, "p99": 32, "max": 42},
            ])

            proc = self.run_agg(work, out, ["--runs", "2", "--only", "launch*"])
            self.assertEqual(proc.returncode, 0, proc.stderr)
            data = json.loads((out.with_suffix(".json")).read_text(encoding="utf-8"))
            md = out.with_suffix(".md").read_text(encoding="utf-8")

            self.assertEqual(data["mode"], "ab")
            self.assertEqual(data["roundCount"], 2)
            self.assertEqual(data["only"], "launch*")

            fcp = data["metrics"]["launch.fcp"]["stats"]["value"]
            self.assertEqual(fcp["a"]["median"], 110)
            self.assertEqual(fcp["a"]["min"], 100)
            self.assertEqual(fcp["a"]["max"], 120)
            self.assertEqual(fcp["b"]["median"], 99)
            self.assertEqual(fcp["deltaAbs"], -11)
            self.assertEqual(fcp["deltaPct"], -10)

            zero = data["metrics"]["launch.zero"]["stats"]["value"]
            self.assertEqual(zero["a"]["median"], 0)
            self.assertEqual(zero["b"]["median"], 2)
            self.assertEqual(zero["deltaAbs"], 2)
            self.assertIsNone(zero["deltaPct"])

            sw = data["metrics"]["switch.lat"]["stats"]
            self.assertEqual(sw["p50"]["a"]["median"], 12)
            self.assertEqual(sw["p50"]["b"]["median"], 9)
            self.assertEqual(sw["p50"]["deltaPct"], -25)
            self.assertIn("p99", sw)

            self.assertIn("| launch.fcp | value | ms | 110 (100–120) | 99 (90–108) | -10.0% (-11) |", md)
            self.assertIn("### main-1", md)
            self.assertIn("### pr-2", md)

    def test_ab_validation_failures_exit_nonzero(self):
        for scenario in ("missing-run", "incomplete", "killed", "undrained", "failed-test"):
            with self.subTest(scenario=scenario), tempfile.TemporaryDirectory() as td:
                work = Path(td) / "work"
                out = Path(td) / "ab"
                work.mkdir()
                self.write_run(work, "main", 1, [{"name": "m", "unit": "ms", "value": 50}])
                if scenario != "missing-run":
                    self.write_run(
                        work, "pr", 1, [{"name": "m", "unit": "ms", "value": 55}],
                        complete=(scenario != "incomplete"),
                        status=("failed" if scenario == "failed-test" else "passed"),
                        drain_count=(1 if scenario == "undrained" else 0),
                        marker_file=("killed" if scenario == "killed" else None),
                    )
                proc = self.run_agg(work, out, ["--runs", "1"])
                self.assertEqual(proc.returncode, 1, f"{scenario}: {proc.stderr}")
                md = out.with_suffix(".md").read_text(encoding="utf-8")
                self.assertIn("INVALID pr-run1", md)

    def test_ab_no_results_exits_2(self):
        with tempfile.TemporaryDirectory() as td:
            work = Path(td) / "work"
            out = Path(td) / "ab"
            work.mkdir()
            proc = self.run_agg(work, out, ["--runs", "1"])
            self.assertEqual(proc.returncode, 2)

    def test_ab_malformed_results_json_is_invalid_not_crash(self):
        for payload in ("{truncated", "[]", "null"):
            with self.subTest(payload=payload), tempfile.TemporaryDirectory() as td:
                work = Path(td) / "work"
                out = Path(td) / "ab"
                work.mkdir()
                self.write_run(work, "main", 1, [{"name": "m", "unit": "ms", "value": 50}])
                bad_dir = work / "pr-run1"
                bad_dir.mkdir(parents=True)
                (bad_dir / "results.json").write_text(payload, encoding="utf-8")

                proc = self.run_agg(work, out, ["--runs", "1"])
                self.assertEqual(proc.returncode, 1, proc.stderr)
                md = out.with_suffix(".md").read_text(encoding="utf-8")
                self.assertIn("INVALID pr-run1: invalid results.json", md)
                data = json.loads(out.with_suffix(".json").read_text(encoding="utf-8"))
                self.assertEqual(data["arms"]["pr"]["runs"][0]["launchProblems"], ["invalid results.json"])

    def test_ab_duplicate_metric_names_across_tests_disambiguated(self):
        with tempfile.TemporaryDirectory() as td:
            work = Path(td) / "work"
            out = Path(td) / "ab"
            work.mkdir()
            for arm, v1, v2 in (("main", 10, 100), ("pr", 8, 90)):
                d = work / f"{arm}-run1"
                d.mkdir(parents=True)
                res = {
                    "complete": True,
                    "exitCode": 0,
                    "environment": {"engine": "CEF-158", "engineIsMock": False, "inProcessGPU": False, "hardware": "Mac", "macOS": "26.6"},
                    "crashReports": [],
                    "tests": [
                        {"name": "test-one", "status": "passed", "durationMs": 50, "metrics": [{"name": "shared.metric", "unit": "ms", "value": v1}]},
                        {"name": "test-two", "status": "passed", "durationMs": 50, "metrics": [{"name": "shared.metric", "unit": "ms", "value": v2}]},
                    ],
                }
                (d / "results.json").write_text(json.dumps(res), encoding="utf-8")
                (d / "process-drain.json").write_text(json.dumps({"remainingCount": 0}), encoding="utf-8")

            proc = self.run_agg(work, out, ["--runs", "1"])
            self.assertEqual(proc.returncode, 0, proc.stderr)
            data = json.loads(out.with_suffix(".json").read_text(encoding="utf-8"))
            self.assertEqual(data["metrics"]["shared.metric"]["stats"]["value"]["a"]["median"], 10)
            self.assertEqual(data["metrics"]["shared.metric"]["stats"]["value"]["b"]["median"], 8)
            self.assertEqual(data["metrics"]["shared.metric (test-two)"]["stats"]["value"]["a"]["median"], 100)
            self.assertEqual(data["metrics"]["shared.metric (test-two)"]["stats"]["value"]["b"]["median"], 90)


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("zsh") and shutil.which("node"), "needs macOS, zsh, and node")
class RunPerfScriptTests(unittest.TestCase):
    def base_env(self, td: Path, *, extra=None):
        state_home = td / "state"
        gui_dir = state_home / "dew-gui"
        gui_dir.mkdir(parents=True, exist_ok=True)
        out_dir = td / "out"
        out_dir.mkdir(exist_ok=True)
        guard = td / "stub-guard.py"
        if not guard.exists():
            guard.write_text(
                "import json, pathlib, sys, time\n"
                "args = sys.argv[1:]\n"
                "out = pathlib.Path(args[args.index('--output') + 1])\n"
                "out.mkdir(parents=True, exist_ok=True)\n"
                "if '--preflight' in args:\n"
                "    (out / 'resource-preflight.json').write_text(json.dumps({'swap_used_bytes': 0, 'pressure_level': 1, 'physical_bytes': 16 * 1024**3}))\n"
                "    sys.exit(0)\n"
                "time.sleep(60)\n",
                encoding="utf-8",
            )
        env = os.environ.copy()
        for k in list(env):
            if k.startswith(("AB_", "DEW_E2E_", "DEW_GUI_", "DEW_OPT_MODE", "DEW_APP", "DEW_BASELINE_DIR", "PERF_")):
                env.pop(k, None)
        env["XDG_STATE_HOME"] = str(state_home)
        env["DEW_GUI_LOCK_DIR"] = str(gui_dir)
        env["DEW_E2E_BACKGROUND"] = "0"
        env["PERF_OUT_DIR"] = str(out_dir)
        env["PERF_RESOURCE_GUARD"] = str(guard)
        if extra:
            env.update(extra)
        return env, out_dir

    def run_perf(self, args, env):
        return subprocess.run(["zsh", str(RUN_PERF), *args], env=env, capture_output=True, text=True)

    def cleanup_logged_suites(self, log_path: Path):
        if not log_path.is_file():
            return
        for line in log_path.read_text(encoding="utf-8").splitlines():
            try:
                rec = json.loads(line)
            except Exception:
                continue
            prof = rec.get("profile")
            if not prof:
                continue
            for p in profile_path_variants(prof):
                suite = profile_suite(p)
                subprocess.run(["defaults", "delete", suite], capture_output=True)
                plist = Path.home() / "Library" / "Preferences" / f"{suite}.plist"
                plist.unlink(missing_ok=True)
            shutil.rmtree(prof, ignore_errors=True)

    def assert_defaults_deleted(self, path_str: str):
        for p in profile_path_variants(path_str):
            suite = profile_suite(p)
            rd = subprocess.run(["defaults", "read", suite], capture_output=True, text=True)
            self.assertNotEqual(rd.returncode, 0, f"defaults suite {suite} for {p} was not cleaned up")
            plist = Path.home() / "Library" / "Preferences" / f"{suite}.plist"
            self.assertFalse(plist.exists(), f"defaults plist {plist} was not cleaned up")

    def test_cli_validation(self):
        with tempfile.TemporaryDirectory() as td_str:
            td = Path(td_str)
            env, _ = self.base_env(td)

            # --help
            p = self.run_perf(["--help"], env)
            self.assertEqual(p.returncode, 0)
            self.assertIn("--ab-a", p.stdout)

            # Unknown flag
            self.assertEqual(self.run_perf(["--bogus-flag"], env).returncode, 2)
            # Missing value
            self.assertEqual(self.run_perf(["--ab-a"], env).returncode, 2)
            self.assertEqual(self.run_perf(["--runs"], env).returncode, 2)
            # A/B flag without --ab-a
            p = self.run_perf(["--ab-order", "ba"], env)
            self.assertEqual(p.returncode, 2)
            self.assertIn("--ab-a", p.stderr)
            # A/B + --realworld rejected
            p = self.run_perf(["--ab-a", "main", "--realworld"], env)
            self.assertEqual(p.returncode, 2)
            self.assertIn("realworld", p.stderr)
            # Invalid order
            p = self.run_perf(["--ab-a", "main", "--ab-order", "zz"], env)
            self.assertEqual(p.returncode, 2)
            # Invalid main cfg
            p = self.run_perf(["--ab-a", "main", "--ab-main-cfg", "bogus"], env)
            self.assertEqual(p.returncode, 2)
            # Invalid names (duplicate, single, path traversal)
            for bad in ("same same", "onlyone", "../a b"):
                p = self.run_perf(["--ab-a", "main", "--ab-names", bad], env)
                self.assertEqual(p.returncode, 2, bad)
            # Invalid runs
            self.assertEqual(self.run_perf(["--runs", "0"], env).returncode, 2)
            # --functional without --realworld rejected (both plain and under background mode)
            p = self.run_perf(["--functional"], env)
            self.assertEqual(p.returncode, 2)
            self.assertIn("--realworld", p.stderr)
            p = self.run_perf(["--ab-a", "main", "--functional"], env)
            self.assertEqual(p.returncode, 2)
            self.assertIn("--realworld", p.stderr)
            bg_marker = td / "state" / "dew-gui" / ".e2e-background"
            bg_marker.write_text("1\n", encoding="utf-8")
            env_bg = env.copy()
            env_bg.pop("DEW_E2E_BACKGROUND", None)
            p = self.run_perf(["--functional"], env_bg)
            self.assertEqual(p.returncode, 2)
            self.assertIn("--realworld", p.stderr)
            p = self.run_perf(["--runs", "1"], env_bg)
            self.assertEqual(p.returncode, 3)
            bg_marker.unlink()

            # --ab-a main requires DEW_BASELINE_DIR (and fails fast before building even without --app)
            p = self.run_perf(["--ab-a", "main", "--runs", "1"], env)
            self.assertEqual(p.returncode, 2)
            self.assertIn("DEW_BASELINE_DIR", p.stderr)

            # Missing baseline under DEW_BASELINE_DIR fails fast before building
            fake_app = make_fake_app(td / "Dew.app", marker="pr")
            env_empty_base, _ = self.base_env(td, extra={"DEW_BASELINE_DIR": str(td / "empty-baseline")})
            p = self.run_perf(["--ab-a", "main", "--app", str(fake_app), "--runs", "1"], env_empty_base)
            self.assertEqual(p.returncode, 2)
            self.assertIn("no shared", p.stderr)

            # --debug wins over DEW_OPT_MODE=perf when picking default --ab-main-cfg
            env_dbg, _ = self.base_env(td, extra={
                "DEW_BASELINE_DIR": str(td / "empty-baseline"),
                "DEW_OPT_MODE": "perf",
            })
            p = self.run_perf(["--ab-a", "main", "--app", str(fake_app), "--debug", "--runs", "1"], env_dbg)
            self.assertEqual(p.returncode, 2)
            self.assertIn("no shared debug main build", p.stderr)

    def test_single_app_seed_once_clone_defaults_and_cleanup(self):
        with tempfile.TemporaryDirectory() as td_str:
            td = Path(td_str)
            bin_dir = td / "bin"
            bin_dir.mkdir()
            log_path = td / "launches.jsonl"
            app = make_fake_app(td / "Dew.app", marker="single")
            make_fake_open(bin_dir, log_path, metric_by_marker={"single": 150.0})

            env, out_dir = self.base_env(td, extra={"PATH": f"{bin_dir}:{os.environ['PATH']}"})
            try:
                proc = self.run_perf(["--app", str(app), "--runs", "3", "--only", "launch*"], env)
                self.assertEqual(proc.returncode, 0, f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}")

                launches = [json.loads(line) for line in log_path.read_text(encoding="utf-8").splitlines()]
                self.assertEqual([l["spec"] for l in launches], ["perf-seed", "perf/launch*", "perf/launch*", "perf/launch*"])

                seed = launches[0]
                measured = launches[1:]
                self.assertTrue(seed["reset"])
                seen_profiles = {seed["profile"]}
                for m in measured:
                    self.assertFalse(m["reset"])
                    self.assertNotIn(m["profile"], seen_profiles)
                    seen_profiles.add(m["profile"])
                    # Cloned DB & UserDefaults arrived cleanly; old engine logs & prior-run mutations absent.
                    self.assertTrue(m["has_db"])
                    self.assertEqual(m["db_content"], "seeded-by-single")
                    self.assertEqual(m["defaults_marker"], "single")
                    self.assertFalse(m["had_engine_log"])
                    self.assertFalse(m["had_chromium_log"])
                    self.assertFalse(m["had_mutation_leak"])

                # Every profile dir and defaults suite (template + all 3 runs) is cleaned up.
                for p_str in seen_profiles:
                    self.assertFalse(Path(p_str).exists(), f"profile dir leaked: {p_str}")
                    self.assert_defaults_deleted(p_str)

                # Backward-compatible single-app outputs.
                self.assertTrue((out_dir / "latest.json").is_file())
                self.assertTrue((out_dir / "latest.md").is_file())
                latest = json.loads((out_dir / "latest.json").read_text(encoding="utf-8"))
                self.assertEqual(latest["schema"], 1)
                self.assertEqual(len(latest["runs"]), 3)
                self.assertEqual(latest["metrics"]["launch.open_to_firstPageDisplayed"]["median"], 160)
            finally:
                self.cleanup_logged_suites(log_path)

    def test_seed_failure_cleans_up_template_and_skips_measured(self):
        with tempfile.TemporaryDirectory() as td_str:
            td = Path(td_str)
            bin_dir = td / "bin"
            bin_dir.mkdir()
            log_path = td / "launches.jsonl"
            app = make_fake_app(td / "Dew.app", marker="failseed")
            make_fake_open(bin_dir, log_path, fail_spec="perf-seed")

            env, out_dir = self.base_env(td, extra={"PATH": f"{bin_dir}:{os.environ['PATH']}"})
            try:
                proc = self.run_perf(["--app", str(app), "--runs", "2", "--only", "launch*"], env)
                self.assertEqual(proc.returncode, 4, f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}")

                launches = [json.loads(line) for line in log_path.read_text(encoding="utf-8").splitlines()]
                self.assertEqual([l["spec"] for l in launches], ["perf-seed"])
                self.assertFalse(Path(launches[0]["profile"]).exists())
                self.assert_defaults_deleted(launches[0]["profile"])

                # In A/B mode, seed failure must also remove any stale summary.json / summary.md.
                (out_dir / "summary.json").write_text('{"stale": true}\n', encoding="utf-8")
                (out_dir / "summary.md").write_text("stale\n", encoding="utf-8")
                app_b = make_fake_app(td / "DewB.app", marker="failseed-b")
                proc_ab = self.run_perf(["--ab-a", str(app), "--ab-b", str(app_b), "--runs", "1"], env)
                self.assertEqual(proc_ab.returncode, 4, f"stdout:\n{proc_ab.stdout}\nstderr:\n{proc_ab.stderr}")
                self.assertFalse((out_dir / "summary.json").exists())
                self.assertFalse((out_dir / "summary.md").exists())
            finally:
                self.cleanup_logged_suites(log_path)

    def test_ab_compile_mode_guard_and_override(self):
        with tempfile.TemporaryDirectory() as td_str:
            td = Path(td_str)
            bin_dir = td / "bin"
            bin_dir.mkdir()
            log_path = td / "launches.jsonl"
            make_fake_open(bin_dir, log_path)

            baseline = td / "baseline"
            rel_cur = baseline / "release" / "current"
            make_fake_app(rel_cur / "Dew.app", marker="main-wmo")
            (rel_cur / "commit").write_text("aaaa1111 bbbb2222\n", encoding="utf-8")
            (rel_cur / "mode").write_text("wmo\n", encoding="utf-8")

            pr_app = make_fake_app(td / "pr-build" / "Dew.app", marker="pr-perf")

            env, _ = self.base_env(td, extra={
                "PATH": f"{bin_dir}:{os.environ['PATH']}",
                "DEW_BASELINE_DIR": str(baseline),
                "DEW_APP": str(pr_app),
                "DEW_OPT_MODE": "perf",
            })
            try:
                # Mismatch: --ab-main-cfg release (wmo) vs DEW_OPT_MODE=perf -> refused with exit 2, 0 launches.
                proc = self.run_perf(["--ab-a", "main", "--app", str(pr_app), "--ab-main-cfg", "release", "--runs", "1"], env)
                self.assertEqual(proc.returncode, 2, proc.stderr)
                self.assertIn("compile mode", proc.stderr)
                self.assertFalse(log_path.exists())

                # Override with --ab-mixed-ok -> runs and succeeds.
                proc_ok = self.run_perf([
                    "--ab-a", "main", "--app", str(pr_app), "--ab-main-cfg", "release",
                    "--ab-mixed-ok", "--runs", "1", "--only", "launch*",
                ], env)
                self.assertEqual(proc_ok.returncode, 0, f"stdout:\n{proc_ok.stdout}\nstderr:\n{proc_ok.stderr}")
                self.assertIn("WARNING: main is built wmo and pr is built perf", proc_ok.stdout)
            finally:
                self.cleanup_logged_suites(log_path)

    def test_ab_main_vs_pr_alternating_ab_order_and_outputs(self):
        with tempfile.TemporaryDirectory() as td_str:
            td = Path(td_str)
            bin_dir = td / "bin"
            bin_dir.mkdir()
            log_path = td / "launches.jsonl"
            make_fake_open(bin_dir, log_path, metric_by_marker={"main": 200.0, "pr": 180.0})

            baseline = td / "baseline"
            perf_cur = baseline / "release-perf" / "current"
            make_fake_app(perf_cur / "Dew.app", marker="main")
            (perf_cur / "commit").write_text("pub123456789 priv987654321\n", encoding="utf-8")
            (perf_cur / "mode").write_text("perf\n", encoding="utf-8")

            pr_app = make_fake_app(td / "pr-build" / "Dew.app", marker="pr")

            env, out_dir = self.base_env(td, extra={
                "PATH": f"{bin_dir}:{os.environ['PATH']}",
                "DEW_BASELINE_DIR": str(baseline),
                "DEW_APP": str(pr_app),
                "DEW_OPT_MODE": "perf",
            })
            try:
                # Auto-selects release-perf when DEW_OPT_MODE=perf!
                proc = self.run_perf(["--ab-a", "main", "--app", str(pr_app), "--runs", "2", "--only", "launch*"], env)
                self.assertEqual(proc.returncode, 0, f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}")

                launches = [json.loads(line) for line in log_path.read_text(encoding="utf-8").splitlines()]
                seq = [(l["marker"], l["spec"], Path(l["out"]).name) for l in launches]
                self.assertEqual(seq, [
                    ("main", "perf-seed", "main-seed"),
                    ("pr", "perf-seed", "pr-seed"),
                    ("main", "perf/launch*", "main-run1"),
                    ("pr", "perf/launch*", "pr-run1"),
                    ("main", "perf/launch*", "main-run2"),
                    ("pr", "perf/launch*", "pr-run2"),
                ])

                # Each measured run received its own arm's cloned DB & defaults suite, with zero cross-contamination.
                for l in launches[2:]:
                    self.assertEqual(l["db_content"], f"seeded-by-{l['marker']}")
                    self.assertEqual(l["defaults_marker"], l["marker"])
                    self.assertFalse(l["had_mutation_leak"])

                # Every profile dir & defaults suite cleaned up.
                for l in launches:
                    self.assertFalse(Path(l["profile"]).exists())
                    self.assert_defaults_deleted(l["profile"])

                # Artifacts: summary.md, summary.json, apps.txt, timestamped ab-*.{json,md,runs} without .apps.
                self.assertTrue((out_dir / "summary.md").is_file())
                self.assertTrue((out_dir / "summary.json").is_file())
                self.assertTrue((out_dir / "apps.txt").is_file())
                apps_txt = (out_dir / "apps.txt").read_text(encoding="utf-8")
                self.assertIn("shared release-perf main build: pub123456789 priv987654321", apps_txt)
                self.assertIn("main compile mode: perf", apps_txt)
                self.assertIn("pr compile mode: perf", apps_txt)
                self.assertIn("order: main pr, 2 round(s)", apps_txt)

                summary = json.loads((out_dir / "summary.json").read_text(encoding="utf-8"))
                self.assertEqual(summary["mode"], "ab")
                self.assertEqual(summary["order"], "ab")
                self.assertEqual(summary["arms"]["main"]["compileMode"], "perf")
                self.assertEqual(summary["arms"]["pr"]["compileMode"], "perf")
                fcp = summary["metrics"]["launch.open_to_firstPageDisplayed"]["stats"]["value"]
                self.assertEqual(fcp["a"]["median"], 205)  # (200 + 210) / 2
                self.assertEqual(fcp["b"]["median"], 185)  # (180 + 190) / 2
                self.assertEqual(fcp["deltaAbs"], -20)

                runs_dirs = list(out_dir.glob("ab-*.runs"))
                self.assertEqual(len(runs_dirs), 1)
                self.assertFalse((runs_dirs[0] / ".apps").exists(), "cloned main.app must not be archived into .runs")
                # Single-app latest.json is untouched in A/B mode.
                self.assertFalse((out_dir / "latest.json").exists())
            finally:
                self.cleanup_logged_suites(log_path)

    def test_ab_ba_order_and_env_vars(self):
        with tempfile.TemporaryDirectory() as td_str:
            td = Path(td_str)
            bin_dir = td / "bin"
            bin_dir.mkdir()
            log_path = td / "launches.jsonl"
            make_fake_open(bin_dir, log_path, metric_by_marker={"alpha": 100.0, "beta": 110.0})

            app_a = make_fake_app(td / "a" / "Dew.app", marker="alpha", opt_mode="wmo")
            app_b = make_fake_app(td / "b" / "Dew.app", marker="beta", opt_mode="wmo")

            env, out_dir = self.base_env(td, extra={
                "PATH": f"{bin_dir}:{os.environ['PATH']}",
                "AB_A": str(app_a),
                "AB_B": str(app_b),
                "AB_NAMES": "base cand",
                "AB_ORDER": "ba",
                "AB_RUNS": "2",
            })
            try:
                proc = self.run_perf(["--only", "launch*"], env)
                self.assertEqual(proc.returncode, 0, f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}")

                launches = [json.loads(line) for line in log_path.read_text(encoding="utf-8").splitlines()]
                seq = [(l["marker"], l["spec"], Path(l["out"]).name) for l in launches]
                self.assertEqual(seq, [
                    ("beta", "perf-seed", "cand-seed"),
                    ("alpha", "perf-seed", "base-seed"),
                    ("beta", "perf/launch*", "cand-run1"),
                    ("alpha", "perf/launch*", "base-run1"),
                    ("beta", "perf/launch*", "cand-run2"),
                    ("alpha", "perf/launch*", "base-run2"),
                ])
                summary = json.loads((out_dir / "summary.json").read_text(encoding="utf-8"))
                self.assertEqual(summary["order"], "ba")
                self.assertEqual(summary["armNames"], ["base", "cand"])
                self.assertEqual(summary["arms"]["base"]["compileMode"], "wmo")
                self.assertEqual(summary["arms"]["cand"]["compileMode"], "wmo")
            finally:
                self.cleanup_logged_suites(log_path)


if __name__ == "__main__":
    unittest.main()
