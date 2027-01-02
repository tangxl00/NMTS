'use strict';

// Authorized provider contract only. Provider credentials stay in the cloud runtime.
const operations = new Set(['access', 'search', 'browse', 'ranks', 'album', 'chapters', 'play']);
const diagnosticCodes = new Set(['ACCESS_REQUIRED', 'ACCESS_SCOPE_DENIED',
  'UPSTREAM_ACCESS_DENIED', 'PLAYBACK_URL_UNAVAILABLE', 'UPSTREAM_UNAVAILABLE']);
const fields = ['albumId', 'title', 'author', 'teller', 'coverUrl', 'intro', 'category',
  'categoryId', 'type', 'typeId', 'status', 'chapterCount', 'updatedAt', 'playCount', 'available'];
const fail = (status, code = 'UPSTREAM_UNAVAILABLE') => {
  throw Object.assign(new Error('音源服务暂不可用'), { status, code });
};
const clean = (value, keys) => Object.fromEntries(keys.filter(k =>
  value && ['string', 'number', 'boolean'].includes(typeof value[k])).map(k => [k, value[k]]));
const album = value => {
  if (!Number.isSafeInteger(value?.albumId) || value.albumId <= 0 ||
      typeof value.title !== 'string' || !value.title.trim()) fail(502);
  return { ...clean(value, fields), source: 'ximalaya_fm' };
};
const list = value => Array.isArray(value) && value.length <= 12000 ? value : fail(502);

function safeURL(raw, allowedHosts) {
  try {
    const u = new URL(raw);
    if (u.protocol !== 'https:' || u.username || u.password || u.port || u.hash ||
        !allowedHosts.some(host => host.startsWith('*.')
          ? u.hostname.endsWith('.' + host.slice(2))
          : u.hostname === host)) fail(502);
    return u.href;
  } catch { fail(502); }
}

function project(op, data, hosts) {
  if (op === 'play') {
    if (typeof data?.url !== 'string' || !data.url.trim()) fail(502, 'PLAYBACK_URL_UNAVAILABLE');
    return { url: safeURL(data.url, hosts) };
  }
  if (op === 'album') return { album: data.album ? album(data.album) : null };
  if (op === 'ranks') return { boards: list(data.boards).map(board => ({
    ...clean(board, ['title', 'subtitle']), albums: list(board.albums).map(album)
  })).filter(board => board.albums.length) };
  if (op === 'chapters') return { items: list(data.items).map(row => {
    if (!Number.isSafeInteger(row?.chapterId) || row.chapterId <= 0 ||
        !Number.isSafeInteger(row.index) || row.index < 0 ||
        typeof row.title !== 'string' || !row.title.trim()) fail(502);
    return clean(row, ['chapterId', 'index', 'title', 'durationSec', 'isPaid']);
  }) };
  return { items: list(data.items).map(album), hasMore: data.hasMore === true };
}

