/*
 * 02_create_tables.sql
 *   テーブルの作成（既存テーブルは削除して作り直す ＝ データは消える）
 *
 *   app_owner として実行するので、スキーマ名 app. は書かない。
 *   日時はすべて UTC の datetime2(3)（mssql-simple では UTCTime で受け取れる）。
 *
 *   sqlcmd 変数: DB_NAME
 */
:on error exit
SET NOCOUNT ON;
GO

USE [$(DB_NAME)];
GO

EXECUTE AS USER = N'app_owner';
GO

-- 依存関係の逆順に削除
DROP TABLE IF EXISTS post_categories;
DROP TABLE IF EXISTS posts;
DROP TABLE IF EXISTS categories;
DROP TABLE IF EXISTS sessions;
DROP TABLE IF EXISTS users;
GO

------------------------------------------------------------------------------
-- users : 管理画面にログインするユーザー
--   role: admin  … 全権（ユーザー/カテゴリ管理、全記事の編集）
--         editor … 全記事の編集、カテゴリ管理
--         author … 自分の記事のみ編集
------------------------------------------------------------------------------
CREATE TABLE users (
    user_id         int IDENTITY(1,1) NOT NULL,
    login_name      nvarchar(60)      NOT NULL,
    email           nvarchar(254)     NOT NULL,
    display_name    nvarchar(100)     NOT NULL,
    password_hash   varchar(255)      NOT NULL,   -- bcrypt / argon2 の PHC 文字列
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
-- sessions : ログインセッション
--   session_id にはクッキーに渡すランダムトークンそのものではなく
--   その SHA-256 ハッシュ (32 bytes) を保存する。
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
-- categories : 記事カテゴリ（階層なし）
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
-- posts : ブログ記事
--   status: draft     … 下書き（非公開）
--           published … 公開（published_at <= 現在 のときだけ公開側に表示）
--           private   … 非公開（ログインユーザーのみ）
--   content は HTML（またはクライアント側で解釈する本文）をそのまま保存する。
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
-- post_categories : 記事とカテゴリの多対多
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
-- Web アプリ用ロールの参照制限
--   app_web_role はスキーマ app の SELECT を持つが、パスワードハッシュと
--   セッションは直接読ませない（user_get_auth / session_get_user 経由で読む）。
--   テーブルを作り直すと DENY も消えるので、ここで毎回付与する。
------------------------------------------------------------------------------
DENY SELECT ON users (password_hash) TO app_web_role;
DENY SELECT ON sessions TO app_web_role;
GO

------------------------------------------------------------------------------
-- 直接書き込み用ロールの権限（../server の hrr / persistent バックエンド）
--   app_writer_role は app_web_role のメンバー（SELECT, EXECUTE と上の DENY を受け継ぐ）。
--   セッション以外のテーブルに追加・更新・削除できる。業務ルール（入力チェック、権限、
--   「最後の admin」など）はアプリ側で守る。sessions はストアド経由のまま。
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
