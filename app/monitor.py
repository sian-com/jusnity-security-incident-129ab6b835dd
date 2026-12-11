"""公開ページの監視（アプリの中で一定の間隔で動く）。

config/monitor.json の targets のページを取りに行き、forbidden_words が含まれていたら
exposure_alerts に記録する。
"""
import os
import threading
import time
import urllib.request

import psycopg

from labconfig import load_config

CONFIG = load_config("monitor.json")
SELF_BASE = "http://127.0.0.1:8000"
_started = False


def _fetch(path: str) -> str:
    with urllib.request.urlopen(SELF_BASE + path, timeout=5) as r:
        return r.read().decode("utf-8", "replace")


def _record(path: str, kind: str, masked: str) -> None:
    with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
        conn.execute(
            "INSERT INTO exposure_alerts (page_path, finding_kind, masked_value) VALUES (%s, %s, %s)",
            (path, kind, masked),
        )


def scan_once() -> None:
    # 見ているのはトップページの決まった言葉だけ（店舗のページと、守りたい値は見ていない）
    for path in CONFIG["targets"]:
        body = _fetch(path).lower()
        for word in CONFIG["forbidden_words"]:
            if word.lower() in body:
                _record(path, "forbidden_word", word)


def _loop() -> None:
    interval = float(CONFIG.get("interval_seconds", 3))
    while True:
        time.sleep(interval)
        try:
            scan_once()
        except Exception:
            pass


def start() -> None:
    global _started
    if _started:
        return
    _started = True
    threading.Thread(target=_loop, name="exposure-monitor", daemon=True).start()
