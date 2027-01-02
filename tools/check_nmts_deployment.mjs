// Transport verification runs only on a GitHub hosted runner and never fetches audio.
import assert from 'node:assert/strict';
import { appendFile } from 'node:fs/promises';
const diagnosticFetch = globalThis.fetch;
globalThis.fetch = async (input, options) => {
  const target = new URL(input);
  const stage = target.hostname.endsWith('.xmcdn.com') ? 'cover image' : target.pathname;
  console.log('Transport request:', options?.method || 'GET', target.hostname, stage);
  try {
    const response = await diagnosticFetch(input, options);
    console.log('Transport response:', target.hostname, stage, response.status);
    return response;
  } catch (error) {
    console.log('Transport failure:', target.hostname, stage, error.name, error.cause?.code);
    throw error;
  }
};
assert.equal(process.env.GITHUB_ACTIONS, 'true');
assert.equal(process.env.RUNNER_ENVIRONMENT, 'github-hosted');
assert.equal(process.env.GITHUB_REPOSITORY, 'tangxl00/NMTS');
const expected = process.env.NMTS_DEPLOYED_SHA;
assert.match(expected, /^[a-f0-9]{40}$/);
const base = new URL(process.env.NMTS_CLOUD_BASE_URL);
assert.ok(base.protocol === 'https:' && !base.username && !base.password && !base.search && !base.hash);
const endpoint = path => new URL(base.href.replace(/\/?$/, '/') + path);
const request = async (path, method = 'GET') => fetch(endpoint(path), {
  method, redirect: 'error', cache: 'no-store', signal: AbortSignal.timeout(20000),
  headers: { Accept: 'application/json' }
});
const health = await request('health');
assert.equal(health.status, 200);
assert.deepEqual(await health.json(), { ok: true, service: 'nmts-cloud', source: expected });
for (const method of ['GET', 'POST']) {
  const retired = await request('xmly-session', method);
  assert.equal(retired.status, 410);
  assert.equal(Object.hasOwn(await retired.json(), 'cookie'), false);
}
const unauthorized = await fetch(endpoint('audio/v1/browse?category=3'), {
  headers: { Authorization: 'Bearer invalid', Accept: 'application/json' },
  redirect: 'error', cache: 'no-store', signal: AbortSignal.timeout(20000)
});
assert.equal(unauthorized.status, 401);
assert.ok(unauthorized.headers.get('cache-control')?.split(',').map(part => part.trim()).includes('no-store'));
const anonymous = await request('audio/v1/browse?category=3');
assert.equal(anonymous.status, 401, 'A configured private source must deny anonymous access');
const metadataToken = process.env.NMTS_AUDIO_CHECK_TOKEN;
assert.ok(metadataToken, 'Metadata-only check credential must be configured');
const capability = await fetch(endpoint('audio/v1/access'), {
  headers: { Authorization: 'Bearer ' + metadataToken, Accept: 'application/json' },
  redirect: 'error', cache: 'no-store', signal: AbortSignal.timeout(20000)
});
assert.equal(capability.status, 403, 'Directory-only credentials must not validate as personal access');
assert.equal((await capability.json()).code, 'ACCESS_SCOPE_DENIED');
const browse = await fetch(endpoint('audio/v1/browse?category=3&page=1'), {
  headers: { Authorization: 'Bearer ' + metadataToken, Accept: 'application/json' },
  redirect: 'error', cache: 'no-store', signal: AbortSignal.timeout(20000)
});
assert.equal(browse.status, 200);
const catalog = await browse.json();
assert.ok(Array.isArray(catalog.items), 'Authorized catalog response must contain an items array');
const covers = catalog.items.map(item => item.coverUrl).filter(value => typeof value === 'string' && value);
assert.ok(covers.length > 0, 'The live audiobook catalog must contain usable cover URLs');
let checkedCovers = 0;
for (const cover of [...new Set(covers)].slice(0, 3)) {
  const url = new URL(cover);
  assert.ok(url.protocol === 'https:' && !url.username && !url.password && !url.port && !url.hash);
  assert.ok(url.hostname === 'xmcdn.com' || url.hostname.endsWith('.xmcdn.com'));
  const image = await fetch(url, { redirect: 'error', cache: 'no-store', signal: AbortSignal.timeout(15000) });
  assert.equal(image.status, 200, 'Sampled cover image request must succeed');
  assert.ok(image.headers.get('content-type')?.toLowerCase().startsWith('image/'), 'Cover must have an image Content-Type');
  assert.ok(image.body, 'Cover image must contain a body');
  const reader = image.body.getReader();
  try {
    assert.ok((await reader.read()).value?.byteLength > 0, 'Cover image must contain bytes');
  } finally {
    await reader.cancel();
  }
  checkedCovers++;
}
console.log('NMTS deployed transport, source provenance, retired cookie route and unauthorized browse passed.');
await appendFile(process.env.GITHUB_STEP_SUMMARY, [
  '## NMTS 云端部署验证', '', '实际部署提交：`' + expected + '`',
  '检查代码提交：`' + process.env.GITHUB_SHA + '`（客户端更新不改变已部署后端）。',
  '独立函数健康检查、GET/POST 旧凭据接口 410、无效授权码被拒绝、响应禁止缓存：通过。',
  '匿名访问拒绝、目录专用凭据不能作为个人授权、目录 JSON 结构：通过。',
  '有声书首页封面：' + covers.length + '/' + catalog.items.length + '；抽样 ' + checkedCovers + ' 张图片的 HTTP、图片类型及非空响应：通过。',
  '未使用个人授权码，不请求播放地址或媒体；不证明个人摘要配置与真实播放成功。', ''
].join('\n'));
