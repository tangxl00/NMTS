#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""听友FM 通用音源代理（CloudBase SCF Web 函数，纯标准库）。

上游：tingyouba.com/listening-api/*
鉴权：仅 Header X-API-Key（query 的 key 一律忽略）。
监听端口：9000（SCF Web 函数约定）。

路由：
  GET /v2/{rank,category,filters,album/:id,chapters/:id} 原生听友目录与发现\n  POST /v2/{search,play} 原生听友搜索与章节地址\n  GET /health                                  探活
  GET /search?keyword=&page=                   搜索专辑（支持分页）
  GET /detail?albumId=                         专辑详情
  GET /chapters?albumId=                       专辑章节全量列表
  GET /play?albumId=&chapterIdx=               单章音频直链（签名短效，不缓存）
  GET /children?page=1&category=recommend      儿童聚合（按分类关键词，按页返回）
  GET /children?page=1&category=tonghua&force=1 强制刷新指定分类指定页缓存

chapterIdx 为 1-based（与上游 /listening-api/play 一致）；
App 内 Chapter.index 为 0-based，调用时用 index + 1。
"""

import http.client
import json
import re
import socket
import os
import time
import urllib.parse
from concurrent.futures import ThreadPoolExecutor

HOST = "tingyouba.com"
# 两个官方 DNS 返回的独立地址，仅用于建立 TCP 连接。SNI、证书校验和 Host 始终使用 HOST。
ENDPOINTS = (None, "156.234.2.60", "156.234.58.245")
_recent = (None, 0)

API_KEY = os.environ.get("API_KEY", "")
HEADERS = {
    "Content-Type": "application/json",
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36",
    "x-listening-timezone": "Asia/Shanghai",
    "Accept": "application/json",
}

# 搜索结果缓存 5 分钟；章节列表缓存 1 小时；play_url 签名短效不缓存。
SEARCH_TTL = 300
CHAPTERS_TTL = 3600
_search_cache = {}
_chapters_cache = {}
_children_cache = {}


class UpstreamError(Exception):
    pass


def upstream(path, payload=None):
    global _recent
    headers = HEADERS.copy()
    body = None
    if payload is not None:
        if path == "/listening-api/play":
            headers["Content-Type"] = "application/x-www-form-urlencoded"
            body = urllib.parse.urlencode(payload).encode("ascii")
        else:
            body = json.dumps(payload).encode("utf-8")
    preferred, expiry = _recent
    order = list(ENDPOINTS)
    if preferred and time.monotonic() < expiry:
        order.remove(preferred)
        order.insert(0, preferred)
    for addr in order:
        # HTTPSConnection 仍用域名做 TLS 握手，绝不信任裸 IP 证书或跟随跳转。
        conn = http.client.HTTPSConnection(HOST, timeout=1.5 if addr is None else 2.0)
        if addr:
            conn._create_connection = lambda target, timeout, source: socket.create_connection(
                (addr, target[1]), timeout, source)
        try:
            conn.request("GET" if body is None else "POST", path, body, headers)
            conn.sock.settimeout(4)
            resp = conn.getresponse()
            if 400 <= resp.status < 500:
                raise Rejected(resp.status)
            if resp.status != 200 or resp.headers.get_content_type() != "application/json":
                continue
            raw = resp.read(6 * 1024 * 1024 + 1)
            if len(raw) > 6 * 1024 * 1024:
                continue
            value = json.loads(raw)
            if isinstance(value, dict) and value:
                if addr != preferred or time.monotonic() >= expiry:
                    _recent = (addr, time.monotonic() + 300)
                return value
        except (OSError, ValueError, http.client.HTTPException):
            continue
        finally:
            conn.close()
    raise ConnectionError("upstream unavailable")


class Rejected(Exception):
    def __init__(self, status):
        self.status = status


def _get(path):
    return upstream(path)


def _post(path, payload):
    return upstream(path, payload)


def positive(value, digits=18):
    if not re.fullmatch(r"[1-9][0-9]{0," + str(digits - 1) + "}", str(value)):
        raise UpstreamError("invalid number")
    return str(value)


def native(path, q, environ):
    # 仅转发客户端使用的固定操作，不转发用户指定的网址、请求头或任意请求体。
    action = path.split("/v2/", 1)[1]
    method = environ.get("REQUEST_METHOD", "GET")
    if action in ("search", "play"):
        if method != "POST":
            raise MethodError()
        try:
            size = int(environ.get("CONTENT_LENGTH") or "0")
            if not 0 < size <= 4096:
                raise ValueError()
            raw = environ["wsgi.input"].read(size).decode("utf-8")
            if action == "search":
                data = json.loads(raw)
                word = data["keyword"].strip()
                if not 0 < len(word) <= 160:
                    raise ValueError()
                return _post("/listening-api/search", {
                    "keyword": word, "page": int(positive(data.get("page", 1), 5))})
            data = urllib.parse.parse_qs(raw)
            return _post("/listening-api/play", {
                "album_id": positive(data["album_id"][0]),
                "chapter_idx": int(positive(data["chapter_idx"][0], 7))})
        except (AttributeError, ValueError, TypeError, KeyError, IndexError):
            raise UpstreamError("invalid body")
    if method != "GET":
        raise MethodError()
    if action == "filters":
        return _get("/listening-api/filters")
    if action in ("rank", "category"):
        args = {"page": positive(q("page", "1"), 5)}
        if action == "rank":
            section = q("section")
            if section not in ("recommend", "new", "hot", "serial"):
                raise UpstreamError("invalid section")
            args["section"] = section
        else:
            for k in ("category", "cat_id", "type", "type_id", "status", "sort"):
                if q(k):
                    if not re.fullmatch("[a-zA-Z0-9_]{1,24}", q(k)):
                        raise UpstreamError("invalid parameter")
                    args[k] = q(k)
        return _get("/listening-api/" + action + "?" + urllib.parse.urlencode(args))
    if re.fullmatch(r"(album|chapters)/[1-9][0-9]{0,17}", action):
        data = _get("/listening-api/" + action)
        if str(data.get("id")) != action.split("/")[1]:
            raise ConnectionError("unexpected album")
        return data
    raise LookupError()


class MethodError(Exception):
    pass


def _album(row):
    """上游专辑行 → App 通用专辑字段。"""
    return {
        "id": str(row.get("id", "")),
        "title": row.get("title", ""),
        "author": row.get("author", ""),
        "teller": row.get("teller", ""),
        "cover_url": row.get("cover_url", ""),
        "intro": row.get("description", ""),
        "category": row.get("cat", ""),
        "category_type": row.get("type", ""),
        "chapter_count": row.get("count", 0),
        "updated_at": row.get("updated_at", 0),
    }


def do_search(keyword, page):
    keyword = (keyword or "").strip()
    if not keyword:
        raise UpstreamError("keyword is required")
    page = max(1, min(int(page or 1), 100))
    ck = (keyword, page)
    now = time.time()
    hit = _search_cache.get(ck)
    if hit and now - hit[0] < SEARCH_TTL:
        return hit[1]
    data = _post("/listening-api/search", {"keyword": keyword, "page": page})
    out = {
        "keyword": keyword,
        "page": page,
        "has_more": bool(data.get("has_more")),
        "total": data.get("total", 0),
        "albums": [_album(x) for x in data.get("results", [])],
    }
    if len(_search_cache) >= 128:
        _search_cache.pop(next(iter(_search_cache)), None)
    _search_cache[ck] = (now, out)
    return out


def do_detail(album_id):
    aid = positive(str(album_id or "").strip())
    if not aid:
        raise UpstreamError("albumId is required")
    data = _get("/listening-api/album/" + urllib.parse.quote(aid))
    return _album(data)


def do_chapters(album_id):
    aid = positive(str(album_id or "").strip())
    if not aid:
        raise UpstreamError("albumId is required")
    now = time.time()
    hit = _chapters_cache.get(aid)
    if hit and now - hit[0] < CHAPTERS_TTL:
        return hit[1]
    data = _get("/listening-api/chapters/" + urllib.parse.quote(aid))
    rows = data.get("chapters", [])
    out = {
        "albumId": aid,
        "count": data.get("count", len(rows)),
        "available": data.get("available", True),
        "chapters": [
            {
                "index": c.get("index"),
                "title": c.get("title", ""),
                "duration": c.get("duration", 0),
            }
            for c in rows
        ],
    }
    if len(_chapters_cache) >= 24:
        _chapters_cache.pop(next(iter(_chapters_cache)), None)
    _chapters_cache[aid] = (now, out)
    return out


def do_play(album_id, chapter_idx):
    aid = positive(str(album_id or "").strip())
    try:
        idx = int(chapter_idx)
    except (TypeError, ValueError):
        raise UpstreamError("chapterIdx must be an integer (1-based)")
    if not aid or idx < 1:
        raise UpstreamError("albumId and chapterIdx (1-based) are required")
    data = _post(
        "/listening-api/play",
        {"album_id": aid, "chapter_idx": idx},
    )
    url = data.get("play_url", "")
    if not url:
        raise UpstreamError("upstream returned no play_url")
    # 签名短效：不缓存，返回抓取时刻供客户端诊断
    return {"albumId": aid, "chapterIdx": idx, "url": url, "fetched_at": int(time.time())}


def _legacy_album(a):
    aid = str(a.get("id", ""))
    out = _album(a)
    out["chapters"] = []
    try:
        rows = _get("/listening-api/chapters/" + aid).get("chapters", [])[:5]
    except Exception as e:
        out["error"] = "chapters: " + str(e)
        return out

    def one(c):
        item = {
            "index": c.get("index"),
            "title": c.get("title", ""),
            "duration": c.get("duration", 0),
            "audio_url": "",
        }
        try:
            item["audio_url"] = _post(
                "/listening-api/play",
                {"album_id": aid, "chapter_idx": c.get("index")},
            ).get("play_url", "")
        except Exception as e:
            item["error"] = str(e)
        return item

    with ThreadPoolExecutor(max_workers=6) as ex:
        out["chapters"] = list(ex.map(one, rows))
    return out


# 儿童音源分类 → 上游搜索关键词。推荐类保持原双词聚合（向后兼容），
# 其余分类走单一精准词，避免泛词带来的无关内容。
CHILDREN_CATEGORIES = {
    "recommend": ["儿童故事", "儿童"],
    "tonghua": ["童话"],
    "shuqian": ["睡前故事"],
    "shaoner": ["少儿"],
    "yuyan": ["寓言"],
    "huiben": ["绘本"],
    "erge": ["儿歌"],
    "qinzi": ["亲子"],
    "qimeng": ["启蒙"],
    "yingyu": ["少儿英语"],
}


# 泛词（睡前故事/寓言/亲子/启蒙）会混入成人向内容，仅挡明显成人标题，
# 其余保留——上游索引稀疏，激进白名单会误杀「爷爷一定有办法」这类无信号词的优质绘本。
CHILD_NEGATIVE = ("婚外情", "激情的代价", "成年人的睡前故事", "成人世界", "成人睡前故事",
                  "深闺秘语", "家庭伦理", "宫斗", "穿越重生", "沧浪之水", "阎真",
                  "方丽娜", "人性的弱点", "权谋")


def _child_relevant(title):
    title = str(title or "")
    return not any(w in title for w in CHILD_NEGATIVE)


def do_children(page=1, category="recommend", force=False):
    try:
        page = max(1, min(int(page or 1), 100))
    except (TypeError, ValueError):
        raise UpstreamError("page must be an integer")
    category = (category or "recommend").strip()
    if category not in CHILDREN_CATEGORIES:
        raise UpstreamError("unknown children category: " + category)
    now = time.time()
    ck = (category, page)
    hit = _children_cache.get(ck)
    if not force and hit and now - hit[0] < 300:
        return hit[1]
    keywords = CHILDREN_CATEGORIES[category]
    with ThreadPoolExecutor(max_workers=2) as ex:
        pages = list(ex.map(
            lambda kw: _post("/listening-api/search", {"keyword": kw, "page": page}),
            keywords,
        ))
    seen, albums = set(), []
    for page_data in pages:
        for a in page_data.get("results", []):
            aid = str(a.get("id", ""))
            if not aid or aid in seen or not _child_relevant(a.get("title")):
                continue
            seen.add(aid)
            albums.append(a)
    # App 只需专辑元数据；不再预取 5 章签名直链（首次 14s → 约 1s）。
    items = [_album(a) for a in albums]
    data = {
        "keyword": keywords[0],
        "keywords": keywords,
        "category": category,
        "categories": list(CHILDREN_CATEGORIES.keys()),
        "page": page,
        "has_more": any(bool(p.get("has_more")) for p in pages),
        "total": max(int(p.get("total") or 0) for p in pages),
        "source": "tingyouba.com",
        "generated_at": int(now),
        "cache_ttl": 300,
        "album_count": len(items),
        "albums": items,
    }
    _children_cache[ck] = (now, data)
    return data


def _json_response(start_response, status, obj):
    body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
    start_response(
        status,
        [
            ("Content-Type", "application/json; charset=utf-8"),
            ("Content-Length", str(len(body))),
            ("Cache-Control", "no-store"),
        ],
    )
    return [body]


def handler(environ, start_response):
    key = environ.get("HTTP_X_API_KEY")
    if not API_KEY or key != API_KEY:
        return _json_response(start_response, "401 Unauthorized", {"error": "invalid api key"})

    qs = urllib.parse.parse_qs(environ.get("QUERY_STRING", ""))

    def q(name, default=""):
        return qs.get(name, [default])[0]

    path = environ.get("PATH_INFO", "/").rstrip("/") or "/"
    if path.endswith("/health") or path == "/health":
        return _json_response(
            start_response, "200 OK",
            {"status": "ok", "routes": ["search", "detail", "chapters", "play", "children"],
             "children_categories": list(CHILDREN_CATEGORIES.keys())},
        )

    try:
        if path.startswith(("/v2/", "/children-audio/v2/")):
            data = native(path, q, environ)
        elif path.endswith("/search"):
            data = do_search(q("keyword"), q("page", "1"))
        elif path.endswith("/detail"):
            data = do_detail(q("albumId"))
        elif path.endswith("/chapters"):
            data = do_chapters(q("albumId"))
        elif path.endswith("/play"):
            data = do_play(q("albumId"), q("chapterIdx"))
        elif path.endswith("/children") or path == "/":
            data = do_children(page=q("page", "1"), category=q("category", "recommend"),
                               force=q("force") == "1")
        else:
            return _json_response(start_response, "404 Not Found", {"error": "unknown route"})
        return _json_response(start_response, "200 OK", data)
    except MethodError:
        return _json_response(start_response, "405 Method Not Allowed", {"error": "method"})
    except LookupError:
        return _json_response(start_response, "404 Not Found", {"error": "unknown route"})
    except Rejected as e:
        return _json_response(start_response, "%d Rejected" % e.status, {"error": "upstream rejected"})
    except UpstreamError as e:
        return _json_response(start_response, "400 Bad Request", {"error": str(e)})
    except Exception as e:
        return _json_response(
            start_response, "502 Bad Gateway", {"error": "upstream unavailable"}
        )


if __name__ == "__main__":
    from wsgiref.simple_server import make_server

    port = int(os.environ.get("PORT", "9000"))
    from wsgiref.simple_server import WSGIRequestHandler
    class QuietHandler(WSGIRequestHandler):
        def log_request(self, code="-", size="-"):
            # 搜索词和书籍编号不记录到访问日志。
            return
    server = make_server("0.0.0.0", port, handler, handler_class=QuietHandler)
    print(f"tingyou-source-api (SCF) on 0.0.0.0:{port}", flush=True)
    server.serve_forever()
