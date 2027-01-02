'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { mkdtempSync, readFileSync, writeFileSync, rmSync, existsSync } = require('node:fs');
const { tmpdir } = require('node:os');
const { join } = require('node:path');
const { pathToFileURL } = require('node:url');
const { spawnSync } = require('node:child_process');

// These behavior checks execute the diagnostic entry point only on hosted CI.
assert.equal(process.env.GITHUB_ACTIONS, 'true', 'Run these checks in GitHub Actions.');
assert.equal(process.env.RUNNER_ENVIRONMENT, 'github-hosted', 'Use a GitHub hosted runner.');
assert.equal(process.env.GITHUB_REPOSITORY, 'tangxl00/NMTS');

const script = join(__dirname, 'diagnose_nmts_provider.mjs');
const privateMarker = 'fixture-private-provider-value-7816';
const title = 'Fixture private title 6419';
const categoryIds = [3, 12, 6, 9, 15];

// This preload replaces fetch completely. No fixture can delegate to the network.
// Extra albums and chapters let the tests observe sampling limits at the boundary.
const preload = String.raw`
import assert from 'node:assert/strict';
import { appendFileSync } from 'node:fs';
const marker = 'fixture-private-provider-value-7816';
const categories = new Set([3, 12, 6, 9, 15]);
const scenario = process.env.NMTS_FIXTURE_SCENARIO;
const bookTitle = process.env.NMTS_DIAGNOSE_BOOK;
const reply = (body, status = 200) => new Response(JSON.stringify(body), { status });
globalThis.fetch = async (input, init = {}) => {
  const url = new URL(String(input));
  const headers = new Headers(init.headers);
  appendFileSync(process.env.NMTS_FIXTURE_CALLS, JSON.stringify({
    href: url.href, method: init.method, redirect: init.redirect, cache: init.cache,
    headerNames: [...headers.keys()]
  }) + '\n');
  assert.equal(init.method, 'GET');
  assert.equal(init.redirect, 'error');
  assert.equal(init.cache, 'no-store');
  assert.equal(headers.has('cookie'), false);
  assert.equal(headers.has('authorization'), false);
  assert.equal(headers.get('accept'), 'application/json');
  assert.equal(url.protocol, 'https:');
  assert.equal(url.username, '');
  assert.equal(url.password, '');
  assert.equal(url.port, '');
  assert.equal(url.hash, '');
  if (url.origin === 'https://www.ximalaya.com' && url.pathname === '/revision/category/v2/albums') {
    const category = Number(url.searchParams.get('categoryId'));
    assert.ok(categories.has(category));
    assert.deepEqual(Object.fromEntries(url.searchParams), {
      categoryId: String(category), pageNum: '1', pageSize: '20', sort: '1'
    });
    if (scenario === 'failures' && category === 3) throw new TypeError(marker + ' network detail');
    return reply({ ret: 200, data: { albums: [1, 2, 3].map(n => ({
      albumId: category * 1000 + n, albumTitle: marker + ' album'
    })) } });
  }
  if (url.origin === 'https://www.ximalaya.com' && url.pathname === '/revision/search') {
    assert.equal(scenario, 'title');
    assert.deepEqual(Object.fromEntries(url.searchParams), { core: 'album', kw: bookTitle, page: '1', rows: '20' });
    return reply({ data: { result: { response: { docs: [
      { albumId: 9001, albumTitle: bookTitle + ' A' },
      { albumId: 9002, albumTitle: bookTitle + ' B' },
      { albumId: 9003, albumTitle: bookTitle + ' C' },
      { albumId: 9004, albumTitle: 'Unrelated fixture' }
    ] } } } });
  }
  if (url.origin === 'https://www.ximalaya.com' && url.pathname === '/revision/play/v1/show') {
    const albumId = Number(url.searchParams.get('id'));
    assert.ok(Number.isSafeInteger(albumId) && albumId > 0);
    assert.deepEqual(Object.fromEntries(url.searchParams), { id: String(albumId), num: '1', size: '30', ptype: '0' });
    if (scenario === 'failures' && albumId === 12001) return reply({ error: marker + ' HTTP detail' }, 503);
    return reply({ ret: 200, data: { tracksAudioPlay: [1, 2, 3].map(n => ({
      trackId: albumId * 100 + n, trackName: marker + ' chapter', isPaid: true, is_free: 1
    })) } });
  }
  if (url.origin === 'https://m.ximalaya.com' && /^\/tracks\/[1-9][0-9]*\.json$/.test(url.pathname)) {
    assert.equal(url.search, '');
    if (scenario === 'failures' && url.pathname === '/tracks/1200201.json') {
      throw new TypeError(marker + ' chapter network detail');
    }
    return reply({
      play_path_64: null,
      play_path: 'https://audio.xmcdn.com/' + marker + '.m4a?token=' + marker,
      data: { play_path_32: 'https://audio.xmcdn.com/' + marker + '-nested.m4a' },
      title: marker + ' private title', error: marker + ' raw response body',
      is_paid: true, is_free: false, isVipFirst: false,
      [marker]: marker
    });
  }
  throw new Error('Unexpected request blocked by fixture: ' + marker);
};
`;

