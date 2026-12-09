/*
 * 00_grant_tsqlt.sql
 *   Grants permissions to run tSQLt tests as app_owner (run from install_tsqlt.sh)
 *
 *   Tests run as app_owner (EXECUTE AS USER = 'app_owner') and switch to app_reader
 *   only right before calling the stored procedure under test.
 *
 *   sqlcmd variables: DB_NAME
 */
:on error exit
SET NOCOUNT ON;
GO

USE [$(DB_NAME)];
GO

-- Execute tSQLt procedures/functions and read/write its result tables etc.
-- (ALTER is also granted because tSQLt.CaptureOutputLog and others use TRUNCATE)
GRANT EXECUTE, SELECT, INSERT, UPDATE, DELETE, ALTER ON SCHEMA::tSQLt TO app_owner;
-- Use tSQLt CLR types (tSQLt.Private) and table types
GRANT REFERENCES ON SCHEMA::tSQLt TO app_owner;
-- tSQLt.NewTestClass creates a schema for each test class
GRANT CREATE SCHEMA TO app_owner;
-- FakeTable marks tables with extended properties and enumerates test classes
GRANT VIEW DEFINITION TO app_owner;
GO

PRINT N'00_grant_tsqlt: done';
GO
