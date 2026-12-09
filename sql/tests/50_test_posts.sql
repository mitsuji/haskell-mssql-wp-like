/*
 * 50_test_posts.sql
 *   Unit tests for the post stored procedures (test class test_posts)
 *
 *   Tests run as app_owner and switch to app_reader only where the code under test is called.
 *   SetUp creates users and categories (each test looks up IDs by name).
 */
:on error exit
SET NOCOUNT ON;
GO

USE [$(DB_NAME)];
GO

EXECUTE AS USER = N'app_owner';
GO

EXEC tSQLt.NewTestClass N'test_posts';
GO

CREATE PROCEDURE test_posts.SetUp
AS
BEGIN
    EXEC test_util.fake_tables;

    EXEC test_util.add_user N'admin',    'admin';
    EXEC test_util.add_user N'editor',   'editor';
    EXEC test_util.add_user N'author',   'author';
    EXEC test_util.add_user N'other',    'author';
    EXEC test_util.add_user N'inactive', 'author', 0;

    EXEC test_util.add_category N'Uncategorized', 'uncategorized';
    EXEC test_util.add_category N'技術',   'tech';
    EXEC test_util.add_category N'生活',   'life';
END;
GO

-- Small helper that looks up an ID by name (for this test class only)
CREATE FUNCTION test_posts.user_id_of (@login_name nvarchar(60))
RETURNS TABLE
AS
RETURN SELECT user_id FROM app.users WHERE login_name = @login_name;
GO

CREATE FUNCTION test_posts.category_id_of (@slug varchar(200))
RETURNS TABLE
AS
RETURN SELECT category_id FROM app.categories WHERE slug = @slug;
GO

/* ---------------------------------------------------------------------------
 * post_create
 * ------------------------------------------------------------------------ */

-- Defaults to draft. The author is the calling user; with no categories given, "Uncategorized"
CREATE PROCEDURE test_posts.[test post_create inserts a draft by the actor in uncategorized]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @uncategorized int = (SELECT category_id FROM test_posts.category_id_of('uncategorized'));
    DECLARE @actual test_util.post_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual
    EXEC app.post_create @actor_user_id = @author, @title = N' はじめての記事 ', @slug = 'first-post',
                         @excerpt = N'  ', @content = N'<p>本文</p>';
    REVERT;

    SELECT author_id, author_display_name, title, slug, excerpt, content, status, published_at, categories_json
    INTO #actual FROM @actual;
    CREATE TABLE #expected (author_id int, author_display_name nvarchar(100), title nvarchar(200),
                            slug varchar(200), excerpt nvarchar(1000), content nvarchar(max),
                            status varchar(20), published_at datetime2(3), categories_json nvarchar(max));
    INSERT INTO #expected VALUES
        (@author, N'name of author', N'はじめての記事', 'first-post', NULL, N'<p>本文</p>', 'draft', NULL,
         CONCAT(N'[{"category_id":', @uncategorized, N',"name":"Uncategorized","slug":"uncategorized"}]'));
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_posts.[test post_create sets published_at to now when publishing without a date]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @actual test_util.post_row;

    DECLARE @before datetime2(3) = SYSUTCDATETIME();
    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.post_create @author, N'公開', 'published-post', @status = 'published';
    REVERT;
    DECLARE @after datetime2(3) = SYSUTCDATETIME();

    DECLARE @published_at datetime2(3) = (SELECT published_at FROM app.posts WHERE slug = 'published-post');
    IF @published_at IS NULL OR @published_at NOT BETWEEN @before AND @after
        EXEC tSQLt.Fail N'published_at must be set to the current time.';
END;
GO

CREATE PROCEDURE test_posts.[test post_create keeps the given published_at]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @scheduled datetime2(3) = '2030-01-02T03:04:05.006';
    DECLARE @actual test_util.post_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual
    EXEC app.post_create @author, N'予約', 'scheduled-post', @status = 'published', @published_at = @scheduled;
    REVERT;

    DECLARE @published_at datetime2(3) = (SELECT published_at FROM app.posts WHERE slug = 'scheduled-post');
    EXEC tSQLt.AssertEquals @scheduled, @published_at;
END;
GO

