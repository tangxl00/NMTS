'use strict';

// Normal catalog endpoints only. This adapter never decrypts a paid response or
// follows a content URL; playback returns only a URL supplied by the normal API.
const reject = (status, code = status === 403 ? 'UPSTREAM_ACCESS_DENIED' : 'UPSTREAM_UNAVAILABLE') => {
  throw Object.assign(new Error('内容服务暂不可用'), { status, code });
};
const text = value => String(value ?? '').replace(/<[^>]*>/g, '').trim().slice(0, 8192);
const number = value => Number.isFinite(Number(value)) && Number(value) >= 0
  ? Math.min(Number.MAX_SAFE_INTEGER, Math.trunc(Number(value))) : 0;
const id = value => {
  const parsed = Number(value);
  if (!Number.isSafeInteger(parsed) || parsed <= 0) reject(502);
  return parsed;
};
const rows = value => Array.isArray(value) && value.length <= 12000 ? value : reject(502);
const https = value => {
  if (typeof value !== 'string') return '';
  const raw = value.trim();
  if (raw.startsWith('//')) return 'https:' + raw;
  return raw.toLowerCase().startsWith('http://') ? 'https://' + raw.slice(7) : raw;
};
const playbackURL = value => {
  const raw = https(value);
  if (!raw || /[\\\u0000-\u001f\u007f]/.test(raw)) return '';
  try {
    const url = new URL(raw);
    if (url.protocol === 'https:' && !url.username && !url.password && !url.port && !url.hash &&
        (url.hostname === 'xmcdn.com' || url.hostname.endsWith('.xmcdn.com'))) return url.href;
  } catch {}
  return '';
};
const playbackFieldState = value => value === undefined ? 'missing' : value === null ? 'null'
  : typeof value !== 'string' ? 'non_string' : !value.trim() ? 'empty' : 'rejected';
const cover = value => {
  if (typeof value !== 'string') return '';
  let raw = value.trim();
  if (!raw || /[\\\u0000-\u001f\u007f]/.test(raw)) return '';
  // The normal catalog also returns protocol-relative and storage-relative
  // image paths. Keep the same CDN resolution as the original client adapter.
  if (raw.startsWith('//')) raw = 'https:' + raw;
  else if (!/^[A-Za-z][A-Za-z0-9+.-]*:/.test(raw)) {
    raw = 'https://imagev2.xmcdn.com/' + raw.replace(/^\/+/, '');
  }
  try {
    const url = new URL(https(raw));
    if (url.protocol === 'https:' && !url.username && !url.password && !url.port && !url.hash &&
        (url.hostname === 'xmcdn.com' || url.hostname.endsWith('.xmcdn.com'))) {
      // CDN processing suffixes can force a different image format. The source
      // image before ! is the established cross-platform cover contract.
      url.pathname = url.pathname.split('!')[0];
      return url.href;
    }
  } catch {}
  return '';
};
const book = row => ({
  albumId: id(row.albumId ?? row.id),
  title: text(row.albumTitle ?? row.title),
  author: text(row.albumUserNickName ?? row.anchorName ?? row.nickname ?? row.author),
  coverUrl: [row.albumCoverPath, row.cover_path, row.coverUrl, row.imgPath, row.cover]
    .map(cover).find(Boolean) || '',
  intro: text(row.shortIntro) || text(row.richIntro) || text(row.intro),
  chapterCount: number(row.albumTrackCount ?? row.tracksCount ?? row.tracks_count ?? row.trackCount ?? row.tracks),
  playCount: number(row.albumPlayCount ?? row.playCount ?? row.play),
  ...(row.isFinished === undefined ? {} : { status: number(row.isFinished) })
});

