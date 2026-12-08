#!/usr/bin/env bash
#
# バックエンドを選んでサーバーを起動する
#
#   使い方: ./run.sh <バックエンド> [cabal run の追加の引数...]
#     バックエンド: mssql-simple | hdbc | hrr | persistent
#
#   設定は環境変数（README.md の「設定」）。開発用の既定値:
#     WP_LIKE_DB_PASSWORD は必須（接続ユーザーのパスワード）。
#     WP_LIKE_DB_USER は未指定なら、ストアドで書き込むバックエンド（mssql-simple, hdbc）は
#     wp_like_web、テーブルへ直接書き込むバックエンド（hrr, persistent）は wp_like_writer
#     （../sql/setup.sh の APP_LOGIN / WRITER_LOGIN の既定値）。
#     WP_LIKE_DB_TRUST_SERVER_CERTIFICATE / WP_LIKE_COOKIE_SECURE は未指定なら開発用（true / false）。
#
set -euo pipefail

cd "$(dirname "$0")"
BACKENDS=(mssql-simple hdbc hrr persistent)

backend="${1:-}"
if [[ ! " ${BACKENDS[*]} " == *" $backend "* ]]; then
  echo "usage: $0 <${BACKENDS[*]// /|}>" >&2
  exit 2
fi
shift

: "${WP_LIKE_DB_PASSWORD:?WP_LIKE_DB_PASSWORD を設定してください}"
case "$backend" in
  hrr | persistent) export WP_LIKE_DB_USER="${WP_LIKE_DB_USER:-wp_like_writer}" ;;
  *) export WP_LIKE_DB_USER="${WP_LIKE_DB_USER:-wp_like_web}" ;;
esac
export WP_LIKE_DB_TRUST_SERVER_CERTIFICATE="${WP_LIKE_DB_TRUST_SERVER_CERTIFICATE:-true}"
export WP_LIKE_COOKIE_SECURE="${WP_LIKE_COOKIE_SECURE:-false}"
export WP_LIKE_STATIC_DIR="${WP_LIKE_STATIC_DIR:-$PWD/../client}"

cd "$backend"
exec cabal run -v0 "wp-like-server-$backend" "$@"
