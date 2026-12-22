#!/usr/bin/env python3
"""Merge E2E shard outputs into one combined results.json and summary.md.

Python 3.9 compatible (macOS /usr/bin/python3).

Usage:
  python3 scripts/merge-e2e-shards.py \\
    --requested SPEC \\
    --out-json DEST/results.json \\
    --out-md DEST/summary.md \\
    [--wall-ms MS] [--quiet] \\
    LABEL:EXIT_CODE:DIR [LABEL:EXIT_CODE:DIR ...]

Exit codes mirror scripts/run-e2e.sh:
  0 pass · 1 test failure/error/crash/duplicate · 2 usage/no-match · 3 only env-blocked · 4 crash/timeout/incomplete · 75 GUI lock/paused
"""
import argparse
import datetime
import json
import math
import os
from pathlib import Path
import sys
from typing import Any, Dict, List, Optional, Tuple


TOP_SLEEP_OFFENDERS_LIMIT = 20


SYNTHETIC_TAGS = frozenset(["external", "crash", "ghost-key", "cleanup"])
STATUS_ICON = {
    "passed": "PASS",
    "failed": "FAIL",
    "skipped": "SKIP",
    "env-blocked": "ENV ",
    "error": "ERR ",
}


def find_results_files(shard_dir: Path) -> List[Path]:
    """Return sorted results.json paths inside a shard artifact directory."""
    if not shard_dir.is_dir():
        return []
    found: List[Path] = []
    direct = shard_dir / "results.json"
    if direct.is_file():
        found.append(direct)
    for child in sorted(shard_dir.iterdir()):
        if child.is_dir():
            candidate = child / "results.json"
            if candidate.is_file():
                found.append(candidate)
    return found


