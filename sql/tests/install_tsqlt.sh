#!/usr/bin/env bash
#
# Installs tSQLt into the test DB (for development/CI only; never install it in a production DB)
#
#   1. Download the official tSQLt.zip from tsqlt.org (cached in .tools/)
#   2. Apply PrepareServer.sql to the server
#      (enables CLR and creates in master the key/login used to trust tSQLtCLR by signature.
#       clr strict security stays ON. These are server-level settings)
#   3. Apply tSQLt.class.sql to the test DB (DB options are not changed)
#   4. Grant app_owner the permissions to run tests with 00_grant_tsqlt.sql
#
#   Requires: curl, unzip, sqlcmd
#   Connection settings use the same environment variables as ../setup.sh (SQLCMDSERVER / SQLCMDUSER /
#   SQLCMDPASSWORD, DB_NAME, SQLCMD, SQLCMD_OPTS). Run as sysadmin.
#   Safe to run repeatedly (tSQLt.class.sql removes and reinstalls any existing tSQLt;
#   that also removes the test classes, which run_tests.sh loads again).
#
set -euo pipefail

cd "$(dirname "$0")"

TSQLT_URL="${TSQLT_URL:-https://tsqlt.org/download/tsqlt/}"   # latest version

. ../sqlcmd.sh
DB_NAME="${DB_NAME:-wp_like}"

TOOLS=".tools/tsqlt"

if [ ! -f "$TOOLS/tSQLt.class.sql" ]; then
  echo "== download tSQLt"
  mkdir -p "$TOOLS"
  curl -fsSL -o "$TOOLS/tSQLt.zip" "$TSQLT_URL"
  # The zip uses backslashes as path separators, so unzip warns, but the needed files are at the top level
  unzip -q -o "$TOOLS/tSQLt.zip" -d "$TOOLS" || [ -f "$TOOLS/tSQLt.class.sql" ]
fi

sql() {
  sqlcmd_exec -b -I "$@"
}

echo "== prepare server (PrepareServer.sql)"
sql -d master -i "$TOOLS/PrepareServer.sql" > /dev/null

echo "== install tSQLt to $DB_NAME (tSQLt.class.sql)"
sql -d "$DB_NAME" -i "$TOOLS/tSQLt.class.sql" | grep -i "version\|error" || true
[ "${PIPESTATUS[0]}" -eq 0 ] || exit 1

echo "== grant tSQLt permissions to app_owner"
sql -f 65001 -i 00_grant_tsqlt.sql -v DB_NAME="$DB_NAME" | grep -v "^Changed database context" || true
[ "${PIPESTATUS[0]}" -eq 0 ] || exit 1

echo "tSQLt installed."
