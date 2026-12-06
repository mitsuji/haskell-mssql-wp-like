# sql — データベース (Microsoft SQL Server)

WordPress 代替ブログの DB 定義。最小限のユーザー管理と記事管理から始める。

## ファイル構成

| ファイル | 内容 | 再実行 |
|---|---|---|
| `01_create_users.sql` | DB（スナップショット設定を含む）・ログイン・ユーザー・ロール・スキーマ `app` の作成 | 冪等 |
| `02_create_tables.sql` | テーブル作成（既存テーブルは DROP して作り直す）と Web 用ロールの参照制限 | **データが消える** |
| `03_insert_data.sql` | 初期データ（admin ユーザー、カテゴリ「未分類」、サンプル記事） | 02 の直後のみ |
| `04_create_functions.sql` | 関数（インライン TVF） | 冪等 (`CREATE OR ALTER`) |
| `05_create_procedures.sql` | ストアドプロシージャ | 冪等 (`CREATE OR ALTER`) |
| `setup.sh` | 上記を sqlcmd で順に実行 | |

## ユーザーとスキーマ

| 名前 | 種類 | 役割 |
|---|---|---|
| `app_owner` | **ログインなしユーザー** (`WITHOUT LOGIN`) | スキーマ `app` の所有者。既定スキーマ `app`。02〜05 は `EXECUTE AS USER = 'app_owner'` で実行するので、ソースに `app.` を書かずに済む。 |
| `app_reader` | **ログインなしユーザー** (`WITHOUT LOGIN`) | 既定スキーマ `app`。スキーマ `app` の **SELECT と EXECUTE のみ**（追加・更新・削除・DDL は不可）。単体テストでテスト対象のストアドを呼ぶときに使う（下記「単体テスト」）。`app_owner` はこのユーザーへの IMPERSONATE 権限を持つ。 |
| `app_web_role` | データベースロール | Web アプリ用。スキーマ `app` の **SELECT と EXECUTE**。テーブルへの追加・更新・削除の権限は持たず、書き込みはストアド経由（所有権の連鎖）でのみ行う。`users.password_hash` 列と `sessions` テーブルは直接読めない（`user_get_auth` / `session_get_user` 経由で読む）。 |
| `$(APP_LOGIN)`（既定 `wp_like_web`） | ログイン + ユーザー | Haskell サーバ (mssql-simple) の接続用。既定スキーマ `app`、`app_web_role` のメンバー。`app.` なしで `EXEC post_create ...` や `SELECT * FROM fn_post_rows() WHERE ...` と書ける。 |

Web アプリの方針:

- **追加・更新・削除はストアド経由**（`EXEC user_create ...` など）。テーブルへの直接の書き込みは権限で禁止している。
- **読み取りはストアドでも直接 SELECT でもよい**。行の形をそろえたいときは `fn_user_rows()` / `fn_post_rows()` を SELECT する。

> `password_hash` 列の DENY は列単位なので、`SELECT * FROM users` も拒否される。Web アプリから users を直接読むときは列を明示するか `fn_user_rows()` を使う。
> テーブルを作り直すと DENY も消えるため、DENY は `02_create_tables.sql` でテーブル作成の直後に付けている。

## 分離レベル（READ_COMMITTED_SNAPSHOT / ALLOW_SNAPSHOT_ISOLATION）

`01_create_users.sql` で両方を ON にしている。

- **READ_COMMITTED_SNAPSHOT ON** — 既定の READ COMMITTED のまま、読み取りは共有ロックを取らず直前にコミットされた版を読む。
  - 読み取りと書き込みが互いに待たない（書き込み中の行を SELECT してもすぐ返る）。
  - `NOLOCK` などのヒントや、読み取りのためのリトライ処理は不要。
  - Web アプリの直接 SELECT が、管理画面の更新処理をブロックすることもない。
- **ALLOW_SNAPSHOT_ISOLATION ON** — 複数の SELECT を同じ時点のデータで読みたいとき、Haskell 側で次のように書ける。

  ```sql
  SET TRANSACTION ISOLATION LEVEL SNAPSHOT;
  BEGIN TRAN;  -- 例: 記事一覧とカテゴリ一覧を同じ時点で読む
  EXEC post_list_published ...;
  EXEC category_list;
  COMMIT;
  ```

ロックヒントが残っている箇所:

- `user_update` と `user_delete` の「最後の有効な admin」の判定だけは、`UPDLOCK, HOLDLOCK` を付けて読み、プロシージャ内で `SET TRANSACTION ISOLATION LEVEL READ COMMITTED` にしている。
- 理由: これは複数の行をまたぐ不変条件で、版を読むだけ（スナップショット）では守れない。2 人の admin を同時に降格すると、互いに「もう一人の admin がいる」と見えてしまう（write skew）。
- 呼び出し側が SNAPSHOT で呼んでも、片方が 50005 で止まることを確認済み。

