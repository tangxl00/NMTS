'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { createAudioHandler } = require('../audio');
const { verifyAudio } = require('../verify');

const personalCode = 'fixture-personal-scope-code-0001';
const metadataCode = 'fixture-directory-scope-code-0002';
const cookie = 'session=fixture-private-cloud-session-0003';
const serviceToken = 'fixture-upstream-service-token-0004';
const builtin = { NMTS_AUDIO_PROVIDER: 'ximalaya', NMTS_AUDIO_COOKIE: cookie };
const digest = value => createHash('sha256').update(value).digest('hex');

function setAccessCodes(t, { metadata = metadataCode, personal = personalCode } = {}) {
  const keys = ['NMTS_AUDIO_METADATA_TOKEN_SHA256', 'NMTS_AUDIO_CLIENT_TOKEN_SHA256S'];
  const previous = keys.map(key => process.env[key]);
  process.env[keys[0]] = digest(metadata);
  process.env[keys[1]] = digest(personal);
  t.after(() => keys.forEach((key, index) => {
    if (previous[index] === undefined) delete process.env[key];
    else process.env[key] = previous[index];
  }));
}

function invoke(handler, path, authorization, method = 'GET') {
  return new Promise((resolve, reject) => {
    handler({ method, url: '/audio/v1/' + path, headers: authorization ? { authorization } : {} }, {
      writeHead(status, headers) { this.status = status; this.headers = headers; },
      end(body) { resolve({ status: this.status, headers: this.headers, body: JSON.parse(body) }); }
    }).catch(reject);
  });
}

function fixture({ env = builtin, verify = async () => 200, response = () => new Response('{}') } = {}) {
  const calls = [];
  const handler = createAudioHandler({ env, verify, request: async (url, init) => {
    calls.push({ url, init });
    return response(url, init);
  } });
  return { calls, handler, get: (path, code = personalCode) => invoke(handler, path, 'Bearer ' + code) };
}

function assertNoSecrets(result) {
  const value = JSON.stringify(result.body);
  for (const secret of [personalCode, metadataCode, cookie, cookie.split('=')[1], serviceToken]) {
    assert.ok(!value.includes(secret));
    assert.ok(!value.includes(encodeURIComponent(secret)));
  }
}

test('personal access capability verifies only access scope with no provider or media request', async t => {
  setAccessCodes(t);
  const seen = [];
  const f = fixture({ env: {}, verify: async (authorization, operation) => {
    seen.push(operation);
    return verifyAudio(authorization, operation);
  } });
  const result = await f.get('access');
  assert.equal(result.status, 200);
  assert.deepEqual(result.body, { access: 'personal' });
  assert.deepEqual(seen, ['access']);
  assert.equal(result.headers['Cache-Control'], 'private, no-store');
  assert.equal(f.calls.length, 0);
  assertNoSecrets(result);
});

test('access never grants anonymous public mode or accepts missing and invalid codes', async t => {
  setAccessCodes(t);
  const f = fixture({ env: { NMTS_AUDIO_PROVIDER: 'ximalaya', NMTS_AUDIO_PUBLIC: '1' }, verify: verifyAudio });
  for (const authorization of [undefined, 'Bearer invalid', 'Bearer fixture-wrong-access-code-00001']) {
    const result = await invoke(f.handler, 'access', authorization);
    assert.equal(result.status, 401);
    assert.equal(result.body.code, 'ACCESS_REQUIRED');
    assertNoSecrets(result);
  }
  assert.equal((await invoke(f.handler, 'access', 'Bearer ' + personalCode, 'POST')).status, 405);
  assert.equal((await f.get('access?chapterId=77')).status, 400);
  assert.equal(f.calls.length, 0);
});

test('metadata credentials stay browse-only even if mistakenly included in the personal list', async t => {
  setAccessCodes(t, { personal: metadataCode });
  const f = fixture({ verify: verifyAudio, response: () => new Response(JSON.stringify({
    ret: 200, data: { albums: [{ albumId: 12, albumTitle: '固定目录示例' }], total: 1 }
  })) });
  const browse = await f.get('browse?category=3', metadataCode);
  assert.equal(browse.status, 200);
  assert.equal(f.calls.length, 1);
  for (const operation of ['access', 'play?chapterId=77', 'chapters?albumId=12',
    'album?albumId=12', 'search?q=fixture', 'ranks']) {
    const denied = await f.get(operation, metadataCode);
    assert.equal(denied.status, 403);
    assert.equal(denied.body.code, 'ACCESS_SCOPE_DENIED');
    assert.equal(f.calls.length, 1, 'metadata-only requests must be rejected before contacting any provider');
    assertNoSecrets(denied);
  }
});

