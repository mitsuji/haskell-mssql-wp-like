{-# LANGUAGE NoFieldSelectors #-}

-- | mssql-simple のバックエンド: 読み取りも書き込みも、すべてストアドプロシージャで行う
--
-- * ストアドは 'callProc' で呼び、結果セットを "WpLike.Backend.MssqlSimple.Rows" の
--   'Database.MSSQLServer.Query.FromRow' で受け取る（列の順序で対応づける）。
-- * 引数・結果の仕様は ../sql/README.md の「ストアドプロシージャ」を参照。
-- * 業務エラー (THROW 50001〜50005) は 'SqlError' として投げられる。
module WpLike.Backend.MssqlSimple
  ( newRepo
  ) where

import Control.Exception (fromException)
import Data.Aeson (encode)
import Data.ByteString (ByteString)
import Data.ByteString.Lazy qualified as LB
import Data.Text (Text)
import Data.Text.Encoding (decodeUtf8)
import Data.Time (UTCTime)
import Database.MSSQLServer.Query (Only (..), Param, SqlError (..), (=:))
import WpLike.Backend.MssqlSimple.Db
import WpLike.Backend.MssqlSimple.Rows
import WpLike.Config (Config (..))
import WpLike.Error (fromDbError)
import WpLike.Model
import WpLike.Repo (PostListFilter (..), Repo (..))

newRepo :: Config -> IO Repo
newRepo config = do
  db <- newDb config.db config.dbPoolSize
  pure
    Repo
      { backendName = "mssql-simple"
      , ping = ping db
      , classifyError = \e -> do
          err :: SqlError <- fromException e
          fromDbError err.sqlErrorNumber err.sqlErrorMessage
      , userCreate = userCreate db
      , userUpdate = userUpdate db
      , userSetPassword = userSetPassword db
      , userGet = userGet db
      , userGetAuth = userGetAuth db
      , userList = userList db
      , userDelete = userDelete db
      , sessionCreate = sessionCreate db
      , sessionGetUser = sessionGetUser db
      , sessionDelete = sessionDelete db
      , categoryList = categoryList db
      , categoryCreate = categoryCreate db
      , categoryUpdate = categoryUpdate db
      , categoryDelete = categoryDelete db
      , postCreate = postCreate db
      , postUpdate = postUpdate db
      , postDelete = postDelete db
      , postGet = postGet db
      , postGetPublished = postGetPublished db
      , postList = postList db
      , postListPublished = postListPublished db
      }

------------------------------------------------------------------------------
-- ユーザー

userCreate :: Db -> UserCreateReq -> Text -> IO User
userCreate db r passwordHash =
  procOne db "user_create"
    [ "@login_name" =: r.loginName
    , "@email" =: r.email
    , "@display_name" =: r.displayName
    , "@password_hash" =: passwordHash
    , "@role" =: maybe Author id r.role
    ]

userUpdate :: Db -> Int -> UserUpdateReq -> IO User
userUpdate db uid r =
  procOne db "user_update"
    [ "@user_id" =: uid
    , "@email" =: r.email
    , "@display_name" =: r.displayName
    , "@role" =: r.role
    , "@is_active" =: r.isActive
    ]

-- | パスワードハッシュを更新する。そのユーザーのセッションはすべて削除される。
userSetPassword :: Db -> Int -> Text -> IO ()
userSetPassword db uid passwordHash =
  procExec db "user_set_password" ["@user_id" =: uid, "@password_hash" =: passwordHash]

userGet :: Db -> Int -> IO (Maybe User)
userGet db uid = procMaybe db "user_get" ["@user_id" =: uid]

-- | ログイン名またはメールアドレスで検索し、パスワードハッシュと一緒に返す
userGetAuth :: Db -> Text -> IO (Maybe AuthUser)
userGetAuth db login = procMaybe db "user_get_auth" ["@login" =: login]

userList :: Db -> Int -> Int -> IO ([User], Int)
userList db offset limit =
  withTotals <$> procRows db "user_list" ["@offset" =: offset, "@limit" =: limit]

-- | 記事を持つユーザーを削除するときは、記事の引き継ぎ先が必要
userDelete :: Db -> Int -> Maybe Int -> IO ()
userDelete db uid reassignTo =
  procExec db "user_delete" ["@user_id" =: uid, "@reassign_to_user_id" =: reassignTo]

------------------------------------------------------------------------------
-- セッション

-- | @sessionId@ はクッキーのトークンの SHA-256 (32 bytes)。有効期限を返す。
sessionCreate :: Db -> ByteString -> Int -> Int -> IO UTCTime
sessionCreate db sessionId uid ttlMinutes =
  fromOnly
    <$> procOne db "session_create"
      ["@session_id" =: sessionId, "@user_id" =: uid, "@ttl_minutes" =: ttlMinutes]

-- | 有効なセッションのユーザー（期限切れ・無効ユーザーなら 'Nothing'）
sessionGetUser :: Db -> ByteString -> IO (Maybe SessionUser)
sessionGetUser db sessionId = procMaybe db "session_get_user" ["@session_id" =: sessionId]

sessionDelete :: Db -> ByteString -> IO ()
sessionDelete db sessionId = procExec db "session_delete" ["@session_id" =: sessionId]

------------------------------------------------------------------------------
-- カテゴリ

categoryList :: Db -> IO [CategoryStats]
categoryList db = procRows db "category_list" []

categoryCreate :: Db -> CategoryReq -> IO Category
categoryCreate db r =
  procOne db "category_create"
    ["@name" =: r.name, "@slug" =: r.slug, "@description" =: r.description]

categoryUpdate :: Db -> Int -> CategoryReq -> IO Category
categoryUpdate db cid r =
  procOne db "category_update"
    ["@category_id" =: cid, "@name" =: r.name, "@slug" =: r.slug, "@description" =: r.description]

categoryDelete :: Db -> Int -> IO ()
categoryDelete db cid = procExec db "category_delete" ["@category_id" =: cid]

------------------------------------------------------------------------------
-- 記事

postCreate :: Db -> Int -> PostReq -> IO Post
postCreate db actor r = procOne db "post_create" (["@actor_user_id" =: actor] <> postParams r)

postUpdate :: Db -> Int -> Int -> PostReq -> IO Post
postUpdate db actor pid r =
  procOne db "post_update" (["@actor_user_id" =: actor, "@post_id" =: pid] <> postParams r)

postParams :: PostReq -> [Param]
postParams r =
  [ "@title" =: r.title
  , "@slug" =: r.slug
  , "@excerpt" =: r.excerpt
  , "@content" =: maybe "" id r.content
  , "@status" =: maybe Draft id r.status
  , "@published_at" =: r.publishedAt
  , "@category_ids" =: fmap jsonText r.categoryIds
  ]
  where
    jsonText :: [Int] -> Text
    jsonText = decodeUtf8 . LB.toStrict . encode

postDelete :: Db -> Int -> Int -> IO ()
postDelete db actor pid = procExec db "post_delete" ["@actor_user_id" =: actor, "@post_id" =: pid]

-- | 管理画面用。状態を問わない
postGet :: Db -> Int -> IO (Maybe Post)
postGet db pid = procMaybe db "post_get" ["@post_id" =: pid]

-- | 公開側。公開中の記事だけ
postGetPublished :: Db -> Text -> IO (Maybe Post)
postGetPublished db slug = procMaybe db "post_get_published" ["@slug" =: slug]

postList :: Db -> PostListFilter -> Int -> Int -> IO ([Post], Int)
postList db f offset limit =
  withTotals
    <$> procRows db "post_list"
      [ "@status" =: f.status
      , "@author_id" =: f.authorId
      , "@category_id" =: f.categoryId
      , "@search" =: f.search
      , "@offset" =: offset
      , "@limit" =: limit
      ]

postListPublished :: Db -> Maybe Text -> Int -> Int -> IO ([Post], Int)
postListPublished db categorySlug offset limit =
  withTotals
    <$> procRows db "post_list_published"
      ["@category_slug" =: categorySlug, "@offset" =: offset, "@limit" =: limit]

------------------------------------------------------------------------------

-- | 一覧の行と総件数に分ける（0 行なら総件数は 0）
withTotals :: [WithTotal a] -> ([a], Int)
withTotals rows =
  ( [a | WithTotal a _ <- rows]
  , case rows of
      WithTotal _ n : _ -> n
      [] -> 0
  )
