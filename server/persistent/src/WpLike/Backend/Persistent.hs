-- | persistent（persistent-mssql）のバックエンド: エンティティで読み書きする
--
-- * 読み取りはエンティティ（"WpLike.Backend.Persistent.Schema"）の 'get' / 'getMany' /
--   'selectList' / 'count' と、フィルター（'==.', '<-.', '||.'、LIKE は 'BackendSpecificFilter'）。
--   結合はせず、著者やカテゴリはキーの一覧でまとめて読む（'getMany', '<-.'）。
--   persistent で書けない集計（カテゴリごとの記事数）だけ 'rawSql'（'??' でエンティティの列）。
-- * 書き込みもエンティティの 'insert' / 'update' / 'updateWhere' / 'delete' / 'deleteWhere' /
--   'insertMany_'。接続ユーザーは直接書き込み用（../../sql の app_writer_role）。
--   ストアドが DB の中で行っていた入力チェックや権限の判定は "WpLike.Rules"（共通）で行い、
--   DB を読む判定（重複、存在、「最後の admin」）をここで書く。
-- * セッションとパスワードの照合はストアドのまま（'rawQueryRes' で @EXEC name \@arg = ?, ...@）。
--   sessions テーブルと password_hash 列は直接読めない。ストアドが返す行はエンティティの列と
--   同じ並びなので、'fromPersistValues' でエンティティにする。
-- * 1 回の操作は 'runSqlPool' の 1 つのトランザクション。業務エラーは 'ApiError' を投げ、
--   ロールバックされる。ユニーク制約違反などの DB のエラーは mssql-simple の 'SqlError'。
module WpLike.Backend.Persistent (newRepo) where

import Control.Exception (SomeException, fromException, throwIO)
import Control.Monad (forM_, unless, void, when)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Logger (runNoLoggingT)
import Control.Monad.Trans.Reader (ReaderT)
import Data.Acquire (with)
import Data.ByteString (ByteString)
import Data.Conduit (runConduit, (.|))
import Data.Conduit.List qualified as CL
import Data.List (nub)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isJust, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (UTCTime)
import Database.MSSQLServer.Query (SqlError (..))
import Database.Persist
import Database.Persist.MSSQL (createMSSQLPool)
import Database.Persist.Sql
import WpLike.Backend.Persistent.Schema
import WpLike.Config (Config (..))
import WpLike.Error (ApiError, fromDbError, internalError)
import WpLike.Model
import WpLike.Repo (PostListFilter (..), Repo (..))
import WpLike.Rules

type Db = ReaderT SqlBackend IO