-- category_ids is a JSON array. Duplicates are collapsed into one
CREATE PROCEDURE test_posts.[test post_create links the given categories once each]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @tech int = (SELECT category_id FROM test_posts.category_id_of('tech'));
    DECLARE @life int = (SELECT category_id FROM test_posts.category_id_of('life'));
    DECLARE @ids nvarchar(max) = CONCAT(N'[', @tech, N',', @life, N',', @tech, N']');
    DECLARE @actual test_util.post_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.post_create @author, N'記事', 'post', @category_ids = @ids;
    REVERT;

    SELECT pc.category_id INTO #actual
    FROM app.post_categories AS pc INNER JOIN app.posts AS p ON p.post_id = pc.post_id
    WHERE p.slug = 'post';
    CREATE TABLE #expected (category_id int);
    INSERT INTO #expected VALUES (@tech), (@life);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_posts.[test post_create rejects an unknown category]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50003;
    EXECUTE AS USER = N'app_reader';
    EXEC app.post_create @author, N'記事', 'post', @category_ids = N'[999]';
END;
GO

CREATE PROCEDURE test_posts.[test post_create rejects category_ids that are not JSON]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.post_create @author, N'記事', 'post', @category_ids = N'1,2';
END;
GO

CREATE PROCEDURE test_posts.[test post_create rejects an invalid slug]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.post_create @author, N'記事', 'My Post';
END;
GO

CREATE PROCEDURE test_posts.[test post_create rejects a duplicate slug]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    EXEC test_util.add_post @author, 'post';

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50002;
    EXECUTE AS USER = N'app_reader';
    EXEC app.post_create @author, N'記事', 'post';
END;
GO

CREATE PROCEDURE test_posts.[test post_create rejects an unknown status]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.post_create @author, N'記事', 'post', @status = 'trash';
END;
GO

CREATE PROCEDURE test_posts.[test post_create rejects a blank title]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.post_create @author, N'  ', 'post';
END;
GO

CREATE PROCEDURE test_posts.[test post_create rejects an inactive actor]
AS
BEGIN
    DECLARE @inactive int = (SELECT user_id FROM test_posts.user_id_of(N'inactive'));

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50004;
    EXECUTE AS USER = N'app_reader';
    EXEC app.post_create @inactive, N'記事', 'post';
END;
GO

