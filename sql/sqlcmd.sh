# shellcheck shell=bash
#
# sqlcmd invocation (sourced by setup.sh, tests/install_tsqlt.sh, tests/run_tests.sh)
#
#   Server and credentials (standard sqlcmd environment variables):
#     SQLCMDSERVER    (default: localhost)
#     SQLCMDUSER      (default: sa)
#     SQLCMDPASSWORD  (required)
#
#   sqlcmd location:
#     SQLCMD             path to sqlcmd (default: sqlcmd on PATH)
#     SQLCMD_OPTS        extra options passed to sqlcmd. Use -C with the ODBC sqlcmd (mssql-tools18)
#                        when connecting to a server with a self-signed certificate
#     SQLCMD_CONTAINER   when the host has no sqlcmd, set this to the name of the SQL Server Docker
#                        container to run its sqlcmd via docker exec (SQL files are passed on stdin).
#                        In this case SQLCMDSERVER is the server as seen from the container (default: localhost),
#                        SQLCMD is the path inside the container (default: /opt/mssql-tools18/bin/sqlcmd),
#                        and SQLCMD_OPTS defaults to -C.
#     DOCKER             docker command (default: docker; podman etc. also work)
#
# Shell aliases (alias sqlcmd='docker exec ...') are not expanded inside scripts,
# so use SQLCMD_CONTAINER instead.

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
: "${SQLCMDPASSWORD:?set SQLCMDPASSWORD}"
export SQLCMDPASSWORD

if [ -z "${SQLCMD_CONTAINER:-}" ] && ! command -v "$SQLCMD" > /dev/null 2>&1; then
  echo "sqlcmd not found (SQLCMD=$SQLCMD)." >&2
  echo "  Set SQLCMD to the path of sqlcmd, or to use sqlcmd inside a Docker container," >&2
  echo "  set SQLCMD_CONTAINER to the container name (e.g. SQLCMD_CONTAINER=mssql)." >&2
  exit 127
fi

# sqlcmd_exec <sqlcmd arguments...>
#   When using a container, -i <file> is read on the host and passed on stdin
#   (host files are not visible from the container).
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
