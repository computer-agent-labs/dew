# Dependencies

Dew's Swift packages are in `project.yml` (`packages:`). Most track their upstream with `from:` or an exact version
and need nothing beyond the usual updates. One needs a periodic check.

## Licences

Every licence notice that ships with Dew is on its Acknowledgements page (`dew://acknowledgements`),
made at every build by `scripts/generate-acknowledgements.py`. Most of it needs nothing:
- **Chromium and CEF:** read from the CEF the build links (`CREDITS.html`, `LICENSE.txt`). A CEF update brings its own.
- **Swift packages:** read from SwiftPM's resolved packages and the licence file in each checkout. A new package
  needs nothing, but the build fails if it has no licence file.

Two need a hand when they change:
- **Convex Swift's Rust crates.** Its prebuilt library (`libconvexmobile-rs.xcframework`) is built from
  `get-convex/convex-mobile`'s `rust/` crate, and ships no notices for the crates in it. Their list is
  `Licenses/convex-mobile-rs.json`, for one Convex Swift version: the build fails when `project.yml`'s
  ConvexMobile pin moves without it. To make it again, find the convex-mobile commit the library was built from (the
  latest convex-swift commit touching `libconvexmobile-rs.xcframework` names it; for 0.8.2 it's 0.8.1's "Update native
  libconvexmobile with bug fix", convex-mobile `59081a707f3b`), then run
  `scripts/generate-convex-rust-licenses.py --convex-swift <version> --commit <sha>`. It needs git, cargo and the
  network, and builds or runs nothing it downloads.
- **Code or data from elsewhere** that isn't a package (a port like `HSLuv.swift`, code generated from Chromium's
  autofill patterns, a bundled list like the Public Suffix List): add it to `Licenses/manual.json` with its licence
  text and the files it covers.
- **The sidebar's emoji table** (`Sources/DewApp/Sidebar/Rows/Resources/SidebarEmojis.tsv`, the workspace and
  folder icon pickers): made by `scripts/generate-sidebar-emojis.py`, never edited by hand. Its emoji, order and groups
  are Unicode's `emoji-test.txt` for Emoji 15.1 (every fully-qualified emoji without a skin tone), and its names and
  search keywords the Unicode CLDR's English annotations (`annotations/en.xml` and `annotationsDerived/en.xml`) for
  CLDR 49, all credited on the page under the Unicode License v3. The script names both versions and each file's
  SHA-256 at its top: to move on, change them and run it (`--check` says whether the committed table is current).
  Emoji 15.1 is what macOS 15.0 draws; Emoji 16.0 needs macOS 15.4. The keywords have been CLDR's since 2026-11-17.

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
- **Licence:** SQLCipher's BSD notice is on the Acknowledgements page, from its checkout ("Licences" below).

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
