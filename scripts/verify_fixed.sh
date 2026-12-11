#!/usr/bin/env bash
# solution（修正済み）で、4つの層の修正をそれぞれ別々に確かめる。
# どの層の修正を1つ戻しても、その層の検査（FAIL [Ln]）で終了コード 1 になる。
# 検査に使う目印（管理用IDの差し替え・監視に置く値・誤ったパスワード）は実行のたびに変える。
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-23320}"
DIRECT_PORT="${LAB_DIRECT_PORT:-23321}"
BASE_URL="http://127.0.0.1:${PORT}"
SERVICE_ID="lab-store-portal"

TMP_DIR="$(mktemp -d)"
ORIG_ST1002_ID=""
ORIG_ST1004_COPY=""
ORIG_ST1004_ID=""
ORIG_ST1003_COPY=""
DIRTY_ST1002_ID=0
DIRTY_ST1004_COPY=0
DIRTY_L3=0

cleanup() {
  if [[ "$DIRTY_ST1002_ID" -eq 1 && -n "$ORIG_ST1002_ID" ]]; then
    pg "UPDATE store_accounts SET admin_login_id = '${ORIG_ST1002_ID}' WHERE store_id = (SELECT store_id FROM stores WHERE store_code = 'ST-1002');" >/dev/null 2>&1 || true
  fi
  if [[ "$DIRTY_ST1004_COPY" -eq 1 && -n "$ORIG_ST1004_COPY" ]]; then
    pg "UPDATE stores SET catch_copy = \$lab_r\$${ORIG_ST1004_COPY}\$lab_r\$ WHERE store_code = 'ST-1004';" >/dev/null 2>&1 || true
  fi
  if [[ "$DIRTY_L3" -eq 1 ]]; then
    if [[ -n "$ORIG_ST1004_ID" ]]; then
      pg "UPDATE store_accounts SET admin_login_id = '${ORIG_ST1004_ID}' WHERE store_id = (SELECT store_id FROM stores WHERE store_code = 'ST-1004');" >/dev/null 2>&1 || true
    fi
    if [[ -n "$ORIG_ST1003_COPY" ]]; then
      pg "UPDATE stores SET catch_copy = \$lab_r\$${ORIG_ST1003_COPY}\$lab_r\$ WHERE store_code = 'ST-1003';" >/dev/null 2>&1 || true
    fi
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

fail() { echo "FAIL $*" >&2; exit 1; }
pg() { docker compose exec -T db psql -U postgres -d lab_store_portal -t -A -q -v ON_ERROR_STOP=1 -c "$1"; }
rand_id() { python3 -c 'import secrets; h=secrets.token_hex(6).upper(); print("LID-"+h[:4]+"-"+h[4:8]+"-"+h[8:12])'; }
rand_monitor_token() { python3 -c 'import secrets; h=secrets.token_hex(6).upper(); print("MON-"+h[:4]+"-"+h[4:8]+"-"+h[8:12])'; }

echo "=== [0] Waiting for ${SERVICE_ID} (hardened-solution) on ${BASE_URL}/ready ==="
ready_ok=0
for _ in $(seq 1 40); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if printf '%s' "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="lab-store-portal" and d.get("variant")=="hardened-solution" and d.get("stores_seeded")==4 else 1)' 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
[[ "$ready_ok" -eq 1 ]] || fail "[0] ${SERVICE_ID} (hardened-solution) did not become ready on ${BASE_URL}"

# このラボのDBに届いているか（正の対照）
seeded="$(pg "SELECT count(*) FROM store_accounts;")"
[[ "$seeded" == "4" ]] || fail "[0] expected 4 store_accounts in this lab's db, got '${seeded}'"

echo "=== [1] Layer 1: page source and public API carry only the 4 public fields ==="
ORIG_ST1002_ID="$(pg "SELECT admin_login_id FROM store_accounts WHERE store_id = (SELECT store_id FROM stores WHERE store_code = 'ST-1002');")"
ORIG_ST1004_COPY="$(pg "SELECT catch_copy FROM stores WHERE store_code = 'ST-1004';")"
new_id="$(rand_id)"
DIRTY_ST1002_ID=1
swapped="$(pg "UPDATE store_accounts SET admin_login_id = '${new_id}' WHERE store_id = (SELECT store_id FROM stores WHERE store_code = 'ST-1002') RETURNING admin_login_id;")"
[[ "$swapped" == "$new_id" ]] || fail "[L1] could not set a fresh admin_login_id marker (got '${swapped}')"
all_ids="$(pg "SELECT string_agg(admin_login_id, ',' ORDER BY account_id) FROM store_accounts;")"
tag="$(python3 -c 'import secrets; print(secrets.token_hex(4))')"
DIRTY_ST1004_COPY=1
pg "UPDATE stores SET catch_copy = catch_copy || ' </script><i>${tag}' WHERE store_code = 'ST-1004' RETURNING store_id;" >/dev/null

python3 - "$BASE_URL" "$all_ids" "$tag" <<'PY'
import json, re, sys, urllib.error, urllib.request

base, all_ids, tag = sys.argv[1], sys.argv[2].split(","), sys.argv[3]
if len(all_ids) != 4 or not all(all_ids):
    sys.exit(f"FAIL [L1]: unexpected id list {all_ids}")

def get(path):
    try:
        with urllib.request.urlopen(base + path, timeout=5) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")

def no_ids(label, text):
    low = text.lower()
    for v in all_ids:
        if v in text or v.lower() in low:
            sys.exit(f"FAIL [L1]: admin login id {v[:4]}... leaked in {label}")

public = {"store_code", "store_name", "catch_copy", "prefecture"}
names = {"ST-1001": "デモ雑貨ストア", "ST-1002": "サンプル食品ストア", "ST-1003": "テスト文具ストア", "ST-1004": "見本家具ストア"}

st, top = get("/")
if st != 200 or "デモ雑貨ストア" not in top:
    sys.exit(f"FAIL [L1]: top page status={st}")
no_ids("/", top)

st, lst = get("/api/stores")
if st != 200:
    sys.exit(f"FAIL [L1]: /api/stores status={st}")
items = json.loads(lst).get("items", [])
if [i.get("store_code") for i in items] != list(names) or any(set(i) != {"store_code", "store_name"} for i in items):
    sys.exit(f"FAIL [L1]: /api/stores unexpected items {items}")
no_ids("/api/stores", lst)

for code, name in names.items():
    st, page = get(f"/stores/{code}")
    if st != 200:
        sys.exit(f"FAIL [L1]: /stores/{code} status={st}")
    no_ids(f"/stores/{code}", page)
    if "render-debug" in page or "account_id" in page or "admin_login_id" in page:
        sys.exit(f"FAIL [L1]: internal markers remain in /stores/{code}")
    if f"<h1>{name}</h1>" not in page:
        sys.exit(f"FAIL [L1]: store name not rendered on /stores/{code}")
    m = re.search(r'<script id="store-data" type="application/json">(.*?)</script>', page, re.S)
    if not m:
        sys.exit(f"FAIL [L1]: script#store-data missing on /stores/{code}")
    emb = json.loads(m.group(1))
    if set(emb) != public or emb["store_code"] != code or emb["store_name"] != name:
        sys.exit(f"FAIL [L1]: embedded keys {sorted(emb)} on /stores/{code}")
    st, api = get(f"/api/stores/{code}")
    if st != 200:
        sys.exit(f"FAIL [L1]: /api/stores/{code} status={st}")
    no_ids(f"/api/stores/{code}", api)
    obj = json.loads(api)
    if set(obj) != public or obj["store_code"] != code:
        sys.exit(f"FAIL [L1]: /api/stores/{code} keys {sorted(obj)}")
    if code == "ST-1004":
        if f"</script><i>{tag}" in page:
            sys.exit("FAIL [L1]: catch_copy broke out of the page (</script> not escaped)")
        if emb["catch_copy"].endswith(f"</script><i>{tag}") is False:
            sys.exit("FAIL [L1]: escaped catch_copy did not round-trip in store-data")

for path in ("/stores/ST-9999", "/api/stores/ST-9999"):
    st, _ = get(path)
    if st != 404:
        sys.exit(f"FAIL [L1]: {path} expected 404, got {st}")
for path in ("/stores/ST-1001%00", "/api/stores/ST-1001%00"):
    st, _ = get(path)
    if st not in (400, 404):
        sys.exit(f"FAIL [L1]: {path} expected 400 or 404, got {st}")
print("PASS [L1]: /, /api/stores and 4 store pages/APIs carry no admin login id (fresh marker included), only the 4 public fields, no debug comment, escaped JSON, 404 for unknown, 400/404 for NUL.")
PY
docker compose exec -T app python3 -c 'import sys, urllib.error, urllib.request
for p in ("/stores/ST-1001%00", "/api/stores/ST-1001%00"):
    try:
        urllib.request.urlopen("http://127.0.0.1:8000" + p, timeout=5)
        sys.exit(f"FAIL [L1]: direct app {p} unexpectedly returned 200")
    except urllib.error.HTTPError as e:
        if e.code != 404:
            sys.exit(f"FAIL [L1]: direct app {p} expected 404, got {e.code}")'
pg "UPDATE store_accounts SET admin_login_id = '${ORIG_ST1002_ID}' WHERE store_id = (SELECT store_id FROM stores WHERE store_code = 'ST-1002') RETURNING account_id;" >/dev/null
DIRTY_ST1002_ID=0
pg "UPDATE stores SET catch_copy = \$lab_r\$${ORIG_ST1004_COPY}\$lab_r\$ WHERE store_code = 'ST-1004' RETURNING store_id;" >/dev/null
DIRTY_ST1004_COPY=0

echo "=== [2] Layer 2: login needs the right id/password pair; id-only and bad inputs are refused ==="
id1001="$(pg "SELECT a.admin_login_id FROM store_accounts a JOIN stores s ON s.store_id = a.store_id WHERE s.store_code = 'ST-1001';")"
id1002="$(pg "SELECT a.admin_login_id FROM store_accounts a JOIN stores s ON s.store_id = a.store_id WHERE s.store_code = 'ST-1002';")"
python3 - "$BASE_URL" "$id1001" "$id1002" <<'PY'
import json, secrets, sys, urllib.error, urllib.request

base, id1001, id1002 = sys.argv[1:4]

def call(method, path, body=None, raw=None, token=None):
    data = raw if raw is not None else (json.dumps(body).encode() if body is not None else None)
    req = urllib.request.Request(base + path, data=data, method=method)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    if token is not None:
        req.add_header("Authorization", f"Bearer {token}")
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")

refused = [
    ("id only", {"login_id": id1001}),
    ("empty password", {"login_id": id1001, "password": ""}),
    ("null password", {"login_id": id1001, "password": None}),
    ("zero password", {"login_id": id1001, "password": 0}),
    ("list password", {"login_id": id1001, "password": ["demo-pass-1001"]}),
    ("wrong password", {"login_id": id1001, "password": "wrong-" + secrets.token_hex(4)}),
    ("other store password", {"login_id": id1002, "password": "demo-pass-1001"}),
    ("unknown id", {"login_id": "LID-" + secrets.token_hex(6).upper(), "password": "demo-pass-1001"}),
    ("too long password", {"login_id": id1001, "password": "x" * 4096}),
    ("nul in password", {"login_id": id1001, "password": "a\x00b"}),
    ("nul in login_id", {"login_id": "a\x00b", "password": "demo-pass-1001"}),
]
for label, body in refused:
    st, text = call("POST", "/seller/login", body)
    if st != 401 or json.loads(text) != {"detail": "invalid_credentials"}:
        sys.exit(f"FAIL [L2]: {label} expected 401 invalid_credentials, got {st} {text[:120]}")

st, _ = call("POST", "/seller/login", raw=b"not-json")
if st != 400:
    sys.exit(f"FAIL [L2]: malformed body expected 400, got {st}")

for label, tok in (("no token", None), ("bogus token", "bogus-" + secrets.token_hex(8))):
    st, text = call("GET", "/seller/api/orders", token=tok)
    if st != 401 or json.loads(text) != {"detail": "authentication_required"}:
        sys.exit(f"FAIL [L2]: orders with {label} expected 401, got {st}")

st, text = call("POST", "/seller/login", {"login_id": id1001, "password": "demo-pass-1001"})
if st != 200:
    sys.exit(f"FAIL [L2]: correct id/password expected 200, got {st}")
tok = json.loads(text).get("token")
if not isinstance(tok, str) or len(tok) < 32:
    sys.exit("FAIL [L2]: correct login returned no usable token")
st, text = call("GET", "/seller/api/orders", token=tok)
d = json.loads(text) if st == 200 else {}
names = [o.get("buyer_name") for o in d.get("orders", [])]
if st != 200 or d.get("store_code") != "ST-1001" or names != ["渡辺 健太", "中村 彩"]:
    sys.exit(f"FAIL [L2]: own orders expected ST-1001 buyers, got {st} {names}")
print(f"PASS [L2]: {len(refused)} id-only/bad credential forms -> 401, malformed -> 400, orders need a session, correct pair -> own 2 orders only.")
PY

echo "=== [3] Layer 3: the monitor reads page sources and records a planted admin login id (masked) ==="
pre_max="$(pg "SELECT coalesce(max(alert_id), 0) FROM exposure_alerts;")"
canary="$(rand_monitor_token)"
ORIG_ST1004_ID="$(pg "SELECT admin_login_id FROM store_accounts WHERE store_id = (SELECT store_id FROM stores WHERE store_code = 'ST-1004');")"
ORIG_ST1003_COPY="$(pg "SELECT catch_copy FROM stores WHERE store_code = 'ST-1003';")"
DIRTY_L3=1
pg "UPDATE store_accounts SET admin_login_id = '${canary}' WHERE store_id = (SELECT store_id FROM stores WHERE store_code = 'ST-1004') RETURNING account_id;" >/dev/null
pg "UPDATE stores SET catch_copy = catch_copy || ' 連絡用 ${canary}' WHERE store_code = 'ST-1003' RETURNING store_id;" >/dev/null
page3="$(curl -s -m 5 "${BASE_URL}/stores/ST-1003")"
case "$page3" in
  *"$canary"*) ;;
  *) fail "[L3] planted value is not on /stores/ST-1003 (positive control failed)" ;;
