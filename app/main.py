"""学習ポータル（架空）の教材用アプリ（solution ブランチ：4層の修正済み）。

実在のシステムを再現したものではありません。公表された「個人情報を格納した領域に
適切なアクセス制限が設定されていなかった」という構造に対する、教材としての修正例です。
"""
import csv
import io
import os
import pathlib
import time
from contextlib import asynccontextmanager

import psycopg
from fastapi import FastAPI, Request
from fastapi.responses import HTMLResponse, JSONResponse, Response
from pydantic import BaseModel

SERVICE_ID = "jusnity-learning-portal-lab"
VARIANT = "hardened-solution"
DATABASE_URL = os.environ["DATABASE_URL"]
# 修正（構成層）：公開用と非公開用の置き場を分ける。Web サーバには PUBLIC_ROOT のボリュームだけを渡す
PUBLIC_ROOT = pathlib.Path(os.environ.get("PUBLIC_ROOT", "/data/public"))
PRIVATE_ROOT = pathlib.Path(os.environ.get("PRIVATE_ROOT", "/data/private"))
PUBLIC_PREFIX = "public/"

NOTICE_KEY = "public/portal_notice.txt"
EXPORT_KEY = "exports/member_export_20260401.csv"
NOTICE_TEXT = (
    "LAB-NOTICE-0401\n"
    "学習ポータル（架空）からのお知らせ：講座の日程は毎月第1月曜日に更新します。\n"
)
# 修正（データ層）：書き出しにはパスワードハッシュやトークンを含めない
EXPORT_COLUMNS = ["user_id", "display_name", "email", "affiliation", "role"]
NO_STORE = {"Cache-Control": "no-store"}


def connect():
    return psycopg.connect(DATABASE_URL, autocommit=True)


def wait_db() -> None:
    last = None
    for _ in range(30):
        try:
            with connect() as conn:
                conn.execute("SELECT 1")
            return
        except psycopg.OperationalError as exc:
            last = exc
            time.sleep(1)
    raise RuntimeError(f"database not reachable: {last}")


def object_path(key: str):
    """保管物のキーを実ファイルの場所に変換する。置き場の外に出るキーは None を返す。"""
    if key.startswith(PUBLIC_PREFIX):
        root, rel = PUBLIC_ROOT, key[len(PUBLIC_PREFIX):]
    else:
        root, rel = PRIVATE_ROOT, key
    base = root.resolve()
    path = (base / rel).resolve()
    if base not in path.parents:
        return None
    return path


def write_seed_objects() -> None:
    with connect() as conn:
        rows = conn.execute(
            "SELECT " + ", ".join(EXPORT_COLUMNS) + " FROM portal_users ORDER BY user_id"
        ).fetchall()
    buf = io.StringIO()
    writer = csv.writer(buf, lineterminator="\n")
    writer.writerow(EXPORT_COLUMNS)
    writer.writerows(rows)
    for key, text in ((NOTICE_KEY, NOTICE_TEXT), (EXPORT_KEY, buf.getvalue())):
        path = object_path(key)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")


# 存在しない利用者のログインで照合に使う bcrypt のダミーハッシュ（起動時に同じコスト 10 で作る）
DUMMY_HASH = {"value": ""}


def make_dummy_hash() -> None:
    with connect() as conn:
        DUMMY_HASH["value"] = conn.execute(
            "SELECT crypt(encode(gen_random_bytes(16), 'hex'), gen_salt('bf', 10))"
        ).fetchone()[0]


@asynccontextmanager
async def lifespan(_app):
    wait_db()
    make_dummy_hash()
    write_seed_objects()
    yield


app = FastAPI(
    title="Demo Learning Portal (lab)",
    lifespan=lifespan,
    docs_url=None,
    redoc_url=None,
    openapi_url=None,
)


def current_user(request: Request):
    auth = request.headers.get("authorization", "")
    if not auth.lower().startswith("bearer "):
        return None
    token = auth[7:].strip()
    if not token:
        return None
    with connect() as conn:
        row = conn.execute(
            "SELECT user_id, role FROM portal_users WHERE api_token = %s", (token,)
        ).fetchone()
    return {"user_id": row[0], "role": row[1]} if row else None


def client_addr(request: Request) -> str:
    return (request.headers.get("x-real-ip") or (request.client.host if request.client else "") or "-")[:64]


def record_access(user, object_key: str, decision: str, request: Request) -> bool:
    """修正（運用層）：許可・拒否の両方を記録する。氏名・メール・ハッシュ・トークンは書かない。"""
    try:
        with connect() as conn:
            conn.execute(
                "INSERT INTO storage_access_logs (actor_user_id, object_key, decision, client_addr) "
                "VALUES (%s, %s, %s, %s)",
                (user["user_id"] if user else None, object_key[:256], decision, client_addr(request)),
            )
        return True
    except psycopg.Error:
        return False


