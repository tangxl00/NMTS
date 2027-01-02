'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { once } = require('node:events');
const { createHash } = require('node:crypto');
const { createProxyServer } = require('../server');

test('dedicated gateway prefix routes audio without accepting adjacent application paths', async t => {
  const seen = [];
  const server = createProxyServer({ pathPrefix: '/nmts',
    main: async () => ({ statusCode: 200, body: '{}' }),
    audio: async (req, res) => {
      seen.push(req.url);
      res.writeHead(401, { 'Content-Type': 'application/json' });
      res.end('{"error":"fixture authorization required"}');
    } });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => { server.closeAllConnections(); server.close(); });
  const base = 'http://127.0.0.1:' + server.address().port;
  assert.equal((await fetch(base + '/nmts/audio/v1/browse?category=3')).status, 401);
  assert.deepEqual(seen, ['/audio/v1/browse?category=3']);
  for (const path of ['/audio/v1/browse?category=3', '/nmtsx/audio/v1/browse', '/reader/health']) {
    assert.equal((await fetch(base + path)).status, 404);
  }
  assert.equal(seen.length, 1);
});

test('deployed health exposes only service provenance and retired credential routes remain gone', async t => {
  const server = createProxyServer({ pathPrefix: '/nmts' });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => { server.closeAllConnections(); server.close(); });
  const base = 'http://127.0.0.1:' + server.address().port + '/nmts';
  const response = await fetch(base + '/health');
  assert.equal(response.status, 200);
  const health = await response.json();
  assert.deepEqual(Object.keys(health).sort(), ['ok', 'service', 'source']);
  assert.equal(health.ok, true);
  assert.equal(health.service, 'nmts-cloud');
  for (const method of ['GET', 'POST']) {
    const gone = await fetch(base + '/xmly-session', { method });
    assert.equal(gone.status, 410);
    assert.equal(Object.hasOwn(await gone.json(), 'cookie'), false);
  }
});

test('catalog check credentials cannot resolve playback or become ordinary user credentials', async () => {
  const previous = process.env.NMTS_AUDIO_METADATA_TOKEN_SHA256;
  const code = 'fixture-metadata-only-access-code-0001';
  process.env.NMTS_AUDIO_METADATA_TOKEN_SHA256 = createHash('sha256').update(code).digest('hex');
  try {
    const { verifyAudio } = require('../verify');
    assert.equal(await verifyAudio('Bearer ' + code, 'browse'), 200);
    for (const op of ['access', 'play', 'chapters', 'album', 'search', 'ranks', undefined]) {
      assert.equal(await verifyAudio('Bearer ' + code, op), 403);
    }
    assert.equal(await verifyAudio(undefined, 'browse'), 401);
  } finally {
    if (previous === undefined) delete process.env.NMTS_AUDIO_METADATA_TOKEN_SHA256;
    else process.env.NMTS_AUDIO_METADATA_TOKEN_SHA256 = previous;
  }
});