一意性（ログイン名・スラッグなど）は、事前チェック（50002）とユニーク制約の二段構えのまま。同時に同じ値を登録するとまれに事前チェックをすり抜け、制約違反（2627）になる。Haskell 側では 2627 / 2601 も 50002 と同じく「重複」として扱う。

## 単体テスト（tSQLt）の方針

テストは `app_owner` として実行し、テスト対象のストアドを呼ぶ直前だけ `app_reader` に切り替える。

```sql
-- 実行（dbo / sysadmin のセッションから）
EXECUTE AS USER = 'app_owner';
EXEC tSQLt.RunAll;
REVERT;
```

```sql
CREATE PROCEDURE test_posts.[test post_create は未分類を既定にする]
AS
BEGIN
    -- 準備は app_owner のまま（FakeTable や INSERT ができる）
    EXEC tSQLt.FakeTable 'app.posts', @Identity = 1;
    ...

    -- テスト対象の呼び出しだけ、読み取りと実行しかできないユーザーで行う
    EXECUTE AS USER = 'app_reader';
    EXEC post_create @actor_user_id = 1, @title = N't', @slug = 't';
    REVERT;

    -- 検証は app_owner に戻ってから
    ...
END;
```

SQL Server 2022 で確認済みの挙動:

- テストクラスのスキーマ（例 `test_posts`）にあるプロシージャでも、`app_owner` として実行すれば、非修飾の `post_create` は既定スキーマの `app.post_create` に解決される。つまりテストコードにも `app.` は不要。
  - その代わり、dbo のまま実行すると解決できない。必ず `app_owner` で実行する。
  - テストクラスのスキーマに同じ名前のオブジェクトがあると、そちらが優先される。
- `app_owner` → `app_reader` の切り替えには IMPERSONATE が要るので、`01_create_users.sql` で付与している。
- `EXECUTE AS` はプロシージャを抜けると自動的に元に戻る。テスト対象がエラーを投げて `REVERT` に届かなくても、tSQLt の後処理は `app_owner` に戻ってから走る。
- `app_reader` は書き込めないので、データの準備（FakeTable や INSERT）は切り替える前に済ませておく。

tSQLt を導入するときに `app_owner` に追加で付与する権限（tSQLt のソースから見込んだもの。導入時に実際に動かして確定させる）:

- tSQLt スキーマのオブジェクトの実行と、結果テーブルへの書き込み（`EXECUTE`、`SELECT/INSERT/UPDATE/DELETE ON SCHEMA::tSQLt`。`TRUNCATE` を使う箇所があるので `ALTER` も）
- `tSQLt.NewTestClass` がスキーマを作るための `CREATE SCHEMA`
- `FakeTable` / `SpyProcedure` が行うスキーマ app 内のテーブル名変更・作成は、`app_owner` がスキーマ所有者なので追加の権限は不要
- tSQLt が参照する `sys.dm_exec_sessions`（自セッション）と `DBCC INPUTBUFFER(@@SPID)` は、`app_owner` に切り替えた状態でも動くことを確認済み

## 実行方法

```bash
export SQLCMDSERVER=localhost SQLCMDUSER=sa SQLCMDPASSWORD='...'   # sysadmin
export APP_PASSWORD='...'                                           # アプリ用ログインのパスワード
./setup.sh             # すべて（データは消える）
./setup.sh routines    # 関数・ストアドだけ更新（データは残る）
```

その他の環境変数: `DB_NAME`（既定 `wp_like`）、`APP_LOGIN`（既定 `wp_like_web`）、
`ADMIN_PASSWORD_HASH`（既定はパスワード `admin` の bcrypt ハッシュ。**運用前に必ず変更**）。
ODBC 版 sqlcmd（mssql-tools18）で自己署名証明書のサーバに接続するときは `SQLCMD_OPTS=-C`。

Docker で試す場合:

```bash
docker run -d --name mssql -e ACCEPT_EULA=Y -e 'MSSQL_SA_PASSWORD=Sa_Passw0rd!' \
  -p 1433:1433 -v "$PWD":/sql:ro mcr.microsoft.com/mssql/server:2022-latest
docker exec -e SQLCMDPASSWORD='Sa_Passw0rd!' -e APP_PASSWORD='Web_Passw0rd!' \
  -e SQLCMD=/opt/mssql-tools18/bin/sqlcmd -e SQLCMD_OPTS=-C mssql bash /sql/setup.sh
```

