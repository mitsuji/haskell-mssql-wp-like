#!/usr/bin/env bash
#
# tSQLt をテスト用 DB に導入する（開発・CI 用。本番 DB には入れないこと）
#
#   1. tsqlt.org から公式の tSQLt.zip を取得（.tools/ にキャッシュ）
#   2. PrepareServer.sql をサーバーに適用
#      （CLR の有効化と、tSQLtCLR を署名で信頼させるための鍵・ログインを master に作る。
#        clr strict security は ON のまま。サーバー単位の設定）
#   3. tSQLt.class.sql をテスト用 DB に適用（DB のオプションは変更しない）
#   4. 00_grant_tsqlt.sql で app_owner にテスト実行用の権限を付与
#
#   必要なもの: curl, unzip, sqlcmd
#   接続情報は ../setup.sh と同じ環境変数（SQLCMDSERVER / SQLCMDUSER / SQLCMDPASSWORD,
#   DB_NAME, SQLCMD, SQLCMD_OPTS）。sysadmin で実行すること。
#   何度実行してもよい（tSQLt.class.sql は既存の tSQLt を消して入れ直す。
#   その場合はテストクラスも消えるので run_tests.sh で読み込み直される）。
#
set -euo pipefail

cd "$(dirname "$0")"

TSQLT_URL="${TSQLT_URL:-https://tsqlt.org/download/tsqlt/}"   # 最新版

SQLCMD="${SQLCMD:-sqlcmd}"
SQLCMD_OPTS="${SQLCMD_OPTS:-}"
export SQLCMDSERVER="${SQLCMDSERVER:-localhost}"
export SQLCMDUSER="${SQLCMDUSER:-sa}"
: "${SQLCMDPASSWORD:?SQLCMDPASSWORD を設定してください}"
export SQLCMDPASSWORD
DB_NAME="${DB_NAME:-wp_like}"

TOOLS=".tools/tsqlt"

if [ ! -f "$TOOLS/tSQLt.class.sql" ]; then
  echo "== download tSQLt"
  mkdir -p "$TOOLS"
  curl -fsSL -o "$TOOLS/tSQLt.zip" "$TSQLT_URL"
  # zip 内のパス区切りがバックスラッシュなので警告が出るが、必要なファイルは直下にある
  unzip -q -o "$TOOLS/tSQLt.zip" -d "$TOOLS" || [ -f "$TOOLS/tSQLt.class.sql" ]
fi

sql() {
  # shellcheck disable=SC2086
  "$SQLCMD" $SQLCMD_OPTS -b -I "$@"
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
