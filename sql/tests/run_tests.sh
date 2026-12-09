#!/usr/bin/env bash
#
# Loads and runs the tSQLt unit tests
#
#   Usage:
#     ./run_tests.sh                         load all test classes and run all tests
#     ./run_tests.sh test_posts              run one test class
#     ./run_tests.sh 'test_posts.[test ...]' run a single test
#
#   Prerequisites: the DB was built with ../setup.sh and tSQLt was installed with install_tsqlt.sh.
#   Connection settings use the same environment variables as ../setup.sh (SQLCMDSERVER / SQLCMDUSER /
#   SQLCMDPASSWORD, DB_NAME, SQLCMD, SQLCMD_OPTS).
#
#   Tests run as app_owner (EXECUTE AS USER = 'app_owner').
#   Exits with code 1 if any test fails or errors.
#
set -euo pipefail

cd "$(dirname "$0")"

. ../sqlcmd.sh
DB_NAME="${DB_NAME:-wp_like}"

sql() {
  sqlcmd_exec -b -I -f 65001 -d "$DB_NAME" "$@"
}

for f in 01_test_util.sql [1-9][0-9]_test_*.sql; do
  echo "== load $f"
  sql -i "$f" -v DB_NAME="$DB_NAME" | grep -v "^Changed database context" || true
  [ "${PIPESTATUS[0]}" -eq 0 ] || exit 1
done

if [ $# -gt 0 ]; then
  RUN="EXEC tSQLt.Run @TestName = N'${1//\'/\'\'}';"
else
  RUN="EXEC tSQLt.RunAll;"
fi

echo "== run"
sql -Q "SET NOCOUNT ON; EXECUTE AS USER = N'app_owner'; $RUN REVERT;"