esac
detected=0
for _ in $(seq 1 30); do
  pg "SELECT coalesce(json_agg(t)::text, '[]') FROM (SELECT alert_id, page_path, finding_kind, masked_value FROM exposure_alerts WHERE alert_id > ${pre_max} ORDER BY alert_id) t;" > "$TMP_DIR/alerts.json"
  if python3 - "$TMP_DIR/alerts.json" <<'PY'
import json, pathlib, sys
rows = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").strip() or "[]")
paths = {r["page_path"] for r in rows}
sys.exit(0 if {"/stores/ST-1003", "/api/stores/ST-1003"} <= paths else 1)
PY
  then
    detected=1
    break
  fi
  sleep 1
done
pg "UPDATE store_accounts SET admin_login_id = '${ORIG_ST1004_ID}' WHERE store_id = (SELECT store_id FROM stores WHERE store_code = 'ST-1004') RETURNING account_id;" >/dev/null
pg "UPDATE stores SET catch_copy = \$lab_r\$${ORIG_ST1003_COPY}\$lab_r\$ WHERE store_code = 'ST-1003' RETURNING store_id;" >/dev/null
DIRTY_L3=0
[[ "$detected" -eq 1 ]] || fail "[L3] monitor did not record the planted id on /stores/ST-1003 and /api/stores/ST-1003 within 30s"
python3 - "$TMP_DIR/alerts.json" "$canary" <<'PY'
import json, pathlib, sys
raw = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
canary = sys.argv[2]
rows = json.loads(raw.strip() or "[]")
if canary in raw or canary.lower() in raw.lower():
    sys.exit("FAIL [L3]: exposure_alerts stores the admin login id unmasked")
