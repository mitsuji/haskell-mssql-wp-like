# haskell-mssql-wp-like — Sample web app with Haskell + SQL Server

A sample of a small WordPress-like blog (public site and admin panel) built with Haskell and SQL Server.
Database access is implemented with five different libraries, and you choose one at startup.

A walkthrough of this app — how the same features are written with each library — is on the
[mssql-simple documentation site](https://mitsuji.github.io/mssql-simple/wp-like.html)
([日本語](https://mitsuji.github.io/mssql-simple/ja/wp-like.html)).

| Directory | Contents |
|---|---|
| [`sql/`](sql/README.md) | SQL Server schema (schema `app`), stored procedures, and tSQLt unit tests. RCSI and snapshot isolation are enabled |
| [`server/`](server/README.md) | Haskell (Scotty) API server. DB access is chosen from mssql-simple / HDBC-mssql / HRR / persistent-mssql / beam-mssql |
| [`client/`](client/README.md) | Vue 3 + vue-router client (importmap, no build). Served as static files by the server |

## Running

```bash
# 1. SQL Server (e.g. Docker)
docker run -d --name mssql -e ACCEPT_EULA=Y -e 'MSSQL_SA_PASSWORD=...' -p 1433:1433 \
  mcr.microsoft.com/mssql/server:2022-latest

# 2. Create the database (if the host has no sqlcmd, the one inside the container is used)
cd sql
SQLCMD_CONTAINER=mssql SQLCMDPASSWORD='<sa password>' APP_PASSWORD='<web password>' \
  WRITER_PASSWORD='<direct-write password>' ./setup.sh

# 3. Start the server (choose a backend)
cd ../server
WP_LIKE_DB_PASSWORD='<web password>' ./run.sh hdbc     # mssql-simple | hdbc (writes via stored procedures)
WP_LIKE_DB_PASSWORD='<direct-write password>' ./run.sh hrr   # hrr | persistent | beam (the library writes tables directly)
```

`http://localhost:3000/` is the public site and `http://localhost:3000/admin` is the admin panel (initial user admin / admin; always change it before going to production: `sql/README.md`).

## Tests

- DB: `sql/tests/run_tests.sh` (tSQLt)
- Server: `server/test/smoke.sh` (runs API scenarios against a running server)
- Client: `client/tests/unit.test.mjs`, `client/tests/e2e.test.mjs` (Playwright)
- All backends: `server/test/all-backends.sh` (for each backend, recreates the DB and runs the smoke tests, E2E tests, and business-rule tests (compared against the stored-procedure results))
