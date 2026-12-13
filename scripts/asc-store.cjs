#!/usr/bin/env node
// App Store texts and screenshots for the version being prepared (never submits it).
// Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY.
// usage: node scripts/asc-store.cjs <appId> <versionString> [--screens]
//   texts: store/listing.json (every locale: description, keywords, promo, whatsNew; name, subtitle)
//   --screens: en-US screenshots replaced by store/screens (iPhone 6.3") and store/screens-ipad (13")
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const API = 'https://api.appstoreconnect.apple.com';
const env = (n) => { const v = (process.env[n] || '').trim(); if (!v) { console.error(`${n} missing`); process.exit(1); } return v; };
function token() {
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const key = env('ASC_PRIVATE_KEY').replace(/^["']|["']$/g, '').replace(/\\n/g, '\n').trim() + '\n';
  const head = b64({ alg: 'ES256', kid: env('ASC_KEY_ID'), typ: 'JWT' });
  const body = b64({ iss: env('ASC_ISSUER_ID'), iat: now, exp: now + 15 * 60, aud: 'appstoreconnect-v1' });
  const sig = crypto.sign('sha256', Buffer.from(`${head}.${body}`), { key, dsaEncoding: 'ieee-p1363' });
  return `${head}.${body}.${sig.toString('base64url')}`;
}
async function api(method, url, body) {
  const res = await fetch(url.startsWith('http') ? url : API + url, {
    method, headers: { Authorization: `Bearer ${token()}`, 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`${method} ${url} -> ${res.status} ${text.slice(0, 600)}`);
  return text ? JSON.parse(text) : {};
}

async function texts(version, appId) {
  const L = JSON.parse(fs.readFileSync('store/listing.json', 'utf8'));
  const vl = (await api('GET', `/v1/appStoreVersions/${version.id}/appStoreVersionLocalizations?limit=50`)).data;
  const have = Object.fromEntries(vl.map((x) => [x.attributes.locale, x]));
  const en = have['en-US'].attributes;
  const infos = (await api('GET', `/v1/apps/${appId}/appInfos?limit=10`)).data;
  const info = infos.find((x) => ['PREPARE_FOR_SUBMISSION', 'DEVELOPER_REJECTED', 'REJECTED', 'WAITING_FOR_REVIEW'].includes(x.attributes.appStoreState || x.attributes.state)) || infos[infos.length - 1];
  const il = (await api('GET', `/v1/appInfos/${info.id}/appInfoLocalizations?limit=50`)).data;
  const ih = Object.fromEntries(il.map((x) => [x.attributes.locale, x]));
  const ien = ih['en-US'].attributes;
  let bad = 0;
  for (const [loc, v] of Object.entries(L)) {
    const a = { description: v.description, keywords: v.keywords, promotionalText: v.promo, whatsNew: v.whatsNew };
    try {
      if (have[loc]) await api('PATCH', `/v1/appStoreVersionLocalizations/${have[loc].id}`, { data: { type: 'appStoreVersionLocalizations', id: have[loc].id, attributes: a } });
      else await api('POST', '/v1/appStoreVersionLocalizations', { data: { type: 'appStoreVersionLocalizations', attributes: { locale: loc, ...a, marketingUrl: en.marketingUrl, supportUrl: en.supportUrl }, relationships: { appStoreVersion: { data: { type: 'appStoreVersions', id: version.id } } } } });
      const b = { name: v.name, subtitle: v.subtitle };
      if (ih[loc]) await api('PATCH', `/v1/appInfoLocalizations/${ih[loc].id}`, { data: { type: 'appInfoLocalizations', id: ih[loc].id, attributes: b } });
      else await api('POST', '/v1/appInfoLocalizations', { data: { type: 'appInfoLocalizations', attributes: { locale: loc, ...b, privacyPolicyUrl: ien.privacyPolicyUrl }, relationships: { appInfo: { data: { type: 'appInfos', id: info.id } } } } });
      console.log(`ok    ${loc}${have[loc] ? '' : ' (new)'}`);
    } catch (e) { bad = 1; console.log(`FAIL  ${loc}: ${e.message}`); }
  }
  return bad;
}

async function screens(version) {
  const vl = (await api('GET', `/v1/appStoreVersions/${version.id}/appStoreVersionLocalizations?limit=50`)).data;
  const en = vl.find((x) => x.attributes.locale === 'en-US');
  const sets = (await api('GET', `/v1/appStoreVersionLocalizations/${en.id}/appScreenshotSets?limit=20`)).data;
  for (const [type, dir] of [['APP_IPHONE_61', 'store/screens'], ['APP_IPAD_PRO_3GEN_129', 'store/screens-ipad']]) {
    let set = sets.find((s) => s.attributes.screenshotDisplayType === type);
    if (!set) set = (await api('POST', '/v1/appScreenshotSets', { data: { type: 'appScreenshotSets', attributes: { screenshotDisplayType: type }, relationships: { appStoreVersionLocalization: { data: { type: 'appStoreVersionLocalizations', id: en.id } } } } })).data;
    const old = (await api('GET', `/v1/appScreenshotSets/${set.id}/appScreenshots?limit=20`)).data;
    for (const o of old) await api('DELETE', `/v1/appScreenshots/${o.id}`);
    const files = fs.readdirSync(dir).filter((f) => f.endsWith('.png')).sort((a, b) => parseInt(a) - parseInt(b));
    const ids = [];
    for (const f of files) {
      const buf = fs.readFileSync(path.join(dir, f));
      const r = (await api('POST', '/v1/appScreenshots', { data: { type: 'appScreenshots', attributes: { fileName: f, fileSize: buf.length }, relationships: { appScreenshotSet: { data: { type: 'appScreenshotSets', id: set.id } } } } })).data;
      for (const op of r.attributes.uploadOperations) {
        const h = Object.fromEntries(op.requestHeaders.map((x) => [x.name, x.value]));
        const res = await fetch(op.url, { method: op.method, headers: h, body: buf.subarray(op.offset, op.offset + op.length) });
        if (!res.ok) throw new Error(`upload ${f} -> ${res.status}`);
      }
      const md5 = crypto.createHash('md5').update(buf).digest('hex');
      await api('PATCH', `/v1/appScreenshots/${r.id}`, { data: { type: 'appScreenshots', id: r.id, attributes: { uploaded: true, sourceFileChecksum: md5 } } });
      ids.push(r.id);
      console.log(`ok    ${type} ${f}`);
    }
    await api('PATCH', `/v1/appScreenshotSets/${set.id}/relationships/appScreenshots`, { data: ids.map((id) => ({ type: 'appScreenshots', id })) });
  }
  // processing check
  await new Promise((r) => setTimeout(r, 60000));
  let bad = 0;
  for (const s of (await api('GET', `/v1/appStoreVersionLocalizations/${en.id}/appScreenshotSets?limit=20`)).data) {
    const shots = (await api('GET', `/v1/appScreenshotSets/${s.id}/appScreenshots?limit=20`)).data;
    const states = shots.map((x) => x.attributes.assetDeliveryState?.state);
    console.log(`      ${s.attributes.screenshotDisplayType}: ${shots.length} screenshots, ${[...new Set(states)].join(', ')}`);
    if (states.includes('FAILED')) bad = 1;
  }
  return bad;
}

(async () => {
  const [appId, vs] = process.argv.slice(2);
  const vers = (await api('GET', `/v1/apps/${appId}/appStoreVersions?filter[versionString]=${vs}&filter[platform]=IOS`)).data;
  const version = vers[0];
  if (!version) throw new Error(`no version ${vs}`);
  const st = version.attributes.appStoreState;
  if (!['PREPARE_FOR_SUBMISSION', 'DEVELOPER_REJECTED', 'REJECTED', 'METADATA_REJECTED'].includes(st)) throw new Error(`version ${vs} is ${st}: not editable, left alone`);
  let bad = await texts(version, appId);
  if (process.argv.includes('--screens')) bad |= await screens(version);
  console.log(bad ? '== some steps failed' : '== done (not submitted)');
  process.exit(bad);
})().catch((e) => { console.error(e.message); process.exit(1); });
