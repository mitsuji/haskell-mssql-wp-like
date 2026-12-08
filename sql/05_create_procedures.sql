/*
 * 05_create_procedures.sql
 *   ストアドプロシージャの作成（CREATE OR ALTER なので何度でも実行可）
 *
 *   Web アプリ (app_web_role) はスキーマ app の SELECT と EXECUTE だけを持つ。
 *   追加・更新・削除はすべてここのストアド経由で行う（所有権の連鎖）。
 *   読み取りはストアドでも、テーブルや fn_user_rows / fn_post_rows への直接の
 *   SELECT でもよい（password_hash 列と sessions テーブルは直接読めない）。
 *
 *   規約
 *   - 結果は 0 個または 1 個の結果セットで返す（出力パラメータ・戻り値は使わない）。
 *   - 一覧系は最後の列に total_count（ページングなしの総件数）を付ける。
 *   - トランザクションを張るものは TRY/CATCH で囲み、エラー時はロールバックして再スローする。
 *     呼び出し側がすでにトランザクションを開始している場合（tSQLt のテストや、
 *     複数のストアドをまとめて呼ぶ場合）は入れ子にせずセーブポイントを使い、
 *     自分が開始したトランザクションだけを自分でロールバックする。
 *     （XACT_ABORT ON なのでエラー時は外側もコミット不能になる。外側のロールバックは
 *       呼び出し側が行う。@@TRANCOUNT は呼び出し前後で変わらない。）
 *   - DB は READ_COMMITTED_SNAPSHOT ON。読み取りにロックヒント (NOLOCK など) は付けない。
 *     ロックヒントを使うのは、行をまたぐ不変条件（最後の admin）を守る箇所だけ。
 *   - 業務エラーは THROW で返す。Haskell 側はエラー番号で判別する。
 *       50001 : 入力値が不正
 *       50002 : 重複（ログイン名・メールアドレス・スラッグ・カテゴリ名）
 *       50003 : 対象が存在しない
 *       50004 : 権限がない
 *       50005 : 状態の競合（最後の管理者、記事を持つユーザーの削除 など）
 *   - 記事の編集権限は DB 側でも検査する（fn_can_edit_post）。
 *   - スカラー関数はスキーマ名必須なので使わない。判定はインライン TVF を
 *     (SELECT 列 FROM fn_x(...)) の形で呼ぶ。
 *     ユーザー管理・カテゴリ管理の権限（admin / editor）はアプリ側で検査する。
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

/* ===========================================================================
 * ユーザー
 * ======================================================================== */

------------------------------------------------------------------------------
-- user_create : ユーザーを作成して fn_user_rows の行を返す
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE user_create
    @login_name    nvarchar(60),
    @email         nvarchar(254),
    @display_name  nvarchar(100),
    @password_hash varchar(255),
    @role          varchar(20) = 'author'
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @login_name   = TRIM(@login_name);
    SET @email        = TRIM(@email);
    SET @display_name = TRIM(@display_name);

    IF NULLIF(@login_name, N'') IS NULL OR NULLIF(@email, N'') IS NULL
       OR NULLIF(@display_name, N'') IS NULL OR NULLIF(@password_hash, '') IS NULL
        THROW 50001, N'login_name, email, display_name, password_hash are required.', 1;
    IF @email NOT LIKE N'%_@_%'
        THROW 50001, N'email is invalid.', 1;
    IF @role IS NULL OR @role NOT IN ('admin', 'editor', 'author')
        THROW 50001, N'role is invalid.', 1;
    IF EXISTS (SELECT 1 FROM users WHERE login_name = @login_name)
        THROW 50002, N'login_name already exists.', 1;
    IF EXISTS (SELECT 1 FROM users WHERE email = @email)
        THROW 50002, N'email already exists.', 1;

    DECLARE @user_id int;

    INSERT INTO users (login_name, email, display_name, password_hash, role)
    VALUES (@login_name, @email, @display_name, @password_hash, @role);
    SET @user_id = SCOPE_IDENTITY();

    SELECT * FROM fn_user_rows() WHERE user_id = @user_id;
