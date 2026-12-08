{-# LANGUAGE NoFieldSelectors #-}

-- | mssql-simple backend: all reads and writes go through stored procedures
--
-- * Stored procedures are called with 'callProc', and result sets are received via
--   'Database.MSSQLServer.Query.FromRow' in "WpLike.Backend.MssqlSimple.Rows" (matched by column order).
-- * For argument and result specifications, see "Stored procedures" in ../sql/README.md.
-- * Business errors (THROW 50001-50005) are thrown as 'SqlError'.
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
-- Users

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

-- | Update the password hash. All of the user's sessions are deleted.
userSetPassword :: Db -> Int -> Text -> IO ()
userSetPassword db uid passwordHash =
  procExec db "user_set_password" ["@user_id" =: uid, "@password_hash" =: passwordHash]

userGet :: Db -> Int -> IO (Maybe User)
userGet db uid = procMaybe db "user_get" ["@user_id" =: uid]

-- | Look up by login name or email address and return it together with the password hash
userGetAuth :: Db -> Text -> IO (Maybe AuthUser)
userGetAuth db login = procMaybe db "user_get_auth" ["@login" =: login]

userList :: Db -> Int -> Int -> IO ([User], Int)
userList db offset limit =
  withTotals <$> procRows db "user_list" ["@offset" =: offset, "@limit" =: limit]

-- | Deleting a user who has posts requires someone to take over the posts
userDelete :: Db -> Int -> Maybe Int -> IO ()
userDelete db uid reassignTo =
  procExec db "user_delete" ["@user_id" =: uid, "@reassign_to_user_id" =: reassignTo]

------------------------------------------------------------------------------
-- Sessions

-- | @sessionId@ is the SHA-256 (32 bytes) of the cookie token. Returns the expiration time.
sessionCreate :: Db -> ByteString -> Int -> Int -> IO UTCTime
sessionCreate db sessionId uid ttlMinutes =
  fromOnly
    <$> procOne db "session_create"
      ["@session_id" =: sessionId, "@user_id" =: uid, "@ttl_minutes" =: ttlMinutes]

-- | The user of a valid session ('Nothing' if expired or the user is inactive)
sessionGetUser :: Db -> ByteString -> IO (Maybe SessionUser)
sessionGetUser db sessionId = procMaybe db "session_get_user" ["@session_id" =: sessionId]

sessionDelete :: Db -> ByteString -> IO ()
sessionDelete db sessionId = procExec db "session_delete" ["@session_id" =: sessionId]

------------------------------------------------------------------------------
-- Categories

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
-- Posts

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

-- | For the admin screens. Any status
postGet :: Db -> Int -> IO (Maybe Post)
postGet db pid = procMaybe db "post_get" ["@post_id" =: pid]

-- | Public side. Published posts only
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

-- | Split into list rows and the total count (total count is 0 if there are no rows)
withTotals :: [WithTotal a] -> ([a], Int)
withTotals rows =
  ( [a | WithTotal a _ <- rows]
  , case rows of
      WithTotal _ n : _ -> n
      [] -> 0
  )
