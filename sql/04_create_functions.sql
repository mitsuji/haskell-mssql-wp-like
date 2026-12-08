/*
 * 04_create_functions.sql
 *   Creates user-defined functions (CREATE OR ALTER, so safe to run repeatedly).
 *
 *   fn_user_rows / fn_post_rows are inline TVFs that define, in one place, the "row shape"
 *   returned by the stored procedures. The Haskell side (mssql-simple FromRow) reads columns
 *   by position, so add or reorder columns only here and keep the Haskell record definitions in sync.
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

------------------------------------------------------------------------------
-- Note: scalar functions require the schema name when called (app.fn_x(...)), so to avoid
--       writing "app.", predicate functions are also defined as inline TVFs and used
--       in the form (SELECT col FROM fn_x(...)).
------------------------------------------------------------------------------

------------------------------------------------------------------------------
-- fn_is_valid_slug : is_valid = 1 when the slug contains only [a-z0-9-], does not start
--                    or end with a hyphen, and has no consecutive hyphens (always 1 row)
--   e.g.: IF (SELECT is_valid FROM fn_is_valid_slug(@slug)) = 0 THROW ...
------------------------------------------------------------------------------
CREATE OR ALTER FUNCTION fn_is_valid_slug (@slug varchar(200))
RETURNS TABLE
AS
RETURN
    SELECT CAST(
        CASE
            WHEN @slug IS NULL OR DATALENGTH(@slug) = 0                          THEN 0
            WHEN @slug COLLATE Latin1_General_BIN LIKE '%[^a-z0-9-]%'            THEN 0
            WHEN LEFT(@slug, 1) = '-' OR RIGHT(@slug, 1) = '-'
                 OR CHARINDEX('--', @slug) > 0                                   THEN 0
            ELSE 1
        END AS bit) AS is_valid;
GO

------------------------------------------------------------------------------
-- fn_can_edit_post : can_edit = 1 when the user may edit/delete the post (always 1 row)
--   admin / editor : all posts
--   author         : own posts only
--   inactive user  : not allowed
--   e.g.: IF (SELECT can_edit FROM fn_can_edit_post(@user_id, @post_id)) = 0 THROW ...
------------------------------------------------------------------------------
CREATE OR ALTER FUNCTION fn_can_edit_post (@user_id int, @post_id int)
RETURNS TABLE
AS
RETURN
    SELECT CAST(
        CASE
            WHEN EXISTS (SELECT 1 FROM users
                         WHERE user_id = @user_id AND is_active = 1
                           AND role IN ('admin', 'editor'))                     THEN 1
            WHEN EXISTS (SELECT 1 FROM users AS u
                         INNER JOIN posts AS p ON p.author_id = u.user_id
                         WHERE u.user_id = @user_id AND u.is_active = 1
                           AND p.post_id = @post_id)                            THEN 1
            ELSE 0
        END AS bit) AS can_edit;
GO

------------------------------------------------------------------------------
-- fn_user_rows : user rows (password_hash is excluded)
--   Column order: user_id, login_name, email, display_name, role, is_active,
--         created_at, updated_at
------------------------------------------------------------------------------
CREATE OR ALTER FUNCTION fn_user_rows ()
RETURNS TABLE
AS
RETURN
    SELECT
        u.user_id,
        u.login_name,
        u.email,
        u.display_name,
        u.role,
        u.is_active,
        u.created_at,
        u.updated_at
    FROM users AS u;
GO

------------------------------------------------------------------------------
-- fn_post_rows : post rows (with author name and categories JSON)
--   Column order: post_id, author_id, author_display_name, title, slug, excerpt,
--                 content, status, published_at, created_at, updated_at,
--                 categories_json
--   categories_json : [{"category_id":1,"name":"Uncategorized","slug":"uncategorized"}, ...]
--                     (no categories gives "[]"; the Haskell side decodes it with aeson)
------------------------------------------------------------------------------
CREATE OR ALTER FUNCTION fn_post_rows ()
RETURNS TABLE
AS
RETURN
    SELECT
        p.post_id,
        p.author_id,
        u.display_name AS author_display_name,
        p.title,
        p.slug,
        p.excerpt,
        p.content,
        p.status,
        p.published_at,
        p.created_at,
        p.updated_at,
        ISNULL((
            SELECT c.category_id, c.name, c.slug
            FROM post_categories AS pc
            INNER JOIN categories AS c ON c.category_id = pc.category_id
            WHERE pc.post_id = p.post_id
            ORDER BY c.name
            FOR JSON PATH
        ), N'[]') AS categories_json
    FROM posts AS p
    INNER JOIN users AS u ON u.user_id = p.author_id;
GO

REVERT;
GO

PRINT N'04_create_functions: done';
GO
