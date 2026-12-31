const labels = new Map(Object.entries({
  tingyou: '听友', tingyou_web: '听友网页版', bili: 'B站', ytysxs: '悦听',
  qingting: '蜻蜓', wuyu_qingting: '蜻蜓', xm_rss: '喜马拉雅', lizhi_rss: '荔枝',
  ximalaya_fm: '喜马拉雅FM',
  tingyou_qingting: '听友 · 蜻蜓',
  import: '导入', children: '儿童', PAID: '付费限制', NETWORK: '网络错误',
  PLAYBACK: '播放异常', cloud: '更新服务', github: 'GitHub', proxy: '备用线路',
  timeout: '超时', network: '网络错误', parse: '解析失败', http_403: 'HTTP 403',
  http_4xx: '其他 4xx', http_5xx: '服务端 5xx', other: '其他', unknown: '未知'
}));
const validDate = s => typeof s === 'string' && /^\d{4}-\d\d-\d\d$/.test(s) &&
  Number.isFinite(Date.parse(s)) && new Date(s).toISOString().slice(0, 10) === s;
const obj = o => o && typeof o === 'object' && !Array.isArray(o);
const count = n => Number.isSafeInteger(n) && n >= 0 ? n : null;
const offset = (day, n) => new Date(Date.parse(day) + n * 86400000).toISOString().slice(0, 10);
const version = s => typeof s === 'string' && /^v?\d{1,5}\.\d{1,5}\.\d{1,5}$/.test(s)
  ? 'v' + s.replace(/^v/, '') : null;
const sum = rows => rows.reduce((a, row) => a + row.value, 0);
const short = day => day.slice(5).replace('-', '/');
function rows(entries, format = key => labels.get(key) || '其他') {
  const totals = new Map();
  for (const entry of entries) {
    if (!obj(entry)) continue;
    for (const [key, n] of Object.entries(entry)) {
      const name = format(key);
      if (name && count(n) !== null) totals.set(name, (totals.get(name) || 0) + n);
    }
  }
  return Array.from(totals, ([name, value]) => ({ name, value })).sort((a, b) => b.value - a.value);
}

export function parseImport(input) {
  const stats = obj(input) && Object.hasOwn(input, 'stats') ? input.stats : input;
  if (!obj(stats) || !validDate(stats.todayDate) || stats.error || stats.degraded ||
      !['dau', 'newDevices', 'totalDevices', 'active7d'].some(k => count(stats[k]) !== null)) {
    throw new Error('缺少有效的设备数据或日期');
  }
  return stats;
}

export function overview(input) {
  const stats = parseImport(input);
  const day = stats.todayDate;
  const dates = Array.from({ length: 7 }, (_, i) => offset(day, i - 6));
  const dau = count(stats.dau), newDevices = count(stats.newDevices);
  const since = validDate(stats.deviceStatsSince) ? stats.deviceStatsSince : null;
  const byDate = new Map();
  for (const t of Array.isArray(stats.deviceTrend) ? stats.deviceTrend : []) {
    if (obj(t) && dates.includes(t.date) && count(t.active) !== null &&
        count(t.newDevices) !== null && t.newDevices <= t.active) {
      byDate.set(t.date, { date: t.date, active: t.active, newDevices: t.newDevices });
    }
  }
  const usage = obj(stats.usage) && !stats.usage.error ? stats.usage : {};
  const days = dates.map(date => usage.days?.[date]).filter(obj);
  const dimension = key => rows(days.map(d => d[key]));
  const sources = dimension('sourcePlays');
  const playback = dimension('playFailures');
  const versions = rows([usage.versions], version);
  const calls = Array.from({ length: 14 }, (_, i) => offset(day, i - 13))
    .filter(d => count(stats.days?.[d]) !== null).reverse()
    .map(d => ({ name: short(d), value: stats.days[d] }));
  return {
    day, since, dau, newDevices, totalDevices: count(stats.totalDevices),
    returning: dau !== null && newDevices !== null && dau >= newDevices ? dau - newDevices : null,
    active7d: since && since > dates[0] ? null : count(stats.active7d),
    trend: dates.map(date => byDate.get(date)).filter(Boolean),
    sources, versions, latest: version(stats.latestVersion), calls,
    plays: days.some(d => obj(d.sourcePlays)) ? sum(sources) : null,
    failures: days.some(d => obj(d.playFailures)) ? sum(playback) : null,
    network: days.some(d => count(d.networkFailures) !== null)
      ? days.reduce((a, d) => a + (count(d.networkFailures) ?? 0), 0) : null,
    playback, reasons: dimension('networkFailureReasons'), channels: dimension('networkFailureSources'),
    updatedAt: stats.updatedAt, usageAt: usage.updatedAt, usageFailed: Boolean(stats.usage?.error)
  };
}

