-- | HRR（relational-query）のバックエンドの書き込み: 型付きの INSERT / UPDATE / DELETE
--
-- * 文は 'insertValue'（列への代入 '<-#'）、'update'（SET の代入と 'wheres'）、'delete' で組み立て、
--   値はプレースホルダー（"WpLike.Backend.HRR.Params" のレコード）で渡す。
--   HRR の UPDATE / DELETE は対象テーブルに別名を付ける（UPDATE app.users T0 SET ...）が、
--   SQL Server はこの形を受け付けない。そこで 'tsqlUpdate' / 'tsqlDelete' で、別名を FROM 句で
--   宣言する T-SQL の形（UPDATE T0 SET ... FROM app.users T0 WHERE ...）に直してから使う。
--   接続ユーザーは直接書き込み用（../../sql の app_writer_role）。
-- * ストアドが DB の中で行っていた入力チェックや権限の判定は "WpLike.Rules"（共通）で行い、
--   DB を読む判定（重複、存在、「最後の admin」）をここで 'Relation' として書く。
-- * HRR の INSERT は生成された id を返さない（OUTPUT 句がない）。HDBC-mssql の ? 付きの文は
--   sp_executesql で実行されるので、あとの文の SCOPE_IDENTITY() でも取れない。
--   そこで、作った行を一意の列（ログイン名、スラッグ）で読み直す。
-- * セッションはストアドのまま（sessions は直接読み書きできない）。
-- * 呼び出し側（"WpLike.Backend.HRR"）が 1 回の操作を 1 つのトランザクションで実行する。
--   業務エラーは 'ApiError' を投げ、ロールバックされる。
module WpLike.Backend.HRR.Write
  ( userCreate
  , userUpdate
  , userSetPassword
  , userDelete
  , categoryCreate
  , categoryUpdate
  , categoryDelete
  , postCreate
  , postUpdate
  , postDelete
  ) where

