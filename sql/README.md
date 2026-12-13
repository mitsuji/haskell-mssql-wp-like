# sql — Database (Microsoft SQL Server)

DB definitions for a WordPress-alternative blog. Starts with minimal user management and post management.

## Files

| File | Contents | Re-run |
|---|---|---|
| `01_create_users.sql` | Creates the DB (including snapshot settings), logins, users, roles, and schema `app` | Idempotent |
| `02_create_tables.sql` | Creates tables (existing tables are dropped and recreated) and restricts read access for the web role | **Deletes data** |
| `03_insert_data.sql` | Initial data (admin user, category "Uncategorized", sample post) | Only right after 02 |
| `04_create_functions.sql` | Functions (inline TVFs) | Idempotent (`CREATE OR ALTER`) |
| `05_create_procedures.sql` | Stored procedures | Idempotent (`CREATE OR ALTER`) |
| `setup.sh` | Runs the above in order with sqlcmd | |
| `sqlcmd.sh` | Invokes sqlcmd (connection env vars, using sqlcmd inside a Docker container). Sourced by each script | |
| `tests/` | tSQLt unit tests (see "Unit tests" below) | |

## Users and schema

| Name | Type | Role |
|---|---|---|
| `app_owner` | **User without login** (`WITHOUT LOGIN`) | Owner of schema `app`. Default schema `app`. Scripts 02–05 run with `EXECUTE AS USER = 'app_owner'`, so the source does not need `app.` prefixes. |
| `app_reader` | **User without login** (`WITHOUT LOGIN`) | Default schema `app`. **SELECT and EXECUTE only** on schema `app` (no insert, update, delete, or DDL). Used in unit tests when calling the stored procedure under test (see "Unit tests" below). `app_owner` has IMPERSONATE permission on this user. |
| `app_web_role` | Database role | For the web app. **SELECT and EXECUTE** on schema `app`. Has no insert/update/delete permission on tables; writes happen only through stored procedures (ownership chaining). The `users.password_hash` column and the `sessions` table cannot be read directly (read them via `user_get_auth` / `session_get_user`). |
| `app_writer_role` | Database role | For web apps that write tables directly (`hrr` / `persistent` / `beam` in `../server`). A member of `app_web_role`, so it inherits its permissions and DENYs as-is, plus **INSERT / UPDATE / DELETE** on `users` / `categories` / `posts` / `post_categories`. Cannot write `sessions` (stored procedures only). |
| `$(APP_LOGIN)` (default `wp_like_web`) | Login + user | Connection for the Haskell server (`mssql-simple` / `hdbc` in `../server`). Default schema `app`, member of `app_web_role`. You can write `EXEC post_create ...` or `SELECT * FROM fn_post_rows() WHERE ...` without `app.`. |
| `$(WRITER_LOGIN)` (default `wp_like_writer`) | Login + user | Connection for backends that write tables directly (`hrr` / `persistent` / `beam`). Default schema `app`, member of `app_writer_role`. Created only when `WRITER_PASSWORD` is specified. |

Web app policy:

- **Inserts, updates, and deletes go through stored procedures** (`EXEC user_create ...`, etc.). For `app_web_role`, direct writes to tables are prohibited by permissions.
- However, as an example of writing through a library such as an ORM, `app_writer_role` is allowed to write directly to tables other than `sessions`. In that case, the input validation and business rules done by the stored procedures are done on the app side (`WpLike.Rules` in `../server/core`).
- **Password hash verification and sessions go through stored procedures for both roles** (`user_get_auth`, `session_*`).
- **Reads may use either stored procedures or direct SELECT**. To get consistent row shapes, SELECT from `fn_user_rows()` / `fn_post_rows()`.

> The DENY on the `password_hash` column is column-level, so `SELECT * FROM users` is also denied. When the web app reads users directly, list the columns explicitly or use `fn_user_rows()`.
> Recreating a table also removes its DENY, so the DENY is applied in `02_create_tables.sql` right after the table is created.

## Isolation level (READ_COMMITTED_SNAPSHOT / ALLOW_SNAPSHOT_ISOLATION)

Both are turned ON in `01_create_users.sql`.

- **READ_COMMITTED_SNAPSHOT ON** — The default stays READ COMMITTED, but reads take no shared locks and read the most recently committed version.
  - Reads and writes do not wait on each other (SELECTing a row being written returns immediately).
  - No need for hints like `NOLOCK` or retry logic for reads.
  - Direct SELECTs from the web app never block admin-panel updates.
