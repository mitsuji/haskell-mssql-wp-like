/*
 * 02_create_tables.sql
 *   Creates the tables (existing tables are dropped and recreated = data is lost).
 *
 *   Runs as app_owner, so the schema prefix app. is omitted.
 *   All timestamps are UTC datetime2(3) (mssql-simple reads them as UTCTime).
 *
 *   sqlcmd variables: DB_NAME
 */
:on error exit
SET NOCOUNT ON;
GO

USE [$(DB_NAME)];
GO

EXECUTE AS USER = N'app_owner';
GO

-- Drop in reverse dependency order
DROP TABLE IF EXISTS post_categories;
DROP TABLE IF EXISTS posts;
DROP TABLE IF EXISTS categories;
DROP TABLE IF EXISTS sessions;
DROP TABLE IF EXISTS users;
GO

------------------------------------------------------------------------------
-- users : users who log in to the admin console
--   role: admin  : full access (manage users/categories, edit all posts)
--         editor : edit all posts, manage categories
--         author : edit own posts only
------------------------------------------------------------------------------
CREATE TABLE users (
    user_id         int IDENTITY(1,1) NOT NULL,
    login_name      nvarchar(60)      NOT NULL,
    email           nvarchar(254)     NOT NULL,
    display_name    nvarchar(100)     NOT NULL,
    password_hash   varchar(255)      NOT NULL,   -- bcrypt / argon2 PHC string
    role            varchar(20)       NOT NULL CONSTRAINT df_users_role       DEFAULT ('author'),
    is_active       bit               NOT NULL CONSTRAINT df_users_is_active  DEFAULT (1),
    created_at      datetime2(3)      NOT NULL CONSTRAINT df_users_created_at DEFAULT (SYSUTCDATETIME()),
    updated_at      datetime2(3)      NOT NULL CONSTRAINT df_users_updated_at DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT pk_users            PRIMARY KEY CLUSTERED (user_id),
    CONSTRAINT uq_users_login_name UNIQUE (login_name),
    CONSTRAINT uq_users_email      UNIQUE (email),
    CONSTRAINT ck_users_role       CHECK (role IN ('admin', 'editor', 'author')),
    CONSTRAINT ck_users_login_name CHECK (LEN(login_name) > 0),
    CONSTRAINT ck_users_email      CHECK (email LIKE N'%_@_%')
);
GO

------------------------------------------------------------------------------
-- sessions : login sessions
--   session_id stores the SHA-256 hash (32 bytes) of the random token,
--   not the token itself that is sent in the cookie.
------------------------------------------------------------------------------
CREATE TABLE sessions (
    session_id      binary(32)        NOT NULL,
    user_id         int               NOT NULL,
    created_at      datetime2(3)      NOT NULL CONSTRAINT df_sessions_created_at DEFAULT (SYSUTCDATETIME()),
    expires_at      datetime2(3)      NOT NULL,
    CONSTRAINT pk_sessions      PRIMARY KEY CLUSTERED (session_id),
    CONSTRAINT fk_sessions_user FOREIGN KEY (user_id) REFERENCES users (user_id) ON DELETE CASCADE
);
CREATE INDEX ix_sessions_user_id    ON sessions (user_id);
CREATE INDEX ix_sessions_expires_at ON sessions (expires_at);
GO

------------------------------------------------------------------------------
-- categories : post categories (flat, no hierarchy)
------------------------------------------------------------------------------
CREATE TABLE categories (
    category_id     int IDENTITY(1,1) NOT NULL,
    name            nvarchar(100)     NOT NULL,
    slug            varchar(200)      NOT NULL,
    description     nvarchar(1000)    NULL,
    created_at      datetime2(3)      NOT NULL CONSTRAINT df_categories_created_at DEFAULT (SYSUTCDATETIME()),
    updated_at      datetime2(3)      NOT NULL CONSTRAINT df_categories_updated_at DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT pk_categories      PRIMARY KEY CLUSTERED (category_id),
    CONSTRAINT uq_categories_name UNIQUE (name),
    CONSTRAINT uq_categories_slug UNIQUE (slug)
);
GO