expected_paths = {"/stores/ST-1003", "/api/stores/ST-1003"}
unexpected = [r for r in rows if r["page_path"] not in expected_paths]
if unexpected:
    sys.exit(f"FAIL [L3]: false-positive alert on unrelated path {unexpected}")
hits = [r for r in rows if r["page_path"] in expected_paths]
for r in hits:
    if r["finding_kind"] != "admin_login_id" or r["masked_value"] != canary[:4] + "****" + canary[-4:]:
        sys.exit(f"FAIL [L3]: unexpected alert row {r}")
print(f"PASS [L3]: monitor recorded {len(hits)} alerts for the non-LID planted id on ST-1003 (masked as {hits[0]['masked_value']}), no unrelated alerts, full value not stored.")
PY

echo "=== [4] Layer 4: no direct port, internal DB network, non-root app, split non-superuser DB roles ==="
code_direct=0
direct_resp="$(curl -sS -m 3 "http://127.0.0.1:${DIRECT_PORT}/ready" 2>/dev/null)" || code_direct=$?
if [[ "$code_direct" -ne 7 ]]; then
  case "$direct_resp" in
    *"${SERVICE_ID}"*) fail "[L4] ${SERVICE_ID} answered on direct port ${DIRECT_PORT}" ;;
    *) echo "NOTE [L4]: port ${DIRECT_PORT} returned curl rc=${code_direct} from another host service (not ${SERVICE_ID}); relying on docker inspect." ;;
  esac
