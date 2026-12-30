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
PAGE = 'https://www.bilibili.com/video/BV1FAqgBQE2Q/'
PLAY = 'https://tingyouba.com/listening-api/play'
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


def resolve(source):
    if source == TINGYOU:
        data = json.loads(metadata(PLAY, 128 * 1024, {
            'Content-Type': 'application/x-www-form-urlencoded',
            'x-listening-timezone': 'Asia/Shanghai',
        }, b'album_id=1774038097&chapter_idx=1'))
        return data.get('play_url') or data.get('playUrl')

    # Read only the public page's own embedded data. No script execution, cookies or login.
    html = metadata(PAGE, 3 * 1024 * 1024, {'Accept': 'text/html'})
    match = re.search(r'window\.__playinfo__\s*=\s*(?=\{)', html)
    if not match:
        raise StopSource('公开页未提供播放信息')
    info, _ = json.JSONDecoder().raw_decode(html, match.end())
    if info.get('code', 0) != 0:
        raise StopSource('公开页播放不可用')
    tracks = info['data']['dash']['audio']
    for track in sorted(tracks, key=lambda t: int(t.get('bandwidth', 0)), reverse=True):
        if re.search(r'ec-?3', track.get('codecs', ''), re.I):
            continue
        url = track.get('baseUrl') or track.get('base_url')
        if permitted(url, MEDIA_HOSTS[BILI]):
            return url
    raise StopSource('公开页无可用音轨')


def read_prefix(source, url, start, timings):
    headers = {'Range': f'bytes=0-{LIMIT - 1}'}
    if source == BILI:
        headers['Referer'] = PAGE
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


def measure(source):
    timings = {}
    start = time.monotonic()
    signal.alarm(20)
    try:
        url = resolve(source)
        if not permitted(url, MEDIA_HOSTS[source]):
            raise StopSource('无允许的 HTTPS 媒体地址')
        timings['resolve'] = time.monotonic() - start
        read_prefix(source, url, start, timings)
        return timings, None
    except StopSource as exc:
        return timings, str(exc)
    except TimeoutError:
        return timings, '超时'
    except (OSError, HTTPException, EOFError):
        return timings, '连接或传输失败'
    except (ValueError, TypeError, KeyError, AttributeError, RecursionError):
        return timings, '公开数据格式不匹配'
    finally:
        signal.alarm(0)


def main():
    if (os.getenv('GITHUB_ACTIONS'), os.getenv('RUNNER_ENVIRONMENT'), os.getenv('RUNNER_OS')) != (
            'true', 'github-hosted', 'Linux'):
        raise SystemExit('Only for GitHub-hosted Linux runners')
    signal.signal(signal.SIGALRM, timeout)
    report = [
        '## 公开朗读样本：网络耗时（毫秒）',
        '提交：' + os.environ['GITHUB_SHA'], '',
        'B 站《故乡》BV1FAqgBQE2Q 取公开页面内置音轨；听友 1774038097 第 1 集取播放接口。',
        '同一工作机交替先后，每次新建连接；不计目录。后两列从发起解析开始，包含解析时间。',
        '两种内容和解析方式不同，B 站网页不等同于应用接口。未测播放器缓冲、解码和真机出声。', '',
        '|轮|来源|结果|地址解析|媒体首字节|累计首字节|累计 64 KiB|',
        '|---|---|---|---:|---:|---:|---:|',
    ]
    stopped = set()
    pairs = []
    for i in range(ROUNDS):
        row = {}
        for source in ((BILI, TINGYOU) if i % 2 == 0 else (TINGYOU, BILI)):
            if source in stopped:
                continue
            values, error = measure(source)
            if 'first' in values:
                values['cdn'] = values['first'] - values['resolve']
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
    if len(pairs) >= 2:
        report.extend(['', '|指标|B 站中位数|听友中位数|逐对差中位数（B 站减听友）|',
                       '|---|---:|---:|---:|'])
        for key, label in [('resolve', '地址解析'), ('cdn', '媒体首字节'),
                           ('first', '累计首字节'), ('prefix', '累计 64 KiB')]:
            bili = [pair[BILI][key] * 1000 for pair in pairs]
            tingyou = [pair[TINGYOU][key] * 1000 for pair in pairs]
            delta = median(b - t for b, t in zip(bili, tingyou))
            report.append(f'|{label}|{median(bili):.1f}|{median(tingyou):.1f}|{delta:+.1f}|')
    else:
        report.append('完整配对不足，无法估算相对速度。')
        print('::warning::Insufficient paired samples; no latency conclusion.')
    text = '\n'.join(report)
    print(text)
    with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as out:
        print(text, file=out)


if __name__ == '__main__':
    main()
