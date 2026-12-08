/*
 * 04_create_functions.sql
 *   ユーザー定義関数の作成（CREATE OR ALTER なので何度でも実行可）
 *
 *   fn_user_rows / fn_post_rows はストアドが返す「行の形」を一か所に定義するための
 *   インライン TVF。Haskell 側 (mssql-simple の FromRow) は列の順序で受け取るので、
 *   列の追加・並び替えはここだけで行い、Haskell 側のレコード定義と合わせること。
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

------------------------------------------------------------------------------
-- 注意: スカラー関数は呼び出し時にスキーマ名が必須 (app.fn_x(...)) なので、
--       "app." を書かずに済むよう、判定系もすべてインライン TVF で定義し
--       (SELECT 列 FROM fn_x(...)) の形で使う。
------------------------------------------------------------------------------

------------------------------------------------------------------------------
-- fn_is_valid_slug : スラッグが [a-z0-9-] のみで、先頭・末尾がハイフンでなく、
--                    ハイフンが連続しないとき is_valid = 1（常に 1 行）
--   例: IF (SELECT is_valid FROM fn_is_valid_slug(@slug)) = 0 THROW ...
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
-- fn_can_edit_post : ユーザーが記事を編集・削除できるとき can_edit = 1（常に 1 行）
--   admin / editor : すべての記事
--   author         : 自分の記事のみ
--   無効ユーザー    : 不可
--   例: IF (SELECT can_edit FROM fn_can_edit_post(@user_id, @post_id)) = 0 THROW ...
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
-- fn_user_rows : ユーザー行（password_hash は含めない）
--   列順: user_id, login_name, email, display_name, role, is_active,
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
-- fn_post_rows : 記事行（著者名・カテゴリ JSON 付き）
--   列順: post_id, author_id, author_display_name, title, slug, excerpt,
--         content, status, published_at, created_at, updated_at,
--         categories_json
--   categories_json : [{"category_id":1,"name":"未分類","slug":"uncategorized"}, ...]
--                     （カテゴリなしは "[]"。Haskell 側は aeson でデコードする）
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
