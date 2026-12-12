// 아이폰(웹) 폰 알림 보내기 — GitHub 자동 실행이 5분마다 실행
// 필요한 GitHub 금고(Secrets): WXFC_SYNC_KEY (영상 연동에 쓰던 키를 같이 씀)
// 처음 실행 때 알림 열쇠(VAPID)를 만들어 DB에 저장하고, 이후에는 그 열쇠로 보냄
import webpush from 'web-push';
const SB = 'https://yksmqlinnirkimwimxnh.supabase.co/rest/v1/rpc/webpush_work';
const PK = 'sb_publishable_0w85YQNiY0vALbVhtX4ehg_GGp2X2z4';
const KEY = process.env.WXFC_SYNC_KEY || '';
if (KEY.length < 24) { console.log('WXFC_SYNC_KEY 금고 값이 없어서 건너뜀'); process.exit(0); }
async function rpc(action, d = {}) {
  const r = await fetch(SB, { method: 'POST', headers: { apikey: PK, Authorization: 'Bearer ' + PK, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_key: KEY, p_action: action, p_d: d }) });
  if (r.status == 404) { console.log('아직 patch.sql 실행 전 — 건너뜀'); process.exit(0); }
  if (!r.ok) throw new Error('서버 응답 ' + r.status);
  const j = await r.json(); if (j && j.err) throw new Error(j.err); return j;
}
let k = await rpc('keys');
if (!k || !k.pub) { const g = webpush.generateVAPIDKeys(); k = await rpc('keys', { pub: g.publicKey, priv: g.privateKey }); console.log('알림 열쇠를 새로 만들었습니다'); }
webpush.setVapidDetails('https://wxfc-manager.github.io', k.pub, k.priv);
const list = await rpc('pending'), sent = [], gone = []; let n = 0, fail = 0;
for (const s of list) {
  let ok = true;
  for (const it of (s.items || []).slice().reverse()) {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
        JSON.stringify({ id: it.id, title: it.title || 'WXFC', body: it.body || '', link: it.link || '#/me/noti' }), { TTL: 86400, urgency: 'high' });
      n++;
    } catch (e) {
      if ([404, 410].includes(e.statusCode)) { gone.push(s.id); } else { fail++; console.log('보내기 실패', e.statusCode || '', String(e.body || e.message).slice(0, 120)); }
      ok = false; break;
    }
  }
  if (ok) sent.push({ id: s.id, last: s.max });
}
await rpc('done', { sent, gone });
console.log(`기기 ${list.length}대 · 알림 ${n}건 보냄 · 실패 ${fail} · 해지 ${gone.length}`);
