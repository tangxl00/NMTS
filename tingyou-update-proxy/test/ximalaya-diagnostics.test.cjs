'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { createXimalayaProvider } = require('../ximalaya');

// Fixtures only: the request double accepts one ordinary JSON endpoint and never
// follows any media URL contained in its response.
const ordinaryEndpoint = 'https://m.ximalaya.com/tracks/77.json';
const fields = ['play_path_64', 'play_path_32', 'play_path'];
const cookie = 'session=fixture-private-cookie-0001';
const personalMarker = 'fixture-private-personal-marker-0002';
const privateURL = 'https://unapproved.invalid/private/chapter.m4a?token=' + personalMarker;
const directURL = 'https://audio.xmcdn.com/fixture/chapter.m4a?token=fixture-signed-query';

function fixture(data, { configuredCookie = '', diagnostic } = {}) {
  const calls = [];
  const events = [];
  const handle = createXimalayaProvider({
    env: { NMTS_AUDIO_PROVIDER: 'ximalaya', NMTS_AUDIO_COOKIE: configuredCookie },
    diagnostic: diagnostic ?? (event => events.push(event)),
    request: async (url, init) => {
      assert.equal(url.href, ordinaryEndpoint, 'diagnostics must not fetch media or a fallback endpoint');
      calls.push({ url, init });
      return new Response(JSON.stringify(data));
    }
  });
  return { calls, events, play: () => handle('play', new URLSearchParams({ albumId: '42', chapterId: '77' })) };
}

async function assertUnavailable(f) {
  await assert.rejects(f.play(), error => {
    assert.equal(error.status, 502);
    assert.equal(error.code, 'PLAYBACK_URL_UNAVAILABLE');
    return true;
  });
  assert.equal(f.calls.length, 1, 'an unavailable result must not trigger extra requests');
}

function eventFor(states, cookieConfigured = false) {
  return {
    event: 'nmts_playback_url_unavailable',
    provider: 'ximalaya',
    cookieConfigured,
    fields: Object.fromEntries(fields.map((name, index) => [name, states[index]]))
  };
}

test('unavailable playback diagnostics expose only fixed states and whether a Cookie is configured', async () => {
  const f = fixture({
    play_path_64: privateURL,
    play_path_32: { url: directURL, authorization: personalMarker },
    play_path: null,
    error: cookie + ' ' + personalMarker + ' ' + privateURL,
    data: { play_path: directURL }
  }, { configuredCookie: cookie });
  await assertUnavailable(f);
  assert.deepEqual(f.events, [eventFor(['rejected', 'non_string', 'null'], true)]);
  assert.equal(f.calls[0].init.headers.Cookie, cookie, 'the fixture exercises the Cookie-configured path');
  const serialized = JSON.stringify(f.events);
  for (const secret of [cookie, cookie.split('=')[1], personalMarker, privateURL, directURL]) {
    assert.ok(!serialized.includes(secret), 'diagnostics must not contain a raw private value');
    assert.ok(!serialized.includes(encodeURIComponent(secret)), 'diagnostics must not contain an encoded private value');
    assert.ok(!serialized.includes(Buffer.from(secret).toString('base64')), 'diagnostics must not contain a base64 private value');
  }
  assert.ok(!serialized.includes('http'), 'events must not include a media address');
});

test('diagnostics distinguish missing, null, non-string and empty candidates in each field', async () => {
  const cases = [
    { data: {}, states: ['missing', 'missing', 'missing'] },
    { data: { play_path_64: null, play_path_32: null, play_path: null }, states: ['null', 'null', 'null'] },
    { data: { play_path_64: 64, play_path_32: false, play_path: { url: directURL } }, states: ['non_string', 'non_string', 'non_string'] },
    { data: { play_path_64: '', play_path_32: '   ', play_path: '\t\n' }, states: ['empty', 'empty', 'empty'] },
    { data: { play_path_32: null, play_path: [] }, states: ['missing', 'null', 'non_string'] },
    { data: { play_path_64: ' ', play_path_32: privateURL }, states: ['empty', 'rejected', 'missing'] }
  ];
  for (const entry of cases) {
    const f = fixture(entry.data);
    await assertUnavailable(f);
    assert.deepEqual(f.events, [eventFor(entry.states)]);
    assert.equal(f.calls[0].init.headers.Cookie, undefined);
  }
});

test('unsafe candidate values are classified as rejected without logging their content', async () => {
  const rejected = [
    privateURL,
    'https://audio.xmcdn.com.evil.invalid/' + personalMarker,
    'ftp://audio.xmcdn.com/' + personalMarker,
    'https://user:' + personalMarker + '@audio.xmcdn.com/fixture.m4a',
    'https://audio.xmcdn.com:8443/' + personalMarker,
    'https://audio.xmcdn.com/fixture.m4a#' + personalMarker,
    'https://audio.xmcdn.com/' + String.fromCharCode(92) + personalMarker,
    'https://audio.xmcdn.com/' + String.fromCharCode(10) + personalMarker,
    'not a URL ' + personalMarker
  ];
  for (const value of rejected) {
    const f = fixture(Object.fromEntries(fields.map(name => [name, value])));
    await assertUnavailable(f);
    assert.deepEqual(f.events, [eventFor(['rejected', 'rejected', 'rejected'])]);
    assert.ok(!JSON.stringify(f.events).includes(personalMarker));
  }
});

test('a valid ordinary candidate suppresses unavailable diagnostics even after rejected candidates', async () => {
  const f = fixture({ play_path_64: privateURL, play_path_32: '  ' + directURL + '  ', play_path: null },
    { configuredCookie: cookie });
  assert.deepEqual(await f.play(), { url: directURL });
  assert.deepEqual(f.events, []);
  assert.equal(f.calls.length, 1);
});

test('a diagnostic collector failure cannot replace the original unavailable playback error', async () => {
  const recorded = [];
  const f = fixture({}, { diagnostic: event => {
    recorded.push(event);
    throw new Error('logger failed with ' + personalMarker);
  } });
  await assertUnavailable(f);
  assert.deepEqual(recorded, [eventFor(['missing', 'missing', 'missing'])]);
});