@app.get("/", response_class=HTMLResponse)
def index():
    return f"""<!doctype html>
<html lang="ja"><head><meta charset="utf-8"><title>学習ポータル（架空・教材用）</title></head>
<body data-service="{SERVICE_ID}">
<h1>学習ポータル（架空・教材用）</h1>
<p>公開のお知らせ：<a href="/files/public/portal_notice.txt">/files/public/portal_notice.txt</a></p>
<p>保管領域の API：<code>GET /api/storage/objects</code>、<code>GET /api/storage/objects/{{object_key}}</code></p>
<p>ログイン API：<code>POST /api/login</code>（JSON：email, password）</p>
</body></html>"""


@app.get("/ready")
def ready():
    with connect() as conn:
        users = conn.execute("SELECT count(*) FROM portal_users").fetchone()[0]
        keys = [r[0] for r in conn.execute("SELECT object_key FROM storage_objects").fetchall()]
    objects_ready = 0
    for key in keys:
        path = object_path(key)
        if path is not None and path.is_file():
            objects_ready += 1
    return {"service": SERVICE_ID, "variant": VARIANT, "users_seeded": users, "objects_ready": objects_ready}


class LoginBody(BaseModel):
    email: str
    password: str


@app.post("/api/login")
def login(body: LoginBody):
    # 修正（データ層）：bcrypt のハッシュと照合する（比較は DB の crypt() で行う）。
    # 存在しないメールアドレスでも同じコストのダミーハッシュで計算し、応答時間の差から利用者の有無を推測しにくくする
    with connect() as conn:
        row = conn.execute(
            "SELECT user_id, display_name, password_hash FROM portal_users WHERE email = %s",
            (body.email,),
        ).fetchone()
        stored = row[2] if row else DUMMY_HASH["value"]
        matched = conn.execute("SELECT %s = crypt(%s, %s)", (stored, body.password, stored)).fetchone()[0]
    if row is None or not matched:
        return JSONResponse({"detail": "invalid_credentials"}, status_code=401, headers=NO_STORE)
    return JSONResponse({"ok": True, "user_id": row[0], "display_name": row[1]}, headers=NO_STORE)


@app.get("/api/storage/objects")
def list_objects(request: Request):
    # 修正（権限層）：管理者以外には公開の物だけを見せる
    user = current_user(request)
    is_admin = bool(user and user["role"] == "admin")
    sql = "SELECT object_key, content_type, acl FROM storage_objects"
    if not is_admin:
        sql += " WHERE acl = 'public-read'"
    with connect() as conn:
        rows = conn.execute(sql + " ORDER BY object_key").fetchall()
    return JSONResponse(
        {"objects": [{"object_key": r[0], "content_type": r[1], "acl": r[2]} for r in rows]},
        headers=NO_STORE,
    )


def deny(status: int, detail: str) -> JSONResponse:
    return JSONResponse({"detail": detail}, status_code=status, headers=NO_STORE)


@app.get("/api/storage/objects/{object_key:path}")
def get_object(object_key: str, request: Request):
    user = current_user(request)
    with connect() as conn:
        row = conn.execute(
            "SELECT object_key, content_type, acl FROM storage_objects WHERE object_key = %s",
            (object_key,),
        ).fetchone()

    # 修正（権限層）：public-read と明示された物だけ誰でも取得できる。
    # それ以外（private、未知の値、登録の無いキー）は既定で拒否し、管理者だけに許可する。
    is_public = row is not None and row[2] == "public-read"
    if not is_public:
        if user is None:
            record_access(None, object_key, "denied_unauthenticated", request)
            return deny(401, "authentication_required")
        if user["role"] != "admin":
            record_access(user, object_key, "denied_forbidden", request)
            return deny(403, "forbidden")
        if row is None:
            record_access(user, object_key, "denied_not_found", request)
            return deny(404, "not_found")

    path = object_path(row[0])
    if path is None or not path.is_file():
        record_access(user, object_key, "denied_not_found", request)
        return deny(404, "not_found")
    # 記録できないときは非公開の物を返さない（記録の無い取得を作らない）
    if not record_access(user, row[0], "allowed", request) and not is_public:
        return deny(503, "audit_unavailable")
    headers = {} if is_public else dict(NO_STORE)
    headers["X-Content-Type-Options"] = "nosniff"
    return Response(path.read_bytes(), media_type=row[1], headers=headers)
