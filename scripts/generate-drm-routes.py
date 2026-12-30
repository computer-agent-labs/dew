#!/usr/bin/env python3
"""Compiles Dew's DRM list (`docs/drm/drm-sites.json`) into the table WebKit routing matches against,
`Sources/DewCore/Engine/WebKitRouting/DRMRouteList.swift` (docs/drm/README.md).

    scripts/generate-drm-routes.py            # writes the Swift table, prints the counts and every drop with its reason
    scripts/generate-drm-routes.py --check    # fails if the committed table isn't what the list makes (`make lint` runs it)

Which rows route: `route` is `candidate` or `review`, `routable` is true and `safari_supported` isn't false. `never`
(Safari-unsupported), `detect-only` and `routable: false` rows never compile.
Only a row's typed `rules` ({host, match, path_prefix}) are read; `domains`, `paths`, `session_domains` and
`session_hosts` never are. A rule is dropped, with its reason printed, when:
- its host is a public suffix (`co.uk`, `github.io`) or an IP address;
- its host has a `*`, a port, a scheme, a path or anything that isn't a lowercase ASCII host name;
- its match is neither `suffix` nor `exact`;
- its path prefix doesn't start with `/` or holds `*`, `?` or `#`;
- its host is a shared identity provider's (Dew's `IdentityProviders` hosts and host suffixes, read from
  Sources/DewCore/Runtime/IdentityProviders.swift, plus the Google, Apple and Microsoft account hosts below);
- it has no path prefix on a shared multi-purpose host (`SHARED_HOSTS`: a whole store, portal or news site whose
  player is one part of it), which would move shopping, mail or news pages to WebKit.
A row whose every rule dropped drops too. The same host, match and prefix twice keeps one rule.

Account hosts (`DRMRouteList.accountHosts`): the kept rows' `session_hosts` that no kept rule with any path covers
(`accounts.spotify.com` beside `open.spotify.com`). They never select an engine: a navigation to one holds the
sign-in lock, so a sign-in started there finishes in the engine it started in.

The Public Suffix List is the one Dew ships (Sources/DewCore/Passwords/Resources/public_suffix_list.dat). Python 3, no
packages: runs on Linux and the Mac.
"""
import argparse
import ipaddress
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LIST = os.path.join(ROOT, "docs/drm/drm-sites.json")
OUT = os.path.join(ROOT, "Sources/DewCore/Engine/WebKitRouting/DRMRouteList.swift")
PSL = os.path.join(ROOT, "Sources/DewCore/Passwords/Resources/public_suffix_list.dat")
IDENTITY = os.path.join(ROOT, "Sources/DewCore/Runtime/IdentityProviders.swift")

ROUTES = {"candidate", "review"}
MATCHES = {"suffix", "exact"}
HOST = re.compile(r"^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$")

# Account hosts of the big sign-ins that IdentityProviders.swift doesn't list as provider hosts (it knows them by their
# requests): never routed, whatever a row says.
ACCOUNT_HOSTS = {
    "accounts.google.com", "myaccount.google.com", "accounts.youtube.com",
    "appleid.apple.com", "idmsa.apple.com", "account.apple.com", "iforgot.apple.com",
    "login.microsoftonline.com", "login.live.com", "account.microsoft.com", "account.live.com", "login.windows.net",
}

# Shared multi-purpose hosts: a rule with no path prefix on one of these (the host itself, or the brand's domain under
# any public suffix for the `name.*` entries) is dropped. A dedicated subdomain (`music.amazon.com`, `tv.apple.com`,
# `open.spotify.com`) is its own host and isn't one. Extended from the list's own rows: the services there that keep
# their player under a path of a general site (sports leagues, broadcasters' news sites, stores).
SHARED_HOSTS = {
    "apple.com", "youtube.com", "microsoft.com", "facebook.com", "x.com", "twitter.com", "bbc.co.uk",
    "espn.com", "nba.com", "nfl.com", "mlb.com", "itv.com", "rte.ie", "rtve.es", "pbs.org", "samsung.com", "dr.dk",
    "tsn.ca", "sbs.com.au", "foxtel.com.au", "bilibili.com", "dstv.com", "xfinity.com", "angel.com", "vrt.be", "npo.nl",
    "tvnz.co.nz", "virginmediatelevision.ie", "vtm.be", "foxnews.com", "roku.com", "qq.com", "163.com", "spotify.com",
    "globo.com", "mediaset.it", "mbc.net", "nrk.no", "directv.com", "spectrum.net", "formula1.com", "abc.net.au",
    "docomo.ne.jp", "fujitv.co.jp", "sky.com", "cbc.ca", "instagram.com", "tiktok.com", "reddit.com", "twitch.tv",
}
# `name.*`: the brand's registrable domain under any public suffix (amazon.de, amazon.co.uk, google.fr, yahoo.co.jp).
SHARED_BRANDS = {"amazon", "google", "yahoo", "audible", "yandex"}