function runScenario(scenario, compareCategories = true) {
  const directory = mkdtempSync(join(tmpdir(), 'nmts-provider-diagnostics-'));
  try {
    const preloadPath = join(directory, 'fixture.mjs');
    const callsPath = join(directory, 'calls.jsonl');
    const summaryPath = join(directory, 'summary.md');
    writeFileSync(preloadPath, preload);
    const result = spawnSync(process.execPath, ['--import', pathToFileURL(preloadPath).href, script], {
      env: {
        ...process.env, NODE_OPTIONS: '',
        NMTS_DIAGNOSE_BOOK: scenario === 'title' ? title : '',
        NMTS_DIAGNOSE_CATEGORIES: compareCategories ? '1' : '0',
        NMTS_FIXTURE_SCENARIO: scenario, NMTS_FIXTURE_CALLS: callsPath,
        GITHUB_STEP_SUMMARY: summaryPath,
        NMTS_AUDIO_COOKIE: privateMarker, NMTS_AUDIO_TOKEN: privateMarker, NMTS_AUDIO_CHECK_TOKEN: privateMarker
      },
      encoding: 'utf8', timeout: 30000, maxBuffer: 1024 * 1024
    });
    assert.ifError(result.error);
    assert.equal(result.signal, null, 'The fixture run must finish without termination.');
    const calls = existsSync(callsPath)
      ? readFileSync(callsPath, 'utf8').trim().split('\n').filter(Boolean).map(line => JSON.parse(line)) : [];
    const events = result.stdout.trim().split('\n').filter(Boolean).map(line => JSON.parse(line));
    const report = readFileSync(summaryPath, 'utf8');
    for (const output of [result.stdout, result.stderr, report]) {
      assert.ok(!output.includes(privateMarker), 'Do not expose fixture credentials, URLs, body text or dynamic keys.');
      assert.ok(!output.includes(title), 'Do not echo the requested or returned book title.');
      assert.ok(!output.includes('https://audio.xmcdn.com/'), 'Do not emit media addresses.');
    }
    for (const call of calls) {
      assert.equal(call.method, 'GET');
      assert.equal(call.redirect, 'error');
      assert.equal(call.cache, 'no-store');
      assert.ok(!call.headerNames.includes('cookie'));
      assert.ok(!call.headerNames.includes('authorization'));
      const url = new URL(call.href);
      assert.ok(['https://www.ximalaya.com', 'https://m.ximalaya.com'].includes(url.origin),
        'Only provider JSON origins may be requested, never a returned media URL.');
    }
    return { ...result, calls, events, report };
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
}

test('five-category diagnostics stay bounded, classify null independently and never fetch or expose media', () => {
  const result = runScenario('categories');
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.calls.length, 35, 'Five catalog pages, ten chapter pages and twenty track JSON requests.');
  const catalogCalls = result.calls.filter(call => new URL(call.href).pathname === '/revision/category/v2/albums');
  assert.deepEqual(catalogCalls.map(call => Number(new URL(call.href).searchParams.get('categoryId'))), categoryIds);
  const chapterCalls = result.calls.filter(call => new URL(call.href).pathname === '/revision/play/v1/show');
  assert.deepEqual(chapterCalls.map(call => Number(new URL(call.href).searchParams.get('id'))),
    [3001, 3002, 12001, 12002, 6001, 6002, 9001, 9002, 15001, 15002]);
  const tracks = result.events.filter(event => event.stage === 'track-shape');
  assert.equal(tracks.length, 20);
  for (const event of tracks) {
    assert.deepEqual(event.root, { play_path_64: 'null', play_path_32: 'missing', play_path: 'normal-media-url-present' });
    assert.deepEqual(event.data, { play_path_64: 'missing', play_path_32: 'normal-media-url-present', play_path: 'missing' });
  }
  assert.deepEqual(result.events.at(-1), {
    stage: 'summary', sampledChapters: 20, rootAddressResponses: 20, nestedAddressResponses: 20, failures: 0
  });
});

test('category, album and chapter failures are isolated and produce a redacted failing summary', () => {
  const result = runScenario('failures');
  assert.equal(result.status, 1, result.stderr);
  assert.equal(result.calls.length, 27);
  assert.deepEqual(result.events.filter(event => event.stage === 'failed').map(event => ({
    scope: event.scope, reason: event.reason
  })), [
    { scope: 'category', reason: 'network-or-response' },
    { scope: 'album', reason: 'http' },
    { scope: 'chapter', reason: 'network-or-response' }
  ]);
  assert.ok(result.events.some(event => event.stage === 'track-shape' && event.chapterId === 1200202),
    'A failed chapter must not hide the next chapter in the same album.');
  assert.deepEqual(result.events.filter(event => event.stage === 'category').map(event => event.categoryId), [12, 6, 9, 15]);
  assert.ok(result.events.some(event => event.stage === 'track-shape' && event.categoryId === 15),
    'Later categories must still be sampled after earlier failures.');
  assert.deepEqual(result.events.at(-1), {
    stage: 'summary', sampledChapters: 13, rootAddressResponses: 13, nestedAddressResponses: 13, failures: 3
  });
});

test('title-only diagnostics keep the existing search mode without enabling category sampling', () => {
  const result = runScenario('title', false);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.calls.length, 7);
  assert.equal(new URL(result.calls[0].href).pathname, '/revision/search');
  assert.deepEqual(result.events.find(event => event.stage === 'search'), { stage: 'search', matchingAlbums: 2 });
  assert.ok(result.events.every(event => event.stage !== 'category'));
  assert.deepEqual(result.events.filter(event => event.stage === 'chapters').map(event => event.albumId), [9001, 9002]);
  assert.deepEqual(result.events.at(-1), {
    stage: 'summary', sampledChapters: 4, rootAddressResponses: 4, nestedAddressResponses: 4, failures: 0
  });
});
