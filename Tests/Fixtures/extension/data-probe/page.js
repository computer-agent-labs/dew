function idb(mode, fn) {
  return new Promise((resolve, reject) => {
    const open = indexedDB.open('probe', 1);
    open.onupgradeneeded = () => open.result.createObjectStore('kv');
    open.onerror = () => reject(open.error);
    open.onsuccess = () => {
      const db = open.result;
      const tx = db.transaction('kv', mode);
      const req = fn(tx.objectStore('kv'));
      tx.oncomplete = () => { db.close(); resolve(req && req.result); };
      tx.onerror = () => reject(tx.error);
    };
  });
}
// Writes `tag` everywhere the extension keeps data.
window.writeAll = async (tag) => {
  await chrome.storage.local.set({settings: {theme: tag}, token: tag});
  await chrome.storage.sync.set({syncToken: tag});
  await idb('readwrite', (s) => s.put(tag, 'token'));
  localStorage.setItem('token', tag);
  return 'ok';
};
window.readAll = async () => {
  const local = await chrome.storage.local.get(null);
  const sync = await chrome.storage.sync.get(null);
  let idbToken = null;
  try { idbToken = await idb('readonly', (s) => s.get('token')); } catch (e) { idbToken = 'error:' + e; }
  return JSON.stringify({local, sync, idb: idbToken ?? null, ls: localStorage.getItem('token')});
};