END;
GO

------------------------------------------------------------------------------
-- user_update : プロフィール・権限・有効フラグを更新して行を返す
--   最後の有効な admin を降格・無効化することはできない (50005)
--   無効化したユーザーのセッションは削除する
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE user_update
    @user_id      int,
    @email        nvarchar(254),
    @display_name nvarchar(100),
    @role         varchar(20),
    @is_active    bit
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- 「最後の admin」の判定は行をまたぐ不変条件なので、版を読むだけでは守れない
    -- （SNAPSHOT / READ_COMMITTED_SNAPSHOT では、同時に 2 人を降格すると互いに
    --   「もう一人の admin がいる」と見えてしまう）。呼び出し側の分離レベルに
    -- 関係なくロックで判定するため、このプロシージャ内は READ COMMITTED にして
    -- UPDLOCK, HOLDLOCK で読む（プロシージャを抜けると元の分離レベルに戻る）。
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;

    SET @email        = TRIM(@email);
    SET @display_name = TRIM(@display_name);

    IF NULLIF(@email, N'') IS NULL OR NULLIF(@display_name, N'') IS NULL OR @is_active IS NULL
        THROW 50001, N'email, display_name, is_active are required.', 1;
    IF @email NOT LIKE N'%_@_%'
        THROW 50001, N'email is invalid.', 1;
    IF @role IS NULL OR @role NOT IN ('admin', 'editor', 'author')
        THROW 50001, N'role is invalid.', 1;

    DECLARE @outer_trancount int = @@TRANCOUNT;

    BEGIN TRY
        IF @outer_trancount = 0 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION sp_user_update;

        DECLARE @cur_role varchar(20);
        DECLARE @cur_active bit;

        SELECT @cur_role = role, @cur_active = is_active
        FROM users WITH (UPDLOCK, HOLDLOCK)
        WHERE user_id = @user_id;

        IF @cur_role IS NULL
            THROW 50003, N'user not found.', 1;
        IF EXISTS (SELECT 1 FROM users WHERE email = @email AND user_id <> @user_id)
            THROW 50002, N'email already exists.', 1;
        IF @cur_role = 'admin' AND @cur_active = 1 AND (@role <> 'admin' OR @is_active = 0)
           AND NOT EXISTS (SELECT 1 FROM users WITH (UPDLOCK, HOLDLOCK)
                           WHERE role = 'admin' AND is_active = 1 AND user_id <> @user_id)
            THROW 50005, N'cannot demote or deactivate the last active admin.', 1;

        UPDATE users
        SET email        = @email,
            display_name = @display_name,
            role         = @role,
            is_active    = @is_active,
            updated_at   = SYSUTCDATETIME()
        WHERE user_id = @user_id;

        IF @is_active = 0
            DELETE FROM sessions WHERE user_id = @user_id;

        IF @outer_trancount = 0 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @outer_trancount = 0
        BEGIN
            IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        END
        ELSE IF XACT_STATE() = 1
        BEGIN
            ROLLBACK TRANSACTION sp_user_update;
        END;
        THROW;
    END CATCH;

    SELECT * FROM fn_user_rows() WHERE user_id = @user_id;
END;
GO

------------------------------------------------------------------------------
-- user_set_password : パスワードハッシュを更新し、そのユーザーの全セッションを削除する
--   （自分で変更した場合はアプリ側で新しいセッションを作り直す）
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE user_set_password
    @user_id       int,
    @password_hash varchar(255)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NULLIF(@password_hash, '') IS NULL
        THROW 50001, N'password_hash is required.', 1;

    DECLARE @outer_trancount int = @@TRANCOUNT;

    BEGIN TRY
        IF @outer_trancount = 0 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION sp_user_set_password;

        UPDATE users
        SET password_hash = @password_hash,
            updated_at    = SYSUTCDATETIME()
        WHERE user_id = @user_id;

        IF @@ROWCOUNT = 0
            THROW 50003, N'user not found.', 1;

        DELETE FROM sessions WHERE user_id = @user_id;

        IF @outer_trancount = 0 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @outer_trancount = 0
        BEGIN
            IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        END
        ELSE IF XACT_STATE() = 1
        BEGIN
            ROLLBACK TRANSACTION sp_user_set_password;
        END;
        THROW;
    END CATCH;
