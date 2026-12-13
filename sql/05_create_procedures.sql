/*
 * 05_create_procedures.sql
 *   Creates the stored procedures (CREATE OR ALTER, so safe to run repeatedly).
 *
 *   The web app (app_web_role) has only SELECT and EXECUTE on schema app.
 *   All inserts/updates/deletes go through the stored procedures here (ownership chaining).
 *   Reads may use the stored procedures or SELECT directly from the tables or
 *   fn_user_rows / fn_post_rows (the password_hash column and sessions table cannot be read directly).
 *
 *   Conventions
 *   - Return zero or one result set (no output parameters or return values).
 *   - List procedures add total_count (total row count without paging) as the last column.
 *   - Procedures that open a transaction wrap it in TRY/CATCH and roll back and rethrow on error.
 *     If the caller has already started a transaction (tSQLt tests, or calling
 *     several stored procedures together), they use a savepoint instead of nesting,
 *     and roll back only the transaction they started themselves.
 *     (With XACT_ABORT ON, an error makes the outer transaction uncommittable too. The caller
 *      rolls back the outer transaction. @@TRANCOUNT is the same before and after the call.)
 *   - The DB has READ_COMMITTED_SNAPSHOT ON. Do not put lock hints (NOLOCK etc.) on reads.
 *     Lock hints are used only where a cross-row invariant (the last admin) must be enforced.
 *   - Business errors are returned with THROW. The Haskell side distinguishes them by error number.
 *       50001 : invalid input
 *       50002 : duplicate (login name, email address, slug, category name)
 *       50003 : target does not exist
 *       50004 : permission denied
 *       50005 : state conflict (the last admin, deleting a user who has posts, etc.)
 *   - Post edit permission is also checked in the DB (fn_can_edit_post).
 *   - Scalar functions are not used because they require the schema name. Predicates are inline
 *     TVFs called in the form (SELECT col FROM fn_x(...)).
 *     User management and category management permissions (admin / editor) are checked by the app.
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

/* ===========================================================================
 * Users
 * ======================================================================== */

------------------------------------------------------------------------------
-- user_create : creates a user and returns its fn_user_rows row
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
-- user_update : updates profile, role, and active flag and returns the row
--   The last active admin cannot be demoted or deactivated (50005)
--   Sessions of a deactivated user are deleted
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
    -- "The last admin" check is an invariant spanning rows, so reading row versions cannot enforce it
    -- (under SNAPSHOT / READ_COMMITTED_SNAPSHOT, demoting two admins concurrently lets each one
    --  see "there is another admin"). To decide with locks regardless of the caller's isolation
    -- level, this procedure switches to READ COMMITTED and reads with UPDLOCK, HOLDLOCK
    -- (the original isolation level is restored when the procedure exits).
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
-- user_set_password : updates the password hash and deletes all of that user's sessions
--   (if users change their own password, the app creates a new session)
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
-- user_get : one user (0 rows if not found)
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
-- user_get_auth : for login authentication. Looks up by login name or email address and
--                 returns the fn_user_rows columns + password_hash (0 rows if not found)
--   Hash verification and the is_active check are done by the app.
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
-- user_list : list of users (ordered by user_id, paged)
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
-- user_delete : deletes a user
--   A user who has posts requires @reassign_to_user_id to hand the posts over.
--   The last active admin cannot be deleted.
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE user_delete
    @user_id             int,
    @reassign_to_user_id int = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    -- "The last admin" check is an invariant spanning rows, so reading row versions cannot enforce it
    -- (under SNAPSHOT / READ_COMMITTED_SNAPSHOT, demoting two admins concurrently lets each one
    --  see "there is another admin"). To decide with locks regardless of the caller's isolation
    -- level, this procedure switches to READ COMMITTED and reads with UPDLOCK, HOLDLOCK
    -- (the original isolation level is restored when the procedure exits).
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

        DELETE FROM users WHERE user_id = @user_id;  -- sessions: ON DELETE CASCADE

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
 * Sessions
 * ======================================================================== */

------------------------------------------------------------------------------
-- session_create : creates a session and returns expires_at
--   @session_id : SHA-256 of the cookie token (32 bytes)
--   Also cleans up expired sessions.
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE session_create
    @session_id  binary(32),
    @user_id     int,
    @ttl_minutes int = 20160   -- 14 days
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
-- session_get_user : returns the user of a valid session (fn_user_rows columns + expires_at)
--   0 rows if the session is expired or the user is inactive.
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
-- session_delete : logout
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
-- session_delete_user : deletes all sessions of a user
--   Used by the backends that write tables directly (hrr / persistent / beam in ../server) when a password
--   changes or a user is deactivated (the web roles cannot read or write sessions directly).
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
-- session_purge_expired : bulk-deletes expired sessions (for scheduled runs)
------------------------------------------------------------------------------
CREATE OR ALTER PROCEDURE session_purge_expired
AS
BEGIN
    SET NOCOUNT ON;
    DELETE FROM sessions WHERE expires_at <= SYSUTCDATETIME();
END;
GO

/* ===========================================================================
 * Categories
 * ======================================================================== */

------------------------------------------------------------------------------
-- category_list : list of categories (ordered by name)
--   Columns: category_id, name, slug, description, created_at, updated_at,
--            post_count (all posts), published_post_count (currently published posts)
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
-- category_create : creates a category and returns the row
--   Columns: category_id, name, slug, description, created_at, updated_at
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
-- category_update : updates a category and returns the row
--   The slug of "Uncategorized" (slug = 'uncategorized') cannot be changed (50005). Name and description can.
--   This is because post_create / post_update look up the default category by this slug.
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
-- category_delete : deletes a category (links to posts are removed by ON DELETE CASCADE)
--   "Uncategorized" (slug = 'uncategorized') cannot be deleted (50005).
--   It is the default category for posts with no category specified (used by post_create / post_update).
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
 * Posts
 * ======================================================================== */

------------------------------------------------------------------------------
-- post_create : creates a post and returns its fn_post_rows row
--   @actor_user_id : creator (becomes the author)
--   @status        : draft / published / private
--   @published_at  : publish date/time (UTC). If NULL with status = published, the current time.
--   @category_ids  : JSON array of category IDs '[1,2]'. If NULL or empty, "Uncategorized".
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
-- post_update : updates a post and returns its fn_post_rows row (replaces all fields)
--   @published_at : if NULL with status = published, the existing publish time or the current time.
--   @category_ids : if NULL, categories are unchanged. If '[]', reset to "Uncategorized".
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
-- post_delete : deletes a post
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

    DELETE FROM posts WHERE post_id = @post_id;  -- post_categories: ON DELETE CASCADE
END;
GO

------------------------------------------------------------------------------
-- post_get : for the admin console. One post regardless of status (0 rows if not found)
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
-- post_get_published : public site. One published post by slug (0 rows if not found)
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
-- post_list : list of posts for the admin console (most recently updated first, paged)
--   Each filter is skipped when NULL. @search is a substring match on title and content.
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
-- post_list_published : list of posts for the public site (most recently published first, paged)
--   @category_slug : NULL means all categories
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
