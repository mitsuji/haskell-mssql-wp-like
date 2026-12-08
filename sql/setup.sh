#!/usr/bin/env bash
#
# DB 構築スクリプト
#
#   使い方:
#     ./setup.sh            すべて実行（テーブルを作り直すのでデータは消える）
#     ./setup.sh users      01 ユーザー・スキーマ作成のみ
#     ./setup.sh tables     02 テーブル再作成 + 03 初期データ投入（データは消える）
#     ./setup.sh routines   04 関数 + 05 ストアドの再作成のみ（データは残る）
#
#   接続先・管理者資格情報（sysadmin 相当）と sqlcmd の場所は sqlcmd.sh を参照
#   （SQLCMDSERVER, SQLCMDUSER, SQLCMDPASSWORD, SQLCMD, SQLCMD_OPTS, SQLCMD_CONTAINER）。
#
#   作成するものは以下の環境変数で指定する:
#     DB_NAME              (既定: wp_like)
#     APP_LOGIN            (既定: wp_like_web)  Haskell サーバが接続するログイン
#     APP_PASSWORD         (users 実行時は必須)
#     WRITER_LOGIN         (既定: wp_like_writer)  テーブルへ直接書き込むバックエンド
#                          （../server の hrr / persistent）が接続するログイン
#     WRITER_PASSWORD      (省略可) 指定したときだけ WRITER_LOGIN を作る
#     ADMIN_PASSWORD_HASH  (既定: パスワード "admin" の bcrypt ハッシュ)
#
#   例: Docker のコンテナ "mssql" の中の sqlcmd を使う
#     SQLCMD_CONTAINER=mssql SQLCMDPASSWORD=... APP_PASSWORD=... ./setup.sh
#
set -euo pipefail

cd "$(dirname "$0")"

. ./sqlcmd.sh

DB_NAME="${DB_NAME:-wp_like}"
APP_LOGIN="${APP_LOGIN:-wp_like_web}"
APP_PASSWORD="${APP_PASSWORD:-}"
WRITER_LOGIN="${WRITER_LOGIN:-wp_like_writer}"
WRITER_PASSWORD="${WRITER_PASSWORD:-}"
# sqlcmd の変数は空にできないので、作るかどうかは WRITER_ENABLED で渡す
if [ -n "$WRITER_PASSWORD" ]; then WRITER_ENABLED=1; else WRITER_ENABLED=0; fi
# パスワード "admin"。運用前に必ず変更すること。
ADMIN_PASSWORD_HASH="${ADMIN_PASSWORD_HASH:-\$2b\$12\$VIlX/KP65hu5y242j36eP.3kmS5u8OWSod.RTd4PLOB8v/nPfJOaS}"

run() {
  echo "== $1"
  sqlcmd_exec -b -I -f 65001 -i "$1" \
    -v DB_NAME="$DB_NAME" \
       APP_LOGIN="$APP_LOGIN" \
       APP_PASSWORD="$APP_PASSWORD" \
       WRITER_ENABLED="$WRITER_ENABLED" \
       WRITER_LOGIN="$WRITER_LOGIN" \
       WRITER_PASSWORD="${WRITER_PASSWORD:-unused}" \
       ADMIN_PASSWORD_HASH="$ADMIN_PASSWORD_HASH"
}

do_users() {
  : "${APP_PASSWORD:?APP_PASSWORD を設定してください}"
  run 01_create_users.sql
}
do_tables()   { run 02_create_tables.sql; run 03_insert_data.sql; }
do_routines() { run 04_create_functions.sql; run 05_create_procedures.sql; }

case "${1:-all}" in
  all)      do_users; do_tables; do_routines ;;
  users)    do_users ;;
  tables)   do_tables ;;
  routines) do_routines ;;
  *) echo "usage: $0 [all|users|tables|routines]" >&2; exit 2 ;;
esac
