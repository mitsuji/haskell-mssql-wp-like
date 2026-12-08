#!/usr/bin/env bash
#
# 各バックエンドで、DB を作り直してサーバーを起動し、スモークテスト・E2E テスト・業務ルールのテストを流す
#   業務ルールのテスト（test/rules.sh）は、出力がストアドで書き込む版の結果（test/rules.expected）と
#   同じになることを確かめる。
#
#   使い方: test/all-backends.sh [バックエンド...]   （省略時はすべて）
#
#   必要な環境変数:
#     SQLCMDPASSWORD   sa のパスワード（../sql/setup.sh 用。SQLCMD_CONTAINER なども同様に渡る）
#     APP_PASSWORD     Web 用ログインのパスワード（setup.sh が作る。mssql-simple / hdbc が接続に使う）
#     WRITER_PASSWORD  直接書き込み用ログインのパスワード（setup.sh が作る。hrr / persistent が接続に使う）
#   任意:
#     PORT (既定 3000) / E2E=0 で E2E を省略 / LOG_DIR (既定: 一時ディレクトリ)
#
set -uo pipefail

cd "$(dirname "$0")/.."
SERVER_DIR=$PWD
: "${SQLCMDPASSWORD:?SQLCMDPASSWORD を設定してください}"
: "${APP_PASSWORD:?APP_PASSWORD を設定してください}"
: "${WRITER_PASSWORD:?WRITER_PASSWORD を設定してください}"
export WRITER_PASSWORD
PORT="${PORT:-3000}"
BASE_URL="http://localhost:$PORT"
LOG_DIR="${LOG_DIR:-$(mktemp -d)}"
E2E="${E2E:-1}"

backends=("$@")
[ ${#backends[@]} -eq 0 ] && backends=(mssql-simple hdbc hrr persistent)

server_pid=
stop_server() {
  if [ -n "$server_pid" ]; then
    kill -- "-$server_pid" 2> /dev/null || kill "$server_pid" 2> /dev/null
    wait "$server_pid" 2> /dev/null
    server_pid=
  fi
}
trap stop_server EXIT

declare -A result
for backend in "${backends[@]}"; do
  echo "=== $backend"
  log="$LOG_DIR/$backend"

  # 先にビルドしておく（起動待ちの時間にビルドが入らないように）
  if ! (cd "$backend" && cabal build -v0 "exe:wp-like-server-$backend") > "$log.build.log" 2>&1; then
    echo "  build: FAILED ($log.build.log)"
    result[$backend]=build-failed
    continue
  fi

  if ! (cd ../sql && ./setup.sh) > "$log.setup.log" 2>&1; then
    echo "  setup.sh: FAILED ($log.setup.log)"
    result[$backend]=setup-failed
    continue
  fi

  case "$backend" in
    hrr | persistent) password=$WRITER_PASSWORD ;;
    *) password=$APP_PASSWORD ;;
  esac
  WP_LIKE_PORT=$PORT WP_LIKE_DB_PASSWORD=$password setsid ./run.sh "$backend" > "$log.server.log" 2>&1 &
  server_pid=$!
  if ! timeout 120 bash -c "until curl -sf $BASE_URL/api/health > /dev/null; do sleep 0.5; done"; then
    echo "  server: did not start ($log.server.log)"
    result[$backend]=start-failed
    stop_server
    continue
  fi
  echo "  health: $(curl -s "$BASE_URL/api/health")"

  status=ok
  if BASE_URL=$BASE_URL test/smoke.sh > "$log.smoke.log" 2>&1; then
    echo "  smoke: $(tail -1 "$log.smoke.log")"
  else
    echo "  smoke: FAILED ($log.smoke.log)"
    tail -5 "$log.smoke.log" | sed 's/^/    /'
    status=failed
  fi

  if [ "$E2E" = 1 ]; then
    if (cd ../client && BASE_URL=$BASE_URL node --test tests/e2e.test.mjs) > "$log.e2e.log" 2>&1; then
      echo "  e2e: $(grep -E '^# (pass|fail)' "$log.e2e.log" | tr '\n' ' ')"
    else
      echo "  e2e: FAILED ($log.e2e.log)"
      grep -E '^# (pass|fail)|not ok' "$log.e2e.log" | head -10 | sed 's/^/    /'
      status=failed
    fi
  fi

  BASE_URL=$BASE_URL test/rules.sh > "$log.rules.out" 2> "$log.rules.err"
  if diff -u test/rules.expected "$log.rules.out" > "$log.rules.diff"; then
    echo "  rules: $(grep -c ': [0-9]' "$log.rules.out") 件が test/rules.expected と一致"
  else
    echo "  rules: FAILED ($log.rules.diff)"
    grep '^[-+][^-+]' "$log.rules.diff" | head -10 | sed 's/^/    /'
    status=failed
  fi

  stop_server
  result[$backend]=$status
done

echo "=== 結果（ログ: $LOG_DIR）"
rc=0
for backend in "${backends[@]}"; do
  echo "  $backend: ${result[$backend]}"
  [ "${result[$backend]}" = ok ] || rc=1
done
exit $rc
