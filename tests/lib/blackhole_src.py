#!/usr/bin/env python3
"""弱网夹具：TCP 能连上，但一个字节都不回（模拟「连上了、永远等不到响应」）。

用法：python3 blackhole_src.py --port 7799
日志：每次 accept 打一行 ACCEPT，便于用例断言「请求真的发出去了」。
"""
import argparse
import socket
import threading
import time


def serve(conn, addr):
    print("ACCEPT %s:%s" % (addr[0], addr[1]), flush=True)
    try:
        # 读掉请求行/头，然后静默挂住，不写任何响应
        conn.settimeout(30)
        try:
            conn.recv(4096)
        except Exception:
            pass
        time.sleep(25)
    finally:
        try:
            conn.close()
        except Exception:
            pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=7799)
    ap.add_argument("--backlog", type=int, default=32)
    args = ap.parse_args()

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", args.port))
    srv.listen(args.backlog)
    print("LISTEN %d" % args.port, flush=True)
    while True:
        try:
            conn, addr = srv.accept()
        except KeyboardInterrupt:
            break
        threading.Thread(target=serve, args=(conn, addr), daemon=True).start()


if __name__ == "__main__":
    main()
