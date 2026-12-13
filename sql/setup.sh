#!/usr/bin/env bash
#
# Database setup script
#
#   Usage:
#     ./setup.sh            run everything (recreates tables, so data is lost)
#     ./setup.sh users      01 create users and schema only
#     ./setup.sh tables     02 recreate tables + 03 insert initial data (data is lost)
#     ./setup.sh routines   04 recreate functions + 05 stored procedures only (data is kept)
#
#   See sqlcmd.sh for the server, admin credentials (sysadmin-level), and sqlcmd location
#   (SQLCMDSERVER, SQLCMDUSER, SQLCMDPASSWORD, SQLCMD, SQLCMD_OPTS, SQLCMD_CONTAINER).
#
#   What gets created is controlled by these environment variables:
#     DB_NAME              (default: wp_like)
#     APP_LOGIN            (default: wp_like_web)  login the Haskell server connects as
#     APP_PASSWORD         (required when running users)
#     WRITER_LOGIN         (default: wp_like_writer)  login that the backends writing tables
#                          directly (hrr / persistent / beam in ../server) connect as
#     WRITER_PASSWORD      (optional) WRITER_LOGIN is created only when this is set
#     ADMIN_PASSWORD_HASH  (default: bcrypt hash of password "admin")
#
#   Example: use sqlcmd inside the Docker container "mssql"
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
# sqlcmd variables cannot be empty, so whether to create the writer is passed as WRITER_ENABLED
if [ -n "$WRITER_PASSWORD" ]; then WRITER_ENABLED=1; else WRITER_ENABLED=0; fi
# Password "admin". Always change it before production use.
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
  : "${APP_PASSWORD:?set APP_PASSWORD}"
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
