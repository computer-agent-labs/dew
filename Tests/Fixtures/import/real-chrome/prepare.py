#!/usr/bin/env python3
"""A real Chrome profile whose extensions have their own data, for E2E `import-live`.

Downloads Chrome stable and each extension's package from the Web Store, loads the packages into a throwaway profile
under a temporary home (with the store's key, so they keep their store ids), lets each run once, changes some of its
settings and marks its storage, then quits Chrome and files the extensions as Web Store installs, as Chrome itself
keeps them, for Dew's import to find. Writes <work>/expect.json: each extension's chrome.storage as Chrome left it.

Only for the Mac host (never a Mac with someone's own browsers). Usage: prepare.py WORK ID [ID...]
"""
import hashlib
import io
import json
import os
import plistlib
import shutil
import struct
import subprocess
import sys
import time
import urllib.request
import zipfile

CHROME_DMG = "https://dl.google.com/chrome/mac/universal/stable/GGRO/googlechrome.dmg"


def log(*args):
    print("[prepare]", *args, file=sys.stderr, flush=True)


def download(url, path):
    with urllib.request.urlopen(url, timeout=300) as r, open(path, "wb") as f:
        shutil.copyfileobj(r, f)
    return path


def install_chrome(work):
    downloads = os.path.join(work, "download")
    os.makedirs(downloads, exist_ok=True)
    dmg = download(CHROME_DMG, os.path.join(downloads, "googlechrome.dmg"))
    mount = os.path.join(work, "mnt")
    os.makedirs(mount, exist_ok=True)
    subprocess.run(["hdiutil", "attach", "-nobrowse", "-readonly", "-mountpoint", mount, dmg], check=True, stdout=subprocess.DEVNULL)
    try:
        app = os.path.join(work, "Google Chrome.app")
        subprocess.run(["ditto", os.path.join(mount, "Google Chrome.app"), app], check=True)
    finally:
        subprocess.run(["hdiutil", "detach", mount, "-quiet"], check=False)
    with open(os.path.join(app, "Contents/Info.plist"), "rb") as f:
        version = plistlib.load(f)["CFBundleShortVersionString"]
    log("Chrome", version, "dmg", os.path.getsize(dmg), "bytes")
    return app, version


def varints(data):
    """Protobuf fields of `data`: (number, wire type, value)."""
    i, out = 0, []
    while i < len(data):
        key, i = read_varint(data, i)
        number, wire = key >> 3, key & 7
        if wire == 0:
            value, i = read_varint(data, i)
        elif wire == 2:
            length, i = read_varint(data, i)
            value, i = data[i:i + length], i + length
        else:
            raise ValueError("wire type %d" % wire)
        out.append((number, wire, value))
    return out


def read_varint(data, i):
    shift = result = 0
    while True:
        b = data[i]
        i += 1
        result |= (b & 0x7F) << shift
        if not b & 0x80:
            return result, i
        shift += 7


def extension_id(public_key):
    return "".join(chr(ord("a") + int(c, 16)) for c in hashlib.sha256(public_key).hexdigest()[:32])


def unpack_crx(data, wanted_id, target):
    """A CRX3's zip, unpacked into `target`, with its manifest given the store's key (so the id stays the store's)."""
    if data[:4] != b"Cr24" or struct.unpack("<I", data[4:8])[0] != 3:
        raise ValueError("not a CRX3")
    header_size = struct.unpack("<I", data[8:12])[0]
    header = data[12:12 + header_size]
    key = None
    for number, _, proof in varints(header):
        if number != 2:  # sha256_with_rsa
            continue
        public = next((v for n, _, v in varints(proof) if n == 1), None)
        if public and extension_id(public) == wanted_id:
            key = public
    if key is None:
        raise ValueError("no key for " + wanted_id)
    zipfile.ZipFile(io.BytesIO(data[12 + header_size:])).extractall(target)
    manifest_path = os.path.join(target, "manifest.json")
    with open(manifest_path, encoding="utf-8-sig") as f:
        manifest = json.load(f)
    import base64
    manifest["key"] = base64.b64encode(key).decode()
    with open(manifest_path, "w") as f:
        json.dump(manifest, f)
    return manifest


