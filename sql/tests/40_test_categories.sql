/*
 * 40_test_categories.sql
 *   Unit tests for the category stored procedures (test class test_categories)
 *
 *   Tests run as app_owner and switch to app_reader only where the code under test is called.
 */
:on error exit
SET NOCOUNT ON;
GO

USE [$(DB_NAME)];
GO

EXECUTE AS USER = N'app_owner';
GO

EXEC tSQLt.NewTestClass N'test_categories';
GO

CREATE PROCEDURE test_categories.SetUp
AS
BEGIN
    EXEC test_util.fake_tables;
END;
GO

/* ---------------------------------------------------------------------------
 * category_create
 * ------------------------------------------------------------------------ */

-- Trims whitespace around the name and stores an empty description as NULL
CREATE PROCEDURE test_categories.[test category_create inserts a category and returns the row]
AS
BEGIN
    DECLARE @actual test_util.category_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.category_create N' 技術 ', 'tech', N'  ';
    REVERT;

    SELECT name, slug, description INTO #actual FROM @actual;
    CREATE TABLE #expected (name nvarchar(100), slug varchar(200), description nvarchar(1000));
    INSERT INTO #expected VALUES (N'技術', 'tech', NULL);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';

    SELECT name, slug, description INTO #stored FROM app.categories;
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#stored';
END;
GO

CREATE PROCEDURE test_categories.[test category_create rejects an invalid slug]
AS
BEGIN
    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.category_create N'技術', 'Tech News';
END;
GO

CREATE PROCEDURE test_categories.[test category_create rejects a blank name]
AS
BEGIN
    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.category_create N' ', 'tech';
END;
GO

CREATE PROCEDURE test_categories.[test category_create rejects a duplicate name]
AS
BEGIN
    EXEC test_util.add_category N'技術', 'tech';

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50002;
    EXECUTE AS USER = N'app_reader';
    EXEC app.category_create N'技術', 'tech2';
END;
GO

CREATE PROCEDURE test_categories.[test category_create rejects a duplicate slug]
AS
BEGIN
    EXEC test_util.add_category N'技術', 'tech';

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50002;
    EXECUTE AS USER = N'app_reader';
    EXEC app.category_create N'テクノロジー', 'tech';
END;
GO

