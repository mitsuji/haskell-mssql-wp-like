/*
 * 01_test_util.sql
 *   Shared test helpers (schema test_util)
 *
 *   - Table types that receive stored procedure result sets
 *       DECLARE @actual test_util.user_row;
 *       INSERT INTO @actual EXEC app.user_get @user_id = 1;
 *     Type columns are in the same order as the result sets in ../05_create_procedures.sql.
 *     = They are also the "row shape" contract with the Haskell side (mssql-simple FromRow);
 *       if the columns drift, tests fail at INSERT ... EXEC.
 *     seq in the list types is the order rows were received (IDENTITY, auto-numbered by INSERT ... EXEC).
 *   - Helpers for FakeTable and inserting test data
 *
 *   Tests live in other schemas, so tables, functions, and stored procedures are written with app.
 *   (unqualified table references in a module only search that module's schema and dbo).
 *
 *   sqlcmd variables: DB_NAME
 */
:on error exit
SET NOCOUNT ON;
GO

USE [$(DB_NAME)];
GO

EXECUTE AS USER = N'app_owner';
GO

-- Test classes reference types in this schema, so drop the test classes first and then recreate
DECLARE @class sysname;
DECLARE classes CURSOR LOCAL FAST_FORWARD FOR SELECT Name FROM tSQLt.TestClasses;
OPEN classes;
FETCH NEXT FROM classes INTO @class;
WHILE @@FETCH_STATUS = 0
BEGIN
    EXEC tSQLt.DropClass @class;
    FETCH NEXT FROM classes INTO @class;
END;
CLOSE classes;
DEALLOCATE classes;

IF SCHEMA_ID(N'test_util') IS NOT NULL
    EXEC tSQLt.DropClass N'test_util';
GO

CREATE SCHEMA test_util;
GO

-- Allow the types to be used to receive results when calling the code under test as app_reader
GRANT REFERENCES, EXECUTE ON SCHEMA::test_util TO app_reader;
GO

/* ===========================================================================
 * Result set types
 * ======================================================================== */

-- fn_user_rows columns
CREATE TYPE test_util.user_row AS TABLE (
    user_id      int,
    login_name   nvarchar(60),
    email        nvarchar(254),
    display_name nvarchar(100),
    role         varchar(20),
    is_active    bit,
    created_at   datetime2(3),
    updated_at   datetime2(3)
);
GO

-- user_list
CREATE TYPE test_util.user_list_row AS TABLE (
    user_id      int,
    login_name   nvarchar(60),
    email        nvarchar(254),
    display_name nvarchar(100),
    role         varchar(20),
    is_active    bit,
    created_at   datetime2(3),
    updated_at   datetime2(3),
    total_count  int,
    seq          int IDENTITY(1,1)
);
GO

-- user_get_auth
CREATE TYPE test_util.user_auth_row AS TABLE (
    user_id       int,
    login_name    nvarchar(60),
    email         nvarchar(254),
    display_name  nvarchar(100),
    role          varchar(20),
    is_active     bit,
    created_at    datetime2(3),
    updated_at    datetime2(3),
    password_hash varchar(255)
);
GO

-- session_get_user
CREATE TYPE test_util.session_user_row AS TABLE (
    user_id      int,
    login_name   nvarchar(60),
    email        nvarchar(254),
    display_name nvarchar(100),
    role         varchar(20),
    is_active    bit,
    created_at   datetime2(3),
    updated_at   datetime2(3),
    expires_at   datetime2(3)
);
GO

-- session_create
CREATE TYPE test_util.expires_row AS TABLE (
    expires_at datetime2(3)
);
GO

-- fn_post_rows columns
CREATE TYPE test_util.post_row AS TABLE (
    post_id             int,
    author_id           int,
    author_display_name nvarchar(100),
    title               nvarchar(200),
    slug                varchar(200),
    excerpt             nvarchar(1000),
    content             nvarchar(max),
    status              varchar(20),
    published_at        datetime2(3),
    created_at          datetime2(3),
    updated_at          datetime2(3),
    categories_json     nvarchar(max)
);
GO

-- post_list / post_list_published
CREATE TYPE test_util.post_list_row AS TABLE (
    post_id             int,
    author_id           int,
    author_display_name nvarchar(100),
    title               nvarchar(200),
    slug                varchar(200),
    excerpt             nvarchar(1000),
    content             nvarchar(max),
    status              varchar(20),
    published_at        datetime2(3),
    created_at          datetime2(3),
    updated_at          datetime2(3),
    categories_json     nvarchar(max),
    total_count         int,
    seq                 int IDENTITY(1,1)
);
GO