import Control.Exception (throwIO)
import Control.Monad (forM_, unless, void, when)
import Data.Int (Int32)
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Text (Text)
import Data.Time (LocalTime, UTCTime, localTimeToUTC, utc, utcToLocalTime)
import Database.HDBC (SqlValue, fromSql, quickQuery', toSql)
import Database.HDBC.MSSQL (Connection)
import Database.HDBC.Record (runDelete, runInsert, runQuery', runUpdate)
import Database.Record (ToSql)
import Database.Relational hiding (Config, fromMaybe)
import Database.Relational.Type (unsafeTypedDelete)
import WpLike.Backend.HDBC (Reads (..))
import WpLike.Backend.HDBC.Db (execProc)
import WpLike.Backend.HRR.Params
import WpLike.Backend.HRR.Read (bitTrue, categoryById, hrrReads, toCategory, toUser, userById)
import WpLike.Backend.HRR.Table.Categories (categories)
import WpLike.Backend.HRR.Table.Categories qualified as C
import WpLike.Backend.HRR.Table.PostCategories (PostCategories (..))
import WpLike.Backend.HRR.Table.PostCategories qualified as PC
import WpLike.Backend.HRR.Table.Posts (Posts, posts)
import WpLike.Backend.HRR.Table.Posts qualified as P
import WpLike.Backend.HRR.Table.UserAccounts qualified as UA
import WpLike.Backend.HRR.Table.Users (users)
import WpLike.Backend.HRR.Table.Users qualified as U
import WpLike.Error (ApiError)
import WpLike.Model
import WpLike.Rules

------------------------------------------------------------------------------
-- ユーザー

insertUser :: Insert NewUserRow
insertUser = insertValue $ do
  (ph, ()) <- placeholder $ \v -> do
    UA.loginName' <-# v ! nuLoginName'
    UA.email' <-# v ! nuEmail'
    UA.displayName' <-# v ! nuDisplayName'
    UA.passwordHash' <-# v ! nuPasswordHash'
    UA.role' <-# v ! nuRole'
    UA.createdAt' <-# v ! nuCreatedAt'
    UA.updatedAt' <-# v ! nuUpdatedAt'
  pure ph

updateUser :: Update UserChange
updateUser = tsqlUpdate . update $ \u -> do
  (ph, ()) <- placeholder $ \v -> do
    U.email' <-# v ! ucEmail'
    U.displayName' <-# v ! ucDisplayName'
    U.role' <-# v ! ucRole'
    U.isActive' <-# v ! ucIsActive'
    U.updatedAt' <-# v ! ucUpdatedAt'
    wheres $ u ! U.userId' .=. v ! ucUserId'
  pure ph

updatePassword :: Update PasswordChange
updatePassword = tsqlUpdate . update $ \u -> do
  (ph, ()) <- placeholder $ \v -> do
    UA.passwordHash' <-# v ! pwPasswordHash'
    UA.updatedAt' <-# v ! pwUpdatedAt'
    wheres $ u ! UA.userId' .=. v ! pwUserId'
  pure ph

-- | アクティブな admin の行を（値を変えずに）更新してロックする。
-- 「最後の admin」はほかの行にまたがる条件なので、行の版を読むだけ（READ_COMMITTED_SNAPSHOT）では
-- 同時に 2 人を降格したときに守れない。HRR はロックのヒント（UPDLOCK）を書けないので、
-- 更新でロックを取り、同じ判定をするほかのトランザクション（ストアドの UPDLOCK も）を待たせる。
lockActiveAdmins :: Update ()
lockActiveAdmins = tsqlUpdate . updateNoPH $ \u -> do
  U.role' <-# u ! U.role'
  wheres $ u ! U.role' .=. value "admin"
  wheres $ u ! U.isActive' .=. bitTrue

deleteUser :: Delete Int32
deleteUser = tsqlDelete . delete $ \u -> do
  (ph, ()) <- placeholder $ \uid -> wheres $ u ! U.userId' .=. uid
  pure ph

reassignPosts :: Update Reassign
reassignPosts = tsqlUpdate . update $ \p -> do
  (ph, ()) <- placeholder $ \v -> do
    P.authorId' <-# v ! raNewAuthorId'
    P.updatedAt' <-# v ! raUpdatedAt'
    wheres $ p ! P.authorId' .=. v ! raOldAuthorId'
  pure ph

userIdsByLoginName :: Relation Text Int32
userIdsByLoginName = relation' $ placeholder $ \login -> do
  u <- query users
  wheres $ u ! U.loginName' .=. login
  pure (u ! U.userId')

userIdsByEmail :: Relation Text Int32
userIdsByEmail = relation' $ placeholder $ \email -> do
  u <- query users
  wheres $ u ! U.email' .=. email
  pure (u ! U.userId')

activeAdminIds :: Relation () Int32
activeAdminIds = relation $ do
  u <- query users
  wheres $ u ! U.role' .=. value "admin"
  wheres $ u ! U.isActive' .=. bitTrue
  pure (u ! U.userId')

-- | 著者の記事の数
postCountByAuthor :: Relation Int32 Int32
postCountByAuthor = aggregateRelation' $ placeholder $ \uid -> do
  p <- query posts
  wheres $ p ! P.authorId' .=. uid
  pure (count (p ! P.postId'))

userCreate :: Connection -> UserCreateReq -> Text -> IO User
userCreate c r passwordHash = do
  u <- rule (validateUserCreate r passwordHash)
  whenM (anyRow c userIdsByLoginName u.loginName) (throwIO loginNameExists)
  whenM (anyRow c userIdsByEmail u.email) (throwIO emailExists)
  now <- dbNow c
  _ <- runInsert c insertUser (NewUserRow u.loginName u.email u.displayName u.passwordHash (roleText u.role) now now)
  uid <- one =<< runQuery' c (relationalQuery userIdsByLoginName) u.loginName
  getUser c uid

userUpdate :: Connection -> Int -> UserUpdateReq -> IO User
userUpdate c uid r = do
  v <- rule (validateUserUpdate r)
  -- admin でなくする・無効にする更新は、アクティブな admin の行をロックしてから判定する
  when (v.role /= Admin || not v.isActive) $ void (runUpdate c lockActiveAdmins ())
  cur <- maybe (throwIO userNotFound) (pure . toUser) . listToMaybe =<< runQuery' c (relationalQuery userById) (i32 uid)
  others <- filter (/= i32 uid) <$> runQuery' c (relationalQuery userIdsByEmail) v.email
  unless (null others) (throwIO emailExists)
  when (reducesActiveAdmins cur v) $ do
    admins <- runQuery' c (relationalQuery activeAdminIds) ()
    when (all (== i32 uid) admins) (throwIO lastAdminDemoted)
  now <- dbNow c
  _ <- runUpdate c updateUser (UserChange v.email v.displayName (roleText v.role) v.isActive now (i32 uid))
  unless v.isActive (deleteSessionsOf c uid)
  getUser c (i32 uid)

-- | パスワードを更新し、ほかの端末のセッションを無効にする
userSetPassword :: Connection -> Int -> Text -> IO ()
userSetPassword c uid passwordHash = do
  now <- dbNow c
  n <- runUpdate c updatePassword (PasswordChange passwordHash now (i32 uid))
  when (n == 0) (throwIO userNotFound)
  deleteSessionsOf c uid

userDelete :: Connection -> Int -> Maybe Int -> IO ()
userDelete c uid reassignTo = do
  when (reassignTo == Just uid) (throwIO reassignToSelf)
  _ <- runUpdate c lockActiveAdmins ()
  cur <- maybe (throwIO userNotFound) (pure . toUser) . listToMaybe =<< runQuery' c (relationalQuery userById) (i32 uid)
  when (cur.role == Admin && cur.isActive) $ do
    admins <- runQuery' c (relationalQuery activeAdminIds) ()
    when (all (== i32 uid) admins) (throwIO lastAdminDeleted)
  postCount <- one =<< runQuery' c (relationalQuery postCountByAuthor) (i32 uid)
  when (postCount > 0) $ do
    to <- maybe (throwIO userHasPosts) (pure . i32) reassignTo
    target <- runQuery' c (relationalQuery userById) to
    when (null target) (throwIO reassignToNotFound)
    now <- dbNow c
    void (runUpdate c reassignPosts (Reassign to now (i32 uid)))
  void (runDelete c deleteUser (i32 uid)) -- セッションは外部キーの ON DELETE CASCADE で消える

-- | そのユーザーのセッションをすべて削除する（sessions は直接書き込めないのでストアド）
deleteSessionsOf :: Connection -> Int -> IO ()
deleteSessionsOf c uid = void (execProc c "session_delete_user" [("@user_id", toSql uid)])

getUser :: Connection -> Int32 -> IO User
getUser c uid = maybe (throwIO userNotFound) (pure . toUser) . listToMaybe =<< runQuery' c (relationalQuery userById) uid

------------------------------------------------------------------------------
-- カテゴリ

insertCategory :: Insert NewCategoryRow
insertCategory = insertValue $ do
  (ph, ()) <- placeholder $ \v -> do
    C.name' <-# v ! ncName'
    C.slug' <-# v ! ncSlug'
    C.description' <-# v ! ncDescription'
    C.createdAt' <-# v ! ncCreatedAt'
    C.updatedAt' <-# v ! ncUpdatedAt'
  pure ph

updateCategory :: Update CategoryChange
updateCategory = tsqlUpdate . update $ \cat -> do
  (ph, ()) <- placeholder $ \v -> do
    C.name' <-# v ! ccName'
    C.slug' <-# v ! ccSlug'
    C.description' <-# v ! ccDescription'
    C.updatedAt' <-# v ! ccUpdatedAt'
    wheres $ cat ! C.categoryId' .=. v ! ccCategoryId'
  pure ph

-- | 記事との関連（post_categories）は外部キーの ON DELETE CASCADE で消える
deleteCategory :: Delete Int32
deleteCategory = tsqlDelete . delete $ \cat -> do
  (ph, ()) <- placeholder $ \cid -> wheres $ cat ! C.categoryId' .=. cid
  pure ph

-- | 名前の比較は DB の照合順序（大文字小文字を区別しない）で行う
categoryIdsByName :: Relation Text Int32
categoryIdsByName = relation' $ placeholder $ \name -> do
  cat <- query categories
  wheres $ cat ! C.name' .=. name
  pure (cat ! C.categoryId')

categoryIdsBySlug :: Relation Text Int32
categoryIdsBySlug = relation' $ placeholder $ \slug -> do
  cat <- query categories
  wheres $ cat ! C.slug' .=. slug
  pure (cat ! C.categoryId')

categoryCreate :: Connection -> CategoryReq -> IO Category
categoryCreate c r = do
  v <- rule (validateCategory r)
  whenM (anyRow c categoryIdsByName v.name) (throwIO categoryNameExists)
  whenM (anyRow c categoryIdsBySlug v.slug) (throwIO categorySlugExists)
  now <- dbNow c
  _ <- runInsert c insertCategory (NewCategoryRow v.name v.slug v.description now now)
  cid <- one =<< runQuery' c (relationalQuery categoryIdsBySlug) v.slug
  getCategory c cid

categoryUpdate :: Connection -> Int -> CategoryReq -> IO Category
categoryUpdate c cid r = do
  v <- rule (validateCategory r)
  cur <- getCategory c (i32 cid)
  when (cur.slug == defaultCategorySlug && v.slug /= defaultCategorySlug) (throwIO defaultCategorySlugFixed)
  whenM (any (/= i32 cid) <$> runQuery' c (relationalQuery categoryIdsByName) v.name) (throwIO categoryNameExists)
  whenM (any (/= i32 cid) <$> runQuery' c (relationalQuery categoryIdsBySlug) v.slug) (throwIO categorySlugExists)
  now <- dbNow c
  _ <- runUpdate c updateCategory (CategoryChange v.name v.slug v.description now (i32 cid))
  getCategory c (i32 cid)

categoryDelete :: Connection -> Int -> IO ()
categoryDelete c cid = do
  cur <- getCategory c (i32 cid)
  when (cur.slug == defaultCategorySlug) (throwIO defaultCategoryNotDeletable)
  void (runDelete c deleteCategory (i32 cid))

getCategory :: Connection -> Int32 -> IO Category
getCategory c cid =
  maybe (throwIO categoryNotFound) (pure . toCategory) . listToMaybe =<< runQuery' c (relationalQuery categoryById) cid

------------------------------------------------------------------------------
-- 記事

insertPost :: Insert NewPostRow
insertPost = insertValue $ do
  (ph, ()) <- placeholder $ \v -> do
    P.authorId' <-# v ! npAuthorId'
    P.title' <-# v ! npTitle'
    P.slug' <-# v ! npSlug'
    P.excerpt' <-# v ! npExcerpt'
    P.content' <-# v ! npContent'
    P.status' <-# v ! npStatus'
    P.publishedAt' <-# v ! npPublishedAt'
    P.createdAt' <-# v ! npCreatedAt'
    P.updatedAt' <-# v ! npUpdatedAt'
  pure ph

updatePost :: Update PostChange
updatePost = tsqlUpdate . update $ \p -> do
  (ph, ()) <- placeholder $ \v -> do
    P.title' <-# v ! pcTitle'
    P.slug' <-# v ! pcSlug'
    P.excerpt' <-# v ! pcExcerpt'
    P.content' <-# v ! pcContent'
    P.status' <-# v ! pcStatus'
    P.publishedAt' <-# v ! pcPublishedAt'
    P.updatedAt' <-# v ! pcUpdatedAt'
    wheres $ p ! P.postId' .=. v ! pcPostId'
  pure ph

-- | 記事との関連（post_categories）は外部キーの ON DELETE CASCADE で消える
deletePost :: Delete Int32
deletePost = tsqlDelete . delete $ \p -> do
  (ph, ()) <- placeholder $ \pid -> wheres $ p ! P.postId' .=. pid
  pure ph

deletePostCategories :: Delete Int32
deletePostCategories = tsqlDelete . delete $ \pc -> do
  (ph, ()) <- placeholder $ \pid -> wheres $ pc ! PC.postId' .=. pid
  pure ph

postById :: Relation Int32 Posts
postById = relation' $ placeholder $ \pid -> do
  p <- query posts
  wheres $ p ! P.postId' .=. pid
  pure p

postIdsBySlug :: Relation Text Int32
postIdsBySlug = relation' $ placeholder $ \slug -> do
  p <- query posts
  wheres $ p ! P.slug' .=. slug
  pure (p ! P.postId')

-- | 指定した id のうち存在するカテゴリ（id は数値なのでリテラルにする）
existingCategoryIds :: [Int32] -> Relation () Int32
existingCategoryIds ids = relation $ do
  cat <- query categories
  wheres $ cat ! C.categoryId' `in'` values ids
  pure (cat ! C.categoryId')

postCreate :: Connection -> Int -> PostReq -> IO Post
postCreate c actor r = do
  active <- maybe False (.isActive) . listToMaybe . map toUser <$> runQuery' c (relationalQuery userById) (i32 actor)
  unless active (throwIO actorNotActive)
  v <- rule (validatePost r)
  whenM (anyRow c postIdsBySlug v.slug) (throwIO postSlugExists)
  cats <- categoryKeys c (fromMaybe [] v.categoryIds)
  now <- dbNow c
  _ <-
    runInsert c insertPost $
      NewPostRow
        { npAuthorId = i32 actor
        , npTitle = v.title
        , npSlug = v.slug
        , npExcerpt = v.excerpt
        , npContent = v.content
        , npStatus = statusText v.status
        , npPublishedAt = local <$> publishedAtOnCreate v (utcTime now)
        , npCreatedAt = now
        , npUpdatedAt = now
        }
  pid <- one =<< runQuery' c (relationalQuery postIdsBySlug) v.slug
  forM_ cats $ \cid -> runInsert c PC.insertPostCategories (PostCategories pid cid)
  getPost c pid

postUpdate :: Connection -> Int -> Int -> PostReq -> IO Post
postUpdate c actor pid r = do
  cur <- maybe (throwIO postNotFound) pure . listToMaybe =<< runQuery' c (relationalQuery postById) (i32 pid)
  checkCanEdit c actor cur
  v <- rule (validatePost r)
  whenM (any (/= i32 pid) <$> runQuery' c (relationalQuery postIdsBySlug) v.slug) (throwIO postSlugExists)
  cats <- traverse (categoryKeys c) v.categoryIds -- Nothing ならカテゴリは変更しない
  now <- dbNow c
  _ <-
    runUpdate c updatePost $
      PostChange
        { pcTitle = v.title
        , pcSlug = v.slug
        , pcExcerpt = v.excerpt
        , pcContent = v.content
        , pcStatus = statusText v.status
        , pcPublishedAt = local <$> publishedAtOnUpdate v (utcTime <$> P.publishedAt cur) (utcTime now)
        , pcUpdatedAt = now
        , pcPostId = i32 pid
        }
  forM_ cats $ \cs -> do
    _ <- runDelete c deletePostCategories (i32 pid)
    forM_ cs $ \cid -> runInsert c PC.insertPostCategories (PostCategories (i32 pid) cid)
  getPost c (i32 pid)

postDelete :: Connection -> Int -> Int -> IO ()
postDelete c actor pid = do
  cur <- maybe (throwIO postNotFound) pure . listToMaybe =<< runQuery' c (relationalQuery postById) (i32 pid)
  checkCanEdit c actor cur
  void (runDelete c deletePost (i32 pid))

checkCanEdit :: Connection -> Int -> Posts -> IO ()
checkCanEdit c actor p = do
  mu <- listToMaybe . map toUser <$> runQuery' c (relationalQuery userById) (i32 actor)
  unless (maybe False (`canEditPost` fromIntegral (P.authorId p)) mu) (throwIO permissionDenied)

-- | 記事に付けるカテゴリの id。存在しない id があればエラー、空なら「未分類」
categoryKeys :: Connection -> [Int] -> IO [Int32]
categoryKeys c [] = runQuery' c (relationalQuery categoryIdsBySlug) defaultCategorySlug
categoryKeys c ids = do
  let keys = map i32 ids
  found <- runQuery' c (relationalQuery (existingCategoryIds keys)) ()
  when (length found /= length keys) (throwIO categoryNotFound)
  pure keys

getPost :: Connection -> Int32 -> IO Post
getPost c pid = maybe (throwIO postNotFound) pure =<< hrrReads.readPost c (fromIntegral pid)

------------------------------------------------------------------------------
-- SQL Server 向けの手直し

-- | @UPDATE \<table\> T0 SET \<sets\> WHERE \<cond\>@ を
-- @UPDATE T0 SET \<sets\> FROM \<table\> T0 WHERE \<cond\>@ にする。
-- SET の右辺と WHERE は別名 T0 で列を参照しているので、別名は残して FROM 句で宣言する。
tsqlUpdate :: Update p -> Update p
tsqlUpdate u = unsafeTypedUpdate $ case words (untypeUpdate u) of
  "UPDATE" : tbl : alias : "SET" : rest ->
    let (sets, cond) = breakWhere rest
     in unwords (["UPDATE", alias, "SET"] ++ sets ++ ["FROM", tbl, alias] ++ cond)
  _ -> error ("tsqlUpdate: unexpected SQL: " ++ untypeUpdate u)
  where
    breakWhere = break (== "WHERE")

-- | @DELETE FROM \<table\> T0 WHERE ...@ を @DELETE T0 FROM \<table\> T0 WHERE ...@ にする
tsqlDelete :: Delete p -> Delete p
tsqlDelete d = unsafeTypedDelete $ case words (untypeDelete d) of
  "DELETE" : "FROM" : tbl : alias : rest -> unwords (["DELETE", alias, "FROM", tbl, alias] ++ rest)
  _ -> error ("tsqlDelete: unexpected SQL: " ++ untypeDelete d)

------------------------------------------------------------------------------

i32 :: Int -> Int32
i32 = fromIntegral

-- | DB の現在時刻（ストアドと同じく、日時は DB の時計で決める）
dbNow :: Connection -> IO LocalTime
dbNow c = quickQuery' c "SELECT SYSUTCDATETIME()" [] >>= \case
  [v] : _ -> pure (fromSql v)
  _ -> throwIO (userError "SYSUTCDATETIME")

utcTime :: LocalTime -> UTCTime
utcTime = localTimeToUTC utc

local :: UTCTime -> LocalTime
local = utcToLocalTime utc

anyRow :: ToSql SqlValue p => Connection -> Relation p Int32 -> p -> IO Bool
anyRow c rel p = not . null <$> runQuery' c (relationalQuery rel) p

one :: [a] -> IO a
one = \case
  x : _ -> pure x
  [] -> throwIO (userError "no rows")

rule :: Either ApiError a -> IO a
rule = either throwIO pure

whenM :: IO Bool -> IO () -> IO ()
whenM cond act = cond >>= (`when` act)
