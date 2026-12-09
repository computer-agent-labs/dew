#!/usr/bin/env python3
"""The licenses of the Rust crates inside Convex's prebuilt library, for Dew's Acknowledgements page.

Convex Swift (`ConvexMobile` in project.yml) ships `libconvexmobile-rs.xcframework`, built from
github.com/convex/convex-mobile's `rust/` crate, with no notices for the crates compiled into it. This takes them
from that crate's Cargo.lock at the commit the library was built from: every crate the library depends on for macOS
on either chip (normal dependencies; not dev or build ones; the union of arm64's and x86_64's, as the library is
universal), each with the license files it ships, or the standard text of its license when it ships none. Proc-macro
crates are listed, conservatively, but what only they depend on (at compile time) isn't.

    scripts/generate-convex-rust-licenses.py --convex-swift 0.8.2-universal.1 --commit 59081a707f3b13a7d3268e028e41c55316c46996

Writes Licenses/convex-mobile-rs.json, with the commit project.yml's ConvexMobile version tag names in its package
repository (read with `git ls-remote`). Run it again whenever that pin moves: the build
(scripts/generate-acknowledgements.py) refuses a file made for another version, or for the same tag at another commit
(a moved tag). The commit is the one
the release's library was built from, which its FORK.md names (docs/dependencies.md, "Convex Swift: the universal
build"). Needs git, cargo and network access (crates.io, GitHub); nothing it downloads is built or run
(`cargo metadata` and `cargo fetch` only).
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'Licenses', 'convex-mobile-rs.json')
REPO = 'https://github.com/convex/convex-mobile'
PROJECT = os.path.join(ROOT, 'project.yml')
# The library's slices: its crates are the union of what each one links.
TARGETS = ('aarch64-apple-darwin', 'x86_64-apple-darwin')
# A crate's own license files, by name.
LICENSE_PREFIXES = ('LICEN', 'COPYING', 'NOTICE', 'COPYRIGHT', 'UNLICENSE')
# Standard texts, for a crate that names its license but ships no file (uniffi's crates: MPL-2.0).
SPDX_TEXT = 'https://raw.githubusercontent.com/spdx/license-list-data/main/text/{}.txt'


def run(args, cwd):
  return subprocess.run(args, cwd=cwd, check=True, capture_output=True, text=True).stdout


def license_files(directory):
  names = sorted(f for f in os.listdir(directory) if f.upper().startswith(LICENSE_PREFIXES)
                 and os.path.isfile(os.path.join(directory, f)))
  texts = []
  for name in names:
    with open(os.path.join(directory, name), encoding='utf-8', errors='replace') as f:
      text = f.read().strip()
    if text:
      texts.append(text)
  return texts


def spdx_ids(expression):
  if not expression:
    return []
  out = []
  for word in expression.replace('(', ' ').replace(')', ' ').replace('/', ' OR ').split():
    if word not in ('OR', 'AND', 'WITH') and word not in out:
      out.append(word.rstrip('+'))
  return out


def standard_text(spdx, cache):
  if spdx not in cache:
    with urllib.request.urlopen(SPDX_TEXT.format(spdx), timeout=30) as r:
      cache[spdx] = r.read().decode('utf-8').strip()
  return cache[spdx]


def package_url():
  """ConvexMobile's url in project.yml."""
  with open(PROJECT, encoding='utf-8') as f:
    m = re.search(r'^  ConvexMobile:\n(?:    #.*\n)*    url: (\S+)$', f.read(), re.M)
  if not m:
    sys.exit(f'no ConvexMobile url in {PROJECT}')
  return m.group(1)


def tag_commit(url, tag):
  """The commit TAG names in the repository at URL (an annotated tag's target)."""
  refs = dict(reversed(line.split('\t')) for line in
              run(['git', 'ls-remote', url, f'refs/tags/{tag}', f'refs/tags/{tag}^{{}}'], ROOT).splitlines())
  commit = refs.get(f'refs/tags/{tag}^{{}}') or refs.get(f'refs/tags/{tag}')
  if not commit:
    sys.exit(f'{url} has no tag {tag}')
  return commit


def main():
  parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
  parser.add_argument('--convex-swift', required=True, help="the ConvexMobile version in project.yml")
  parser.add_argument('--commit', required=True, help='the convex-mobile commit its native library was built from')
  parser.add_argument('--out', default=OUT)
  args = parser.parse_args()

  with tempfile.TemporaryDirectory() as tmp:
    checkout = os.path.join(tmp, 'convex-mobile')
    run(['git', 'clone', '--quiet', '--filter=blob:none', '--no-checkout', REPO, checkout], tmp)
    run(['git', 'checkout', '--quiet', args.commit], checkout)
    crate = os.path.join(checkout, 'rust')
    repo_license = license_files(checkout)
    packages, shipped, root = {}, set(), None
    for target in TARGETS:
      run(['cargo', 'fetch', '--locked', '--target', target], crate)
      meta = json.loads(run(['cargo', 'metadata', '--format-version', '1', '--locked', '--filter-platform', target], crate))
      packages.update((p['id'], p) for p in meta['packages'])
      nodes = {n['id']: n for n in meta['resolve']['nodes']}
      root = meta['resolve']['root']
      seen, stack = set(), [root]
      while stack:
        node = stack.pop()
        if node in seen:
          continue
        seen.add(node)
        kinds = [k for t in packages[node]['targets'] for k in t['kind']]
        if node != root and 'proc-macro' in kinds:
          continue  # runs in the compiler: its own dependencies don't reach the library
        for dep in nodes[node]['deps']:
          if any(k['kind'] is None for k in dep['dep_kinds']):
            stack.append(dep['pkg'])
      print(f'{target}: {len(seen)} crates')
      shipped |= seen

    texts, index, crates, cache = [], {}, [], {}

    def text_id(text):
      if text not in index:
        index[text] = len(texts)
        texts.append(text)
      return index[text]

    for node in sorted(shipped, key=lambda i: (packages[i]['name'].lower(), packages[i]['version'])):
      p = packages[node]
      found = license_files(os.path.dirname(p['manifest_path']))
      license = p.get('license')
      if node == root:
        found, license = found or repo_license, license or 'Apache-2.0'
      if not found:
        found = [standard_text(spdx, cache) for spdx in spdx_ids(license)]
      if not found:
        sys.exit(f"{p['name']} {p['version']}: no license file and no license named")
      crates.append({
        'name': p['name'], 'version': p['version'], 'license': license or '',
        'homepage': p.get('repository') or p.get('homepage') or f"https://crates.io/crates/{p['name']}",
        'texts': [text_id(t) for t in found],
      })

  revision = tag_commit(package_url(), args.convex_swift)
  data = {'convexSwift': args.convex_swift, 'convexSwiftRevision': revision, 'convexMobileCommit': args.commit,
          'targets': list(TARGETS), 'crates': crates, 'texts': texts}
  os.makedirs(os.path.dirname(args.out), exist_ok=True)
  with open(args.out, 'w', encoding='utf-8') as f:
    json.dump(data, f, ensure_ascii=False, indent=1)
    f.write('\n')
  print(f'{len(crates)} crates, {len(texts)} license texts → {os.path.relpath(args.out, ROOT)}')


if __name__ == '__main__':
  main()
