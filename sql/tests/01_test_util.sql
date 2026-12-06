/*
 * 01_test_util.sql
 *   テストの共通部品（スキーマ test_util）
 *
 *   - ストアドの結果セットを受け取るテーブル型
 *       DECLARE @actual test_util.user_row;
 *       INSERT INTO @actual EXEC app.user_get @user_id = 1;
 *     型の列は ../05_create_procedures.sql の結果セットと同じ並び。
 *     ＝ Haskell 側 (mssql-simple の FromRow) と結ぶ「行の形」の契約でもあり、
 *        列がずれるとテストが INSERT ... EXEC のところで失敗する。
 *     一覧用の型の seq は受け取った順番（IDENTITY。INSERT ... EXEC では自動採番）。
 *   - FakeTable とテストデータ投入のヘルパー
 *
 *   テストは別スキーマにあるので、テーブル・関数・ストアドは app. を付けて書く
 *   （モジュール内の非修飾のテーブル参照は、そのモジュールのスキーマと dbo しか探さない）。
 *
 *   sqlcmd 変数: DB_NAME
 */
:on error exit
SET NOCOUNT ON;
GO

USE [$(DB_NAME)];
GO

EXECUTE AS USER = N'app_owner';
GO

-- テストクラスがこのスキーマの型を参照しているので、先にテストクラスを消してから作り直す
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

-- テスト対象を app_reader で呼ぶときに、結果の受け取りに型を使えるようにする
GRANT REFERENCES, EXECUTE ON SCHEMA::test_util TO app_reader;
GO

/* ===========================================================================
 * 結果セットの型
 * ======================================================================== */

-- fn_user_rows の列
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

-- fn_post_rows の列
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
 * ヘルパー
 * ======================================================================== */

------------------------------------------------------------------------------
-- fake_tables : app のテーブルをすべて空の偽テーブルに差し替える
--   IDENTITY と DEFAULT は残す（ストアドが SCOPE_IDENTITY と既定値に頼っているため）。
--   制約（UNIQUE / CHECK / FK）は外れるので、必要なテストで tSQLt.ApplyConstraint する。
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
-- add_user : ユーザーを 1 件入れて user_id を返す
--   email / display_name は login_name から作る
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
-- add_category : カテゴリを 1 件入れて category_id を返す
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
-- add_post : 記事を 1 件入れて post_id を返す
--   @published_days : 公開日時を「今から何日後か」で指定（負なら過去、NULL なら未設定）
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
-- link : 記事にカテゴリを付ける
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
