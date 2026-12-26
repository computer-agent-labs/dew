# Dependencies

Dew's Swift packages are in `project.yml` (`packages:`). Most track their upstream with `from:` or an exact version
and need nothing beyond the usual updates. One needs a periodic check.

## Licenses

Every license notice that ships with Dew is on its Acknowledgements page (`dew://acknowledgements`),
made at every build by `scripts/generate-acknowledgements.py`. Most of it needs nothing:
- **Chromium and CEF:** read from the CEF the build links (`CREDITS.html`, `LICENSE.txt`). A CEF update brings its own.
- **Swift packages:** read from SwiftPM's resolved packages and the license file in each checkout. A new package
  needs nothing, but the build fails if it has no license file.
- **The notices a bundled part brings with it:** the step that puts the part in the app adds them
  (`scripts/generate-acknowledgements.py --add <notices.json> --out <the app's list>`).

Two need a hand when they change:
- **Convex Swift's Rust crates.** Its library (`libconvexmobile-rs.xcframework`) is built from
  `convex/convex-mobile`'s `rust/` crate, and ships no notices for the crates in it. Their list is
  `Licenses/convex-mobile-rs.json`, for one Convex Swift version: the build fails when `project.yml`'s
  ConvexMobile pin moves without it. To make it again, run
  `scripts/generate-convex-rust-licenses.py --convex-swift <version> --commit <sha>` with the version `project.yml`
  pins and the convex-mobile commit its library was built from (the release's `FORK.md` names it: "Convex Swift: the
  universal build" below). It lists the crates of both macOS slices, arm64 and x86_64, and records the commit the
  version's tag names, which the build checks against what SwiftPM resolved. It needs git, cargo and the network, and
  builds or runs nothing it downloads.
- **Code or data from elsewhere** that isn't a package (a port like `HSLuv.swift`, code generated from Chromium's
  autofill patterns, a bundled list like the Public Suffix List): add it to `Licenses/manual.json` with its license
  text and the files it covers.
- **The sidebar's emoji table** (`Sources/DewApp/Sidebar/Rows/Resources/SidebarEmojis.tsv`, the workspace and
  folder icon pickers): made by `scripts/generate-sidebar-emojis.py`, never edited by hand. Its emoji, order and groups
  are Unicode's `emoji-test.txt` for Emoji 15.1 (every fully-qualified emoji without a skin tone), and its names and
  search keywords the Unicode CLDR's English annotations (`annotations/en.xml` and `annotationsDerived/en.xml`) for
  CLDR 49, all credited on the page under the Unicode License v3. The script names both versions and each file's
  SHA-256 at its top: to move on, change them and run it (`--check` says whether the committed table is current).
  Emoji 15.1 is what macOS 15.0 draws; Emoji 16.0 needs macOS 15.4. The keywords have been CLDR's since 2026-11-17.

## Convex Swift: the universal build

Dew takes Convex Swift (`ConvexMobile`, the sync doorbell in `DewSync`) from `computer-agent-labs/convex-swift`, which
republishes each `convex/convex-swift` release with its Rust library's macOS slice universal. Upstream ships that slice
for arm64 only, so `DewSync` couldn't link for Intel Macs with it.

- **What a release is:** upstream's release tag plus one commit. The macOS library's arm64 part is upstream's file, byte
  for byte; its x86_64 part is built from the convex-mobile commit upstream's library was built from, with the same
  Rust release, and its generated Swift bindings must match upstream's. The Swift sources and iOS slices are
  upstream's. The xcframework is a release download, taken by URL and checksum. That repository's `FORK.md` says how
  it's built and checked; each release's `FORK.md` names its inputs.
- **Releases come by a daily workflow there:** it makes `<version>-universal.1` for each new upstream release, and
  publishes nothing when a check fails or upstream's build process changes. GitHub turns that schedule off after 60 days
  with no activity in the repository, and Convex's releases can be further apart, so don't assume a release is there:
  look, and re-enable the workflow or run it by hand for the version.
- **Its pin:** `project.yml`'s ConvexMobile `exactVersion`, `<version>-universal.<n>`. The package keeps the identity
  `convex-swift`, so the Acknowledgements page lists it as Convex Swift with that version. Dew moves the pin when it
  chooses, as with any package:
  1. Make sure the release exists (above).
  2. Check its x86_64 slice yourself, away from GitHub: with the Xcode the release's `FORK.md` names, rebuild it with
     that repository's `scripts/build-universal.sh --version <version> --release <n>` and compare with its
     `scripts/compare-slices.py --same-xcode` (its `FORK.md`, "Checking a release yourself"). Every object must be the
     same, the C ones (aws-lc: the crypto and TLS) included. Without `--same-xcode` it checks only the Rust objects,
     which is fine for a look while working but not before moving the pin for a release.
  3. Move the pin, and regenerate the Rust licenses ("Licenses" above) with the convex-mobile commit the release's
     `FORK.md` names. That also records the commit the tag names: the build refuses to go on if the tag later moves,
     since Dew commits no `Package.resolved` to pin it.
  4. Build, and run the sync unit tests.
