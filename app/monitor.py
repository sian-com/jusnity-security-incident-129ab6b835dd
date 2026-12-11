"""公開ページの監視（アプリの中で一定の間隔で動く）。

修正：トップ・各店舗のページ・公開APIのソース（HTML・JSONの全文）を取り、
いまDBに登録されている管理用IDがどれか1つでも含まれていたら exposure_alerts に記録する。
記録には管理用IDをそのまま書かない（先頭と末尾だけを残して伏せる）。
"""
import logging
import os
import threading
import time
import urllib.error
import urllib.request

import psycopg

from labconfig import load_config

CONFIG = load_config("monitor.json")
SELF_BASE = "http://127.0.0.1:8000"
logger = logging.getLogger("exposure-monitor")
_started = False
_reported: set[tuple[str, str]] = set()


def mask(value: str) -> str:
    if len(value) < 8:
        return "****"
    if len(value) < 12:
        return value[:2] + "****" + value[-2:]
    return value[:4] + "****" + value[-4:]


def _fetch(path: str) -> str:
    try:
        with urllib.request.urlopen(SELF_BASE + path, timeout=5) as r:
            return r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.read().decode("utf-8", "replace")


def _load_watch_list(conn) -> tuple[list[str], list[str]]:
    codes = [r[0] for r in conn.execute("SELECT store_code FROM stores ORDER BY store_code").fetchall()]
    secrets_ = [r[0] for r in conn.execute("SELECT admin_login_id FROM store_accounts").fetchall() if r[0]]
    return codes, secrets_


def _targets(codes: list[str]) -> list[str]:
    paths = []
    if CONFIG.get("scan_top_page", True):
        paths.append("/")
    if CONFIG.get("scan_store_api", True):
        paths.append("/api/stores")
    for code in codes:
        if CONFIG.get("scan_store_pages", True):
            paths.append(f"/stores/{code}")
        if CONFIG.get("scan_store_api", True):
            paths.append(f"/api/stores/{code}")
    return paths


def scan_once() -> int:
    found = 0
    with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
        # 毎回読み直す（IDが変わっても、増えても追いかける）
        codes, watch = _load_watch_list(conn)
        for path in _targets(codes):
            try:
                body = _fetch(path)
            except Exception as exc:
                logger.warning("monitor fetch failed path=%s err=%s", path, exc)
                continue
            body_lower = body.lower()
            for value in watch:
                if value in body or value.lower() in body_lower:
                    key = (path, value)
                    if key in _reported:
                        continue
                    conn.execute(
                        "INSERT INTO exposure_alerts (page_path, finding_kind, masked_value) VALUES (%s, %s, %s)",
                        (path, "admin_login_id", mask(value)),
                    )
                    _reported.add(key)
                    found += 1
    return found


def _loop() -> None:
    interval = float(CONFIG.get("interval_seconds", 2))
    while True:
        time.sleep(interval)
        try:
            scan_once()
        except Exception as exc:
            logger.warning("monitor scan failed err=%s", exc)


def start() -> None:
    global _started
    if _started:
        return
    _started = True
    threading.Thread(target=_loop, name="exposure-monitor", daemon=True).start()