/* ---------------------------------------------------------------------------
 * category_update
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_categories.[test category_update changes the category and returns the row]
AS
BEGIN
    DECLARE @id int, @actual test_util.category_row;
    EXEC test_util.add_category N'技術', 'tech', @id OUTPUT;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.category_update @id, N'テクノロジー', 'technology', N'説明';
    REVERT;

    SELECT category_id, name, slug, description INTO #actual FROM @actual;
    CREATE TABLE #expected (category_id int, name nvarchar(100), slug varchar(200), description nvarchar(1000));
    INSERT INTO #expected VALUES (@id, N'テクノロジー', 'technology', N'説明');
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';

    SELECT category_id, name, slug, description INTO #stored FROM app.categories;
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#stored';
END;
GO

-- Keeping its own name and slug is not treated as a duplicate
CREATE PROCEDURE test_categories.[test category_update allows keeping its own name and slug]
AS
BEGIN
    DECLARE @id int, @actual test_util.category_row;
    EXEC test_util.add_category N'技術', 'tech', @id OUTPUT;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.category_update @id, N'技術', 'tech', N'説明だけ変更';
    REVERT;

    DECLARE @description nvarchar(1000) = (SELECT description FROM app.categories WHERE category_id = @id);
    EXEC tSQLt.AssertEqualsString N'説明だけ変更', @description;
END;
GO

-- The slug of "Uncategorized" cannot be changed (the default category for posts is looked up by slug)
CREATE PROCEDURE test_categories.[test category_update rejects changing the slug of uncategorized]
AS
BEGIN
    DECLARE @uncat int;
    EXEC test_util.add_category N'Uncategorized', 'uncategorized', @uncat OUTPUT;

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50005;
    EXECUTE AS USER = N'app_reader';
    EXEC app.category_update @uncat, N'Uncategorized', 'misc';
END;
GO

-- "Uncategorized" can still have its name and description changed
CREATE PROCEDURE test_categories.[test category_update allows renaming uncategorized]
AS
BEGIN
    DECLARE @uncat int, @actual test_util.category_row;
    EXEC test_util.add_category N'Uncategorized', 'uncategorized', @uncat OUTPUT;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.category_update @uncat, N'その他', 'uncategorized', N'説明';
    REVERT;

    DECLARE @name nvarchar(100), @slug varchar(200);
    SELECT @name = name, @slug = slug FROM app.categories WHERE category_id = @uncat;
    EXEC tSQLt.AssertEqualsString N'その他', @name;
    EXEC tSQLt.AssertEqualsString 'uncategorized', @slug;
END;
GO

CREATE PROCEDURE test_categories.[test category_update rejects a slug used by another category]
AS
BEGIN
    DECLARE @id int;
    EXEC test_util.add_category N'技術', 'tech', @id OUTPUT;
    EXEC test_util.add_category N'生活', 'life';

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50002;
    EXECUTE AS USER = N'app_reader';
    EXEC app.category_update @id, N'技術', 'life';
END;
GO

CREATE PROCEDURE test_categories.[test category_update rejects an unknown category]
AS
BEGIN
    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50003;
    EXECUTE AS USER = N'app_reader';
    EXEC app.category_update 999, N'技術', 'tech';
END;
GO

/* ---------------------------------------------------------------------------
 * category_delete
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_categories.[test category_delete deletes the category and cascades to post links]
AS
BEGIN
    DECLARE @author int, @post int, @tech int, @life int;
    EXEC test_util.add_user N'author', @user_id = @author OUTPUT;
    EXEC test_util.add_post @author, 'post', @post_id = @post OUTPUT;
    EXEC test_util.add_category N'技術', 'tech', @tech OUTPUT;
    EXEC test_util.add_category N'生活', 'life', @life OUTPUT;
    EXEC tSQLt.ApplyConstraint N'app.post_categories', N'fk_post_categories_category';
    EXEC test_util.link @post, @tech;
    EXEC test_util.link @post, @life;

    EXECUTE AS USER = N'app_reader';
    EXEC app.category_delete @tech;
    REVERT;

    SELECT post_id, category_id INTO #actual FROM app.post_categories;
    CREATE TABLE #expected (post_id int, category_id int);
    INSERT INTO #expected VALUES (@post, @life);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';

    IF EXISTS (SELECT 1 FROM app.categories WHERE category_id = @tech)
        EXEC tSQLt.Fail N'category was not deleted.';
END;
GO

CREATE PROCEDURE test_categories.[test category_delete rejects an unknown category]
AS
BEGIN
    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50003;
    EXECUTE AS USER = N'app_reader';
    EXEC app.category_delete 999;
END;
GO

-- "Uncategorized" is the default category for posts, so it cannot be deleted
CREATE PROCEDURE test_categories.[test category_delete rejects the uncategorized category]
AS
BEGIN
    DECLARE @uncat int;
    EXEC test_util.add_category N'Uncategorized', 'uncategorized', @uncat OUTPUT;

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50005;
    EXECUTE AS USER = N'app_reader';
    EXEC app.category_delete @uncat;
END;
GO

/* ---------------------------------------------------------------------------
 * category_list
 * ------------------------------------------------------------------------ */

-- Ordered by name. post_count counts all posts; published_post_count counts only published posts (publish date in the past)
CREATE PROCEDURE test_categories.[test category_list counts all and published posts ordered by name]
AS
BEGIN
    DECLARE @author int, @a int, @b int, @c int, @p1 int, @p2 int, @p3 int, @p4 int;
    EXEC test_util.add_user N'author', @user_id = @author OUTPUT;
    EXEC test_util.add_category N'B', 'b', @b OUTPUT;
    EXEC test_util.add_category N'A', 'a', @a OUTPUT;
    EXEC test_util.add_category N'C', 'c', @c OUTPUT;
    EXEC test_util.add_post @author, 'published', 'published', -1, @post_id = @p1 OUTPUT;
    EXEC test_util.add_post @author, 'scheduled', 'published', 1,  @post_id = @p2 OUTPUT;
    EXEC test_util.add_post @author, 'draft',     'draft',     NULL, @post_id = @p3 OUTPUT;
    EXEC test_util.add_post @author, 'private',   'private',   -1, @post_id = @p4 OUTPUT;
    EXEC test_util.link @p1, @a;
    EXEC test_util.link @p2, @a;
    EXEC test_util.link @p3, @a;
    EXEC test_util.link @p4, @b;
    EXEC test_util.link @p1, @b;

    DECLARE @list test_util.category_list_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @list EXEC app.category_list;
    REVERT;

    SELECT seq, name, post_count, published_post_count INTO #actual FROM @list;
    CREATE TABLE #expected (seq int, name nvarchar(100), post_count int, published_post_count int);
    INSERT INTO #expected VALUES (1, N'A', 3, 1), (2, N'B', 2, 1), (3, N'C', 0, 0);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

REVERT;
GO
