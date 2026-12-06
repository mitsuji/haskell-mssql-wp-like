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
#   接続先・管理者資格情報は sqlcmd 標準の環境変数で指定する（sysadmin 相当）:
#     SQLCMDSERVER    (既定: localhost)
#     SQLCMDUSER      (既定: sa)
#     SQLCMDPASSWORD  (必須)
#
#   作成するものは以下の環境変数で指定する:
#     DB_NAME              (既定: wp_like)
#     APP_LOGIN            (既定: wp_like_web)  Haskell サーバが接続するログイン
#     APP_PASSWORD         (users 実行時は必須)
#     ADMIN_PASSWORD_HASH  (既定: パスワード "admin" の bcrypt ハッシュ)
#
#   sqlcmd が PATH にない場合は SQLCMD にパスを指定する
#   （例: SQLCMD=/opt/mssql-tools18/bin/sqlcmd）。
#   ODBC 版 sqlcmd (mssql-tools18) で自己署名証明書のサーバに接続するときは
#   SQLCMD_OPTS=-C を指定する。
#
set -euo pipefail

cd "$(dirname "$0")"

SQLCMD="${SQLCMD:-sqlcmd}"
SQLCMD_OPTS="${SQLCMD_OPTS:-}"
export SQLCMDSERVER="${SQLCMDSERVER:-localhost}"
export SQLCMDUSER="${SQLCMDUSER:-sa}"
: "${SQLCMDPASSWORD:?SQLCMDPASSWORD を設定してください}"
export SQLCMDPASSWORD

DB_NAME="${DB_NAME:-wp_like}"
APP_LOGIN="${APP_LOGIN:-wp_like_web}"
APP_PASSWORD="${APP_PASSWORD:-}"
# パスワード "admin"。運用前に必ず変更すること。
ADMIN_PASSWORD_HASH="${ADMIN_PASSWORD_HASH:-\$2b\$12\$VIlX/KP65hu5y242j36eP.3kmS5u8OWSod.RTd4PLOB8v/nPfJOaS}"

run() {
  echo "== $1"
  # shellcheck disable=SC2086
  "$SQLCMD" $SQLCMD_OPTS -b -I -f 65001 -i "$1" \
    -v DB_NAME="$DB_NAME" \
       APP_LOGIN="$APP_LOGIN" \
       APP_PASSWORD="$APP_PASSWORD" \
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
