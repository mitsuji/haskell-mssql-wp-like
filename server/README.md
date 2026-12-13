# server — Haskell server (Scotty + 5 DB libraries)

Serves the blog's JSON API and the client's (Vue) static files.
The API, authentication, and routing are shared (`core`); only DB access is implemented separately with five libraries.
Whichever you choose, the API behaves the same (the same smoke tests and E2E tests pass).

| Directory | Library | Reads | Writes |
|---|---|---|---|
| `mssql-simple/` | [mssql-simple](https://hackage.haskell.org/package/mssql-simple) | Stored procedures (`callProc`; rows are received by column position with `FromRow`) | Stored procedures |
| `hdbc/` | [HDBC](https://hackage.haskell.org/package/HDBC) + [HDBC-mssql](https://hackage.haskell.org/package/HDBC-mssql) | SQL statements written as strings, with values passed via `?` placeholders (`quickQuery'`; rows are `[SqlValue]`) | Stored procedures (`EXEC ... @a = ?`) |
| `hrr/` | [HRR](https://hackage.haskell.org/package/relational-query) (relational-query-HDBC) + HDBC-mssql | Typed `Relation`s built from table definitions (`defineTableDefault`) (joins, aggregates, window functions, subqueries, placeholders) | `insertValue` / `update` / `delete` with placeholders (writes tables directly) |
| `persistent/` | [persistent](https://hackage.haskell.org/package/persistent) + [persistent-mssql](https://hackage.haskell.org/package/persistent-mssql) | Entity `get` / `getMany` / `selectList` / `count` with filters; only aggregates use `rawSql` | Entity `insert` / `update` / `updateWhere` / `delete` / `deleteWhere` (writes tables directly) |
| `beam/` | [beam](https://haskell-beam.github.io/beam/) (beam-core) + [beam-mssql](https://hackage.haskell.org/package/beam-mssql) | Typed `Q` queries on table definitions (`related_` / `leftJoin_` joins, `aggregate_`, the window function `withWindow_`, `exists_` subqueries, `orderBy_` / `offset_` / `limit_`) | `insert` / `update` / `delete` (`OUTPUT INSERTED` via `runInsertReturningList` / `runUpdateReturningList`; writes tables directly) |

Policies common to all backends:

- **Writes** are done in one of two ways.
  - `mssql-simple/` and `hdbc/` use stored procedures (`../sql/05_create_procedures.sql`). The connecting user (`wp_like_web`) cannot write to tables (`app_web_role` has only SELECT and EXECUTE). Business errors (THROW 50001–50005 from the stored procedures) are converted to HTTP statuses.
  - `hrr/`, `persistent/` and `beam/` write tables directly with their library. The connecting user is `wp_like_writer` (`app_writer_role`: the permissions of `app_web_role` plus INSERT / UPDATE / DELETE on tables other than sessions).
    The input validation and permission checks that the stored procedures performed inside the DB are consolidated in `WpLike.Rules` in `core` (with the same error messages as the stored procedures), while checks that read the DB, such as duplicates, existence, and "the last active admin", are written by each backend with its library. Each operation runs in a single transaction.
    That there is no difference from the stored procedures is verified with `test/rules.sh` (below).
- **Password verification and sessions use stored procedures in every backend** (`user_get_auth` / `session_*`). The `users.password_hash` column and the `sessions` table cannot be read directly (DENY).
  Since no role can write `sessions` directly, backends that write tables directly also delete sessions via `session_delete_user` when a user is deactivated or a password is reset (when a user is deleted, sessions are removed by the foreign key's ON DELETE CASCADE).
- Other reads: `mssql-simple/` uses stored procedures; the others SELECT from tables in the style idiomatic to their library. Conditions, ordering, and total counts are the same as the stored procedures (whether a post is published is determined by the DB time `SYSUTCDATETIME()`).
- The connecting users' default schema is `app`, so table and stored procedure names are not prefixed with `app.`.
- One operation (the DB access of one API request) is one transaction (per stored procedure for `mssql-simple/`).

## Build and run

Requires GHC 9.4 or later and cabal (tested with GHC 9.4.7). Each backend is a separate cabal project
(`<backend>/cabal.project`), so a backend builds even when another one does not support the GHC in use
(persistent 2.18 requires GHC < 9.14). `cabal build all` in this directory builds them all at once (`cabal.project`).
`beam/` needs beam-mssql 0.1 from Hackage and mssql-simple >= 0.7.6, so its index state (and that of `cabal.project`) is later than the others'.

```bash
cd server
WP_LIKE_DB_PASSWORD='...' ./run.sh mssql-simple   # or hdbc / hrr / persistent / beam
```

`hrr`, `persistent` and `beam` connect with the direct-write login (`run.sh` defaults `WP_LIKE_DB_USER` to `wp_like_writer`).
Pass its password (`WRITER_PASSWORD` from `../sql`) in `WP_LIKE_DB_PASSWORD`.

`run.sh` runs `cabal run wp-like-server-<backend>` in that backend's directory
(building on the first run). For development, if `WP_LIKE_DB_TRUST_SERVER_CERTIFICATE` / `WP_LIKE_COOKIE_SECURE` are
not specified, it sets them to `true` / `false`. To build and run directly:

```bash
cd server/hdbc
cabal build
WP_LIKE_DB_PASSWORD='...' WP_LIKE_DB_TRUST_SERVER_CERTIFICATE=true WP_LIKE_COOKIE_SECURE=false \
  cabal run wp-like-server-hdbc
```

The `backend` field of `GET /api/health` tells you which backend is running.

### Configuration (environment variables)

| Variable | Default | Description |
|---|---|---|
| `WP_LIKE_PORT` | `3000` | HTTP port |
| `WP_LIKE_DB_HOST` / `WP_LIKE_DB_PORT` | `localhost` / `1433` | SQL Server |
| `WP_LIKE_DB_NAME` | `wp_like` | Database name |
| `WP_LIKE_DB_USER` | `wp_like_web` | Connecting user (`APP_LOGIN` in `../sql`; `WRITER_LOGIN` for `hrr` / `persistent` / `beam`) |
| `WP_LIKE_DB_PASSWORD` | (required) | Connecting user's password (`APP_PASSWORD` / `WRITER_PASSWORD` in `../sql`) |
| `WP_LIKE_DB_TRUST_SERVER_CERTIFICATE` | `false` | Do not verify the server certificate. Set `true` only for development servers with self-signed certificates (Docker, etc.) |
| `WP_LIKE_DB_POOL_SIZE` | `10` | Maximum connection pool size |
| `WP_LIKE_STATIC_DIR` | `../client` (or `../../client` if absent) | Location of the client. If not found, static files are not served |
| `WP_LIKE_COOKIE_SECURE` | `true` | Add Secure to the session cookie. Set `false` only in development environments not served over HTTPS |
| `WP_LIKE_SESSION_TTL_MINUTES` | `20160` | Session lifetime (minutes; default is 14 days) |
| `WP_LIKE_BEAM_DEBUG` | (unset) | `beam` only: `1` prints each SQL statement beam sends (with its parameter values) to standard error |

## Layout

```
server/
  core/          shared (package wp-like-core): API, auth, config, models, Repo (set of DB access functions)
  mssql-simple/  backend (wp-like-mssql-simple)
  hdbc/          backend (wp-like-hdbc)
  hrr/           backend (wp-like-hrr; uses hdbc/'s connection pool and session stored procedure calls)
  persistent/    backend (wp-like-persistent)
  beam/          backend (wp-like-beam)
  run.sh         chooses a backend and starts it
  test/          smoke tests, all-backend tests
```

Each backend provides `newRepo :: Config -> IO Repo`, and `app/Main.hs` just does `runServer newRepo`.
`Repo` (`core/src/WpLike/Repo.hs`) is a record of DB access functions, and the API (`WpLike.Api`) uses only this.

### core

| Module | Description |
|---|---|
| `WpLike.Config` | Reads configuration from environment variables |
| `WpLike.Model` | API JSON (users, posts, categories, requests). Independent of the DB |
| `WpLike.Repo` | Set of DB access functions (`Repo`). Also holds the backend name and a function that converts exceptions to API errors (`classifyError`) |
| `WpLike.Auth` | Passwords (bcrypt) and session tokens |
| `WpLike.Rules` | Business rules for backends that write tables directly (input validation, determining the publish date/time, post edit permissions, etc.). Pure functions independent of the DB, with the same errors as the stored procedures |
| `WpLike.Error` | API errors, and conversion from stored procedure error numbers to HTTP statuses |
| `WpLike.Api` | Routing, authentication, middleware |
| `WpLike.Server` | Reads configuration, creates the `Repo`, and starts the server |

### Backends

| Module | Description |
|---|---|
| `WpLike.Backend.MssqlSimple` | Stored procedure calls (one function per stored procedure) |
| `WpLike.Backend.MssqlSimple.Db` | Connection pool (resource-pool) and stored procedure invocation |
| `WpLike.Backend.MssqlSimple.Rows` | Stored procedure result rows (`FromRow`). varchar columns such as `role` / `status` are read as `Text` and parsed |
| `WpLike.Backend.HDBC` | Read SQL (conditions built from strings and lists of values) and stored procedure calls. Reads can be swapped out as `Reads` |
| `WpLike.Backend.HDBC.Db` | Connection pool and transactions (HDBC-mssql uses implicit transactions; commit on success, rollback on exception) |
| `WpLike.Backend.HDBC.Convert` | Conversion between `[SqlValue]` rows and models |
| `WpLike.Backend.HRR` | Assembles the `Repo` (reads from `Read`, writes from `Write`; sessions via `hdbc/`'s stored procedure calls) |
| `WpLike.Backend.HRR.Read` | Read `Relation`s (`Reads` written in HRR) |
| `WpLike.Backend.HRR.Write` | Write `Insert` / `Update` / `Delete`, and the `Relation`s used for checks |
| `WpLike.Backend.HRR.Params` | Records passed to placeholders (`makeRelationalRecord`) |
| `WpLike.Backend.HRR.Table.*` | Table definitions (`defineTableDefault`; one module per table because column names overlap). `UserAccounts` is a write-only users table including password_hash |
| `WpLike.Backend.Persistent` | Reads and writes with entities, and session stored procedure calls |
| `WpLike.Backend.Persistent.Schema` | Entities (matched to existing tables; migrations are not used). `PersistField` for `Role` / `PostStatus`. users has two entities: `DbUser` for reads (without password_hash) and the write-only `DbUserAccount` |
| `WpLike.Backend.Beam` | Reads and writes with beam queries, session stored procedure calls (mssql-simple `callProc` on the same connection and transaction), connection pool |
| `WpLike.Backend.Beam.Schema` | Table definitions (`Beamable` records; names set with `setEntityName` / `modifyTableFields`; beam-migrate is not used). Instances for `Role` / `PostStatus`. users has two tables: `_users` for reads and updates (without password_hash) and the write-only `_userAccounts` |

### Library-specific notes

- **mssql-simple**: varchar columns are read as `Text`, decoded with the code page of the column's collation (mssql-simple >= 0.7.3, ms-tds >= 0.5.1).
- **HDBC-mssql**: Implicit transactions (nothing is committed until `commit`). `?` becomes a parameter of `sp_executesql`.
  datetime2 is `SqlLocalTime` (no time zone; stored in the DB as UTC). The error number is `seNativeError` of `SqlError`.
- **HRR**: A string `value` becomes a `'...'` literal (without `N`), so it cannot be compared with Japanese text in nvarchar columns.
  Pass user-entered strings via placeholders (numeric and ASCII constants can be literals).
  A placeholder needs a value for each use (if the same value is used in two places, pass it twice).
  `SYSUTCDATETIME()` is written with `unsafeProjectSql`, and OFFSET / FETCH with the suffix clause of `relationalQuery'`.
  Table definitions list columns by hand (`defineTableFromDB` needs the DB at compile time).
  `Bool` constants become `(0=0)` and cannot be compared with bit columns, so use `unsafeProjectSql "1"`.
  `update` / `delete` generate SQL that aliases the target table (`UPDATE app.users T0 SET ...`, `DELETE FROM app.users T0 WHERE ...`),
  which SQL Server does not accept (and no setting allows it). `tsqlUpdate` / `tsqlDelete` in `Write` rewrite it into the T-SQL form
  that declares the alias in the FROM clause (`UPDATE T0 SET ... FROM app.users T0 WHERE ...`, `DELETE T0 FROM app.users T0 WHERE ...`).
  INSERT does not return the generated id, and statements with `?` run through `sp_executesql`, so a later `SCOPE_IDENTITY()` cannot read it. The connections are made with HDBC-mssql's `optLastInsertId`, which reads `SCOPE_IDENTITY()` in the same request, and the id comes from `lastInsertId`.
  Placeholder records list values in the order they appear in the SQL (match the field order to the SQL order).
- **persistent**: For an existing table's `IDENTITY` int primary key, use `Id Int sql=..._id` (keys are `DbUserKey`, etc.; `toSqlKey` cannot be used).
  LIKE is `BackendSpecificFilter " LIKE "` (the surrounding spaces are required).
  An unconditional `count` (`SELECT COUNT(*)`) is denied on tables with a column DENY (users), so always add an always-true condition.
  Joins and aggregates cannot be written as queries, so read in bulk by a list of keys (`getMany`, `<-.`) or use `rawSql`.
  To receive the `IDENTITY` id from `insert`, the `Id` line needs `default=IDENTITY` (returned via `OUTPUT INSERTED`).
- **beam (beam-mssql)**: Table definitions name every table and column (beam's default names drop the table prefix: `_userId` would be `id`).
  IDENTITY keys are `SqlSerial Int32` (`default_` on insert); beam-mssql has no instances for `Int`, so ids and counts are `Int32` (`as_ @Int32`).
  beam always lists a table's columns (in SELECT and in `OUTPUT INSERTED`), so password_hash is only in the write-only table, and a user insert returns just the id (`runInsertReturningListWith ... _accountId`).
  `COUNT(*)` on users is denied, so the total of the user list counts a column (`count_ (_userId u)` over the window).
  `SYSUTCDATETIME()` is a `customExpr_` (beam's `currentTimestamp_` is written as `SYSDATETIME()`, a local time).
  On the nullable side of a `leftJoin_`, `published_at` (`Maybe UTCTime`) becomes `Maybe (Maybe UTCTime)`, so the comparison needs `just_ (just_ ...)`.
  beam-mssql sends `Text` as nvarchar, so comparisons with varchar columns (slug, role, status) convert the column (fine for this sample's table sizes).
  Writes produce plain T-SQL (`UPDATE users SET ... WHERE ...`, `DELETE FROM posts WHERE ...`), and values are always parameters (equal values share one, so the search pattern is sent once).
  Sessions and password verification use stored procedures through mssql-simple (`callProc`), on the connection beam runs on.
- **"The last active admin" with direct writes**: When demoting, deactivating, or deleting an admin, first update the active admin rows without changing values (`SET role = role`)
  to take exclusive locks, then count. Merely reading row versions (READ_COMMITTED_SNAPSHOT) could leave no admin if two are demoted at the same time.
  This is the workaround because none of HRR, persistent and beam can express lock hints (UPDLOCK), and it also mutually waits with the stored procedures' UPDLOCK / HOLDLOCK.

## API

Request and response bodies are JSON. Keys are snake_case.

### Public

| Method | Path | Description |
|---|---|---|
| GET | `/api/posts?category=&page=&per_page=` | List of published posts (newest publish date first; `per_page` defaults to 10) |
| GET | `/api/posts/:slug` | Published post |
| GET | `/api/categories` | List of categories (with `post_count`, `published_post_count`) |
| GET | `/api/health` | `{"status":"ok","backend":"<backend>"}` if the DB is reachable |

### Authentication

| Method | Path | Description |
|---|---|---|
| POST | `/api/auth/login` | `{"login","password"}`. `login` is a login name or email address. On success, sets the session cookie and returns the user |
| POST | `/api/auth/logout` | Log out |
| GET | `/api/auth/me` | Logged-in user |
| PUT | `/api/auth/password` | `{"current_password","new_password"}`. Sessions on other devices are invalidated |

### Admin (login required)

| Method | Path | Permission | Description |
|---|---|---|---|
| GET | `/api/admin/posts?status=&author_id=&category_id=&search=&page=&per_page=` | Everyone | List of posts (any status; most recently updated first) |
| GET | `/api/admin/posts/:id` | Everyone | Post |
| POST | `/api/admin/posts` | Everyone | Create a post (author is yourself) |
| PUT | `/api/admin/posts/:id` | Author / editor / admin | Update a post |
| DELETE | `/api/admin/posts/:id` | Author / editor / admin | Delete a post |
| GET | `/api/admin/categories` | Everyone | List of categories |
| POST / PUT / DELETE | `/api/admin/categories[/:id]` | editor / admin | Create / update / delete a category |
| GET | `/api/admin/users?page=&per_page=` | admin | List of users |
| GET | `/api/admin/users/:id` | admin | User |
| POST | `/api/admin/users` | admin | Create a user (`role` defaults to author) |
| PUT | `/api/admin/users/:id` | admin | Update a user (`email`, `display_name`, `role`, `is_active`) |
| PUT | `/api/admin/users/:id/password` | admin | Reset password |
| DELETE | `/api/admin/users/:id?reassign_to=` | admin | Delete a user (a reassignment target is required if the user has posts) |

Post body (`POST` / `PUT /api/admin/posts`):

```json
{
  "title": "Title",
  "slug": "my-post",
  "excerpt": "Excerpt (optional)",
  "content": "<p>Body (optional)</p>",
  "status": "draft | published | private (default draft)",
  "published_at": "2026-12-06T09:00:00Z (optional; a future time makes it a scheduled post)",
  "category_ids": [1, 2]
}
```

If `category_ids` is omitted, a new post gets "Uncategorized" and an update leaves categories unchanged. `[]` resets it to "Uncategorized".

List response:

```json
{ "items": [ ... ], "total": 42, "page": 1, "per_page": 10 }
```

### Errors

```json
{ "error": "conflict", "message": "slug already exists." }
```

| HTTP | `error` | Main causes |
|---|---|---|
| 400 | `bad_request` | Invalid input (stored procedure 50001, JSON format, parameters) |
| 401 | `unauthorized` | Not logged in, login failure |
| 403 | `forbidden` | No permission (stored procedure 50004), write from a different origin |
| 404 | `not_found` | Target not found (stored procedure 50003) |
| 409 | `conflict` | Duplicate (50002, unique constraint violations 2627 / 2601), state conflict (50005) |
| 500 | `internal_error` | Unexpected error (details are written to standard error) |

## Security

- Passwords use bcrypt (cost 12). New passwords must be at least 8 characters.
- Logins for nonexistent users take the same amount of time, making it harder to guess whether a user exists.
- Session tokens are 32 random bytes. Only their SHA-256 is stored in the DB.
- Cookies are `HttpOnly`, `SameSite=Lax`, and (by default) `Secure`.
- State-changing requests require the `Origin` header, if present, to match `Host` (CSRF protection).
- Post edit permissions are also checked on the write side (stored procedures, or `WpLike.Rules.canEditPost` in backends that write tables directly).

## Tests

### Smoke tests

Runs a full set of API scenarios with curl against a running server. Run against a DB freshly recreated with `../sql/setup.sh` (it adds and modifies data).

```bash
BASE_URL=http://localhost:3000 test/smoke.sh
```

### All backends

For each backend, runs in order: build → recreate the DB (`../sql/setup.sh`) → start → smoke tests → E2E tests (`../client/tests/e2e.test.mjs`; requires Playwright).
Then runs the business-rule tests (`test/rules.sh`) and compares the output with `test/rules.expected`.
Pass the same environment variables as `../sql/setup.sh` (`SQLCMDPASSWORD`, `APP_PASSWORD`, `WRITER_PASSWORD`, and `SQLCMD_CONTAINER` etc. if needed).

```bash
SQLCMD_CONTAINER=mssql SQLCMDPASSWORD='...' APP_PASSWORD='...' WRITER_PASSWORD='...' test/all-backends.sh          # all
SQLCMD_CONTAINER=mssql SQLCMDPASSWORD='...' APP_PASSWORD='...' WRITER_PASSWORD='...' test/all-backends.sh hrr      # only the specified ones
```

`E2E=0` skips E2E. Logs are kept in `LOG_DIR` (default is a temporary directory).

### Business rules

`test/rules.sh` exercises, via the API, the business rules the stored procedures used to own (duplicates, the last active admin, deleting a user with posts and reassigning them,
protecting the default category, post edit permissions, determining the publish date/time, deleting sessions on deactivation or password reset, etc.),
and prints the results (status, error, selected fields) one per line. `test/rules.expected` is the output of `mssql-simple`, which writes via stored procedures;
the directly-writing `hrr` / `persistent` / `beam` matching it confirms that they behave the same as the stored procedures.

```bash
BASE_URL=http://localhost:3000 test/rules.sh | diff test/rules.expected -
```
