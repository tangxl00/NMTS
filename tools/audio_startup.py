"""Measure two public spoken-word endpoints, not app playback. GitHub-hosted Linux only."""

from contextlib import contextmanager
import gzip
from http.client import HTTPException, HTTPSConnection
import json
import os
import re
import signal
from statistics import median
import time
from urllib.parse import urljoin, urlsplit


BILI = 'B 站'
TINGYOU = '听友'
BVID = 'BV1FAqgBQE2Q'
ALBUM = 1774038097
BILI_API = 'https://api.bilibili.com/x/'
TINGYOU_API = 'https://tingyouba.com/listening-api/'
TIMEZONE = {'x-listening-timezone': 'Asia/Shanghai'}
MEDIA_HOSTS = {
    BILI: ('bilivideo.com', 'hdslb.com', 'akamaized.net'),
    TINGYOU: ('tingyouba.com', 'tingyou8.vip', 'fdhtbz.cn', 'tingyoufm.com', 'tingyou.fm'),
}
LIMIT = 64 * 1024
ROUNDS = 4


class StopSource(Exception):
    """Only fixed, non-sensitive messages may be logged."""


def permitted(url, hosts):
    if not isinstance(url, str) or not url.isascii() or re.search(r'[\x00-\x20\\\x7f]', url):
        return False
    parts = urlsplit(url)
    name = parts.hostname or ''
    return (parts.scheme == 'https' and parts.username is None and parts.port in (None, 443)
            and not parts.fragment and re.fullmatch(r'[a-z0-9.-]+', name)
            and any(name == host or name.endswith('.' + host) for host in hosts))


@contextmanager
def request(url, headers, body=None):
    # Fixed metadata endpoints; every dynamic media URL is checked before connection.
    parts = urlsplit(url)
    conn = HTTPSConnection(parts.hostname, timeout=8)
    try:
        path = parts.path or '/'
        if parts.query:
            path += '?' + parts.query
        conn.request('POST' if body else 'GET', path, body, {
            'User-Agent': 'Tingyou-PublicAudioTiming/1.0',
            'Accept-Encoding': 'identity', 'Connection': 'close', **headers,
        })
        with conn.getresponse() as response:
            if response.status >= 400:
                raise StopSource(f'HTTP {response.status}')
            yield response
    finally:
        conn.close()


def metadata(url, limit, headers, body=None):
    with request(url, {**headers, 'Accept-Encoding': 'gzip, identity'}, body) as response:
        if response.status != 200:
            raise StopSource(f'元数据 HTTP {response.status}')
        encoding = response.getheader('Content-Encoding', 'identity').lower()
        if encoding in ('gzip', 'x-gzip'):
            with gzip.GzipFile(fileobj=response) as gz:
                data = gz.read(limit + 1)
        elif encoding == 'identity':
            data = response.read(limit + 1)
        else:
            raise StopSource('不支持的元数据编码')
        if len(data) > limit:
            raise StopSource('元数据超过上限')
        return data.decode('utf-8')


def bili_data(path):
    info = json.loads(metadata(BILI_API + path, 1024 * 1024, {'Accept': 'application/json'}))
    code = info.get('code')
    if type(code) is not int:
        raise StopSource('缺少响应码')
    if code != 0:
        raise StopSource(f'接口返回码 {code}')
    if not isinstance(info.get('data'), dict):
        raise StopSource('接口未提供数据')
    return info['data']