exports.createXimalayaProvider = function ({ env = process.env, request = globalThis.fetch,
  diagnostic = event => console.warn(JSON.stringify(event)) } = {}) {
  return async (operation, query) => {
    const deadline = AbortSignal.timeout(24000);
    const cookie = env.NMTS_AUDIO_COOKIE || '';
    if (/[\r\n\0]/.test(cookie)) reject(503);
    async function json(path, params = {}, mobile = false) {
      const url = new URL(path, mobile ? 'https://m.ximalaya.com' : 'https://www.ximalaya.com');
      for (const [key, value] of Object.entries(params)) url.searchParams.set(key, String(value));
      const response = await request(url, {
        method: 'GET', redirect: 'error', cache: 'no-store',
        signal: AbortSignal.any([deadline, AbortSignal.timeout(9000)]),
        headers: { Accept: 'application/json',
          'User-Agent': mobile
            ? 'ting_v3.0.3_c5(CFNetwork, iOS 16.2, iPhone13,4) ;xmly(lite)/3.0.3/ios_1'
            : 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36',
          Referer: mobile ? 'https://m.ximalaya.com/' : 'https://www.ximalaya.com/',
          ...(cookie ? { Cookie: cookie } : {}) }
      });
      if (!response.ok) reject([401, 403].includes(response.status) ? 403 : 502);
      const chunks = []; let bytes = 0;
      for await (const chunk of response.body) {
        bytes += chunk.length;
        if (bytes > 4 * 1024 * 1024) reject(502);
        chunks.push(chunk);
      }
      let data;
      try { data = JSON.parse(Buffer.concat(chunks).toString('utf8')); } catch { reject(502); }
      if (!data || typeof data !== 'object') reject(502);
      if (data.ret !== undefined && ![0, 200].includes(Number(data.ret))) {
        reject([401, 403].includes(Number(data.ret)) ? 403 : 502);
      }
      return data;
    }
    const page = Number(query.get('page') || 1);
    if (operation === 'browse') {
      const data = (await json('/revision/category/v2/albums', {
        categoryId: query.get('category'), pageNum: page, pageSize: 20, sort: 1,
        ...(query.get('subcategory') ? { metadataValues: query.get('subcategory') } : {})
      })).data;
      const items = rows(data?.albums).map(book);
      return { items, hasMore: data.total === undefined ? items.length === 20 : page * 20 < number(data.total) };
    }
    if (operation === 'search') {
      const keyword = query.get('q')?.trim();
      if (!keyword) reject(400);
      const data = (await json('/revision/search', { core: 'album', kw: keyword, page, rows: 20 })).data?.result?.response;
      const items = rows(data?.docs).map(book);
      return { items, hasMore: data.numFound === undefined ? items.length === 20 : page * 20 < number(data.numFound) };
    }
    if (operation === 'ranks') {
      const data = (await json('/revision/rank/v3/element', { rankingId: 100006, pageNum: page })).data;
      return { boards: rows(data?.rankList).map(row => ({
        title: text(row.title), subtitle: text(row.subtitle), albums: rows(row.albums).map(book)
      })) };
    }
    if (operation === 'album') {
      const data = (await json('/revision/album/v1/simple', { albumId: query.get('albumId') })).data;
      const info = data?.albumPageMainInfo;
      if (!info || typeof info !== 'object') reject(502);
      return { album: Object.keys(info).length
        ? book({ ...info, albumId: info.albumId ?? info.id ?? query.get('albumId') }) : null };
    }
    if (operation === 'chapters') {
      const items = new Map();
      // A hard deadline and bounded batches prevent a long album from silently
      // returning an incomplete chapter list when the cloud invocation expires.
      for (let first = 1; first <= 200; first += 3) {
        const pages = await Promise.allSettled(Array.from({ length: Math.min(3, 201 - first) }, async (_, offset) => {
          const data = (await json('/revision/play/v1/show', {
            id: query.get('albumId'), num: first + offset, size: 30, ptype: 0
          })).data;
          return rows(data?.tracksAudioPlay);
        }));
        for (const pageResult of pages) {
          if (pageResult.status !== 'fulfilled') throw pageResult.reason;
          const chunk = pageResult.value;
          let added = 0;
          for (const row of chunk) {
            const chapterId = id(row.trackId);
            if (items.has(chapterId)) continue;
            const order = number(row.index);
            items.set(chapterId, { chapterId, index: Math.max(0, order - 1),
              title: text(row.trackName) || '第' + (order || items.size + 1) + '集',
              durationSec: number(row.duration), isPaid: [true, 1, '1', 'true'].includes(row.isPaid ?? row.is_paid) });
            added++;
          }
          if (chunk.length < 30 || !added) {
            return { items: [...items.values()].sort((a, b) => a.index - b.index || a.chapterId - b.chapterId) };
          }
        }
      }
      reject(503);
    }
    if (operation === 'play') {
      const data = await json('/tracks/' + id(query.get('chapterId')) + '.json', {}, true);
      // Ordinary candidates are independent: an empty or unsafe higher-quality
      // entry must not hide a usable URL already supplied by the same response.
      const url = [data.play_path_64, data.play_path_32, data.play_path]
        .map(playbackURL).find(Boolean);
      // A missing ordinary URL does not establish whether a session, entitlement,
      // provider response format or content availability caused the omission.
      if (!url) {
        // Log only fixed state labels. Never include chapter IDs, titles, URLs,
        // response bodies, request headers or any part of a runtime credential.
        try {
          diagnostic({ event: 'nmts_playback_url_unavailable', provider: 'ximalaya',
            cookieConfigured: Boolean(cookie), fields: Object.fromEntries(
              ['play_path_64', 'play_path_32', 'play_path'].map(key => [key, playbackFieldState(data[key])])) });
        } catch {}
        reject(502, 'PLAYBACK_URL_UNAVAILABLE');
      }
      return { url };
    }
    reject(404);
  };
};
