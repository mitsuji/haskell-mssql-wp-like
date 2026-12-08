/*
 * 03_insert_data.sql
 *   初期データの投入（02_create_tables.sql の直後に実行する想定）
 *
 *   - 管理者ユーザー admin（パスワードハッシュは sqlcmd 変数 ADMIN_PASSWORD_HASH）
 *     setup.sh の既定値はパスワード "admin" の bcrypt ハッシュ。運用前に必ず変更すること。
 *   - カテゴリ「未分類」
 *   - サンプル記事
 *
 *   sqlcmd 変数: DB_NAME, ADMIN_PASSWORD_HASH
 */
:on error exit
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO

USE [$(DB_NAME)];
GO

EXECUTE AS USER = N'app_owner';
GO

BEGIN TRANSACTION;

DECLARE @admin_id    int;
DECLARE @category_id int;
DECLARE @post_id     int;

INSERT INTO users (login_name, email, display_name, password_hash, role)
VALUES (N'admin', N'admin@example.com', N'管理者', '$(ADMIN_PASSWORD_HASH)', 'admin');
SET @admin_id = SCOPE_IDENTITY();

INSERT INTO categories (name, slug, description)
VALUES (N'未分類', 'uncategorized', N'カテゴリが指定されていない記事');
SET @category_id = SCOPE_IDENTITY();

INSERT INTO posts (author_id, title, slug, excerpt, content, status, published_at)
VALUES (
    @admin_id,
    N'Hello world!',
    'hello-world',
    N'最初の記事です。',
    N'<p>ようこそ。これは最初の記事です。編集または削除してから、ブログを始めてください。</p>',
    'published',
    SYSUTCDATETIME()
);
SET @post_id = SCOPE_IDENTITY();

INSERT INTO post_categories (post_id, category_id) VALUES (@post_id, @category_id);

COMMIT TRANSACTION;
GO

REVERT;
GO

PRINT N'03_insert_data: done';
GO