newRepo :: Config -> IO Repo
newRepo config = do
  pool <- runNoLoggingT (createMSSQLPool config.db config.dbPoolSize)
  let run :: Db a -> IO a
      run = (`runSqlPool` pool)
  pure
    Repo
      { backendName = "persistent"
      , ping = run (void (rawSql "SELECT 1" [] :: Db [Single Int]))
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

classify :: SomeException -> Maybe ApiError
classify e = do
  err :: SqlError <- fromException e
  fromDbError err.sqlErrorNumber err.sqlErrorMessage

------------------------------------------------------------------------------
-- ストアド

-- | ストアドを実行し、結果の行を読む（@EXEC name \@a = ?, \@b = ?@）
execProc :: Text -> [(Text, PersistValue)] -> Db [[PersistValue]]
execProc name args = do
  rows <- rawQueryRes sql (map snd args)
  liftIO $ with rows $ \src -> runConduit (src .| CL.consume)
  where
    sql = "EXEC " <> name <> " " <> T.intercalate ", " [n <> " = ?" | (n, _) <- args]

-- | 1 行目（ないときはサーバー内部のエラー）
firstRow :: Text -> [[PersistValue]] -> Db [PersistValue]
firstRow name = \case
  row : _ -> pure row
  [] -> liftIO (throwIO (internalError ("no rows: " <> name)))

-- | ストアドの結果の行の先頭（id と、エンティティの列）をエンティティにする
toEntity :: PersistEntity record => Int -> [PersistValue] -> Db (Entity record)
toEntity width = \case
  i : rest ->
    either (liftIO . throwIO . internalError) pure $
      Entity <$> keyFromValues [i] <*> fromPersistValues (take width rest)
  [] -> liftIO (throwIO (internalError "empty row"))

-- | user_get_auth / session_get_user が返すユーザーの行（fn_user_rows の列: user_id と DbUser の 7 列）
userEntity :: [PersistValue] -> Db (Entity DbUser)
userEntity = toEntity 7

-- | ユーザーの列の後ろの列（password_hash, expires_at）
column :: PersistField a => Int -> [PersistValue] -> Db a
column i row = case drop i row of
  v : _ -> either (liftIO . throwIO . internalError) pure (fromPersistValue v)
  [] -> liftIO (throwIO (internalError "missing column"))

int :: Int -> PersistValue
int = toPersistValue

-- | 業務エラー（トランザクションはロールバックされる）
throwApi :: ApiError -> Db a
throwApi = liftIO . throwIO

rule :: Either ApiError a -> Db a
rule = either throwApi pure

whenM :: Db Bool -> Db () -> Db ()
whenM c act = c >>= (`when` act)

------------------------------------------------------------------------------
-- ユーザー

-- | 作成。password_hash を含む書き込み用のエンティティ（DbUserAccount）で入れ、読み取り用で読み直す
userCreate :: UserCreateReq -> Text -> Db User
userCreate r passwordHash = do
  u <- rule (validateUserCreate r passwordHash)
  whenM (isJust <$> getBy (UniqueUserLoginName u.loginName)) (throwApi loginNameExists)
  whenM (isJust <$> getBy (UniqueUserEmail u.email)) (throwApi emailExists)
  now <- dbNow
  key <-
    insert
      DbUserAccount
        { dbUserAccountLoginName = u.loginName
        , dbUserAccountEmail = u.email
        , dbUserAccountDisplayName = u.displayName
        , dbUserAccountPasswordHash = u.passwordHash
        , dbUserAccountRole = u.role
        , dbUserAccountIsActive = True
        , dbUserAccountCreatedAt = now
        , dbUserAccountUpdatedAt = now
        }
  getUser key.unDbUserAccountKey

userUpdate :: Int -> UserUpdateReq -> Db User
userUpdate uid r = do
  v <- rule (validateUserUpdate r)
  let key = DbUserKey uid
  -- admin でなくする・無効にする更新は、アクティブな admin の行をロックしてから判定する
  when (v.role /= Admin || not v.isActive) lockActiveAdmins
  cur <- maybe (throwApi userNotFound) (pure . toUser . Entity key) =<< get key
  whenM (exists [DbUserEmail ==. v.email, DbUserId !=. key]) (throwApi emailExists)
  when (reducesActiveAdmins cur v) $
    whenM (not <$> exists [DbUserRole ==. Admin, DbUserIsActive ==. True, DbUserId !=. key]) (throwApi lastAdminDemoted)
  now <- dbNow
  update
    key
    [ DbUserEmail =. v.email
    , DbUserDisplayName =. v.displayName
    , DbUserRole =. v.role
    , DbUserIsActive =. v.isActive
    , DbUserUpdatedAt =. now
    ]
  unless v.isActive (deleteSessionsOf uid)
  getUser uid

-- | password_hash は書き込み用のエンティティで更新する。ほかの端末のセッションは無効にする
userSetPassword :: Int -> Text -> Db ()
userSetPassword uid passwordHash = do
  whenM (not <$> exists [DbUserId ==. DbUserKey uid]) (throwApi userNotFound)
  now <- dbNow
  update (DbUserAccountKey uid) [DbUserAccountPasswordHash =. passwordHash, DbUserAccountUpdatedAt =. now]
  deleteSessionsOf uid

-- | アクティブな admin の行を（値を変えずに）更新してロックする。
-- 「最後の admin」はほかの行にまたがる条件なので、行の版を読むだけ（READ_COMMITTED_SNAPSHOT）では
-- 同時に 2 人を降格したときに守れない。persistent はロックのヒント（UPDLOCK）を書けないので、
-- 更新でロックを取り、同じ判定をするほかのトランザクション（ストアドの UPDLOCK も）を待たせる。
lockActiveAdmins :: Db ()
lockActiveAdmins = updateWhere [DbUserRole ==. Admin, DbUserIsActive ==. True] [DbUserRole =. Admin]

-- | そのユーザーのセッションをすべて削除する（sessions は直接書き込めないのでストアド）
deleteSessionsOf :: Int -> Db ()
deleteSessionsOf uid = void (execProc "session_delete_user" [("@user_id", int uid)])

getUser :: Int -> Db User
getUser uid = maybe (throwApi userNotFound) pure =<< userGet uid

userGet :: Int -> Db (Maybe User)
userGet uid = fmap (toUser . Entity key) <$> get key
  where
    key = DbUserKey uid

-- | パスワードハッシュはエンティティにない（読めない）ので、ストアドで読む
userGetAuth :: Text -> Db (Maybe AuthUser)
userGetAuth login = do
  rows <- execProc "user_get_auth" [("@login", toPersistValue login)]
  case rows of
    row : _ -> Just <$> (AuthUser <$> (toUser <$> userEntity row) <*> column 8 row)
    [] -> pure Nothing

userList :: Int -> Int -> Db ([User], Int)
userList offset limit = do
  users <- selectList [] [Asc DbUserId, OffsetBy offset, LimitTo limit]
  -- 条件のない COUNT(*) は、列の DENY（password_hash）があるテーブルでは拒否される
  -- （列を参照する条件があれば通る）ので、常に真の条件を付ける
  total <- count [DbUserId >. DbUserKey 0]
  pure (map toUser users, total)

userDelete :: Int -> Maybe Int -> Db ()
userDelete uid reassignTo = do
  when (reassignTo == Just uid) (throwApi reassignToSelf)
  let key = DbUserKey uid
  lockActiveAdmins
  cur <- maybe (throwApi userNotFound) pure =<< get key
  when (cur.dbUserRole == Admin && cur.dbUserIsActive) $
    whenM (not <$> exists [DbUserRole ==. Admin, DbUserIsActive ==. True, DbUserId !=. key]) (throwApi lastAdminDeleted)
  whenM (exists [DbPostAuthorId ==. key]) $ do
    to <- maybe (throwApi userHasPosts) (pure . DbUserKey) reassignTo
    whenM (not <$> exists [DbUserId ==. to]) (throwApi reassignToNotFound)
    now <- dbNow
    updateWhere [DbPostAuthorId ==. key] [DbPostAuthorId =. to, DbPostUpdatedAt =. now]
  delete key -- セッションは外部キーの ON DELETE CASCADE で消える

------------------------------------------------------------------------------
-- セッション（sessions はエンティティにしない。Web 用ログインから直接読めないので、すべてストアド）

sessionCreate :: ByteString -> Int -> Int -> Db UTCTime
sessionCreate sid uid ttl =
  column 0
    =<< firstRow "session_create"
    =<< execProc
      "session_create"
      [("@session_id", PersistByteString sid), ("@user_id", int uid), ("@ttl_minutes", int ttl)]

sessionGetUser :: ByteString -> Db (Maybe SessionUser)
sessionGetUser sid = do
  rows <- execProc "session_get_user" [("@session_id", PersistByteString sid)]
  case rows of
    row : _ -> Just <$> (SessionUser <$> (toUser <$> userEntity row) <*> column 8 row)
    [] -> pure Nothing

sessionDelete :: ByteString -> Db ()
sessionDelete sid = void (execProc "session_delete" [("@session_id", PersistByteString sid)])

------------------------------------------------------------------------------
-- カテゴリ

-- | 記事数の集計は persistent のクエリでは書けないので rawSql。?? はエンティティの列に展開される
categoryList :: Db [CategoryStats]
categoryList =
  map toStats
    <$> rawSql
      ( "SELECT ??,"
          <> " (SELECT COUNT(*) FROM post_categories AS pc"
          <> "   WHERE pc.category_id = categories.category_id),"
          <> " (SELECT COUNT(*) FROM post_categories AS pc"
          <> "   INNER JOIN posts AS p ON p.post_id = pc.post_id"
          <> "   WHERE pc.category_id = categories.category_id"
          <> "     AND p.status = 'published' AND p.published_at <= SYSUTCDATETIME())"
          <> " FROM categories ORDER BY categories.name"
      )
      []
  where
    toStats :: (Entity DbCategory, Single Int, Single Int) -> CategoryStats
    toStats (Entity key c, Single postCount, Single publishedCount) =
      CategoryStats
        { categoryId = key.unDbCategoryKey
        , name = c.dbCategoryName
        , slug = c.dbCategorySlug
        , description = c.dbCategoryDescription
        , createdAt = c.dbCategoryCreatedAt
        , updatedAt = c.dbCategoryUpdatedAt
        , postCount = postCount
        , publishedPostCount = publishedCount
        }

categoryCreate :: CategoryReq -> Db Category
categoryCreate r = do
  v <- rule (validateCategory r)
  -- 名前の比較は DB の照合順序（大文字小文字を区別しない）で行う
  whenM (isJust <$> getBy (UniqueCategoryName v.name)) (throwApi categoryNameExists)
  whenM (isJust <$> getBy (UniqueCategorySlug v.slug)) (throwApi categorySlugExists)
  now <- dbNow
  let c =
        DbCategory
          { dbCategoryName = v.name
          , dbCategorySlug = v.slug
          , dbCategoryDescription = v.description
          , dbCategoryCreatedAt = now
          , dbCategoryUpdatedAt = now
          }
  key <- insert c
  pure (toCategory (Entity key c))

categoryUpdate :: Int -> CategoryReq -> Db Category
categoryUpdate cid r = do
  v <- rule (validateCategory r)
  let key = DbCategoryKey cid
  cur <- maybe (throwApi categoryNotFound) pure =<< get key
  when (cur.dbCategorySlug == defaultCategorySlug && v.slug /= defaultCategorySlug) (throwApi defaultCategorySlugFixed)
  whenM (exists [DbCategoryName ==. v.name, DbCategoryId !=. key]) (throwApi categoryNameExists)
  whenM (exists [DbCategorySlug ==. v.slug, DbCategoryId !=. key]) (throwApi categorySlugExists)
  now <- dbNow
  c <-
    updateGet
      key
      [ DbCategoryName =. v.name
      , DbCategorySlug =. v.slug
      , DbCategoryDescription =. v.description
      , DbCategoryUpdatedAt =. now
      ]
  pure (toCategory (Entity key c))

-- | 記事との関連（post_categories）は外部キーの ON DELETE CASCADE で消える
categoryDelete :: Int -> Db ()
categoryDelete cid = do
  let key = DbCategoryKey cid
  cur <- maybe (throwApi categoryNotFound) pure =<< get key
  when (cur.dbCategorySlug == defaultCategorySlug) (throwApi defaultCategoryNotDeletable)
  delete key

------------------------------------------------------------------------------
-- 記事

postCreate :: Int -> PostReq -> Db Post
postCreate actor r = do
  whenM (not <$> exists [DbUserId ==. DbUserKey actor, DbUserIsActive ==. True]) (throwApi actorNotActive)
  v <- rule (validatePost r)
  whenM (isJust <$> getBy (UniquePostSlug v.slug)) (throwApi postSlugExists)
  cats <- categoryKeys (fromMaybe [] v.categoryIds)
  now <- dbNow
  key <-
    insert
      DbPost
        { dbPostAuthorId = DbUserKey actor
        , dbPostTitle = v.title
        , dbPostSlug = v.slug
        , dbPostExcerpt = v.excerpt
        , dbPostContent = v.content
        , dbPostStatus = v.status
        , dbPostPublishedAt = publishedAtOnCreate v now
        , dbPostCreatedAt = now
        , dbPostUpdatedAt = now
        }
  insertMany_ [DbPostCategory key c | c <- cats]
  getPost key.unDbPostKey

postUpdate :: Int -> Int -> PostReq -> Db Post
postUpdate actor pid r = do
  let key = DbPostKey pid
  cur <- maybe (throwApi postNotFound) pure =<< get key
  checkCanEdit actor cur
  v <- rule (validatePost r)
  whenM (exists [DbPostSlug ==. v.slug, DbPostId !=. key]) (throwApi postSlugExists)
  cats <- traverse categoryKeys v.categoryIds -- Nothing ならカテゴリは変更しない
  now <- dbNow
  update
    key
    [ DbPostTitle =. v.title
    , DbPostSlug =. v.slug
    , DbPostExcerpt =. v.excerpt
    , DbPostContent =. v.content
    , DbPostStatus =. v.status
    , DbPostPublishedAt =. publishedAtOnUpdate v cur.dbPostPublishedAt now
    , DbPostUpdatedAt =. now
    ]
  forM_ cats $ \cs -> do
    deleteWhere [DbPostCategoryPostId ==. key]
    insertMany_ [DbPostCategory key c | c <- cs]
  getPost pid

-- | 記事との関連（post_categories）は外部キーの ON DELETE CASCADE で消える
postDelete :: Int -> Int -> Db ()
postDelete actor pid = do
  let key = DbPostKey pid
  cur <- maybe (throwApi postNotFound) pure =<< get key
  checkCanEdit actor cur
  delete key

checkCanEdit :: Int -> DbPost -> Db ()
checkCanEdit actor p = do
  mu <- userGet actor
  unless (maybe False (`canEditPost` p.dbPostAuthorId.unDbUserKey) mu) (throwApi permissionDenied)

-- | 記事に付けるカテゴリのキー。存在しない id があれば 50003 相当のエラー、空なら「未分類」
categoryKeys :: [Int] -> Db [DbCategoryId]
categoryKeys [] = maybe [] (pure . entityKey) <$> getBy (UniqueCategorySlug defaultCategorySlug)
categoryKeys ids = do
  let keys = map DbCategoryKey ids
  found <- count [DbCategoryId <-. keys]
  when (found /= length keys) (throwApi categoryNotFound)
  pure keys

getPost :: Int -> Db Post
getPost pid = maybe (throwApi postNotFound) pure =<< postGet pid

postGet :: Int -> Db (Maybe Post)
postGet pid = do
  let key = DbPostKey pid
  mp <- get key
  case mp of
    Nothing -> pure Nothing
    Just p -> listToMaybe <$> toPosts [Entity key p]

postGetPublished :: Text -> Db (Maybe Post)
postGetPublished slug = do
  published <- publishedFilters
  mp <- selectFirst ((DbPostSlug ==. slug) : published) []
  maybe (pure Nothing) (fmap listToMaybe . toPosts . pure) mp

-- | 公開中: status が published で、公開日時が過去。
-- 基準の時刻は、ストアドやほかのバックエンドと同じく DB の時刻（SYSUTCDATETIME()）にする。
publishedFilters :: Db [Filter DbPost]
publishedFilters = do
  now <- dbNow
  pure [DbPostStatus ==. Published, DbPostPublishedAt <=. Just now]

dbNow :: Db UTCTime
dbNow =
  (rawSql "SELECT SYSUTCDATETIME()" [] :: Db [Single UTCTime]) >>= \case
    Single t : _ -> pure t
    [] -> liftIO (throwIO (internalError "SYSUTCDATETIME"))

-- | LIKE（persistent に演算子がないので、バックエンド固有のフィルターで書く。
-- 演算子の文字列は列名と ? の間にそのまま入るので、前後に空白を付ける）
like :: EntityField record Text -> Text -> Filter record
like field pat = Filter field (FilterValue pat) (BackendSpecificFilter " LIKE ")

-- | 部分一致の LIKE のパターン（SQL Server の LIKE で特別な % _ [ を [] で囲む）
likePattern :: Text -> Text
likePattern s = "%" <> T.concatMap esc s <> "%"
  where
    esc ch
      | ch `elem` ("%_[" :: String) = T.pack ['[', ch, ']']
      | otherwise = T.singleton ch

-- | カテゴリの付いた記事のキー（結合できないので、先に post_categories を読んで '<-.' にする）
postsInCategory :: DbCategoryId -> Db [DbPostId]
postsInCategory cid =
  map (\link -> link.entityVal.dbPostCategoryPostId)
    <$> selectList [DbPostCategoryCategoryId ==. cid] []

postList :: PostListFilter -> Int -> Int -> Db ([Post], Int)
postList f offset limit = do
  inCategory <- traverse (postsInCategory . DbCategoryKey) f.categoryId
  let filters =
        concat
          [ [DbPostStatus ==. s | Just s <- [f.status]]
          , [DbPostAuthorId ==. DbUserKey a | Just a <- [f.authorId]]
          , [DbPostId <-. ids | Just ids <- [inCategory]]
          , case T.strip <$> f.search of
              Just s
                | not (T.null s) ->
                    let pat = likePattern s in [DbPostTitle `like` pat] ||. [DbPostContent `like` pat]
              _ -> []
          ]
  pagePosts filters [Desc DbPostUpdatedAt, Desc DbPostId] offset limit

postListPublished :: Maybe Text -> Int -> Int -> Db ([Post], Int)
postListPublished categorySlug offset limit = do
  published <- publishedFilters
  inCategory <- case categorySlug of
    Nothing -> pure []
    Just slug -> do
      mc <- getBy (UniqueCategorySlug slug)
      ids <- maybe (pure []) (postsInCategory . entityKey) mc
      pure [DbPostId <-. ids]
  pagePosts (published <> inCategory) [Desc DbPostPublishedAt, Desc DbPostId] offset limit

-- | 1 ページ分の記事と総件数
pagePosts :: [Filter DbPost] -> [SelectOpt DbPost] -> Int -> Int -> Db ([Post], Int)
pagePosts filters order offset limit = do
  ps <- selectList filters (order <> [OffsetBy offset, LimitTo limit])
  total <- count filters
  posts <- toPosts ps
  pure (posts, total)

-- | 記事に著者の表示名と名前順のカテゴリを付ける（記事の数によらず、著者・カテゴリとも 1 回ずつ読む）
toPosts :: [Entity DbPost] -> Db [Post]
toPosts [] = pure []
toPosts ps = do
  authors <- getMany (nub [p.entityVal.dbPostAuthorId | p <- ps])
  links <- selectList [DbPostCategoryPostId <-. map entityKey ps] []
  -- カテゴリは DB の照合順序で名前順に読み、その順で記事ごとに分ける
  cats <- selectList [DbCategoryId <-. nub [l.entityVal.dbPostCategoryCategoryId | l <- links]] [Asc DbCategoryName, Asc DbCategoryId]
  let catsOfPost =
        Map.fromListWith
          (flip (<>))
          [ (l.dbPostCategoryPostId, [toCategoryRef c])
          | c <- cats
          , l <- map entityVal links
          , l.dbPostCategoryCategoryId == entityKey c
          ]
  pure
    [ toPost (Map.findWithDefault [] (entityKey p) catsOfPost) (maybe "" (.dbUserDisplayName) (Map.lookup p.entityVal.dbPostAuthorId authors)) p
    | p <- ps
    ]

------------------------------------------------------------------------------
-- エンティティからモデルへ

toUser :: Entity DbUser -> User
toUser (Entity key u) =
  User
    { userId = key.unDbUserKey
    , loginName = u.dbUserLoginName
    , email = u.dbUserEmail
    , displayName = u.dbUserDisplayName
    , role = u.dbUserRole
    , isActive = u.dbUserIsActive
    , createdAt = u.dbUserCreatedAt
    , updatedAt = u.dbUserUpdatedAt
    }

toCategory :: Entity DbCategory -> Category
toCategory (Entity key c) =
  Category
    { categoryId = key.unDbCategoryKey
    , name = c.dbCategoryName
    , slug = c.dbCategorySlug
    , description = c.dbCategoryDescription
    , createdAt = c.dbCategoryCreatedAt
    , updatedAt = c.dbCategoryUpdatedAt
    }

toCategoryRef :: Entity DbCategory -> CategoryRef
toCategoryRef (Entity key c) = CategoryRef {categoryId = key.unDbCategoryKey, name = c.dbCategoryName, slug = c.dbCategorySlug}

toPost :: [CategoryRef] -> Text -> Entity DbPost -> Post
toPost cats authorName (Entity key p) =
  Post
    { postId = key.unDbPostKey
    , authorId = p.dbPostAuthorId.unDbUserKey
    , authorDisplayName = authorName
    , title = p.dbPostTitle
    , slug = p.dbPostSlug
    , excerpt = p.dbPostExcerpt
    , content = p.dbPostContent
    , status = p.dbPostStatus
    , publishedAt = p.dbPostPublishedAt
    , createdAt = p.dbPostCreatedAt
    , updatedAt = p.dbPostUpdatedAt
    , categories = cats
    }