- **ALLOW_SNAPSHOT_ISOLATION ON** — When multiple SELECTs should read data as of the same point in time, the Haskell side can write:

  ```sql
  SET TRANSACTION ISOLATION LEVEL SNAPSHOT;
  BEGIN TRAN;  -- e.g. read the post list and category list as of the same point in time
  EXEC post_list_published ...;
  EXEC category_list;
  COMMIT;
  ```

Where lock hints remain:

- Only the "last active admin" check in `user_update` and `user_delete` reads with `UPDLOCK, HOLDLOCK`, and the procedure sets `SET TRANSACTION ISOLATION LEVEL READ COMMITTED`.
- Reason: this is an invariant spanning multiple rows and cannot be guaranteed by reading versions alone (snapshot). If two admins are demoted at the same time, each sees "there is another admin" (write skew).
- Verified that even when the caller uses SNAPSHOT, one of them stops with 50005.
- Backends that write tables directly (`app_writer_role`) use libraries that cannot express lock hints, so before the check they UPDATE the active admin rows without changing values (`SET role = role`) to take exclusive locks. This also mutually waits with the stored procedures' `UPDLOCK, HOLDLOCK`.

Uniqueness (login name, slug, etc.) remains two-layered: a pre-check (50002) and a unique constraint. When the same value is registered concurrently, it can occasionally slip past the pre-check and hit a constraint violation (2627). The Haskell side treats 2627 / 2601 as "duplicate", the same as 50002.

## Unit tests (tSQLt)

`tests/` contains unit tests for the stored procedures and functions. Install tSQLt only in a test DB and run them there.

```bash
export SQLCMDSERVER=localhost SQLCMDUSER=sa SQLCMDPASSWORD='...'
./setup.sh                    # build the DB
tests/install_tsqlt.sh        # install tSQLt (downloaded from tsqlt.org; first time only)
tests/run_tests.sh            # load the tests and run them all (exit code 1 on any failure)
tests/run_tests.sh test_posts # run a specific test class
```

| File | Contents |
|---|---|
| `install_tsqlt.sh` | Installs tSQLt. Runs the official `PrepareServer.sql` (enables CLR and the signing key; server-wide) and `tSQLt.class.sql`, then grants permissions to `app_owner` with `00_grant_tsqlt.sql` |
| `run_tests.sh` | Loads `01_test_util.sql` and `NN_test_*.sql`, and runs `tSQLt.RunAll` as `app_owner` |
| `01_test_util.sql` | Shared helpers (schema `test_util`). Table types that receive result sets, helpers for FakeTable and test data setup |
| `10_test_functions.sql` | `fn_is_valid_slug` / `fn_can_edit_post` / `fn_user_rows` / `fn_post_rows` |
| `20_test_users.sql` | `user_*` and handling of the caller's transaction |
| `30_test_sessions.sql` | `session_*` |
| `40_test_categories.sql` | `category_*` |
| `50_test_posts.sql` | `post_*` |
| `60_test_security.sql` | Permissions of `app_reader`, `app_web_role`, `app_writer_role` |

### How to write tests

Tests run as `app_owner` and switch to `app_reader` only when calling the code under test.

```sql
CREATE PROCEDURE test_posts.[test post_create links the given categories once each]
AS
BEGIN
    -- Setup stays as app_owner (test_util.fake_tables already done in SetUp)
    DECLARE @author int = ...;
    DECLARE @actual test_util.post_row;          -- result set type

    EXECUTE AS USER = N'app_reader';             -- switch only for the call under test
    INSERT INTO @actual EXEC app.post_create @author, N'記事', 'post', @category_ids = N'[2,3,2]';
    REVERT;

    -- Verify after switching back to app_owner
    SELECT ... INTO #actual FROM app.post_categories ...;
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
```

In tests that expect an error, call `ExpectException` before switching. Even if `REVERT` is never reached, `EXECUTE AS` is automatically reverted when the test procedure exits.

```sql
EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50004;
EXECUTE AS USER = N'app_reader';
EXEC app.post_update @other, @post, N'乗っ取り', 'post';
```

### Notes (verified with SQL Server 2022 + tSQLt 1.0.8083)