def load_shard(label: str, exit_code: int, shard_dir: Path) -> Dict[str, Any]:
    """Read one shard's results.json files, external-results.json assertions, and external crash files."""
    files = find_results_files(shard_dir)
    tests: List[Dict[str, Any]] = []
    crash_reports: List[str] = []
    duration_ms = 0.0
    complete = bool(files)
    environments: List[Dict[str, Any]] = []
    started_at: Optional[str] = None
    finished_at: Optional[str] = None
    launch: Dict[str, float] = {}

    for results_file in files:
        try:
            data = json.loads(results_file.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            complete = False
            continue
        if not isinstance(data, dict):
            complete = False
            continue
        if not data.get("complete", False):
            complete = False
        duration_ms += float(data.get("durationMs") or 0.0)
        if isinstance(data.get("environment"), dict):
            environments.append(data["environment"])
        if data.get("startedAt") and (started_at is None or str(data["startedAt"]) < started_at):
            started_at = str(data["startedAt"])
        if data.get("finishedAt") and (finished_at is None or str(data["finishedAt"]) > finished_at):
            finished_at = str(data["finishedAt"])
        if not launch and isinstance(data.get("launch"), dict):
            launch = data["launch"]

        run_tests = data.get("tests") or []
        if isinstance(run_tests, list):
            tests.extend(run_tests)
        run_crashes = data.get("crashReports") or []
        if isinstance(run_crashes, list):
            crash_reports.extend(str(c) for c in run_crashes)

        ext_file = results_file.parent / "external-results.json"
        if ext_file.is_file():
            try:
                ext_data = json.loads(ext_file.read_text(encoding="utf-8"))
                ext_tests = ext_data.get("tests") or []
                if isinstance(ext_tests, list):
                    tests.extend(ext_tests)
            except (OSError, ValueError):
                complete = False

        ext_crash_dir = results_file.parent / "crash-external"
        if ext_crash_dir.is_dir():
            for crash_file in sorted(ext_crash_dir.iterdir()):
                if crash_file.is_file():
                    name = crash_file.name
                    if name not in crash_reports:
                        crash_reports.append(name)

    counts: Dict[str, int] = {}
    for t in tests:
        st = str(t.get("status", "error"))
        counts[st] = counts.get(st, 0) + 1

    return {
        "label": label,
        "dir": str(shard_dir),
        "exitCode": exit_code,
        "resultsFound": len(files),
        "complete": complete,
        "durationMs": round(duration_ms, 1),
        "tests": tests,
        "testCount": len(tests),
        "counts": counts,
        "crashReports": crash_reports,
        "environment": environments[0] if environments else None,
        "startedAt": started_at,
        "finishedAt": finished_at,
        "launch": launch,
    }


def is_synthetic_test(test: Dict[str, Any]) -> bool:
    tags = test.get("tags") or []
    return any(tag in SYNTHETIC_TAGS for tag in tags)


def _finite_number(value: Any) -> Optional[float]:
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    fval = float(value)
    return fval if math.isfinite(fval) else None


def _sleep_stats(tests: List[Dict[str, Any]]) -> Tuple[bool, float, int, float, List[Dict[str, Any]]]:
    """Summarize per-test fixedSleepMs/fixedSleepCount telemetry across merged tests."""
    has_telemetry = False
    total_sleep_ms = 0.0
    total_sleep_calls = 0
    total_test_ms = 0.0
    offenders: List[Dict[str, Any]] = []

    for t in tests:
        dur = _finite_number(t.get("durationMs"))
        test_ms = dur if dur is not None and dur > 0 else 0.0
        total_test_ms += test_ms

        sleep_ms_raw = _finite_number(t.get("fixedSleepMs"))
        sleep_calls_raw = _finite_number(t.get("fixedSleepCount"))
        if sleep_ms_raw is not None:
            has_telemetry = True
            sleep_ms = sleep_ms_raw if sleep_ms_raw > 0 else 0.0
            sleep_calls = int(round(sleep_calls_raw)) if sleep_calls_raw is not None and sleep_calls_raw > 0 else 0
            total_sleep_ms += sleep_ms
            total_sleep_calls += sleep_calls
            if sleep_ms > 0:
                offenders.append(
                    {
                        "name": "%s/%s" % (t.get("suite", ""), t.get("name", "")),
                        "sleepMs": sleep_ms,
                        "calls": sleep_calls,
                        "testMs": test_ms,
                    }
                )

    offenders.sort(key=lambda item: (-item["sleepMs"], item["name"]))
    return has_telemetry, total_sleep_ms, total_sleep_calls, total_test_ms, offenders


def _pct(part: float, whole: float) -> str:
    return "%.1f%%" % ((part / whole) * 100.0) if whole > 0 else "0.0%"


def aggregate_exit_code(
    shards: List[Dict[str, Any]],
    counts: Dict[str, int],
    crash_reports: List[str],
    duplicate_tests: List[str],
) -> int:
    """Combine shard exit codes and result states using scripts/run-e2e.sh precedence."""
    codes = [int(s["exitCode"]) for s in shards]
    if 75 in codes:
        return 75
    if 2 in codes:
        return 2
    if 4 in codes:
        return 4
    if any(s["resultsFound"] == 0 or not s["complete"] for s in shards):
        return 4
    if (
        1 in codes
        or counts.get("failed", 0) > 0
        or counts.get("error", 0) > 0
        or bool(crash_reports)
        or bool(duplicate_tests)
    ):
        return 1
    if 3 in codes or counts.get("env-blocked", 0) > 0:
        return 3
    for code in codes:
        if code != 0:
            return code
    return 0


def merge_shards(
    requested: str,
    entries: List[Tuple[str, int, Path]],
    wall_ms: Optional[float] = None,
) -> Tuple[Dict[str, Any], str, str, int]:
    """Merge shard outputs and return (merged_json_dict, markdown_text, stdout_text, exit_code)."""
    loaded = [load_shard(label, rc, path) for label, rc, path in entries]

    all_tests: List[Dict[str, Any]] = []
    all_crashes: List[str] = []
    seen_regular: Dict[str, str] = {}
    duplicate_tests: List[str] = []
    counts: Dict[str, int] = {}

    for shard in loaded:
        for test in shard["tests"]:
            all_tests.append(test)
            st = str(test.get("status", "error"))
            counts[st] = counts.get(st, 0) + 1
            if not is_synthetic_test(test):
                test_id = "%s/%s" % (test.get("suite", ""), test.get("name", ""))
                if test_id in seen_regular:
                    duplicate_tests.append(
                        "%s (%s and %s)" % (test_id, seen_regular[test_id], shard["label"])
                    )
                else:
                    seen_regular[test_id] = shard["label"]
        for crash in shard["crashReports"]:
            if crash not in all_crashes:
                all_crashes.append(crash)

    summary_counts = dict(counts)
    summary_counts["total"] = len(all_tests)

    final_rc = aggregate_exit_code(loaded, counts, all_crashes, duplicate_tests)
    all_complete = bool(loaded) and all(s["complete"] and s["resultsFound"] > 0 for s in loaded)

    # Balance & speedup stats across parallel shards (excluding serial foreground pass if present).
    parallel_shards = [s for s in loaded if s["label"].startswith("shard-")] or loaded
    shard_durs = [float(s["durationMs"]) for s in parallel_shards]
    sum_shard_ms = sum(shard_durs)
    max_shard_ms = max(shard_durs) if shard_durs else 0.0
    mean_shard_ms = (sum_shard_ms / len(shard_durs)) if shard_durs else 0.0
    balance_ratio = (max_shard_ms / mean_shard_ms) if mean_shard_ms > 0 else 1.0
    effective_wall_ms = float(wall_ms) if wall_ms is not None else max_shard_ms
    speedup = (sum_shard_ms / effective_wall_ms) if effective_wall_ms > 0 and sum_shard_ms > 0 else 0.0

    started_vals = [s["startedAt"] for s in loaded if s["startedAt"]]
    finished_vals = [s["finishedAt"] for s in loaded if s["finishedAt"]]
    now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    env = next((s["environment"] for s in loaded if s["environment"] is not None), None) or {
        "appVersion": "?",
        "engine": "?",
        "engineIsMock": False,
        "macOS": "?",
        "arguments": [],
        "pid": 0,
        "inProcessGPU": False,
        "hardware": "?",
    }
    launch = next((s["launch"] for s in loaded if s["launch"]), {})

    shard_summaries = [
        {
            "label": s["label"],
            "dir": s["dir"],
            "exitCode": s["exitCode"],
            "complete": s["complete"],
            "resultsFound": s["resultsFound"],
            "tests": s["testCount"],
            "counts": s["counts"],
            "durationMs": s["durationMs"],
            "crashReports": s["crashReports"],
        }
        for s in loaded
    ]

    has_sleep_telemetry, total_sleep_ms, total_sleep_calls, total_test_ms, sleep_offenders = _sleep_stats(all_tests)

    merged: Dict[str, Any] = {
        "schema": 1,
        "requested": requested,
        "startedAt": min(started_vals) if started_vals else now_iso,
        "finishedAt": max(finished_vals) if finished_vals else now_iso,
        "durationMs": round(effective_wall_ms, 1),
        "wallClockMs": round(effective_wall_ms, 1),
        "sumShardDurationMs": round(sum_shard_ms, 1),
        "balanceRatio": round(balance_ratio, 3),
        "speedup": round(speedup, 2),
        "environment": env,
        "tests": all_tests,
        "crashReports": all_crashes,
        "launch": launch,
        "summary": summary_counts,
        "exitCode": final_rc,
        "complete": all_complete,
        "shards": shard_summaries,
        "duplicateTests": duplicate_tests,
    }
    if has_sleep_telemetry:
        merged["fixedSleepMs"] = round(total_sleep_ms, 1)
        merged["fixedSleepCount"] = total_sleep_calls

    count_str = ", ".join("%d %s" % (v, k) for k, v in counts.items()) or "0 tests"

    # Console summary.
    out_lines: List[str] = [
        "# %s (sharded: %d part(s)) — %s — exit %d"
        % (requested, len(loaded), "complete" if all_complete else "INCOMPLETE", final_rc),
    ]
    for s in loaded:
        sc = ", ".join("%d %s" % (v, k) for k, v in s["counts"].items()) or "0 tests"
        out_lines.append(
            "  %-14s  %4d tests  %7.1fs  exit %-2d  %s%s"
            % (
                s["label"],
                s["testCount"],
                s["durationMs"] / 1000.0,
                s["exitCode"],
                sc,
                "" if s["complete"] and s["resultsFound"] > 0 else "  [INCOMPLETE]",
            )
        )
    non_passing = [t for t in all_tests if t.get("status") != "passed"]
    if non_passing:
        out_lines.append("")
        for t in non_passing:
            st = str(t.get("status", "error"))
            name = "%s/%s" % (t.get("suite", ""), t.get("name", ""))
            reason = str(t.get("reason") or "")[:160]
            out_lines.append("%s  %s  %7dms  %s" % (STATUS_ICON.get(st, st), name, round(float(t.get("durationMs") or 0)), reason))
    out_lines.append("")
    out_lines.append(
        "%d tests: %s | wall %.1fs, sum %.1fs, speedup %.2fx, balance %.2fx"
        % (len(all_tests), count_str, effective_wall_ms / 1000.0, sum_shard_ms / 1000.0, speedup, balance_ratio)
    )
    if sleep_offenders:
        out_lines.append(
            "fixed sleeps: %dms (%s of %dms test time, %d call(s) in %d test(s))"
            % (
                round(total_sleep_ms),
                _pct(total_sleep_ms, total_test_ms),
                round(total_test_ms),
                total_sleep_calls,
                len(sleep_offenders),
            )
        )
    if duplicate_tests:
        out_lines.append("DUPLICATE TESTS ACROSS SHARDS: %s" % "; ".join(duplicate_tests))
    if all_crashes:
        out_lines.append("CRASH REPORTS: %s" % ", ".join(all_crashes))

    # Markdown summary.
    md: List[str] = [
        "# Sharded E2E results — %s" % now_iso,
        "",
        "- **%s**: %d part(s), engine `%s`%s, %s, exit %d"
        % (
            requested,
            len(loaded),
            env.get("engine", "?"),
            " (mock)" if env.get("engineIsMock") else "",
            "complete" if all_complete else "**incomplete**",
            final_rc,
        ),
        "- **Timing**: wall `%.1fs`, sum of shards `%.1fs`, effective speedup `%.2fx`, shard balance `%.2fx` (max/mean)"
        % (effective_wall_ms / 1000.0, sum_shard_ms / 1000.0, speedup, balance_ratio),
        "",
        "## Shards",
        "",
        "| Shard | Tests | Passed | Failed | Skipped | ENV | Error | Duration (s) | Exit | Status |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|---|",
    ]
    for s in loaded:
        c = s["counts"]
        status_label = "complete" if (s["complete"] and s["resultsFound"] > 0) else "**incomplete**"
        md.append(
            "| %s | %d | %d | %d | %d | %d | %d | %.1f | %d | %s |"
            % (
                s["label"],
                s["testCount"],
                c.get("passed", 0),
                c.get("failed", 0),
                c.get("skipped", 0),
                c.get("env-blocked", 0),
                c.get("error", 0),
                s["durationMs"] / 1000.0,
                s["exitCode"],
                status_label,
            )
        )
    md.extend(["", "**%d tests:** %s" % (len(all_tests), count_str), ""])
    if duplicate_tests:
        md.append("**Duplicate tests across shards:** %s" % "; ".join(duplicate_tests))
        md.append("")
    if all_crashes:
        md.append("**Crash reports:** %s" % ", ".join(all_crashes))
        md.append("")
    md.extend(["| Status | Test | ms | Notes |", "|---|---|---:|---|"])
    for t in all_tests:
        st = str(t.get("status", "error"))
        name = ("%s/%s" % (t.get("suite", ""), t.get("name", ""))).replace("|", "\\|")
        ms = round(float(t.get("durationMs") or 0))
        reason = str(t.get("reason") or "").replace("|", "\\|").replace("\n", " ")[:200]
        md.append("| %s | %s | %d | %s |" % (STATUS_ICON.get(st, st), name, ms, reason))

    if sleep_offenders:
        shown = sleep_offenders[:TOP_SLEEP_OFFENDERS_LIMIT]
        cap_note = " Showing top %d." % len(shown) if len(sleep_offenders) > len(shown) else ""
        md.extend(
            [
                "",
                "## Fixed sleeps",
                "",
                "Total fixed sleep: **%d ms** across %d call(s) in %d test(s) (%s of %d ms total test time).%s"
                % (
                    round(total_sleep_ms),
                    total_sleep_calls,
                    len(sleep_offenders),
                    _pct(total_sleep_ms, total_test_ms),
                    round(total_test_ms),
                    cap_note,
                ),
                "",
                "| Test | Sleep ms | Calls | Test ms | Share |",
                "|---|---:|---:|---:|---:|",
            ]
        )
        for item in shown:
            escaped_name = item["name"].replace("|", "\\|")
            md.append(
                "| %s | %d | %d | %d | %s |"
                % (
                    escaped_name,
                    round(item["sleepMs"]),
                    item["calls"],
                    round(item["testMs"]),
                    _pct(item["sleepMs"], item["testMs"]),
                )
            )

    return merged, "\n".join(md) + "\n", "\n".join(out_lines) + "\n", final_rc


def parse_entry(raw: str) -> Tuple[str, int, Path]:
    parts = raw.split(":", 2)
    if len(parts) != 3 or not parts[0]:
        raise ValueError("expected LABEL:EXIT_CODE:DIR, got %r" % (raw,))
    return parts[0], int(parts[1]), Path(parts[2])


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="Merge sharded E2E results into one combined report.")
    parser.add_argument("--requested", required=True, help="Requested E2E spec")
    parser.add_argument("--out-json", required=True, help="Path to write combined results.json")
    parser.add_argument("--out-md", required=True, help="Path to write combined summary.md")
    parser.add_argument("--wall-ms", type=float, default=None, help="Measured wall-clock duration in ms")
    parser.add_argument("--quiet", action="store_true", help="Suppress stdout summary")
    parser.add_argument("entries", nargs="+", help="Shard entries as LABEL:EXIT_CODE:DIR")
    args = parser.parse_args(argv)

    try:
        parsed = [parse_entry(e) for e in args.entries]
    except ValueError as err:
        sys.stderr.write("merge-e2e-shards: %s\n" % err)
        return 2

    merged, md_text, out_text, final_rc = merge_shards(args.requested, parsed, wall_ms=args.wall_ms)

    out_json = Path(args.out_json)
    out_md = Path(args.out_md)
    out_json.parent.mkdir(parents=True, exist_ok=True)
    out_md.parent.mkdir(parents=True, exist_ok=True)
    out_json.write_text(json.dumps(merged, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    out_md.write_text(md_text, encoding="utf-8")

    if not args.quiet:
        sys.stdout.write(out_text)
    return final_rc


if __name__ == "__main__":
    sys.exit(main())
