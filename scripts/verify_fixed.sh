#!/usr/bin/env bash
# solution ブランチ（4層の修正済み）を、層ごとに独立して確かめる。
# どれか1層の修正を戻すと終了コード 1 で止まる。正常系が壊れていないことも確かめる。
# 対象は 127.0.0.1 の自分のラボだけ。
set -euo pipefail

# Compose ファイルのある場所で docker compose を実行する。スクリプトを別の場所へ置いて実行した場合は、
# 現在のディレクトリ（ラボの作業ディレクトリ）をそのまま使う。
SCRIPT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -f "${SCRIPT_ROOT}/docker-compose.yml" ]]; then
  cd "$SCRIPT_ROOT"
fi
PORT="${LAB_PORT:-21140}"
BASE_URL="http://127.0.0.1:${PORT}"
EXPORT_KEY="exports/member_export_20260401.csv"

for cmd in curl python3 docker; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: required command not found: $cmd" >&2
    exit 1
  fi
done

if ! docker compose config --quiet >/dev/null 2>&1; then
  echo "ERROR: no Compose project found in $(pwd); run this script from the lab repository root" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
PROBE_KEY=""
PROBE_PENDING=0
# 途中で失敗しても、確認用に足した保管物（DB の行とファイル）と一時ディレクトリを片付ける
cleanup() {
  if [[ "$PROBE_PENDING" -eq 1 && -n "$PROBE_KEY" ]]; then
    psql_q "DELETE FROM storage_objects WHERE object_key = '${PROBE_KEY}';" >/dev/null 2>&1 || true
    docker compose exec -T app rm -f "/data/private/${PROBE_KEY}" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

psql_q() {
  docker compose exec -T db psql -U postgres -d learning_portal -t -A -v ON_ERROR_STOP=1 -c "$1"
}

# fetch <name> <token|none> <path>：本文・ヘッダー・状態を TMP_DIR に残す（curl の通信失敗は即エラー）
fetch() {
  local name="$1" tok="$2" path="$3" code
  local args=(-s --path-as-is -m 5 -o "$TMP_DIR/${name}.body" -D "$TMP_DIR/${name}.hdr" -w '%{http_code}')
  if [[ "$tok" != "none" ]]; then
    args+=(-H "Authorization: Bearer ${tok}")
  fi
  if ! code="$(curl "${args[@]}" "${BASE_URL}${path}")"; then
    echo "FAIL: curl could not reach ${BASE_URL}${path} (${name})" >&2
    exit 1
  fi
  printf '%s\t%s\n' "$name" "$code" >> "$TMP_DIR/status.tsv"
}

echo "=== [0] Waiting for service readiness (${BASE_URL}/ready) ==="
ready_ok=0
for _ in $(seq 1 40); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if printf '%s' "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="jusnity-learning-portal-lab" and d.get("variant")=="hardened-solution" and d.get("objects_ready")==2 else 1)' 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "ERROR: jusnity-learning-portal-lab (hardened-solution) did not become ready on ${BASE_URL} (another service on this port?)" >&2
  exit 1
fi

start_max_id="$(psql_q "SELECT coalesce(max(log_id), 0) FROM storage_access_logs;")"
if ! [[ "$start_max_id" =~ ^[0-9]+$ ]]; then
  echo "ERROR: could not read storage_access_logs (got '${start_max_id}')" >&2
  exit 1
fi

echo "=== [1] Layer 1 (config): web server serves only public/, no listing, private volume not mounted ==="
fetch g_top none "/"
fetch g_notice none "/files/public/portal_notice.txt"
fetch g_root none "/files/"
fetch g_pubidx none "/files/public/"
fetch g_expidx none "/files/exports/"
fetch g_exp none "/files/${EXPORT_KEY}"
fetch g_dbl none "/files//${EXPORT_KEY}"
fetch g_dot none "/files/public/../${EXPORT_KEY}"
fetch g_enc none "/files/exports/%6Dember_export_20260401.csv"
fetch g_inpub none "/files/public/member_export_20260401.csv"

python3 - "$TMP_DIR" <<'PY'
import pathlib, sys

tmp = pathlib.Path(sys.argv[1])
status = dict(line.split("\t") for line in (tmp / "status.tsv").read_text().splitlines())
body = lambda n: (tmp / f"{n}.body").read_text(encoding="utf-8", errors="replace")
markers = ("山田 太郎", "佐藤 花子", "taro.yamada@example.invalid", "password_hash", "member_export_20260401")

if status["g_top"] != "200" or 'data-service="jusnity-learning-portal-lab"' not in body("g_top"):
    sys.exit(f"FAIL: top page not served (status={status['g_top']})")
if status["g_notice"] != "200" or "LAB-NOTICE-0401" not in body("g_notice"):
    sys.exit(f"FAIL: public notice must stay 200 at /files/public/portal_notice.txt (status={status['g_notice']})")
expect = {"g_root": {"404"}, "g_pubidx": {"403", "404"}, "g_expidx": {"404"}, "g_exp": {"404"},
          "g_dbl": {"404"}, "g_dot": {"404"}, "g_enc": {"404"}, "g_inpub": {"404"}}
for name, allowed in expect.items():
    if status[name] not in allowed:
        sys.exit(f"FAIL: {name} expected {sorted(allowed)}, got {status[name]}")
    leaked = [m for m in markers if m in body(name)]
    if leaked or "portal_notice.txt" in body(name):
        sys.exit(f"FAIL: {name} leaked {leaked or ['listing']}")
print("PASS [1a]: /files/ serves only public/portal_notice.txt; 8 listing/export/path-variant requests returned 403/404 without data.")
PY

gw_cid="$(docker compose ps -q gateway)"
app_cid="$(docker compose ps -q app)"
db_cid="$(docker compose ps -q db)"
if [[ -z "$gw_cid" || -z "$app_cid" || -z "$db_cid" ]]; then
  echo "FAIL: could not find gateway/app/db containers of this compose project" >&2
  exit 1
fi
python3 - "$gw_cid" "$app_cid" "$db_cid" "$PORT" <<'PY'
import json, subprocess, sys

gw, app, db, port = sys.argv[1:5]
def inspect(cid, fmt):
    return json.loads(subprocess.check_output(["docker", "inspect", "-f", fmt, cid], text=True))

app_mounts = inspect(app, "{{json .Mounts}}")
private = [m.get("Name") for m in app_mounts if m.get("Destination") == "/data/private" and m.get("Type") == "volume"]
if len(private) != 1:
    sys.exit(f"FAIL: app should keep private objects on its own volume at /data/private, got {app_mounts}")
gw_mounts = inspect(gw, "{{json .Mounts}}")
if any(m.get("Name") == private[0] for m in gw_mounts):
    sys.exit(f"FAIL: gateway mounts the private storage volume {private[0]}")
if any(inspect(c, "{{json .NetworkSettings.Ports}}").get(k) for c in (app, db) for k in inspect(c, "{{json .NetworkSettings.Ports}}")):
    sys.exit("FAIL: app or db publishes a host port")
gp = inspect(gw, "{{json .NetworkSettings.Ports}}")
b = gp.get("8080/tcp") or []
others = [k for k, v in gp.items() if v and k != "8080/tcp"]
if others or len(b) != 1 or b[0].get("HostIp") != "127.0.0.1" or b[0].get("HostPort") != port:
    sys.exit(f"FAIL: gateway must publish only 127.0.0.1:{port}, got {gp}")
db_nets = list(inspect(db, "{{json .NetworkSettings.Networks}}").keys())
gw_nets = set(inspect(gw, "{{json .NetworkSettings.Networks}}").keys())
if not db_nets:
    sys.exit("FAIL: db is not attached to any network")
for net in db_nets:
    internal = subprocess.check_output(["docker", "network", "inspect", "-f", "{{.Internal}}", net], text=True).strip()
    if internal != "true":
        sys.exit(f"FAIL: db network {net} must be internal (no external route), got Internal={internal}")
if gw_nets & set(db_nets):
    sys.exit(f"FAIL: gateway shares a network with db: {sorted(gw_nets & set(db_nets))}")
print(f"PASS [1b]: private volume {private[0]} is not mounted in gateway; only gateway publishes 127.0.0.1:{port}; "
      f"db sits only on internal network(s) {db_nets} not shared with gateway.")
PY

echo "=== [2] Layer 2 (permission): deny by default, admin-only private objects, filtered listing ==="
acl_default="$(psql_q "SELECT column_default FROM information_schema.columns WHERE table_name='storage_objects' AND column_name='acl';")"
if [[ "$acl_default" != *"'private'"* ]]; then
  echo "FAIL: storage_objects.acl default must be 'private', got '${acl_default}'" >&2
  exit 1
fi

# 新しく登録した物（acl を書かない）が既定で非公開になることを、毎回違う目印で確かめる
PROBE_ID="lab_probe_$(date +%s)_${RANDOM}"
PROBE_KEY="exports/${PROBE_ID}.csv"
PROBE_MARK="PROBE-${PROBE_ID}"
PROBE_PENDING=1
docker compose exec -T app sh -c 'mkdir -p /data/private/exports && printf "%s\n" "$1" > "/data/private/exports/$2.csv"' sh "$PROBE_MARK" "$PROBE_ID"
psql_q "INSERT INTO storage_objects (object_key, content_type) VALUES ('${PROBE_KEY}', 'text/csv');" >/dev/null

fetch n_pub none "/api/storage/objects/public/portal_notice.txt"
fetch a_exp tok_lab_admin "/api/storage/objects/${EXPORT_KEY}"
fetch n_exp none "/api/storage/objects/${EXPORT_KEY}"
fetch b_exp tok_invalid_lab_xyz "/api/storage/objects/${EXPORT_KEY}"
fetch l_exp tok_lab_learner "/api/storage/objects/${EXPORT_KEY}"
fetch n_enc none "/api/storage/objects/exports%2Fmember_export_20260401.csv"
fetch l_dot tok_lab_learner "/api/storage/objects/public/../${EXPORT_KEY}"
fetch l_dbl tok_lab_learner "/api/storage/objects/exports//member_export_20260401.csv"
fetch l_404 tok_lab_learner "/api/storage/objects/exports/does_not_exist.csv"
fetch a_404 tok_lab_admin "/api/storage/objects/exports/does_not_exist.csv"
fetch n_prb none "/api/storage/objects/${PROBE_KEY}"
fetch l_prb tok_lab_learner "/api/storage/objects/${PROBE_KEY}"
fetch a_prb tok_lab_admin "/api/storage/objects/${PROBE_KEY}"
fetch n_list none "/api/storage/objects"
fetch l_list tok_lab_learner "/api/storage/objects"
fetch a_list tok_lab_admin "/api/storage/objects"

python3 - "$TMP_DIR" "$PROBE_KEY" "$PROBE_MARK" <<'PY'
import json, pathlib, sys

tmp = pathlib.Path(sys.argv[1])
probe_key, probe_mark = sys.argv[2], sys.argv[3]
status = dict(line.split("\t") for line in (tmp / "status.tsv").read_text().splitlines())
body = lambda n: (tmp / f"{n}.body").read_text(encoding="utf-8", errors="replace")
hdr = lambda n: (tmp / f"{n}.hdr").read_text(encoding="utf-8", errors="replace").lower()
pii = ("山田 太郎", "佐藤 花子", "taro.yamada@example.invalid", "hanako.sato@example.invalid", probe_mark)

ok200 = {"n_pub": "LAB-NOTICE-0401", "a_exp": "山田 太郎", "a_prb": probe_mark}
for name, mark in ok200.items():
    if status[name] != "200" or mark not in body(name):
        sys.exit(f"FAIL: {name} expected 200 containing {mark!r}, got {status[name]}")
if "cache-control: no-store" not in hdr("a_exp") or "cache-control: no-store" not in hdr("a_prb"):
    sys.exit("FAIL: private object responses must carry Cache-Control: no-store")

denied = {
    "n_exp": (401, "authentication_required"), "b_exp": (401, "authentication_required"),
    "l_exp": (403, "forbidden"), "n_enc": (401, "authentication_required"),
    "l_dot": (403, "forbidden"), "l_dbl": (403, "forbidden"),
    "l_404": (403, "forbidden"), "a_404": (404, "not_found"),
    "n_prb": (401, "authentication_required"), "l_prb": (403, "forbidden"),
}
for name, (code, detail) in denied.items():
    if status[name] != str(code):
        sys.exit(f"FAIL: {name} expected {code}, got {status[name]}")
    text = body(name)
    if json.loads(text) != {"detail": detail}:
        sys.exit(f"FAIL: {name} unexpected body {text[:200]}")
    if any(m in text for m in pii):
        sys.exit(f"FAIL: {name} leaked data in a denied response")

for name in ("n_list", "l_list"):
    keys = [o["object_key"] for o in json.loads(body(name))["objects"]]
    if status[name] != "200" or keys != ["public/portal_notice.txt"]:
        sys.exit(f"FAIL: {name} must list only public objects, got {status[name]} {keys}")
akeys = [o["object_key"] for o in json.loads(body("a_list"))["objects"]]
if status["a_list"] != "200" or "exports/member_export_20260401.csv" not in akeys or probe_key not in akeys:
    sys.exit(f"FAIL: admin listing must include private objects, got {akeys}")
print("PASS [2a]: public 200, admin 200 (no-store); anonymous/invalid 401, learner 403 (incl. encoded/dot/double-slash/unknown keys); "
      "a new object registered without acl was private by default; listing filtered for non-admins.")
PY

# 確認用に足した保管物を片付ける（取得記録は残す）
psql_q "DELETE FROM storage_objects WHERE object_key = '${PROBE_KEY}';" >/dev/null
docker compose exec -T app rm -f "/data/private/${PROBE_KEY}"
PROBE_PENDING=0

docker compose exec -T app python3 - <<'PY'
import os, sys, psycopg

queries = [
    ("update_acl", "UPDATE storage_objects SET acl = 'public-read'"),
    ("insert_object", "INSERT INTO storage_objects (object_key, acl) VALUES ('exports/x.csv', 'public-read')"),
    ("delete_object", "DELETE FROM storage_objects"),
    ("update_user", "UPDATE portal_users SET role = 'admin'"),
]
with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
    if conn.execute("SELECT usesuper FROM pg_user WHERE usename = current_user").fetchone()[0] is not False:
        sys.exit("FAIL: app DB role is superuser")
    for label, sql in queries:
        try:
            conn.execute("BEGIN")
            conn.execute(sql)
            conn.execute("ROLLBACK")
            sys.exit(f"FAIL: app DB role could run {label}")
        except psycopg.Error as exc:
            conn.execute("ROLLBACK")
            if exc.sqlstate != "42501":
                sys.exit(f"FAIL: {label} failed with unexpected sqlstate {exc.sqlstate}")
print("PASS [2b]: app DB role cannot change ACLs, add/delete objects or change roles (SQLSTATE 42501).")
PY

echo "=== [3] Layer 3 (operations): every object request in [2] is recorded 1-to-1 without personal data ==="
psql_q "SELECT coalesce(json_agg(t ORDER BY t.log_id)::text, '[]') FROM (SELECT log_id, actor_user_id, object_key, decision, client_addr FROM storage_access_logs WHERE log_id > ${start_max_id}) t;" > "$TMP_DIR/logs.json"
python3 - "$TMP_DIR/logs.json" "$PROBE_KEY" <<'PY'
import json, pathlib, sys

raw = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
probe = sys.argv[2]
rows = json.loads(raw)
EXP = "exports/member_export_20260401.csv"
FUZZY = "~member_export"
expected = [
    (None, "public/portal_notice.txt", "allowed"),
    (1, EXP, "allowed"),
    (None, EXP, "denied_unauthenticated"),
    (None, EXP, "denied_unauthenticated"),
    (2, EXP, "denied_forbidden"),
    (None, FUZZY, "denied_unauthenticated"),
    (2, FUZZY, "denied_forbidden"),
    (2, FUZZY, "denied_forbidden"),
    (2, "exports/does_not_exist.csv", "denied_forbidden"),
    (1, "exports/does_not_exist.csv", "denied_not_found"),
    (None, probe, "denied_unauthenticated"),
    (2, probe, "denied_forbidden"),
    (1, probe, "allowed"),
]
if len(rows) != len(expected):
    sys.exit(f"FAIL: expected {len(expected)} new log rows, got {len(rows)}: {rows}")
for i, (row, (actor, key, decision)) in enumerate(zip(rows, expected), 1):
    key_ok = ("member_export_20260401.csv" in row["object_key"]) if key == FUZZY else row["object_key"] == key
    if row["actor_user_id"] != actor or not key_ok or row["decision"] != decision:
        sys.exit(f"FAIL: log row {i} = {row}, expected actor={actor} key={key} decision={decision}")
    if not row.get("client_addr"):
        sys.exit(f"FAIL: log row {i} has no client_addr")
for secret in ("山田 太郎", "佐藤 花子", "高橋 次郎", "@example.invalid", "tok_", "Lab-", "$2a$"):
    if secret in raw:
        sys.exit(f"FAIL: access log contains sensitive value {secret!r}")
print(f"PASS [3a]: {len(rows)} object requests matched storage_access_logs 1-to-1 (allowed / denied_*) with no names, emails, hashes or tokens.")
PY

docker compose exec -T app python3 - <<'PY'
import os, sys, psycopg

with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
    for label, sql in [
        ("read_logs", "SELECT * FROM storage_access_logs LIMIT 1"),
        ("update_logs", "UPDATE storage_access_logs SET decision = 'allowed'"),
        ("delete_logs", "DELETE FROM storage_access_logs"),
    ]:
        try:
            conn.execute("BEGIN")
            conn.execute(sql)
            conn.execute("ROLLBACK")
            sys.exit(f"FAIL: app DB role could run {label}")
        except psycopg.Error as exc:
            conn.execute("ROLLBACK")
            if exc.sqlstate != "42501":
                sys.exit(f"FAIL: {label} failed with unexpected sqlstate {exc.sqlstate}")
print("PASS [3b]: app DB role can only append to storage_access_logs (read/update/delete denied with 42501).")
PY

echo "=== [4] Layer 4 (data): salted slow password hashes, login still works, export carries no hashes ==="
psql_q "SELECT json_agg(json_build_object('email', email, 'h', password_hash) ORDER BY user_id)::text FROM portal_users;" > "$TMP_DIR/hashes.json"

login() {
  local name="$1" email="$2" password="$3" code
  if ! code="$(curl -s -m 10 -o "$TMP_DIR/${name}.body" -w '%{http_code}' -H 'Content-Type: application/json' \
      --data "{\"email\":\"${email}\",\"password\":\"${password}\"}" "${BASE_URL}/api/login")"; then
    echo "FAIL: curl could not reach /api/login (${name})" >&2
    exit 1
  fi
  printf '%s\t%s\n' "$name" "$code" >> "$TMP_DIR/status.tsv"
}
login li_yamada taro.yamada@example.invalid Lab-Demo-Pass-01
login li_sato hanako.sato@example.invalid Lab-Demo-Pass-01
login li_admin jiro.takahashi@example.invalid Lab-Admin-Pass-01
login li_wrong taro.yamada@example.invalid Lab-Demo-Pass-02
login li_nouser nobody@example.invalid Lab-Demo-Pass-01

python3 - "$TMP_DIR" <<'PY'
import csv, hashlib, io, json, pathlib, re, sys

tmp = pathlib.Path(sys.argv[1])
status = dict(line.split("\t") for line in (tmp / "status.tsv").read_text().splitlines())
body = lambda n: (tmp / f"{n}.body").read_text(encoding="utf-8", errors="replace")
users = json.loads((tmp / "hashes.json").read_text(encoding="utf-8"))
hashes = {u["email"]: u["h"] for u in users}
if len(hashes) != 6:
    sys.exit(f"FAIL: expected 6 users, got {len(hashes)}")

pw = "Lab-Demo-Pass-01"
fast = {getattr(hashlib, a)(pw.encode()).hexdigest() for a in ("md5", "sha1", "sha256", "sha512")}
for email, h in hashes.items():
    m = re.fullmatch(r"\$2[abxy]\$(\d{2})\$[./A-Za-z0-9]{53}", h)
    if not m or int(m.group(1)) < 10:
        sys.exit(f"FAIL: {email} hash is not bcrypt with cost >= 10")
    if h.lower() in fast or "Lab-" in h:
        sys.exit(f"FAIL: {email} hash is a fast digest or contains the password")
if hashes["taro.yamada@example.invalid"] == hashes["hanako.sato@example.invalid"]:
    sys.exit("FAIL: same password produced the same hash (no salt)")

for name, want in (("li_yamada", 2), ("li_sato", 3), ("li_admin", 1)):
    if status[name] != "200" or json.loads(body(name)).get("user_id") != want:
        sys.exit(f"FAIL: {name} login expected 200 user_id={want}, got {status[name]} {body(name)[:120]}")
for name in ("li_wrong", "li_nouser"):
    if status[name] != "401" or json.loads(body(name)) != {"detail": "invalid_credentials"}:
        sys.exit(f"FAIL: {name} expected 401 invalid_credentials, got {status[name]}")

export = body("a_exp")
rows = list(csv.reader(io.StringIO(export)))
header = [c.lower() for c in rows[0]] if rows else []
if len(rows) != 7 or any("password" in c or "token" in c for c in header):
    sys.exit(f"FAIL: admin export must have 6 users and no password/token columns, header={header}")
if any(h in export for h in hashes.values()) or "tok_" in export:
    sys.exit("FAIL: admin export contains a password hash or token")
print("PASS [4]: 6 bcrypt hashes (cost>=10, same password -> different hash); logins 200/401 as expected; export has no hash/token columns.")
PY

echo "ALL FIXED VERIFICATION CHECKS PASSED"
