# The 154 set (CEF branch 8037)

The patches as they were on main when the release engine moved to CEF 156, for CEF 154.0.28 (commit
`564dd6c`), Chromium 154.0.8037.58. `scripts/build-codec-cef.sh --branch 8037` builds them from `../cef-chromium-build`
into dists with 154 names, and never repoints `ThirdParty/cef/current`. Nothing reads them otherwise: the publisher
follows `scripts/bootstrap-cef.sh`'s `CEF_VERSION` and `../*.patch`.

Kept for work still on the 154 tree and for a rollback (revert the switch: the 154 official dist stays in
`ThirdParty/cef`). They aren't updated any more; `pending/` here has the 154 copies of patches waiting on main.