/* ---------------------------------------------------------------------------
 * post_update
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_posts.[test post_update lets the author edit their own post]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @post int, @actual test_util.post_row;
    EXEC test_util.add_post @author, 'old-slug', @post_id = @post OUTPUT;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual
    EXEC app.post_update @author, @post, N'新タイトル', 'new-slug', N'抜粋', N'<p>新本文</p>', 'private';
    REVERT;

    SELECT post_id, title, slug, excerpt, content, status INTO #actual FROM app.posts;
    CREATE TABLE #expected (post_id int, title nvarchar(200), slug varchar(200), excerpt nvarchar(1000),
                            content nvarchar(max), status varchar(20));
    INSERT INTO #expected VALUES (@post, N'新タイトル', 'new-slug', N'抜粋', N'<p>新本文</p>', 'private');
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_posts.[test post_update rejects an author editing another author post]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @other int = (SELECT user_id FROM test_posts.user_id_of(N'other'));
    DECLARE @post int;
    EXEC test_util.add_post @author, 'post', @post_id = @post OUTPUT;

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50004;
    EXECUTE AS USER = N'app_reader';
    EXEC app.post_update @other, @post, N'乗っ取り', 'post';
END;
GO

CREATE PROCEDURE test_posts.[test post_update lets an editor edit any post]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @editor int = (SELECT user_id FROM test_posts.user_id_of(N'editor'));
    DECLARE @post int, @actual test_util.post_row;
    EXEC test_util.add_post @author, 'post', @post_id = @post OUTPUT;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.post_update @editor, @post, N'編集者が修正', 'post';
    REVERT;

    DECLARE @title nvarchar(200) = (SELECT title FROM app.posts WHERE post_id = @post);
    DECLARE @author_after int = (SELECT author_id FROM app.posts WHERE post_id = @post);
    EXEC tSQLt.AssertEqualsString N'編集者が修正', @title;
    EXEC tSQLt.AssertEquals @author, @author_after;   -- author does not change
END;
GO

CREATE PROCEDURE test_posts.[test post_update rejects an unknown post]
AS
BEGIN
    DECLARE @admin int = (SELECT user_id FROM test_posts.user_id_of(N'admin'));

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50003;
    EXECUTE AS USER = N'app_reader';
    EXEC app.post_update @admin, 999, N'タイトル', 'post';
END;
GO

CREATE PROCEDURE test_posts.[test post_update rejects a slug used by another post]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @post int;
    EXEC test_util.add_post @author, 'mine', @post_id = @post OUTPUT;
    EXEC test_util.add_post @author, 'taken';

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50002;
    EXECUTE AS USER = N'app_reader';
    EXEC app.post_update @author, @post, N'タイトル', 'taken';
END;
GO

-- If category_ids is NULL, categories are unchanged. If '[]', reset to "Uncategorized"
CREATE PROCEDURE test_posts.[test post_update keeps categories for null and resets to uncategorized for empty]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @tech int = (SELECT category_id FROM test_posts.category_id_of('tech'));
    DECLARE @uncategorized int = (SELECT category_id FROM test_posts.category_id_of('uncategorized'));
    DECLARE @kept int, @reset int, @actual test_util.post_row;
    EXEC test_util.add_post @author, 'kept', @post_id = @kept OUTPUT;
    EXEC test_util.add_post @author, 'reset', @post_id = @reset OUTPUT;
    EXEC test_util.link @kept, @tech;
    EXEC test_util.link @reset, @tech;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.post_update @author, @kept,  N'タイトル', 'kept',  @category_ids = NULL;
    INSERT INTO @actual EXEC app.post_update @author, @reset, N'タイトル', 'reset', @category_ids = N'[]';
    REVERT;

    SELECT post_id, category_id INTO #actual FROM app.post_categories;
    CREATE TABLE #expected (post_id int, category_id int);
    INSERT INTO #expected VALUES (@kept, @tech), (@reset, @uncategorized);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

-- Updating a published post without a date keeps the original publish date
CREATE PROCEDURE test_posts.[test post_update keeps the existing published_at]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @post int, @actual test_util.post_row;
    EXEC test_util.add_post @author, 'post', 'published', -10, @post_id = @post OUTPUT;
    DECLARE @original datetime2(3) = (SELECT published_at FROM app.posts WHERE post_id = @post);

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.post_update @author, @post, N'修正', 'post', @status = 'published';
    REVERT;

    DECLARE @published_at datetime2(3) = (SELECT published_at FROM app.posts WHERE post_id = @post);
    EXEC tSQLt.AssertEquals @original, @published_at;
END;
GO

/* ---------------------------------------------------------------------------
 * post_delete
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_posts.[test post_delete deletes the post and cascades to category links]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @tech int = (SELECT category_id FROM test_posts.category_id_of('tech'));
    DECLARE @deleted int, @kept int;
    EXEC test_util.add_post @author, 'deleted', @post_id = @deleted OUTPUT;
    EXEC test_util.add_post @author, 'kept', @post_id = @kept OUTPUT;
    EXEC tSQLt.ApplyConstraint N'app.post_categories', N'fk_post_categories_post';
    EXEC test_util.link @deleted, @tech;
    EXEC test_util.link @kept, @tech;

    EXECUTE AS USER = N'app_reader';
    EXEC app.post_delete @author, @deleted;
    REVERT;

    SELECT post_id INTO #posts FROM app.posts;
    SELECT post_id INTO #links FROM app.post_categories;
    CREATE TABLE #expected (post_id int);
    INSERT INTO #expected VALUES (@kept);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#posts';
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#links';
END;
GO

CREATE PROCEDURE test_posts.[test post_delete rejects an author deleting another author post]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @other int = (SELECT user_id FROM test_posts.user_id_of(N'other'));
    DECLARE @post int;
    EXEC test_util.add_post @author, 'post', @post_id = @post OUTPUT;

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50004;
    EXECUTE AS USER = N'app_reader';
    EXEC app.post_delete @other, @post;
END;
GO

CREATE PROCEDURE test_posts.[test post_delete rejects an unknown post]
AS
BEGIN
    DECLARE @admin int = (SELECT user_id FROM test_posts.user_id_of(N'admin'));

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50003;
    EXECUTE AS USER = N'app_reader';
    EXEC app.post_delete @admin, 999;
END;
GO

/* ---------------------------------------------------------------------------
 * post_get / post_get_published
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_posts.[test post_get returns a post of any status]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @draft int, @found test_util.post_row, @missing test_util.post_row;
    EXEC test_util.add_post @author, 'draft', 'draft', @post_id = @draft OUTPUT;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @found   EXEC app.post_get @draft;
    INSERT INTO @missing EXEC app.post_get 999;
    REVERT;

    DECLARE @slug varchar(200) = (SELECT slug FROM @found);
    EXEC tSQLt.AssertEqualsString 'draft', @slug;
    IF EXISTS (SELECT 1 FROM @missing)
        EXEC tSQLt.Fail N'post_get returned a row for an unknown post.';
END;
GO

-- Returns only currently published posts (status = published and publish date in the past)
CREATE PROCEDURE test_posts.[test post_get_published returns only visible posts]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    EXEC test_util.add_post @author, 'visible',   'published', -1;
    EXEC test_util.add_post @author, 'scheduled', 'published', 1;
    EXEC test_util.add_post @author, 'draft',     'draft';
    EXEC test_util.add_post @author, 'private',   'private', -1;

    DECLARE @visible test_util.post_row, @scheduled test_util.post_row,
            @draft test_util.post_row, @private test_util.post_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @visible   EXEC app.post_get_published 'visible';
    INSERT INTO @scheduled EXEC app.post_get_published 'scheduled';
    INSERT INTO @draft     EXEC app.post_get_published 'draft';
    INSERT INTO @private   EXEC app.post_get_published 'private';
    REVERT;

    DECLARE @slug varchar(200) = (SELECT slug FROM @visible);
    DECLARE @hidden int = (SELECT COUNT(*) FROM @scheduled) + (SELECT COUNT(*) FROM @draft)
                        + (SELECT COUNT(*) FROM @private);
    EXEC tSQLt.AssertEqualsString 'visible', @slug;
    EXEC tSQLt.AssertEquals 0, @hidden;
END;
GO

/* ---------------------------------------------------------------------------
 * post_list
 * ------------------------------------------------------------------------ */

