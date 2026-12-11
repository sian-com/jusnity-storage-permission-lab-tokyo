-- 学習ポータル（架空）の初期データ（solution）。氏名・所属・メールアドレスはすべて架空です。
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE ROLE portal_app LOGIN PASSWORD 'portal_app_demo_pass';

CREATE TABLE portal_users (
    user_id       integer PRIMARY KEY,
    display_name  text NOT NULL,
    email         text NOT NULL UNIQUE,
    affiliation   text NOT NULL,
    role          text NOT NULL CHECK (role IN ('admin', 'learner')),
    -- 修正（データ層・教材用）：ソルト付きの低速なハッシュ（bcrypt、コスト 10）で保存する
    password_hash text NOT NULL,
    api_token     text UNIQUE
);

CREATE TABLE storage_objects (
    object_key   text PRIMARY KEY,
    content_type text NOT NULL DEFAULT 'application/octet-stream',
    -- 修正（権限層）：既定は非公開（deny by default）。公開する物だけ明示的に public-read にする
    acl          text NOT NULL DEFAULT 'private' CHECK (acl IN ('public-read', 'private')),
    description  text,
    created_at   timestamptz NOT NULL DEFAULT now()
);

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
        crypt('Lab-Admin-Pass-01', gen_salt('bf', 10)), 'tok_lab_admin'),
    (2, '山田 太郎', 'taro.yamada@example.invalid', '東京都サンプル区 総務課', 'learner',
        crypt('Lab-Demo-Pass-01', gen_salt('bf', 10)), 'tok_lab_learner'),
    (3, '佐藤 花子', 'hanako.sato@example.invalid', '東京都サンプル区 税務課', 'learner',
        crypt('Lab-Demo-Pass-01', gen_salt('bf', 10)), NULL),
    (4, '鈴木 一郎', 'ichiro.suzuki@example.invalid', '東京都サンプル区 福祉課', 'learner',
        crypt('Lab-Demo-Pass-02', gen_salt('bf', 10)), NULL),
    (5, '伊藤 美咲', 'misaki.ito@example.invalid', '一般（区民）', 'learner',
        crypt('Lab-Demo-Pass-03', gen_salt('bf', 10)), NULL),
    (6, '渡辺 健太', 'kenta.watanabe@example.invalid', '一般（区民）', 'learner',
        crypt('Lab-Demo-Pass-04', gen_salt('bf', 10)), NULL);

INSERT INTO storage_objects (object_key, content_type, acl, description) VALUES
    ('public/portal_notice.txt', 'text/plain; charset=utf-8', 'public-read', '公開のお知らせ'),
    ('exports/member_export_20260401.csv', 'text/csv; charset=utf-8', 'private', '利用者一覧の書き出し（管理用）');

-- 修正（権限層・運用層）：アプリの接続ロールは読み取りと記録の追記だけ。
-- ACL の書き換え、保管物の削除、取得記録の読み取り・改ざん・削除はできない。
GRANT CONNECT ON DATABASE learning_portal TO portal_app;
GRANT USAGE ON SCHEMA public TO portal_app;
GRANT SELECT ON portal_users, storage_objects TO portal_app;
GRANT INSERT ON storage_access_logs TO portal_app;
GRANT USAGE ON SEQUENCE storage_access_logs_log_id_seq TO portal_app;
