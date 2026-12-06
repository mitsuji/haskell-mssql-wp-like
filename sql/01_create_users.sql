/*
 * 01_create_users.sql
 *   データベース・ログイン・ユーザー・スキーマの作成
 *
 *   - app_owner : ログインなしユーザー（WITHOUT LOGIN）。スキーマ app の所有者。
 *                 既定スキーマが app なので、以降のスクリプトは
 *                 EXECUTE AS USER = 'app_owner' で実行すれば "app." を書かずに
 *                 オブジェクトを作成・参照できる。
 *   - $(APP_LOGIN) : Haskell サーバ (mssql-simple) が接続するログイン/ユーザー。
 *                 既定スキーマ app、権限はスキーマ app のストアド実行 (EXECUTE) のみ。
 *                 テーブルへは所有権の連鎖によりストアド経由でのみアクセスする。
 *
 *   sqlcmd 変数: DB_NAME, APP_LOGIN, APP_PASSWORD
 *   sysadmin 相当の権限で実行すること。何度実行しても安全（冪等）。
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

-- OPENJSON / STRING_AGG などを使うため互換性レベル 130 以上を保証
IF (SELECT compatibility_level FROM sys.databases WHERE name = N'$(DB_NAME)') < 130
BEGIN
    ALTER DATABASE [$(DB_NAME)] SET COMPATIBILITY_LEVEL = 150;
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

USE [$(DB_NAME)];
GO

-- 管理用ログインなしユーザー（スキーマ app の所有者）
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

-- app_owner がスキーマ app 内にオブジェクトを作れるようにする
-- （スキーマに対する ALTER は所有者なので暗黙に持っている）
GRANT CREATE TABLE, CREATE VIEW, CREATE PROCEDURE, CREATE FUNCTION, CREATE TYPE TO app_owner;
GO

-- アプリケーション接続用ユーザー
IF USER_ID(N'$(APP_LOGIN)') IS NULL
BEGIN
    CREATE USER [$(APP_LOGIN)] FOR LOGIN [$(APP_LOGIN)] WITH DEFAULT_SCHEMA = app;
END
ELSE
BEGIN
    ALTER USER [$(APP_LOGIN)] WITH DEFAULT_SCHEMA = app;
END
GO

GRANT EXECUTE ON SCHEMA::app TO [$(APP_LOGIN)];
GO

PRINT N'01_create_users: done';
GO