-- Admin console: any status, most recently updated first
CREATE PROCEDURE test_posts.[test post_list returns all statuses ordered by updated_at desc]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @p1 int, @p2 int, @p3 int;
    EXEC test_util.add_post @author, 'p1', 'published', -1, @post_id = @p1 OUTPUT;
    EXEC test_util.add_post @author, 'p2', 'draft', @post_id = @p2 OUTPUT;
    EXEC test_util.add_post @author, 'p3', 'private', @post_id = @p3 OUTPUT;
    UPDATE app.posts SET updated_at = DATEADD(MINUTE, -3, SYSUTCDATETIME()) WHERE post_id = @p1;
    UPDATE app.posts SET updated_at = DATEADD(MINUTE, -1, SYSUTCDATETIME()) WHERE post_id = @p2;
    UPDATE app.posts SET updated_at = DATEADD(MINUTE, -2, SYSUTCDATETIME()) WHERE post_id = @p3;

    DECLARE @list test_util.post_list_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @list EXEC app.post_list;
    REVERT;

    SELECT seq, slug, total_count INTO #actual FROM @list;
    CREATE TABLE #expected (seq int, slug varchar(200), total_count int);
    INSERT INTO #expected VALUES (1, 'p2', 3), (2, 'p3', 3), (3, 'p1', 3);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_posts.[test post_list filters by status author category and search]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @other int = (SELECT user_id FROM test_posts.user_id_of(N'other'));
    DECLARE @tech int = (SELECT category_id FROM test_posts.category_id_of('tech'));
    DECLARE @p1 int, @p2 int, @p3 int;
    EXEC test_util.add_post @author, 'p1', 'draft', NULL, N'Haskell 入門', N'<p>モナド</p>', @p1 OUTPUT;
    EXEC test_util.add_post @author, 'p2', 'published', -1, N'SQL Server', N'<p>Haskell から接続</p>', @p2 OUTPUT;
    EXEC test_util.add_post @other,  'p3', 'draft', NULL, N'日記', N'<p>晴れ</p>', @p3 OUTPUT;
    EXEC test_util.link @p2, @tech;
    EXEC test_util.link @p3, @tech;

    DECLARE @by_status test_util.post_list_row, @by_author test_util.post_list_row,
            @by_category test_util.post_list_row, @by_search test_util.post_list_row,
            @combined test_util.post_list_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @by_status   EXEC app.post_list @status = 'draft';
    INSERT INTO @by_author   EXEC app.post_list @author_id = @other;
    INSERT INTO @by_category EXEC app.post_list @category_id = @tech;
    INSERT INTO @by_search   EXEC app.post_list @search = N' Haskell ';    -- substring match on title and content
    INSERT INTO @combined    EXEC app.post_list @status = 'draft', @category_id = @tech;
    REVERT;

    SELECT 'status' AS filter, slug, total_count INTO #actual FROM @by_status
    UNION ALL SELECT 'author',   slug, total_count FROM @by_author
    UNION ALL SELECT 'category', slug, total_count FROM @by_category
    UNION ALL SELECT 'search',   slug, total_count FROM @by_search
    UNION ALL SELECT 'combined', slug, total_count FROM @combined;

    CREATE TABLE #expected (filter varchar(10), slug varchar(200), total_count int);
    INSERT INTO #expected VALUES
        ('status', 'p1', 2), ('status', 'p3', 2),
        ('author', 'p3', 1),
        ('category', 'p2', 2), ('category', 'p3', 2),
        ('search', 'p1', 2), ('search', 'p2', 2),
        ('combined', 'p3', 1);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_posts.[test post_list pages with total_count]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @i int = 1, @post int;
    WHILE @i <= 5
    BEGIN
        DECLARE @slug varchar(200) = CONCAT('p', @i);
        EXEC test_util.add_post @author, @slug, @post_id = @post OUTPUT;
        UPDATE app.posts SET updated_at = DATEADD(MINUTE, @i, SYSUTCDATETIME()) WHERE post_id = @post;
        SET @i += 1;
    END;

    DECLARE @page test_util.post_list_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @page EXEC app.post_list @offset = 2, @limit = 2;
    REVERT;

    SELECT seq, slug, total_count INTO #actual FROM @page;
    CREATE TABLE #expected (seq int, slug varchar(200), total_count int);
    INSERT INTO #expected VALUES (1, 'p3', 5), (2, 'p2', 5);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

