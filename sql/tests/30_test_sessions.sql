/*
 * 30_test_sessions.sql
 *   Unit tests for the session stored procedures (test class test_sessions)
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

EXEC tSQLt.NewTestClass N'test_sessions';
GO

CREATE PROCEDURE test_sessions.SetUp
AS
BEGIN
    EXEC test_util.fake_tables;
END;
GO

/* ---------------------------------------------------------------------------
 * session_create
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_sessions.[test session_create stores the session and returns expires_at]
AS
BEGIN
    DECLARE @user int, @actual test_util.expires_row;
    DECLARE @sid binary(32) = HASHBYTES('SHA2_256', 'token');
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;

    DECLARE @before datetime2(3) = SYSUTCDATETIME();
    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.session_create @sid, @user, @ttl_minutes = 60;
    REVERT;
    DECLARE @after datetime2(3) = SYSUTCDATETIME();

    DECLARE @returned datetime2(3) = (SELECT expires_at FROM @actual);
    DECLARE @stored datetime2(3), @stored_user int;
    SELECT @stored = expires_at, @stored_user = user_id FROM app.sessions WHERE session_id = @sid;

    EXEC tSQLt.AssertEquals @user, @stored_user;
    EXEC tSQLt.AssertEquals @stored, @returned;
    IF @returned NOT BETWEEN DATEADD(MINUTE, 60, @before) AND DATEADD(MINUTE, 60, @after)
        EXEC tSQLt.Fail N'expires_at must be 60 minutes after now.';
END;
GO

CREATE PROCEDURE test_sessions.[test session_create purges expired sessions]
AS
BEGIN
    DECLARE @user int, @actual test_util.expires_row;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;
    INSERT INTO app.sessions (session_id, user_id, expires_at) VALUES
        (0x01, @user, DATEADD(MINUTE, -1, SYSUTCDATETIME())),   -- expired
        (0x02, @user, DATEADD(MINUTE,  1, SYSUTCDATETIME()));   -- valid

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.session_create 0x03, @user;
    REVERT;

    SELECT session_id INTO #actual FROM app.sessions;
    CREATE TABLE #expected (session_id binary(32));
    INSERT INTO #expected VALUES (0x02), (0x03);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_sessions.[test session_create rejects an inactive user]
AS
BEGIN
    DECLARE @user int;
    EXEC test_util.add_user N'taro', 'author', 0, @user OUTPUT;

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50003;
    EXECUTE AS USER = N'app_reader';
    EXEC app.session_create 0x01, @user;
END;
GO

CREATE PROCEDURE test_sessions.[test session_create rejects a non positive ttl]
AS
BEGIN
    DECLARE @user int;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.session_create 0x01, @user, @ttl_minutes = 0;
END;
GO

CREATE PROCEDURE test_sessions.[test session_create rejects a null session_id]
AS
BEGIN
    DECLARE @user int;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;

    EXEC tSQLt.ExpectException @ExpectedErrorNumber = 50001;
    EXECUTE AS USER = N'app_reader';
    EXEC app.session_create NULL, @user;
END;
GO

/* ---------------------------------------------------------------------------
 * session_get_user
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_sessions.[test session_get_user returns the user of a valid session]
AS
BEGIN
    DECLARE @user int, @actual test_util.session_user_row;
    DECLARE @expires datetime2(3) = DATEADD(HOUR, 1, SYSUTCDATETIME());
    EXEC test_util.add_user N'taro', 'editor', 1, @user OUTPUT;
    INSERT INTO app.sessions (session_id, user_id, expires_at) VALUES (0x01, @user, @expires);

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @actual EXEC app.session_get_user 0x01;
    REVERT;

    SELECT user_id, login_name, role, expires_at INTO #actual FROM @actual;
    CREATE TABLE #expected (user_id int, login_name nvarchar(60), role varchar(20), expires_at datetime2(3));
    INSERT INTO #expected VALUES (@user, N'taro', 'editor', @expires);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_sessions.[test session_get_user returns nothing for expired unknown or inactive]
AS
BEGIN
    DECLARE @user int, @inactive int;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;
    EXEC test_util.add_user N'jiro', 'author', 0, @inactive OUTPUT;
    INSERT INTO app.sessions (session_id, user_id, expires_at) VALUES
        (0x01, @user,     DATEADD(MINUTE, -1, SYSUTCDATETIME())),   -- expired
        (0x02, @inactive, DATEADD(MINUTE,  1, SYSUTCDATETIME()));   -- inactive user

    DECLARE @expired test_util.session_user_row, @inactive_rows test_util.session_user_row,
            @unknown test_util.session_user_row;

    EXECUTE AS USER = N'app_reader';
    INSERT INTO @expired       EXEC app.session_get_user 0x01;
    INSERT INTO @inactive_rows EXEC app.session_get_user 0x02;
    INSERT INTO @unknown       EXEC app.session_get_user 0x03;
    REVERT;

    DECLARE @n int = (SELECT COUNT(*) FROM @expired) + (SELECT COUNT(*) FROM @inactive_rows)
                   + (SELECT COUNT(*) FROM @unknown);
    EXEC tSQLt.AssertEquals 0, @n;
END;
GO

/* ---------------------------------------------------------------------------
 * session_delete / session_purge_expired
 * ------------------------------------------------------------------------ */

