#!/usr/bin/env python3
"""ReleaseE2E is Release with the test harness compiled in, and nothing else (project.yml, `configs:`).

The optimized test runs (perf, `run-e2e.sh --release`, the release image's self-test) build ReleaseE2E; what ships is
Release, without the harness. This compares the two configurations' resolved build settings for every target of the
generated project and fails on any difference but the harness's own: the `DEW_E2E` compilation condition (and
DEW_E2E_CONDITION, which holds it), Release's `EXCLUDED_SOURCE_FILE_NAMES` leaving out Sources/DewApp/Testing, and
Release's strip (`DEPLOYMENT_POSTPROCESSING`, after the link: the code is the same; ReleaseE2E keeps its symbols). A
path that names the configuration (`…/Build/Products/ReleaseE2E/…`) counts as the same. It also fails when any Release
target compiles with `DEW_E2E` or `DEW_HARNESS_IN_RELEASE`, when ReleaseE2E's Dew or DewCore compiles without
`DEW_E2E`, when Release's Dew doesn't leave out both levels of Testing/ or isn't stripped, or when ReleaseE2E's leaves
any out. `make test`
runs it when project.yml or Config/ changed, and in every full run.

    python3 scripts/check-release-e2e.py [--project Dew.xcodeproj]     (make check-configs; the project must be generated)

Exits 0 when they match, 1 with each difference on its own line, 2 when xcodebuild couldn't say.
"""
import argparse
from pathlib import Path
import re
import subprocess
import sys

SHIPPED, TESTED = "Release", "ReleaseE2E"
CONDITION = "DEW_E2E"
# Settings ReleaseE2E may have that Release doesn't, or with another value.
HARNESS_SETTINGS = {"DEW_E2E_CONDITION"}
CONDITION_SETTINGS = {"SWIFT_ACTIVE_COMPILATION_CONDITIONS"}
# The targets whose code the harness lives in: ReleaseE2E must compile them with the condition. No target of Release may.
HARNESS_TARGETS = {"Dew", "DewCore"}
# Release's Dew leaves out the harness's sources, both folder levels (Xcode's `*` stops at `/`); ReleaseE2E none of them.
EXCLUDES = "EXCLUDED_SOURCE_FILE_NAMES"
HARNESS_EXCLUDES = {"*/Sources/DewApp/Testing/*", "*/Sources/DewApp/Testing/*/*"}
# Release strips its binaries (their dSYMs are kept); ReleaseE2E doesn't, for the perf tools. After the link, so the
# code is the same.
STRIP = "DEPLOYMENT_POSTPROCESSING"
STRIP_PRODUCT = "STRIP_INSTALLED_PRODUCT"  # both: with it off, DEPLOYMENT_POSTPROCESSING strips nothing
# PR 2's stopgap: it kept the harness's switches read in Release. Never in what ships again.
STOPGAP = "DEW_HARNESS_IN_RELEASE"


def parse(text):
    """`xcodebuild -showBuildSettings -alltargets` output → {target: {setting: value}}."""
    targets, current = {}, None
    for line in text.splitlines():
        header = re.match(r"Build settings for action \w+ and target (.+):$", line.strip())
        if header:
            current = targets.setdefault(header[1], {})
            continue
        setting = re.match(r"\s+(\w+) = (.*)$", line)
        if setting and current is not None:
            current[setting[1]] = setting[2].strip()
    return targets


def conditions(target_settings):
    return set().union(*(target_settings.get(key, "").split() for key in CONDITION_SETTINGS))


