/*
 * 01_create_users.sql
 *   Creates the database, logins, users, and schema.
 *
 *   - app_owner : User without a login (WITHOUT LOGIN). Owner of schema app.
 *                 Its default schema is app, so later scripts run with
 *                 EXECUTE AS USER = 'app_owner' can create and reference objects
 *                 without writing "app.".
 *   - app_reader : User without a login (WITHOUT LOGIN). Default schema app.
 *                 Only reads (SELECT) and executes (EXECUTE) all objects in schema app.
 *                 tSQLt unit tests run as app_owner, switch with
 *                 EXECUTE AS USER = 'app_reader' right before calling the stored procedure
 *                 under test, and switch back with REVERT.
 *                 Therefore app_owner is granted IMPERSONATE on app_reader.
 *   - app_web_role : Database role for the web app.
 *                 SELECT and EXECUTE on schema app. It has no insert/update/delete
 *                 permissions; writes happen only through stored procedures (ownership chaining).
 *                 Direct access to the password_hash column and the sessions table is
 *                 DENYed in 02_create_tables.sql after the tables are created.
 *   - app_writer_role : Database role for web apps that write to tables directly
 *                 (the hrr / persistent / beam backends in ../server). As a member of app_web_role
 *                 it inherits that role's permissions (SELECT, EXECUTE) and DENYs, and also has
 *                 INSERT / UPDATE / DELETE on users, categories, posts, post_categories
 *                 (GRANTed in 02_create_tables.sql after the tables are created).
 *                 It cannot write to sessions (stored procedures only).
 *   - $(APP_LOGIN) : Login/user the Haskell server connects as (writes go through stored
 *                 procedures; mssql-simple / hdbc backends). Default schema app, member of app_web_role.
 *   - $(WRITER_LOGIN) : Login/user that the backends writing tables directly (hrr / persistent / beam)
 *                 connect as. Default schema app, member of app_writer_role.
 *                 Created only when WRITER_ENABLED = 1.
 *
 *   sqlcmd variables: DB_NAME, APP_LOGIN, APP_PASSWORD, WRITER_ENABLED, WRITER_LOGIN, WRITER_PASSWORD
 *   Run with sysadmin-level permissions. Safe to run repeatedly (idempotent).
 */
:on error exit
SET NOCOUNT ON;
GO

USE master;
GO

IF DB_ID(N'$(DB_NAME)') IS NULL
BEGIN
    CREATE DATABASE [$(DB_NAME)];
END
GO

-- Ensure compatibility level 130 or higher, required for OPENJSON / STRING_AGG etc.
IF (SELECT compatibility_level FROM sys.databases WHERE name = N'$(DB_NAME)') < 130
BEGIN
    ALTER DATABASE [$(DB_NAME)] SET COMPATIBILITY_LEVEL = 150;
END
GO

-- Enable row versioning
--   READ_COMMITTED_SNAPSHOT : Under the default READ COMMITTED, reads do not wait for writes
--                             (they read the last committed version). No shared locks are taken,
--                             so blocking and deadlocks between readers and writers go away,
--                             and hints such as NOLOCK are unnecessary.
--   ALLOW_SNAPSHOT_ISOLATION : Allows SET TRANSACTION ISOLATION LEVEL SNAPSHOT when several
--                             SELECTs need to read data as of the same point in time.
--   Changing READ_COMMITTED_SNAPSHOT disconnects other sessions, so run it only when it is OFF.
IF EXISTS (SELECT 1 FROM sys.databases
           WHERE name = N'$(DB_NAME)' AND is_read_committed_snapshot_on = 0)
BEGIN
    ALTER DATABASE [$(DB_NAME)] SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE;
END
GO

IF EXISTS (SELECT 1 FROM sys.databases
           WHERE name = N'$(DB_NAME)' AND snapshot_isolation_state = 0)
BEGIN
    ALTER DATABASE [$(DB_NAME)] SET ALLOW_SNAPSHOT_ISOLATION ON;
END
GO