- **Use the `app.` prefix in test code.** Unqualified names inside a procedure are resolved against the calling user's default schema (app) for `EXEC proc` and dynamic SQL, but table and function references (`FROM users`, `FROM fn_user_rows()`) only search the procedure's own schema and dbo. Tests live in a schema separate from app (the test class), so write `app.users` etc.
- **Write test names in ASCII.** tSQLt 1.0.8083 cannot handle non-ASCII test names. Put Japanese descriptions in comments.
- **The result set types (`test_util.*_row`) are also the "row shape" contract with the Haskell side.** If a stored procedure's columns drift, `INSERT ... EXEC` fails. When you change columns, update the types too.
- **Use FakeTable keeping IDENTITY and DEFAULT** (`test_util.fake_tables`). UNIQUE / CHECK / FK are removed, so only tests that verify cascading deletes restore the FK with `tSQLt.ApplyConstraint`.
- **Do not create expected-value tables with `SELECT TOP (0) * INTO`.** If they include IDENTITY columns (`user_id`, `seq`, etc.), the IDENTITY property is copied too and INSERT fails. Use `CREATE TABLE`.
- **Inside an uncommittable transaction, `EXECUTE AS` / `REVERT` themselves raise an error (3930).** You cannot write a test that `REVERT`s after catching a stored procedure error with TRY/CATCH. Such tests (verifying handling of the caller's transaction) call as `app_owner`.
- **When inserting string columns from catalog views into `#actual`, add `COLLATE DATABASE_DEFAULT`.** Their collation differs from the DB's.

## How to run

```bash
export SQLCMDSERVER=localhost SQLCMDUSER=sa SQLCMDPASSWORD='...'   # sysadmin
export APP_PASSWORD='...'                                           # password for the app login
export WRITER_PASSWORD='...'                                        # password for the direct-write login (not created if omitted)
./setup.sh             # everything (data is deleted)
./setup.sh routines    # update only functions and stored procedures (data is kept)
```

Other environment variables: `DB_NAME` (default `wp_like`), `APP_LOGIN` (default `wp_like_web`), `WRITER_LOGIN` (default `wp_like_writer`),
`ADMIN_PASSWORD_HASH` (default is the bcrypt hash of the password `admin`; **always change it before going to production**).
When connecting to a server with a self-signed certificate using the ODBC sqlcmd (mssql-tools18), use `SQLCMD_OPTS=-C`.
If sqlcmd is not on the PATH, set its path in `SQLCMD`.

### When the host has no sqlcmd (using sqlcmd inside a Docker container)

If you set `SQLCMD_CONTAINER` to the SQL Server container name, the sqlcmd inside the container
(`/opt/mssql-tools18/bin/sqlcmd`) is used via `docker exec`. SQL files are read on the host and passed via standard input,
so there is no need to mount files into the container. The same applies to `tests/install_tsqlt.sh` and `tests/run_tests.sh`.

```bash
docker run -d --name mssql -e ACCEPT_EULA=Y -e 'MSSQL_SA_PASSWORD=Sa_Passw0rd!' \
  -p 1433:1433 mcr.microsoft.com/mssql/server:2022-latest

SQLCMD_CONTAINER=mssql SQLCMDPASSWORD='Sa_Passw0rd!' APP_PASSWORD='Web_Passw0rd!' WRITER_PASSWORD='Writer_Passw0rd!' ./setup.sh
```

- `SQLCMDSERVER` is the connection target as seen from inside the container (the default `localhost` is fine).
- `SQLCMD_OPTS` defaults to `-C` (trust self-signed certificates). `SQLCMD` changes the path inside the container
  (`/opt/mssql-tools/bin/sqlcmd` for older images). For podman etc., use `DOCKER=podman`.
- Shell aliases (`alias sqlcmd='docker exec ...'`) are not used inside scripts, so use this method instead.

Requires SQL Server 2017 or later (uses `TRIM`, `CREATE OR ALTER`, `OPENJSON`). Verified on SQL Server 2022.

## Tables

```
users ─┬─< sessions
       └─< posts >─< post_categories >─ categories
```

- **users** — `role` is `admin` (full access) / `editor` (edit all posts, manage categories) / `author` (own posts only). `password_hash` is a PHC string such as bcrypt (hashing is done on the Haskell side).
- **sessions** — `session_id` is the **SHA-256 (binary(32))** of the cookie's random token. The token itself is not stored.
- **posts** — `status` is `draft` / `published` / `private`. Posts that are `published` and have `published_at <= now` are shown on the public site (a future date/time makes it a scheduled post). `slug` is `[a-z0-9-]`.
- **categories** / **post_categories** — Flat (non-hierarchical) categories. A post with no category specified gets "Uncategorized" (`uncategorized`).

All dates and times are UTC `datetime2(3)`.

## Mapping to Haskell (mssql-simple)

Column types are limited to those mssql-simple (ms-tds) can handle.
The following is the mapping used when receiving stored procedure results with mssql-simple (`../server/mssql-simple`).
The other backends (HDBC-mssql, HRR, persistent-mssql, beam-mssql) SELECT tables directly and can read varchar as `Text` (`String`) as well (`../server/README.md`).

| SQL Server | Haskell |
|---|---|
| `int` | `Int` |
| `bit` | `Bool` |
| `nvarchar(n)` / `nvarchar(max)` | `Text` |
| `varchar(n)` | `ByteString` (cannot be converted to `Text`; the server converts it to `Text` as ASCII) |
| `datetime2(3)` | `UTCTime` |
| `binary(32)` | `ByteString` |
| Nullable column | `Maybe a` |

- Results are returned as zero or one result set (no output parameters or return values).
- Row shapes are defined in one place, `fn_user_rows` / `fn_post_rows`. FromRow receives columns by position, so when changing columns, keep these and the Haskell records in sync.
- List procedures add `total_count` (total count without paging) as the last column.
- `categories_json` is a JSON string of the form `[{"category_id":1,"name":"Uncategorized","slug":"uncategorized"}]` (decoded with aeson).
- The stored procedure argument `@category_ids` is a JSON array string `'[1,2]'`.

## Stored procedures

| Name | Arguments | Returns |
|---|---|---|
| `user_create` | login_name, email, display_name, password_hash, role | user row |
| `user_update` | user_id, email, display_name, role, is_active | user row |
| `user_set_password` | user_id, password_hash | nothing (deletes all of the user's sessions) |
| `user_get` | user_id | user row |
| `user_get_auth` | login (login name or email) | user row + password_hash |
| `user_list` | offset, limit | user rows + total_count |
| `user_delete` | user_id, reassign_to_user_id | nothing (a reassignment target is required if the user has posts) |
| `session_create` | session_id, user_id, ttl_minutes (default 14 days) | expires_at |
| `session_get_user` | session_id | user row + expires_at (0 rows if invalid) |
| `session_delete` | session_id | nothing |
| `session_delete_user` | user_id | nothing (deletes all of the user's sessions; used by backends that write tables directly when deactivating a user or resetting a password) |
| `session_purge_expired` | — | nothing |
| `category_list` | — | category rows + post_count, published_post_count |
| `category_create` | name, slug, description | category row |
| `category_update` | category_id, name, slug, description | category row (the slug of "Uncategorized" cannot be changed: 50005) |
| `category_delete` | category_id | nothing ("Uncategorized" cannot be deleted: 50005) |
| `post_create` | actor_user_id, title, slug, excerpt, content, status, published_at, category_ids | post row |
| `post_update` | actor_user_id, post_id, title, slug, excerpt, content, status, published_at, category_ids (unchanged if NULL) | post row |
| `post_delete` | actor_user_id, post_id | nothing |
| `post_get` | post_id | post row (any status; for the admin panel) |
| `post_get_published` | slug | post row (published only) |
| `post_list` | status, author_id, category_id, search, offset, limit | post rows + total_count (for the admin panel) |
| `post_list_published` | category_slug, offset, limit | post rows + total_count (public site) |

### Transactions

- Stored procedures that write start their own transaction.
- If the caller has already started a transaction, they use a savepoint instead of nesting and do not roll back the outer transaction (`@@TRANCOUNT` is the same before and after the call).
  - This lets Haskell call multiple stored procedures together in one transaction. The tSQLt tests also rely on this.
- Because `XACT_ABORT ON` is set, an error also makes the outer transaction uncommittable. In that case the caller performs the rollback.

### Permission checks

- Editing and deleting posts is also checked on the DB side (`fn_can_edit_post`: admin / editor for all posts, author for own posts only).
- Permissions for user management (admin only) and category management (admin / editor) are checked on the app side.
- The last active admin cannot be demoted, deactivated, or deleted.

### Error numbers

Business errors are returned with `THROW`. The Haskell side distinguishes them by error number.

| Number | Meaning |
|---|---|
| 50001 | Invalid input |
| 50002 | Duplicate (login name, email, slug, category name) |
| 50003 | Target does not exist |
| 50004 | No permission |
| 50005 | State conflict (last admin, deleting a user who has posts, deleting or changing the slug of the "Uncategorized" category, etc.) |
