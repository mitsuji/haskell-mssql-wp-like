#!/usr/bin/env bash
#
# For each backend: recreate the DB, start the server, and run the smoke, E2E and business-rule tests.
#   The business-rule test (test/rules.sh) checks that its output matches the result of the
#   stored-procedure backends (test/rules.expected).
#
#   Usage: test/all-backends.sh [backend...]   (all if omitted)
#
#   Required environment variables:
#     SQLCMDPASSWORD   sa password (for ../sql/setup.sh; SQLCMD_CONTAINER etc. are passed through too)
#     APP_PASSWORD     password of the web login (created by setup.sh; used by mssql-simple / hdbc)
#     WRITER_PASSWORD  password of the direct-write login (created by setup.sh; used by hrr / persistent / beam)
#   Optional:
#     PORT (default 3000) / E2E=0 to skip E2E / LOG_DIR (default: a temporary directory)
#
set -uo pipefail

cd "$(dirname "$0")/.."
SERVER_DIR=$PWD
: "${SQLCMDPASSWORD:?set SQLCMDPASSWORD}"
: "${APP_PASSWORD:?set APP_PASSWORD}"
: "${WRITER_PASSWORD:?set WRITER_PASSWORD}"
export WRITER_PASSWORD
PORT="${PORT:-3000}"
BASE_URL="http://localhost:$PORT"
LOG_DIR="${LOG_DIR:-$(mktemp -d)}"
E2E="${E2E:-1}"

backends=("$@")
[ ${#backends[@]} -eq 0 ] && backends=(mssql-simple hdbc hrr persistent beam)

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

  # Build first (so the build does not eat into the startup wait)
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
    hrr | persistent | beam) password=$WRITER_PASSWORD ;;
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
    echo "  rules: $(grep -c ': [0-9]' "$log.rules.out") lines match test/rules.expected"
  else
    echo "  rules: FAILED ($log.rules.diff)"
    grep '^[-+][^-+]' "$log.rules.diff" | head -10 | sed 's/^/    /'
    status=failed
  fi

  stop_server
  result[$backend]=$status
done

echo "=== Results (logs: $LOG_DIR)"
rc=0
for backend in "${backends[@]}"; do
  echo "  $backend: ${result[$backend]}"
  [ "${result[$backend]}" = ok ] || rc=1
done
exit $rc