------------------------------------------------------------------------------
-- posts : blog posts
--   status: draft     : draft (not public)
--           published : published (shown on the public site only when published_at <= now)
--           private   : private (logged-in users only)
--   content is stored as-is: HTML (or body text interpreted on the client side).
------------------------------------------------------------------------------
CREATE TABLE posts (
    post_id         int IDENTITY(1,1) NOT NULL,
    author_id       int               NOT NULL,
    title           nvarchar(200)     NOT NULL,
    slug            varchar(200)      NOT NULL,
    excerpt         nvarchar(1000)    NULL,
    content         nvarchar(max)     NOT NULL CONSTRAINT df_posts_content    DEFAULT (N''),
    status          varchar(20)       NOT NULL CONSTRAINT df_posts_status     DEFAULT ('draft'),
    published_at    datetime2(3)      NULL,
    created_at      datetime2(3)      NOT NULL CONSTRAINT df_posts_created_at DEFAULT (SYSUTCDATETIME()),
    updated_at      datetime2(3)      NOT NULL CONSTRAINT df_posts_updated_at DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT pk_posts        PRIMARY KEY CLUSTERED (post_id),
    CONSTRAINT uq_posts_slug   UNIQUE (slug),
    CONSTRAINT fk_posts_author FOREIGN KEY (author_id) REFERENCES users (user_id),
    CONSTRAINT ck_posts_status CHECK (status IN ('draft', 'published', 'private')),
    CONSTRAINT ck_posts_published_at CHECK (status <> 'published' OR published_at IS NOT NULL)
);
CREATE INDEX ix_posts_status_published_at ON posts (status, published_at DESC);
CREATE INDEX ix_posts_author_id           ON posts (author_id);
GO

------------------------------------------------------------------------------
-- post_categories : many-to-many between posts and categories
------------------------------------------------------------------------------
CREATE TABLE post_categories (
    post_id         int NOT NULL,
    category_id     int NOT NULL,
    CONSTRAINT pk_post_categories          PRIMARY KEY CLUSTERED (post_id, category_id),
    CONSTRAINT fk_post_categories_post     FOREIGN KEY (post_id)     REFERENCES posts (post_id)          ON DELETE CASCADE,
    CONSTRAINT fk_post_categories_category FOREIGN KEY (category_id) REFERENCES categories (category_id) ON DELETE CASCADE
);
CREATE INDEX ix_post_categories_category_id ON post_categories (category_id);
GO

------------------------------------------------------------------------------
-- Read restrictions for the web app role
--   app_web_role has SELECT on schema app, but must not read password hashes or
--   sessions directly (they are read through user_get_auth / session_get_user).
--   Recreating the tables also drops the DENYs, so they are applied here every time.
------------------------------------------------------------------------------
DENY SELECT ON users (password_hash) TO app_web_role;
DENY SELECT ON sessions TO app_web_role;
GO

------------------------------------------------------------------------------
-- Permissions for the direct-write role (the hrr / persistent / beam backends in ../server)
--   app_writer_role is a member of app_web_role (inherits SELECT, EXECUTE and the DENYs above).
--   It can insert/update/delete in all tables except sessions. Business rules (input validation,
--   permissions, "the last admin", etc.) are enforced by the app. sessions stays stored-procedure-only.
------------------------------------------------------------------------------
GRANT INSERT, UPDATE, DELETE ON users           TO app_writer_role;
GRANT INSERT, UPDATE, DELETE ON categories      TO app_writer_role;
GRANT INSERT, UPDATE, DELETE ON posts           TO app_writer_role;
GRANT INSERT, UPDATE, DELETE ON post_categories TO app_writer_role;
GO

REVERT;
GO

PRINT N'02_create_tables: done';
GO
