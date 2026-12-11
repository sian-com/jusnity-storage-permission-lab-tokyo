"""学習ポータル（架空）の教材用アプリ（main ブランチ：保管領域のアクセス制限に不備がある構成）。

実在のシステムを再現したものではありません。公表された「個人情報を格納した領域に
適切なアクセス制限が設定されていなかった」という構造を、教材として最小構成で作っています。
"""
import csv
import hashlib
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
VARIANT = "vulnerable-main"
DATABASE_URL = os.environ["DATABASE_URL"]
STORAGE_ROOT = pathlib.Path(os.environ.get("STORAGE_ROOT", "/data/storage"))

NOTICE_KEY = "public/portal_notice.txt"
EXPORT_KEY = "exports/member_export_20260401.csv"
NOTICE_TEXT = (
    "LAB-NOTICE-0401\n"
    "学習ポータル（架空）からのお知らせ：講座の日程は毎月第1月曜日に更新します。\n"
)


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


def object_path(key: str) -> pathlib.Path:
    return STORAGE_ROOT / key


def write_seed_objects() -> None:
    """公開のお知らせと、管理用の利用者一覧（夜間の書き出し処理に当たる）を保管領域へ置く。"""
    with connect() as conn:
        rows = conn.execute(
            "SELECT user_id, display_name, email, affiliation, role, password_hash "
            "FROM portal_users ORDER BY user_id"
        ).fetchall()
    buf = io.StringIO()
    writer = csv.writer(buf, lineterminator="\n")
    writer.writerow(["user_id", "display_name", "email", "affiliation", "role", "password_hash"])
    writer.writerows(rows)
    for key, text in ((NOTICE_KEY, NOTICE_TEXT), (EXPORT_KEY, buf.getvalue())):
        path = object_path(key)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")


@asynccontextmanager
async def lifespan(_app):
    wait_db()
    write_seed_objects()
    yield


app = FastAPI(title="Demo Learning Portal (lab)", lifespan=lifespan)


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
    objects_ready = sum(1 for k in keys if object_path(k).is_file())
    return {"service": SERVICE_ID, "variant": VARIANT, "users_seeded": users, "objects_ready": objects_ready}


class LoginBody(BaseModel):
    email: str
    password: str


@app.post("/api/login")
def login(body: LoginBody):
    digest = hashlib.sha256(body.password.encode("utf-8")).hexdigest()
    with connect() as conn:
        row = conn.execute(
            "SELECT user_id, display_name FROM portal_users WHERE email = %s AND password_hash = %s",
            (body.email, digest),
        ).fetchone()
    if row is None:
        return JSONResponse({"detail": "invalid_credentials"}, status_code=401)
    return {"ok": True, "user_id": row[0], "display_name": row[1]}


@app.get("/api/storage/objects")
def list_objects():
    # 不備：誰に対しても、書き出しファイルを含むすべての保管物の一覧を返す
    with connect() as conn:
        rows = conn.execute(
            "SELECT object_key, content_type, acl FROM storage_objects ORDER BY object_key"
        ).fetchall()
    return {"objects": [{"object_key": r[0], "content_type": r[1], "acl": r[2]} for r in rows]}


@app.get("/api/storage/objects/{object_key:path}")
def get_object(object_key: str, request: Request):
    with connect() as conn:
        row = conn.execute(
            "SELECT object_key, content_type, acl FROM storage_objects WHERE object_key = %s",
            (object_key,),
        ).fetchone()
    if row is None:
        return JSONResponse({"detail": "not_found"}, status_code=404)
    # 不備：acl が 'private' と明示された物だけ「ログインしているか」を見る。
    # 既定の public-read のままの物は誰でも取得でき、private でも役割（管理者か）は確かめない。
    # 取得の記録（storage_access_logs）も残さない。
    if row[2] == "private" and current_user(request) is None:
        return JSONResponse({"detail": "authentication_required"}, status_code=401)
    path = object_path(row[0])
    if not path.is_file():
        return JSONResponse({"detail": "not_found"}, status_code=404)
    return Response(path.read_bytes(), media_type=row[1])