class Pipe:
    """Chrome's DevTools protocol over --remote-debugging-pipe (fd 3 in, fd 4 out, NUL-terminated JSON)."""

    def __init__(self, write_fd, read_fd):
        self.w, self.r, self.next_id, self.buffer = write_fd, read_fd, 0, b""

    def call(self, method, params=None, session=None, timeout=60):
        self.next_id += 1
        message = {"id": self.next_id, "method": method, "params": params or {}}
        if session:
            message["sessionId"] = session
        os.write(self.w, json.dumps(message).encode() + b"\0")
        deadline = time.time() + timeout
        while time.time() < deadline:
            while b"\0" not in self.buffer:
                chunk = os.read(self.r, 1 << 16)
                if not chunk:
                    raise RuntimeError("Chrome closed the pipe")
                self.buffer += chunk
            raw, self.buffer = self.buffer.split(b"\0", 1)
            reply = json.loads(raw)
            if reply.get("id") == self.next_id:
                if "error" in reply:
                    raise RuntimeError("%s: %s" % (method, reply["error"]))
                return reply.get("result", {})
        raise TimeoutError(method)

    def evaluate(self, url, expression):
        target = self.call("Target.createTarget", {"url": url})["targetId"]
        session = self.call("Target.attachToTarget", {"targetId": target, "flatten": True})["sessionId"]
        try:
            for _ in range(50):
                ready = self.call("Runtime.evaluate", {"expression": "typeof chrome !== 'undefined' && !!(chrome.storage && chrome.storage.local)",
                                                       "returnByValue": True}, session)
                if ready.get("result", {}).get("value") is True:
                    break
                time.sleep(0.2)
            result = self.call("Runtime.evaluate", {"expression": expression, "awaitPromise": True, "returnByValue": True}, session)
            if "exceptionDetails" in result:
                raise RuntimeError(json.dumps(result["exceptionDetails"])[:400])
            return result["result"].get("value")
        finally:
            self.call("Target.closeTarget", {"targetId": target})


def page_of(manifest):
    for path in [(manifest.get("action") or {}).get("default_popup"), (manifest.get("browser_action") or {}).get("default_popup"),
                 (manifest.get("options_ui") or {}).get("page"), manifest.get("options_page")]:
        if path:
            return path
    return "manifest.json"


# Changes a person might make, where the extension keeps them (Dark Reader's brightness and site list, uBO Lite's
# per-site mode), and a mark of our own, so a fresh install's defaults can't pass for the copy.
CHANGE = """(async () => {
  const changed = [];
  for (const area of ['local', 'sync']) {
    const all = await chrome.storage[area].get(null);
    if (all.theme && typeof all.theme === 'object' && 'brightness' in all.theme) {
      all.theme.brightness = 73; await chrome.storage[area].set({theme: all.theme}); changed.push(area + ':theme');
    }
    if (Array.isArray(all.disabledFor)) {
      await chrome.storage[area].set({disabledFor: all.disabledFor.concat(['example.com'])}); changed.push(area + ':disabledFor');
    }
    const modes = all.filteringModeDetails;
    if (modes && typeof modes === 'object' && Array.isArray(modes.none)) {
      modes.none = modes.none.concat(['example.org']); await chrome.storage[area].set({filteringModeDetails: modes});
      changed.push(area + ':filteringModeDetails');
    }
  }
  await chrome.storage.local.set({dewImportCheck: 'from-chrome-' + Date.now()});
  changed.push('local:dewImportCheck');
  return JSON.stringify(changed);
})()"""

SNAPSHOT = "(async () => JSON.stringify({local: await chrome.storage.local.get(null), sync: await chrome.storage.sync.get(null)}))()"