CREATE PROCEDURE test_sessions.[test session_delete removes only the given session]
AS
BEGIN
    DECLARE @user int;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;
    INSERT INTO app.sessions (session_id, user_id, expires_at) VALUES
        (0x01, @user, DATEADD(HOUR, 1, SYSUTCDATETIME())),
        (0x02, @user, DATEADD(HOUR, 1, SYSUTCDATETIME()));

    EXECUTE AS USER = N'app_reader';
    EXEC app.session_delete 0x01;
    REVERT;

    SELECT session_id INTO #actual FROM app.sessions;
    CREATE TABLE #expected (session_id binary(32));
    INSERT INTO #expected VALUES (0x02);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_sessions.[test session_delete_user removes only the sessions of the user]
AS
BEGIN
    DECLARE @taro int, @hanako int;
    EXEC test_util.add_user N'taro', @user_id = @taro OUTPUT;
    EXEC test_util.add_user N'hanako', @user_id = @hanako OUTPUT;
    INSERT INTO app.sessions (session_id, user_id, expires_at) VALUES
        (0x01, @taro,   DATEADD(HOUR, 1, SYSUTCDATETIME())),
        (0x02, @taro,   DATEADD(HOUR, 1, SYSUTCDATETIME())),
        (0x03, @hanako, DATEADD(HOUR, 1, SYSUTCDATETIME()));

    EXECUTE AS USER = N'app_reader';
    EXEC app.session_delete_user @taro;
    REVERT;

    SELECT session_id INTO #actual FROM app.sessions;
    CREATE TABLE #expected (session_id binary(32));
    INSERT INTO #expected VALUES (0x03);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_sessions.[test session_purge_expired removes only expired sessions]
AS
BEGIN
    DECLARE @user int;
    EXEC test_util.add_user N'taro', @user_id = @user OUTPUT;
    INSERT INTO app.sessions (session_id, user_id, expires_at) VALUES
        (0x01, @user, DATEADD(MINUTE, -10, SYSUTCDATETIME())),
        (0x02, @user, DATEADD(MINUTE,  -1, SYSUTCDATETIME())),
        (0x03, @user, DATEADD(MINUTE,  10, SYSUTCDATETIME()));

    EXECUTE AS USER = N'app_reader';
    EXEC app.session_purge_expired;
    REVERT;

    SELECT session_id INTO #actual FROM app.sessions;
    CREATE TABLE #expected (session_id binary(32));
    INSERT INTO #expected VALUES (0x03);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

REVERT;
GO
