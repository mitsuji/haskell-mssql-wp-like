#!/usr/bin/env bash
#
# Start the server with the chosen backend.
#
#   Usage: ./run.sh <backend> [extra arguments for cabal run...]
#     backend: mssql-simple | hdbc | hrr | persistent | beam
#
#   Configuration is via environment variables (see "Configuration" in README.md). Development defaults:
#     WP_LIKE_DB_PASSWORD is required (password of the connecting user).
#     WP_LIKE_DB_USER defaults to wp_like_web for the backends that write through stored procedures
#     (mssql-simple, hdbc) and to wp_like_writer for the backends that write to tables directly
#     (hrr, persistent, beam) (the APP_LOGIN / WRITER_LOGIN defaults in ../sql/setup.sh).
#     WP_LIKE_DB_TRUST_SERVER_CERTIFICATE / WP_LIKE_COOKIE_SECURE default to development values (true / false).
#
set -euo pipefail

cd "$(dirname "$0")"
BACKENDS=(mssql-simple hdbc hrr persistent beam)

backend="${1:-}"
if [[ ! " ${BACKENDS[*]} " == *" $backend "* ]]; then
  echo "usage: $0 <${BACKENDS[*]// /|}>" >&2
  exit 2
fi
shift

: "${WP_LIKE_DB_PASSWORD:?set WP_LIKE_DB_PASSWORD}"
case "$backend" in
  hrr | persistent | beam) export WP_LIKE_DB_USER="${WP_LIKE_DB_USER:-wp_like_writer}" ;;
  *) export WP_LIKE_DB_USER="${WP_LIKE_DB_USER:-wp_like_web}" ;;
esac
export WP_LIKE_DB_TRUST_SERVER_CERTIFICATE="${WP_LIKE_DB_TRUST_SERVER_CERTIFICATE:-true}"
export WP_LIKE_COOKIE_SECURE="${WP_LIKE_COOKIE_SECURE:-false}"
export WP_LIKE_STATIC_DIR="${WP_LIKE_STATIC_DIR:-$PWD/../client}"

cd "$backend"
exec cabal run -v0 "wp-like-server-$backend" "$@"