test('upstream HTTP and API permission rejections are distinct from NMTS access-code failures', async () => {
  for (const status of [401, 403]) {
    for (const response of [() => new Response('private upstream detail ' + cookie, { status }),
      () => new Response(JSON.stringify({ ret: status, message: cookie }))]) {
      const f = fixture({ response });
      const result = await f.get('play?chapterId=77');
      assert.equal(result.status, 403);
      assert.equal(result.body.code, 'UPSTREAM_ACCESS_DENIED');
      assert.equal(f.calls.length, 1);
      assert.equal(f.calls[0].url.origin, 'https://m.ximalaya.com');
      assertNoSecrets(result);
    }
  }
});

test('missing ordinary playback URLs do not claim absent account entitlement or use encrypted fallback', async () => {
  for (const data of [{}, { is_paid: false }, { is_paid: true, ep: 'unsupported-encrypted-fixture' }]) {
    const f = fixture({ response: () => new Response(JSON.stringify(data)) });
    const result = await f.get('play?chapterId=77');
    assert.equal(result.status, 502);
    assert.equal(result.body.code, 'PLAYBACK_URL_UNAVAILABLE');
    assert.equal(f.calls.length, 1);
    assert.equal(f.calls[0].url.href, 'https://m.ximalaya.com/tracks/77.json');
    assert.equal(f.calls[0].init.headers.Cookie, cookie);
    assert.equal(f.calls[0].init.headers.Authorization, undefined);
    assertNoSecrets(result);
  }
});

test('custom provider failures preserve safe diagnostic categories and never echo credentials', async () => {
  const env = { NMTS_AUDIO_UPSTREAM: 'https://provider.example/authorized/',
    NMTS_AUDIO_TOKEN: serviceToken, NMTS_AUDIO_COOKIE: cookie, NMTS_AUDIO_MEDIA_HOSTS: 'media.example' };
  for (const [status, expectedStatus, code] of [[401, 403, 'UPSTREAM_ACCESS_DENIED'],
    [403, 403, 'UPSTREAM_ACCESS_DENIED'], [500, 502, 'UPSTREAM_UNAVAILABLE']]) {
    const f = fixture({ env, response: () => new Response(cookie + serviceToken, { status }) });
    const result = await f.get('play?chapterId=77');
    assert.equal(result.status, expectedStatus);
    assert.equal(result.body.code, code);
    assert.equal(f.calls.length, 1);
    assertNoSecrets(result);
  }
  const missing = fixture({ env });
  const result = await missing.get('play?chapterId=77');
  assert.equal(result.status, 502);
  assert.equal(result.body.code, 'PLAYBACK_URL_UNAVAILABLE');
  assert.equal(missing.calls.length, 1);
  const failed = fixture({ env, response: () => { throw Error(cookie + serviceToken); } });
  const unavailable = await failed.get('play?chapterId=77');
  assert.equal(unavailable.status, 503);
  assert.equal(unavailable.body.code, 'UPSTREAM_UNAVAILABLE');
  assertNoSecrets(unavailable);
});

test('ordinary provider URL is returned unchanged without contacting media or forwarding personal credentials', async () => {
  const direct = 'https://audio.xmcdn.com/fixture.m4a';
  const f = fixture({ response: () => new Response(JSON.stringify({ play_path_64: direct, is_paid: true })) });
  const result = await f.get('play?chapterId=77');
  assert.equal(result.status, 200);
  assert.deepEqual(result.body, { url: direct });
  assert.equal(f.calls.length, 1);
  assert.equal(f.calls[0].url.origin, 'https://m.ximalaya.com');
  assert.equal(f.calls[0].init.headers.Cookie, cookie);
  assert.equal(f.calls[0].init.headers.Authorization, undefined);
  assertNoSecrets(result);
});