IF SUSER_ID(N'$(APP_LOGIN)') IS NULL
BEGIN
    CREATE LOGIN [$(APP_LOGIN)]
        WITH PASSWORD = N'$(APP_PASSWORD)',
             DEFAULT_DATABASE = [$(DB_NAME)],
             CHECK_POLICY = ON,
             CHECK_EXPIRATION = OFF;
END
GO

IF $(WRITER_ENABLED) = 1 AND SUSER_ID(N'$(WRITER_LOGIN)') IS NULL
BEGIN
    CREATE LOGIN [$(WRITER_LOGIN)]
        WITH PASSWORD = N'$(WRITER_PASSWORD)',
             DEFAULT_DATABASE = [$(DB_NAME)],
             CHECK_POLICY = ON,
             CHECK_EXPIRATION = OFF;
END
GO

USE [$(DB_NAME)];
GO

-- Administrative user without a login (owner of schema app)
IF USER_ID(N'app_owner') IS NULL
BEGIN
    CREATE USER app_owner WITHOUT LOGIN WITH DEFAULT_SCHEMA = app;
END
GO

IF SCHEMA_ID(N'app') IS NULL
BEGIN
    EXEC (N'CREATE SCHEMA app AUTHORIZATION app_owner;');
END
GO

-- Allow app_owner to create objects in schema app
-- (as the owner, it implicitly has ALTER on the schema)
GRANT CREATE TABLE, CREATE VIEW, CREATE PROCEDURE, CREATE FUNCTION, CREATE TYPE TO app_owner;
GO

-- User without a login that can only read and execute (for unit tests, etc.)
IF USER_ID(N'app_reader') IS NULL
BEGIN
    CREATE USER app_reader WITHOUT LOGIN WITH DEFAULT_SCHEMA = app;
END
GO

GRANT SELECT, EXECUTE ON SCHEMA::app TO app_reader;
GO

-- Allow switching from app_owner to app_reader inside unit tests
GRANT IMPERSONATE ON USER::app_reader TO app_owner;
GO

-- Role for the web app (read + execute stored procedures; no direct insert/update/delete)
IF DATABASE_PRINCIPAL_ID(N'app_web_role') IS NULL
BEGIN
    CREATE ROLE app_web_role AUTHORIZATION dbo;
END
GO

GRANT SELECT, EXECUTE ON SCHEMA::app TO app_web_role;
GO

-- User for the application connection
IF USER_ID(N'$(APP_LOGIN)') IS NULL
BEGIN
    CREATE USER [$(APP_LOGIN)] FOR LOGIN [$(APP_LOGIN)] WITH DEFAULT_SCHEMA = app;
END
ELSE
BEGIN
    ALTER USER [$(APP_LOGIN)] WITH DEFAULT_SCHEMA = app;
END
GO

ALTER ROLE app_web_role ADD MEMBER [$(APP_LOGIN)];
-- Permissions are managed through the role (remove permissions granted directly by older versions)
REVOKE EXECUTE ON SCHEMA::app FROM [$(APP_LOGIN)];
GO

-- Role for direct writes (app_web_role permissions + INSERT / UPDATE / DELETE on tables)
IF DATABASE_PRINCIPAL_ID(N'app_writer_role') IS NULL
BEGIN
    CREATE ROLE app_writer_role AUTHORIZATION dbo;
END
GO

ALTER ROLE app_web_role ADD MEMBER app_writer_role;
GO

-- Connection user for the backends that write directly
IF $(WRITER_ENABLED) = 1
BEGIN
    IF USER_ID(N'$(WRITER_LOGIN)') IS NULL
        CREATE USER [$(WRITER_LOGIN)] FOR LOGIN [$(WRITER_LOGIN)] WITH DEFAULT_SCHEMA = app;
    ELSE
        ALTER USER [$(WRITER_LOGIN)] WITH DEFAULT_SCHEMA = app;
    ALTER ROLE app_writer_role ADD MEMBER [$(WRITER_LOGIN)];
END
GO

PRINT N'01_create_users: done';
GO
