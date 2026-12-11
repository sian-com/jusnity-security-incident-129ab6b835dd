"""教材用の小さな出店ストアのポータル（架空データだけを扱う）。"""
import os
from contextlib import asynccontextmanager

import psycopg
from fastapi import FastAPI

import monitor
import public_pages
import seller_auth

SERVICE = "lab-store-portal"
VARIANT = "hardened-solution"


@asynccontextmanager
async def lifespan(_app: FastAPI):
    monitor.start()
    yield


app = FastAPI(title="lab store portal", docs_url=None, redoc_url=None, openapi_url=None, lifespan=lifespan)
app.include_router(public_pages.router)
app.include_router(seller_auth.router)


@app.get("/ready")
def ready():
    with psycopg.connect(os.environ["PUBLIC_DATABASE_URL"]) as conn:
        seeded = conn.execute("SELECT count(store_code) FROM stores").fetchone()[0]
    return {"service": SERVICE, "variant": VARIANT, "stores_seeded": seeded}
