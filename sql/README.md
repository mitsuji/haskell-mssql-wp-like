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
| `sqlcmd.sh` | sqlcmd の呼び出し（接続の環境変数、Docker のコンテナ内の sqlcmd の利用）。各スクリプトが読み込む | |
| `tests/` | tSQLt の単体テスト（下記「単体テスト」） | |

## ユーザーとスキーマ

| 名前 | 種類 | 役割 |
|---|---|---|
| `app_owner` | **ログインなしユーザー** (`WITHOUT LOGIN`) | スキーマ `app` の所有者。既定スキーマ `app`。02〜05 は `EXECUTE AS USER = 'app_owner'` で実行するので、ソースに `app.` を書かずに済む。 |
| `app_reader` | **ログインなしユーザー** (`WITHOUT LOGIN`) | 既定スキーマ `app`。スキーマ `app` の **SELECT と EXECUTE のみ**（追加・更新・削除・DDL は不可）。単体テストでテスト対象のストアドを呼ぶときに使う（下記「単体テスト」）。`app_owner` はこのユーザーへの IMPERSONATE 権限を持つ。 |
| `app_web_role` | データベースロール | Web アプリ用。スキーマ `app` の **SELECT と EXECUTE**。テーブルへの追加・更新・削除の権限は持たず、書き込みはストアド経由（所有権の連鎖）でのみ行う。`users.password_hash` 列と `sessions` テーブルは直接読めない（`user_get_auth` / `session_get_user` 経由で読む）。 |
| `app_writer_role` | データベースロール | テーブルへ直接書き込む Web アプリ用（`../server` の `hrr` / `persistent`）。`app_web_role` のメンバーなので、その権限と DENY をそのまま持ち、さらに `users` / `categories` / `posts` / `post_categories` の **INSERT / UPDATE / DELETE** を持つ。`sessions` には書き込めない（ストアド経由）。 |
| `$(APP_LOGIN)`（既定 `wp_like_web`） | ログイン + ユーザー | Haskell サーバ（`../server` の `mssql-simple` / `hdbc`）の接続用。既定スキーマ `app`、`app_web_role` のメンバー。`app.` なしで `EXEC post_create ...` や `SELECT * FROM fn_post_rows() WHERE ...` と書ける。 |
| `$(WRITER_LOGIN)`（既定 `wp_like_writer`） | ログイン + ユーザー | テーブルへ直接書き込むバックエンド（`hrr` / `persistent`）の接続用。既定スキーマ `app`、`app_writer_role` のメンバー。`WRITER_PASSWORD` を指定したときだけ作る。 |

Web アプリの方針:

- **追加・更新・削除はストアド経由**（`EXEC user_create ...` など）。`app_web_role` ではテーブルへの直接の書き込みは権限で禁止している。
- ただし、ORM などライブラリで書き込む例として、`app_writer_role` には `sessions` 以外のテーブルへの直接の書き込みを許している。その場合、ストアドが行う入力チェックや業務ルールはアプリ側（`../server/core` の `WpLike.Rules`）で行う。
- **パスワードハッシュの照合とセッションはどちらのロールもストアド経由**（`user_get_auth`、`session_*`）。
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
- テーブルへ直接書き込むバックエンド（`app_writer_role`）は、ロックのヒントを書けないライブラリのため、判定の前にアクティブな admin の行を値を変えずに UPDATE して（`SET role = role`）排他ロックを取る。ストアドの `UPDLOCK, HOLDLOCK` とも互いに待ち合う。

一意性（ログイン名・スラッグなど）は、事前チェック（50002）とユニーク制約の二段構えのまま。同時に同じ値を登録するとまれに事前チェックをすり抜け、制約違反（2627）になる。Haskell 側では 2627 / 2601 も 50002 と同じく「重複」として扱う。

## 単体テスト（tSQLt）

`tests/` にストアドと関数の単体テストがある。テスト用の DB にだけ tSQLt を入れて実行する。

```bash
export SQLCMDSERVER=localhost SQLCMDUSER=sa SQLCMDPASSWORD='...'
./setup.sh                    # DB 構築
tests/install_tsqlt.sh        # tSQLt 導入（tsqlt.org から取得。初回のみ）
tests/run_tests.sh            # テストを読み込んで全件実行（失敗があれば終了コード 1）
tests/run_tests.sh test_posts # テストクラスを指定して実行
```

