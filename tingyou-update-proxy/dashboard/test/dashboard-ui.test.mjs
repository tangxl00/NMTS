import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { spawn } from 'node:child_process';

const read = file => readFileSync(new URL('../src/' + file, import.meta.url), 'utf8');
const page = '<!doctype html><html lang="zh-CN"><meta charset="utf-8">' +
  '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; style-src \'unsafe-inline\'; script-src \'unsafe-inline\'">' +
  '<style>' + read('dashboard.css') + read('auth.css') + '</style>' +
  '<main id="dashboard">' + read('dashboard.html') + '</main><script type="module">' +
  read('dashboard.js') + '\n' + String.raw`
  const main = document.getElementById('dashboard');
  const el = id => document.getElementById(id);
  const click = sel => document.querySelector(sel).click();
  const check = (condition, detail) => { if (!condition) throw new Error(detail); };
  const tick = () => new Promise(resolve => setTimeout(resolve, 1));
  const layout = () => check(document.documentElement.scrollWidth <= document.documentElement.clientWidth, 'layout overflow');
  (async () => {
    check(innerWidth === Number(window.name), 'unexpected viewport: ' + innerWidth);
    const d = '2027-01-07';
    const stats = {
      todayDate: d, dau: 8, newDevices: 5, totalDevices: 47, active7d: 36, latestVersion: 'v2.7.4',
      deviceStatsSince: '2026-12-18', days: { [d]: 134 },
      deviceTrend: Array.from({ length: 7 }, (_, i) => ({ date: '2027-01-0' + (i + 1), active: i+2, newDevices: 1 })),
      usage: { days: { [d]: { sourcePlays: { tingyou: 40, bili: 15, qingting: 1 }, networkFailures: 6,
        playFailures: { NETWORK: 2 }, networkFailureReasons: { timeout: 6 } } }, versions: { '2.7.3': 10 } }
    };
    let calls = 0;
    const controller = new AbortController();
    const requests = [];
    window.confirm = () => true;
    mountDashboard({ signal: controller.signal, fetchSources: async body => {
      requests.push(body);
      return {current:{revision:requests.length,sources:[{id:'bili',driver:'native',name:'B站',enabled:true,searchOrder:1,discoverOrder:0}]},canRollback:!!body};
    }, fetchStats: async () => {
      calls++;
      if (calls === 3) throw new Error('fixture failure');
      return stats;
    } });
    await tick();
    const values = () => [...main.querySelectorAll('.numbers strong')].map(node => node.textContent).join(',');
    check(calls === 1 && values() === '8,5,36,47', 'auto fetch');
    check(main.querySelectorAll('.column').length === 7, 'daily chart');
    check(main.querySelector('.rail i').offsetWidth > 0, 'source bar');
    check(!main.innerText.includes('收听时长') && !main.innerText.includes('示例'), 'sample contamination');
    const columns = getComputedStyle(main.querySelector('.numbers')).gridTemplateColumns.split(' ').length;
    check(columns === (innerWidth <= 760 ? 2 : 4), 'column count');
    layout();
    click('[data-go="versions"]');
    check(main.querySelector('.rail i').offsetWidth > 0, 'version bar');
    layout();
    click('[data-tab="errors"]');
    check(main.innerText.includes('超时'), 'diagnostics');
    layout();
    click('[data-tab="summary"]');
    click('#importBtn');
    el('jsonInput').value = JSON.stringify({ stats: {todayDate: d, dau: 1}, listening: {todayMs: 9999} });
    el('importForm').requestSubmit();
    await tick();
    check(values() === '1,—,—,—' && main.innerText.includes('离线数据'), 'import isolated');
    click('#fetchBtn');
    await tick();
    check(calls === 2 && values() === '8,5,36,47' && !main.innerText.includes('离线数据'), 'refresh');
    click('#fetchBtn');
    await tick();
    check(values() === '8,5,36,47' && el('status').textContent.includes('失败'), 'retain on error');
    click('#sourceBtn');
    await tick();
    check(el('sourceTitle').textContent.includes('v1'), 'catalog load');
    click('#sourceAdd');
    check(el('sourceRows').children.length === 2, 'new source');
    click('#sourceRows section:last-child button');
    el('sourceRows').querySelector('[name=name]').value = '测试名称';
    click('#sourceSave');
    await tick();
    check(requests[1].revision === 1 && requests[1].sources[0].name === '测试名称', 'source save');
    click('#sourceRollback');
    await tick();
    check(requests[2].revision === 2 && requests[2].rollback, 'source rollback');
    layout();
    click('#sourceClose');
    controller.abort();
    check(el('results').childElementCount === 0, 'logout');
    parent.document.body.setAttribute('data-result', 'passed');
  })().catch(e => parent.document.body.setAttribute('data-result', e.message));
</script></html>`;

