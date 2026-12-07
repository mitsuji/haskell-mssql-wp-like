# shellcheck shell=bash
#
# sqlcmd の呼び出し（setup.sh, tests/install_tsqlt.sh, tests/run_tests.sh が source する）
#
#   接続先・資格情報（sqlcmd 標準の環境変数）:
#     SQLCMDSERVER    (既定: localhost)
#     SQLCMDUSER      (既定: sa)
#     SQLCMDPASSWORD  (必須)
#
#   sqlcmd の場所:
#     SQLCMD             sqlcmd のパス（既定: PATH の sqlcmd）
#     SQLCMD_OPTS        sqlcmd に追加で渡すオプション。ODBC 版 sqlcmd (mssql-tools18) で
#                        自己署名証明書のサーバに接続するときは -C
#     SQLCMD_CONTAINER   ホストに sqlcmd がないとき、SQL Server の Docker コンテナの名前を指定すると
#                        コンテナ内の sqlcmd を docker exec で使う（SQL ファイルは標準入力で渡す）。
#                        このとき SQLCMDSERVER はコンテナから見た接続先（既定: localhost）、
#                        SQLCMD は コンテナ内のパス（既定: /opt/mssql-tools18/bin/sqlcmd）、
#                        SQLCMD_OPTS の既定は -C。
#     DOCKER             docker コマンド（既定: docker。podman なども可）
#
# シェルのエイリアス（alias sqlcmd='docker exec ...'）はスクリプトの中では展開されないので、
# 代わりに SQLCMD_CONTAINER を使う。

if [ -n "${SQLCMD_CONTAINER:-}" ]; then
  SQLCMD="${SQLCMD:-/opt/mssql-tools18/bin/sqlcmd}"
  SQLCMD_OPTS="${SQLCMD_OPTS--C}"
  DOCKER="${DOCKER:-docker}"
else
  SQLCMD="${SQLCMD:-sqlcmd}"
  SQLCMD_OPTS="${SQLCMD_OPTS:-}"
fi
export SQLCMDSERVER="${SQLCMDSERVER:-localhost}"
export SQLCMDUSER="${SQLCMDUSER:-sa}"
: "${SQLCMDPASSWORD:?SQLCMDPASSWORD を設定してください}"
export SQLCMDPASSWORD

if [ -z "${SQLCMD_CONTAINER:-}" ] && ! command -v "$SQLCMD" > /dev/null 2>&1; then
  echo "sqlcmd が見つかりません（SQLCMD=$SQLCMD）。" >&2
  echo "  SQLCMD に sqlcmd のパスを指定するか、Docker のコンテナ内の sqlcmd を使うなら" >&2
  echo "  SQLCMD_CONTAINER にコンテナ名を指定してください（例: SQLCMD_CONTAINER=mssql）。" >&2
  exit 127
fi

# sqlcmd_exec <sqlcmd の引数...>
#   コンテナを使うときは、-i <ファイル> をホスト側で読んで標準入力で渡す
#   （ホストのファイルはコンテナからは見えないので）。
sqlcmd_exec() {
  if [ -z "${SQLCMD_CONTAINER:-}" ]; then
    # shellcheck disable=SC2086
    "$SQLCMD" $SQLCMD_OPTS "$@"
    return
  fi

  local args=() input=/dev/null
  while [ $# -gt 0 ]; do
    if [ "$1" = "-i" ]; then
      input="$2"
      shift 2
    else
      args+=("$1")
      shift
    fi
  done
  # shellcheck disable=SC2086
  "$DOCKER" exec -i -e SQLCMDSERVER -e SQLCMDUSER -e SQLCMDPASSWORD "$SQLCMD_CONTAINER" \
    "$SQLCMD" $SQLCMD_OPTS "${args[@]}" < "$input"
}
