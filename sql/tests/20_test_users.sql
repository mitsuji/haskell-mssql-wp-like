/*
 * 20_test_users.sql
 *   Unit tests for the user stored procedures (test class test_users)
 *
 *   Tests run as app_owner and switch to app_reader only where the code under test is called.
 *   Tests that expect an error never reach REVERT, but EXECUTE AS is reverted automatically
 *   when the test procedure exits.
 *   Creating expected-value tables with SELECT TOP (0) * INTO also copies the IDENTITY property,
 *   so use CREATE TABLE when they include IDENTITY columns (user_id, seq, etc.).
 */
:on error exit
SET NOCOUNT ON;
GO

USE [$(DB_NAME)];
GO

EXECUTE AS USER = N'app_owner';
GO

EXEC tSQLt.NewTestClass N'test_users';
GO

CREATE PROCEDURE test_users.SetUp
AS
BEGIN
    EXEC test_util.fake_tables;
END;
GO

/* ---------------------------------------------------------------------------
 * user_create
 * ------------------------------------------------------------------------ */

-- Default role is author. Leading/trailing whitespace is trimmed, and the created row is returned
CREATE PROCEDURE test_users.[test user_create inserts an author by default and returns the row]
AS
BEGIN
    DECLARE @actual test_util.user_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual
    EXEC app.user_create @login_name = N' taro ', @email = N' taro@example.com ',
                         @display_name = N' 太郎 ', @password_hash = 'hash';
    REVERT;

    SELECT login_name, email, display_name, role, is_active INTO #actual FROM @actual;
    SELECT TOP (0) * INTO #expected FROM #actual;
    INSERT INTO #expected VALUES (N'taro', N'taro@example.com', N'太郎', 'author', 1);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';

    SELECT login_name, password_hash, role INTO #stored FROM app.users;
    SELECT TOP (0) * INTO #expected_stored FROM #stored;
    INSERT INTO #expected_stored VALUES (N'taro', 'hash', 'author');
    EXEC tSQLt.AssertEqualsTable N'#expected_stored', N'#stored';
END;
GO

CREATE PROCEDURE test_users.[test user_create rejects a duplicate login_name]
AS
BEGIN
    EXEC test_util.add_user N'taro';

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50002;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_create N'taro', N'another@example.com', N'Taro', 'hash';
END;
GO

CREATE PROCEDURE test_users.[test user_create rejects a duplicate email]
AS
BEGIN
    EXEC test_util.add_user N'taro';   -- email: taro@example.com

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50002;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_create N'jiro', N'taro@example.com', N'Jiro', 'hash';
END;
GO

CREATE PROCEDURE test_users.[test user_create rejects an unknown role]
AS
BEGIN
    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_create N'taro', N'taro@example.com', N'Taro', 'hash', @role = 'owner';
END;
GO

CREATE PROCEDURE test_users.[test user_create rejects a blank login_name]
AS
BEGIN
    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_create N'   ', N'taro@example.com', N'Taro', 'hash';
END;
GO

CREATE PROCEDURE test_users.[test user_create rejects a missing password_hash]
AS
BEGIN
    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_create N'taro', N'taro@example.com', N'Taro', NULL;
END;
GO

CREATE PROCEDURE test_users.[test user_create rejects an invalid email]
AS
BEGIN
    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_create N'taro', N'taro.example.com', N'Taro', 'hash';
END;
GO