def differences(shipped, tested):
    """What ReleaseE2E's settings change beyond the harness, as readable lines (none: the two are twins)."""
    found = []
    # The harness's own condition: never in what ships, always in the tested app's code.
    for target in sorted(shipped):
        if CONDITION in conditions(shipped[target]):
            found.append(f"{target}: {SHIPPED} compiles with {CONDITION} (the test harness would ship)")
        if STOPGAP in conditions(shipped[target]):
            found.append(f"{target}: {SHIPPED} compiles with {STOPGAP} (the harness's switches would be read in what ships)")
    for target in sorted(HARNESS_TARGETS & set(tested)):
        if CONDITION not in conditions(tested[target]):
            found.append(f"{target}: {TESTED} compiles without {CONDITION} (it wouldn't be what the tests need)")
    if "Dew" in shipped and not HARNESS_EXCLUDES <= set(shipped["Dew"].get(EXCLUDES, "").split()):
        found.append(f"Dew: {SHIPPED} doesn't leave out the harness's sources ({EXCLUDES} needs "
                     f"{' '.join(sorted(HARNESS_EXCLUDES))}): the test harness would ship")
    if "Dew" in shipped and (shipped["Dew"].get(STRIP) != "YES" or shipped["Dew"].get(STRIP_PRODUCT) != "YES"):
        found.append(f"Dew: {SHIPPED} isn't stripped ({STRIP} and {STRIP_PRODUCT} = YES): its symbols would ship")
    if "Dew" in tested and tested["Dew"].get(STRIP) == "YES":
        found.append(f"Dew: {TESTED} is stripped: the perf tools (Instruments, sample, hang samples) need its symbols")
    if "Dew" in tested and HARNESS_EXCLUDES & set(tested["Dew"].get(EXCLUDES, "").split()):
        found.append(f"Dew: {TESTED} leaves out the harness's sources (it wouldn't be what the tests need)")
    for target in sorted(set(shipped) | set(tested)):
        if target not in tested or target not in shipped:
            found.append(f"{target}: only in {SHIPPED if target in shipped else TESTED}")
            continue
        # A value that names the configuration (a products or intermediates folder) is the same value.
        a = shipped[target]
        b = {k: v.replace(TESTED, SHIPPED) for k, v in tested[target].items()}
        for key in sorted(set(a) | set(b)):
            if key in HARNESS_SETTINGS:
                continue
            if key == STRIP and a.get(key) == "YES" and b.get(key, "NO") in ("", "NO"):
                continue  # Release stripped, ReleaseE2E not: checked above
            if key == EXCLUDES:
                # Release's harness patterns are checked above; anything else left out must match.
                if set(a.get(key, "").split()) - HARNESS_EXCLUDES != set(b.get(key, "").split()) - HARNESS_EXCLUDES:
                    found.append(f"{target}: {key} is {a.get(key, '')!r} in {SHIPPED}, {b.get(key, '')!r} in {TESTED}")
                continue
            if key in CONDITION_SETTINGS:
                extra = set(b.get(key, "").split()) - set(a.get(key, "").split())
                missing = set(a.get(key, "").split()) - set(b.get(key, "").split())
                if missing or extra - {CONDITION}:
                    found.append(f"{target}: {key} is {a.get(key, '')!r} in {SHIPPED}, {b.get(key, '')!r} in {TESTED}")
                continue
            if a.get(key) != b.get(key):
                where = (f"only in {SHIPPED}" if key not in b else f"only in {TESTED}" if key not in a
                         else f"{a[key]!r} in {SHIPPED}, {b[key]!r} in {TESTED}")
                found.append(f"{target}: {key} {where}")
    return found


def settings(project, configuration):
    # Everything xcodebuild writes stays in the checkout's git-ignored build/, not in a folder of
    # ~/Library/Developer/Xcode/DerivedData per checkout path that nothing removes (about 0.9 GB of packages each).
    # -derivedDataPath needs -scheme, which -alltargets has none of, so: the packages go where `make build` resolves
    # them (reused when it has), and the logs xcodebuild still keeps go to a folder of their own (the user default
    # IDECustomDerivedDataLocation, as an argument). Neither changes a setting: -alltargets builds in build/ itself.
    build = Path(project).resolve().parent / "build"
    out = subprocess.run(["xcodebuild", "-project", project, "-alltargets", "-configuration", configuration,
                          "-clonedSourcePackagesDirPath", str(build / "DerivedData" / "SourcePackages"),
                          f"-IDECustomDerivedDataLocation={build / 'DerivedData-settings'}", "-showBuildSettings"],
                         text=True, capture_output=True)
    if out.returncode != 0:
        sys.exit(f"check-release-e2e: xcodebuild -showBuildSettings ({configuration}) failed: {out.stderr.strip()[-600:]}")
    found = parse(out.stdout)
    if not found:
        sys.exit(f"check-release-e2e: xcodebuild listed no targets for {configuration}")
    return found


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--project", default="Dew.xcodeproj")
    args = parser.parse_args(argv)
    try:
        found = differences(settings(args.project, SHIPPED), settings(args.project, TESTED))
    except SystemExit as error:
        print(error, file=sys.stderr)
        return 2
    if found:
        print(f"{TESTED} differs from {SHIPPED} beyond the test harness:", *found, sep="\n  ", file=sys.stderr)
        return 1
    print(f"check-release-e2e: {TESTED} is {SHIPPED} plus {CONDITION} and the harness's sources, unstripped")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
