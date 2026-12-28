import assert from 'node:assert/strict';
import { validate } from './sources.js';
const base = 'https://1519991450-0vywqjh2s7.ap-guangzhou.tencentscf.com';
const dashboard = 'https://tingshu-d2gjera4688800c8e-1519991450.tcloudbaseapp.com';
async function get(path, status = 200, init = {}) {
  const url = path.startsWith('/') ? base + path : path;
  const res = await fetch(url, {redirect:'error', signal:AbortSignal.timeout(18000), ...init});
  console.log(path, res.status);
  assert.equal(res.status, status);
  return res;
}
const catalog = validate(await (await get('/v1/sources')).json());
console.log('catalog', catalog.revision, catalog.sources.length);
await get('/v1/admin/sources',401);
await get('/v1/admin/sources',401,{method:'POST',headers:{'Content-Type':'application/json'},body:'{}'});
await get('/stats',401);
const cors = await get('/v1/admin/sources',204,{method:'OPTIONS',headers:{Origin:dashboard,'Access-Control-Request-Method':'POST'}});
assert.equal(cors.headers.get('access-control-allow-origin'),dashboard);
const app = await (await get(dashboard+'/')).text();
assert.ok(app.includes('sourceBtn') && !app.includes('%%SCRIPT_HASH%%'));
const settings = await (await get(dashboard+'/dashboard-public.json')).json();
assert.ok(typeof settings.publishableKey === 'string' && settings.publishableKey.length > 50);
const latest = await (await get('/latest')).json();
console.log('latest',latest.tag_name,latest.assets.map(a=>a.name));
for (const s of catalog.sources.filter(s=>s.enabled && s.books)) {
  const id = s.books.reduce((a,b)=>a.count<b.count?a:b).id;
  const endpoint = '/v1/content?source='+s.id+'&albumId='+id+'&op=';
  const data = await (await get(endpoint+'tracks')).json();
  assert.ok(data.tracks.length);
  const track = data.tracks[0];
  const play = await (await get(endpoint+'play&chapterId='+track.chapterId)).json();
  assert.ok(play.url.startsWith('https://') && play.url===track.url);
  console.log(s.id, data.tracks.length, new URL(play.url).host);
}
await get('/v1/content?source=gw_absent_test&op=probe',410);
