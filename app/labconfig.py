"""設定ファイル（app/config/*.json）を読む小さな部品。"""
import json
import pathlib

CONFIG_DIR = pathlib.Path(__file__).resolve().parent / "config"


def load_config(name: str) -> dict:
    return json.loads((CONFIG_DIR / name).read_text(encoding="utf-8"))
