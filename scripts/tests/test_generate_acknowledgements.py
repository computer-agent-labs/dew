"""Tests for scripts/generate-acknowledgements.py: the Rust crate list must be for the Convex Swift that SwiftPM resolved,
its version and the commit its tag named when the list was made; and a bundled part's own notices go in a list already made.

Run: python3 -m unittest discover -s scripts/tests
"""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import zlib

SCRIPT = Path(__file__).resolve().parent.parent / "generate-acknowledgements.py"
spec = importlib.util.spec_from_file_location("dew_acknowledgements", SCRIPT)
gen = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen)

FORK = "https://github.com/computer-agent-labs/convex-swift"
RESOLVED = "1234567890abcdef1234567890abcdef12345678"


class ConvexRevisionTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        checkout = self.root / "SourcePackages" / "checkouts" / "convex-swift"
        checkout.mkdir(parents=True)
        (checkout / "LICENSE").write_text("Apache License\nVersion 2.0\n")
        state = {"object": {"dependencies": [{
            "packageRef": {"identity": "convex-swift", "location": FORK},
            "state": {"checkoutState": {"revision": RESOLVED, "version": "0.8.2-universal.1"}},
            "subpath": "convex-swift"}]}}
        (self.root / "SourcePackages" / "workspace-state.json").write_text(json.dumps(state))

    def acknowledge(self, version, revision):
        crates = self.root / "convex-mobile-rs.json"
        crates.write_text(json.dumps({"convexSwift": version, "convexSwiftRevision": revision, "texts": ["MIT"],
                                      "crates": [{"name": "tokio", "version": "1.48.0", "license": "MIT",
                                                  "homepage": "https://tokio.rs", "texts": [0]}]}))
        texts = gen.Texts()
        entries, versions, revisions = gen.packages(str(self.root / "SourcePackages"), texts)
        return entries, gen.rust(str(crates), versions.get("convex-swift"), revisions.get("convex-swift"), texts)

    def refused(self, version, revision):
        with self.assertRaises(SystemExit) as stop, contextlib.redirect_stderr(io.StringIO()):
            self.acknowledge(version, revision)
        return str(stop.exception.code)

    def test_the_list_for_the_resolved_version_and_commit_is_used(self):
        entries, crates = self.acknowledge("0.8.2-universal.1", RESOLVED)
        self.assertEqual([c["name"] for c in crates], ["tokio"])
        self.assertEqual(entries[0]["note"], "Convex's Swift client, republished with a universal macOS library.")

    def test_a_moved_tag_is_refused(self):
        self.assertIn("its tag has moved", self.refused("0.8.2-universal.1", "0" * 40))

    def test_a_list_without_a_commit_is_refused(self):
        self.assertIn("no commit", self.refused("0.8.2-universal.1", None))

    def test_another_version_is_refused(self):
        self.assertIn("is for Convex Swift 0.8.2,", self.refused("0.8.2", RESOLVED))


class AddedNoticesTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.out, self.notices = Path(tmp.name) / "Acknowledgements.deflate", Path(tmp.name) / "notices.json"
        gen.write({"version": 1, "sections": [
            {"id": "dew", "title": "Dew's components", "entries": [{"name": "Sparkle", "texts": [0]}]},
            {"id": "cef", "title": "CEF", "entries": [{"name": "CEF", "texts": [1]}]}], "texts": ["MIT", "BSD"]}, str(self.out))

    def add(self, *entries):
        self.notices.write_text(json.dumps({"entries": list(entries)}))
        with mock.patch("sys.argv", ["generate", "--add", str(self.notices), "--out", str(self.out)]), \
                contextlib.redirect_stdout(io.StringIO()):
            gen.main()
        return json.loads(zlib.decompress(self.out.read_bytes(), -15))

    def test_a_part_s_notices_join_dew_s_components_once(self):
        part = {"name": "alpha", "version": "1.2.0", "license": "MIT", "texts": ["MIT", "NOTICE of alpha"]}
        for _ in range(2):  # a second build over the same app
            data = self.add(part)
            self.assertEqual(data["sections"][0]["entries"], [
                {"name": "alpha", "version": "1.2.0", "license": "MIT", "texts": [0, 2]}, {"name": "Sparkle", "texts": [0]}])
            self.assertEqual(data["sections"][1]["entries"], [{"name": "CEF", "texts": [1]}])
            self.assertEqual(data["texts"], ["MIT", "BSD", "NOTICE of alpha"])

    def test_one_with_no_notice_is_refused_and_the_list_stays(self):
        before = self.out.read_bytes()
        for texts in ([], ["  \n"]):
            with self.assertRaises(SystemExit) as stop:
                self.add({"name": "alpha", "texts": texts})
            self.assertIn("alpha", str(stop.exception.code))
        self.assertEqual(self.out.read_bytes(), before)


if __name__ == "__main__":
    unittest.main()