// The model only passes fixed labels, normalized dates, numbers and versions into the markup.
const format = n => n === null ? '—' : n.toLocaleString('zh-CN');
function time(value) {
  if (typeof value !== 'string' || !Number.isFinite(Date.parse(value))) return '暂无时间';
  return new Date(value).toLocaleString('zh-CN', {
    timeZone: 'Asia/Shanghai', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', hourCycle: 'h23'
  });
}
const empty = '<p class="empty">暂无数据</p>';
function bars(records) {
  if (!records.length) return empty;
  const maximum = records.reduce((max, item) => Math.max(max, item.value), 1);
  const total = sum(records);
  return records.map(({ name, value }) =>
    '<div class="barrow"><span>' + name + '</span><span class="rail"><i style="width:' +
    (value * 100 / maximum) + '%"></i></span><b>' + format(value) + '</b><small>' +
    (total ? (value * 100 / total).toFixed(1) + '%' : '—') + '</small></div>').join('');
}

function chart(m) {
  if (!m.trend.length) return empty;
  const max = Math.max(1, ...m.trend.map(t => t.active));
  const bars = m.trend.map(t => {
    const caption = short(t.date) + '，新增 ' + t.newDevices + '，回访 ' + (t.active - t.newDevices);
    return '<div class="column" tabindex="0" aria-label="' + caption + '">' +
      '<span class="tip">' + caption + '</span><b>' + format(t.active) +
      '</b><div class="stack" style="height:' + (t.active * 78 / max) +
      '%"><i style="height:' + (t.newDevices * 100 / (t.active || 1)) + '%"></i></div><small>' +
      (m.day === t.date ? '今天' : short(t.date)) + '</small></div>';
  }).join('');
  return '<div class="legend"><span>新增</span><span>回访</span></div>' +
    '<div class="plot">' + bars + '</div><small>每台设备每天只计一次，今天的数据还在更新。</small>';
}

function card(title, note, inner) {
  return '<section class="box"><div class="cardtitle"><h2>' + title + '</h2>' +
    note + '</div>' + inner + '</section>';
}

const seven = '<small>近 7 天</small>';
function summary(m) {
  const values = [
    ['今日活跃设备', m.dau, m.returning === null ? '按设备去重' : '其中 ' + format(m.returning) + ' 台回访'],
    ['今日新增设备', m.newDevices, '首次记录到的设备'],
    ['近 7 天活跃设备', m.active7d, m.active7d === null ? '暂无完整数据' : short(offset(m.day, -6)) + ' 至今天，跨天去重'],
    ['累计设备', m.totalDevices, m.since ? '自 ' + short(m.since) + ' 起去重' : '历史记录去重']
  ];
  const metrics = values.map(([title, n, note]) => '<div><h3>' + title + '</h3><strong>' +
    format(n) + '</strong><small>' + note + '</small></div>').join('');
  const brief = (name, total, list) => '<div class="event"><span>' + name +
    '</span><small>' + list.slice(0, 3).map(row => row.name + ' ' + format(row.value) + ' 次').join(' · ') +
    '</small><b>' + format(total) + (total === null ? '' : ' 次') + '</b></div>';
  const latest = m.latest || m.versions[0]?.name;
  const versions = [latest, ...m.versions.map(v => v.name).filter(v => v !== latest)].filter(Boolean);
  const preview = versions.slice(0, 2).map(name => {
    const row = m.versions.find(v => v.name === name);
    return '<div class="event"><b>' + name + '</b>' +
      (name === m.latest ? '<em>最新版</em>' : '') + '<span>' +
      (row ? '累计 ' + format(row.value) + ' 次' : '暂无上报') + '</span></div>';
  }).join('');
  return '<div class="box numbers">' + metrics + '</div><div class="grid">' +
    card('每日活跃设备', seven, chart(m)) +
    card('音源播放上报', seven, m.plays === null ? empty :
      '<p>共收到 ' + format(m.plays) + ' 次播放上报</p>' + bars(m.sources) +
      '<small>含恢复播放，实际播放成功次数可能不同。</small>') +
    card('运行诊断', '<button data-go="errors">近 7 天 · 查看详情</button>',
      brief('更新检查网络失败', m.network, m.reasons) + brief('播放失败上报', m.failures, m.playback)) +
    card('版本上报次数', '<button data-go="versions">查看全部</button>', preview || empty) +
    '</div>';
}