SQL Server 2017 以降（`TRIM`、`CREATE OR ALTER`、`OPENJSON` を使用）。SQL Server 2022 で動作確認済み。

## テーブル

```
users ─┬─< sessions
       └─< posts >─< post_categories >─ categories
```

- **users** — `role` は `admin`（全権）/ `editor`（全記事の編集・カテゴリ管理）/ `author`（自分の記事のみ）。`password_hash` は bcrypt などの PHC 文字列（ハッシュ化は Haskell 側）。
- **sessions** — `session_id` はクッキーのランダムトークンの **SHA-256 (binary(32))**。トークンそのものは保存しない。
- **posts** — `status` は `draft` / `published` / `private`。`published` かつ `published_at <= 現在` のものが公開側に表示される（未来日時の場合は予約投稿になる）。`slug` は `[a-z0-9-]`。
- **categories** / **post_categories** — 階層のないカテゴリ。記事にカテゴリを指定しなければ「未分類」(`uncategorized`) になる。

日時はすべて UTC の `datetime2(3)`。

## Haskell (mssql-simple) との対応

列の型は mssql-simple（ms-tds）が扱える型だけを使っている。

| SQL Server | Haskell |
|---|---|
| `int` | `Int` |
| `bit` | `Bool` |
| `nvarchar(n)` / `nvarchar(max)` / `varchar(n)` | `Text` |
| `datetime2(3)` | `UTCTime` |
| `binary(32)` | `ByteString` |
| NULL を許す列 | `Maybe a` |

- 結果は 0 個または 1 個の結果セットで返す（出力パラメータ・戻り値は使わない）。
- 行の形は `fn_user_rows` / `fn_post_rows` に一か所で定義している。FromRow は列の順序で受け取るので、列を変えるときはここと Haskell のレコードを合わせる。
- 一覧系は最後の列に `total_count`（ページングなしの総件数）が付く。
- `categories_json` は `[{"category_id":1,"name":"未分類","slug":"uncategorized"}]` 形式の JSON 文字列（aeson でデコードする）。
- ストアドの引数 `@category_ids` は JSON 配列文字列 `'[1,2]'`。

## ストアドプロシージャ

| 名前 | 引数 | 戻り値 |
|---|---|---|
| `user_create` | login_name, email, display_name, password_hash, role | user 行 |
| `user_update` | user_id, email, display_name, role, is_active | user 行 |
| `user_set_password` | user_id, password_hash | なし（そのユーザーの全セッションを削除） |
| `user_get` | user_id | user 行 |
| `user_get_auth` | login（ログイン名またはメール） | user 行 + password_hash |
| `user_list` | offset, limit | user 行 + total_count |
| `user_delete` | user_id, reassign_to_user_id | なし（記事があれば引き継ぎ先が必須） |
| `session_create` | session_id, user_id, ttl_minutes（既定 14 日） | expires_at |
| `session_get_user` | session_id | user 行 + expires_at（無効なら 0 行） |
| `session_delete` | session_id | なし |
| `session_purge_expired` | — | なし |
| `category_list` | — | category 行 + post_count, published_post_count |
| `category_create` | name, slug, description | category 行 |
| `category_update` | category_id, name, slug, description | category 行 |
| `category_delete` | category_id | なし |
| `post_create` | actor_user_id, title, slug, excerpt, content, status, published_at, category_ids | post 行 |
| `post_update` | actor_user_id, post_id, title, slug, excerpt, content, status, published_at, category_ids（NULL なら変更しない） | post 行 |
| `post_delete` | actor_user_id, post_id | なし |
| `post_get` | post_id | post 行（状態を問わない。管理画面用） |
| `post_get_published` | slug | post 行（公開中のみ） |
| `post_list` | status, author_id, category_id, search, offset, limit | post 行 + total_count（管理画面用） |
| `post_list_published` | category_slug, offset, limit | post 行 + total_count（公開側） |

### 権限の検査

- 記事の編集・削除は DB 側でも検査する（`fn_can_edit_post`。admin / editor は全記事、author は自分の記事のみ）。
- ユーザー管理（admin のみ）やカテゴリ管理（admin / editor）の権限はアプリ側で検査する。
- 最後の有効な admin は、降格・無効化・削除できない。

### エラー番号

業務エラーは `THROW` で返す。Haskell 側はエラー番号で判別する。

| 番号 | 意味 |
|---|---|
| 50001 | 入力値が不正 |
| 50002 | 重複（ログイン名・メール・スラッグ・カテゴリ名） |
| 50003 | 対象が存在しない |
| 50004 | 権限がない |
| 50005 | 状態の競合（最後の admin、記事を持つユーザーの削除 など） |
