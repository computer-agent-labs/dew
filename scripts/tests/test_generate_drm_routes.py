"""Tests for scripts/generate-drm-routes.py: which rows and rules of the DRM list compile, and the committed table.

Run: python3 -m unittest discover -s scripts/tests
"""
import contextlib
import importlib.util
import io
from pathlib import Path
import unittest

SCRIPT = Path(__file__).resolve().parent.parent / "generate-drm-routes.py"
spec = importlib.util.spec_from_file_location("dew_drm_routes", SCRIPT)
gen = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gen)

PSL = gen.load_psl()
IDP = gen.identity_hosts()


def row(service="S", route="candidate", routable=True, safari=True, rules=None):
    return {"service": service, "route": route, "routable": routable, "safari_supported": safari,
            "rules": rules if rules is not None else [{"host": "example-tv.com", "match": "suffix", "path_prefix": None}]}


def rule(host, match="suffix", prefix=None):
    return {"host": host, "match": match, "path_prefix": prefix}


class RowTests(unittest.TestCase):
    def compile(self, rows):
        return gen.compile_list(rows, PSL, IDP)

    def test_routes_and_flags_pick_the_rows(self):
        rows = [row("cand"), row("rev", route="review"), row("unknown-safari", safari="unknown"),
                row("never", route="never"), row("detect", route="detect-only"), row("notroutable", routable=False),
                row("nosafari", safari=False)]
        kept, kept_rows, dropped_rows, _ = self.compile(rows)
        self.assertEqual(kept_rows, 3)
        self.assertEqual({s for s, _ in dropped_rows}, {"never", "detect", "notroutable", "nosafari"})
        # The three rows share one rule: it's kept once.
        self.assertEqual(len(kept), 1)

    def test_a_row_whose_every_rule_drops_drops(self):
        kept, kept_rows, dropped_rows, dropped_rules = self.compile([row("bad", rules=[rule("co.uk")])])
        self.assertEqual((kept, kept_rows), ([], 0))
        self.assertEqual(dropped_rows, [("bad", "every rule dropped")])
        self.assertEqual(len(dropped_rules), 1)


class RuleTests(unittest.TestCase):
    def problem(self, r):
        return gen.rule_problem(r, PSL, IDP)

    def test_kept(self):
        for r in [rule("netflix.com"), rule("open.spotify.com"), rule("music.amazon.com"), rule("tv.apple.com"),
                  rule("amazon.com", prefix="/gp/video/"), rule("itv.com", prefix="/watch/"), rule("example.com", "exact")]:
            self.assertIsNone(self.problem(r), r)

    def test_rejected(self):
        cases = {
            "public suffix": rule("co.uk"),
            "private public suffix": rule("github.io"),
            "IPv4": rule("127.0.0.1"),
            "IPv6": rule("[::1]"),
            "wildcard": rule("*.netflix.com"),
            "port": rule("netflix.com:443"),
            "scheme": rule("https://netflix.com"),
            "uppercase": rule("Netflix.com"),
            "bad match": rule("netflix.com", match="regex"),
            "relative prefix": rule("netflix.com", prefix="watch/"),
            "prefix with *": rule("netflix.com", prefix="/watch/*"),
            "prefix with ?": rule("netflix.com", prefix="/watch?x"),
            "prefix with #": rule("netflix.com", prefix="/#!/x"),
            "identity provider host": rule("accounts.google.com"),
            "identity provider suffix": rule("acme.okta.com"),
            "account host": rule("appleid.apple.com"),
            "shared host, no prefix": rule("apple.com"),
            "shared brand, no prefix": rule("amazon.de"),
            "shared brand under a two-label suffix": rule("amazon.co.uk"),
            "shared host youtube": rule("youtube.com"),
            "shared host bbc": rule("bbc.co.uk"),
            "shared host spotify": rule("spotify.com"),
        }
        for name, r in cases.items():
            self.assertIsNotNone(self.problem(r), name)


class CommittedTableTests(unittest.TestCase):
    def test_the_committed_table_is_what_the_list_makes(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(gen.main(["--check", "--quiet"]), 0, out.getvalue())
        self.assertIn("rules", out.getvalue())

    def test_the_list_compiles_its_expected_shape(self):
        import json
        with open(gen.LIST, encoding="utf-8") as f:
            rows = json.load(f)
        kept, kept_rows, dropped_rows, _ = gen.compile_list(rows, PSL, IDP)
        services = {r[3] for r in kept}
        # Netflix first; the seven Safari-unsupported, the detect-only and the four unroutable rows never.
        self.assertIn("Netflix", services)
        self.assertNotIn("Rakuten TV", services)
        self.assertNotIn("YouTube Movies & TV (partial)", services)
        self.assertNotIn("Plex licensed streaming (partial)", services)
        self.assertEqual(len(dropped_rows) + kept_rows, len(rows))
        hosts = {(r[0], r[2]) for r in kept}
        self.assertIn(("amazon.com", "/gp/video/"), hosts)
        self.assertNotIn(("amazon.com", None), hosts)
        self.assertIn(("open.spotify.com", None), hosts)
        self.assertNotIn(("spotify.com", None), hosts)


if __name__ == "__main__":
    unittest.main()