END;
GO

------------------------------------------------------------------------------
-- user_get : ユーザー 1 件（存在しなければ 0 行）
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE user_get
    @user_id int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT * FROM fn_user_rows() WHERE user_id = @user_id;
END;
GO

------------------------------------------------------------------------------
-- user_get_auth : ログイン認証用。ログイン名またはメールアドレスで検索し、
--                 fn_user_rows の列 + password_hash を返す（0 行なら該当なし）
--   ハッシュの照合と is_active の確認はアプリ側で行う。
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE user_get_auth
    @login nvarchar(254)
AS
BEGIN
    SET NOCOUNT ON;

    SET @login = TRIM(@login);

    SELECT r.*, u.password_hash
    FROM fn_user_rows() AS r
    INNER JOIN users AS u ON u.user_id = r.user_id
    WHERE u.login_name = @login OR u.email = @login;
END;
GO

------------------------------------------------------------------------------
-- user_list : ユーザー一覧（user_id 順、ページング）
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE user_list
    @offset int = 0,
    @limit  int = 20
AS
BEGIN
    SET NOCOUNT ON;

    SET @offset = IIF(@offset IS NULL OR @offset < 0, 0, @offset);
    SET @limit  = IIF(@limit IS NULL OR @limit < 1, 20, IIF(@limit > 100, 100, @limit));

    SELECT r.*, COUNT(*) OVER () AS total_count
    FROM fn_user_rows() AS r
    ORDER BY r.user_id
    OFFSET @offset ROWS FETCH NEXT @limit ROWS ONLY;
END;
GO

------------------------------------------------------------------------------
-- user_delete : ユーザーを削除する
--   記事を持つユーザーは @reassign_to_user_id を指定して記事を引き継がせる必要がある。
--   最後の有効な admin は削除できない。
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE user_delete
    @user_id             int,
    @reassign_to_user_id int = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- 「最後の admin」の判定は行をまたぐ不変条件なので、版を読むだけでは守れない
    -- （SNAPSHOT / READ_COMMITTED_SNAPSHOT では、同時に 2 人を降格すると互いに
    --   「もう一人の admin がいる」と見えてしまう）。呼び出し側の分離レベルに
    -- 関係なくロックで判定するため、このプロシージャ内は READ COMMITTED にして
    -- UPDLOCK, HOLDLOCK で読む（プロシージャを抜けると元の分離レベルに戻る）。
    SET TRANSACTION ISOLATION LEVEL READ COMMITTED;

    IF @reassign_to_user_id = @user_id
        THROW 50001, N'reassign_to_user_id must be a different user.', 1;

    DECLARE @outer_trancount int = @@TRANCOUNT;

    BEGIN TRY
        IF @outer_trancount = 0 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION sp_user_delete;

        DECLARE @role varchar(20);
        DECLARE @is_active bit;

        SELECT @role = role, @is_active = is_active
        FROM users WITH (UPDLOCK, HOLDLOCK)
        WHERE user_id = @user_id;

        IF @role IS NULL
            THROW 50003, N'user not found.', 1;
        IF @role = 'admin' AND @is_active = 1
           AND NOT EXISTS (SELECT 1 FROM users WITH (UPDLOCK, HOLDLOCK)
                           WHERE role = 'admin' AND is_active = 1 AND user_id <> @user_id)
            THROW 50005, N'cannot delete the last active admin.', 1;

        IF EXISTS (SELECT 1 FROM posts WHERE author_id = @user_id)
        BEGIN
            IF @reassign_to_user_id IS NULL
                THROW 50005, N'user has posts. specify reassign_to_user_id.', 1;
            IF NOT EXISTS (SELECT 1 FROM users WHERE user_id = @reassign_to_user_id)
                THROW 50003, N'reassign_to_user not found.', 1;

            UPDATE posts
            SET author_id  = @reassign_to_user_id,
                updated_at = SYSUTCDATETIME()
            WHERE author_id = @user_id;
        END

        DELETE FROM users WHERE user_id = @user_id;  -- sessions は ON DELETE CASCADE

        IF @outer_trancount = 0 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @outer_trancount = 0
        BEGIN
            IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        END
        ELSE IF XACT_STATE() = 1
        BEGIN
            ROLLBACK TRANSACTION sp_user_delete;
        END;
        THROW;
    END CATCH;
