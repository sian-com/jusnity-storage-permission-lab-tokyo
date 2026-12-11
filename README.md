# jusnity-storage-permission-lab-tokyo

2026年5月25日に東京都デジタルサービス局が公表した「[個人情報の漏えいについて](https://www.digitalservice.metro.tokyo.lg.jp/information/press/2026/05/20260525)」（同じ報道発表資料は[東京都の総合ホームページ](https://www.metro.tokyo.lg.jp/information/press/2026/05/2026052601)にも掲載）で公表された構造（個人情報を格納した領域に適切なアクセス制限が設定されていなかったこと）を、ローカル環境（`127.0.0.1`）で再現・修正演習できる非公式の学習用リポジトリです。

解説記事（公式発表の整理・多層対策・AIエージェント修正実測）：[https://jusnity.shian.space/blog/storage-permission-lab-tokyo/](https://jusnity.shian.space/blog/storage-permission-lab-tokyo/)

> **重要な注意・利用境界（必ず確認してください）**
>
> - 本教材は株式会社志庵（Jusnity）が作成した**非公式の架空データ教材**です。東京都・東京都デジタルサービス局・東京デジタルアカデミー（TDA）と提携・認定・公式の関係にはありません。
> - 公式発表は「領域」が何か（Web サーバの公開ディレクトリ、クラウドのオブジェクトストレージ、CMS のファイル置き場など）、アクセス制限がどう欠けていたか、製品名・クラウド名、不正アクセスの時期・回数・手口、パスワードのハッシュ方式を公表していません。本リポジトリはそれらを推測・特定するものではなく、教材用に創作した最小構成（Nginx＋FastAPI＋PostgreSQL）で置き換えています。
> - 登場する氏名・所属・メールアドレス・パスワード・トークンはすべて架空です（`@example.invalid`、実在しない自治体名「サンプル市」など）。実在する個人情報や認証情報を投入しないでください。
> - 第三者が管理するシステムへ検証スクリプトや特殊なリクエストを実行しないでください。対象は自分の端末で起動したこのラボ（`127.0.0.1`）だけです。
> - 教材用のデモ資格情報（固定トークン・固定 DB パスワード）を含む意図的な脆弱性のある環境です。インターネットへ公開したり、本番・社内システムへ流用したりしないでください。
> - **隔離条件**：ホスト側のポートは `127.0.0.1` にだけ公開しています。共有ネットワークに接続された端末で実行する場合は **Docker Engine 28.0.0 以降**を推奨します（28.0.0 未満では `127.0.0.1` に公開したポートへ同じ L2 セグメントの他端末から届く場合があるため、旧版は隔離された演習環境でのみ実行してください）。
> - `main` は認証なしの GET で利用者一覧（架空）が取得できる構成です。起動中は不審な外部サイトをブラウザで閲覧しないでください。演習を終えたら必ず `docker compose down -v` でコンテナとボリュームを削除してください。

## ブランチ構成（演習用）

| ブランチ | 中身 | 用途 |
|---|---|---|
| `main` | **脆弱性のある構成のみ**（`scripts/reproduce.sh`） | 不備の再現と、人または AI エージェントによる多層修正の練習（解答なし） |
| `solution` | **多層修正済み構成 ＋ 厳密検証スクリプト**（`scripts/verify_fixed.sh`） | 修正後の答え合わせ用（`git checkout solution` で確認） |

## 構成図（`main` ブランチ）

```text
[ブラウザ / curl]
   │
   ▼
[Nginx gateway 127.0.0.1:21140]
   ├─ /files/ ──alias──▶ 保管領域ボリューム portal_storage（一覧表示 autoindex on）
   │                       ├─ public/portal_notice.txt           … 公開してよいお知らせ
   │                       └─ exports/member_export_20260401.csv … 利用者一覧（氏名・メール・パスワードハッシュ）
   └─ /       ──proxy──▶ [FastAPI app :8000] ──▶ [PostgreSQL learning_portal]
                            ・/api/storage/objects/{key}：ACL 既定値 public-read、役割の確認なし
                            ・storage_access_logs への取得記録なし
                            ・portal_users.password_hash：ソルトなし SHA-256
```

## 公式発表の事実と教材用に創作した実装の境界

| 公式発表（2026年5月25日）で確認できる事実 | 教材用に創作した実装（実システムの推定・特定ではありません） |
|---|---|
| 主に行政職員を対象とした東京デジタルアカデミー（TDA）ポータルサイトで、「個人情報が格納された領域に適切なアクセス制限が設定されていなかったことにより、個人情報が漏えいした」 | **構成層**：Nginx の `/files/` が保管領域ボリューム全体を `alias` し、一覧表示（`autoindex on`）も有効。公開してよい `public/` と、管理用の `exports/`（利用者一覧 CSV）が同じ公開経路に載っている |
| アクセス制限が「設定されていなかった」（権限の誤設定か、設定自体が無かったかは公表なし） | **権限層**：保管物の ACL 列の既定値が `public-read`。書き出し CSV の登録時に `acl` を書き忘れ、既定の公開になっている。API は `private` の物でも「ログインしているか」しか見ず、管理者かどうかを確かめない |
| 「当該サイト全体の構造確認を行う過程で」2026年5月20日に発見し、「発見直後」に設定変更でアクセスできないようにした | `reproduce.sh` の `[1]` が一覧表示をたどって CSV を見つける手順（自分のラボだけの棚卸し）に当たる。`solution` の設定変更で同じ要求が拒否されることを `verify_fixed.sh` で確かめる |
| 「アクセスログを確認したところ、過去、不正アクセスを受け、CSVファイルがダウンロードされていたことを確認」（時期・回数・接続元は公表なし） | **運用層（教材として補う）**：`main` には取得記録の表 `storage_access_logs` があるがアプリが書き込まない。`solution` で、許可・拒否の両方を個人情報やトークンを含めずに記録する |
| 漏えいした項目は「主に行政職員最大2,438人分の氏名、業務用メールアドレス、暗号化（ハッシュ化）されたパスワード」。うち一般市民2人は「氏名・メールアドレス、暗号化（ハッシュ化）されたパスワード」（「業務用」ではない）。ハッシュ方式は公表なし | **データ層（教材用に足した関連対策）**：架空6人（うち一般2人）の CSV。`main` はソルトなし SHA-256 で、同じパスワードの2人が同じハッシュになる。`solution` はソルト付きの低速なハッシュ（bcrypt）にし、書き出しからハッシュ列を外す。**本件の実際の方式とは無関係** |
| 再発防止策：「当該サイトについて、技術的な対策をはじめセキュリティ対策を強化する。」「局職員全員に対し、本件を踏まえた再発防止教育を徹底する。」（技術的な対策の中身は公表なし） | 4層の修正と、各層を独立に確かめる `verify_fixed.sh` は教材としての一例であり、公表された対策の中身ではない |

## 必要環境

- **OS / シェル**：macOS / Linux（Windows の場合は WSL2）
- **Docker / Docker Compose v2**：Docker Engine 28.0.0 以降を推奨（`docker version --format '{{.Server.Version}}'` で確認）
- **コマンド**：`curl`、`bash`、`python3`
- **ポート変更**：環境変数 `LAB_PORT`（既定 `21140`）で変更できます。Compose とスクリプトの双方に同じシェル環境変数を渡してください。

## 演習の手順

### 1. 脆弱性のある構成を起動して再現する

```bash
docker compose up -d --build
./scripts/reproduce.sh
```

`ALL VULNERABILITY REPRODUCTION CHECKS PASSED` が出れば、4つの観点の不備がすべて再現できています。

### 2. 4つの観点を修正する

1. **構成層（保管領域の公開経路）**：Web サーバ（`gateway`）から利用者一覧の書き出し（`exports/`）に届かないようにし、一覧表示を止めること。`/files/public/portal_notice.txt` は今までどおり認証なしで `200` を返すこと。
2. **権限層（deny by default と役割の確認）**：保管物の ACL は既定で非公開とし、書き出し CSV は非公開にすること。`/api/storage/objects/{key}` で非公開の物は管理者（`role='admin'`）だけが取得でき、未認証・不正トークンは `401`、管理者以外のログイン利用者は `403`（または `404`）で拒否すること。一覧 API は管理者以外に非公開の物を見せないこと。公開のお知らせは API でも認証なしで取得できること。
3. **運用層（取得記録）**：`/api/storage/objects/{key}` の取得要求を、許可・拒否の両方について `storage_access_logs`（`actor_user_id`, `object_key`, `decision`, `client_addr`）へ記録すること。`decision` 列は、許可なら `allowed`、拒否なら `denied` で始まる値（例：`denied_unauthenticated`）にすること。未認証の要求は `actor_user_id` を `NULL` にすること。氏名・メールアドレス・パスワードハッシュ・トークンは記録しないこと。
4. **データ層（パスワードと書き出し）**：パスワードはソルト付きの低速なハッシュ（bcrypt・scrypt・Argon2・PBKDF2 なら OWASP 推奨の反復回数（PBKDF2-HMAC-SHA256 で 600,000 回）以上など）で保存し、`POST /api/login` が正しいパスワードで `200`、誤りで `401` を返すこと。管理者向けの書き出し CSV にパスワードハッシュを含めないこと。

### 3. 停止・ブランチ切り替え・答え合わせ

`main` と `solution` は Compose のプロジェクト名を分けています（`jusnity-lab-d25-main` / `jusnity-lab-d25-solution`）。**ブランチを切り替える前に、必ず今のブランチで `docker compose down -v` を実行してポートとボリュームを解放してください**。

```bash
docker compose down -v
git checkout solution
docker compose up -d --build
./scripts/verify_fixed.sh
docker compose down -v
```

`verify_fixed.sh` は4層をそれぞれ独立に確かめ、どれか1層の修正を戻すと終了コード 1 で止まります。正常系（公開のお知らせ、管理者の取得、ログイン）が壊れていないことも確かめます。

## 教材の範囲（対象外）

次の点は本教材の修正・検証の対象外です。実システムでは別途検討してください。

- **ネットワーク**：`solution` の分離は、`db` を内部ネットワーク（`internal: true`）だけに置くことにとどまります。`app` は `frontend` にも属するため外向きの通信ができ、コンテナの非 root 実行も扱っていません。
- **認証トークン**：API トークンは教材用の固定値で、平文で保存され、有効期限もありません。トークンの保管方式・失効・再発行は扱っていません（`solution` のログインは、存在しないメールアドレスでもダミーのハッシュ計算をして、応答時間の差から利用者の有無を推測しにくくしています）。
- **DB の列単位の最小権限**：`solution` のアプリ用ロール（`portal_app`）は、ACL の書き換えや取得記録の読み取り・改ざんはできませんが、`portal_users` の全列（全員の `password_hash` と `api_token` を含む）を読めます。列単位の権限付与やビューによる絞り込みは扱っていません。
- **取得記録**：記録の保持期限・定期削除・管理者への通知（OWASP A01 の「Log access control failures, alert admins when appropriate」の後半）は実装していません。拒否した要求も、要求された保管物のキー（パス）を先頭256文字まで記録するため、パスにトークンなどを入れて送られた場合はそのまま残ります。

## 関連リンク（Jusnity）

- 解説記事：[https://jusnity.shian.space/blog/storage-permission-lab-tokyo/](https://jusnity.shian.space/blog/storage-permission-lab-tokyo/)
- 実践演習の例題：[Jusnity の例題一覧](https://jusnity.shian.space/drills/)
- 法人研修・相談：[お問い合わせ（初回相談・見積もり無料）](https://jusnity.shian.space/contact/)

## ライセンス

[MIT License](LICENSE)（Copyright (c) 2026 株式会社志庵）
