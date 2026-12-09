"""Tests for scripts/generate-acknowledgements.py: the Rust crate list must be for the Convex Swift that SwiftPM resolved,
its version and the commit its tag named when the list was made.

Run: python3 -m unittest discover -s scripts/tests
"""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest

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


if __name__ == "__main__":
    unittest.main()
