// Transport verification runs only on a GitHub hosted runner and never fetches audio.
import assert from 'node:assert/strict';
import { appendFile } from 'node:fs/promises';
import { resolveDeploymentBaseline, verifyDeployedHealth } from './nmts_deployment_baseline.mjs';
assert.equal(process.env.GITHUB_ACTIONS, 'true');
assert.equal(process.env.RUNNER_ENVIRONMENT, 'github-hosted');
assert.equal(process.env.GITHUB_REPOSITORY, 'tangxl00/NMTS');
const baseline = resolveDeploymentBaseline(process.env);
const expected = baseline.source;
const base = new URL(process.env.NMTS_CLOUD_BASE_URL);
assert.ok(base.protocol === 'https:' && !base.username && !base.password && !base.search && !base.hash);
const endpoint = path => new URL(base.href.replace(/\/?$/, '/') + path);
async function checkedFetch(stage, url, options = {}, timeout = 20000, inspect = response => response) {
  console.log('Checking ' + stage);
  for (let attempt = 1; attempt <= 3; attempt++) {
    try {
      const response = await fetch(url, { ...options, signal: AbortSignal.timeout(timeout) });
      return await inspect(response);
    } catch (error) {
      const transient = ['UND_ERR_CONNECT_TIMEOUT', 'UND_ERR_SOCKET', 'ETIMEDOUT', 'ECONNRESET', 'EAI_AGAIN']
        .includes(error.cause?.code) || error.name === 'TimeoutError';
      if (!transient || attempt === 3) {
        throw new Error('Transport check failed during ' + stage, { cause: error });
      }
      console.warn('Transient network failure during ' + stage + '; retry ' + (attempt + 1) + '/3');
      await new Promise(resolve => setTimeout(resolve, 1000 * attempt));
    }
  }
}
const request = async (path, method = 'GET') => checkedFetch(method + ' ' + path, endpoint(path), {
  method, redirect: 'error', cache: 'no-store',
  headers: { Accept: 'application/json' }
});
const health = await request('health');
assert.equal(health.status, 200);
const actualHealth = await health.json();
verifyDeployedHealth(actualHealth, baseline);
for (const method of ['GET', 'POST']) {
  const retired = await request('xmly-session', method);
  assert.equal(retired.status, 410);
  assert.equal(Object.hasOwn(await retired.json(), 'cookie'), false);
}
const unauthorized = await checkedFetch('invalid credential rejection', endpoint('audio/v1/browse?category=3'), {
  headers: { Authorization: 'Bearer invalid', Accept: 'application/json' },
  redirect: 'error', cache: 'no-store'
});
assert.equal(unauthorized.status, 401);
assert.ok(unauthorized.headers.get('cache-control')?.split(',').map(part => part.trim()).includes('no-store'));
const anonymous = await request('audio/v1/browse?category=3');
assert.equal(anonymous.status, 401, 'A configured private source must deny anonymous access');
const metadataToken = process.env.NMTS_AUDIO_CHECK_TOKEN;
assert.ok(metadataToken, 'Metadata-only check credential must be configured');
const capability = await checkedFetch('directory-only credential scope', endpoint('audio/v1/access'), {
  headers: { Authorization: 'Bearer ' + metadataToken, Accept: 'application/json' },
  redirect: 'error', cache: 'no-store'
});
assert.equal(capability.status, 403, 'Directory-only credentials must not validate as personal access');
assert.equal((await capability.json()).code, 'ACCESS_SCOPE_DENIED');
const browse = await checkedFetch('authorized directory metadata', endpoint('audio/v1/browse?category=3&page=1'), {
  headers: { Authorization: 'Bearer ' + metadataToken, Accept: 'application/json' },
  redirect: 'error', cache: 'no-store'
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
  await checkedFetch('catalog cover ' + (checkedCovers + 1), url,
    { redirect: 'error', cache: 'no-store' }, 30000, async image => {
      assert.equal(image.status, 200, 'Sampled cover image request must succeed');
      assert.ok(image.headers.get('content-type')?.toLowerCase().startsWith('image/'), 'Cover must have an image Content-Type');
      assert.ok(image.body, 'Cover image must contain a body');
      const reader = image.body.getReader();
      try {
        assert.ok((await reader.read()).value?.byteLength > 0, 'Cover image must contain bytes');
      } finally {
        await reader.cancel();
      }
    });
  checkedCovers++;
}
console.log('NMTS deployed transport, exact runtime identifier, retired cookie route and unauthorized browse passed.');
await appendFile(process.env.GITHUB_STEP_SUMMARY, [
  '## NMTS 云端部署验证', '', '预期线上标识：`' + expected + '`',
  '实际线上标识：`' + actualHealth.source + '`；基准模式：`' + baseline.mode + '`。',
  '历史部署 SHA：`' + (baseline.historicalSha || '未记录') + '`。',
  '检查代码提交：`' + process.env.GITHUB_SHA + '`（客户端更新不改变已部署后端）。',
  baseline.mode === 'runtime-marker'
    ? '维护者确认以现网标识为基准；本次只核对标识完全相同，尚未将该运行版本关联至 Git 源码提交或部署包字节。'
    : '健康接口返回的提交标识匹配；这不证明线上部署包字节与 Git 源码完全相同。',
  '独立函数健康检查、GET/POST 旧凭据接口 410、无效授权码被拒绝、响应禁止缓存：通过。',
  '匿名访问拒绝、目录专用凭据不能作为个人授权、目录 JSON 结构：通过。',
  '有声书首页封面：' + covers.length + '/' + catalog.items.length + '；抽样 ' + checkedCovers + ' 张图片的 HTTP、图片类型及非空响应：通过。',
  '未使用个人授权码，不请求播放地址或媒体；不证明个人摘要配置与真实播放成功。', ''
].join('\n'));
