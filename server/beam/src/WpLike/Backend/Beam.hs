-- | beam (beam-mssql) backend: typed queries and direct writes with beam
--
-- * Reads are beam queries on the tables of "WpLike.Backend.Beam.Schema": joins ('related_', 'leftJoin_'),
--   aggregates ('aggregate_', 'group_', 'count_' of a CASE written with 'if_'), a window function for the total count
--   ('withWindow_', @COUNT(*) OVER ()@), correlated subqueries ('exists_'), 'in_', 'like_', and paging with
--   'orderBy_' / 'offset_' / 'limit_' (beam-mssql writes @ORDER BY ... OFFSET ... FETCH NEXT ...@).
--   Values are sent as parameters of sp_executesql.
-- * Writes also use beam: 'insert' ('insertExpressions' with 'default_' for the IDENTITY columns;
--   'runInsertReturningList' / 'runInsertReturningListWith' read the new row or id with @OUTPUT INSERTED@),
--   'update' (also 'runUpdateReturningList') and 'delete'. The connecting user is the direct-write user
--   (app_writer_role in ../../sql). Input validation and permission checks that the stored procedures perform inside
--   the DB are done in "WpLike.Rules" (shared); the checks that read the DB (duplicates, existence,
--   "the last active admin") are written here as beam queries.
-- * Sessions and password verification stay on stored procedures (mssql-simple 'callProc' on the same connection
--   and transaction): the sessions table and the password_hash column cannot be read directly, so beam cannot be used there.
-- * The DB time @SYSUTCDATETIME()@ is a custom expression ('customExpr_'): beam's 'currentTimestamp_' is a local
--   time (beam-mssql writes @SYSDATETIME()@), and the tables hold UTC.
-- * One operation is one transaction (mssql-simple 'withTransaction' around 'runBeamMSSQL'). Business errors throw
--   'ApiError' and are rolled back. DB errors such as unique constraint violations are mssql-simple 'SqlError's.
-- * @WP_LIKE_BEAM_DEBUG=1@ prints each statement beam sends (with its parameter values) to standard error.
module WpLike.Backend.Beam (newRepo) where

import Control.Exception (SomeException, fromException, mask, onException, throwIO)
import Control.Monad (forM_, unless, void, when)
import Control.Monad.Trans.Reader (ReaderT, asks, runReaderT)
import Data.ByteString (ByteString)
import Data.Int (Int32)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Pool (Pool, defaultPoolConfig, destroyResource, newPool, putResource, takeResource)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.IO qualified as T
import Data.Time (UTCTime)
import Database.Beam
import Database.Beam.Backend.SQL (SqlSerial (..))
import Database.Beam.Backend.SQL.BeamExtensions
  ( runInsertReturningList
  , runInsertReturningListWith
  , runUpdateReturningList
  )
import Database.Beam.MSSQL (MSSQL, MSSQLM, runBeamMSSQLWith)
import Database.MSSQLServer.Connection (Connection, close, connectWith, isBroken)
import Database.MSSQLServer.Query
  ( FromField (..)
  , FromRow (..)
  , Only (..)
  , Param
  , RowParser
  , SqlError (..)
  , callProc
  , callProc_
  , field
  , nextResult
  , withTransaction
  , (=:)
  )
import System.Environment (lookupEnv)
import System.IO (stderr)
import WpLike.Backend.Beam.Schema
import WpLike.Config (Config (..))
import WpLike.Error (ApiError, fromDbError, internalError)
import WpLike.Model
  ( AuthUser (..)
  , Category (..)
  , CategoryRef (..)
  , CategoryReq (..)
  , CategoryStats (..)
  , Post (..)
  , PostReq (..)
  , PostStatus (..)
  , Role (..)
  , SessionUser (..)
  , User (..)
  , UserCreateReq (..)
  , UserUpdateReq (..)
  , parseRole
  )
import WpLike.Repo (PostListFilter (..), Repo (..))
import WpLike.Rules

-- | One operation: the connection (in a transaction) and the statement logger
data Env = Env
  { conn :: Connection
  , logger :: Text -> IO ()
  }

type Db = ReaderT Env IO

-- | Run beam statements on the operation's connection
beam :: MSSQLM a -> Db a
beam m = do
  c <- asks (.conn)
  l <- asks (.logger)
  liftIO (runBeamMSSQLWith l c m)

