#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""长稳/开书用例的本地小说夹具（完全脱网：127.0.0.1 上的假后端）

只实现插件走到的那几个接口：
  /health, /reader3/health, /reader3/login
  /reader3/getBookshelf, /reader3/getShelfBookWithCacheInfo
  /reader3/getChapterList, /reader3/getBookContent
  /reader3/saveBookProgress, /reader3/getVersionUpdate
其余路径统一返回 isSuccess=true + 空 data，避免用例被无关接口拖崩。
"""
import argparse
import json
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.getenv("XREAD_NOVEL_PORT", "7791"))
CHAPTERS = int(os.getenv("XREAD_NOVEL_CHAPTERS", "40"))
BOOK_URL = "fixture://novel-1"
BOOK_NAME = os.getenv("XREAD_NOVEL_TITLE", "长稳夹具书")

STAT = {"login": 0, "shelf": 0, "list": 0, "content": 0}
LOCK = threading.Lock()


def bump(key):
    with LOCK:
        STAT[key] = STAT.get(key, 0) + 1


PARA = ("这是一段用于长稳与开书耗时的本地夹具正文，不含任何网络请求。"
        "它需要足够长，保证一章能被切成多页，翻页路径才会真的走页脚与文字层重建。"
        "夹具文字只用于测试，不承担任何内容语义。")
PARAS = [PARA * 2 for _ in range(10)]


def chapter_html(n):
    body = "".join("<p>第%d段 %s</p>" % (i + 1, p) for i, p in enumerate(PARAS))
    return "<h2>第%d章 夹具</h2>%s" % (n, body)


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *a):
        sys.stderr.write("[novel-src] %s\n" % (fmt % a))

    def _json(self, obj, code=200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if not n:
            return {}
        try:
            return json.loads(self.rfile.read(n).decode("utf-8"))
        except Exception:
            return {}

    def _book(self):
        return {
            "name": BOOK_NAME,
            "author": "夹具作者",
            "bookUrl": BOOK_URL,
            "origin": "fixture://novel-src",
            "originName": "本地夹具",
            "kind": "novel",
            "type": "novel",
            "intro": "离线长稳夹具",
            "coverUrl": "",
            "durChapterIndex": 0,
            "durChapterTitle": "第1章 夹具",
            "durChapterPos": 0,
            "durChapterTime": 1700000000000,
            "totalChapterNum": CHAPTERS,
            "latestChapterTitle": "第%d章 夹具" % CHAPTERS,
            "chapterIndex": 0,
            "cachedChapterCount": CHAPTERS,
            "canUpdate": True,
            "isLocal": False,
        }

    def do_POST(self):
        path = self.path.split("?")[0]
        if path == "/reader3/login":
            bump("login")
            body = self._body()
            if not body.get("username"):
                return self._json({"isSuccess": False, "errorMsg": "缺用户名"})
            return self._json({"isSuccess": True,
                               "data": {"accessToken": "fixture-token",
                                        "nickname": body["username"]}})
        if path == "/reader3/getBookContent":
            bump("content")
            body = self._body()
            url = str(body.get("chapterUrl") or "")
            n = 1
            if "/ch/" in url:
                try:
                    n = int(url.rsplit("/", 1)[-1])
                except Exception:
                    n = 1
            return self._json({"isSuccess": True, "data": chapter_html(n)})
        self._body()
        return self._json({"isSuccess": True, "data": {}})

    def do_GET(self):
        path = self.path.split("?")[0]
        if path in ("/health", "/reader3/health"):
            return self._json({"isSuccess": True,
                               "data": {"msg": "novel fixture ok",
                                        "timestamp": int(time.time() * 1000)}})
        if path == "/reader3/getBookshelf":
            bump("shelf")
            return self._json({"isSuccess": True, "data": [self._book()]})
        if path == "/reader3/getShelfBookWithCacheInfo":
            return self._json({"isSuccess": True, "data": [self._book()]})
        if path == "/reader3/getChapterList":
            bump("list")
            data = [{"title": "第%d章 夹具" % i,
                     "url": "%s/ch/%d" % (BOOK_URL, i),
                     "index": i - 1} for i in range(1, CHAPTERS + 1)]
            return self._json({"isSuccess": True, "data": data})
        if path == "/reader3/getVersionUpdate":
            return self._json({"isSuccess": True, "data": {"hasUpdate": False}})
        if path == "/__stats":
            with LOCK:
                return self._json({"port": PORT, "chapters": CHAPTERS,
                                   "book": BOOK_NAME, "stats": dict(STAT)})
        return self._json({"isSuccess": True, "data": {}})


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=PORT)
    ap.add_argument("--chapters", type=int, default=CHAPTERS)
    a = ap.parse_args()
    PORT = a.port
    CHAPTERS = a.chapters
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    srv.serve_forever()
