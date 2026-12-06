#!/usr/bin/env bash
#
# tSQLt の単体テストを読み込んで実行する
#
#   使い方:
#     ./run_tests.sh                         すべてのテストクラスを読み込んで全件実行
#     ./run_tests.sh test_posts              テストクラスを指定して実行
#     ./run_tests.sh 'test_posts.[test ...]' テストを 1 件指定して実行
#
#   前提: ../setup.sh で DB を構築し、install_tsqlt.sh で tSQLt を導入済みであること。
#   接続情報は ../setup.sh と同じ環境変数（SQLCMDSERVER / SQLCMDUSER / SQLCMDPASSWORD,
#   DB_NAME, SQLCMD, SQLCMD_OPTS）。
#
#   テストは app_owner として実行する（EXECUTE AS USER = 'app_owner'）。
#   失敗・エラーがあれば終了コード 1 を返す。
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

sql() {
  # shellcheck disable=SC2086
  "$SQLCMD" $SQLCMD_OPTS -b -I -f 65001 -d "$DB_NAME" "$@"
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
