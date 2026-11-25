// The notifications E2E's service worker (webkit-routing): a click on its notification tells the pages, and opens the
// notification's `data.open` in a new window when it has one.
self.addEventListener('notificationclick', event => {
  event.notification.close();
  const open = event.notification.data && event.notification.data.open;
  event.waitUntil(self.clients.matchAll({ includeUncontrolled: true, type: 'window' })
    .then(clients => clients.forEach(client => client.postMessage('swclick')))
    .then(() => open ? self.clients.openWindow(open) : null)
    .then(win => { if (open) return self.clients.matchAll({ includeUncontrolled: true, type: 'window' })
      .then(clients => clients.forEach(client => client.postMessage('opened ' + !!win))); }));
});
