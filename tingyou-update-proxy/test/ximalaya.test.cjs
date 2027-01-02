'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { createXimalayaProvider } = require('../ximalaya');
const { createAudioHandler } = require('../audio');
const env = { NMTS_AUDIO_PROVIDER: 'ximalaya', NMTS_AUDIO_PUBLIC: '1' };
const row = { albumId: 12, albumTitle: '<em>公开</em>专辑', albumUserNickName: '作者',
  albumCoverPath: 'http://image.xmcdn.com/fixture.jpg', albumTrackCount: 2, albumPlayCount: 100 };
function provider(respond, runtime = env) {
  const calls = [];
  const handle = createXimalayaProvider({ env: runtime, request: async (url, init) => {
    calls.push({ url, init });
    const value = respond(url);
    return value instanceof Response ? value : new Response(JSON.stringify(value));
  } });
  return { calls, get: (op, query) => handle(op, new URLSearchParams(query)) };
}
function invoke(handler, path, authorization) {
  return new Promise(resolve => handler({ method: 'GET', url: '/audio/v1/' + path,
    headers: authorization === undefined ? {} : { authorization } }, {
    writeHead(status) { this.status = status; },
    end(body) { resolve({ status: this.status, body: JSON.parse(body) }); }
  }));
}

test('normal catalog mapping keeps numeric category, subcategory and pagination', async () => {
  const f = provider(() => ({ ret: 200, data: { albums: [row], total: 100 } }));
  const result = await f.get('browse', { category: '3', subcategory: '文学', page: '2' });
  assert.equal(result.items[0].title, '公开专辑');
  assert.equal(result.items[0].coverUrl, 'https://image.xmcdn.com/fixture.jpg');
  assert.equal(result.items[0].chapterCount, 2);
  assert.equal(result.hasMore, true);
  assert.equal(f.calls[0].url.pathname, '/revision/category/v2/albums');
  assert.equal(f.calls[0].url.searchParams.get('categoryId'), '3');
  assert.equal(f.calls[0].url.searchParams.get('metadataValues'), '文学');
  assert.equal(f.calls[0].url.searchParams.get('pageNum'), '2');
  assert.equal(f.calls[0].init.redirect, 'error');
  assert.equal(f.calls[0].init.headers.Cookie, undefined);
});

test('normal search, rank and album metadata match the client contract', async () => {
  const f = provider(url => {
    if (url.pathname === '/revision/search') return { data: { result: { response: { docs: [row], numFound: 1 } } } };
    if (url.pathname === '/revision/rank/v3/element') return { ret: 200, data: { rankList: [{ title: '榜单', albums: [row] }] } };
    return { ret: 200, data: { albumPageMainInfo: { ...row, richIntro: '<p>简介</p>' } } };
  });
  assert.equal((await f.get('search', { q: '公开' })).hasMore, false);
  assert.equal(f.calls[0].url.searchParams.get('kw'), '公开');
  assert.equal((await f.get('ranks', {})).boards[0].albums[0].albumId, 12);
  assert.equal((await f.get('album', { albumId: '12' })).album.intro, '简介');
});

test('catalog cover paths retain the original client normalization across every album operation', async () => {
  const fixtures = [
    { operation: 'browse', query: { category: '3' },
      data: { ret: 200, data: { albums: [{ ...row,
        albumCoverPath: '  group1/M00/fixture.jpg!op_type=5&upload_type=cover  ' }], total: 1 } },
      expected: 'https://imagev2.xmcdn.com/group1/M00/fixture.jpg',
      read: result => result.items[0] },
    { operation: 'search', query: { q: '公开' },
      data: { ret: 200, data: { result: { response: { docs: [{ ...row, albumCoverPath: '',
        cover_path: '//image.xmcdn.com/group1/fixture.png!op_type=3&columns=290' }], numFound: 1 } } } },
      expected: 'https://image.xmcdn.com/group1/fixture.png',
      read: result => result.items[0] },
    { operation: 'ranks', query: {},
      data: { ret: 200, data: { rankList: [{ title: '榜单', albums: [{ ...row, albumCoverPath: null,
        cover: 'HTTP://imagev2.xmcdn.com/group1/fixture.jpeg!op_type=5&name=webp' }] }] } },
      expected: 'https://imagev2.xmcdn.com/group1/fixture.jpeg',
      read: result => result.boards[0].albums[0] },
    { operation: 'album', query: { albumId: '12' },
      data: { ret: 200, data: { albumPageMainInfo: { ...row,
        albumCoverPath: 'https://image.xmcdn.com.evil/fixture.jpg', cover: '/storages/fixture.jpg!op_type=5' } } },
      expected: 'https://imagev2.xmcdn.com/storages/fixture.jpg',
      read: result => result.album }
  ];
  for (const fixture of fixtures) {
    const f = provider(() => fixture.data);
    const album = fixture.read(await f.get(fixture.operation, fixture.query));
    assert.equal(album.coverUrl, fixture.expected, fixture.operation);
    assert.equal(f.calls.length, 1, 'normalizing covers must not fetch any image or media');
    assert.equal(f.calls[0].url.origin, 'https://www.ximalaya.com');
  }
});