def spoken_sample(source):
    # Keep the one-off identity/content check out of the directory-already-loaded timing.
    if source == TINGYOU:
        album = json.loads(metadata(f'{TINGYOU_API}album/{ALBUM}', 512 * 1024, TIMEZONE))
        if str(album.get('id')) != str(ALBUM) or album.get('available') is False:
            raise StopSource('专辑不匹配或不可用')
        labels = ' '.join(str(album.get(k) or '') for k in ('cat', 'type', 'title'))
        if (not re.search(r'评书|有声书|有声小说|朗读|朗诵', labels)
                or re.search(r'音乐|歌曲|演唱|伴奏|原声带', labels)):
            raise StopSource('专辑分类和标题无法确认为非音乐讲读')
        return 1

    video = bili_data(f'web-interface/view?bvid={BVID}')
    if video.get('bvid') != BVID or '故乡' not in video.get('title', ''):
        raise StopSource('作品标识或标题不匹配')
    labels = ' '.join(str(video.get(k) or '') for k in ('title', 'tname', 'desc'))
    if (not re.search(r'朗读|朗诵|诵读|有声书|有声小说|课文范读', labels)
            or re.search(r'歌曲|演唱|翻唱|原声带|音乐区', labels)
            or video.get('tname') in ('音乐', '音乐综合', '原创音乐', '演奏')):
        raise StopSource('作品元数据无法确认为非音乐朗读')
    first = next((p for p in video.get('pages', []) if p.get('page') == 1), {})
    cid = first.get('cid')
    if type(cid) is not int or cid <= 0:
        raise StopSource('缺少第一分 P 的 cid')
    return cid


def resolve(source, chapter):
    if source == TINGYOU:
        data = json.loads(metadata(TINGYOU_API + 'play', 128 * 1024, {
            'Content-Type': 'application/x-www-form-urlencoded',
            **TIMEZONE,
        }, f'album_id={ALBUM}&chapter_idx={chapter}'.encode('ascii')))
        return data.get('play_url') or data.get('playUrl')

    # Public unsigned endpoint only. Never fall back to video, login, signing or retries.
    data = bili_data(f'player/playurl?bvid={BVID}&cid={chapter}&fnval=16')
    tracks = (data.get('dash') or {}).get('audio')
    if not isinstance(tracks, list) or not tracks:
        raise StopSource('接口未提供独立 DASH 音频')
    for track in sorted(tracks, key=lambda t: int(t.get('bandwidth', 0)), reverse=True):
        if re.search(r'ec-?3', track.get('codecs', ''), re.I):
            continue
        url = track.get('baseUrl') or track.get('base_url')
        if permitted(url, MEDIA_HOSTS[BILI]):
            return url
    raise StopSource('无受支持的 HTTPS 音轨')


def read_prefix(source, url, start, timings):
    headers = {'Range': f'bytes=0-{LIMIT - 1}'}
    for hop in range(3):
        if not permitted(url, MEDIA_HOSTS[source]):
            raise StopSource('无允许的 HTTPS 媒体地址')
        with request(url, headers) as response:
            if response.status in (301, 302, 303, 307, 308) and response.getheader('Location'):
                url = urljoin(url, response.getheader('Location'))
                continue
            if response.status not in (200, 206):
                raise StopSource(f'媒体 HTTP {response.status}')
            if response.getheader('Content-Encoding', 'identity').lower() != 'identity':
                raise StopSource('不支持的媒体编码')
            mime = response.headers.get_content_type()
            if not (mime.startswith('audio/') or mime in ('video/mp4', 'application/octet-stream')):
                raise StopSource('内容不是音频流')
            if response.status == 206 and not response.getheader('Content-Range', '').startswith('bytes 0-'):
                raise StopSource('媒体起始位置异常')
            if not response.read(1):
                raise StopSource('空响应')
            timings['first'] = time.monotonic() - start
            # Never read an entire file if the server ignores Range. Discard each chunk.
            remaining = LIMIT - 1
            while remaining:
                received = len(response.read(min(8192, remaining)))
                if not received:
                    raise StopSource('不足 64 KiB')
                remaining -= received
            timings['prefix'] = time.monotonic() - start
            return
    raise StopSource('媒体重定向过多')


def timeout(*_):
    raise TimeoutError


