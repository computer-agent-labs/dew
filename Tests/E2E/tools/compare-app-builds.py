#!/usr/bin/env python3
"""Proves that two Dew app bundles differ only in their engine (for engine A/B runs).

Usage: compare-app-builds.py <A.app> <B.app> [--json OUT]

Content: every file of both bundles outside Contents/Frameworks/Chromium Embedded Framework.framework must exist in both
and be byte-identical. Code signatures are left out of this part (they seal the embedded engine, so their hashes always
differ): _CodeSignature folders, and each Mach-O binary is compared with its signature removed (codesign
--remove-signature on a temp copy).
Signing, compared separately for the app, every nested bundle (the engine framework included) and every dylib: the
signing identity (ad hoc or the certificate chain), team, identifier, format, code-directory flags (hardened runtime
and the like), runtime version and entitlements must all be the same.
Exit 0 when only the engine's content differs, 1 otherwise. A build manifest written next to an app can only say what
a checkout held; this compares what the apps are."""
import hashlib
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ENGINE = "Contents/Frameworks/Chromium Embedded Framework.framework"
MACHO = {b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca", b"\xfe\xed\xfa\xcf"}


def sha(path):
    # In chunks, not hashlib.file_digest: macOS's own python3 is 3.9.
    digest = hashlib.sha256()
    with open(path, "rb") as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def entries(app):
    found = {}
    for path in sorted(app.rglob("*")):
        rel = path.relative_to(app).as_posix()
        if rel == ENGINE or rel.startswith(ENGINE + "/") or "/_CodeSignature" in "/" + rel:
            continue
        if path.is_symlink():
            found[rel] = ("link", os.readlink(path))
        elif path.is_file():
            found[rel] = ("file", path)
    return found


def unsigned_sha(path, scratch):
    with open(path, "rb") as stream:
        if stream.read(4) not in MACHO:
            return sha(path), False
    copy = Path(scratch) / "binary"
    shutil.copyfile(path, copy)
    subprocess.run(["codesign", "--remove-signature", str(copy)], check=False, capture_output=True)
    return sha(copy), True


BUNDLES = (".app", ".framework", ".xpc", ".appex", ".bundle")


def code_objects(app):
    """The app, every nested bundle and every dylib, relative to the app."""
    found = ["."]
    for path in sorted(app.rglob("*")):
        rel = path.relative_to(app).as_posix()
        if path.is_symlink() or "/_CodeSignature" in "/" + rel or "/Versions/Current" in rel:
            continue
        if (path.is_dir() and path.suffix in BUNDLES) or (path.is_file() and path.suffix == ".dylib"):
            found.append(rel)
    return found


def signing(path):
    """What a signature says, without the hashes: identity, team, identifier, format, flags, runtime, entitlements."""
    result = subprocess.run(["codesign", "-dvvv", "--entitlements", "-", "--xml", str(path)], capture_output=True)
    info = result.stderr.decode(errors="replace")
    fields = {"identity": "ad hoc" if "Signature=adhoc" in info else " / ".join(re.findall(r"^Authority=(.*)$", info, re.M))}
    for key in ("Identifier", "Format", "TeamIdentifier", "Runtime Version"):
        m = re.search(rf"^{key}=(.*)$", info, re.M)
        fields[key] = m[1] if m else None
    if fields["Identifier"]:   # an ad hoc dylib's identifier ends in its binary's UUID ("UUID" + 16 bytes, hex)
        fields["Identifier"] = re.sub(r"-55554944[0-9a-f]{32}$", "-<binary UUID>", fields["Identifier"])
    m = re.search(r"^CodeDirectory .*flags=(\S+)", info, re.M)
    fields["flags"] = m[1] if m else None
    try:
        fields["entitlements"] = plistlib.loads(result.stdout) if result.stdout.strip() else {}
    except Exception:
        fields["entitlements"] = result.stdout.decode(errors="replace")
    if result.returncode != 0:   # e.g. "code object is not signed at all" (a resource bundle), without the path
        fields["error"] = (info.strip().splitlines()[-1] if info.strip() else "codesign failed").replace(str(path), "<path>")
    return fields


def main():
    args = [a for a in sys.argv[1:] if a != "--json"]
    out = sys.argv[sys.argv.index("--json") + 1] if "--json" in sys.argv else None
    if out:
        args.remove(out)
    if len(args) != 2:
        sys.exit(__doc__)
    a, b = Path(args[0]), Path(args[1])
    ea, eb = entries(a), entries(b)
    differences, macho = [], 0
    with tempfile.TemporaryDirectory() as scratch:
        for rel in sorted(set(ea) | set(eb)):
            if rel not in ea or rel not in eb:
                differences.append({"path": rel, "only": "B" if rel not in ea else "A"})
                continue
            (kind_a, va), (kind_b, vb) = ea[rel], eb[rel]
            if kind_a != kind_b or (kind_a == "link" and va != vb):
                differences.append({"path": rel, "kind": "link"})
            elif kind_a == "file":
                ha, is_macho = unsigned_sha(va, scratch)
                hb, _ = unsigned_sha(vb, scratch)
                macho += is_macho
                if ha != hb:
                    differences.append({"path": rel, "kind": "Mach-O, signature removed" if is_macho else "file"})
    signing_differences, objects = [], sorted(set(code_objects(a)) | set(code_objects(b)))
    for rel in objects:
        sa, sb = signing(a / rel), signing(b / rel)
        for key in sorted(set(sa) | set(sb)):
            if sa.get(key) != sb.get(key):
                signing_differences.append({"path": rel, "field": key, "A": sa.get(key), "B": sb.get(key)})
    engine = {tag: sha(app / ENGINE / "Chromium Embedded Framework") for tag, app in (("A", a), ("B", b))}
    result = {"A": str(a), "B": str(b), "identicalExceptEngine": not differences and not signing_differences,
              "filesCompared": len(set(ea) & set(eb)), "machOCompared": macho, "differences": differences,
              "codeObjectsSigningCompared": len(objects), "signingDifferences": signing_differences,
              "appSigning": {"A": signing(a), "B": signing(b)}, "engineSHA256": engine,
              "enginesDiffer": engine["A"] != engine["B"]}
    if out:
        Path(out).write_text(json.dumps(result, indent=2) + "\n")
    print(f"{len(set(ea) & set(eb))} files compared ({macho} Mach-O without signatures): "
          + ("identical outside the engine" if not differences else f"{len(differences)} differ outside the engine")
          + f"; signing of {len(objects)} code objects: "
          + ("the same" if not signing_differences else f"{len(signing_differences)} differences")
          + ("; engines differ" if result["enginesDiffer"] else "; engines are the same"))
    for d in (differences + signing_differences)[:20]:
        print(f"  {d}")
    sys.exit(0 if result["identicalExceptEngine"] else 1)


if __name__ == "__main__":
    main()