function render(m, page) {
  if (page === 'versions') {
    return card('版本上报次数', '<small>累计</small>',
      '<p>每次收到用量报告计一次。同一台设备可以上报多次。</p>' + bars(m.versions));
  }
  if (page === 'errors') {
    return '<div class="grid equal">' + card('更新检查失败原因', seven, bars(m.reasons)) +
      card('失败的更新线路', seven, bars(m.channels)) + card('播放失败原因', seven, bars(m.playback)) +
      card('检查更新请求次数', '<small>近 14 天</small>', bars(m.calls)) + '</div>';
  }
  return summary(m);
}

export function mountDashboard({ signal, fetchStats, fetchSources }) {
  if (signal.aborted) return;
  const el = id => document.getElementById(id);
  if (fetchSources) sourceEditor(el, signal, fetchSources);
  const tabs = [...el('dashboard').querySelectorAll('[data-tab]')];
  const result = el('results'), refresh = el('fetchBtn'), file = el('importBtn');
  const dialog = el('importDialog'), input = el('jsonInput'), explain = el('explain');
  const status = el('status');
  const headings = { summary: '设备概览', versions: '版本分析', errors: '运行诊断' };
  let page = 'summary', model = null, imported = false;
  function draw() {
    el('heading').textContent = headings[page];
    for (const button of tabs) button.setAttribute('aria-pressed', String(button.dataset.tab === page));
    if (!model) return;
    el('timestamp').textContent = (imported ? '离线数据 · ' : '') + model.day + ' · 北京时间';
    result.innerHTML = render(model, page) + '<footer></footer>';
    result.querySelector('footer').textContent = '设备数据更新于 ' + time(model.updatedAt) +
      '，播放、诊断与版本数据更新于 ' + time(model.usageAt) + '。卸载重装可能重复计数。';
  }

  async function load() {
    if (refresh.disabled) return;
    refresh.disabled = file.disabled = true;
    status.textContent = '正在读取数据…';
    try {
      const data = await fetchStats();
      if (signal.aborted) return;
      model = overview(data);
      imported = false;
      draw();
      status.textContent = model.usageFailed ? '用量服务暂不可用，设备数据已更新。' : '';
    } catch {
      if (signal.aborted) return;
      status.textContent = model ? '刷新失败，已保留上次显示的数据。' : '读取失败，请检查网络后重试。';
    } finally {
      if (!signal.aborted) refresh.disabled = file.disabled = false;
    }
  }
  function listen(node, type, fn) { node.addEventListener(type, fn, { signal }); }
  listen(el('dashboard'), 'click', event => {
    const button = event.target.closest('[data-tab], [data-go]');
    if (!button) return;
    page = button.dataset.tab || button.dataset.go;
    draw();
    tabs.find(b => b.dataset.tab === page)?.focus();
  });
  listen(refresh, 'click', load);
  listen(el('instructions'), 'click', () => explain.showModal());
  listen(file, 'click', () => { dialog.showModal(); input.focus(); });
  listen(el('cancel'), 'click', () => dialog.close());
  listen(dialog, 'close', () => { input.value = ''; el('importError').textContent = ''; });
  listen(el('importForm'), 'submit', event => {
    event.preventDefault();
    try {
      model = overview(JSON.parse(input.value));
      imported = true;
      dialog.close();
      draw();
      status.textContent = '正在查看导入数据，刷新后返回实时数据。';
    } catch {
      el('importError').textContent = '请检查 JSON 格式、日期和设备数据。';
    }
  });
  signal.addEventListener('abort', () => {
    model = null;
    input.value = '';
    dialog.close();
    explain.close();
    result.replaceChildren();
  }, { once: true });
  load();
}

