# server — Haskell サーバー（Scotty + 4 種類の DB ライブラリ）

ブログの JSON API と、クライアント (Vue) の静的ファイルを配信する。
API・認証・ルーティングは共通（`core`）で、DB へのアクセスだけを 4 つのライブラリで書き分けている。
どれを選んでも API の動きは同じ（同じスモークテストと E2E テストが通る）。

| ディレクトリ | ライブラリ | 読み取り | 書き込み |
|---|---|---|---|
| `mssql-simple/` | [mssql-simple](https://hackage.haskell.org/package/mssql-simple) | ストアド（`callProc`。行は `FromRow` で列の順に受け取る） | ストアド |
| `hdbc/` | [HDBC](https://hackage.haskell.org/package/HDBC) + [HDBC-mssql](https://hackage.haskell.org/package/HDBC-mssql) | SQL 文を文字列で書き、`?` のプレースホルダーで値を渡す（`quickQuery'`。行は `[SqlValue]`） | ストアド（`EXEC ... @a = ?`） |
| `hrr/` | [HRR](https://hackage.haskell.org/package/relational-query)（relational-query-HDBC）+ HDBC-mssql | テーブル定義（`defineTableDefault`）から型付きの `Relation` を組み立てる（結合、集計、ウィンドウ関数、部分問い合わせ、プレースホルダー） | `insertValue` / `update` / `delete` とプレースホルダー（直接書き込み） |
| `persistent/` | [persistent](https://hackage.haskell.org/package/persistent) + [persistent-mssql](https://hackage.haskell.org/package/persistent-mssql) | エンティティの `get` / `getMany` / `selectList` / `count` とフィルター。集計だけ `rawSql` | エンティティの `insert` / `update` / `updateWhere` / `delete` / `deleteWhere`（直接書き込み） |

どのバックエンドも共通の方針:

- **書き込み**は 2 通り。
  - `mssql-simple/` と `hdbc/` はストアドプロシージャ（`../sql/05_create_procedures.sql`）。接続ユーザー（`wp_like_web`）はテーブルに書き込めない（`app_web_role` は SELECT と EXECUTE だけ）。業務エラー（ストアドの THROW 50001〜50005）は HTTP のステータスに変換する。
  - `hrr/` と `persistent/` は、そのライブラリでテーブルに直接書き込む。接続ユーザーは `wp_like_writer`（`app_writer_role`。`app_web_role` の権限に、sessions 以外のテーブルの INSERT / UPDATE / DELETE を足したもの）。
    ストアドが DB の中でしていた入力チェックと権限の判定は `core` の `WpLike.Rules` にまとめ（エラーメッセージもストアドと同じ）、重複・存在・「最後の admin」のように DB を読む判定は各バックエンドがそのライブラリで書く。1 回の操作を 1 つのトランザクションで行う。
    ストアドとの違いが出ないことは `test/rules.sh`（下記）で確かめている。
- **パスワード照合とセッションはどのバックエンドもストアド**（`user_get_auth` / `session_*`）。`users.password_hash` 列と `sessions` テーブルは直接読めない（DENY）。
  `sessions` はどのロールも直接書き込めないので、直接書き込むバックエンドも、ユーザーを無効にしたときやパスワードを再設定したときのセッションの削除は `session_delete_user` で行う（ユーザーの削除では外部キーの ON DELETE CASCADE で消える）。
- それ以外の読み取りは、`mssql-simple/` はストアド、ほかはそのライブラリらしい書き方でテーブルを SELECT する。条件・並び順・総件数はストアドと同じ（公開中の判定は DB の時刻 `SYSUTCDATETIME()` で行う）。
- 接続ユーザーの既定スキーマが `app` なので、テーブル名・ストアド名に `app.` は付けない。
- 1 回の操作（API の 1 リクエストの DB アクセス）は 1 つのトランザクション（`mssql-simple/` はストアド単位）。

## ビルドと起動

GHC 9.4 以降と cabal が必要（GHC 9.4.7 で動作確認）。バックエンドごとに別の cabal プロジェクトになっている
（persistent-mssql が resource-pool < 0.5 で、mssql-simple 版の resource-pool 0.5 と同じプロジェクトにできないため）。

```bash
cd server
WP_LIKE_DB_PASSWORD='...' ./run.sh mssql-simple   # または hdbc / hrr / persistent
```

`hrr` と `persistent` は直接書き込み用のログインで接続する（`run.sh` は `WP_LIKE_DB_USER` の既定を `wp_like_writer` にする）。
`WP_LIKE_DB_PASSWORD` にはそのパスワード（`../sql` の `WRITER_PASSWORD`）を渡す。

`run.sh` はそのバックエンドのディレクトリで `cabal run wp-like-server-<バックエンド>` を実行する
（初回はビルドする）。開発用に、`WP_LIKE_DB_TRUST_SERVER_CERTIFICATE` / `WP_LIKE_COOKIE_SECURE` を
指定しなければ `true` / `false` にする。直接ビルド・起動するなら:

```bash
cd server/hdbc
cabal build
WP_LIKE_DB_PASSWORD='...' WP_LIKE_DB_TRUST_SERVER_CERTIFICATE=true WP_LIKE_COOKIE_SECURE=false \
  cabal run wp-like-server-hdbc
```

`GET /api/health` の `backend` で、動いているバックエンドがわかる。

### 設定（環境変数）

| 変数 | 既定値 | 内容 |
|---|---|---|
| `WP_LIKE_PORT` | `3000` | HTTP のポート |
| `WP_LIKE_DB_HOST` / `WP_LIKE_DB_PORT` | `localhost` / `1433` | SQL Server |
| `WP_LIKE_DB_NAME` | `wp_like` | データベース名 |
| `WP_LIKE_DB_USER` | `wp_like_web` | 接続ユーザー（`../sql` の `APP_LOGIN`。`hrr` / `persistent` は `WRITER_LOGIN`） |
| `WP_LIKE_DB_PASSWORD` | （必須） | 接続ユーザーのパスワード（`../sql` の `APP_PASSWORD` / `WRITER_PASSWORD`） |
| `WP_LIKE_DB_TRUST_SERVER_CERTIFICATE` | `false` | サーバー証明書を検証しない。自己署名証明書の開発用サーバー（Docker など）だけ `true` |
| `WP_LIKE_DB_POOL_SIZE` | `10` | 接続プールの最大数 |
| `WP_LIKE_STATIC_DIR` | `../client`（なければ `../../client`） | クライアントの配置場所。なければ静的ファイルは配信しない |
| `WP_LIKE_COOKIE_SECURE` | `true` | セッションクッキーに Secure を付ける。HTTPS で配信しない開発環境だけ `false` |
| `WP_LIKE_SESSION_TTL_MINUTES` | `20160` | セッションの有効期間（分。既定は 14 日） |

## 構成

```
server/
  core/          共通（パッケージ wp-like-core）: API、認証、設定、モデル、Repo（DB アクセスの関数の組）
  mssql-simple/  バックエンド（wp-like-mssql-simple）
  hdbc/          バックエンド（wp-like-hdbc）
  hrr/           バックエンド（wp-like-hrr。hdbc/ の接続プールとセッションのストアド呼び出しを使う）
  persistent/    バックエンド（wp-like-persistent）
  run.sh         バックエンドを選んで起動する
  test/          スモークテスト、全バックエンドのテスト
```

各バックエンドは `newRepo :: Config -> IO Repo` を用意し、`app/Main.hs` で `runServer newRepo` するだけ。
`Repo`（`core/src/WpLike/Repo.hs`）は DB アクセスの関数のレコードで、API（`WpLike.Api`）はこれだけを使う。

### core

| モジュール | 内容 |
|---|---|
| `WpLike.Config` | 環境変数から設定を読む |
| `WpLike.Model` | API の JSON（ユーザー、記事、カテゴリ、リクエスト）。DB には依存しない |
| `WpLike.Repo` | DB アクセスの関数の組（`Repo`）。バックエンドの名前と、例外を API のエラーに変換する関数（`classifyError`）も持つ |
| `WpLike.Auth` | パスワード（bcrypt）とセッショントークン |
| `WpLike.Rules` | 直接書き込むバックエンド用の業務ルール（入力チェック、公開日時の決め方、記事の編集権限など）。DB に依存しない純粋な関数で、エラーはストアドと同じ |
| `WpLike.Error` | API のエラーと、ストアドのエラー番号から HTTP ステータスへの変換 |
| `WpLike.Api` | ルーティング、認証、ミドルウェア |
| `WpLike.Server` | 設定を読み、`Repo` を作ってサーバーを起動する |

### バックエンド

| モジュール | 内容 |
|---|---|
| `WpLike.Backend.MssqlSimple` | ストアドの呼び出し（1 ストアド 1 関数） |
| `WpLike.Backend.MssqlSimple.Db` | 接続プール（resource-pool）とストアドの呼び出し |
| `WpLike.Backend.MssqlSimple.Rows` | ストアドの結果の行（`FromRow`）。varchar の列は mssql-simple では `ByteString` でしか受け取れないので `Text` に直す |
| `WpLike.Backend.HDBC` | 読み取りの SQL（条件は文字列と値のリストで組み立てる）とストアドの呼び出し。読み取りは `Reads` として差し替えられる |
| `WpLike.Backend.HDBC.Db` | 接続プールとトランザクション（HDBC-mssql は暗黙のトランザクション。成功で commit、例外で rollback） |
| `WpLike.Backend.HDBC.Convert` | `[SqlValue]` の行とモデルの変換 |
| `WpLike.Backend.HRR` | `Repo` の組み立て（読み取りは `Read`、書き込みは `Write`。セッションは `hdbc/` のストアド呼び出し） |
| `WpLike.Backend.HRR.Read` | 読み取りの `Relation`（`Reads` を HRR で書いたもの） |
| `WpLike.Backend.HRR.Write` | 書き込みの `Insert` / `Update` / `Delete` と、判定に使う `Relation` |
| `WpLike.Backend.HRR.Params` | プレースホルダーに渡すレコード（`makeRelationalRecord`） |
| `WpLike.Backend.HRR.Table.*` | テーブル定義（`defineTableDefault`。列名が重なるので 1 テーブル 1 モジュール）。`UserAccounts` は password_hash を含む書き込み専用の users |
| `WpLike.Backend.Persistent` | エンティティでの読み書きと、セッションのストアドの呼び出し |
| `WpLike.Backend.Persistent.Schema` | エンティティ（既存のテーブルに合わせる。マイグレーションは使わない）。`Role` / `PostStatus` の `PersistField`。users は読み取り用の `DbUser`（password_hash なし）と書き込み専用の `DbUserAccount` の 2 つ |

### ライブラリごとの注意

- **mssql-simple**: varchar の列は `ByteString` でしか受け取れない（`Text` は nvarchar だけ）。
- **HDBC-mssql**: 暗黙のトランザクション（`commit` するまで確定しない）。`?` は `sp_executesql` のパラメーターになる。
  datetime2 は `SqlLocalTime`（タイムゾーンなし。DB には UTC で入れている）。エラー番号は `SqlError` の `seNativeError`。
- **HRR**: 文字列の `value` は `'...'`（`N` なし）のリテラルになり、nvarchar の列と日本語で比べられない。
  利用者の入力した文字列はプレースホルダーで渡す（数値や ASCII の定数はリテラルでよい）。
  プレースホルダーは使った回数だけ値が要る（同じ値を 2 か所で使うなら 2 つ渡す）。
  `SYSUTCDATETIME()` は `unsafeProjectSql`、OFFSET / FETCH は `relationalQuery'` の後置句で書く。
  テーブル定義は列を手で書く（`defineTableFromDB` はコンパイル時に DB が要る）。
  `Bool` の定数は `(0=0)` になり bit の列と比べられないので、`unsafeProjectSql "1"` を使う。
  `update` / `delete` は対象テーブルに別名を付けた SQL（`UPDATE app.users T0 SET ...`、`DELETE FROM app.users T0 WHERE ...`）を作り、
  SQL Server はこれを受け付けない（設定でも外せない）。`Write` の `tsqlUpdate` / `tsqlDelete` で、別名を FROM 句で宣言する
  T-SQL の形（`UPDATE T0 SET ... FROM app.users T0 WHERE ...`、`DELETE T0 FROM app.users T0 WHERE ...`）に直している。
  INSERT は生成された id を返さず、`?` 付きの文は `sp_executesql` で実行されるので `SCOPE_IDENTITY()` も使えない。作った行は一意の列（ログイン名、スラッグ）で読み直す。
  プレースホルダーのレコードは SQL に現れる順に値を並べる（フィールドの順と SQL の順を合わせる）。
- **persistent**: 既存のテーブルの `IDENTITY` の int の主キーは `Id Int sql=..._id`（キーは `DbUserKey` など。`toSqlKey` は使えない）。
  LIKE は `BackendSpecificFilter " LIKE "`（前後の空白が要る）。
  条件のない `count`（`SELECT COUNT(*)`）は、列の DENY があるテーブル（users）では拒否されるので、常に真の条件を付ける。
  結合や集計はクエリで書けないので、キーの一覧でまとめて読む（`getMany`, `<-.`）か `rawSql`。
  `insert` で `IDENTITY` の id を受け取るには `Id` の行に `default=IDENTITY` が要る（`OUTPUT INSERTED` で返る）。
- **直接書き込みの「最後の admin」**: admin を降格・無効化・削除するときは、先にアクティブな admin の行を値を変えずに更新して（`SET role = role`）
  排他ロックを取ってから数える。行の版を読むだけ（READ_COMMITTED_SNAPSHOT）では、2 人を同時に降格したときに admin がいなくなりうる。
  HRR も persistent もロックのヒント（UPDLOCK）を書けないための方法で、ストアドの UPDLOCK / HOLDLOCK とも互いに待ち合う。

## API

リクエストとレスポンスの本文は JSON。キーは snake_case。

### 公開側

| メソッド | パス | 内容 |
|---|---|---|
| GET | `/api/posts?category=&page=&per_page=` | 公開中の記事の一覧（公開日時の新しい順。`per_page` 既定 10） |
| GET | `/api/posts/:slug` | 公開中の記事 |
| GET | `/api/categories` | カテゴリ一覧（`post_count`, `published_post_count` 付き） |
| GET | `/api/health` | DB に接続できれば `{"status":"ok","backend":"<バックエンド>"}` |

### 認証

| メソッド | パス | 内容 |
|---|---|---|
| POST | `/api/auth/login` | `{"login","password"}`。`login` はログイン名またはメールアドレス。成功するとセッションクッキーを設定し、ユーザーを返す |
| POST | `/api/auth/logout` | ログアウト |
| GET | `/api/auth/me` | ログイン中のユーザー |
| PUT | `/api/auth/password` | `{"current_password","new_password"}`。ほかの端末のセッションは無効になる |

### 管理画面（ログインが必要）

| メソッド | パス | 権限 | 内容 |
|---|---|---|---|
| GET | `/api/admin/posts?status=&author_id=&category_id=&search=&page=&per_page=` | 全員 | 記事の一覧（状態を問わない。更新日時の新しい順） |
| GET | `/api/admin/posts/:id` | 全員 | 記事 |
| POST | `/api/admin/posts` | 全員 | 記事の作成（著者は自分） |
| PUT | `/api/admin/posts/:id` | 著者 / editor / admin | 記事の更新 |
| DELETE | `/api/admin/posts/:id` | 著者 / editor / admin | 記事の削除 |
| GET | `/api/admin/categories` | 全員 | カテゴリ一覧 |
| POST / PUT / DELETE | `/api/admin/categories[/:id]` | editor / admin | カテゴリの作成・更新・削除 |
| GET | `/api/admin/users?page=&per_page=` | admin | ユーザー一覧 |
| GET | `/api/admin/users/:id` | admin | ユーザー |
| POST | `/api/admin/users` | admin | ユーザーの作成（`role` の既定は author） |
| PUT | `/api/admin/users/:id` | admin | ユーザーの更新（`email`, `display_name`, `role`, `is_active`） |
| PUT | `/api/admin/users/:id/password` | admin | パスワードの再設定 |
| DELETE | `/api/admin/users/:id?reassign_to=` | admin | ユーザーの削除（記事があれば引き継ぎ先が必要） |

記事の本文 (`POST` / `PUT /api/admin/posts`):

```json
{
  "title": "タイトル",
  "slug": "my-post",
  "excerpt": "抜粋（省略可）",
  "content": "<p>本文（省略可）</p>",
  "status": "draft | published | private（省略時 draft）",
  "published_at": "2026-12-06T09:00:00Z（省略可。未来なら予約投稿）",
  "category_ids": [1, 2]
}
```

`category_ids` を省略すると、作成時は「未分類」、更新時は変更しない。`[]` なら「未分類」に戻す。

一覧の応答:

```json
{ "items": [ ... ], "total": 42, "page": 1, "per_page": 10 }
```

### エラー

```json
{ "error": "conflict", "message": "slug already exists." }
```

| HTTP | `error` | 主な原因 |
|---|---|---|
| 400 | `bad_request` | 入力値が不正（ストアドの 50001、JSON の形式、パラメータ） |
| 401 | `unauthorized` | 未ログイン、ログイン失敗 |
| 403 | `forbidden` | 権限がない（ストアドの 50004）、別オリジンからの書き込み |
| 404 | `not_found` | 対象がない（ストアドの 50003） |
| 409 | `conflict` | 重複（50002、ユニーク制約違反 2627 / 2601）、状態の競合（50005） |
| 500 | `internal_error` | 想定外のエラー（詳細は標準エラーに出力） |

## セキュリティ

- パスワードは bcrypt（cost 12）。新しいパスワードは 8 文字以上。
- 存在しないユーザーでのログインにも同じだけ時間をかけ、ユーザーの有無を推測されにくくしている。
- セッショントークンは 32 バイトの乱数。DB にはその SHA-256 だけを保存する。
- クッキーは `HttpOnly`、`SameSite=Lax`、（既定で）`Secure`。
- 状態を変えるリクエストは、`Origin` ヘッダーがあれば `Host` と一致することを要求する（CSRF 対策）。
- 記事の編集権限は書き込み側（ストアド、または直接書き込むバックエンドの `WpLike.Rules.canEditPost`）でも検査している。

## テスト

### スモークテスト

起動中のサーバーに、API の一通りのシナリオを curl で流す。`../sql/setup.sh` で作り直した直後の DB に対して実行する（データを追加・変更する）。

```bash
BASE_URL=http://localhost:3000 test/smoke.sh
```

### 全バックエンド

バックエンドごとに、ビルド → DB の作り直し（`../sql/setup.sh`）→ 起動 → スモークテスト → E2E テスト（`../client/tests/e2e.test.mjs`。Playwright が要る）を順に行う。
続けて業務ルールのテスト（`test/rules.sh`）を流し、出力を `test/rules.expected` と比べる。
`../sql/setup.sh` と同じ環境変数（`SQLCMDPASSWORD`、`APP_PASSWORD`、`WRITER_PASSWORD`、必要なら `SQLCMD_CONTAINER` など）を渡す。

```bash
SQLCMD_CONTAINER=mssql SQLCMDPASSWORD='...' APP_PASSWORD='...' WRITER_PASSWORD='...' test/all-backends.sh          # すべて
SQLCMD_CONTAINER=mssql SQLCMDPASSWORD='...' APP_PASSWORD='...' WRITER_PASSWORD='...' test/all-backends.sh hrr      # 指定したものだけ
```

`E2E=0` で E2E を省く。ログは `LOG_DIR`（既定は一時ディレクトリ）に残る。

### 業務ルール

`test/rules.sh` は、ストアドが持っていた業務ルール（重複、最後の admin、記事のあるユーザーの削除と引き継ぎ、
既定カテゴリの保護、記事の編集権限、公開日時の決め方、無効化・パスワード再設定でのセッションの削除など）を API で試し、
結果（ステータス、エラー、選んだ項目）を 1 行ずつ出力する。`test/rules.expected` はストアドで書き込む `mssql-simple` の出力で、
直接書き込む `hrr` / `persistent` がこれと一致することで、ストアドと同じ動きになっていることを確かめる。

```bash
BASE_URL=http://localhost:3000 test/rules.sh | diff test/rules.expected -
```