def main():
    work, ids = os.path.abspath(sys.argv[1]), sys.argv[2:]
    os.makedirs(work, exist_ok=True)
    app, chrome_version = install_chrome(work)
    packages = {}
    for id in ids:
        url = ("https://clients2.google.com/service/update2/crx?response=redirect&prodversion=%s&acceptformat=crx3&x=id%%3D%s%%26uc"
               % (chrome_version, id))
        with urllib.request.urlopen(url, timeout=120) as r:
            data = r.read()
        folder = os.path.join(work, "packages", id)
        packages[id] = (folder, unpack_crx(data, id, folder))
        log("package", id, packages[id][1].get("name"), packages[id][1].get("version"), len(data), "bytes")

    home = os.path.join(work, "home")
    user_data = os.path.join(home, "Library/Application Support/Google/Chrome")
    os.makedirs(user_data, exist_ok=True)
    to_chrome_r, to_chrome_w = os.pipe()
    from_chrome_r, from_chrome_w = os.pipe()
    # Chrome reads the protocol from fd 3 and writes to fd 4: a shell puts the pipes' ends there and execs it.
    launcher = 'exec "$0" "$@" 3<&%d 4>&%d' % (to_chrome_r, from_chrome_w)
    chrome = subprocess.Popen(["/bin/sh", "-c", launcher, os.path.join(app, "Contents/MacOS/Google Chrome"),
                               "--user-data-dir=" + user_data, "--headless=new",
                               "--remote-debugging-pipe", "--enable-unsafe-extension-debugging", "--no-first-run",
                               "--no-default-browser-check", "--use-mock-keychain", "about:blank"],
                              pass_fds=(to_chrome_r, from_chrome_w), env=dict(os.environ, HOME=home),
                              stdout=open(os.path.join(work, "chrome.log"), "w"), stderr=subprocess.STDOUT)
    os.close(to_chrome_r)
    os.close(from_chrome_w)
    pipe = Pipe(to_chrome_w, from_chrome_r)
    expect = {"chrome": chrome_version, "extensions": {}}
    try:
        for id, (folder, manifest) in packages.items():
            loaded = pipe.call("Extensions.loadUnpacked", {"path": folder})["id"]
            if loaded != id:
                raise RuntimeError("loaded as %s, not %s" % (loaded, id))
        time.sleep(8)  # each one's first run: its onInstalled writes its defaults
        for id, (folder, manifest) in packages.items():
            url = "chrome-extension://%s/%s" % (id, page_of(manifest))
            changed = json.loads(pipe.evaluate(url, CHANGE))
            time.sleep(3)
            snapshot = json.loads(pipe.evaluate(url, SNAPSHOT))
            expect["extensions"][id] = {"name": manifest.get("name"), "version": manifest.get("version"), "page": page_of(manifest),
                                        "changed": changed, "storage": snapshot}
            log(id, "changed", changed, "local keys", len(snapshot["local"]), "sync keys", len(snapshot["sync"]))
        pipe.call("Browser.close")
    finally:
        try:
            chrome.wait(timeout=30)
        except subprocess.TimeoutExpired:
            chrome.kill()

    # Filed as Web Store installs, as Chrome keeps them: the package under Extensions/<id>/<version>_0, location 1.
    profile = os.path.join(user_data, "Default")
    for id, (folder, manifest) in packages.items():
        target = os.path.join(profile, "Extensions", id, manifest["version"] + "_0")
        shutil.copytree(folder, target)
    for name in ["Preferences", "Secure Preferences"]:
        path = os.path.join(profile, name)
        if not os.path.exists(path):
            continue
        with open(path) as f:
            prefs = json.load(f)
        settings = prefs.setdefault("extensions", {}).setdefault("settings", {})
        for id, (_, manifest) in packages.items():
            entry = settings.setdefault(id, {})
            entry.update({"location": 1, "from_webstore": True, "disable_reasons": []})
            entry.pop("path", None)
        with open(path, "w") as f:
            json.dump(prefs, f)
    stores = {id: sorted(p for p in ["Local Extension Settings/" + id, "Sync Extension Settings/" + id,
                                     "IndexedDB/chrome-extension_%s_0.indexeddb.leveldb" % id] if os.path.exists(os.path.join(profile, p)))
              for id in packages}
    expect["stores"] = stores
    with open(os.path.join(work, "expect.json"), "w") as f:
        json.dump(expect, f, indent=1)
    log("profile ready:", profile, "stores", stores)
    print(home)


if __name__ == "__main__":
    main()
