# Patches waiting for the release engine

A patch here is on main but not yet in the release engine (`ThirdParty/cef/<dist>_codecs_patched` on the publisher's
Mac): `scripts/build-codec-cef.sh` and the publisher's check only read `docs/engine-cef-patches/*.patch`, so releases go
out without it. The app falls back when the patch's exports are missing.

- `0009-page-discard-in-place.patch`: moved here on 2026-10-30 so the new first run could publish before the
  engine was rebuilt. Without it, a hidden page is freed by closing its browser.

To ship it: move it back to `docs/engine-cef-patches/`, rebuild the release engine with `scripts/build-codec-cef.sh` for
the release build, then publish.