END;
GO

/* ===========================================================================
 * セッション
 * ======================================================================== */

------------------------------------------------------------------------------
-- session_create : セッションを作成して expires_at を返す
--   @session_id : クッキーのトークンの SHA-256 (32 bytes)
--   ついでに期限切れセッションを掃除する。
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE session_create
    @session_id  binary(32),
    @user_id     int,
    @ttl_minutes int = 20160   -- 14 日
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @session_id IS NULL
        THROW 50001, N'session_id is required.', 1;
    IF @ttl_minutes IS NULL OR @ttl_minutes < 1
        THROW 50001, N'ttl_minutes must be positive.', 1;
    IF NOT EXISTS (SELECT 1 FROM users WHERE user_id = @user_id AND is_active = 1)
        THROW 50003, N'active user not found.', 1;

    DECLARE @now datetime2(3) = SYSUTCDATETIME();

    DELETE FROM sessions WHERE expires_at <= @now;

    INSERT INTO sessions (session_id, user_id, created_at, expires_at)
    VALUES (@session_id, @user_id, @now, DATEADD(MINUTE, @ttl_minutes, @now));

    SELECT expires_at FROM sessions WHERE session_id = @session_id;
END;
GO

------------------------------------------------------------------------------
-- session_get_user : 有効なセッションのユーザーを返す（fn_user_rows の列 + expires_at）
--   期限切れ・無効ユーザーの場合は 0 行。
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE session_get_user
    @session_id binary(32)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT r.*, s.expires_at
    FROM sessions AS s
    INNER JOIN fn_user_rows() AS r ON r.user_id = s.user_id
    WHERE s.session_id = @session_id
      AND s.expires_at > SYSUTCDATETIME()
      AND r.is_active = 1;
END;
GO

------------------------------------------------------------------------------
-- session_delete : ログアウト
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE session_delete
    @session_id binary(32)
AS
BEGIN
    SET NOCOUNT ON;
    DELETE FROM sessions WHERE session_id = @session_id;
END;
GO

------------------------------------------------------------------------------
-- session_delete_user : ユーザーのすべてのセッションを削除する
--   テーブルへ直接書き込むバックエンド（../server の hrr / persistent）が、パスワードの変更や
--   ユーザーの無効化のときに使う（sessions は Web 用ロールから直接読み書きできないので）。
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE session_delete_user
    @user_id int
AS
BEGIN
    SET NOCOUNT ON;
    DELETE FROM sessions WHERE user_id = @user_id;
END;
GO

------------------------------------------------------------------------------
-- session_purge_expired : 期限切れセッションの一括削除（定期実行用）
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE session_purge_expired
AS
BEGIN
    SET NOCOUNT ON;
    DELETE FROM sessions WHERE expires_at <= SYSUTCDATETIME();
END;
GO

/* ===========================================================================
 * カテゴリ
 * ======================================================================== */

