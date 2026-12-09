/*
 * 03_insert_data.sql
 *   Inserts the initial data (intended to run right after 02_create_tables.sql).
 *
 *   - Administrator user admin (password hash from sqlcmd variable ADMIN_PASSWORD_HASH)
 *     The setup.sh default is the bcrypt hash of password "admin". Always change it before production use.
 *   - Category with slug "uncategorized"
 *   - Sample post
 *
 *   sqlcmd variables: DB_NAME, ADMIN_PASSWORD_HASH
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
VALUES (N'admin', N'admin@example.com', N'Administrator', '$(ADMIN_PASSWORD_HASH)', 'admin');
SET @admin_id = SCOPE_IDENTITY();

INSERT INTO categories (name, slug, description)
VALUES (N'Uncategorized', 'uncategorized', N'Posts with no category');
SET @category_id = SCOPE_IDENTITY();

INSERT INTO posts (author_id, title, slug, excerpt, content, status, published_at)
VALUES (
    @admin_id,
    N'Hello world!',
    'hello-world',
    N'This is the first post.',
    N'<p>Welcome. This is your first post. Edit or delete it, then start blogging!</p>',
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
