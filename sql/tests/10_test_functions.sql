/*
 * 10_test_functions.sql
 *   Unit tests for functions (test class test_functions)
 *
 *   Tests run as app_owner and switch to app_reader only where the code under test is called.
 *   Test names are written in ASCII (tSQLt 1.0.8083 cannot handle non-ASCII test names).
 */
:on error exit
SET NOCOUNT ON;
GO

USE [$(DB_NAME)];
GO

EXECUTE AS USER = N'app_owner';
GO

EXEC tSQLt.NewTestClass N'test_functions';
GO

CREATE PROCEDURE test_functions.SetUp
AS
BEGIN
    EXEC test_util.fake_tables;
END;
GO

/* ---------------------------------------------------------------------------
 * fn_is_valid_slug
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_functions.[test fn_is_valid_slug accepts lowercase letters digits and hyphens]
AS
BEGIN
    CREATE TABLE #cases (slug varchar(200));
    INSERT INTO #cases VALUES ('a'), ('hello-world'), ('a1-b2-c3'), ('2026'), (REPLICATE('a', 200));

    CREATE TABLE #actual (slug varchar(200), is_valid bit);

    EXECUTE AS USER = N'app_reader';
    INSERT INTO #actual (slug, is_valid)
    SELECT c.slug, f.is_valid FROM #cases AS c CROSS APPLY app.fn_is_valid_slug(c.slug) AS f;
    REVERT;

    SELECT slug, CAST(1 AS bit) AS is_valid INTO #expected FROM #cases;
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_functions.[test fn_is_valid_slug rejects invalid slugs]
AS
BEGIN
    CREATE TABLE #cases (slug varchar(200) NULL);
    INSERT INTO #cases VALUES
        (NULL), (''), ('Hello'), ('a b'), ('abc '), (' abc'), ('-a'), ('a-'), ('a--b'),
        ('a_b'), ('a.b'), ('a/b'), (CAST(N'日本語' AS varchar(200)));

    CREATE TABLE #actual (slug varchar(200) NULL, is_valid bit);

    EXECUTE AS USER = N'app_reader';
    INSERT INTO #actual (slug, is_valid)
    SELECT c.slug, f.is_valid FROM #cases AS c CROSS APPLY app.fn_is_valid_slug(c.slug) AS f;
    REVERT;

    SELECT slug, CAST(0 AS bit) AS is_valid INTO #expected FROM #cases;
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

/* ---------------------------------------------------------------------------
 * fn_can_edit_post
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_functions.[test fn_can_edit_post decides by role and authorship]
AS
BEGIN
    DECLARE @admin int, @editor int, @author int, @other int, @inactive_admin int, @inactive_author int;
    DECLARE @own_post int, @inactive_own_post int;

    EXEC test_util.add_user N'admin',           'admin',  1, @admin OUTPUT;
    EXEC test_util.add_user N'editor',          'editor', 1, @editor OUTPUT;
    EXEC test_util.add_user N'author',          'author', 1, @author OUTPUT;
    EXEC test_util.add_user N'other',           'author', 1, @other OUTPUT;
    EXEC test_util.add_user N'inactive_admin',  'admin',  0, @inactive_admin OUTPUT;
    EXEC test_util.add_user N'inactive_author', 'author', 0, @inactive_author OUTPUT;
    EXEC test_util.add_post @author, 'own-post', @post_id = @own_post OUTPUT;
    EXEC test_util.add_post @inactive_author, 'inactive-own-post', @post_id = @inactive_own_post OUTPUT;

    CREATE TABLE #cases (label varchar(40), user_id int, post_id int, expected bit);
    INSERT INTO #cases VALUES
        ('admin / other user''s post',  @admin,           @own_post,          1),
        ('editor / other user''s post', @editor,          @own_post,          1),
        ('author / own post',           @author,          @own_post,          1),
        ('author / other user''s post', @other,           @own_post,          0),
        ('inactive admin',              @inactive_admin,  @own_post,          0),
        ('inactive author / own post',  @inactive_author, @inactive_own_post, 0),
        ('nonexistent user',            999,              @own_post,          0),
        ('author / nonexistent post',   @author,          999,                0);

    CREATE TABLE #actual (label varchar(40), can_edit bit);

    EXECUTE AS USER = N'app_reader';
    INSERT INTO #actual (label, can_edit)
    SELECT c.label, f.can_edit FROM #cases AS c CROSS APPLY app.fn_can_edit_post(c.user_id, c.post_id) AS f;
    REVERT;

    SELECT label, expected AS can_edit INTO #expected FROM #cases;
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

/* ---------------------------------------------------------------------------
 * fn_user_rows / fn_post_rows
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_functions.[test fn_user_rows does not expose password_hash]
AS
BEGIN
    IF EXISTS (SELECT 1 FROM sys.columns
               WHERE object_id = OBJECT_ID(N'app.fn_user_rows') AND name = N'password_hash')
        EXEC tSQLt.Fail N'fn_user_rows must not expose password_hash.';
END;
GO

CREATE PROCEDURE test_functions.[test fn_post_rows returns author name and categories as JSON ordered by name]
AS
BEGIN
    DECLARE @author int, @post int, @bare_post int, @c_tech int, @c_life int;
    EXEC test_util.add_user N'author', @user_id = @author OUTPUT;
    EXEC test_util.add_post @author, 'with-categories', @post_id = @post OUTPUT;
    EXEC test_util.add_post @author, 'without-category', @post_id = @bare_post OUTPUT;
    EXEC test_util.add_category N'技術', 'tech', @c_tech OUTPUT;
    EXEC test_util.add_category N'Life', 'life', @c_life OUTPUT;
    EXEC test_util.link @post, @c_tech;
    EXEC test_util.link @post, @c_life;

    CREATE TABLE #actual (slug varchar(200), author_display_name nvarchar(100), categories_json nvarchar(max));

    EXECUTE AS USER = N'app_reader';
    INSERT INTO #actual
    SELECT slug, author_display_name, categories_json FROM app.fn_post_rows();
    REVERT;

    CREATE TABLE #expected (slug varchar(200), author_display_name nvarchar(100), categories_json nvarchar(max));
    INSERT INTO #expected VALUES
        ('with-categories', N'name of author',
         CONCAT(N'[{"category_id":', @c_life, N',"name":"Life","slug":"life"},',
                N'{"category_id":', @c_tech, N',"name":"技術","slug":"tech"}]')),
        ('without-category', N'name of author', N'[]');

    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

REVERT;
GO