function sourceEditor(el, signal, request) {
  const dialog = el('sourcesDialog'), open = el('sourceBtn'), list = el('sourceRows');
  const status = el('sourceMessage'), save = el('sourceSave'), rollback = el('sourceRollback');
  const add = el('sourceAdd'), reload = el('sourceReload');
  let current, canRollback = false, busy = false, dirty = false;
  open.hidden = false;
  function message(text, error = false) {
    status.textContent = text;
    status.classList.toggle('error-text', error);
  }
  function node(parent, tag, text) {
    const item = document.createElement(tag);
    if (text != null) item.textContent = text;
    parent.append(item);
    return item;
  }
  function field(parent, label, name, value, type = 'text') {
    const group = node(parent, 'label', label);
    const item = node(group, type === 'json' ? 'textarea' : type === 'select' ? 'select' : 'input');
    item.name = name;
    if (type === 'json') {
      item.className = name;
      item.value = JSON.stringify(value, null, 2);
    } else if (type === 'select') {
      item.add(new Option('喜马拉雅', 'xm_rss'));
      item.add(new Option('荔枝', 'lizhi_rss'));
      item.value = value;
    } else {
      item.type = type;
      if (type === 'checkbox') item.checked = value;
      else item.value = value;
    }
    return item;
  }
  function row(source, fresh = false) {
    const section = node(list, 'section');
    section.dataset.driver = source.driver;
    const fields = node(section, 'div');
    fields.className = 'sourceFields';
    field(fields, '启用', 'enabled', source.enabled, 'checkbox');
    field(fields, '显示名称', 'name', source.name).maxLength = 20;
    field(fields, '搜索顺序', 'searchOrder', source.searchOrder, 'number');
    field(fields, '发现顺序', 'discoverOrder', source.discoverOrder, 'number');
    field(fields, '唯一标识', 'id', source.id).readOnly = !fresh;
    if (source.driver === 'native') return;
    field(fields, '订阅平台', 'provider', source.provider, 'select').disabled = !fresh;
    if (fresh || source.id.startsWith('gw_')) {
      node(fields, 'button', '移除').onclick = () => {
        if (confirm('从清单移除此音源？已有书架将无法继续访问。')) {
          section.remove();
          dirty = true;
        }
      };
    }
    const details = node(section, 'details');
    details.open = fresh;
    node(details, 'summary', '编辑分类与书目 · ' + source.books.length + ' 个专辑');
    node(details, 'p', '按下方 JSON 格式增删条目。id 为公开专辑号，category 对应分类标识，reverse 控制是否倒序。封面限 HTTPS，喜马拉雅用 fdfs.xmcdn.com，荔枝用 cdn.lizhi.fm。');
    field(details, '分类 JSON', 'categories', source.categories, 'json');
    field(details, '专辑列表 JSON', 'books', source.books, 'json');
    return section;
  }
  function collect() {
    return [...list.children].map((section, index) => {
      const source = { driver: section.dataset.driver };
      for (const input of section.querySelectorAll('[name]')) {
        try {
          source[input.name] = input.type === 'checkbox' ? input.checked :
            input.type === 'number' ? input.valueAsNumber :
            input.tagName === 'TEXTAREA' ? JSON.parse(input.value) : input.value.trim();
        } catch {
          throw new Error('第 ' + (index + 1) + ' 个音源的分类或书目 JSON 格式有误');
        }
      }
      return source;
    });
  }
  async function sync(body) {
    if (busy) return;
    busy = true;
    list.inert = true;
    save.disabled = rollback.disabled = add.disabled = reload.disabled = true;
    message(body ? '正在发布…' : '正在读取清单…');
    try {
      const data = await request(body);
      if (signal.aborted) return;
      current = data.current;
      canRollback = data.canRollback;
      list.replaceChildren();
      current.sources.forEach(source => row(source));
      dirty = false;
      el('sourceTitle').textContent = '音源管理 · v' + current.revision;
      message(body ? '已发布 v' + current.revision : '顺序数字越小，位置越靠前。');
    } catch (error) {
      message(error.message || '请求失败，请重试', true);
    } finally {
      busy = false;
      list.inert = false;
      add.disabled = save.disabled = !current;
      rollback.disabled = !canRollback;
      reload.disabled = false;
    }
  }
  const discard = () => !busy && (!dirty || confirm('放弃尚未发布的修改？'));
  list.oninput = () => { dirty = true; };
  open.onclick = () => { dialog.showModal(); sync(); };
  el('sourceClose').onclick = () => { if (discard()) dialog.close(); };
  dialog.oncancel = e => { if (!discard()) e.preventDefault(); };
  reload.onclick = () => { if (discard()) sync(); };
  add.onclick = () => {
    const position = list.children.length;
    const section = row({ id:'gw_' + Date.now(), name:'新书单', driver:'gateway_v1', enabled:false,
      searchOrder:position, discoverOrder:position, provider:'xm_rss', categories:{novel:'小说'},
      books:[{id:0,title:'',teller:'',count:1,cover:'',category:'novel',reverse:true}] }, true);
    dirty = true;
    section.scrollIntoView({block:'start'});
    section.querySelector('[name=name]').focus();
  };
  save.onclick = () => {
    try {
      const sources = collect();
      if (confirm('将当前清单发布给所有新版用户？')) sync({revision:current.revision, sources});
    } catch (e) { message(e.message, true); }
  };
  rollback.onclick = () => {
    if (confirm('放弃未发布修改，并将上一版音源清单重新发布给所有新版用户？')) sync({revision:current.revision, rollback:true});
  };
  signal.addEventListener('abort', () => { dialog.close(); list.replaceChildren(); current = null; }, { once:true });
}
