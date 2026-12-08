/*
 * 60_test_security.sql
 *   Unit tests for permissions (test class test_security)
 *
 *   - app_reader can only read and execute (no insert/update/delete on tables)
 *   - app_web_role cannot read the password_hash column or the sessions table directly,
 *     and has no insert/update/delete permissions on tables
 *   - app_writer_role is a member of app_web_role and additionally has only
 *     insert/update/delete on tables other than sessions
 *
 *   FakeTable is not used here (fake tables do not carry the original tables' permissions).
 *   Writes are attempted with WHERE 1 = 0, so no data changes.
 */
:on error exit
SET NOCOUNT ON;
GO

USE [$(DB_NAME)];
GO

EXECUTE AS USER = N'app_owner';
GO

EXEC tSQLt.NewTestClass N'test_security';
GO

CREATE PROCEDURE test_security.[test app_reader cannot insert update or delete any table]
AS
BEGIN
    DECLARE @results TABLE (table_name sysname, action varchar(10), error_number int);
    DECLARE @table sysname, @cmd nvarchar(max), @action varchar(10);

    DECLARE tables CURSOR LOCAL FAST_FORWARD FOR
        SELECT t.name, a.action
        FROM sys.tables AS t
        CROSS JOIN (VALUES ('INSERT'), ('UPDATE'), ('DELETE')) AS a(action)
        WHERE t.schema_id = SCHEMA_ID(N'app');
    OPEN tables;
    FETCH NEXT FROM tables INTO @table, @action;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @cmd = CASE @action
            WHEN 'INSERT' THEN N'INSERT INTO app.' + QUOTENAME(@table) + N' DEFAULT VALUES;'
            WHEN 'UPDATE' THEN N'UPDATE app.' + QUOTENAME(@table) + N' SET '
                               + (SELECT TOP (1) QUOTENAME(name) FROM sys.columns
                                  WHERE object_id = OBJECT_ID(N'app.' + QUOTENAME(@table))
                                    AND is_identity = 0 ORDER BY column_id)
                               + N' = ' + (SELECT TOP (1) QUOTENAME(name) FROM sys.columns
                                  WHERE object_id = OBJECT_ID(N'app.' + QUOTENAME(@table))
                                    AND is_identity = 0 ORDER BY column_id)
                               + N' WHERE 1 = 0;'
            ELSE N'DELETE FROM app.' + QUOTENAME(@table) + N' WHERE 1 = 0;'
        END;

        BEGIN TRY
            EXECUTE AS USER = N'app_reader';
            EXEC sys.sp_executesql @cmd;
            REVERT;
            INSERT INTO @results VALUES (@table, @action, NULL);
        END TRY
        BEGIN CATCH
            REVERT;   -- a permission error does not make the transaction uncommittable, so the switch can be reverted
            INSERT INTO @results VALUES (@table, @action, ERROR_NUMBER());
        END CATCH;

        FETCH NEXT FROM tables INTO @table, @action;
    END;
    CLOSE tables;
    DEALLOCATE tables;

    -- 229 = permission denied
    SELECT table_name, action, error_number INTO #actual FROM @results;
    SELECT table_name, action, 229 AS error_number INTO #expected FROM @results;
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_security.[test app_reader can read every table and execute procedures]
AS
BEGIN
    DECLARE @missing nvarchar(max);

    EXECUTE AS USER = N'app_reader';
    SELECT @missing = STRING_AGG(o.name, N', ')
    FROM sys.objects AS o
    WHERE o.schema_id = SCHEMA_ID(N'app')
      AND ((o.type = 'U'  AND HAS_PERMS_BY_NAME(N'app.' + QUOTENAME(o.name), 'OBJECT', 'SELECT') = 0)
        OR (o.type = 'IF' AND HAS_PERMS_BY_NAME(N'app.' + QUOTENAME(o.name), 'OBJECT', 'SELECT') = 0)
        OR (o.type = 'P'  AND HAS_PERMS_BY_NAME(N'app.' + QUOTENAME(o.name), 'OBJECT', 'EXECUTE') = 0));
    REVERT;

    IF @missing IS NOT NULL
        EXEC tSQLt.Fail N'app_reader lacks permissions on: ', @missing;
END;
GO

CREATE PROCEDURE test_security.[test app_web_role is denied password_hash and sessions]
AS
BEGIN
    -- Catalog view columns use a different collation than the DB, so normalize them for comparison
    SELECT OBJECT_NAME(p.major_id) COLLATE DATABASE_DEFAULT AS object_name,
           COL_NAME(p.major_id, p.minor_id) COLLATE DATABASE_DEFAULT AS column_name,
           p.permission_name COLLATE DATABASE_DEFAULT AS permission_name,
           p.state_desc COLLATE DATABASE_DEFAULT AS state_desc
    INTO #actual
    FROM sys.database_permissions AS p
    WHERE p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'app_web_role')
      AND p.class = 1;   -- object/column level

    CREATE TABLE #expected (object_name sysname, column_name sysname NULL,
                            permission_name nvarchar(128), state_desc nvarchar(60));
    INSERT INTO #expected VALUES
        (N'users',    N'password_hash', N'SELECT', N'DENY'),
        (N'sessions', NULL,             N'SELECT', N'DENY');
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_security.[test app_web_role has only select and execute on schema app]
AS
BEGIN
    SELECT p.permission_name COLLATE DATABASE_DEFAULT AS permission_name,
           p.state_desc COLLATE DATABASE_DEFAULT AS state_desc
    INTO #actual
    FROM sys.database_permissions AS p
    WHERE p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'app_web_role')
      AND p.class = 3   -- schema level
      AND p.major_id = SCHEMA_ID(N'app');

    CREATE TABLE #expected (permission_name nvarchar(128), state_desc nvarchar(60));
    INSERT INTO #expected VALUES (N'EXECUTE', N'GRANT'), (N'SELECT', N'GRANT');
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_security.[test app_writer_role can write every table but sessions]
AS
BEGIN
    SELECT OBJECT_NAME(p.major_id) COLLATE DATABASE_DEFAULT AS object_name,
           p.permission_name COLLATE DATABASE_DEFAULT AS permission_name,
           p.state_desc COLLATE DATABASE_DEFAULT AS state_desc
    INTO #actual
    FROM sys.database_permissions AS p
    WHERE p.grantee_principal_id = DATABASE_PRINCIPAL_ID(N'app_writer_role');

    CREATE TABLE #expected (object_name sysname, permission_name nvarchar(128), state_desc nvarchar(60));
    INSERT INTO #expected
    SELECT t.name, a.permission_name, N'GRANT'
    FROM (VALUES (N'users'), (N'categories'), (N'posts'), (N'post_categories')) AS t(name)
    CROSS JOIN (VALUES (N'INSERT'), (N'UPDATE'), (N'DELETE')) AS a(permission_name);
    EXEC tSQLt.AssertEqualsTable N'#expected', N'#actual';
END;
GO

CREATE PROCEDURE test_security.[test app_writer_role is a member of app_web_role]
AS
BEGIN
    IF NOT EXISTS (SELECT 1 FROM sys.database_role_members
                   WHERE role_principal_id = DATABASE_PRINCIPAL_ID(N'app_web_role')
                     AND member_principal_id = DATABASE_PRINCIPAL_ID(N'app_writer_role'))
        EXEC tSQLt.Fail N'app_writer_role must be a member of app_web_role (its SELECT, EXECUTE and DENY).';
END;
GO

REVERT;
GO