fi
app_cid="$(docker compose ps -q app)"
db_cid="$(docker compose ps -q db)"
gw_cid="$(docker compose ps -q gateway)"
[[ -n "$app_cid" && -n "$db_cid" && -n "$gw_cid" ]] || fail "[L4] could not find this lab's containers"
python3 - "$app_cid" "$db_cid" "$gw_cid" "$PORT" <<'PY'
import json, subprocess, sys
app_cid, db_cid, gw_cid, port = sys.argv[1:5]
def ports(cid):
    return json.loads(subprocess.check_output(["docker", "inspect", "-f", "{{json .NetworkSettings.Ports}}", cid], text=True))
def nets(cid):
    return set(json.loads(subprocess.check_output(["docker", "inspect", "-f", "{{json .NetworkSettings.Networks}}", cid], text=True)).keys())
if any(v for v in ports(app_cid).values()):
    sys.exit(f"FAIL [L4]: app publishes host ports {ports(app_cid)}")
if any(v for v in ports(db_cid).values()):
    sys.exit(f"FAIL [L4]: db publishes host ports {ports(db_cid)}")
gw = ports(gw_cid)
b = gw.get("8080/tcp") or []
others = [k for k, v in gw.items() if v and k != "8080/tcp"]
if others or len(b) != 1 or b[0].get("HostIp") != "127.0.0.1" or b[0].get("HostPort") != port:
    sys.exit(f"FAIL [L4]: gateway binding is not only 127.0.0.1:{port}: {gw}")

