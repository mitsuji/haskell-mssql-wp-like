/*
 * 01_create_users.sql
 *   データベース・ログイン・ユーザー・スキーマの作成
 *
 *   - app_owner : ログインなしユーザー（WITHOUT LOGIN）。スキーマ app の所有者。
 *                 既定スキーマが app なので、以降のスクリプトは
 *                 EXECUTE AS USER = 'app_owner' で実行すれば "app." を書かずに
 *                 オブジェクトを作成・参照できる。
 *   - app_reader : ログインなしユーザー（WITHOUT LOGIN）。既定スキーマ app。
 *                 スキーマ app の全オブジェクトの読み取り (SELECT) と実行 (EXECUTE) のみ。
 *                 tSQLt の単体テストは app_owner で実行し、テスト対象のストアドを
 *                 呼ぶ直前に EXECUTE AS USER = 'app_reader' で切り替え、REVERT で戻す。
 *                 そのため app_owner に app_reader の IMPERSONATE 権限を付与する。
 *   - app_web_role : Web アプリ用のデータベースロール。
 *                 スキーマ app の SELECT と EXECUTE。追加・更新・削除の権限は持たず、
 *                 書き込みはストアド経由（所有権の連鎖）でのみ行う。
 *                 password_hash 列と sessions テーブルの直接参照は
 *                 02_create_tables.sql でテーブル作成後に DENY する。
 *   - app_writer_role : テーブルへ直接書き込む Web アプリ用のデータベースロール
 *                 （../server の hrr / persistent バックエンド）。app_web_role のメンバーなので
 *                 その権限（SELECT, EXECUTE）と DENY をそのまま持ち、さらに users, categories,
 *                 posts, post_categories の INSERT / UPDATE / DELETE を持つ（02_create_tables.sql
 *                 でテーブル作成後に GRANT する）。sessions には書き込めない（ストアド経由）。
 *   - $(APP_LOGIN) : Haskell サーバが接続するログイン/ユーザー（書き込みはストアド経由。
 *                 mssql-simple / hdbc バックエンド）。既定スキーマ app、app_web_role のメンバー。
 *   - $(WRITER_LOGIN) : テーブルへ直接書き込むバックエンド（hrr / persistent）が接続する
 *                 ログイン/ユーザー。既定スキーマ app、app_writer_role のメンバー。
 *                 WRITER_ENABLED = 1 のときだけ作る。
 *
 *   sqlcmd 変数: DB_NAME, APP_LOGIN, APP_PASSWORD, WRITER_ENABLED, WRITER_LOGIN, WRITER_PASSWORD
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

-- 行のバージョン管理を有効にする
--   READ_COMMITTED_SNAPSHOT : 既定の READ COMMITTED で、読み取りが書き込みを待たない
--                             （直前にコミットされた版を読む）。共有ロックを取らないので
--                             読み取りと書き込みの間のブロッキング・デッドロックがなくなり、
--                             NOLOCK などのヒントは不要。
--   ALLOW_SNAPSHOT_ISOLATION : 複数の SELECT を同じ時点のデータで読みたいときに
--                             SET TRANSACTION ISOLATION LEVEL SNAPSHOT を使えるようにする。
--   READ_COMMITTED_SNAPSHOT の変更は他の接続を切断するので、OFF のときだけ実行する。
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

-- 読み取りと実行だけのログインなしユーザー（単体テストなど用）
IF USER_ID(N'app_reader') IS NULL
BEGIN
    CREATE USER app_reader WITHOUT LOGIN WITH DEFAULT_SCHEMA = app;
END
GO

GRANT SELECT, EXECUTE ON SCHEMA::app TO app_reader;
GO

-- 単体テストの中で app_owner から app_reader に切り替えられるようにする
GRANT IMPERSONATE ON USER::app_reader TO app_owner;
GO

-- Web アプリ用ロール（読み取り + ストアド実行。直接の追加・更新・削除は不可）
IF DATABASE_PRINCIPAL_ID(N'app_web_role') IS NULL
BEGIN
    CREATE ROLE app_web_role AUTHORIZATION dbo;
END
GO

GRANT SELECT, EXECUTE ON SCHEMA::app TO app_web_role;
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

ALTER ROLE app_web_role ADD MEMBER [$(APP_LOGIN)];
-- 権限はロールで管理する（旧版で直接付与していた権限を外す）
REVOKE EXECUTE ON SCHEMA::app FROM [$(APP_LOGIN)];
GO

-- 直接書き込み用ロール（app_web_role の権限 + テーブルの INSERT / UPDATE / DELETE）
IF DATABASE_PRINCIPAL_ID(N'app_writer_role') IS NULL
BEGIN
    CREATE ROLE app_writer_role AUTHORIZATION dbo;
END
GO

ALTER ROLE app_web_role ADD MEMBER app_writer_role;
GO

-- 直接書き込むバックエンドの接続用ユーザー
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
