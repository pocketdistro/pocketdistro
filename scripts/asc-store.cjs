#!/usr/bin/env node
// App Store texts and screenshots for the version being prepared (never submits it).
// Env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY.
// usage: node scripts/asc-store.cjs <appId> <versionString> [--listing FILE] [--screens DIR]
//   texts: store/listing.json or FILE (every locale: description, keywords, promo, whatsNew; name, subtitle)
//   --screens: pictures and videos in English and Turkish, all old ones replaced
//   --duo DIR: only the iPhone Duo pictures (DIR/<en|tr>/duo-N.png), nothing else touched; with --check nothing is written
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const API = 'https://api.appstoreconnect.apple.com';
const opt = (n) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : null; };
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
  const L = JSON.parse(fs.readFileSync(opt('--listing') || 'store/listing.json', 'utf8'));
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

// One picture or video into its set: reserved, sent in parts, confirmed.
async function upload(kind, set, setKind, file, extra) {
  const buf = fs.readFileSync(file), name = path.basename(file);
  const r = (await api('POST', `/v1/${kind}`, { data: { type: kind, attributes: { fileName: name, fileSize: buf.length, ...extra }, relationships: { [setKind]: { data: { type: `${setKind}s`, id: set.id } } } } })).data;
  for (const op of r.attributes.uploadOperations) {
    const h = Object.fromEntries(op.requestHeaders.map((x) => [x.name, x.value]));
    const res = await fetch(op.url, { method: op.method, headers: h, body: buf.subarray(op.offset, op.offset + op.length) });
    if (!res.ok) throw new Error(`upload ${name} -> ${res.status}`);
  }
  await api('PATCH', `/v1/${kind}/${r.id}`, { data: { type: kind, id: r.id, attributes: { uploaded: true, sourceFileChecksum: crypto.createHash('md5').update(buf).digest('hex') } } });
  return r.id;
}

// DIR/<en|tr>/{iphone,ipad}-N.png and DIR/preview-{iphone,ipad}.mp4 (scripts/compose-store.py, ffmpeg).
// Sets of other sizes are removed: they would show the old pictures. Other languages show the English ones.
const KINDS = [['iphone', 'APP_IPHONE_67', 'IPHONE_67'], ['ipad', 'APP_IPAD_PRO_3GEN_129', 'IPAD_PRO_3GEN_129']];
async function screens(version, root) {
  const vl = (await api('GET', `/v1/appStoreVersions/${version.id}/appStoreVersionLocalizations?limit=50`)).data;
  const locs = [['en-US', 'en'], ['tr', 'tr']].map(([l, d]) => [vl.find((x) => x.attributes.locale === l), d]);
  for (const [, d] of locs) for (const [k] of KINDS) if (!fs.existsSync(path.join(root, d, `${k}-1.png`))) throw new Error(`no ${d}/${k}-1.png in ${root}`);
  for (const x of vl) for (const k of ['appScreenshotSets', 'appPreviewSets']) for (const s of (await api('GET', `/v1/appStoreVersionLocalizations/${x.id}/${k}?limit=50`)).data) await api('DELETE', `/v1/${k}/${s.id}`);
  for (const [loc, d] of locs) {
    const rel = { appStoreVersionLocalization: { data: { type: 'appStoreVersionLocalizations', id: loc.id } } };
    for (const [k, type, preview] of KINDS) {
      const set = (await api('POST', '/v1/appScreenshotSets', { data: { type: 'appScreenshotSets', attributes: { screenshotDisplayType: type }, relationships: rel } })).data;
      const files = fs.readdirSync(path.join(root, d)).filter((f) => f.startsWith(`${k}-`) && f.endsWith('.png')).sort((a, b) => parseInt(a.slice(k.length + 1)) - parseInt(b.slice(k.length + 1)));
      const ids = [];
      for (const f of files) ids.push(await upload('appScreenshots', set, 'appScreenshotSet', path.join(root, d, f), {}));
      await api('PATCH', `/v1/appScreenshotSets/${set.id}/relationships/appScreenshots`, { data: ids.map((id) => ({ type: 'appScreenshots', id })) });
      const v = path.join(root, `preview-${k}.mp4`);
      if (fs.existsSync(v)) {
        const ps = (await api('POST', '/v1/appPreviewSets', { data: { type: 'appPreviewSets', attributes: { previewType: preview }, relationships: rel } })).data;
        await upload('appPreviews', ps, 'appPreviewSet', v, { mimeType: 'video/mp4', previewFrameTimeCode: '00:00:05:00' });
      }
      console.log(`ok    ${d} ${k}: ${ids.length} pictures${fs.existsSync(v) ? ' and a video' : ', no video'}`);
    }
  }
  await new Promise((r) => setTimeout(r, 60000));                  // (processing check; a video can take longer)
  let bad = 0;
  for (const [loc, d] of locs) for (const [k, q] of [['appScreenshot', 'Screenshot'], ['appPreview', 'Preview']])
    for (const s of (await api('GET', `/v1/appStoreVersionLocalizations/${loc.id}/${k}Sets?limit=20`)).data) {
      const states = (await api('GET', `/v1/${k}Sets/${s.id}/${k}s?limit=20`)).data.map((x) => x.attributes.assetDeliveryState?.state);
      console.log(`      ${d} ${q} ${states.length}: ${[...new Set(states)].join(', ')}`);
      if (states.includes('FAILED')) bad = 1;
    }
  return bad;
}