def load_psl(path=PSL):
    """(rules, exceptions, wildcards) of the Public Suffix List, ICANN and private sections alike."""
    rules, exceptions, wildcards = set(), set(), set()
    with open(path, encoding="utf-8") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("//"):
                continue
            line = line.split()[0].lower()
            if line.startswith("!"):
                exceptions.add(line[1:])
            elif line.startswith("*."):
                wildcards.add(line[2:])
            else:
                rules.add(line)
    return rules, exceptions, wildcards


def is_public_suffix(host, psl):
    rules, exceptions, wildcards = psl
    if host in exceptions:
        return False
    if host in rules:
        return True
    parent = host.split(".", 1)[1] if "." in host else ""
    return parent in wildcards


def registrable(host, psl):
    """The host's registrable domain (one label under its public suffix), or None for a public suffix itself."""
    labels = host.split(".")
    for i in range(len(labels)):
        candidate = ".".join(labels[i:])
        if is_public_suffix(candidate, psl):
            return ".".join(labels[i - 1:]) if i > 0 else None
    # No rule: the last label is the suffix (the list's "*" default).
    return ".".join(labels[-2:]) if len(labels) >= 2 else None


def identity_hosts(path=IDENTITY):
    """(hosts, suffixes) from IdentityProviders.swift's `providerHosts` and `providerHostSuffixes`, plus ACCOUNT_HOSTS."""
    with open(path, encoding="utf-8") as f:
        text = f.read()

    def strings(name):
        m = re.search(r"static let " + name + r"[^=]*=\s*\[(.*?)\]", text, re.S)
        if not m:
            raise SystemExit(f"{path}: no `{name}` list (the generator reads it)")
        body = "\n".join(line.split("//")[0] for line in m.group(1).split("\n"))
        return re.findall(r'"([^"]+)"', body)

    return set(strings("providerHosts")) | ACCOUNT_HOSTS, strings("providerHostSuffixes")


def rule_problem(rule, psl, idp):
    """Why a typed rule can't compile, or None."""
    host, match, prefix = rule.get("host"), rule.get("match"), rule.get("path_prefix")
    if not isinstance(host, str) or not host:
        return "no host"
    if any(c in host for c in "*:/"):
        return f"host {host!r} has a wildcard, port, scheme or path"
    try:
        ipaddress.ip_address(host.strip("[]"))
        return f"host {host!r} is an IP address"
    except ValueError:
        pass
    if not HOST.match(host):
        return f"host {host!r} isn't a lowercase ASCII host name"
    if is_public_suffix(host, psl):
        return f"host {host!r} is a public suffix"
    if match not in MATCHES:
        return f"match {match!r} isn't suffix or exact"
    if prefix is not None:
        if not isinstance(prefix, str) or not prefix.startswith("/") or any(c in prefix for c in "*?#"):
            return f"path prefix {prefix!r} must start with / and hold no *, ? or #"
    hosts, suffixes = idp
    if host in hosts or any(host.endswith(s) for s in suffixes):
        return f"host {host!r} is a shared identity provider's"
    if prefix is None:
        site = registrable(host, psl)
        brand = site.split(".")[0] if site else None
        if host in SHARED_HOSTS or (site == host and brand in SHARED_BRANDS):
            return f"no path prefix on the shared multi-purpose host {host!r}"
    return None


def row_problem(row):
    """Why a row doesn't route at all, or None."""
    if row.get("route") not in ROUTES:
        return f"route {row.get('route')!r}"
    if row.get("routable") is not True:
        return "routable: false" + (f" ({row['unroutable_reason']})" if row.get("unroutable_reason") else "")
    if row.get("safari_supported") is False:
        return "safari_supported: false"
    if not row.get("rules"):
        return "no rules"
    return None


def covered(host, kept):
    """A kept rule with no path prefix matches `host`."""
    for rule_host, match, prefix, _ in kept:
        if prefix is not None:
            continue
        if host == rule_host or (match == "suffix" and host.endswith("." + rule_host)):
            return True
    return False


def account_hosts(rows, kept):
    """The kept rows' session hosts that no kept rule covers, sorted."""
    services = {r[3] for r in kept}
    out = set()
    for row in rows:
        if row.get("service") not in services:
            continue
        for host in row.get("session_hosts") or []:
            host = host.lower()
            if HOST.match(host) and not covered(host, kept):
                out.add(host)
    return sorted(out)


