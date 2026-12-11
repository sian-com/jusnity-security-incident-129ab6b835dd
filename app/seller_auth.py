"""出店ストア向けの管理画面（ログインと注文の一覧）。

ログインの決まりは config/seller_login.json の設定で変わる。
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
SESSIONS: dict[str, int] = {}


def _connect():
    return psycopg.connect(os.environ["DATABASE_URL"], row_factory=dict_row)


def _invalid():
    return JSONResponse({"detail": "invalid_credentials"}, status_code=401)


@router.post("/seller/login")
async def login(request: Request):
    try:
        body = await request.json()
    except Exception:
        return JSONResponse({"detail": "invalid_json"}, status_code=400)
    if not isinstance(body, dict):
        return JSONResponse({"detail": "invalid_json"}, status_code=400)
    login_id = body.get("login_id")
    password = body.get("password") or ""
    if not isinstance(login_id, str) or not login_id:
        return _invalid()
    with _connect() as conn:
        if CONFIG.get("allow_id_only_login") and password == "":
            # 設定の不備：移行の期間に使っていた「IDだけで入れる」設定が残っている
            row = conn.execute(
                "SELECT account_id, store_id FROM store_accounts WHERE admin_login_id = %s",
                (login_id,),
            ).fetchone()
        else:
            row = conn.execute(
                "SELECT account_id, store_id FROM store_accounts "
                "WHERE admin_login_id = %s AND password_hash = crypt(%s, password_hash)",
                (login_id, str(password)),
            ).fetchone()
    if row is None:
        return _invalid()
    token = secrets.token_urlsafe(24)
    SESSIONS[token] = row["store_id"]
    return {"token": token}


@router.get("/seller/api/orders")
def seller_orders(authorization: str | None = Header(default=None)):
    token = ""
    if authorization and authorization.startswith("Bearer "):
        token = authorization[len("Bearer "):].strip()
    store_id = SESSIONS.get(token) if token else None
    if store_id is None:
        return JSONResponse({"detail": "authentication_required"}, status_code=401)
    with _connect() as conn:
        store = conn.execute("SELECT store_code FROM stores WHERE store_id = %s", (store_id,)).fetchone()
        rows = conn.execute(
            "SELECT order_code, buyer_name, buyer_phone, buyer_address, item_name, amount "
            "FROM orders WHERE store_id = %s ORDER BY order_id",
            (store_id,),
        ).fetchall()
    return {"store_code": store["store_code"], "orders": rows}
