/*
 * 00_grant_tsqlt.sql
 *   tSQLt のテストを app_owner で実行するための権限付与（install_tsqlt.sh から実行）
 *
 *   テストは app_owner で実行し（EXECUTE AS USER = 'app_owner'）、
 *   テスト対象のストアドを呼ぶ直前だけ app_reader に切り替える。
 *
 *   sqlcmd 変数: DB_NAME
 */
:on error exit
SET NOCOUNT ON;
GO

USE [$(DB_NAME)];
GO

-- tSQLt のプロシージャ・関数の実行と、結果テーブル等への読み書き
-- （tSQLt.CaptureOutputLog などに TRUNCATE を使う箇所があるので ALTER も付与する）
GRANT EXECUTE, SELECT, INSERT, UPDATE, DELETE, ALTER ON SCHEMA::tSQLt TO app_owner;
-- tSQLt の CLR 型 (tSQLt.Private) と、テーブル型を使う
GRANT REFERENCES ON SCHEMA::tSQLt TO app_owner;
-- tSQLt.NewTestClass がテストクラス用のスキーマを作る
GRANT CREATE SCHEMA TO app_owner;
-- FakeTable が拡張プロパティでテーブルに印を付ける・テストクラスを列挙する
GRANT VIEW DEFINITION TO app_owner;
GO

PRINT N'00_grant_tsqlt: done';
GO