def compile_list(rows, psl, idp):
    """(kept rules as (host, match, prefix, service), kept row count, dropped rows [(service, why)], dropped rules
    [(service, host, why)])."""
    kept, seen, kept_rows, dropped_rows, dropped_rules = [], set(), 0, [], []
    for row in rows:
        service = row.get("service", "?")
        why = row_problem(row)
        if why:
            dropped_rows.append((service, why))
            continue
        row_kept = 0
        for rule in row["rules"]:
            problem = rule_problem(rule, psl, idp)
            if problem:
                dropped_rules.append((service, rule.get("host"), problem))
                continue
            key = (rule["host"], rule["match"], rule.get("path_prefix"))
            row_kept += 1
            if key in seen:
                continue
            seen.add(key)
            kept.append(key + (service,))
        if row_kept:
            kept_rows += 1
        else:
            dropped_rows.append((service, "every rule dropped"))
    return kept, kept_rows, dropped_rows, dropped_rules


def swift_string(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def session_hosts(rows, kept):
    """service -> its rule hosts and session hosts (the cookie port's hosts), for the kept rows."""
    out = {}
    for host, _, _, service in kept:
        out.setdefault(service, set()).add(host)
    for row in rows:
        service = row.get("service")
        if service in out:
            out[service].update(h.lower() for h in row.get("session_hosts") or [] if HOST.match(h.lower()))
    return {k: sorted(v) for k, v in out.items()}


def render(kept, kept_rows, total_rows, accounts=(), sessions=None):
    lines = [
        "// Generated by scripts/generate-drm-routes.py from docs/drm/drm-sites.json. Do not edit: change the list and run",
        "// the generator (`make lint` checks this file is what the list makes).",
        "",
        "/// The DRM list's typed rules that route to a WebKit page (`DRMRouteMatcher`): "
        f"{len(kept)} rules from {kept_rows} of the list's {total_rows} rows.",
        "public enum DRMRouteList {",
        f"  public static let rowCount = {kept_rows}",
        f"  public static let ruleCount = {len(kept)}",
        "  public static let rules: [DRMRouteRule] = [",
    ]
    for host, match, prefix, service in kept:
        p = "nil" if prefix is None else swift_string(prefix)
        lines.append(f"    DRMRouteRule(host: {swift_string(host)}, match: .{match}, pathPrefix: {p}, service: {swift_string(service)}),")
    lines += ["  ]",
              "  /// The rows' session hosts no rule covers: a navigation to one holds the sign-in lock, never switches.",
              "  public static let accountHosts: Set<String> = ["]
    lines += [f"    {swift_string(h)}," for h in accounts]
    lines += ["  ]",
              "  /// Each service's rule and session hosts: the sites whose cookies follow its pages into WebKit (`WebKitCookieFollow`).",
              "  public static let cookieHosts: [String: [String]] = ["]
    for service, hosts in sorted((sessions or {}).items()):
        lines.append(f"    {swift_string(service)}: [{', '.join(swift_string(h) for h in hosts)}],")
    lines += ["  ]", "}", ""]
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description="Compile docs/drm/drm-sites.json into DRMRouteList.swift.")
    parser.add_argument("--check", action="store_true", help="fail when the committed table differs")
    parser.add_argument("--quiet", action="store_true", help="counts only (no drop list)")
    args = parser.parse_args(argv)
    with open(LIST, encoding="utf-8") as f:
        rows = json.load(f)
    kept, kept_rows, dropped_rows, dropped_rules = compile_list(rows, load_psl(), identity_hosts())
    accounts = account_hosts(rows, kept)
    text = render(kept, kept_rows, len(rows), accounts, session_hosts(rows, kept))
    if not args.quiet:
        for service, why in dropped_rows:
            print(f"dropped row: {service}: {why}")
        for service, host, why in dropped_rules:
            print(f"dropped rule: {service}: {host}: {why}")
    print(f"drm routes: kept {kept_rows} of {len(rows)} rows ({len(dropped_rows)} dropped), "
          f"{len(kept)} rules ({len(dropped_rules)} dropped), {len(accounts)} account hosts")
    if args.check:
        try:
            with open(OUT, encoding="utf-8") as f:
                current = f.read()
        except FileNotFoundError:
            current = None
        if current != text:
            print(f"{os.path.relpath(OUT, ROOT)} isn't what docs/drm/drm-sites.json makes: run scripts/generate-drm-routes.py")
            return 1
        return 0
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
