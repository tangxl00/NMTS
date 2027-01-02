// Read-only JSON diagnostics. Credentials, response bodies and media URLs are never printed.
// The media addresses inside JSON are inspected as text; no media request is made.
import assert from 'node:assert/strict';
import { appendFile } from 'node:fs/promises';
assert.equal(process.env.GITHUB_ACTIONS, 'true');
assert.equal(process.env.RUNNER_ENVIRONMENT, 'github-hosted');
assert.equal(process.env.GITHUB_REPOSITORY, 'tangxl00/NMTS');
const title = process.env.NMTS_DIAGNOSE_BOOK?.trim();
const compareCategories = process.env.NMTS_DIAGNOSE_CATEGORIES === '1';
assert.ok(title || compareCategories);
assert.ok(!title || (title.length <= 128 && !/[\r\n\0]/.test(title)));
const notes = ['## Ordinary provider JSON diagnostics', `Commit: ${process.env.GITHUB_SHA}`,
  'Anonymous JSON requests only. No Cookie, personal code, protected fallback or media request.',
  'Each category samples at most two albums and each album at most two chapters from its first page.',
  'A present address is inspected as text only. This sample does not establish playback, category-wide availability or the result of a Cookie-configured cloud request.'];
const record = value => { const line = JSON.stringify(value); console.log(line); notes.push(line); };
const id = value => { const result = Number(value); assert.ok(Number.isSafeInteger(result) && result > 0); return result; };
const fail = reason => { throw Object.assign(new Error('Provider JSON diagnostic failed'), { diagnosticReason: reason }); };
let failures = 0;
let sampledChapters = 0;
let rootAddressResponses = 0;
let nestedAddressResponses = 0;
const failure = (scope, error, identifiers = {}) => {
  failures++;
  const reason = ['http', 'response-size', 'invalid-json'].includes(error.diagnosticReason)
    ? error.diagnosticReason : error.name === 'TimeoutError' ? 'timeout'
      : error.name === 'TypeError' ? 'network-or-response' : 'invalid-response';
  record({ stage: 'failed', scope, ...identifiers, reason });
};
async function json(path, params = {}, mobile = false) {
  const url = new URL(path, mobile ? 'https://m.ximalaya.com' : 'https://www.ximalaya.com');
  for (const [key, value] of Object.entries(params)) url.searchParams.set(key, String(value));
  const response = await fetch(url, { method: 'GET', redirect: 'error', cache: 'no-store',
    signal: AbortSignal.timeout(15000), headers: { Accept: 'application/json',
      'User-Agent': mobile ? 'ting_v3.0.3_c5(CFNetwork, iOS 16.2, iPhone13,4) ;xmly(lite)/3.0.3/ios_1'
        : 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36',
      Referer: mobile ? 'https://m.ximalaya.com/' : 'https://www.ximalaya.com/' } });
  record({ stage: mobile ? 'ordinary-track-json' : path, status: response.status });
  if (response.status !== 200) fail('http');
  const parts = []; let bytes = 0;
  for await (const part of response.body) {
    bytes += part.length; if (bytes > 4 * 1024 * 1024) fail('response-size'); parts.push(part);
  }
  let data;
  try { data = JSON.parse(Buffer.concat(parts).toString('utf8')); } catch { fail('invalid-json'); }
  assert.ok(data && typeof data === 'object' && !Array.isArray(data));
  return data;
}
function candidate(value) {
  if (value === undefined) return 'missing';
  if (value === null) return 'null';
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
const candidates = value => Object.fromEntries(fields.map(key => [key, candidate(value?.[key])]));
const codes = value => Object.fromEntries(['ret', 'code', 'error_code', 'errCode', 'status']
  .filter(key => Number.isSafeInteger(value?.[key]) && Math.abs(value[key]) <= 1000000)
  .map(key => [key, value[key]]));
const accessFlags = value => Object.fromEntries(['is_paid', 'is_free', 'isVipFirst']
  .filter(key => typeof value?.[key] === 'boolean' || [0, 1].includes(value?.[key]))
  .map(key => [key, value[key]]));
const chapterAccessFlags = value => Object.fromEntries(['isPaid', 'is_paid', 'isFree', 'is_free']
  .filter(key => typeof value?.[key] === 'boolean' || [0, 1].includes(value?.[key]))
  .map(key => [key, value[key]]));
async function inspectAlbum(album, context) {
  let albumId;
  try {
    albumId = id(album.albumId ?? album.id);
    const chapters = await json('/revision/play/v1/show', { id: albumId, num: 1, size: 30, ptype: 0 });
    const rows = chapters.data?.tracksAudioPlay; assert.ok(Array.isArray(rows) && rows.length <= 30);
    record({ stage: 'chapters', ...context, albumId, firstPageCount: rows.length });
    assert.ok(rows.length);
    for (const row of rows.slice(0, 2)) {
      let chapterId;
      try {
        chapterId = id(row.trackId);
        const data = await json(`/tracks/${chapterId}.json`, {}, true);
        const root = candidates(data); const nested = candidates(data.data);
        sampledChapters++;
        if (Object.values(root).includes('normal-media-url-present')) rootAddressResponses++;
        if (Object.values(nested).includes('normal-media-url-present')) nestedAddressResponses++;
        record({ stage: 'track-shape', ...context, albumId, chapterId,
          rootCodes: codes(data), dataCodes: codes(data.data),
          chapterAccessFlags: chapterAccessFlags(row), accessFlags: accessFlags(data), root, data: nested });
      } catch (error) {
        failure('chapter', error, { ...context, albumId, ...(chapterId ? { chapterId } : {}) });
      }
    }
  } catch (error) {
    failure('album', error, { ...context, ...(albumId ? { albumId } : {}) });
  }
}
try {
  if (title) {
    try {
      const search = await json('/revision/search', { core: 'album', kw: title, page: 1, rows: 20 });
      const albums = search.data?.result?.response?.docs; assert.ok(Array.isArray(albums));
      const normalized = value => String(value || '').replace(/<[^>]*>/g, '').replace(/\s/g, '');
      const matches = albums.filter(row => normalized(row.albumTitle ?? row.title).includes(normalized(title))).slice(0, 2);
      record({ stage: 'search', matchingAlbums: matches.length }); assert.ok(matches.length);
      for (const album of matches) await inspectAlbum(album, { selection: 'title' });
    } catch (error) { failure('title', error); }
  }
  if (compareCategories) {
    for (const categoryId of [3, 12, 6, 9, 15]) {
      try {
        const catalog = await json('/revision/category/v2/albums', { categoryId, pageNum: 1, pageSize: 20, sort: 1 });
        const albums = catalog.data?.albums; assert.ok(Array.isArray(albums) && albums.length <= 20);
        record({ stage: 'category', categoryId, firstPageCount: albums.length }); assert.ok(albums.length);
        for (const album of albums.slice(0, 2)) await inspectAlbum(album, { selection: 'category', categoryId });
      } catch (error) { failure('category', error, { categoryId }); }
    }
  }
} catch (error) {
  failure('diagnostic', error);
} finally {
  record({ stage: 'summary', sampledChapters, rootAddressResponses, nestedAddressResponses, failures });
  if (failures) process.exitCode = 1;
  await appendFile(process.env.GITHUB_STEP_SUMMARY, notes.join('\n\n') + '\n');
}
