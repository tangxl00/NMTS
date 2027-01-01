'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { createAudioHandler } = require('../audio');

const caller = 'fixture-personal-access-code-0001';
const provider = 'fixture-private-provider-token-0002';
const cookieValue = 'fixture-private-session-value-0003';
const env = { NMTS_AUDIO_UPSTREAM: 'https://provider.example/authorized/',
  NMTS_AUDIO_TOKEN: provider, NMTS_AUDIO_COOKIE: 'session=' + cookieValue,
  NMTS_AUDIO_MEDIA_HOSTS: 'media.example' };
const book = { albumId: 12, title: 'Fixture book', chapterCount: 2 };
function invoke(handler, path, { method = 'GET', headers = {} } = {}) {
  return new Promise((resolve, reject) => {
    handler({ method, url: path, headers: { authorization: 'Bearer ' + caller, ...headers } }, {
      writeHead(status, responseHeaders) { this.status = status; this.headers = responseHeaders; },
      end(body) { resolve({ status: this.status, headers: this.headers, body: JSON.parse(body) }); }
    }).catch(reject);
  });
}
function fixture(data, options = {}) {
  const calls = [];
  const handler = createAudioHandler({ env, verify: async () => 200,
    request: async (url, init) => {
      calls.push({ url, init });
      return new Response(JSON.stringify(data), { headers: { 'Content-Type': 'application/json' } });
    }, ...options });
  return { calls, get: (path, init) => invoke(handler, '/audio/v1/' + path, init) };
}

test('only runtime provider credentials cross the upstream boundary', async () => {
  const f = fixture({ items: [{ ...book, cookie: cookieValue, token: provider }], hasMore: true });
  const response = await f.get('browse?category=3&subcategory=文学&page=2', { headers: {
    cookie: 'client-cookie=must-not-forward', 'x-cloudbase-context': 'must-not-forward'
  } });
  assert.equal(response.status, 200);
  assert.deepEqual(response.body, { items: [{ ...book, source: 'ximalaya_fm' }], hasMore: true });
  assert.deepEqual(f.calls[0].init.headers, { Accept: 'application/json',
    Authorization: 'Bearer ' + provider, Cookie: env.NMTS_AUDIO_COOKIE });
  assert.equal(f.calls[0].url.origin, 'https://provider.example');
  assert.equal(f.calls[0].url.searchParams.get('subcategory'), '文学');
  assert.equal(f.calls[0].init.redirect, 'error');
  assert.equal(response.headers['Cache-Control'], 'private, no-store');
});

test('missing configuration and failed identity never contact a provider', async () => {
  for (const options of [{ env: {} }, { verify: async () => 401 }, { verify: async () => 403 }]) {
    const f = fixture({}, options);
    const r = await f.get('browse?category=3');
    assert.ok([401, 403, 503].includes(r.status));
    assert.equal(f.calls.length, 0);
  }
});

test('all operation response shapes are projected with a strict allowlist', async () => {
  const cases = [
    ['search?q=fixture', { items: [book], hasMore: false }, 'items'],
    ['album?albumId=12', { album: book }, 'album'],
    ['chapters?albumId=12', { items: [{ chapterId: 19, index: 0, title: 'Fixture chapter',
      durationSec: 5, isPaid: false, cookie: cookieValue, url: 'https://ignored.example/' }] }, 'items'],
    ['ranks', { boards: [{ title: 'Fixture', albums: [book] }, { title: 'Empty', albums: [] }] }, 'boards'],
    ['play?albumId=12&chapterId=19', { url: 'https://media.example/fixture?expires=1', cookie: cookieValue }, 'url']
  ];
  for (const [path, data, key] of cases) {
    const result = await fixture(data).get(path);
    assert.equal(result.status, 200);
    assert.ok(Object.hasOwn(result.body, key));
    assert.ok(!JSON.stringify(result.body).includes(cookieValue));
  }
});

test('credential echoes including encoded cookie values are never returned', async () => {
  for (const secret of [provider, cookieValue, caller, encodeURIComponent(env.NMTS_AUDIO_COOKIE),
    Buffer.from(cookieValue).toString('base64')]) {
    const response = await fixture({ items: [{ ...book, title: secret }] }).get('search?q=fixture');
    assert.equal(response.status, 502);
    assert.ok(!JSON.stringify(response.body).includes(secret));
  }
});

test('malformed queries, metadata and non-allowlisted playback URLs fail closed', async () => {
  for (const query of ['browse', 'browse?category=3%7C文学', 'browse?category=0',
    'browse?category=3&category=2', 'browse?category=3&cookie=x', 'album', 'play']) {
    const f = fixture({ items: [] });
    assert.equal((await f.get(query)).status, 400);
    assert.equal(f.calls.length, 0);
  }
  assert.equal((await fixture({ items: [{}] }).get('search?q=x')).status, 502);
  assert.equal((await fixture({}).get('browse?category=3')).status, 502);
  for (const url of ['http://media.example/a', 'https://media.example.evil/a',
    'https://user@media.example/a', 'https://media.example/a#fragment']) {
    assert.equal((await fixture({ url }).get('play?chapterId=19')).status, 502);
  }
});

test('upstream failures remain errors instead of false empty categories', async () => {
  for (const code of [401, 403, 429, 500]) {
    const f = fixture(null, { request: async () => new Response('private provider message', { status: code }) });
    const r = await f.get('browse?category=3');
    assert.equal(r.status, [401, 403].includes(code) ? 403 : 502);
    assert.equal(Object.hasOwn(r.body, 'items'), false);
  }
  const f = fixture(null, { request: async () => { throw Error(cookieValue); } });
  const r = await f.get('browse?category=3');
  assert.equal(r.status, 503);
  assert.ok(!JSON.stringify(r.body).includes(cookieValue));
});

test('individually revocable access-code hashes reject invalid and missing codes', async t => {
  const old = process.env.NMTS_AUDIO_CLIENT_TOKEN_SHA256S;
  t.after(() => {
    if (old === undefined) delete process.env.NMTS_AUDIO_CLIENT_TOKEN_SHA256S;
    else process.env.NMTS_AUDIO_CLIENT_TOKEN_SHA256S = old;
  });
  const { verifyAudio } = require('../verify');
  process.env.NMTS_AUDIO_CLIENT_TOKEN_SHA256S = createHash('sha256').update(caller).digest('hex');
  assert.equal(await verifyAudio('Bearer ' + caller), 200);
  assert.equal(await verifyAudio('Bearer ' + caller + 'wrong'), 401);
  assert.equal(await verifyAudio(), 401);
  process.env.NMTS_AUDIO_CLIENT_TOKEN_SHA256S = 'invalid-config';
  assert.equal(await verifyAudio('Bearer ' + caller), 401);
});
