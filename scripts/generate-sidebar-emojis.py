#!/usr/bin/env python3
"""Builds the workspace and folder icon pickers' emoji table, `Sources/DewApp/Sidebar/Rows/Resources/SidebarEmojis.tsv`.

Run by hand when moving to a newer CLDR or emoji version (docs/dependencies.md), never at build time:

    scripts/generate-sidebar-emojis.py            # downloads the pinned files, writes the TSV
    scripts/generate-sidebar-emojis.py --check    # fails if the committed TSV isn't what the pinned files make

Everything in the table is Unicode's (Unicode License v3, the "Unicode emoji data and CLDR annotations" entry in
Licenses/manual.json):
- the emoji, their order and their group from `emoji-test.txt` for EMOJI_VERSION: every fully-qualified emoji without
  a skin tone, plus the four hair-style components (the picker hides group 2, Component);
- the search words from CLDR's English annotations for CLDR_VERSION (`annotations/en.xml`, and
  `annotationsDerived/en.xml` for sequences such as flags and professions): each emoji's name (the `tts` value) and
  its keywords.

One row per emoji: the emoji, its group's index in emoji-test.txt, then the emoji, its name and its keywords,
space-separated (`EmojiSearch` in DewCore reads it). Each file is checked against its SHA-256, so a moved or changed
download fails here rather than changing the table unseen.

EMOJI_VERSION stays at what macOS 15.0, Dew's oldest, can draw: Emoji 16.0 came with macOS 15.4.
"""
import argparse
import hashlib
import os
import re
import sys
import urllib.request
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'Sources/DewApp/Sidebar/Rows/Resources/SidebarEmojis.tsv')

CLDR_VERSION = '49'
EMOJI_VERSION = '15.1'
SOURCES = {
  'emoji-test': (f'https://www.unicode.org/Public/emoji/{EMOJI_VERSION}/emoji-test.txt',
                 'd876ee249aa28eaa76cfa6dfaa702847a8d13b062aa488d465d0395ee8137ed9'),
  'annotations': (f'https://raw.githubusercontent.com/unicode-org/cldr/release-{CLDR_VERSION}/common/annotations/en.xml',
                  '14d0e9bb5003c085250df4ac7bd7ba1e26d92e74174d7a3a2f42dc16e07fb155'),
  'derived': (f'https://raw.githubusercontent.com/unicode-org/cldr/release-{CLDR_VERSION}/common/annotationsDerived/en.xml',
              'a4a6c1a4c341d94179cb116623c5f44c47400a5bc55da483423ef7430ecf622e'),
}
SKIN_TONES = range(0x1F3FB, 0x1F400)
LINE = re.compile(r'([0-9A-F ]+?)\s*; (\S+)\s*# \S+ E\d+\.\d+ (.*)')


def fetch(name):
  url, digest = SOURCES[name]
  with urllib.request.urlopen(url, timeout=60) as response:
    data = response.read()
  got = hashlib.sha256(data).hexdigest()
  if got != digest:
    sys.exit(f'{name}: {url} has SHA-256 {got}, expected {digest}')
  return data


def emoji_rows(text):
  """(emoji, group index, emoji-test name) in emoji-test order."""
  rows, groups, group, subgroup = [], [], None, None
  for line in text.splitlines():
    if line.startswith('# group: '):
      group = line[len('# group: '):]
      groups.append(group)
    elif line.startswith('# subgroup: '):
      subgroup = line[len('# subgroup: '):]
    elif (m := LINE.match(line)):
      points = [int(p, 16) for p in m.group(1).split()]
      if any(p in SKIN_TONES for p in points):
        continue
      status = m.group(2)
      if status == 'fully-qualified' or (status == 'component' and subgroup == 'hair-style'):
        rows.append((''.join(map(chr, points)), len(groups) - 1, m.group(3)))
  return rows


def annotations(data):
  """Emoji (without U+FE0F, as CLDR keys them) → (name, keywords)."""
  out = {}
  for node in ET.fromstring(data).iter('annotation'):
    key = node.get('cp').replace('️', '')
    name, keywords = out.get(key, (None, []))
    if node.get('type') == 'tts':
      name = node.text.strip()
    else:
      keywords = keywords + [w.strip() for w in node.text.split('|') if w.strip()]
    out[key] = (name, keywords)
  return out


def build():
  rows = emoji_rows(fetch('emoji-test').decode('utf-8'))
  cldr = annotations(fetch('derived'))
  cldr.update(annotations(fetch('annotations')))
  lines, missing = [], []
  for emoji, group, test_name in rows:
    name, keywords = cldr.get(emoji.replace('️', ''), (None, []))
    if not name:
      missing.append(f'{emoji} {test_name}')
      continue
    words = []
    for w in [name] + keywords:
      if w not in words:
        words.append(w)
    lines.append(f'{emoji}\t{group}\t{emoji} {" ".join(words)}\n')
  if missing:
    sys.exit(f'no CLDR {CLDR_VERSION} name for {len(missing)} emoji: {", ".join(missing[:10])}')
  return ''.join(lines)


def main():
  parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
  parser.add_argument('--check', action='store_true', help='fail if the committed TSV differs')
  args = parser.parse_args()
  text = build()
  if args.check:
    with open(OUT, encoding='utf-8') as f:
      if f.read() != text:
        sys.exit(f'{os.path.relpath(OUT, ROOT)} is out of date: run scripts/generate-sidebar-emojis.py')
    print(f'{os.path.relpath(OUT, ROOT)} is current (Emoji {EMOJI_VERSION}, CLDR {CLDR_VERSION})')
    return
  with open(OUT, 'w', encoding='utf-8') as f:
    f.write(text)
  print(f'wrote {text.count(chr(10))} emoji to {os.path.relpath(OUT, ROOT)} (Emoji {EMOJI_VERSION}, CLDR {CLDR_VERSION})')


if __name__ == '__main__':
  main()
