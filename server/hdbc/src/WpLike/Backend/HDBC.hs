-- | HDBC backend: SQL statements written as strings, values passed via ? placeholders
--
-- * Writes use stored procedures ('execProc': @EXEC name \@arg = ?, ...@).
-- * Reads are SELECTs on the tables. Building conditions and converting the resulting @[SqlValue]@ are both hand-written
--   ("WpLike.Backend.HDBC.Convert"). Post categories are read in bulk with a second SELECT
--   (@WHERE post_id IN (?, ?, ...)@).
-- * One operation is one transaction ('withTransaction').
-- * Business errors (THROW in stored procedures) are HDBC 'SqlError's; the number is 'seNativeError'.
--
-- "WpLike.Backend.HRR" uses this module's 'repoWith' to replace the reads ('Reads') with HRR queries,
-- and also replaces the writes with ones written in HRR (the session stored procedure calls are used as is).
module WpLike.Backend.HDBC
  ( newRepo
  , Reads (..)
  , sqlReads
  , repoWith
  , classify
  ) where

import Control.Exception (SomeException, fromException, throwIO)
import Control.Monad (void)
import Data.Aeson (encode)
import Data.ByteString (ByteString)
import Data.ByteString.Lazy.Char8 qualified as LBC
import Data.List (intercalate)
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (UTCTime)
import Database.HDBC (SqlError (..), SqlValue (..), quickQuery', toSql)
import Database.HDBC.MSSQL (Connection)
import WpLike.Backend.HDBC.Convert
import WpLike.Backend.HDBC.Db
import WpLike.Config (Config (..))
import WpLike.Error (ApiError, fromDbError, internalError)
import WpLike.Model
import WpLike.Repo (PostListFilter (..), Repo (..))

newRepo :: Config -> IO Repo
newRepo config = repoWith "hdbc" sqlReads <$> newDb config.db config.dbPoolSize

-- | Reads (SELECTs on the tables). Also used to re-read after writes
data Reads = Reads
  { readUser :: Connection -> Int -> IO (Maybe User)
  , readUsers :: Connection -> Int -> Int -> IO ([User], Int)
  , readCategories :: Connection -> IO [CategoryStats]
  , readPost :: Connection -> Int -> IO (Maybe Post)
  , readPublishedPost :: Connection -> Text -> IO (Maybe Post)
  , readPosts :: Connection -> PostListFilter -> Int -> Int -> IO ([Post], Int)
  , readPublishedPosts :: Connection -> Maybe Text -> Int -> Int -> IO ([Post], Int)
  }

-- | Reads written as SQL statements
sqlReads :: Reads
sqlReads =
  Reads
    { readUser = userGet
    , readUsers = userList
    , readCategories = categoryList
    , readPost = postGet
    , readPublishedPost = postGetPublished
    , readPosts = postList
    , readPublishedPosts = postListPublished
    }

-- | A 'Repo' that runs each function in one transaction
repoWith :: Text -> Reads -> Db -> Repo
repoWith name rd db =
  Repo
    { backendName = name
    , ping = ping db
    , classifyError = classify
    , userCreate = \r h -> tx (\c -> userCreate c r h)
    , userUpdate = \i r -> tx (\c -> userUpdate c i r)
    , userSetPassword = \i h -> tx (\c -> userSetPassword c i h)
    , userGet = \i -> tx (\c -> rd.readUser c i)
    , userGetAuth = \l -> tx (`userGetAuth` l)
    , userList = \o l -> tx (\c -> rd.readUsers c o l)
    , userDelete = \i r -> tx (\c -> userDelete c i r)
    , sessionCreate = \s u t -> tx (\c -> sessionCreate c s u t)
    , sessionGetUser = \s -> tx (`sessionGetUser` s)
    , sessionDelete = \s -> tx (`sessionDelete` s)
    , categoryList = tx rd.readCategories
    , categoryCreate = \r -> tx (`categoryCreate` r)
    , categoryUpdate = \i r -> tx (\c -> categoryUpdate c i r)
    , categoryDelete = \i -> tx (`categoryDelete` i)
    , postCreate = \a r -> tx (\c -> postCreate rd c a r)
    , postUpdate = \a i r -> tx (\c -> postUpdate rd c a i r)
    , postDelete = \a i -> tx (\c -> postDelete c a i)
    , postGet = \i -> tx (\c -> rd.readPost c i)
    , postGetPublished = \s -> tx (\c -> rd.readPublishedPost c s)
    , postList = \f o l -> tx (\c -> rd.readPosts c f o l)
    , postListPublished = \s o l -> tx (\c -> rd.readPublishedPosts c s o l)
    }
  where
    tx :: (Connection -> IO a) -> IO a
    tx = withTransaction db

-- | HDBC 'SqlError's that are business errors (the message is the first error's)
classify :: SomeException -> Maybe ApiError
classify e = do
  err :: SqlError <- fromException e
  fromDbError err.seNativeError (T.pack (takeWhile (/= '\n') err.seErrorMsg))

------------------------------------------------------------------------------
-- Users

userCreate :: Connection -> UserCreateReq -> Text -> IO User
userCreate c r passwordHash =
  -- user_create returns a row with the same columns as fn_user_rows (same order as 'userColumns')
  one "user_create" . map toUser
    =<< execProc c "user_create"
      [ ("@login_name", textParam r.loginName)
      , ("@email", textParam r.email)
      , ("@display_name", textParam r.displayName)
      , ("@password_hash", textParam passwordHash)
      , ("@role", textParam (roleText (fromMaybe Author r.role)))
      ]

userUpdate :: Connection -> Int -> UserUpdateReq -> IO User
userUpdate c uid r =
  one "user_update" . map toUser
    =<< execProc c "user_update"
      [ ("@user_id", toSql uid)
      , ("@email", textParam r.email)
      , ("@display_name", textParam r.displayName)
      , ("@role", textParam (roleText r.role))
      , ("@is_active", toSql r.isActive)
      ]

userSetPassword :: Connection -> Int -> Text -> IO ()
userSetPassword c uid passwordHash =
  void (execProc c "user_set_password" [("@user_id", toSql uid), ("@password_hash", textParam passwordHash)])

userGet :: Connection -> Int -> IO (Maybe User)
userGet c uid =
  listToMaybe . map toUser
    <$> quickQuery' c ("SELECT " <> userColumns <> " FROM users AS u WHERE u.user_id = ?") [toSql uid]

-- | Password hashes cannot be read directly by the web login, so read them via a stored procedure
userGetAuth :: Connection -> Text -> IO (Maybe AuthUser)
userGetAuth c login =
  listToMaybe . map toAuthUser <$> execProc c "user_get_auth" [("@login", textParam login)]
  where
    toAuthUser row = AuthUser (toUser (take 8 row)) (text (row !! 8))

userList :: Connection -> Int -> Int -> IO ([User], Int)
userList c offset limit =
  withTotal toUser
    <$> quickQuery' c
      ( "SELECT " <> userColumns <> ", COUNT(*) OVER ()"
          <> " FROM users AS u ORDER BY u.user_id"
          <> " OFFSET ? ROWS FETCH NEXT ? ROWS ONLY"
      )
      [toSql offset, toSql limit]

userDelete :: Connection -> Int -> Maybe Int -> IO ()
userDelete c uid reassignTo =
  void (execProc c "user_delete" [("@user_id", toSql uid), ("@reassign_to_user_id", maybeParam toSql reassignTo)])

------------------------------------------------------------------------------
-- Sessions (sessions cannot be read directly by the web login, so everything goes through stored procedures)

sessionCreate :: Connection -> ByteString -> Int -> Int -> IO UTCTime
sessionCreate c sid uid ttl =
  one "session_create" . map (utcTime . head)
    =<< execProc c "session_create"
      [("@session_id", SqlByteString sid), ("@user_id", toSql uid), ("@ttl_minutes", toSql ttl)]

sessionGetUser :: Connection -> ByteString -> IO (Maybe SessionUser)
sessionGetUser c sid =
  listToMaybe . map (\row -> SessionUser (toUser (take 8 row)) (utcTime (row !! 8)))
    <$> execProc c "session_get_user" [("@session_id", SqlByteString sid)]

sessionDelete :: Connection -> ByteString -> IO ()
sessionDelete c sid = void (execProc c "session_delete" [("@session_id", SqlByteString sid)])

------------------------------------------------------------------------------
-- Categories

categoryList :: Connection -> IO [CategoryStats]
categoryList c =
  map toStats
    <$> quickQuery' c
      ( "SELECT " <> categoryColumns <> ","
          <> " COUNT(p.post_id),"
          <> " COUNT(CASE WHEN p.status = 'published' AND p.published_at <= SYSUTCDATETIME() THEN 1 END)"
          <> " FROM categories AS c"
          <> " LEFT JOIN post_categories AS pc ON pc.category_id = c.category_id"
          <> " LEFT JOIN posts AS p ON p.post_id = pc.post_id"
          <> " GROUP BY " <> categoryColumns
          <> " ORDER BY c.name"
      )
      []
  where
    toStats row =
      let cat = toCategory (take 6 row)
       in CategoryStats
            { categoryId = cat.categoryId
            , name = cat.name
            , slug = cat.slug
            , description = cat.description
            , createdAt = cat.createdAt
            , updatedAt = cat.updatedAt
            , postCount = int (row !! 6)
            , publishedPostCount = int (row !! 7)
            }

categoryCreate :: Connection -> CategoryReq -> IO Category
categoryCreate c r =
  one "category_create" . map toCategory
    =<< execProc c "category_create"
      [("@name", textParam r.name), ("@slug", textParam r.slug), ("@description", maybeParam textParam r.description)]

categoryUpdate :: Connection -> Int -> CategoryReq -> IO Category
categoryUpdate c cid r =
  one "category_update" . map toCategory
    =<< execProc c "category_update"
      [ ("@category_id", toSql cid)
      , ("@name", textParam r.name)
      , ("@slug", textParam r.slug)
      , ("@description", maybeParam textParam r.description)
      ]

categoryDelete :: Connection -> Int -> IO ()
categoryDelete c cid = void (execProc c "category_delete" [("@category_id", toSql cid)])

------------------------------------------------------------------------------
-- Posts

-- | Re-read the created/updated post (in the same transaction) by the post_id in the row returned by the stored procedure
postCreate :: Reads -> Connection -> Int -> PostReq -> IO Post
postCreate rd c actor r = do
  rows <- execProc c "post_create" (("@actor_user_id", toSql actor) : postArgs r)
  pid <- one "post_create" (map (int . head) rows)
  rd.readPost c pid >>= one "post_get" . maybe [] pure

postUpdate :: Reads -> Connection -> Int -> Int -> PostReq -> IO Post
postUpdate rd c actor pid r = do
  _ <- execProc c "post_update" (("@actor_user_id", toSql actor) : ("@post_id", toSql pid) : postArgs r)
  rd.readPost c pid >>= one "post_get" . maybe [] pure

postArgs :: PostReq -> [(String, SqlValue)]
postArgs r =
  [ ("@title", textParam r.title)
  , ("@slug", textParam r.slug)
  , ("@excerpt", maybeParam textParam r.excerpt)
  , ("@content", textParam (fromMaybe "" r.content))
  , ("@status", textParam (statusText (fromMaybe Draft r.status)))
  , ("@published_at", maybeParam toSql r.publishedAt)
  , ("@category_ids", maybeParam (toSql . LBC.unpack . encode) r.categoryIds) -- JSON array '[1,2]'
  ]

postDelete :: Connection -> Int -> Int -> IO ()
postDelete c actor pid =
  void (execProc c "post_delete" [("@actor_user_id", toSql actor), ("@post_id", toSql pid)])

postGet :: Connection -> Int -> IO (Maybe Post)
postGet c pid = listToMaybe <$> selectPosts c "WHERE p.post_id = ?" [toSql pid]

postGetPublished :: Connection -> Text -> IO (Maybe Post)
postGetPublished c slug =
  listToMaybe <$> selectPosts c ("WHERE p.slug = ? AND " <> published) [textParam slug]

-- | Published: status is published and the publication time is in the past
published :: String
published = "p.status = 'published' AND p.published_at <= SYSUTCDATETIME()"

-- | A WHERE clause joining conditions (SQL fragments and their ? values) with AND
whereClause :: [(String, [SqlValue])] -> (String, [SqlValue])
whereClause [] = ("", [])
whereClause conds = ("WHERE " <> intercalate " AND " (map fst conds), concatMap snd conds)

postList :: Connection -> PostListFilter -> Int -> Int -> IO ([Post], Int)
postList c f offset limit =
  pagePosts c "ORDER BY p.updated_at DESC, p.post_id DESC" (whereClause conds) offset limit
  where
    search = T.strip <$> f.search
    conds =
      catMaybes
        [ (\s -> ("p.status = ?", [textParam (statusText s)])) <$> f.status
        , (\a -> ("p.author_id = ?", [toSql a])) <$> f.authorId
        , ( \cid ->
              ( "EXISTS (SELECT 1 FROM post_categories AS pc"
                  <> " WHERE pc.post_id = p.post_id AND pc.category_id = ?)"
              , [toSql cid]
              )
          )
            <$> f.categoryId
        , ( \s ->
              ( "(CHARINDEX(?, p.title) > 0 OR CHARINDEX(?, p.content) > 0)"
              , [textParam s, textParam s]
              )
          )
            <$> mfilter' (not . T.null) search
        ]
    mfilter' p m = m >>= \x -> if p x then Just x else Nothing

postListPublished :: Connection -> Maybe Text -> Int -> Int -> IO ([Post], Int)
postListPublished c categorySlug offset limit =
  pagePosts c "ORDER BY p.published_at DESC, p.post_id DESC" (whereClause conds) offset limit
  where
    conds =
      (published, [])
        : [ ( "EXISTS (SELECT 1 FROM post_categories AS pc"
                <> " INNER JOIN categories AS c ON c.category_id = pc.category_id"
                <> " WHERE pc.post_id = p.post_id AND c.slug = ?)"
            , [textParam s]
            )
          | Just s <- [categorySlug]
          ]

postFrom :: String
postFrom = " FROM posts AS p INNER JOIN users AS u ON u.user_id = p.author_id "

-- | Read posts and attach categories
selectPosts :: Connection -> String -> [SqlValue] -> IO [Post]
selectPosts c whereSql params = do
  rows <- quickQuery' c ("SELECT " <> postColumns <> postFrom <> whereSql) params
  withCategories c rows

-- | One page of posts and the total count (read in a single SELECT with a COUNT(*) OVER () column)
pagePosts :: Connection -> String -> (String, [SqlValue]) -> Int -> Int -> IO ([Post], Int)
pagePosts c orderBy (whereSql, params) offset limit = do
  rows <-
    quickQuery' c
      ( "SELECT " <> postColumns <> ", COUNT(*) OVER ()" <> postFrom <> whereSql <> " " <> orderBy
          <> " OFFSET ? ROWS FETCH NEXT ? ROWS ONLY"
      )
      (params <> [toSql offset, toSql limit])
  let (postRows, total) = withTotal id rows
  posts <- withCategories c postRows
  pure (posts, total)

-- | Attach categories ordered by name to post rows (a single SELECT regardless of the number of posts)
withCategories :: Connection -> [[SqlValue]] -> IO [Post]
withCategories _ [] = pure []
withCategories c rows = do
  let ids = map (int . head) rows
  catRows <-
    quickQuery' c
      ( "SELECT pc.post_id, c.category_id, c.name, c.slug"
          <> " FROM post_categories AS pc"
          <> " INNER JOIN categories AS c ON c.category_id = pc.category_id"
          <> " WHERE pc.post_id IN (" <> intercalate ", " (map (const "?") ids) <> ")"
          <> " ORDER BY c.name, c.category_id"
      )
      (map toSql ids)
  let byPost =
        Map.fromListWith (flip (<>)) [(pid, [ref]) | CategoryRow pid ref <- map toCategoryRow catRows]
  pure [toPost (Map.findWithDefault [] (int (head row)) byPost) row | row <- rows]

------------------------------------------------------------------------------

-- | Split rows whose last column is the total count (COUNT(*) OVER ()) into converted rows and the total count
withTotal :: ([SqlValue] -> a) -> [[SqlValue]] -> ([a], Int)
withTotal conv rows =
  ( map (conv . init) rows
  , case rows of
      row : _ -> int (last row)
      [] -> 0
  )

-- | A result expected to be one row (zero rows is an internal server error)
one :: String -> [a] -> IO a
one name = \case
  x : _ -> pure x
  [] -> throwIO (internalError ("no rows: " <> T.pack name))