test('cover normalization keeps the CDN boundary and skips invalid or empty field candidates', async () => {
  for (const candidate of ['https://evilxmcdn.com/fixture.jpg', '//image.xmcdn.com.evil/fixture.jpg',
    'https://user@image.xmcdn.com/fixture.jpg', 'https://image.xmcdn.com:8443/fixture.jpg',
    'javascript:alert(1)', 'data:image/png;base64,fixture',
    'https://image.xmcdn.com/fixture.jpg#fragment', 'group1/fixture' + String.fromCharCode(10) + '.jpg',
    '', null, { url: 'https://image.xmcdn.com/fixture.jpg' }]) {
    const f = provider(() => ({ ret: 200, data: { albums: [{ ...row, albumCoverPath: candidate }], total: 1 } }));
    assert.equal((await f.get('browse', { category: '3' })).items[0].coverUrl, '');
    assert.equal(f.calls.length, 1);
  }
  const f = provider(() => ({ ret: 200, data: { albums: [{ ...row, albumCoverPath: '',
    cover_path: 'https://evil.test/cover.jpg', coverUrl: '//imagev2.xmcdn.com/fixture.jpg' }], total: 1 } }));
  assert.equal((await f.get('browse', { category: '3' })).items[0].coverUrl, 'https://imagev2.xmcdn.com/fixture.jpg');
});

test('chapter pagination deduplicates and preserves paid flags instead of inventing free access', async () => {
  const f = provider(url => ({ ret: 200, data: { tracksAudioPlay: url.searchParams.get('num') === '1'
    ? Array.from({ length: 30 }, (_, n) => ({ trackId: n + 1, index: n + 1, trackName: '第' + (n + 1) + '集', isPaid: n === 0 }))
    : [{ trackId: 30, index: 30, trackName: '重复' }, { trackId: 31, index: 31, trackName: '末章', is_paid: 1 }] } }));
  const result = await f.get('chapters', { albumId: '12' });
  assert.equal(result.items.length, 31);
  assert.equal(result.items[0].isPaid, true);
  assert.equal(result.items[30].index, 30);
  assert.equal(result.items[30].isPaid, true);
  assert.equal(Object.hasOwn(result.items[0], 'url'), false);
});

test('album detail may omit its own ID and retains integer fields required by both clients', async () => {
  const f = provider(() => ({ ret: 200, data: { albumPageMainInfo: {
    albumTitle: '公开专辑', shortIntro: '', richIntro: '<p>完整简介</p>',
    isFinished: '1', tracksCount: '12', playCount: 123.9
  } } }));
  const result = await f.get('album', { albumId: '12' });
  assert.equal(result.album.albumId, 12);
  assert.equal(result.album.intro, '完整简介');
  assert.equal(result.album.status, 1);
  assert.equal(result.album.chapterCount, 12);
  assert.equal(result.album.playCount, 123);
});

test('failed catalog pages remain errors and never become a successful partial list', async () => {
  for (const respond of [() => ({ ret: 403 }), () => ({ ret: 200, data: {} }),
    () => new Response('not json'), () => new Response('upstream', { status: 500 })]) {
    await assert.rejects(provider(respond).get('browse', { category: '3' }), error => [403, 502].includes(error.status));
  }
  const f = provider(url => url.searchParams.get('num') === '1'
    ? { ret: 200, data: { tracksAudioPlay: Array.from({ length: 30 }, (_, n) => ({ trackId: n + 1 })) } }
    : new Response('upstream', { status: 500 }));
  await assert.rejects(f.get('chapters', { albumId: '12' }), error => error.status === 502);
});

test('playback uses only a normal direct URL and never falls back to a paid endpoint', async () => {
  const f = provider(() => ({ play_path_64: 'http://audio.xmcdn.com/fixture.m4a' }),
    { ...env, NMTS_AUDIO_COOKIE: 'session=fixture-cloud-cookie' });
  assert.deepEqual(await f.get('play', { chapterId: '77' }), { url: 'https://audio.xmcdn.com/fixture.m4a' });
  assert.equal(f.calls.length, 1);
  assert.equal(f.calls[0].url.href, 'https://m.ximalaya.com/tracks/77.json');
  assert.equal(f.calls[0].init.headers.Cookie, 'session=fixture-cloud-cookie');
  assert.equal(f.calls[0].init.headers.Authorization, undefined);
  const unavailable = provider(() => ({ is_paid: true, ep: 'unsupported-encrypted-response' }));
  await assert.rejects(unavailable.get('play', { chapterId: '77' }),
    error => error.status === 502 && error.code === 'PLAYBACK_URL_UNAVAILABLE');
  assert.equal(unavailable.calls.length, 1);
});