- **When upstream ships x86_64** (its xcframework's `Info.plist` lists `macos-arm64_x86_64`): go back to
  `convex/convex-swift`.

## GRDB: Zetetic's SQLCipher fork

Dew takes GRDB from `github.com/sqlcipher/GRDB.swift`, not from `groue/GRDB.swift`. It's Zetetic's managed fork, which
applies GRDB's own SQLCipher recipe (the `GRDB+SQLCipher` comments in GRDB's `Package.swift`) to each GRDB release,
usually within days. The product and module are still `GRDB`.

- **Why:** Hindsight's file is encrypted with SQLCipher.
  - One process can have only one GRDB, so the app's database goes through SQLCipher's SQLite too. It opens with no
    key and stays a plain SQLite file.
  - No target may link the system's SQLite beside it (`-lsqlite3`, `import SQLite3`): GRDB's calls could bind to the
    wrong library.
- **SQLCipher itself** comes from `sqlcipher/SQLCipher.swift`, which the fork pins `from: "4.11.0"`. SQLite and
  SQLCipher fixes within 4.x arrive on a fresh package resolve. SQLCipher 5 changes its file defaults, so moving to it
  is a decision, not an update.
- **Packaging:** SQLCipher is a dynamic framework that DewCore links. The app embeds it and links it too
  (`project.yml`): optimized builds specialize the app's own GRDB calls into direct `sqlite3_*` calls, which need it.
  It's the one copy DewCore loads anyway. Dev signing (`scripts/embed-cef.sh`) and the release checks (which count a
  framework as used when a framework the app links links it) both know it.
- **`cipher_memory_security` is off,** SQLCipher's default since 4.5 (it costs a lot of speed). Keys and pages aren't
  wiped from memory after use; what's in the file is what's protected.
- **License:** SQLCipher's BSD notice is on the Acknowledgements page, from its checkout ("Licenses" below).

### Check that the fork keeps up

Every few months, and before a release that touches a database, check the fork against upstream:

```bash
gh api repos/groue/GRDB.swift/releases/latest --jq .tag_name
gh api repos/sqlcipher/GRDB.swift/releases/latest --jq .tag_name
gh api repos/sqlcipher/SQLCipher.swift/releases/latest --jq .tag_name
```

The first two should name the same version. `releases/latest` skips pre-releases (SQLCipher's 5.0 betas). Then move
the pins in `project.yml` (`exactVersion` for both, since `Package.resolved` isn't committed) and build: Hindsight's
unit tests and the `hindsight` E2E spec check SQLCipher on Hindsight's connection and a plain app database.
- **When to act:** the fork is more than about a month behind a GRDB release, or behind a GRDB or SQLite security fix.
- **How the fork has kept up so far:**

| GRDB | upstream | fork |
|---|---|---|
| v7.10.0 | 2026-02-15 | 2026-02-20 |
| v7.11.0 | 2026-06-01 | 2026-06-04 |
| v7.11.1 | 2026-06-18 | 2026-06-18 |
| v7.12.0 | 2026-11-01 | 2026-11-02 |

### If the fork falls behind

Make our own fork under computer-agent-labs and point `project.yml` at it:
1. Fork `groue/GRDB.swift`. Apply the recipe its `GRDB+SQLCipher` comments describe, in `Package.swift` only:
   - uncomment the `SQLCipher.swift` dependency and the `SQLITE_HAS_CODEC` and `SQLCipher` defines;
   - delete the `GRDBSQLite` product, target and dependency;
   - uncomment the `GRDBSQLCipher` target and the GRDB target's dependencies on it and on `SQLCipher`.
2. Tag it `<version>-sqlcipher`, and delete the tags the fork copied from upstream. SwiftPM ranks a plain `7.12.0`
   above `7.12.0-sqlcipher`, and a plain tag there has no SQLCipher.
3. In `project.yml`, set GRDB's `url` to the fork and `from: "<version>-sqlcipher"`.
4. Build. Run Hindsight's unit tests and the `hindsight` E2E spec, which checks SQLCipher's version on Hindsight's
   connection and that the app's database is still plain.

Going back to stock GRDB instead would mean starting Hindsight's file over, since stock SQLite can't open it. The
app's database needs nothing either way.