exports.createAudioHandler = function ({
  env = process.env, request = globalThis.fetch, verify = require('./verify').verify
} = {}) {
  let active = 0;
  const nativeProvider = require('./ximalaya').createXimalayaProvider({ env, request });
  return async (req, res) => {
    let acquired = false;
    const send = (status, data) => {
      res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8',
        'Cache-Control': 'private, no-store', 'X-Content-Type-Options': 'nosniff' });
      res.end(JSON.stringify(data));
    };
    try {
      if (req.method !== 'GET') return send(405, { error: '仅支持读取' });
      const incoming = new URL(req.url, 'https://nmts.invalid');
      const op = incoming.pathname.slice('/audio/v1/'.length);
      if (!operations.has(op)) return send(404, { error: '未知接口' });
      // Anonymous mode is explicitly opt-in and can never use a platform Cookie.
      const publicRequest = op !== 'access' && env.NMTS_AUDIO_PROVIDER === 'ximalaya' && env.NMTS_AUDIO_PUBLIC === '1' &&
        !env.NMTS_AUDIO_COOKIE && req.headers.authorization === undefined;
      const status = publicRequest ? 200 : await verify(req.headers.authorization, op);
      if (status !== 200) return send([401, 403].includes(status) ? status : 503, {
        error: status === 403 ? '当前接入授权不允许此操作' : '需要有效登录',
        code: status === 403 ? 'ACCESS_SCOPE_DENIED' : status === 401 ? 'ACCESS_REQUIRED' : 'UPSTREAM_UNAVAILABLE'
      });
      // Verify the caller's service scope only. This does not inspect provider sessions,
      // content entitlements or playback URLs, and metadata-only codes remain browse-only.
      if (op === 'access') {
        if (incoming.search) fail(400);
        return send(200, { access: 'personal' });
      }
      if (active >= 16) return send(429, { error: '请稍后重试' });
      active++; acquired = true;
      const upstream = env.NMTS_AUDIO_UPSTREAM;
      const token = env.NMTS_AUDIO_TOKEN || '';
      const cookie = env.NMTS_AUDIO_COOKIE || '';
      const builtin = env.NMTS_AUDIO_PROVIDER === 'ximalaya';
      if (!builtin && (!upstream || !token)) return send(503, { error: '云端音源尚未配置', code: 'UPSTREAM_UNAVAILABLE' });
      if (/[\r\n\0]/.test(token + cookie)) fail(503);
      const query = new URLSearchParams();
      const permitted = new Set(['q', 'page', 'category', 'subcategory', 'albumId', 'chapterId']);
      const seen = new Set();
      for (const [key, value] of incoming.searchParams) {
        if (!permitted.has(key) || seen.has(key) || value.length > 256 || /[\r\n\0]/.test(value)) fail(400);
        seen.add(key);
        if (['category', 'albumId', 'chapterId', 'page'].includes(key) &&
            (!/^[1-9][0-9]{0,14}$/.test(value) || !Number.isSafeInteger(Number(value)))) fail(400);
        query.set(key, value);
      }
      if (op === 'browse' && !seen.has('category')) fail(400);
      if (['album', 'chapters'].includes(op) && !seen.has('albumId')) fail(400);
      if (op === 'play' && !seen.has('chapterId')) fail(400);
      let data;
      if (builtin) {
        data = await nativeProvider(op, query);
      } else {
      const base = new URL(upstream);
      if (base.protocol !== 'https:' || base.username || base.password || base.search || base.hash || base.port) fail(503);
      const url = new URL(base.href.replace(/\/?$/, '/') + op);
      url.search = query.toString();
      const response = await request(url, { method: 'GET', redirect: 'error',
        signal: AbortSignal.timeout(10000), cache: 'no-store',
        headers: { Accept: 'application/json', Authorization: 'Bearer ' + token,
          ...(cookie ? { Cookie: cookie } : {}) } });
      if (!response.ok) {
        const denied = [401, 403].includes(response.status);
        return send(denied ? 403 : 502, { error: denied ? '上游内容服务拒绝了请求' : '内容服务暂不可用',
          code: denied ? 'UPSTREAM_ACCESS_DENIED' : 'UPSTREAM_UNAVAILABLE' });
      }
      const chunks = []; let bytes = 0;
      for await (const chunk of response.body) {
        bytes += chunk.length;
        if (bytes > 4 * 1024 * 1024) fail(502);
        chunks.push(chunk);
      }
      data = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      }
      const hosts = builtin ? ['xmcdn.com', '*.xmcdn.com'] :
        (env.NMTS_AUDIO_MEDIA_HOSTS || '').split(',').map(s => s.trim()).filter(Boolean);
      const payload = project(op, data, hosts);
      const serialized = JSON.stringify(payload);
      // Reject credential echoes even if upstream embeds one in an allowed field or URL.
      const cookieValues = cookie.split(';').filter(part => part.includes('='))
        .map(part => part.slice(part.indexOf('=') + 1).trim()).filter(value => value.length >= 8);
      const secrets = [token, cookie, ...cookieValues, req.headers.authorization?.slice(7)].filter(Boolean);
      if (secrets.some(secret => [secret, encodeURIComponent(secret), Buffer.from(secret).toString('base64')]
        .some(value => serialized.includes(value)))) fail(502);
      return send(200, payload);
    } catch (error) {
      return send(error.status || 503, { error: '音源服务暂不可用',
        code: diagnosticCodes.has(error.code) ? error.code : 'UPSTREAM_UNAVAILABLE' });
    } finally {
      if (acquired) active--;
    }
  };
};
