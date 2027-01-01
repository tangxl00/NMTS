// GitHub hosted runner only. Catalog metadata; never resolves or fetches audio.
import assert from 'node:assert/strict';
import { readFile, appendFile } from 'node:fs/promises';
if (process.env.GITHUB_ACTIONS !== 'true' || process.env.RUNNER_ENVIRONMENT !== 'github-hosted') {
  throw Error('Category checks must run on GitHub hosted Actions runners.');
}
const dart = await readFile(new URL('../android_app/lib/ios_style/ximalaya_catalog.dart', import.meta.url), 'utf8');
const swift = await readFile(new URL('../ios/tingshu/tingshu/Services/XimalayaCatalog.swift', import.meta.url), 'utf8');
const android = [...dart.matchAll(/XimalayaCategory\((\d+),\s*'([^']+)'[^\n]+/g)].map(m => ({
  id: m[1], name: m[2], subs: [...m[0].matchAll(/XimalayaSubCategory\('([^']+)'/g)].map(s => s[1])
}));
const ios = [...swift.matchAll(/XimalayaCategory\(id:\s*(\d+),\s*name:\s*"([^"]+)"[^\n]+/g)].map(m => ({
  id: m[1], name: m[2], subs: [...m[0].matchAll(/XimalayaSubCategory\(value:\s*"([^"]+)"/g)].map(s => s[1])
}));
assert.ok(android.length >= 20, 'Category parser must cover the full catalog.');
assert.deepEqual(ios, android, 'iOS and Android category IDs and subcategories must match.');
assert.equal(new Set(android.map(c => c.id)).size, android.length, 'Duplicate category ID.');
console.log('Catalog parity passed: ' + android.length + ' categories.');
const dartHidden = dart.match(/hiddenEmptyCategoryIds\s*=\s*<int>\{([^}]+)\}/)?.[1];
const swiftHidden = swift.match(/hiddenEmptyCategoryIds:\s*Set<Int>\s*=\s*\[([^\]]+)\]/)?.[1];
assert.ok(dartHidden && swiftHidden, 'Both catalogs must declare the empty-category visibility rule.');
const hiddenIds = [...dartHidden.matchAll(/\d+/g)].map(m => m[0]).sort();
assert.deepEqual([...swiftHidden.matchAll(/\d+/g)].map(m => m[0]).sort(), hiddenIds,
  'iOS and Android must hide the same empty categories.');
assert.ok(hiddenIds.every(id => android.some(c => c.id === id)), 'Hidden category must exist.');
const visible = android.filter(c => !hiddenIds.includes(c.id));
console.log('Visible catalog: ' + visible.length + ' main categories; hidden: ' + hiddenIds.length + '.');
const base = process.env.NMTS_CLOUD_BASE_URL?.trim();
const token = process.env.NMTS_AUDIO_CHECK_TOKEN?.trim();
const summary = ['## NMTS 分类目录检查', '', '提交：' + process.env.GITHUB_SHA,
  '双端完整分类结构一致：' + android.length + ' 个主分类。',
  '发现页展示 ' + visible.length + ' 个主分类，隐藏已复核为空的 ' + hiddenIds.length + ' 个主分类；双端规则一致。', ''];
const deployed = process.env.NMTS_DEPLOYED_SHA;
if (!base || !token || deployed !== process.env.GITHUB_SHA) {
  summary.push('真实云端分类请求：**未执行**（配置缺失或本次提交尚未部署）。',
    '只有已部署 SHA 与本次提交一致时才请求真实分类，避免把旧服务结果归到新提交。',
    '结构一致不代表本次重新确认了内容；界面隐藏规则依据已记录的成功分类检查。');
  console.log('Live category requests skipped: missing configuration or this source commit is not deployed.');
} else {
  const url = new URL(base);
  assert.ok(url.protocol === 'https:' && !url.username && !url.password && !url.search && !url.hash);
  assert.ok(!/[\r\n\0]/.test(token));
  const health = await fetch(new URL(url.href.replace(/\/?$/, '/') + 'health'), {
    redirect: 'error', cache: 'no-store', signal: AbortSignal.timeout(12000)
  });
  assert.equal(health.status, 200);
  assert.equal((await health.json()).source, process.env.GITHUB_SHA);
  summary.push('| 分类 | 结果 | 首页面专辑数 |', '| --- | --- | ---: |');
  let failures = 0;
  const checks = android.flatMap(c => [{ ...c, subcategory: '' },
    ...c.subs.map(subcategory => ({ ...c, subcategory }))]);
  const results = new Array(checks.length);
  let next = 0;
  async function worker() {
    while (next < checks.length) {
    const position = next++;
    const category = checks[position];
    const endpoint = new URL(url.href.replace(/\/?$/, '/') + 'audio/v1/browse');
    endpoint.searchParams.set('category', category.id);
    endpoint.searchParams.set('page', '1');
    if (category.subcategory) endpoint.searchParams.set('subcategory', category.subcategory);
    let result = '请求失败', count = '—';
    try {
      const response = await fetch(endpoint, { redirect: 'error', cache: 'no-store',
        headers: { Accept: 'application/json', Authorization: 'Bearer ' + token },
        signal: AbortSignal.timeout(12000) });
      if (response.ok) {
        const data = await response.json();
        if (!Array.isArray(data.items)) throw Error('Invalid category schema');
        count = data.items.length;
        result = count ? '有内容' : '空列表';
      } else { result = 'HTTP ' + response.status; failures++; }
    } catch { failures++; }
    const name = category.name + (category.subcategory ? '/' + category.subcategory : '');
    results[position] = '| ' + name + ' | ' + result + ' | ' + count + ' |';
    console.log(name + ': ' + result + ', count=' + count);
    await new Promise(resolve => setTimeout(resolve, 550));
    }
  }
  await Promise.all([worker(), worker()]);
  summary.push(...results);
  summary.push('', '只读取目录元数据，未解析播放地址或下载音频。空列表只代表该次首页响应。');
  if (failures) process.exitCode = 1;
}
if (process.env.GITHUB_STEP_SUMMARY) await appendFile(process.env.GITHUB_STEP_SUMMARY, summary.join('\n') + '\n');
