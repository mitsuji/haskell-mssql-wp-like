# haskell-mssql-wp-like — Haskell + SQL Server の Web アプリのサンプル

WordPress のような小さなブログ（公開側と管理画面）を、Haskell と SQL Server で作ったサンプル。
DB へのアクセスを 4 つのライブラリで書き分けていて、起動するときに選べる。

| ディレクトリ | 内容 |
|---|---|
| [`sql/`](sql/README.md) | SQL Server のスキーマ（スキーマ `app`）、ストアドプロシージャ、tSQLt の単体テスト。RCSI とスナップショット分離を有効にしている |
| [`server/`](server/README.md) | Haskell（Scotty）の API サーバー。DB アクセスは mssql-simple / HDBC-mssql / HRR / persistent-mssql から選ぶ |
| [`client/`](client/README.md) | Vue 3 + vue-router のクライアント（importmap、ビルドなし）。サーバーが静的ファイルとして配信する |

## 動かす

```bash
# 1. SQL Server（例: Docker）
docker run -d --name mssql -e ACCEPT_EULA=Y -e 'MSSQL_SA_PASSWORD=...' -p 1433:1433 \
  mcr.microsoft.com/mssql/server:2022-latest

# 2. データベースを作る（ホストに sqlcmd がなければコンテナの中のものを使う）
cd sql
SQLCMD_CONTAINER=mssql SQLCMDPASSWORD='<sa のパスワード>' APP_PASSWORD='<Web 用のパスワード>' \
  WRITER_PASSWORD='<直接書き込み用のパスワード>' ./setup.sh

# 3. サーバーを起動する（バックエンドを選ぶ）
cd ../server
WP_LIKE_DB_PASSWORD='<Web 用のパスワード>' ./run.sh hdbc     # mssql-simple | hdbc（書き込みはストアド）
WP_LIKE_DB_PASSWORD='<直接書き込み用のパスワード>' ./run.sh hrr   # hrr | persistent（ライブラリで直接書き込む）
```

`http://localhost:3000/` が公開側、`http://localhost:3000/admin` が管理画面（初期ユーザー admin / admin。運用前に必ず変更する: `sql/README.md`）。

## テスト

- DB: `sql/tests/run_tests.sh`（tSQLt）
- サーバー: `server/test/smoke.sh`（起動中のサーバーに API のシナリオを流す）
- クライアント: `client/tests/unit.test.mjs`、`client/tests/e2e.test.mjs`（Playwright）
- 全バックエンド: `server/test/all-backends.sh`（バックエンドごとに DB を作り直し、スモークテスト、E2E テスト、業務ルールのテスト（ストアドの結果との比較）を流す）