// iPhone Duo's own set (scripts/compose-duo.py): the other pictures, the videos and the texts stay as they are.
async function duo(version, root, check) {
  const type = 'APP_IPHONE_DUO';
  const list = (d) => fs.readdirSync(path.join(root, d)).filter((f) => /^duo-\d+\.png$/.test(f)).sort();
  for (const d of ['en', 'tr']) if (list(d).length !== 5) throw new Error(`${d}: ${list(d).length} pictures, not 5: nothing was changed`);
  const vl = (await api('GET', `/v1/appStoreVersions/${version.id}/appStoreVersionLocalizations?limit=50`)).data;
  let bad = 0;
  for (const [l, d] of [['en-US', 'en'], ['tr', 'tr']]) {
    const loc = vl.find((x) => x.attributes.locale === l);
    const old = (await api('GET', `/v1/appStoreVersionLocalizations/${loc.id}/appScreenshotSets?limit=50`)).data;
    console.log(`      ${l} has: ${old.map((s) => s.attributes.screenshotDisplayType).join(', ')}`);
    if (check) continue;
    for (const s of old) if (s.attributes.screenshotDisplayType === type) await api('DELETE', `/v1/appScreenshotSets/${s.id}`);
    const set = (await api('POST', '/v1/appScreenshotSets', { data: { type: 'appScreenshotSets', attributes: { screenshotDisplayType: type }, relationships: { appStoreVersionLocalization: { data: { type: 'appStoreVersionLocalizations', id: loc.id } } } } })).data;
    const ids = [];
    for (const f of list(d)) ids.push(await upload('appScreenshots', set, 'appScreenshotSet', path.join(root, d, f), {}));
    await api('PATCH', `/v1/appScreenshotSets/${set.id}/relationships/appScreenshots`, { data: ids.map((id) => ({ type: 'appScreenshots', id })) });
    let states = [];
    for (let i = 0; i < 12; i++) {
      await new Promise((r) => setTimeout(r, 10000));
      states = (await api('GET', `/v1/appScreenshotSets/${set.id}/appScreenshots?limit=20`)).data.map((x) => x.attributes.assetDeliveryState?.state);
      if (states.every((s) => s === 'COMPLETE' || s === 'FAILED')) break;
    }
    console.log(`${states.length === 5 && states.every((s) => s === 'COMPLETE') ? 'ok   ' : (bad = 1, 'FAIL ')} ${l}: ${states.join(', ')}`);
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
  if (process.argv.includes('--duo')) {
    const check = process.argv.includes('--check'), b = await duo(version, opt('--duo'), check);
    console.log(b ? '== some steps failed' : check ? '== checked, nothing written' : '== done (not submitted)');
    process.exit(b);
  }
  let bad = await texts(version, appId);
  if (process.argv.includes('--screens')) bad |= await screens(version, opt('--screens'));
  console.log(bad ? '== some steps failed' : '== done (not submitted)');
  process.exit(bad);
})().catch((e) => { console.error(e.message); process.exit(1); });