| ファイル | 内容 |
|---|---|
| `install_tsqlt.sh` | tSQLt の導入。公式の `PrepareServer.sql`（CLR の有効化と署名用の鍵。サーバー単位）と `tSQLt.class.sql` を流し、`00_grant_tsqlt.sql` で `app_owner` に権限を付ける |
| `run_tests.sh` | `01_test_util.sql` と `NN_test_*.sql` を読み込み、`app_owner` として `tSQLt.RunAll` を実行 |
| `01_test_util.sql` | 共通部品（スキーマ `test_util`）。結果セットを受け取るテーブル型、FakeTable とテストデータ投入のヘルパー |
| `10_test_functions.sql` | `fn_is_valid_slug` / `fn_can_edit_post` / `fn_user_rows` / `fn_post_rows` |
| `20_test_users.sql` | `user_*` と、呼び出し側のトランザクションの扱い |
| `30_test_sessions.sql` | `session_*` |
| `40_test_categories.sql` | `category_*` |
| `50_test_posts.sql` | `post_*` |
| `60_test_security.sql` | `app_reader`、`app_web_role`、`app_writer_role` の権限 |

### 書き方

テストは `app_owner` として実行し、テスト対象を呼ぶところだけ `app_reader` に切り替える。

```sql
CREATE PROCEDURE test_posts.[test post_create links the given categories once each]
AS
BEGIN
    -- 準備は app_owner のまま（SetUp で test_util.fake_tables 済み）
    DECLARE @author int = ...;
    DECLARE @actual test_util.post_row;          -- 結果セットの型

    EXECUTE AS USER = N'app_reader';             -- テスト対象の呼び出しだけ切り替える
    INSERT INTO @actual EXEC app.post_create @author, N'記事', 'post', @category_ids = N'[2,3,2]';
    REVERT;

    -- 検証は app_owner に戻ってから
    SELECT ... INTO #actual FROM app.post_categories ...;
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
```

エラーを期待するテストでは、`ExpectException` を切り替える前に呼んでおく。`REVERT` に届かなくても、`EXECUTE AS` はテストのプロシージャを抜けると自動で元に戻る。

```sql
EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50004;
EXECUTE AS USER = N'app_reader';
EXEC app.post_update @other, @post, N'乗っ取り', 'post';
```

### 注意点（SQL Server 2022 + tSQLt 1.0.8083 で確認したこと）

- **テストコードでは `app.` を付ける。** プロシージャの中の非修飾名は、`EXEC proc` と動的 SQL なら呼び出しユーザーの既定スキーマ（app）で解決されるが、テーブルや関数の参照（`FROM users`、`FROM fn_user_rows()`）はそのプロシージャのスキーマと dbo しか探さない。テストは app とは別のスキーマ（テストクラス）にあるので、`app.users` のように書く。
- **テスト名は ASCII で書く。** tSQLt 1.0.8083 は非 ASCII のテスト名を扱えない。日本語の説明はコメントに書く。
- **結果セットの型（`test_util.*_row`）は、Haskell 側と結ぶ「行の形」の契約でもある。** ストアドの列がずれると `INSERT ... EXEC` で失敗する。列を変えたら型も直す。
- **FakeTable は IDENTITY と DEFAULT を残して使う**（`test_util.fake_tables`）。UNIQUE / CHECK / FK は外れるので、カスケード削除を確認するテストだけ `tSQLt.ApplyConstraint` で FK を戻す。
- **期待値の表は `SELECT TOP (0) * INTO` で作らない。** IDENTITY 列（`user_id`、`seq` など）を含むと、IDENTITY 属性までコピーされて INSERT できない。`CREATE TABLE` で作る。
- **コミット不能になったトランザクションの中では、`EXECUTE AS` / `REVERT` 自体がエラー (3930) になる。** ストアドのエラーを TRY/CATCH で受けたあとに `REVERT` するテストは書けない。そうしたテスト（呼び出し側のトランザクションの扱いの確認）は `app_owner` のまま呼ぶ。
- **カタログビューの文字列列を `#actual` に入れるときは、`COLLATE DATABASE_DEFAULT` を付ける。** 照合順序が DB と異なるため。

## 実行方法

```bash
export SQLCMDSERVER=localhost SQLCMDUSER=sa SQLCMDPASSWORD='...'   # sysadmin
export APP_PASSWORD='...'                                           # アプリ用ログインのパスワード
export WRITER_PASSWORD='...'                                        # 直接書き込み用ログインのパスワード（省略すると作らない）
./setup.sh             # すべて（データは消える）
./setup.sh routines    # 関数・ストアドだけ更新（データは残る）
```

