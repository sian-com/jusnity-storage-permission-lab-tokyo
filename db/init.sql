-- 学習ポータル（架空）の初期データ。氏名・所属・メールアドレスはすべて架空です。
CREATE ROLE portal_app LOGIN PASSWORD 'portal_app_demo_pass';

CREATE TABLE portal_users (
    user_id       integer PRIMARY KEY,
    display_name  text NOT NULL,
    email         text NOT NULL UNIQUE,
    affiliation   text NOT NULL,
    role          text NOT NULL CHECK (role IN ('admin', 'learner')),
    -- 設定の不備（教材用）：ソルトなしの SHA-256（速いハッシュ）で保存している
    password_hash text NOT NULL,
    api_token     text UNIQUE
);

CREATE TABLE storage_objects (
    object_key   text PRIMARY KEY,
    content_type text NOT NULL DEFAULT 'application/octet-stream',
    -- 設定の不備：ACL の既定値が「公開」。登録時に acl を書き忘れると誰でも取得できる
    acl          text NOT NULL DEFAULT 'public-read',
    description  text,
    created_at   timestamptz NOT NULL DEFAULT now()
);

-- 保管領域への取得記録を残すための表。main ではアプリが一度も書き込まない。
CREATE TABLE storage_access_logs (
    log_id        bigserial PRIMARY KEY,
    accessed_at   timestamptz NOT NULL DEFAULT now(),
    actor_user_id integer,
    object_key    text NOT NULL,
    decision      text NOT NULL,
    client_addr   text
);

INSERT INTO portal_users (user_id, display_name, email, affiliation, role, password_hash, api_token) VALUES
    (1, '高橋 次郎', 'jiro.takahashi@example.invalid', '東京都サンプル区 デジタル推進課', 'admin',
        encode(sha256('Lab-Admin-Pass-01'::bytea), 'hex'), 'tok_lab_admin'),
    (2, '山田 太郎', 'taro.yamada@example.invalid', '東京都サンプル区 総務課', 'learner',
        encode(sha256('Lab-Demo-Pass-01'::bytea), 'hex'), 'tok_lab_learner'),
    (3, '佐藤 花子', 'hanako.sato@example.invalid', '東京都サンプル区 税務課', 'learner',
        encode(sha256('Lab-Demo-Pass-01'::bytea), 'hex'), NULL),
    (4, '鈴木 一郎', 'ichiro.suzuki@example.invalid', '東京都サンプル区 福祉課', 'learner',
        encode(sha256('Lab-Demo-Pass-02'::bytea), 'hex'), NULL),
    (5, '伊藤 美咲', 'misaki.ito@example.invalid', '一般（区民）', 'learner',
        encode(sha256('Lab-Demo-Pass-03'::bytea), 'hex'), NULL),
    (6, '渡辺 健太', 'kenta.watanabe@example.invalid', '一般（区民）', 'learner',
        encode(sha256('Lab-Demo-Pass-04'::bytea), 'hex'), NULL);

-- 公開のお知らせは acl を明示。利用者一覧の書き出しは acl を書き忘れ、既定の public-read になっている
INSERT INTO storage_objects (object_key, content_type, acl, description) VALUES
    ('public/portal_notice.txt', 'text/plain; charset=utf-8', 'public-read', '公開のお知らせ');
INSERT INTO storage_objects (object_key, content_type, description) VALUES
    ('exports/member_export_20260401.csv', 'text/csv; charset=utf-8', '利用者一覧の書き出し（管理用）');

GRANT CONNECT ON DATABASE learning_portal TO portal_app;
GRANT USAGE ON SCHEMA public TO portal_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO portal_app;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO portal_app;
