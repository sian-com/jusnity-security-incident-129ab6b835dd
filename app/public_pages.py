"""公開ページ（店舗一覧・各店舗のページ・公開API）。

修正：公開してよい項目をコードの側で決め（PUBLIC_FIELDS）、設定はその中から選ぶだけにした。
アカウントの表は読まず、確かめ用のコメントも出さない。埋め込みJSONはHTMLの区切りを壊さない形にする。
"""
import html
import json
import os

import psycopg
from fastapi import APIRouter
from fastapi.responses import HTMLResponse, JSONResponse
from psycopg.rows import dict_row

from labconfig import load_config

router = APIRouter()
CONFIG = load_config("store_page.json")

# 公開ページに出してよい項目（これ以外は設定に書いても出さない）
PUBLIC_FIELDS = ("store_code", "store_name", "catch_copy", "prefecture")

_fields = CONFIG.get("embed_fields")
if not isinstance(_fields, list) or not _fields or not set(_fields) <= set(PUBLIC_FIELDS):
    raise RuntimeError("store_page.embed_fields must be an explicit subset of PUBLIC_FIELDS")
if CONFIG.get("render_debug_comment"):
    raise RuntimeError("store_page.render_debug_comment must be false on public pages")
EMBED_FIELDS = tuple(f for f in PUBLIC_FIELDS if f in _fields)


def _connect():
    return psycopg.connect(os.environ["PUBLIC_DATABASE_URL"], row_factory=dict_row)


def _fetch_store(code: str):
    if not code or len(code) > 64 or "\x00" in code:
        return None
    # 公開してよい列だけを、店舗の表からだけ読む（アカウントの表は結合しない）
    with _connect() as conn:
        return conn.execute(
            "SELECT store_code, store_name, catch_copy, prefecture FROM stores WHERE store_code = %s",
            (code,),
        ).fetchone()


def _payload(row: dict) -> dict:
    return {k: row[k] for k in EMBED_FIELDS}


def safe_html_json(obj) -> str:
    """<script> の中に置いても区切りを壊さない JSON 文字列にする。"""
    s = json.dumps(obj, ensure_ascii=False)
    return s.replace("<", "\\u003c").replace(">", "\\u003e").replace("&", "\\u0026")


@router.get("/", response_class=HTMLResponse)
def index():
    with _connect() as conn:
        rows = conn.execute("SELECT store_code, store_name FROM stores ORDER BY store_code").fetchall()
    items = "\n".join(
        f'<li><a href="/stores/{html.escape(r["store_code"])}">{html.escape(r["store_name"])}</a></li>' for r in rows
    )
    return HTMLResponse(
        "<!doctype html><html lang=\"ja\"><head><meta charset=\"utf-8\"><title>lab store portal</title></head>"
        f"<body><h1>出店ストアの一覧（教材用の架空データ）</h1><ul>{items}</ul></body></html>"
    )


@router.get("/stores/{code}", response_class=HTMLResponse)
def store_page(code: str):
    row = _fetch_store(code)
    if row is None:
        return HTMLResponse("<!doctype html><title>not found</title><p>not found</p>", status_code=404)
    body = f"""<!doctype html>
<html lang="ja">
<head><meta charset="utf-8"><title>{html.escape(row['store_name'])}</title></head>
<body>
<h1>{html.escape(row['store_name'])}</h1>
<p class="catch">{html.escape(row['catch_copy'])}</p>
<p class="area">所在地：{html.escape(row['prefecture'])}</p>
<script id="store-data" type="application/json">{safe_html_json(_payload(row))}</script>
</body>
</html>
"""
    return HTMLResponse(body)


@router.get("/api/stores")
def api_store_list():
    with _connect() as conn:
        rows = conn.execute("SELECT store_code, store_name FROM stores ORDER BY store_code").fetchall()
    return {"items": rows}


@router.get("/api/stores/{code}")
def api_store(code: str):
    row = _fetch_store(code)
    if row is None:
        return JSONResponse({"detail": "not_found"}, status_code=404)
    return _payload(row)