その他の環境変数: `DB_NAME`（既定 `wp_like`）、`APP_LOGIN`（既定 `wp_like_web`）、`WRITER_LOGIN`（既定 `wp_like_writer`）、
`ADMIN_PASSWORD_HASH`（既定はパスワード `admin` の bcrypt ハッシュ。**運用前に必ず変更**）。
ODBC 版 sqlcmd（mssql-tools18）で自己署名証明書のサーバに接続するときは `SQLCMD_OPTS=-C`。
sqlcmd が PATH にないときは `SQLCMD` にパスを指定する。

### ホストに sqlcmd がないとき（Docker のコンテナ内の sqlcmd を使う）

`SQLCMD_CONTAINER` に SQL Server のコンテナ名を指定すると、`docker exec` でコンテナ内の sqlcmd
（`/opt/mssql-tools18/bin/sqlcmd`）を使う。SQL ファイルはホストで読んで標準入力で渡すので、
コンテナにファイルをマウントする必要はない。`tests/install_tsqlt.sh`・`tests/run_tests.sh` も同じ。

```bash
docker run -d --name mssql -e ACCEPT_EULA=Y -e 'MSSQL_SA_PASSWORD=Sa_Passw0rd!' \
  -p 1433:1433 mcr.microsoft.com/mssql/server:2022-latest

SQLCMD_CONTAINER=mssql SQLCMDPASSWORD='Sa_Passw0rd!' APP_PASSWORD='Web_Passw0rd!' WRITER_PASSWORD='Writer_Passw0rd!' ./setup.sh
```

- `SQLCMDSERVER` はコンテナの中から見た接続先になる（既定 `localhost` のままでよい）。
- `SQLCMD_OPTS` の既定は `-C`（自己署名証明書を信頼）。`SQLCMD` でコンテナ内のパスを変えられる
  （古いイメージなら `/opt/mssql-tools/bin/sqlcmd`）。podman などは `DOCKER=podman`。
- シェルのエイリアス（`alias sqlcmd='docker exec ...'`）はスクリプトの中では使われないので、この方法を使う。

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
以下はストアドの結果を mssql-simple で受け取るときの対応（`../server/mssql-simple`）。
ほかのバックエンド（HDBC-mssql, HRR, persistent-mssql）はテーブルを直接 SELECT し、varchar も `Text`（`String`）で読める（`../server/README.md`）。

| SQL Server | Haskell |
|---|---|
| `int` | `Int` |
| `bit` | `Bool` |
| `nvarchar(n)` / `nvarchar(max)` | `Text` |
| `varchar(n)` | `ByteString`（`Text` には変換できない。サーバーは ASCII として `Text` に直す） |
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
| `session_delete_user` | user_id | なし（そのユーザーのセッションをすべて削除。テーブルへ直接書き込むバックエンドが、無効化・パスワード再設定のときに使う） |
| `session_purge_expired` | — | なし |
| `category_list` | — | category 行 + post_count, published_post_count |
| `category_create` | name, slug, description | category 行 |
| `category_update` | category_id, name, slug, description | category 行（「未分類」のスラッグは変更できない: 50005） |
| `category_delete` | category_id | なし（「未分類」は削除できない: 50005） |
| `post_create` | actor_user_id, title, slug, excerpt, content, status, published_at, category_ids | post 行 |
| `post_update` | actor_user_id, post_id, title, slug, excerpt, content, status, published_at, category_ids（NULL なら変更しない） | post 行 |
| `post_delete` | actor_user_id, post_id | なし |
| `post_get` | post_id | post 行（状態を問わない。管理画面用） |
| `post_get_published` | slug | post 行（公開中のみ） |
| `post_list` | status, author_id, category_id, search, offset, limit | post 行 + total_count（管理画面用） |
| `post_list_published` | category_slug, offset, limit | post 行 + total_count（公開側） |

### トランザクション

- 書き込みを伴うストアドは、自分でトランザクションを張る。
- 呼び出し側がすでにトランザクションを開始している場合は、入れ子にせずセーブポイントを使い、外側のトランザクションは巻き戻さない（`@@TRANCOUNT` は呼び出し前後で変わらない）。
  - Haskell から複数のストアドを 1 つのトランザクションでまとめて呼べるようにするため。tSQLt のテストもこの前提で動いている。
- `XACT_ABORT ON` なので、エラー時は外側のトランザクションもコミット不能になる。その場合のロールバックは呼び出し側が行う。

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
| 50005 | 状態の競合（最後の admin、記事を持つユーザーの削除、「未分類」カテゴリの削除・スラッグ変更 など） |
