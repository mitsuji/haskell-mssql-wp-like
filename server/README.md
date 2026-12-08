# server — Haskell サーバー (Scotty + mssql-simple)

ブログの JSON API と、クライアント (Vue) の静的ファイルを配信する。

- Web フレームワーク: [Scotty](https://hackage.haskell.org/package/scotty)
- DB 接続: [mssql-simple](https://hackage.haskell.org/package/mssql-simple)（純 Haskell の TDS 実装。TLS で暗号化）
- DB へのアクセスはすべてストアドプロシージャ経由（`../sql/05_create_procedures.sql`）。
  接続ユーザーの既定スキーマが `app` なので、ストアド名に `app.` は付けない。

## ビルドと起動

GHC 9.4 以降と cabal が必要（GHC 9.4.7 で動作確認）。

```bash
cd server
cabal build
WP_LIKE_DB_PASSWORD='...' \
WP_LIKE_DB_TRUST_SERVER_CERTIFICATE=true \
WP_LIKE_COOKIE_SECURE=false \
cabal run wp-like-server
```

### 設定（環境変数）

| 変数 | 既定値 | 内容 |
|---|---|---|
| `WP_LIKE_PORT` | `3000` | HTTP のポート |
| `WP_LIKE_DB_HOST` / `WP_LIKE_DB_PORT` | `localhost` / `1433` | SQL Server |
| `WP_LIKE_DB_NAME` | `wp_like` | データベース名 |
| `WP_LIKE_DB_USER` | `wp_like_web` | 接続ユーザー（`../sql` の `APP_LOGIN`） |
| `WP_LIKE_DB_PASSWORD` | （必須） | 接続ユーザーのパスワード（`../sql` の `APP_PASSWORD`） |
| `WP_LIKE_DB_TRUST_SERVER_CERTIFICATE` | `false` | サーバー証明書を検証しない。自己署名証明書の開発用サーバー（Docker など）だけ `true` |
| `WP_LIKE_DB_POOL_SIZE` | `10` | 接続プールの最大数 |
| `WP_LIKE_STATIC_DIR` | `../client` | クライアントの配置場所。なければ静的ファイルは配信しない |
| `WP_LIKE_COOKIE_SECURE` | `true` | セッションクッキーに Secure を付ける。HTTPS で配信しない開発環境だけ `false` |
| `WP_LIKE_SESSION_TTL_MINUTES` | `20160` | セッションの有効期間（分。既定は 14 日） |

## モジュール

| モジュール | 内容 |
|---|---|
| `WpLike.Config` | 環境変数から設定を読む |
| `WpLike.Db` | 接続プール（resource-pool）とストアドの呼び出し |
| `WpLike.Model` | ストアドの結果の行（`FromRow`。列の順序で受け取る）と、API の JSON。varchar の列（role, status, slug, password_hash）は mssql-simple では `ByteString` でしか受け取れないので、ASCII として `Text` に直す |
| `WpLike.Repo` | ストアドプロシージャの呼び出し（1 ストアド 1 関数） |
| `WpLike.Auth` | パスワード（bcrypt）とセッショントークン |
| `WpLike.Error` | API のエラーと、ストアドのエラー番号から HTTP ステータスへの変換 |
| `WpLike.Api` | ルーティング、認証、ミドルウェア |

## API

リクエストとレスポンスの本文は JSON。キーは snake_case。

### 公開側

| メソッド | パス | 内容 |
|---|---|---|
| GET | `/api/posts?category=&page=&per_page=` | 公開中の記事の一覧（公開日時の新しい順。`per_page` 既定 10） |
| GET | `/api/posts/:slug` | 公開中の記事 |
| GET | `/api/categories` | カテゴリ一覧（`post_count`, `published_post_count` 付き） |
| GET | `/api/health` | DB に接続できれば `{"status":"ok"}` |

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
- 記事の編集権限はストアド（DB 側）でも検査している。

## スモークテスト

起動中のサーバーに、API の一通りのシナリオを curl で流す。`../sql/setup.sh` で作り直した直後の DB に対して実行する（データを追加・変更する）。

```bash
BASE_URL=http://localhost:3000 test/smoke.sh
```

## 業務ルールのテスト

`test/rules.sh` は、ストアドが持っている業務ルール（重複、最後の admin、記事のあるユーザーの削除と引き継ぎ、
既定カテゴリの保護、記事の編集権限、公開日時の決め方、無効化・パスワード再設定でのセッションの削除など）を API で試し、
結果（ステータス、エラー、選んだ項目）を 1 行ずつ出力する。`test/rules.expected` はその出力で、
書き込みの実装を変えても同じ動きになっていることを確かめるのに使う。スモークテストと同じく、作り直した直後の DB に対して実行する（curl と jq が要る）。

```bash
BASE_URL=http://localhost:3000 test/rules.sh | diff test/rules.expected -
```