newRepo :: Config -> IO Repo
newRepo config = do
  debug <- maybe False (`elem` ["1", "true", "yes", "on"]) <$> lookupEnv "WP_LIKE_BEAM_DEBUG"
  -- Connections are opened on use and closed after 300 seconds unused
  pool <- newPool (defaultPoolConfig (connectWith config.db) close 300 config.dbPoolSize)
  let logger = if debug then T.hPutStrLn stderr else const (pure ())
      run :: Db a -> IO a
      run act = withConnection pool $ \c -> withTransaction c (runReaderT act (Env c logger))
  pure
    Repo
      { backendName = "beam"
      , ping = run (void (beam (runSelectReturningOne (select (pure (as_ @Int32 (val_ 1)))))))
      , classifyError = classify
      , userCreate = \r h -> run (userCreate r h)
      , userUpdate = \i r -> run (userUpdate i r)
      , userSetPassword = \i h -> run (userSetPassword i h)
      , userGet = run . userGet
      , userGetAuth = run . userGetAuth
      , userList = \o l -> run (userList o l)
      , userDelete = \i r -> run (userDelete i r)
      , sessionCreate = \s u t -> run (sessionCreate s u t)
      , sessionGetUser = run . sessionGetUser
      , sessionDelete = run . sessionDelete
      , categoryList = run categoryList
      , categoryCreate = run . categoryCreate
      , categoryUpdate = \i r -> run (categoryUpdate i r)
      , categoryDelete = run . categoryDelete
      , postCreate = \a r -> run (postCreate a r)
      , postUpdate = \a i r -> run (postUpdate a i r)
      , postDelete = \a i -> run (postDelete a i)
      , postGet = run . postGet
      , postGetPublished = run . postGetPublished
      , postList = \f o l -> run (postList f o l)
      , postListPublished = \s o l -> run (postListPublished s o l)
      }

-- | Borrow a connection from the pool. After a SQL error (THROW etc.) the connection is still usable,
-- so it is returned; it is discarded only when communication breaks.
withConnection :: Pool Connection -> (Connection -> IO a) -> IO a
withConnection pool act = mask $ \restore -> do
  (c, local) <- takeResource pool
  let release = do
        broken <- isBroken c
        if broken then destroyResource pool local c else putResource local c
  r <- restore (act c) `onException` release
  release
  pure r

classify :: SomeException -> Maybe ApiError
classify e = do
  err :: SqlError <- fromException e
  fromDbError err.sqlErrorNumber err.sqlErrorMessage

------------------------------------------------------------------------------
-- Common building blocks

-- | A business error (the transaction is rolled back)
throwApi :: ApiError -> Db a
throwApi = liftIO . throwIO

rule :: Either ApiError a -> Db a
rule = either throwApi pure

whenM :: Db Bool -> Db () -> Db ()
whenM c act = c >>= (`when` act)

serial :: Int -> SqlSerial Int32
serial = SqlSerial . fromIntegral

unserial :: SqlSerial Int32 -> Int
unserial = fromIntegral . unSerial