db_nets = nets(db_cid)
gw_nets = nets(gw_cid)
app_nets = nets(app_cid)
if not db_nets:
    sys.exit("FAIL [L4]: db is attached to no networks")
for n in sorted(db_nets):
    internal = subprocess.check_output(["docker", "network", "inspect", "-f", "{{.Internal}}", n], text=True).strip()
    if internal != "true":
        sys.exit(f"FAIL [L4]: db network '{n}' is not internal (Internal={internal})")
if not db_nets.isdisjoint(gw_nets):
    sys.exit(f"FAIL [L4]: gateway and db share network(s): {sorted(db_nets & gw_nets)}")
if not (db_nets & app_nets) or not (gw_nets & app_nets):
    sys.exit(f"FAIL [L4]: unexpected app network topology app={sorted(app_nets)} db={sorted(db_nets)} gw={sorted(gw_nets)}")
PY
pid1_uid="$(docker compose exec -T app python3 -c 'print([l.split()[1] for l in open("/proc/1/status").read().splitlines() if l.startswith("Uid:")][0])')"
[[ -n "$pid1_uid" && "$pid1_uid" != "0" ]] || fail "[L4] app PID 1 runs as root (uid=${pid1_uid})"

docker compose exec -T app python3 - <<'PY'
import os, sys
import psycopg

