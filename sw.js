// 폰 알림(웹 푸시) 받기 전용 — 화면을 저장(캐시)하지 않음
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {} } catch (_) { d = { body: e.data ? e.data.text() : '' } }
  e.waitUntil(self.registration.showNotification(d.title || 'WXFC', {
    body: d.body || '', icon: 'img/icon-192.png', badge: 'img/icon-192.png',
    tag: 'wxfc-' + (d.id || Date.now()), data: { link: d.link || '#/me/noti' }
  }));
});
self.addEventListener('notificationclick', e => {
  e.notification.close();
  const link = (e.notification.data && e.notification.data.link) || '#/me/noti';
  const url = new URL(link.startsWith('#') ? './' + link : link, self.registration.scope).href;
  e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(ws => {
    for (const w of ws) { if ('focus' in w) { w.postMessage({ go: link }); return w.focus() } }
    return self.clients.openWindow(url);
  }));
});