/* ---------------------------------------------------------------------------
 * user_update
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_users.[test user_update changes profile role and active flag]
AS
BEGIN
    DECLARE @admin int, @user int;
    EXEC test_util.add_user N'admin', 'admin', 1, @admin OUTPUT;
    EXEC test_util.add_user N'taro', 'author', 1, @user OUTPUT;

    DECLARE @actual test_util.user_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual
    EXEC app.user_update @user, N'new@example.com', N'新しい名前', 'editor', 0;
    REVERT;

    SELECT user_id, email, display_name, role, is_active INTO #actual FROM @actual;
    SELECT TOP (0) * INTO #expected FROM #actual;
    INSERT INTO #expected VALUES (@user, N'new@example.com', N'新しい名前', 'editor', 0);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';

    SELECT user_id, email, display_name, role, is_active INTO #stored FROM app.users WHERE user_id = @user;
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#stored';
END;
GO

CREATE PROCEDURE test_users.[test user_update rejects an unknown user]
AS
BEGIN
    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50003;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_update 999, N'x@example.com', N'X', 'author', 1;
END;
GO

CREATE PROCEDURE test_users.[test user_update rejects an email used by another user]
AS
BEGIN
    DECLARE @user int;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;
    EXEC test_util.add_user N'jiro';

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50002;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_update @user, N'jiro@example.com', N'Taro', 'author', 1;
END;
GO

CREATE PROCEDURE test_users.[test user_update rejects demoting the last active admin]
AS
BEGIN
    DECLARE @admin int;
    EXEC test_util.add_user N'admin', 'admin', 1, @admin OUTPUT;
    EXEC test_util.add_user N'retired', 'admin', 0;   -- inactive admins do not count

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50005;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_update @admin, N'admin@example.com', N'Admin', 'editor', 1;
END;
GO

CREATE PROCEDURE test_users.[test user_update rejects deactivating the last active admin]
AS
BEGIN
    DECLARE @admin int;
    EXEC test_util.add_user N'admin', 'admin', 1, @admin OUTPUT;

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50005;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_update @admin, N'admin@example.com', N'Admin', 'admin', 0;
END;
GO

CREATE PROCEDURE test_users.[test user_update allows demoting an admin when another active admin exists]
AS
BEGIN
    DECLARE @admin int, @actual test_util.user_row;
    EXEC test_util.add_user N'admin', 'admin', 1, @admin OUTPUT;
    EXEC test_util.add_user N'admin2', 'admin', 1;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.user_update @admin, N'admin@example.com', N'Admin', 'author', 1;
    REVERT;

    DECLARE @role varchar(20) = (SELECT role FROM app.users WHERE user_id = @admin);
    EXEC tSQLt.AssertEqualsString 'author', @role;
END;
GO

CREATE PROCEDURE test_users.[test user_update deletes sessions of a deactivated user]
AS
BEGIN
    DECLARE @admin int, @user int, @other int, @actual test_util.user_row;
    EXEC test_util.add_user N'admin', 'admin', 1, @admin OUTPUT;
    EXEC test_util.add_user N'taro', 'author', 1, @user OUTPUT;
    EXEC test_util.add_user N'jiro', 'author', 1, @other OUTPUT;
    INSERT INTO app.sessions (session_id, user_id, expires_at) VALUES
        (0x01, @user,  DATEADD(DAY, 1, SYSUTCDATETIME())),
        (0x02, @other, DATEADD(DAY, 1, SYSUTCDATETIME()));

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.user_update @user, N'taro@example.com', N'Taro', 'author', 0;
    REVERT;

    SELECT user_id INTO #actual FROM app.sessions;
    SELECT TOP (0) * INTO #expected FROM #actual;
    INSERT INTO #expected VALUES (@other);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

/* ---------------------------------------------------------------------------
 * user_set_password
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_users.[test user_set_password replaces the hash and deletes the user sessions]
AS
BEGIN
    DECLARE @user int, @other int;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;
    EXEC test_util.add_user N'jiro', @user_id = @other OUTPUT;
    INSERT INTO app.sessions (session_id, user_id, expires_at) VALUES
        (0x01, @user,  DATEADD(DAY, 1, SYSUTCDATETIME())),
        (0x02, @user,  DATEADD(DAY, 1, SYSUTCDATETIME())),
        (0x03, @other, DATEADD(DAY, 1, SYSUTCDATETIME()));

    EXECUTE AS USER = N'app_reader';
    EXEC app.user_set_password @user, 'new-hash';
    REVERT;

    DECLARE @hash varchar(255) = (SELECT password_hash FROM app.users WHERE user_id = @user);
    EXEC tSQLt.AssertEqualsString 'new-hash', @hash;

    SELECT user_id INTO #actual FROM app.sessions;
    SELECT TOP (0) * INTO #expected FROM #actual;
    INSERT INTO #expected VALUES (@other);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_users.[test user_set_password rejects an unknown user]
AS
BEGIN
    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50003;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_set_password 999, 'new-hash';
END;
GO

CREATE PROCEDURE test_users.[test user_set_password rejects an empty hash]
AS
BEGIN
    DECLARE @user int;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_set_password @user, '';
END;
GO

/* ---------------------------------------------------------------------------
 * user_get / user_get_auth / user_list
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_users.[test user_get returns the user or no rows]
AS
BEGIN
    DECLARE @user int, @found test_util.user_row, @missing test_util.user_row;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @found   EXEC app.user_get @user;
    INSERT INTO @missing EXEC app.user_get 999;
    REVERT;

    DECLARE @login nvarchar(60) = (SELECT login_name FROM @found);
    EXEC tSQLt.AssertEqualsString N'taro', @login;
    IF EXISTS (SELECT 1 FROM @missing)
        EXEC tSQLt.Fail N'user_get returned a row for an unknown user.';
END;
GO

CREATE PROCEDURE test_users.[test user_get_auth finds a user by login_name or email with the hash]
AS
BEGIN
    DECLARE @user int;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;
    EXEC test_util.add_user N'jiro';

    DECLARE @by_login test_util.user_auth_row, @by_email test_util.user_auth_row, @missing test_util.user_auth_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @by_login EXEC app.user_get_auth N' taro ';
    INSERT INTO @by_email EXEC app.user_get_auth N'taro@example.com';
    INSERT INTO @missing  EXEC app.user_get_auth N'nobody';
    REVERT;

    SELECT 'login' AS by_what, user_id, password_hash INTO #actual FROM @by_login
    UNION ALL
    SELECT 'email', user_id, password_hash FROM @by_email;

    SELECT TOP (0) * INTO #expected FROM #actual;
    INSERT INTO #expected VALUES ('login', @user, 'hash-of-taro'), ('email', @user, 'hash-of-taro');
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';

    IF EXISTS (SELECT 1 FROM @missing)
        EXEC tSQLt.Fail N'user_get_auth returned a row for an unknown login.';
END;
GO

CREATE PROCEDURE test_users.[test user_list pages by user_id with total_count]
AS
BEGIN
    EXEC test_util.add_user N'u1';
    EXEC test_util.add_user N'u2';
    EXEC test_util.add_user N'u3';
    EXEC test_util.add_user N'u4';
    EXEC test_util.add_user N'u5';

    DECLARE @page test_util.user_list_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @page EXEC app.user_list @offset = 1, @limit = 2;
    REVERT;

    SELECT seq, login_name, total_count INTO #actual FROM @page;
    CREATE TABLE #expected (seq int, login_name nvarchar(60), total_count int);
    INSERT INTO #expected VALUES (1, N'u2', 5), (2, N'u3', 5);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

-- Out-of-range paging arguments are clamped to the default / maximum
CREATE PROCEDURE test_users.[test user_list normalizes offset and limit]
AS
BEGIN
    DECLARE @i int = 1;
    WHILE @i <= 25
    BEGIN
        DECLARE @name nvarchar(60) = CONCAT(N'u', FORMAT(@i, '00'));
        EXEC test_util.add_user @name;
        SET @i += 1;
    END;

    DECLARE @defaults test_util.user_list_row, @too_big test_util.user_list_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @defaults EXEC app.user_list @offset = -5, @limit = 0;
    INSERT INTO @too_big  EXEC app.user_list @offset = NULL, @limit = 1000;
    REVERT;

    DECLARE @defaults_count int = (SELECT COUNT(*) FROM @defaults);
    DECLARE @defaults_first nvarchar(60) = (SELECT login_name FROM @defaults WHERE seq = 1);
    DECLARE @too_big_count int = (SELECT COUNT(*) FROM @too_big);
    EXEC tSQLt.AssertEquals 20, @defaults_count;
    EXEC tSQLt.AssertEqualsString N'u01', @defaults_first;
    EXEC tSQLt.AssertEquals 25, @too_big_count;
END;
GO

/* ---------------------------------------------------------------------------
 * user_delete
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_users.[test user_delete deletes the user and cascades to sessions]
AS
BEGIN
    DECLARE @admin int, @user int;
    EXEC test_util.add_user N'admin', 'admin', 1, @admin OUTPUT;
    EXEC test_util.add_user N'taro', 'author', 1, @user OUTPUT;
    EXEC tSQLt.ApplyConstraint N'app.sessions', N'fk_sessions_user';
    INSERT INTO app.sessions (session_id, user_id, expires_at) VALUES
        (0x01, @user,  DATEADD(DAY, 1, SYSUTCDATETIME())),
        (0x02, @admin, DATEADD(DAY, 1, SYSUTCDATETIME()));

    EXECUTE AS USER = N'app_reader';
    EXEC app.user_delete @user;
    REVERT;

    SELECT user_id INTO #users FROM app.users;
    SELECT user_id INTO #sessions FROM app.sessions;
    CREATE TABLE #expected (user_id int);
    INSERT INTO #expected VALUES (@admin);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#users';
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#sessions';
END;
GO

CREATE PROCEDURE test_users.[test user_delete requires reassign_to_user_id when the user has posts]
AS
BEGIN
    DECLARE @user int;
    EXEC test_util.add_user N'admin', 'admin';
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;
    EXEC test_util.add_post @user, 'taro-post';

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50005;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_delete @user;
END;
GO

CREATE PROCEDURE test_users.[test user_delete reassigns posts to another user]
AS
BEGIN
    DECLARE @admin int, @user int;
    EXEC test_util.add_user N'admin', 'admin', 1, @admin OUTPUT;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;
    EXEC test_util.add_post @user, 'post-1';
    EXEC test_util.add_post @user, 'post-2';

    EXECUTE AS USER = N'app_reader';
    EXEC app.user_delete @user, @reassign_to_user_id = @admin;
    REVERT;

    SELECT slug, author_id INTO #actual FROM app.posts;
    SELECT TOP (0) * INTO #expected FROM #actual;
    INSERT INTO #expected VALUES ('post-1', @admin), ('post-2', @admin);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';

    IF EXISTS (SELECT 1 FROM app.users WHERE user_id = @user)
        EXEC tSQLt.Fail N'user was not deleted.';
END;
GO

CREATE PROCEDURE test_users.[test user_delete rejects an unknown reassign target]
AS
BEGIN
    DECLARE @user int;
    EXEC test_util.add_user N'admin', 'admin';
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;
    EXEC test_util.add_post @user, 'taro-post';

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50003;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_delete @user, @reassign_to_user_id = 999;
END;
GO

CREATE PROCEDURE test_users.[test user_delete rejects reassigning to the same user]
AS
BEGIN
    DECLARE @user int;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_delete @user, @reassign_to_user_id = @user;
END;
GO

CREATE PROCEDURE test_users.[test user_delete rejects deleting the last active admin]
AS
BEGIN
    DECLARE @admin int;
    EXEC test_util.add_user N'admin', 'admin', 1, @admin OUTPUT;

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50005;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_delete @admin;
END;
GO

CREATE PROCEDURE test_users.[test user_delete rejects an unknown user]
AS
BEGIN
    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50003;
    EXECUTE AS USER = N'app_reader';
    EXEC app.user_delete 999;
END;
GO

/* ---------------------------------------------------------------------------
 * Caller's transaction
 * ------------------------------------------------------------------------ */