-- category_create / category_update
CREATE TYPE test_util.category_row AS TABLE (
    category_id int,
    name        nvarchar(100),
    slug        varchar(200),
    description nvarchar(1000),
    created_at  datetime2(3),
    updated_at  datetime2(3)
);
GO

-- category_list
CREATE TYPE test_util.category_list_row AS TABLE (
    category_id          int,
    name                 nvarchar(100),
    slug                 varchar(200),
    description          nvarchar(1000),
    created_at           datetime2(3),
    updated_at           datetime2(3),
    post_count           int,
    published_post_count int,
    seq                  int IDENTITY(1,1)
);
GO

/* ===========================================================================
 * Helpers
 * ======================================================================== */

------------------------------------------------------------------------------
-- fake_tables : replaces all app tables with empty fake tables
--   IDENTITY and DEFAULT are kept (the stored procedures rely on SCOPE_IDENTITY and default values).
--   Constraints (UNIQUE / CHECK / FK) are removed, so tests that need them call tSQLt.ApplyConstraint.
------------------------------------------------------------------------------
CREATE PROCEDURE test_util.fake_tables
AS
BEGIN
    EXEC tSQLt.FakeTable N'app.users',           @Identity = 1, @Defaults = 1;
    EXEC tSQLt.FakeTable N'app.sessions',        @Identity = 1, @Defaults = 1;
    EXEC tSQLt.FakeTable N'app.categories',      @Identity = 1, @Defaults = 1;
    EXEC tSQLt.FakeTable N'app.posts',           @Identity = 1, @Defaults = 1;
    EXEC tSQLt.FakeTable N'app.post_categories', @Identity = 1, @Defaults = 1;
END;
GO

------------------------------------------------------------------------------
-- add_user : inserts one user and returns user_id
--   email / display_name are derived from login_name
------------------------------------------------------------------------------
CREATE PROCEDURE test_util.add_user
    @login_name nvarchar(60),
    @role       varchar(20) = 'author',
    @is_active  bit         = 1,
    @user_id    int         = NULL OUTPUT
AS
BEGIN
    INSERT INTO app.users (login_name, email, display_name, password_hash, role, is_active)
    VALUES (@login_name, @login_name + N'@example.com', N'name of ' + @login_name,
            'hash-of-' + CAST(@login_name AS varchar(60)), @role, @is_active);
    SET @user_id = SCOPE_IDENTITY();
END;
GO

------------------------------------------------------------------------------
-- add_category : inserts one category and returns category_id
------------------------------------------------------------------------------
CREATE PROCEDURE test_util.add_category
    @name        nvarchar(100),
    @slug        varchar(200),
    @category_id int = NULL OUTPUT
AS
BEGIN
    INSERT INTO app.categories (name, slug) VALUES (@name, @slug);
    SET @category_id = SCOPE_IDENTITY();
END;
GO

------------------------------------------------------------------------------
-- add_post : inserts one post and returns post_id
--   @published_days : publish date/time as "days from now" (negative = past, NULL = not set)
------------------------------------------------------------------------------
CREATE PROCEDURE test_util.add_post
    @author_id      int,
    @slug           varchar(200),
    @status         varchar(20)   = 'draft',
    @published_days int           = NULL,
    @title          nvarchar(200) = NULL,
    @content        nvarchar(max) = N'',
    @post_id        int           = NULL OUTPUT
AS
BEGIN
    INSERT INTO app.posts (author_id, title, slug, content, status, published_at)
    VALUES (@author_id, ISNULL(@title, N'title of ' + CAST(@slug AS nvarchar(200))), @slug, @content, @status,
            CASE WHEN @published_days IS NULL THEN NULL
                 ELSE DATEADD(DAY, @published_days, SYSUTCDATETIME()) END);
    SET @post_id = SCOPE_IDENTITY();
END;
GO

------------------------------------------------------------------------------
-- link : attaches a category to a post
------------------------------------------------------------------------------
CREATE PROCEDURE test_util.link
    @post_id     int,
    @category_id int
AS
BEGIN
    INSERT INTO app.post_categories (post_id, category_id) VALUES (@post_id, @category_id);
END;
GO

REVERT;
GO

PRINT N'01_test_util: done';
GO