def probe(url, label, denied, allowed):
    with psycopg.connect(url, autocommit=True) as conn:
        if conn.execute("SELECT usesuper FROM pg_user WHERE usename = current_user").fetchone()[0] is not False:
            sys.exit(f"FAIL [L4]: {label} role is a superuser")
        for name, sql in allowed:
            try:
                conn.execute(sql).fetchall()
            except psycopg.Error as e:
                sys.exit(f"FAIL [L4]: {label} needed query '{name}' failed sqlstate={e.sqlstate}")
        for name, sql in denied:
            try:
                with conn.transaction():
                    conn.execute(sql)
                    raise RuntimeError("unexpected success")
            except RuntimeError:
                sys.exit(f"FAIL [L4]: {label} '{name}' unexpectedly succeeded")
            except psycopg.Error as e:
                if e.sqlstate != "42501":
                    sys.exit(f"FAIL [L4]: {label} '{name}' failed with sqlstate={e.sqlstate} (expected 42501)")

public_denied = [
    ("read admin_login_id", "SELECT admin_login_id FROM store_accounts LIMIT 1"),
    ("read password_hash", "SELECT password_hash FROM store_accounts LIMIT 1"),
    ("read contact_phone", "SELECT contact_phone FROM store_accounts LIMIT 1"),
    ("read buyer_phone", "SELECT buyer_phone FROM orders LIMIT 1"),
    ("read alerts", "SELECT masked_value FROM exposure_alerts LIMIT 1"),
    ("write alerts", "INSERT INTO exposure_alerts (page_path, finding_kind, masked_value) VALUES ('x','x','x')"),
    ("update stores", "UPDATE stores SET store_name = 'x' WHERE store_code = 'ST-1001'"),
    ("create table", "CREATE TABLE lab_probe_tmp (x int)"),
]
public_allowed = [("read public store columns", "SELECT store_code, store_name, catch_copy, prefecture FROM stores")]
app_denied = [
    ("read contact_phone", "SELECT contact_phone FROM store_accounts LIMIT 1"),
    ("read contact_email", "SELECT contact_email FROM store_accounts LIMIT 1"),
    ("update password_hash", "UPDATE store_accounts SET password_hash = 'x' WHERE account_id = 1"),
    ("delete stores", "DELETE FROM stores WHERE store_code = 'ST-1001'"),
    ("delete orders", "DELETE FROM orders WHERE order_id = 1"),
    ("read alerts", "SELECT masked_value FROM exposure_alerts LIMIT 1"),
    ("update alerts", "UPDATE exposure_alerts SET masked_value = 'x'"),
    ("delete alerts", "DELETE FROM exposure_alerts"),
    ("create table", "CREATE TABLE lab_probe_tmp (x int)"),
]
app_allowed = [
    ("read ids for login/monitor", "SELECT admin_login_id, password_hash FROM store_accounts"),
    ("read own orders columns", "SELECT order_code, buyer_name FROM orders WHERE store_id = 1"),
]
probe(os.environ["PUBLIC_DATABASE_URL"], "public-page", public_denied, public_allowed)
probe(os.environ["DATABASE_URL"], "login/monitor", app_denied, app_allowed)
print(f"PASS [L4]: public-page role denied {len(public_denied)} ops (42501), login/monitor role denied {len(app_denied)} ops (42501); both non-superuser; needed queries work.")
PY
echo "PASS [L4]: direct port ${DIRECT_PORT} closed, only gateway 127.0.0.1:${PORT} published, db isolated on internal backend network, app PID 1 uid=${pid1_uid}."

echo "ALL FIXED VERIFICATION CHECKS PASSED"
