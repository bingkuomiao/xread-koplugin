#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""漫画慢速源夹具：给「漫画开书慢」的回归用例（TC-38/39/40）造一个可控的慢图源。

为什么需要它：
  漫画开书的三个放大因素都靠「下载窗口」触发 —— 一话图要 15~36s，8s 的开书守卫
  才会被踩穿；两张图 0.1s 就下完时，任何时序缺陷都不会显形。真后端（妖神记）
  目录接口现在直接返回空，所以只能自己造一个：每张图按 XREAD_SLOW_MS 固定延迟。

只实现漫画链路真正会碰的接口：
  GET  /health | /reader3/health   探活
  POST /reader3/login              登录（夹具不校验账号）
  POST /reader3/getBookContent     返回一话的 HTML（内含 N 个 <img>）
  POST /reader3/getChapterList     目录（1 话，备用）
  GET  /img/<n>.jpg                慢图：睡 XREAD_SLOW_MS 后返回真实 JPEG
  GET  /__stats                    请求计数（JSON），用来断言「只下了一遍」

用法：
  python3 comic_slow_src.py --port 7790 [--pages 12] [--delay-ms 1000]
  环境变量同义：XREAD_COMIC_PORT / XREAD_COMIC_PAGES / XREAD_SLOW_MS
"""
import argparse
import base64
import json
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# 1x1 灰度 JPEG（约 630 字节）。必须是真 JPEG：开 cbz 时 MuPDF 会真去解它。
JPEG_B64 = (
    "/9j/4AAQSkZJRgABAQEAYABgAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a"
    "HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC5wNDH/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy"
    "MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAABAAEDASIA"
    "AhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQA"
    "AAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3"
    "ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWm"
    "p6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEA"
    "AwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSEx"
    "BhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK"
    "U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3"
    "uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD3+iii"
    "gD//2Q=="
)
JPEG = base64.b64decode(JPEG_B64)

PAGES = int(os.getenv("XREAD_COMIC_PAGES", "12"))
DELAY_MS = int(os.getenv("XREAD_SLOW_MS", "1000"))

STAT = {"html": 0, "img": 0, "login": 0, "list": 0}
LOCK = threading.Lock()


def bump(k):
    with LOCK:
        STAT[k] += 1


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *a):
        sys.stderr.write("[comic-src] %s\n" % (fmt % a))

    def _json(self, obj, code=200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n).decode("utf-8")) if n else {}

    def do_POST(self):
        path = self.path.split("?")[0]
        if path == "/reader3/login":
            bump("login")
            body = self._body()
            if not body.get("username"):
                return self._json({"isSuccess": False, "errorMsg": "缺用户名"})
            return self._json({"isSuccess": True,
                               "data": {"accessToken": "fixture-token", "nickname": body["username"]}})
        if path == "/reader3/getBookContent":
            bump("html")
            self._body()
            imgs = "".join(
                '<img src="http://127.0.0.1:%d/img/%d.jpg" data-src="http://127.0.0.1:%d/img/%d.jpg"/>'
                % (PORT, i, PORT, i) for i in range(1, PAGES + 1))
            html = ("<h2>第1话 慢速夹具</h2><div class=\"comic\">%s</div>" % imgs)
            return self._json({"isSuccess": True, "data": html})
        if path == "/reader3/getChapterList":
            bump("list")
            return self._json({"isSuccess": True, "data": [
                {"title": "第1话 慢速夹具", "url": "fixture://ch-1"}]})
        return self._json({"isSuccess": False, "errorMsg": "fixture 未实现: " + path}, 404)

    def do_GET(self):
        path = self.path.split("?")[0]
        if path in ("/health", "/reader3/health"):
            return self._json({"isSuccess": True,
                               "data": {"msg": "comic fixture ok", "timestamp": int(time.time() * 1000)}})
        if path == "/__stats":
            with LOCK:
                return self._json(dict(STAT, pages=PAGES, delay_ms=DELAY_MS))
        if path.startswith("/img/"):
            bump("img")
            time.sleep(DELAY_MS / 1000.0)      # 唯一的「慢」：每张图固定耗时
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.send_header("Content-Length", str(len(JPEG)))
            self.end_headers()
            self.wfile.write(JPEG)
            return
        return self._json({"isSuccess": False, "errorMsg": "fixture 未实现: " + path}, 404)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=int(os.getenv("XREAD_COMIC_PORT", "7790")))
    ap.add_argument("--pages", type=int, default=PAGES)
    ap.add_argument("--delay-ms", type=int, default=DELAY_MS)
    a = ap.parse_args()
    PORT = a.port
    PAGES = a.pages
    DELAY_MS = a.delay_ms
    srv = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    srv.daemon_threads = True
    print("comic slow src on 127.0.0.1:%d pages=%d delay=%dms" % (PORT, PAGES, DELAY_MS))
    srv.serve_forever()
