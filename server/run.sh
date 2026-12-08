#!/usr/bin/env bash
#
# バックエンドを選んでサーバーを起動する
#
#   使い方: ./run.sh <バックエンド> [cabal run の追加の引数...]
#     バックエンド: mssql-simple | hdbc
#
#   設定は環境変数（README.md の「設定」）。開発用の既定値:
#     WP_LIKE_DB_PASSWORD は必須。
#     WP_LIKE_DB_TRUST_SERVER_CERTIFICATE / WP_LIKE_COOKIE_SECURE は未指定なら開発用（true / false）。
#
set -euo pipefail

cd "$(dirname "$0")"
BACKENDS=(mssql-simple hdbc)

backend="${1:-}"
if [[ ! " ${BACKENDS[*]} " == *" $backend "* ]]; then
  echo "usage: $0 <${BACKENDS[*]// /|}>" >&2
  exit 2
fi
shift

: "${WP_LIKE_DB_PASSWORD:?WP_LIKE_DB_PASSWORD を設定してください}"
export WP_LIKE_DB_TRUST_SERVER_CERTIFICATE="${WP_LIKE_DB_TRUST_SERVER_CERTIFICATE:-true}"
export WP_LIKE_COOKIE_SECURE="${WP_LIKE_COOKIE_SECURE:-false}"
export WP_LIKE_STATIC_DIR="${WP_LIKE_STATIC_DIR:-$PWD/../client}"

cd "$backend"
exec cabal run -v0 "wp-like-server-$backend" "$@"