-- | SYSUTCDATETIME() (custom SQL: beam's 'currentTimestamp_' is SYSDATETIME(), a local time)
sysUtcNow :: QGenExpr ctxt MSSQL s UTCTime
sysUtcNow = customExpr_ "SYSUTCDATETIME()"

-- | The DB time (SELECT SYSUTCDATETIME()); used for created_at / updated_at and for deciding published_at
dbNow :: Db UTCTime
dbNow = beam (runSelectReturningOne (select (pure sysUtcNow))) >>= maybe (throwApi (internalError "SYSUTCDATETIME")) pure

-- | Whether the query has a row: @SELECT 'exists_' q@ (beam-mssql turns the condition into a bit value:
-- @CASE WHEN EXISTS (...) THEN 1 WHEN NOT (EXISTS (...)) THEN 0 END@)
existsQ :: Projectible MSSQL a => Q MSSQL WpDb QBaseScope a -> Db Bool
existsQ q = (== Just True) <$> beam (runSelectReturningOne (select (pure (exists_ q))))

users_ :: Q MSSQL WpDb s (UserT (QExpr MSSQL s))
users_ = all_ (_users wpDb)

userById :: Int -> Q MSSQL WpDb s (UserT (QExpr MSSQL s))
userById uid = filter_ (\u -> _userId u ==. val_ (serial uid)) users_

-- | Active admins other than the user
otherActiveAdmins :: Int -> Q MSSQL WpDb s (UserT (QExpr MSSQL s))
otherActiveAdmins uid =
  filter_ (\u -> _userRole u ==. val_ Admin &&. _userIsActive u &&. _userId u /=. val_ (serial uid)) users_

------------------------------------------------------------------------------
-- Stored procedures (raw mssql-simple on the operation's connection and transaction)

procRows :: FromRow r => Text -> [Param] -> Db [r]
procRows name ps = do
  c <- asks (.conn)
  liftIO (fst <$> callProc c name ps nextResult)

procExec :: Text -> [Param] -> Db ()
procExec name ps = do
  c <- asks (.conn)
  liftIO (void (callProc_ c name ps))

-- | role as returned by the stored procedures (varchar)
newtype RoleField = RoleField Role

instance FromField RoleField where
  fromField ti rb = fromField ti rb >>= fmap RoleField . parseRole

-- | Columns of fn_user_rows (the stored procedures' user rows)
userRow :: RowParser User
userRow = do
  userId <- field
  loginName <- field
  email <- field
  displayName <- field
  RoleField role <- field
  isActive <- field
  createdAt <- field
  updatedAt <- field
  pure User {userId, loginName, email, displayName, role, isActive, createdAt, updatedAt}

-- | user_get_auth row: fn_user_rows columns + password_hash
newtype AuthRow = AuthRow AuthUser

instance FromRow AuthRow where
  fromRow = AuthRow <$> (AuthUser <$> userRow <*> field)

-- | session_get_user row: fn_user_rows columns + expires_at
newtype SessionRow = SessionRow SessionUser

instance FromRow SessionRow where
  fromRow = SessionRow <$> (SessionUser <$> userRow <*> field)

-- | Delete all of the user's sessions (sessions cannot be written directly, so via a stored procedure)
deleteSessionsOf :: Int -> Db ()
deleteSessionsOf uid = procExec "session_delete_user" ["@user_id" =: uid]

------------------------------------------------------------------------------
-- Users

-- | Create. Insert with the write-side table that includes password_hash; only the new id is returned
-- (OUTPUT INSERTED.user_id: OUTPUT of password_hash would be denied), then re-read with the read-side table
userCreate :: UserCreateReq -> Text -> Db User
userCreate r passwordHash = do
  u <- rule (validateUserCreate r passwordHash)
  whenM (existsQ (filter_ (\x -> _userLoginName x ==. val_ u.loginName) users_)) (throwApi loginNameExists)
  whenM (existsQ (filter_ (\x -> _userEmail x ==. val_ u.email) users_)) (throwApi emailExists)
  now <- dbNow
  ids <-
    beam $
      runInsertReturningListWith
        ( insert (_userAccounts wpDb) $
            insertExpressions
              [ UserAccountRow
                  { _accountId = default_
                  , _accountLoginName = val_ u.loginName
                  , _accountEmail = val_ u.email
                  , _accountDisplayName = val_ u.displayName
                  , _accountPasswordHash = val_ u.passwordHash
                  , _accountRole = val_ u.role
                  , _accountIsActive = val_ True
                  , _accountCreatedAt = val_ now
                  , _accountUpdatedAt = val_ now
                  }
              ]
        )
        _accountId
  case ids of
    [i] -> getUser (unserial i)
    _ -> throwApi (internalError "user insert")

userUpdate :: Int -> UserUpdateReq -> Db User
userUpdate uid r = do
  v <- rule (validateUserUpdate r)
  -- Updates that remove admin or deactivate lock the active admin rows before checking
  when (v.role /= Admin || not v.isActive) lockActiveAdmins
  cur <- maybe (throwApi userNotFound) pure =<< userGet uid
  whenM (existsQ (filter_ (\x -> _userEmail x ==. val_ v.email &&. _userId x /=. val_ (serial uid)) users_)) (throwApi emailExists)
  when (reducesActiveAdmins cur v) $
    whenM (not <$> existsQ (otherActiveAdmins uid)) (throwApi lastAdminDemoted)
  now <- dbNow
  -- UPDATE ... OUTPUT INSERTED.<the read-side columns>
  rows <-
    beam $
      runUpdateReturningList $
        update
          (_users wpDb)
          ( \x ->
              mconcat
                [ _userEmail x <-. val_ v.email
                , _userDisplayName x <-. val_ v.displayName
                , _userRole x <-. val_ v.role
                , _userIsActive x <-. val_ v.isActive
                , _userUpdatedAt x <-. val_ now
                ]
          )
          (\x -> _userId x ==. val_ (serial uid))
  unless v.isActive (deleteSessionsOf uid)
  case rows of
    [x] -> pure (toUser x)
    _ -> throwApi userNotFound

-- | password_hash is updated via the write-side table. Sessions on other devices are invalidated
userSetPassword :: Int -> Text -> Db ()
userSetPassword uid passwordHash = do
  whenM (not <$> existsQ (userById uid)) (throwApi userNotFound)
  now <- dbNow
  beam $
    runUpdate $
      update
        (_userAccounts wpDb)
        (\a -> mconcat [_accountPasswordHash a <-. val_ passwordHash, _accountUpdatedAt a <-. val_ now])
        (\a -> _accountId a ==. val_ (serial uid))
  deleteSessionsOf uid

-- | Update the active admin rows (without changing values: SET role = role) to lock them.
-- "The last active admin" is a condition spanning other rows, so just reading row versions (READ_COMMITTED_SNAPSHOT)
-- cannot protect it when two admins are demoted concurrently. beam cannot express lock hints (UPDLOCK), so
-- take locks with an update and make other transactions doing the same check (including the stored procedures' UPDLOCK) wait.
lockActiveAdmins :: Db ()
lockActiveAdmins =
  beam $
    runUpdate $
      update
        (_users wpDb)
        (\x -> _userRole x <-. current_ (_userRole x))
        (\x -> _userRole x ==. val_ Admin &&. _userIsActive x)

getUser :: Int -> Db User
getUser uid = maybe (throwApi userNotFound) pure =<< userGet uid

userGet :: Int -> Db (Maybe User)
userGet uid = fmap toUser <$> beam (runSelectReturningOne (lookup_ (_users wpDb) (UserId (serial uid))))

-- | The password hash cannot be read with a query (column DENY), so via a stored procedure
userGetAuth :: Text -> Db (Maybe AuthUser)
userGetAuth login = fmap (\(AuthRow a) -> a) . listToMaybe <$> procRows "user_get_auth" ["@login" =: login]

-- | One page ordered by user_id, with the total count as a window function (COUNT(user_id) OVER ()).
-- COUNT(*) is denied on a table with a column DENY (password_hash), so a column is counted.
userList :: Int -> Int -> Db ([User], Int)
userList offset limit = do
  rows <-
    beam $
      runSelectReturningList $
        select $
          limit_ (toInteger limit) $
            offset_ (toInteger offset) $
              orderBy_ (\(x, _) -> asc_ (_userId x)) $
                withWindow_
                  (\_ -> frame_ (noPartition_ @Int32) (noOrder_ @Int32) noBounds_)
                  (\x w -> (x, as_ @Int32 (count_ (_userId x) `over_` w)))
                  users_
  pure (map (toUser . fst) rows, totalOf rows)

userDelete :: Int -> Maybe Int -> Db ()
userDelete uid reassignTo = do
  when (reassignTo == Just uid) (throwApi reassignToSelf)
  lockActiveAdmins
  cur <- maybe (throwApi userNotFound) pure =<< userGet uid
  when (cur.role == Admin && cur.isActive) $
    whenM (not <$> existsQ (otherActiveAdmins uid)) (throwApi lastAdminDeleted)
  let author :: PrimaryKey UserT (QExpr MSSQL s)
      author = val_ (UserId (serial uid))
  whenM (existsQ (filter_ (\p -> _postAuthor p ==. author) (all_ (_posts wpDb)))) $ do
    to <- maybe (throwApi userHasPosts) pure reassignTo
    whenM (not <$> existsQ (userById to)) (throwApi reassignToNotFound)
    now <- dbNow
    beam $
      runUpdate $
        update
          (_posts wpDb)
          (\p -> mconcat [_postAuthor p <-. val_ (UserId (serial to)), _postUpdatedAt p <-. val_ now])
          (\p -> _postAuthor p ==. author)
  -- Sessions are removed by the foreign key's ON DELETE CASCADE
  beam $ runDelete $ delete (_users wpDb) (\x -> _userId x ==. val_ (serial uid))

------------------------------------------------------------------------------
-- Sessions (not a table in the schema; the web roles cannot read or write them, so everything goes through stored procedures)

sessionCreate :: ByteString -> Int -> Int -> Db UTCTime
sessionCreate sid uid ttl =
  procRows "session_create" ["@session_id" =: sid, "@user_id" =: uid, "@ttl_minutes" =: ttl] >>= \case
    Only t : _ -> pure t
    [] -> throwApi (internalError "no rows: session_create")

sessionGetUser :: ByteString -> Db (Maybe SessionUser)
sessionGetUser sid =
  fmap (\(SessionRow s) -> s) . listToMaybe <$> procRows "session_get_user" ["@session_id" =: sid]

sessionDelete :: ByteString -> Db ()
sessionDelete sid = procExec "session_delete" ["@session_id" =: sid]

------------------------------------------------------------------------------
-- Categories

-- | Categories with post counts and published post counts (LEFT JOIN, GROUP BY, COUNT(CASE ...)), ordered by name
categoryList :: Db [CategoryStats]
categoryList =
  map toStats
    <$> beam
      ( runSelectReturningList $
          select $
            orderBy_ (\(c, _, _) -> asc_ (_categoryName c)) $
              aggregate_
                ( \(c, p) ->
                    ( group_ c
                    , as_ @Int32 (count_ (_postId p))
                    , as_ @Int32 (count_ (publishedOne p))
                    )
                )
                $ do
                  c <- all_ (_categories wpDb)
                  pc <- leftJoin_ (all_ (_postCategories wpDb)) (\pc -> _pcCategory pc ==. pk c)
                  let PostId pcPost = _pcPost pc
                  p <- leftJoin_' (all_ (_posts wpDb)) (\p -> just_ (_postId p) ==?. pcPost)
                  pure (c, p)
      )
  where
    -- COUNT(CASE WHEN <published> THEN 1 END)
    publishedOne :: PostT (Nullable (QExpr MSSQL s)) -> QExpr MSSQL s (Maybe Int32)
    publishedOne p = if_ [isPublishedN p `then_'` just_ (val_ 1)] (else_ nothing_)
    -- Published, on the nullable side of a LEFT JOIN (SQL three-valued logic;
    -- published_at becomes Maybe (Maybe UTCTime) there, hence the double just_)
    isPublishedN p =
      _postStatus p ==?. just_ (val_ Published) &&?. sqlBool_ (_postPublishedAt p <=. just_ (just_ sysUtcNow))
    toStats (c, postCount, publishedCount) =
      CategoryStats
        { categoryId = unserial (_categoryId c)
        , name = _categoryName c
        , slug = _categorySlug c
        , description = _categoryDescription c
        , createdAt = _categoryCreatedAt c
        , updatedAt = _categoryUpdatedAt c
        , postCount = fromIntegral postCount
        , publishedPostCount = fromIntegral publishedCount
        }

categoryBySlug :: Text -> Q MSSQL WpDb s (CategoryT (QExpr MSSQL s))
categoryBySlug slug = filter_ (\c -> _categorySlug c ==. val_ slug) (all_ (_categories wpDb))

categoryCreate :: CategoryReq -> Db Category
categoryCreate r = do
  v <- rule (validateCategory r)
  -- Names are compared using the DB collation (case-insensitive)
  whenM (existsQ (filter_ (\c -> _categoryName c ==. val_ v.name) (all_ (_categories wpDb)))) (throwApi categoryNameExists)
  whenM (existsQ (categoryBySlug v.slug)) (throwApi categorySlugExists)
  now <- dbNow
  -- INSERT ... OUTPUT INSERTED.* returns the new row (with its IDENTITY id)
  rows <-
    beam $
      runInsertReturningList $
        insert (_categories wpDb) $
          insertExpressions
            [CategoryRow default_ (val_ v.name) (val_ v.slug) (val_ v.description) (val_ now) (val_ now)]
  case rows of
    [c] -> pure (toCategory c)
    _ -> throwApi (internalError "category insert")

categoryUpdate :: Int -> CategoryReq -> Db Category
categoryUpdate cid r = do
  v <- rule (validateCategory r)
  cur <- maybe (throwApi categoryNotFound) pure =<< beam (runSelectReturningOne (lookup_ (_categories wpDb) (CategoryId (serial cid))))
  when (_categorySlug cur == defaultCategorySlug && v.slug /= defaultCategorySlug) (throwApi defaultCategorySlugFixed)
  let others = filter_ (\c -> _categoryId c /=. val_ (serial cid)) (all_ (_categories wpDb))
  whenM (existsQ (filter_ (\c -> _categoryName c ==. val_ v.name) others)) (throwApi categoryNameExists)
  whenM (existsQ (filter_ (\c -> _categorySlug c ==. val_ v.slug) others)) (throwApi categorySlugExists)
  now <- dbNow
  rows <-
    beam $
      runUpdateReturningList $
        update
          (_categories wpDb)
          ( \c ->
              mconcat
                [ _categoryName c <-. val_ v.name
                , _categorySlug c <-. val_ v.slug
                , _categoryDescription c <-. val_ v.description
                , _categoryUpdatedAt c <-. val_ now
                ]
          )
          (\c -> _categoryId c ==. val_ (serial cid))
  case rows of
    [c] -> pure (toCategory c)
    _ -> throwApi categoryNotFound

-- | Links to posts (post_categories) are removed by the foreign key's ON DELETE CASCADE
categoryDelete :: Int -> Db ()
categoryDelete cid = do
  cur <- maybe (throwApi categoryNotFound) pure =<< beam (runSelectReturningOne (lookup_ (_categories wpDb) (CategoryId (serial cid))))
  when (_categorySlug cur == defaultCategorySlug) (throwApi defaultCategoryNotDeletable)
  beam $ runDelete $ delete (_categories wpDb) (\c -> _categoryId c ==. val_ (serial cid))

------------------------------------------------------------------------------
-- Posts

postCreate :: Int -> PostReq -> Db Post
postCreate actor r = do
  whenM (not <$> existsQ (filter_ _userIsActive (userById actor))) (throwApi actorNotActive)
  v <- rule (validatePost r)
  whenM (existsQ (postBySlug v.slug)) (throwApi postSlugExists)
  cats <- categoryKeys (fromMaybe [] v.categoryIds)
  now <- dbNow
  ids <-
    beam $
      runInsertReturningListWith
        ( insert (_posts wpDb) $
            insertExpressions
              [ PostRow
                  { _postId = default_
                  , _postAuthor = val_ (UserId (serial actor))
                  , _postTitle = val_ v.title
                  , _postSlug = val_ v.slug
                  , _postExcerpt = val_ v.excerpt
                  , _postContent = val_ v.content
                  , _postStatus = val_ v.status
                  , _postPublishedAt = val_ (publishedAtOnCreate v now)
                  , _postCreatedAt = val_ now
                  , _postUpdatedAt = val_ now
                  }
              ]
        )
        _postId
  pid <- case ids of
    [i] -> pure i
    _ -> throwApi (internalError "post insert")
  setCategories pid cats
  getPost (unserial pid)

postUpdate :: Int -> Int -> PostReq -> Db Post
postUpdate actor pid r = do
  cur <- maybe (throwApi postNotFound) pure =<< postRow pid
  checkCanEdit actor cur
  v <- rule (validatePost r)
  whenM (existsQ (filter_ (\p -> _postId p /=. val_ (serial pid)) (postBySlug v.slug))) (throwApi postSlugExists)
  cats <- traverse categoryKeys v.categoryIds -- Nothing means categories are unchanged
  now <- dbNow
  beam $
    runUpdate $
      update
        (_posts wpDb)
        ( \p ->
            mconcat
              [ _postTitle p <-. val_ v.title
              , _postSlug p <-. val_ v.slug
              , _postExcerpt p <-. val_ v.excerpt
              , _postContent p <-. val_ v.content
              , _postStatus p <-. val_ v.status
              , _postPublishedAt p <-. val_ (publishedAtOnUpdate v (_postPublishedAt cur) now)
              , _postUpdatedAt p <-. val_ now
              ]
        )
        (\p -> _postId p ==. val_ (serial pid))
  forM_ cats $ \cs -> do
    beam $ runDelete $ delete (_postCategories wpDb) (\pc -> _pcPost pc ==. val_ (PostId (serial pid)))
    setCategories (serial pid) cs
  getPost pid

-- | Links to posts (post_categories) are removed by the foreign key's ON DELETE CASCADE
postDelete :: Int -> Int -> Db ()
postDelete actor pid = do
  cur <- maybe (throwApi postNotFound) pure =<< postRow pid
  checkCanEdit actor cur
  beam $ runDelete $ delete (_posts wpDb) (\p -> _postId p ==. val_ (serial pid))

postRow :: Int -> Db (Maybe (PostT Identity))
postRow pid = beam (runSelectReturningOne (lookup_ (_posts wpDb) (PostId (serial pid))))

postBySlug :: Text -> Q MSSQL WpDb s (PostT (QExpr MSSQL s))
postBySlug slug = filter_ (\p -> _postSlug p ==. val_ slug) (all_ (_posts wpDb))

checkCanEdit :: Int -> PostT Identity -> Db ()
checkCanEdit actor p = do
  let UserId author = _postAuthor p
  mu <- userGet actor
  unless (maybe False (`canEditPost` unserial author) mu) (throwApi permissionDenied)

-- | Category ids to attach to a post. An error equivalent to 50003 if any id does not exist; "Uncategorized" if empty
categoryKeys :: [Int] -> Db [SqlSerial Int32]
categoryKeys [] = maybe [] (pure . _categoryId) <$> beam (runSelectReturningOne (select (categoryBySlug defaultCategorySlug)))
categoryKeys ids = do
  let keys = map serial ids
  found <-
    beam $
      runSelectReturningOne $
        select $
          aggregate_ (\_ -> as_ @Int32 countAll_) $
            filter_ (\c -> _categoryId c `in_` map val_ keys) (all_ (_categories wpDb))
  when (found /= Just (fromIntegral (length keys))) (throwApi categoryNotFound)
  pure keys

setCategories :: SqlSerial Int32 -> [SqlSerial Int32] -> Db ()
setCategories pid cats =
  beam $ runInsert $ insert (_postCategories wpDb) $ insertValues [PostCategoryRow (PostId pid) (CategoryId c) | c <- cats]

getPost :: Int -> Db Post
getPost pid = maybe (throwApi postNotFound) pure =<< postGet pid

-- | A post and its author's display name (INNER JOIN users via the foreign key)
postsWithAuthor :: Q MSSQL WpDb s (PostT (QExpr MSSQL s), QExpr MSSQL s Text)
postsWithAuthor = do
  p <- all_ (_posts wpDb)
  u <- related_ (_users wpDb) (_postAuthor p)
  pure (p, _userDisplayName u)

-- | Published: status is published and the publication time is in the past (by the DB time)
isPublished :: PostT (QExpr MSSQL s) -> QExpr MSSQL s Bool
isPublished p = _postStatus p ==. val_ Published &&. _postPublishedAt p <=. just_ sysUtcNow

postGet :: Int -> Db (Maybe Post)
postGet pid =
  onePost =<< beam (runSelectReturningOne (select (filter_ (\(p, _) -> _postId p ==. val_ (serial pid)) postsWithAuthor)))

postGetPublished :: Text -> Db (Maybe Post)
postGetPublished slug =
  onePost
    =<< beam (runSelectReturningOne (select (filter_ (\(p, _) -> _postSlug p ==. val_ slug &&. isPublished p) postsWithAuthor)))

-- | LIKE pattern for substring match (wraps % _ [, which are special in SQL Server LIKE, in [])
likePattern :: Text -> Text
likePattern s = "%" <> T.concatMap esc s <> "%"
  where
    esc ch
      | ch `elem` ("%_[" :: String) = T.pack ['[', ch, ']']
      | otherwise = T.singleton ch

postList :: PostListFilter -> Int -> Int -> Db ([Post], Int)
postList f = postsPage ByUpdated $ do
  row@(p, _) <- postsWithAuthor
  forM_ f.status $ \s -> guard_ (_postStatus p ==. val_ s)
  forM_ f.authorId $ \a -> guard_ (_postAuthor p ==. val_ (UserId (serial a)))
  -- Posts with the category: a correlated subquery (EXISTS (SELECT ... FROM post_categories WHERE post_id = <outer>))
  forM_ f.categoryId $ \cid ->
    guard_ . exists_ $
      filter_
        (\pc -> _pcPost pc ==. pk p &&. _pcCategory pc ==. val_ (CategoryId (serial cid)))
        (all_ (_postCategories wpDb))
  case T.strip <$> f.search of
    Just s
      | not (T.null s) ->
          -- One parameter: beam-mssql sends equal values once
          let pat = val_ (likePattern s) in guard_ (_postTitle p `like_` pat ||. _postContent p `like_` pat)
    _ -> pure ()
  pure row

postListPublished :: Maybe Text -> Int -> Int -> Db ([Post], Int)
postListPublished categorySlug = postsPage ByPublished $ do
  row@(p, _) <- postsWithAuthor
  guard_ (isPublished p)
  forM_ categorySlug $ \slug ->
    guard_ . exists_ $ do
      pc <- filter_ (\pc -> _pcPost pc ==. pk p) (all_ (_postCategories wpDb))
      c <- related_ (_categories wpDb) (_pcCategory pc)
      guard_ (_categorySlug c ==. val_ slug)
      pure (pk c)
  pure row

data PostOrder = ByUpdated | ByPublished

-- | One page of posts (with the total count before paging as COUNT(*) OVER ()), with categories attached
postsPage
  :: PostOrder
  -> (forall s. Q MSSQL WpDb s (PostT (QExpr MSSQL s), QExpr MSSQL s Text))
  -> Int
  -> Int
  -> Db ([Post], Int)
postsPage order q offset limit = do
  rows <-
    beam $
      runSelectReturningList $
        select $
          limit_ (toInteger limit) $
            offset_ (toInteger offset) $
              orderBy_
                ( \((p, _), _) -> case order of
                    ByUpdated -> (desc_ (just_ (_postUpdatedAt p)), desc_ (_postId p))
                    ByPublished -> (desc_ (_postPublishedAt p), desc_ (_postId p))
                )
                $ withWindow_
                  (\_ -> frame_ (noPartition_ @Int32) (noOrder_ @Int32) noBounds_)
                  (\row w -> (row, as_ @Int32 (countAll_ `over_` w)))
                  q
  posts <- withCategories (map fst rows)
  pure (posts, totalOf rows)

onePost :: Maybe (PostT Identity, Text) -> Db (Maybe Post)
onePost = fmap listToMaybe . withCategories . maybe [] pure

-- | Attach categories ordered by name to posts (one SELECT regardless of the number of posts: post_id IN (...))
withCategories :: [(PostT Identity, Text)] -> Db [Post]
withCategories [] = pure []
withCategories rows = do
  links <-
    beam $
      runSelectReturningList $
        select $
          orderBy_ (\(_, c) -> (asc_ (_categoryName c), asc_ (_categoryId c))) $ do
            pc <- all_ (_postCategories wpDb)
            let PostId pcPost = _pcPost pc
            guard_ (pcPost `in_` [val_ (_postId p) | (p, _) <- rows])
            c <- related_ (_categories wpDb) (_pcCategory pc)
            pure (pcPost, c)
  let byPost = Map.fromListWith (flip (<>)) [(unserial pid, [toCategoryRef c]) | (pid, c) <- links]
  pure [toPost (Map.findWithDefault [] (unserial (_postId p)) byPost) row | row@(p, _) <- rows]

-- | The total count of the window column (0 when the page is empty, as in the stored procedures)
totalOf :: [(a, Int32)] -> Int
totalOf rows = maybe 0 (fromIntegral . snd) (listToMaybe rows)

------------------------------------------------------------------------------
-- From beam rows to the model

toUser :: UserT Identity -> User
toUser u =
  User
    { userId = unserial (_userId u)
    , loginName = _userLoginName u
    , email = _userEmail u
    , displayName = _userDisplayName u
    , role = _userRole u
    , isActive = _userIsActive u
    , createdAt = _userCreatedAt u
    , updatedAt = _userUpdatedAt u
    }

toCategory :: CategoryT Identity -> Category
toCategory c =
  Category
    { categoryId = unserial (_categoryId c)
    , name = _categoryName c
    , slug = _categorySlug c
    , description = _categoryDescription c
    , createdAt = _categoryCreatedAt c
    , updatedAt = _categoryUpdatedAt c
    }

toCategoryRef :: CategoryT Identity -> CategoryRef
toCategoryRef c = CategoryRef {categoryId = unserial (_categoryId c), name = _categoryName c, slug = _categorySlug c}

toPost :: [CategoryRef] -> (PostT Identity, Text) -> Post
toPost cats (p, authorName) =
  Post
    { postId = unserial (_postId p)
    , authorId = let UserId a = _postAuthor p in unserial a
    , authorDisplayName = authorName
    , title = _postTitle p
    , slug = _postSlug p
    , excerpt = _postExcerpt p
    , content = _postContent p
    , status = _postStatus p
    , publishedAt = _postPublishedAt p
    , createdAt = _postCreatedAt p
    , updatedAt = _postUpdatedAt p
    , categories = cats
    }