/* ---------------------------------------------------------------------------
 * post_list_published
 * ------------------------------------------------------------------------ */

-- Public site: only currently published posts, most recently published first
CREATE PROCEDURE test_posts.[test post_list_published returns visible posts ordered by published_at desc]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    EXEC test_util.add_post @author, 'old',       'published', -3;
    EXEC test_util.add_post @author, 'new',       'published', -1;
    EXEC test_util.add_post @author, 'middle',    'published', -2;
    EXEC test_util.add_post @author, 'scheduled', 'published', 1;
    EXEC test_util.add_post @author, 'draft',     'draft';
    EXEC test_util.add_post @author, 'private',   'private', -1;

    DECLARE @list test_util.post_list_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @list EXEC app.post_list_published;
    REVERT;

    SELECT seq, slug, total_count INTO #actual FROM @list;
    CREATE TABLE #expected (seq int, slug varchar(200), total_count int);
    INSERT INTO #expected VALUES (1, 'new', 3), (2, 'middle', 3), (3, 'old', 3);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_posts.[test post_list_published filters by category slug and pages]
AS
BEGIN
    DECLARE @author int = (SELECT user_id FROM test_posts.user_id_of(N'author'));
    DECLARE @tech int = (SELECT category_id FROM test_posts.category_id_of('tech'));
    DECLARE @life int = (SELECT category_id FROM test_posts.category_id_of('life'));
    DECLARE @t1 int, @t2 int, @t3 int, @l1 int;
    EXEC test_util.add_post @author, 't1', 'published', -3, @post_id = @t1 OUTPUT;
    EXEC test_util.add_post @author, 't2', 'published', -2, @post_id = @t2 OUTPUT;
    EXEC test_util.add_post @author, 't3', 'published', -1, @post_id = @t3 OUTPUT;
    EXEC test_util.add_post @author, 'l1', 'published', -1, @post_id = @l1 OUTPUT;
    EXEC test_util.link @t1, @tech;
    EXEC test_util.link @t2, @tech;
    EXEC test_util.link @t3, @tech;
    EXEC test_util.link @l1, @life;

    DECLARE @page test_util.post_list_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @page EXEC app.post_list_published @category_slug = 'tech', @offset = 1, @limit = 1;
    REVERT;

    SELECT seq, slug, total_count INTO #actual FROM @page;
    CREATE TABLE #expected (seq int, slug varchar(200), total_count int);
    INSERT INTO #expected VALUES (1, 't2', 3);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

REVERT;
GO
