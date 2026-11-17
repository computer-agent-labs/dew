# Patches waiting for the release engine

A patch here is on main but not yet in the release engine (`ThirdParty/cef/<dist>_codecs_patched_official` in the
release build): `scripts/build-codec-cef.sh` and the publisher's check only read `docs/engine-cef-patches/*.patch`,
so releases go out without it. The app must fall back when the patch's exports are missing.

Waiting now: `0006-webauthn-embedder-window.patch` (system passkeys): the passkey sheet gets the window that holds
the page. It is here for the 158 copy: the 156 copy applies to CEF 158 unchanged (`git apply` on the refit's
mirror tree; not compiled on 158). The 156 copy, ported and compiled with the switch to 156, is in `../8078/pending/`.

0022 (external message pump), 0026 (native form signal) and 0027
(main frames at 60 Hz switched live, for High refresh rate; written for 158) went straight to the top level with the
move to CEF 158 (see `../REFIT.md`).

Before that: 0011, 0012, 0013, 0014, 0016, 0017, 0018, 0019, 0020 and 0021 waited here (from 2026-11-04 on) and moved
to the top level together on 2026-11-11, with the official 156 engine that holds them (see `../8078/README.md`). 0015
(top-strip copy) never landed here. `0009-page-discard-in-place.patch` waited here from 2026-10-30
until the release engine switched to the official build.

To ship a patch from here: fit it to the tree with every top-level patch applied (they apply in name order), move it to
`docs/engine-cef-patches/`, rebuild the release engine with `scripts/build-codec-cef.sh --official` on the publisher's
Mac, swap the dist in, then land. A top-level patch on main that the release engine lacks stops publishing.