// Observe the page's completion signal through DevTools. --dump-dom can finish
// when a fixed virtual-time budget expires before an iframe's module starts.
async function browserResult(file, dir) {
  const browser = spawn('google-chrome', [
    '--headless', '--disable-background-networking', '--no-first-run', '--disable-gpu',
    '--user-data-dir=' + join(dir, 'browser'), '--window-size=1360,1050',
    '--remote-debugging-pipe', '--no-startup-window'
  ], { stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'] });
  const exited = new Promise(resolve => browser.once('close', resolve));
  let stderr = '';
  browser.stderr.setEncoding('utf8').on('data', data => { stderr = (stderr + data).slice(-4000); });
  const pending = new Map();
  const listeners = new Set();
  let serial = 0;
  let buffer = '';
  const rejectPending = error => {
    for (const entry of pending.values()) entry.reject(error);
    pending.clear();
  };
  browser.once('error', rejectPending);
  browser.once('exit', code => rejectPending(new Error('Chrome exited ' + code + ': ' + stderr)));
  browser.stdio[3].on('error', rejectPending);
  browser.stdio[4].setEncoding('utf8').on('data', data => {
    buffer += data;
    let end;
    while ((end = buffer.indexOf('\0')) !== -1) {
      const message = JSON.parse(buffer.slice(0, end));
      buffer = buffer.slice(end + 1);
      if (message.id) {
        const entry = pending.get(message.id);
        if (!entry) continue;
        pending.delete(message.id);
        if (message.error) entry.reject(new Error(JSON.stringify(message.error)));
        else entry.resolve(message.result);
      } else {
        for (const listener of listeners) listener(message);
      }
    }
  });
  const request = (method, params = {}, sessionId) => new Promise((resolve, reject) => {
    const id = ++serial;
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error('DevTools timed out: ' + method + ': ' + stderr));
    }, 20000);
    pending.set(id, {
      resolve: value => { clearTimeout(timer); resolve(value); },
      reject: error => { clearTimeout(timer); reject(error); },
    });
    browser.stdio[3].write(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }) + '\0');
  });
  let cancelLoad = () => {};
  try {
    const { targetId } = await request('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await request('Target.attachToTarget', { targetId, flatten: true });
    await request('Page.enable', {}, sessionId);
    await request('Page.setLifecycleEventsEnabled', { enabled: true }, sessionId);
    const completedLoads = new Set();
    let expectedLoader;
    let finishLoad;
    const loaded = new Promise((resolve, reject) => {
      const timer = setTimeout(() => { listeners.delete(listener); reject(new Error('Dashboard page did not load')); }, 15000);
      finishLoad = () => { clearTimeout(timer); listeners.delete(listener); resolve(); };
      cancelLoad = finishLoad;
      const listener = message => {
        if (message.sessionId === sessionId && message.method === 'Page.lifecycleEvent' && message.params.name === 'load') {
          completedLoads.add(message.params.loaderId);
          if (message.params.loaderId === expectedLoader) finishLoad();
        }
      };
      listeners.add(listener);
    });
    const navigation = await request('Page.navigate', { url: pathToFileURL(file).href }, sessionId);
    if (navigation.errorText) throw new Error('Dashboard navigation failed: ' + navigation.errorText);
    expectedLoader = navigation.loaderId;
    if (completedLoads.has(expectedLoader)) finishLoad();
    await loaded;
    const value = await request('Runtime.evaluate', {
      expression: String.raw`new Promise(resolve => {
        let timer;
        const finish = result => { clearTimeout(timer); observer.disconnect(); resolve(result); };
        const read = () => {
          const value = document.body?.dataset.result;
          if (value && value !== 'running') finish(value);
        };
        const observer = new MutationObserver(read);
        observer.observe(document.body, { attributes: true, attributeFilter: ['data-result'] });
        timer = setTimeout(() => finish('Timed out waiting for dashboard completion'), 10000);
        read();
      })`,
      awaitPromise: true, returnByValue: true,
    }, sessionId);
    assert.equal(value.exceptionDetails, undefined, JSON.stringify(value.exceptionDetails));
    return value.result.value;
  } finally {
    cancelLoad();
    const force = setTimeout(() => browser.kill('SIGKILL'), 1000);
    if (browser.pid && browser.exitCode === null && browser.signalCode === null) {
      try { await request('Browser.close'); } catch {}
    }
    await exited;
    clearTimeout(force);
  }
}

for (const width of [360, 760, 800, 1200]) {
  test('dashboard renders, refreshes and cleans up at ' + width + 'px', { timeout: 45000 }, async t => {
    const dir = mkdtempSync(join(tmpdir(), 'device-dashboard-'));
    t.after(() => rmSync(dir, { recursive: true, force: true }));
    const file = join(dir, 'page.html');
    // Chrome may clamp the outer window on narrow screens. Give the dashboard
    // its own CSS viewport and verify the actual width in the frame.
    const srcdoc = page.replaceAll('&', '&amp;').replaceAll('"', '&quot;');
    writeFileSync(file, '<!doctype html><meta charset="utf-8"><body data-result="running">' +
      '<iframe name="' + width + '" width="' + width + '" height="950" srcdoc="' + srcdoc + '"></iframe>');
    assert.equal(await browserResult(file, dir), 'passed');
  });
}