def measure(source, chapters):
    timings = {}
    stage = '作品元数据 view' if source == BILI else '专辑元数据 album'
    try:
        if source not in chapters:
            signal.alarm(20)
            chapters[source] = spoken_sample(source)
        stage = '播放地址 playurl' if source == BILI else '播放地址 play'
        signal.alarm(20)
        start = time.monotonic()
        url = resolve(source, chapters[source])
        if not url:
            raise StopSource('接口未提供播放地址')
        if not permitted(url, MEDIA_HOSTS[source]):
            raise StopSource('无允许的 HTTPS 媒体地址')
        timings['resolve'] = time.monotonic() - start
        stage = '媒体首字节'
        read_prefix(source, url, start, timings)
        return timings, None
    except StopSource as exc:
        error = str(exc)
    except TimeoutError:
        error = '超时'
    except (OSError, HTTPException, EOFError):
        error = '连接或传输失败'
    except json.JSONDecodeError:
        error = '未返回有效 JSON'
    except (ValueError, TypeError, KeyError, AttributeError, RecursionError):
        error = '公开数据格式不匹配'
    finally:
        signal.alarm(0)
    if 'first' in timings:
        stage = '媒体首 64 KiB'
    return timings, f'{stage}：{error}'


def stage_median(samples, key):
    times = [sample[key] * 1000 for sample in samples if key in sample]
    return f'{median(times):.1f} (n={len(times)})' if times else '—'


def main():
    if (os.getenv('GITHUB_ACTIONS'), os.getenv('RUNNER_ENVIRONMENT'), os.getenv('RUNNER_OS')) != (
            'true', 'github-hosted', 'Linux'):
        raise SystemExit('Only for GitHub-hosted Linux runners')
    signal.signal(signal.SIGALRM, timeout)
    report = [
        '## 公开朗读样本：网络耗时（毫秒）',
        '提交：' + os.environ['GITHUB_SHA'], '',
        f'B 站《故乡》{BVID} 第 1 分 P：匿名 playurl；听友 {ALBUM} 第 1 集：匿名 play。',
        '先检查朗读或评书元数据，目录和分 P 查询不计时。同一工作机交替先后，每次新建连接。',
        '后两列从发起播放地址解析开始计时。样本不同，B 站使用公开无签名接口，和应用路径有差异。',
        '未测应用缓存、播放器缓冲、解码或真机出声。', '',
        '|轮|来源|结果|地址解析|媒体首字节|累计首字节|累计 64 KiB|',
        '|---|---|---|---:|---:|---:|---:|',
    ]
    stopped = set()
    chapters = {}
    samples = {BILI: [], TINGYOU: []}
    pairs = []
    for i in range(ROUNDS):
        row = {}
        for source in ((BILI, TINGYOU) if i % 2 == 0 else (TINGYOU, BILI)):
            if source in stopped:
                continue
            values, error = measure(source, chapters)
            if 'first' in values:
                values['cdn'] = values['first'] - values['resolve']
            samples[source].append(values)
            if error:
                stopped.add(source)
            else:
                row[source] = values
            cells = [f'{values[k] * 1000:.1f}' if k in values else '—'
                     for k in ('resolve', 'cdn', 'first', 'prefix')]
            report.append(f"|{i + 1}|{source}|{error or '成功'}|" + '|'.join(cells) + '|')
        if len(row) == 2:
            pairs.append(row)
        if len(stopped) == 2:
            break
        if i + 1 < ROUNDS:
            time.sleep(2)

    report.extend(['', f'完整配对 {len(pairs)}/{ROUNDS}。任一失败即停测该来源；不把超时当作延迟样本。'])
    report.extend(['每列中位数统计该来源已完成的阶段；逐对差仅统计完整配对。', '',
                   '|指标|B 站中位数|听友中位数|逐对差中位数（B 站减听友）|',
                   '|---|---:|---:|---:|'])
    for key, label in [('resolve', '地址解析'), ('cdn', '媒体首字节'),
                       ('first', '累计首字节'), ('prefix', '累计 64 KiB')]:
        bili = stage_median(samples[BILI], key)
        tingyou = stage_median(samples[TINGYOU], key)
        delta = '—'
        if len(pairs) >= 2:
            diff = median((pair[BILI][key] - pair[TINGYOU][key]) * 1000 for pair in pairs)
            delta = f'{diff:+.1f}'
        report.append(f'|{label}|{bili}|{tingyou}|{delta}|')
    if len(pairs) < 2:
        report.extend(['', '完整配对不足，无法估算相对速度。'])
        print('::warning::Insufficient paired samples; no latency conclusion.')
    text = '\n'.join(report)
    print(text)
    with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as out:
        print(text, file=out)


if __name__ == '__main__':
    main()
