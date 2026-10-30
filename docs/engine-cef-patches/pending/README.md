# Patches waiting for the release engine

A patch here is on main but not yet in the release engine (`ThirdParty/cef/<dist>_codecs_patched_official` in the
release build): `scripts/build-codec-cef.sh` and the publisher's check only read `docs/engine-cef-patches/*.patch`,
so releases go out without it. The app must fall back when the patch's exports are missing.

None wait now. `0009-page-discard-in-place.patch` waited here from 2026-10-30 (so the new first run could
publish on the dev engine) until the release engine switched to the official build, which holds it. Until the shared
dev dist is rebuilt with 0009 (on hold), dev E2E runs that include the discard suites report them ENV-BLOCKED (exit 3).

To ship a patch from here: move it back to `docs/engine-cef-patches/`, rebuild the release engine with
`scripts/build-codec-cef.sh --official` for the release build, then publish.