test('ordinary playback candidates normalize separately and retain an available lower-quality URL', async () => {
  const direct = 'https://audio.xmcdn.com/fixture.m4a?token=fixture-signed-query';
  const fixtures = [
    { play_path_64: '  ' + direct + '  ' },
    { play_path_64: '//audio.xmcdn.com/fixture.m4a?token=fixture-signed-query' },
    { play_path_64: '   ', play_path_32: ' HTTP://audio.xmcdn.com/fixture.m4a?token=fixture-signed-query ' },
    { play_path_64: { url: direct }, play_path_32: null, play_path: direct },
    { play_path_64: 'https://evilxmcdn.com/fixture.m4a', play_path_32: direct }
  ];
  for (const data of fixtures) {
    const f = provider(() => data);
    assert.deepEqual(await f.get('play', { chapterId: '77' }), { url: direct });
    assert.equal(f.calls.length, 1, 'the provider must not probe media or try another endpoint');
    assert.equal(f.calls[0].url.href, 'https://m.ximalaya.com/tracks/77.json');
  }
});

test('unusable ordinary playback candidates never bypass the media boundary or hide valid alternatives', async () => {
  const direct = 'https://audio.xmcdn.com/fixture.m4a';
  const candidates = [null, 64, '', '   ', { url: direct },
    'https://evilxmcdn.com/fixture.m4a', '//audio.xmcdn.com.evil/fixture.m4a',
    'https://user:password@audio.xmcdn.com/fixture.m4a',
    'https://audio.xmcdn.com:8443/fixture.m4a', 'https://audio.xmcdn.com/fixture.m4a#fragment',
    'javascript:alert(1)', 'ftp://audio.xmcdn.com/fixture.m4a',
    'https://audio.' + String.fromCharCode(10) + 'xmcdn.com/fixture.m4a',
    'https://audio.xmcdn.com/' + String.fromCharCode(92) + 'fixture.m4a'];
  for (const candidate of candidates) {
    const fallback = provider(() => ({ play_path_64: candidate, play_path_32: candidate, play_path: direct }));
    assert.deepEqual(await fallback.get('play', { chapterId: '77' }), { url: direct });
    assert.equal(fallback.calls.length, 1);
    const unavailable = provider(() => ({ play_path_64: candidate, play_path_32: candidate }));
    await assert.rejects(unavailable.get('play', { chapterId: '77' }),
      error => error.status === 502 && error.code === 'PLAYBACK_URL_UNAVAILABLE');
    assert.equal(unavailable.calls.length, 1);
  }
});

test('anonymous mode is opt-in, Cookie-free, and rejects supplied invalid credentials', async () => {
  for (const [runtime, authorization, expected] of [
    [env, undefined, 200],
    [{ NMTS_AUDIO_PROVIDER: 'ximalaya' }, undefined, 401],
    [{ ...env, NMTS_AUDIO_COOKIE: 'flag=1' }, undefined, 401],
    [env, 'Bearer invalid', 401]
  ]) {
    let count = 0;
    const handle = createAudioHandler({ env: runtime, verify: async () => 401,
      request: async () => { count++; return new Response(JSON.stringify({ ret: 200, data: { albums: [row], total: 1 } })); } });
    const result = await invoke(handle, 'browse?category=3', authorization);
    assert.equal(result.status, expected);
    assert.equal(count, expected === 200 ? 1 : 0);
  }
});

test('native playback allowlist enforces a DNS label boundary and short nonsecret cookie flags do not hide metadata', async () => {
  for (const [url, status] of [
    ['https://audio.xmcdn.com/fixture.m4a', 200],
    ['https://evilxmcdn.com/fixture.m4a', 502],
    ['https://audio.xmcdn.com.evil/fixture.m4a', 502],
    ['https://user@audio.xmcdn.com/fixture.m4a', 502]
  ]) {
    const handle = createAudioHandler({ env: { ...env, NMTS_AUDIO_COOKIE: 'flag=1' }, verify: async () => 200,
      request: async () => new Response(JSON.stringify({ play_path: url })) });
    assert.equal((await invoke(handle, 'play?chapterId=77', 'Bearer fixture-user-code-00000001')).status, status);
  }
});