------------------------------------------------------------------------------
-- category_list : カテゴリ一覧（名前順）
--   列: category_id, name, slug, description, created_at, updated_at,
--       post_count（全記事数）, published_post_count（公開中の記事数）
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE category_list
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @now datetime2(3) = SYSUTCDATETIME();

    SELECT
        c.category_id,
        c.name,
        c.slug,
        c.description,
        c.created_at,
        c.updated_at,
        COUNT(p.post_id) AS post_count,
        COUNT(CASE WHEN p.status = 'published' AND p.published_at <= @now THEN 1 END) AS published_post_count
    FROM categories AS c
    LEFT JOIN post_categories AS pc ON pc.category_id = c.category_id
    LEFT JOIN posts AS p ON p.post_id = pc.post_id
    GROUP BY c.category_id, c.name, c.slug, c.description, c.created_at, c.updated_at
    ORDER BY c.name;
END;
GO

------------------------------------------------------------------------------
-- category_create : カテゴリを作成して行を返す
--   列: category_id, name, slug, description, created_at, updated_at
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE category_create
    @name        nvarchar(100),
    @slug        varchar(200),
    @description nvarchar(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @name = TRIM(@name);

    IF NULLIF(@name, N'') IS NULL
        THROW 50001, N'name is required.', 1;
    IF (SELECT is_valid FROM fn_is_valid_slug(@slug)) = 0
        THROW 50001, N'slug is invalid.', 1;
    IF EXISTS (SELECT 1 FROM categories WHERE name = @name)
        THROW 50002, N'category name already exists.', 1;
    IF EXISTS (SELECT 1 FROM categories WHERE slug = @slug)
        THROW 50002, N'category slug already exists.', 1;

    DECLARE @category_id int;

    INSERT INTO categories (name, slug, description)
    VALUES (@name, @slug, NULLIF(TRIM(@description), N''));
    SET @category_id = SCOPE_IDENTITY();

    SELECT category_id, name, slug, description, created_at, updated_at
    FROM categories
    WHERE category_id = @category_id;
END;
GO

------------------------------------------------------------------------------
-- category_update : カテゴリを更新して行を返す
--   「未分類」(slug = 'uncategorized') のスラッグは変更できない (50005)。名前・説明は変更できる。
--   post_create / post_update が既定のカテゴリをこのスラッグで探すので。
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE category_update
    @category_id int,
    @name        nvarchar(100),
    @slug        varchar(200),
    @description nvarchar(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @name = TRIM(@name);

    IF NULLIF(@name, N'') IS NULL
        THROW 50001, N'name is required.', 1;
    IF (SELECT is_valid FROM fn_is_valid_slug(@slug)) = 0
        THROW 50001, N'slug is invalid.', 1;
    IF NOT EXISTS (SELECT 1 FROM categories WHERE category_id = @category_id)
        THROW 50003, N'category not found.', 1;
    IF @slug <> 'uncategorized'
       AND EXISTS (SELECT 1 FROM categories WHERE category_id = @category_id AND slug = 'uncategorized')
        THROW 50005, N'the slug of the default category cannot be changed.', 1;
    IF EXISTS (SELECT 1 FROM categories WHERE name = @name AND category_id <> @category_id)
        THROW 50002, N'category name already exists.', 1;
    IF EXISTS (SELECT 1 FROM categories WHERE slug = @slug AND category_id <> @category_id)
        THROW 50002, N'category slug already exists.', 1;

    UPDATE categories
    SET name        = @name,
        slug        = @slug,
        description = NULLIF(TRIM(@description), N''),
        updated_at  = SYSUTCDATETIME()
    WHERE category_id = @category_id;

    SELECT category_id, name, slug, description, created_at, updated_at
    FROM categories
    WHERE category_id = @category_id;
END;
GO

------------------------------------------------------------------------------
-- category_delete : カテゴリを削除する（記事との関連は ON DELETE CASCADE で消える）
--   「未分類」(slug = 'uncategorized') は削除できない (50005)。
--   カテゴリを指定しない記事の既定のカテゴリなので（post_create / post_update が使う）。
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE category_delete
    @category_id int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DELETE FROM categories
    WHERE category_id = @category_id
      AND slug <> 'uncategorized';

    IF @@ROWCOUNT = 0
    BEGIN
        IF EXISTS (SELECT 1 FROM categories WHERE category_id = @category_id)
            THROW 50005, N'the default category cannot be deleted.', 1;
        THROW 50003, N'category not found.', 1;
    END;
END;
GO

/* ===========================================================================
 * 記事
 * ======================================================================== */

------------------------------------------------------------------------------
-- post_create : 記事を作成して fn_post_rows の行を返す
--   @actor_user_id : 作成者（著者になる）
--   @status        : draft / published / private
--   @published_at  : 公開日時 (UTC)。status = published で NULL なら現在時刻。
--   @category_ids  : カテゴリ ID の JSON 配列 '[1,2]'。NULL または空なら「未分類」。
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE post_create
    @actor_user_id int,
    @title         nvarchar(200),
    @slug          varchar(200),
    @excerpt       nvarchar(1000) = NULL,
    @content       nvarchar(max)  = N'',
    @status        varchar(20)    = 'draft',
    @published_at  datetime2(3)   = NULL,
    @category_ids  nvarchar(max)  = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @title = TRIM(@title);

    IF NOT EXISTS (SELECT 1 FROM users WHERE user_id = @actor_user_id AND is_active = 1)
        THROW 50004, N'actor is not an active user.', 1;
    IF NULLIF(@title, N'') IS NULL
        THROW 50001, N'title is required.', 1;
    IF (SELECT is_valid FROM fn_is_valid_slug(@slug)) = 0
        THROW 50001, N'slug is invalid.', 1;
    IF @status IS NULL OR @status NOT IN ('draft', 'published', 'private')
        THROW 50001, N'status is invalid.', 1;
    IF @category_ids IS NOT NULL AND ISJSON(@category_ids) = 0
        THROW 50001, N'category_ids must be a JSON array.', 1;
    IF EXISTS (SELECT 1 FROM posts WHERE slug = @slug)
        THROW 50002, N'slug already exists.', 1;

    DECLARE @cats TABLE (category_id int PRIMARY KEY);

    INSERT INTO @cats (category_id)
    SELECT DISTINCT TRY_CAST(j.value AS int)
    FROM OPENJSON(ISNULL(@category_ids, N'[]')) AS j
    WHERE j.type = 2;

    IF EXISTS (SELECT 1 FROM @cats AS x WHERE x.category_id IS NULL
                  OR NOT EXISTS (SELECT 1 FROM categories AS c WHERE c.category_id = x.category_id))
        THROW 50003, N'category not found.', 1;

    IF NOT EXISTS (SELECT 1 FROM @cats)
        INSERT INTO @cats (category_id)
        SELECT category_id FROM categories WHERE slug = 'uncategorized';

    IF @status = 'published' AND @published_at IS NULL
        SET @published_at = SYSUTCDATETIME();

    DECLARE @outer_trancount int = @@TRANCOUNT;

    BEGIN TRY
        IF @outer_trancount = 0 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION sp_post_create;

        DECLARE @post_id int;

        INSERT INTO posts (author_id, title, slug, excerpt, content, status, published_at)
        VALUES (@actor_user_id, @title, @slug, NULLIF(TRIM(@excerpt), N''),
                ISNULL(@content, N''), @status, @published_at);
        SET @post_id = SCOPE_IDENTITY();

        INSERT INTO post_categories (post_id, category_id)
        SELECT @post_id, category_id FROM @cats;

        IF @outer_trancount = 0 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @outer_trancount = 0
        BEGIN
            IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        END
        ELSE IF XACT_STATE() = 1
        BEGIN
            ROLLBACK TRANSACTION sp_post_create;
        END;
        THROW;
    END CATCH;

    SELECT * FROM fn_post_rows() WHERE post_id = @post_id;
END;
GO

------------------------------------------------------------------------------
-- post_update : 記事を更新して fn_post_rows の行を返す（全項目置き換え）
--   @published_at : status = published で NULL なら、既存の公開日時か現在時刻。
--   @category_ids : NULL ならカテゴリは変更しない。'[]' なら「未分類」に戻す。
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE post_update
    @actor_user_id int,
    @post_id       int,
    @title         nvarchar(200),
    @slug          varchar(200),
    @excerpt       nvarchar(1000) = NULL,
    @content       nvarchar(max)  = N'',
    @status        varchar(20)    = 'draft',
    @published_at  datetime2(3)   = NULL,
    @category_ids  nvarchar(max)  = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @title = TRIM(@title);

    IF NOT EXISTS (SELECT 1 FROM posts WHERE post_id = @post_id)
        THROW 50003, N'post not found.', 1;
    IF (SELECT can_edit FROM fn_can_edit_post(@actor_user_id, @post_id)) = 0
        THROW 50004, N'permission denied.', 1;
    IF NULLIF(@title, N'') IS NULL
        THROW 50001, N'title is required.', 1;
    IF (SELECT is_valid FROM fn_is_valid_slug(@slug)) = 0
        THROW 50001, N'slug is invalid.', 1;
    IF @status IS NULL OR @status NOT IN ('draft', 'published', 'private')
        THROW 50001, N'status is invalid.', 1;
    IF @category_ids IS NOT NULL AND ISJSON(@category_ids) = 0
        THROW 50001, N'category_ids must be a JSON array.', 1;
    IF EXISTS (SELECT 1 FROM posts WHERE slug = @slug AND post_id <> @post_id)
        THROW 50002, N'slug already exists.', 1;

    DECLARE @cats TABLE (category_id int PRIMARY KEY);

    IF @category_ids IS NOT NULL
    BEGIN
        INSERT INTO @cats (category_id)
        SELECT DISTINCT TRY_CAST(j.value AS int)
        FROM OPENJSON(@category_ids) AS j
        WHERE j.type = 2;

        IF EXISTS (SELECT 1 FROM @cats AS x WHERE x.category_id IS NULL
                      OR NOT EXISTS (SELECT 1 FROM categories AS c WHERE c.category_id = x.category_id))
            THROW 50003, N'category not found.', 1;

        IF NOT EXISTS (SELECT 1 FROM @cats)
            INSERT INTO @cats (category_id)
            SELECT category_id FROM categories WHERE slug = 'uncategorized';
    END

    DECLARE @outer_trancount int = @@TRANCOUNT;

    BEGIN TRY
        IF @outer_trancount = 0 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION sp_post_delete;

        UPDATE posts
        SET title        = @title,
            slug         = @slug,
            excerpt      = NULLIF(TRIM(@excerpt), N''),
            content      = ISNULL(@content, N''),
            status       = @status,
            published_at = CASE WHEN @status = 'published'
                                THEN COALESCE(@published_at, published_at, SYSUTCDATETIME())
                                ELSE @published_at END,
            updated_at   = SYSUTCDATETIME()
        WHERE post_id = @post_id;

        IF @category_ids IS NOT NULL
        BEGIN
            DELETE FROM post_categories WHERE post_id = @post_id;
            INSERT INTO post_categories (post_id, category_id)
            SELECT @post_id, category_id FROM @cats;
        END

        IF @outer_trancount = 0 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @outer_trancount = 0
        BEGIN
            IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        END
        ELSE IF XACT_STATE() = 1
        BEGIN
            ROLLBACK TRANSACTION sp_post_delete;
        END;
        THROW;
    END CATCH;

    SELECT * FROM fn_post_rows() WHERE post_id = @post_id;
END;
GO

------------------------------------------------------------------------------
-- post_delete : 記事を削除する
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE post_delete
    @actor_user_id int,
    @post_id       int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM posts WHERE post_id = @post_id)
        THROW 50003, N'post not found.', 1;
    IF (SELECT can_edit FROM fn_can_edit_post(@actor_user_id, @post_id)) = 0
        THROW 50004, N'permission denied.', 1;

    DELETE FROM posts WHERE post_id = @post_id;  -- post_categories は ON DELETE CASCADE
END;
GO

------------------------------------------------------------------------------
-- post_get : 管理画面用。状態に関係なく記事 1 件（0 行なら該当なし）
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE post_get
    @post_id int
AS
BEGIN
    SET NOCOUNT ON;
    SELECT * FROM fn_post_rows() WHERE post_id = @post_id;
END;
GO

------------------------------------------------------------------------------
-- post_get_published : 公開側。公開中の記事をスラッグで 1 件（0 行なら該当なし）
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE post_get_published
    @slug varchar(200)
AS
BEGIN
    SET NOCOUNT ON;

    SELECT *
    FROM fn_post_rows()
    WHERE slug = @slug
      AND status = 'published'
      AND published_at <= SYSUTCDATETIME();
END;
GO

------------------------------------------------------------------------------
-- post_list : 管理画面用の記事一覧（更新日時の新しい順、ページング）
--   各条件は NULL なら絞り込まない。@search はタイトル・本文の部分一致。
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE post_list
    @status      varchar(20)   = NULL,
    @author_id   int           = NULL,
    @category_id int           = NULL,
    @search      nvarchar(200) = NULL,
    @offset      int           = 0,
    @limit       int           = 20
AS
BEGIN
    SET NOCOUNT ON;

    SET @offset = IIF(@offset IS NULL OR @offset < 0, 0, @offset);
    SET @limit  = IIF(@limit IS NULL OR @limit < 1, 20, IIF(@limit > 100, 100, @limit));
    SET @search = NULLIF(TRIM(@search), N'');

    SELECT r.*, COUNT(*) OVER () AS total_count
    FROM fn_post_rows() AS r
    WHERE (@status IS NULL OR r.status = @status)
      AND (@author_id IS NULL OR r.author_id = @author_id)
      AND (@category_id IS NULL OR EXISTS (SELECT 1 FROM post_categories AS pc
                                           WHERE pc.post_id = r.post_id AND pc.category_id = @category_id))
      AND (@search IS NULL OR CHARINDEX(@search, r.title) > 0 OR CHARINDEX(@search, r.content) > 0)
    ORDER BY r.updated_at DESC, r.post_id DESC
    OFFSET @offset ROWS FETCH NEXT @limit ROWS ONLY
    OPTION (RECOMPILE);
END;
GO

------------------------------------------------------------------------------
-- post_list_published : 公開側の記事一覧（公開日時の新しい順、ページング）
--   @category_slug : NULL なら全カテゴリ
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE post_list_published
    @category_slug varchar(200) = NULL,
    @offset        int          = 0,
    @limit         int          = 10
AS
BEGIN
    SET NOCOUNT ON;

    SET @offset = IIF(@offset IS NULL OR @offset < 0, 0, @offset);
    SET @limit  = IIF(@limit IS NULL OR @limit < 1, 10, IIF(@limit > 100, 100, @limit));

    DECLARE @now datetime2(3) = SYSUTCDATETIME();

    SELECT r.*, COUNT(*) OVER () AS total_count
    FROM fn_post_rows() AS r
    WHERE r.status = 'published'
      AND r.published_at <= @now
      AND (@category_slug IS NULL OR EXISTS (
              SELECT 1
              FROM post_categories AS pc
              INNER JOIN categories AS c ON c.category_id = pc.category_id
              WHERE pc.post_id = r.post_id AND c.slug = @category_slug))
    ORDER BY r.published_at DESC, r.post_id DESC
    OFFSET @offset ROWS FETCH NEXT @limit ROWS ONLY
    OPTION (RECOMPILE);
END;
GO

REVERT;
GO

PRINT N'05_create_procedures: done';
GO
