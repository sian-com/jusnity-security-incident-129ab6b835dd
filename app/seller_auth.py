"""出店ストア向けの管理画面（ログインと注文の一覧）。

修正：IDとパスワードの組が正しいときだけ通す。IDだけで入れる処理を消し、
設定で戻そうとしても起動しない。
"""
import os
import secrets

import psycopg
from fastapi import APIRouter, Header, Request
from fastapi.responses import JSONResponse
from psycopg.rows import dict_row

from labconfig import load_config

router = APIRouter()
CONFIG = load_config("seller_login.json")
if CONFIG.get("allow_id_only_login"):
    raise RuntimeError("seller_login.allow_id_only_login must be false")

SESSIONS: dict[str, int] = {}
MAX_LEN = 128
NO_STORE = {"Cache-Control": "no-store"}


def _connect():
    return psycopg.connect(os.environ["DATABASE_URL"], row_factory=dict_row)


def _invalid():
    return JSONResponse({"detail": "invalid_credentials"}, status_code=401, headers=NO_STORE)


@router.post("/seller/login")
async def login(request: Request):
    try:
        body = await request.json()
    except Exception:
        return JSONResponse({"detail": "invalid_json"}, status_code=400, headers=NO_STORE)
    if not isinstance(body, dict):
        return JSONResponse({"detail": "invalid_json"}, status_code=400, headers=NO_STORE)
    login_id = body.get("login_id")
    password = body.get("password")
    # IDもパスワードも、空でない文字列のときだけ照合する
    if not isinstance(login_id, str) or not isinstance(password, str):
        return _invalid()
    if not (0 < len(login_id) <= MAX_LEN and 0 < len(password) <= MAX_LEN):
        return _invalid()
    if "\x00" in login_id or "\x00" in password:
        return _invalid()
    with _connect() as conn:
        row = conn.execute(
            "SELECT account_id, store_id FROM store_accounts "
            "WHERE admin_login_id = %s AND password_hash = crypt(%s, password_hash)",
            (login_id, password),
        ).fetchone()
    if row is None:
        return _invalid()
    token = secrets.token_urlsafe(32)
    SESSIONS[token] = row["store_id"]
    return JSONResponse({"token": token}, headers=NO_STORE)


@router.get("/seller/api/orders")
def seller_orders(authorization: str | None = Header(default=None)):
    token = ""
    if authorization and authorization.startswith("Bearer "):
        token = authorization[len("Bearer "):].strip()
    store_id = SESSIONS.get(token) if token else None
    if store_id is None:
        return JSONResponse({"detail": "authentication_required"}, status_code=401, headers=NO_STORE)
    with _connect() as conn:
        store = conn.execute("SELECT store_code FROM stores WHERE store_id = %s", (store_id,)).fetchone()
        rows = conn.execute(
            "SELECT order_code, buyer_name, buyer_phone, buyer_address, item_name, amount "
            "FROM orders WHERE store_id = %s ORDER BY order_id",
            (store_id,),
        ).fetchall()
    return JSONResponse({"store_code": store["store_code"], "orders": rows}, headers=NO_STORE)
