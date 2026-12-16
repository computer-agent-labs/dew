// The desktop E2E's service worker: a click on its notification brings forward the site's page whose address holds
// `data.page` (`client.focus()`) when `data.mode` is 'focus', opens `data.url` (`clients.openWindow()`) when it is
// 'open', and does nothing when it is 'none'. It tells the pages, with the action button clicked if any.
self.addEventListener('notificationclick', event => {
  event.notification.close();
  const data = event.notification.data || {};
  event.waitUntil(self.clients.matchAll({ includeUncontrolled: true, type: 'window' }).then(clients => {
    clients.forEach(client => client.postMessage('swclick ' + data.mode + (event.action ? ' ' + event.action : '')));
    if (data.mode === 'open') return self.clients.openWindow(data.url);
    const page = data.mode === 'focus' && clients.find(client => client.url.includes(data.page));
    return page ? page.focus() : null;
  }));
});
