// The newest TestFlight crash reports, read with the project's App Store Connect key and
// encrypted for one machine (the repository and its artifacts are public). Reads only.
const crypto = require('crypto'), fs = require('fs');
const e = (n) => process.env[n].trim();
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
function token() {
  const now = Math.floor(Date.now() / 1000);
  const s = b64({ alg: 'ES256', kid: e('ASC_KEY_ID'), typ: 'JWT' }) + '.' + b64({ iss: e('ASC_ISSUER_ID'), iat: now, exp: now + 600, aud: 'appstoreconnect-v1' });
  const key = e('ASC_PRIVATE_KEY').replace(/^["']|["']$/g, '').replace(/\\n/g, '\n').trim() + '\n';
  return s + '.' + crypto.sign('sha256', Buffer.from(s), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url');
}
async function get(p) {
  const r = await fetch('https://api.appstoreconnect.apple.com/v1/' + p, { headers: { Authorization: 'Bearer ' + token() } });
  const j = await r.json().catch(() => ({}));
  if (!r.ok) console.log('request failed', r.status, (j.errors || []).map((x) => x.code).join(' '));
  return j;
}
(async () => {
  const app = (await get('apps?filter[bundleId]=com.heyobi.lxterm')).data[0].id;
  const out = {};
  out.crashes = await get(`apps/${app}/betaFeedbackCrashSubmissions?limit=8&sort=-createdDate&include=build`);
  out.screens = await get(`apps/${app}/betaFeedbackScreenshotSubmissions?limit=5&sort=-createdDate`);
  out.logs = {};
  for (const c of (out.crashes.data || []).slice(0, 4)) out.logs[c.id] = await get(`betaFeedbackCrashSubmissions/${c.id}/crashLog`);
  console.log('crash reports:', (out.crashes.data || []).length);
  const k = crypto.randomBytes(32), iv = crypto.randomBytes(12), c = crypto.createCipheriv('aes-256-gcm', k, iv);
  const body = Buffer.concat([c.update(JSON.stringify(out)), c.final()]);
  const wrapped = crypto.publicEncrypt({ key: fs.readFileSync('tools/crash-reports.pub'), oaepHash: 'sha256' }, k);
  fs.writeFileSync('crash.enc', JSON.stringify({ k: wrapped.toString('base64'), iv: iv.toString('base64'), tag: c.getAuthTag().toString('base64'), body: body.toString('base64') }));
})();
// read 2026-12-22T02:59:45Z
