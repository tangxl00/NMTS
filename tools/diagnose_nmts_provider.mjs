// Read-only JSON diagnostics. Credentials, response bodies and media URLs are never printed.
// The media addresses inside JSON are inspected as text; no media request is made.
import assert from 'node:assert/strict';
import { appendFile } from 'node:fs/promises';
assert.equal(process.env.GITHUB_ACTIONS, 'true');
assert.equal(process.env.RUNNER_ENVIRONMENT, 'github-hosted');
assert.equal(process.env.GITHUB_REPOSITORY, 'tangxl00/NMTS');
const title = process.env.NMTS_DIAGNOSE_BOOK?.trim();
assert.ok(title && title.length <= 128 && !/[\r\n\0]/.test(title));
const notes = ['## Ordinary provider JSON diagnostics', `Commit: ${process.env.GITHUB_SHA}`,
  'Anonymous JSON requests only. No Cookie, personal code, protected fallback or media request.'];
const record = value => { const line = JSON.stringify(value); console.log(line); notes.push(line); };
const id = value => { const result = Number(value); assert.ok(Number.isSafeInteger(result) && result > 0); return result; };
async function json(path, params = {}, mobile = false) {
  const url = new URL(path, mobile ? 'https://m.ximalaya.com' : 'https://www.ximalaya.com');
  for (const [key, value] of Object.entries(params)) url.searchParams.set(key, String(value));
  const response = await fetch(url, { method: 'GET', redirect: 'error', cache: 'no-store',
    signal: AbortSignal.timeout(15000), headers: { Accept: 'application/json',
      'User-Agent': mobile ? 'ting_v3.0.3_c5(CFNetwork, iOS 16.2, iPhone13,4) ;xmly(lite)/3.0.3/ios_1'
        : 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36',
      Referer: mobile ? 'https://m.ximalaya.com/' : 'https://www.ximalaya.com/' } });
  record({ stage: mobile ? 'ordinary-track-json' : path, status: response.status });
  assert.equal(response.status, 200);
  const parts = []; let bytes = 0;
  for await (const part of response.body) {
    bytes += part.length; assert.ok(bytes <= 4 * 1024 * 1024); parts.push(part);
  }
  return JSON.parse(Buffer.concat(parts).toString('utf8'));
}
function candidate(value) {
  if (value === undefined || value === null) return 'missing';
  if (typeof value !== 'string') return 'non-string';
  let raw = value.trim(); if (!raw) return 'empty';
  if (/[\\\u0000-\u001f\u007f]/.test(raw)) return 'invalid-characters';
  if (raw.startsWith('//')) raw = 'https:' + raw;
  else if (raw.toLowerCase().startsWith('http://')) raw = 'https://' + raw.slice(7);
  try {
    const url = new URL(raw);
    if (url.protocol !== 'https:' || url.username || url.password || url.port || url.hash) return 'invalid-url';
    return url.hostname === 'xmcdn.com' || url.hostname.endsWith('.xmcdn.com') ? 'normal-media-url-present' : 'other-host';
  } catch { return 'invalid-url'; }
}
const fields = ['play_path_64', 'play_path_32', 'play_path'];
const shape = value => value && typeof value === 'object'
  ? Object.keys(value).filter(key => /^[A-Za-z_][A-Za-z0-9_]{0,63}$/.test(key)).sort().slice(0, 80) : [];
const codes = value => Object.fromEntries(['ret', 'code', 'error_code', 'errCode', 'status']
  .filter(key => Number.isSafeInteger(value?.[key]) && Math.abs(value[key]) <= 1000000)
  .map(key => [key, value[key]]));
const accessFlags = value => Object.fromEntries(['is_paid', 'is_free', 'isVipFirst']
  .filter(key => typeof value?.[key] === 'boolean' || [0, 1].includes(value?.[key]))
  .map(key => [key, value[key]]));
try {
  const search = await json('/revision/search', { core: 'album', kw: title, page: 1, rows: 20 });
  const albums = search.data?.result?.response?.docs; assert.ok(Array.isArray(albums));
  const normalized = value => String(value || '').replace(/<[^>]*>/g, '').replace(/\s/g, '');
  const matches = albums.filter(row => normalized(row.albumTitle ?? row.title).includes(normalized(title))).slice(0, 2);
  record({ stage: 'search', matchingAlbums: matches.length }); assert.ok(matches.length);
  for (const album of matches) {
    const albumId = id(album.albumId ?? album.id);
    const chapters = await json('/revision/play/v1/show', { id: albumId, num: 1, size: 30, ptype: 0 });
    const rows = chapters.data?.tracksAudioPlay; assert.ok(Array.isArray(rows));
    record({ stage: 'chapters', albumId, firstPageCount: rows.length }); assert.ok(rows.length);
    for (const row of rows.slice(0, 2)) {
      const chapterId = id(row.trackId); const data = await json(`/tracks/${chapterId}.json`, {}, true);
      record({ stage: 'track-shape', albumId, chapterId,
        rootKeys: shape(data), dataKeys: shape(data.data), rootCodes: codes(data), dataCodes: codes(data.data),
        accessFlags: accessFlags(data),
        root: Object.fromEntries(fields.map(key => [key, candidate(data[key])])),
        data: Object.fromEntries(fields.map(key => [key, candidate(data.data?.[key])])) });
    }
  }
} catch (error) {
  record({ stage: 'failed', name: error.name, code: error.code || error.cause?.code || null });
  process.exitCode = 1;
} finally {
  await appendFile(process.env.GITHUB_STEP_SUMMARY, notes.join('\n\n') + '\n');
}
