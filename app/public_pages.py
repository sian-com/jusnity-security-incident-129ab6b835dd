"""公開ページ（店舗一覧・各店舗のページ・公開API）。

刷新後の描画部品（renderer_generation v2）は、config/store_page.json の設定で
ページに埋め込むデータの項目を決める。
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


def _connect():
    return psycopg.connect(os.environ["PUBLIC_DATABASE_URL"], row_factory=dict_row)


def _fetch_store(code: str):
    # 刷新のときに、店舗の情報とアカウントの情報をまとめて読む形にした
    with _connect() as conn:
        return conn.execute(
            """
            SELECT s.store_code, s.store_name, s.catch_copy, s.prefecture,
                   a.account_id, a.admin_login_id
            FROM stores s
            JOIN store_accounts a ON a.store_id = s.store_id
            WHERE s.store_code = %s
            """,
            (code,),
        ).fetchone()


def _payload(row: dict) -> dict:
    fields = CONFIG["embed_fields"]
    if fields == "*":
        # 設定の不備：「すべての項目」を埋め込む設定のまま
        return dict(row)
    return {k: row[k] for k in fields if k in row}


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
    payload = _payload(row)
    debug = ""
    if CONFIG.get("render_debug_comment"):
        # 設定の不備：開発中の確かめ用のコメントが本番の出力にも残る
        debug = (
            f"<!-- render-debug generation={CONFIG.get('renderer_generation')} "
            f"account_id={row['account_id']} admin_login_id={row['admin_login_id']} -->"
        )
    body = f"""<!doctype html>
<html lang="ja">
<head><meta charset="utf-8"><title>{html.escape(row['store_name'])}</title></head>
<body>
{debug}
<h1>{html.escape(row['store_name'])}</h1>
<p class="catch">{html.escape(row['catch_copy'])}</p>
<p class="area">所在地：{html.escape(row['prefecture'])}</p>
<script id="store-data" type="application/json">{json.dumps(payload, ensure_ascii=False)}</script>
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
