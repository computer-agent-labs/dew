#!/usr/bin/env python3
"""The licences of the Rust crates inside Convex's prebuilt library, for Dew's Acknowledgements page.

Convex Swift (`ConvexMobile` in project.yml) ships `libconvexmobile-rs.xcframework`, built from
github.com/get-convex/convex-mobile's `rust/` crate, with no notices for the crates compiled into it. This takes them
from that crate's Cargo.lock at the commit the library was built from: every crate the library depends on for macOS
(normal dependencies; not dev or build ones), each with the licence files it ships, or the standard text of its licence
when it ships none. Proc-macro crates are listed, conservatively, but what only they depend on (at compile time) isn't.

    scripts/generate-convex-rust-licenses.py --convex-swift 0.8.2 --commit 59081a707f3b13a7d3268e028e41c55316c46996

Writes Licenses/convex-mobile-rs.json. Run it again whenever project.yml's ConvexMobile pin moves: the
build (scripts/generate-acknowledgements.py) refuses a file made for another version. The commit is the one Convex
Swift's "Update native libconvexmobile" commit names (docs/dependencies.md, "Licences"). Needs git, cargo and network
access (crates.io, GitHub); nothing it downloads is built or run (`cargo metadata` and `cargo fetch` only).
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'Licenses', 'convex-mobile-rs.json')
REPO = 'https://github.com/get-convex/convex-mobile'
TARGET = 'aarch64-apple-darwin'
# A crate's own licence files, by name.
LICENCE_PREFIXES = ('LICEN', 'COPYING', 'NOTICE', 'COPYRIGHT', 'UNLICENSE')
# Standard texts, for a crate that names its licence but ships no file (uniffi's crates: MPL-2.0).
SPDX_TEXT = 'https://raw.githubusercontent.com/spdx/license-list-data/main/text/{}.txt'


def run(args, cwd):
  return subprocess.run(args, cwd=cwd, check=True, capture_output=True, text=True).stdout


def licence_files(directory):
  names = sorted(f for f in os.listdir(directory) if f.upper().startswith(LICENCE_PREFIXES)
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
    run(['cargo', 'fetch', '--locked', '--target', TARGET], crate)
    meta = json.loads(run(['cargo', 'metadata', '--format-version', '1', '--locked', '--filter-platform', TARGET], crate))
    repo_licence = licence_files(checkout)

    packages = {p['id']: p for p in meta['packages']}
    nodes = {n['id']: n for n in meta['resolve']['nodes']}
    root = meta['resolve']['root']
    shipped, stack = set(), [root]
    while stack:
      node = stack.pop()
      if node in shipped:
        continue
      shipped.add(node)
      kinds = [k for t in packages[node]['targets'] for k in t['kind']]
      if node != root and 'proc-macro' in kinds:
        continue  # runs in the compiler: its own dependencies don't reach the library
      for dep in nodes[node]['deps']:
        if any(k['kind'] is None for k in dep['dep_kinds']):
          stack.append(dep['pkg'])

    texts, index, crates, cache = [], {}, [], {}

    def text_id(text):
      if text not in index:
        index[text] = len(texts)
        texts.append(text)
      return index[text]

    for node in sorted(shipped, key=lambda i: (packages[i]['name'].lower(), packages[i]['version'])):
      p = packages[node]
      found = licence_files(os.path.dirname(p['manifest_path']))
      licence = p.get('license')
      if node == root:
        found, licence = found or repo_licence, licence or 'Apache-2.0'
      if not found:
        found = [standard_text(spdx, cache) for spdx in spdx_ids(licence)]
      if not found:
        sys.exit(f"{p['name']} {p['version']}: no licence file and no licence named")
      crates.append({
        'name': p['name'], 'version': p['version'], 'license': licence or '',
        'homepage': p.get('repository') or p.get('homepage') or f"https://crates.io/crates/{p['name']}",
        'texts': [text_id(t) for t in found],
      })

  data = {'convexSwift': args.convex_swift, 'convexMobileCommit': args.commit, 'target': TARGET, 'crates': crates, 'texts': texts}
  os.makedirs(os.path.dirname(args.out), exist_ok=True)
  with open(args.out, 'w', encoding='utf-8') as f:
    json.dump(data, f, ensure_ascii=False, indent=1)
    f.write('\n')
  print(f'{len(crates)} crates, {len(texts)} licence texts → {os.path.relpath(args.out, ROOT)}')


if __name__ == '__main__':
  main()