-- When there is an outer transaction, do not roll it back; leave it to the caller
-- (the tSQLt test itself also runs inside a transaction)
CREATE PROCEDURE test_users.[test failing procedure keeps the caller transaction count]
AS
BEGIN
    DECLARE @admin int, @before int = @@TRANCOUNT, @after int, @error int;
    EXEC test_util.add_user N'admin', 'admin', 1, @admin OUTPUT;

    -- Only this test does not switch to app_reader, because EXECUTE AS / REVERT themselves fail (3930)
    -- inside an uncommittable transaction. This test checks transaction handling,
    -- not permissions.
    BEGIN TRY
        EXEC app.user_update @admin, N'admin@example.com', N'Admin', 'author', 1;  -- 50005
    END TRY
    BEGIN CATCH
        SET @error = ERROR_NUMBER();
        SET @after = @@TRANCOUNT;
    END CATCH;

    -- With XACT_ABORT ON, the transaction is now uncommittable.
    -- Only check values here without writing (tSQLt cleans up).
    IF @error IS NULL OR @error <> 50005 OR @after IS NULL OR @after <> @before
        RAISERROR('expected error 50005 and unchanged @@TRANCOUNT (before=%d, after=%d, error=%d)',
                  16, 1, @before, @after, @error);
END;
GO

REVERT;
GO
