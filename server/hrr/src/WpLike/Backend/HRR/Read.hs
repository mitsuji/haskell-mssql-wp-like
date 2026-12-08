-- | HRR（relational-query）のバックエンドの読み取り: 型付きのリレーションで組み立てる
--
-- * "WpLike.Backend.HRR.Table" のテーブル定義から 'Relation' を組み立て、
--   'runQuery'' で実行する。結合・集計・ウィンドウ関数・部分問い合わせも HRR の演算子で書く。
-- * 利用者の入力した文字列（slug, 検索語）はプレースホルダーで渡す。HRR の文字列リテラル
--   （'value'）は N'...' にならず、日本語が nvarchar と正しく比べられないため。
--   リテラルにするのは数値と、ASCII の定数（状態など）だけ。
-- * ページ送り（OFFSET / FETCH）は 'relationalQuery'' の後置句で付ける。
module WpLike.Backend.HRR.Read
  ( hrrReads
    -- * 書き込みからも使う部品
  , sysUtcNow
  , bitTrue
  , userById
  , categoryById
  , toUser
  , toCategory
  ) where

import Data.Int (Int32)
import Data.Map.Strict qualified as Map
import Data.Maybe (listToMaybe)
import Data.String (fromString)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (LocalTime, UTCTime, localTimeToUTC, utc)
import Database.HDBC (SqlValue)
import Database.HDBC.MSSQL (Connection)
import Database.HDBC.Record (runQuery')
import Database.HDBC.SqlValueExtra ()
import Database.Record (ToSql)
import Database.Relational hiding (Config)
import Language.SQL.Keyword (Keyword (..))
import WpLike.Backend.HDBC (Reads (..))
import WpLike.Backend.HRR.Table.Categories (Categories, categories)
import WpLike.Backend.HRR.Table.Categories qualified as C
import WpLike.Backend.HRR.Table.PostCategories (postCategories)
import WpLike.Backend.HRR.Table.PostCategories qualified as PC
import WpLike.Backend.HRR.Table.Posts (Posts, posts)
import WpLike.Backend.HRR.Table.Posts qualified as P
import WpLike.Backend.HRR.Table.Users (Users, users)
import WpLike.Backend.HRR.Table.Users qualified as U
import WpLike.Model
import WpLike.Repo (PostListFilter (..))

hrrReads :: Reads
hrrReads =
  Reads
    { readUser = \c uid -> listToMaybe . map toUser <$> runQuery' c (relationalQuery userById) (fromIntegral uid)
    , readUsers = readUsers'
    , readCategories = \c -> map toStats <$> runQuery' c (relationalQuery categoryStats) ()
    , readPost = \c pid -> onePost c =<< runQuery' c (relationalQuery postById) (fromIntegral pid)
    , readPublishedPost = \c slug -> onePost c =<< runQuery' c (relationalQuery publishedPostBySlug) slug
    , readPosts = readPosts'
    , readPublishedPosts = readPublishedPosts'
    }

------------------------------------------------------------------------------
-- 共通の部品

-- | SYSUTCDATETIME()（HRR に関数がないので SQL の断片で書く）
sysUtcNow :: SqlContext c => Record c (Maybe LocalTime)
sysUtcNow = unsafeProjectSql "SYSUTCDATETIME()"

-- | bit の 1（HRR の Bool のリテラルは (0=0) になり、bit の列と比べられないので SQL の断片で書く）
bitTrue :: SqlContext c => Record c Bool
bitTrue = unsafeProjectSql "1"

-- | 公開中: status が published で、公開日時が過去
isPublished :: Record Flat Posts -> Predicate Flat
isPublished p = p ! P.status' .=. value "published" `and'` p ! P.publishedAt' .<=. sysUtcNow

-- | 結果の総件数（COUNT(*) OVER ()。ページ送りの前の件数）
totalCount :: Record Flat a -> Record Flat Int32
totalCount r = count r `over` pure ()

-- | ORDER BY のあとに付ける OFFSET n ROWS FETCH NEXT m ROWS ONLY
pageSuffix :: Int -> Int -> [Keyword]
pageSuffix offset limit = [OFFSET, int offset, ROWS, FETCH, NEXT, int limit, ROWS, ONLY]
  where
    int = fromString . show

------------------------------------------------------------------------------
-- ユーザー

userById :: Relation Int32 Users
userById = relation' $ placeholder $ \uid -> do
  u <- query users
  wheres $ u ! U.userId' .=. uid
  pure u

readUsers' :: Connection -> Int -> Int -> IO ([User], Int)
readUsers' c offset limit =
  withTotal toUser <$> runQuery' c (relationalQuery' usersWithTotal (pageSuffix offset limit)) ()
  where
    usersWithTotal :: Relation () (Users, Int32)
    usersWithTotal = relation $ do
      u <- query users
      asc $ u ! U.userId'
      pure (u >< totalCount (u ! U.userId'))

------------------------------------------------------------------------------
-- カテゴリ

categoryById :: Relation Int32 Categories
categoryById = relation' $ placeholder $ \cid -> do
  c <- query categories
  wheres $ c ! C.categoryId' .=. cid
  pure c

-- | カテゴリと記事数・公開中の記事数（LEFT JOIN と GROUP BY）
categoryStats :: Relation () (Categories, (Int32, Int32))
categoryStats = aggregateRelation $ do
  c <- query categories
  pc <- queryMaybe postCategories
  on $ just (c ! C.categoryId') .=. pc ?! PC.categoryId'
  p <- queryMaybe posts
  on $ p ?! P.postId' .=. pc ?! PC.postId'
  let published = p ?! P.status' .=. just (value "published") `and'` p ?!? P.publishedAt' .<=. sysUtcNow
  g <- groupBy c
  asc $ g ! C.name'
  pure $
    g
      >< ( count (p ?! P.postId')
             >< count (caseSearchMaybe [(published, just (value (1 :: Int32)))])
         )

------------------------------------------------------------------------------
-- 記事

-- | 記事と著者の表示名
type PostRow = (Posts, Text)

postsWithAuthor :: QuerySimple (Record Flat Posts, Record Flat PostRow)
postsWithAuthor = do
  p <- query posts
  u <- query users
  on $ u ! U.userId' .=. p ! P.authorId'
  pure (p, p >< u ! U.displayName')

postById :: Relation Int32 PostRow
postById = relation' $ placeholder $ \pid -> do
  (p, row) <- postsWithAuthor
  wheres $ p ! P.postId' .=. pid
  pure row

publishedPostBySlug :: Relation Text PostRow
publishedPostBySlug = relation' $ placeholder $ \slug -> do
  (p, row) <- postsWithAuthor
  wheres $ p ! P.slug' .=. slug
  wheres $ isPublished p
  pure row

-- | カテゴリ（id）の付いた記事の id（IN の部分問い合わせ）
postIdsInCategory :: Int32 -> Relation () Int32
postIdsInCategory cid = relation $ do
  pc <- query postCategories
  wheres $ pc ! PC.categoryId' .=. value cid
  pure (pc ! PC.postId')

-- | カテゴリ（slug）の付いた記事の id
postIdsInCategorySlug :: Relation Text Int32
postIdsInCategorySlug = relation' $ placeholder $ \slug -> do
  pc <- query postCategories
  c <- query categories
  on $ c ! C.categoryId' .=. pc ! PC.categoryId'
  wheres $ c ! C.slug' .=. slug
  pure (pc ! PC.postId')

readPosts' :: Connection -> PostListFilter -> Int -> Int -> IO ([Post], Int)
readPosts' c f offset limit =
  case T.strip <$> f.search of
    Just s
      | not (T.null s) ->
          -- 検索語は LIKE のパターンにしてプレースホルダーで渡す（タイトル用と本文用の 2 つ）
          let pat = likePattern s in page c (relation' (placeholder searched)) (pat, pat) offset limit
    _ -> page c (relation (filtered >>= ordered)) () offset limit
  where
    filtered = do
      (p, row) <- postsWithAuthor
      mapM_ (\st -> wheres $ p ! P.status' .=. value (statusText st)) f.status
      mapM_ (\a -> wheres $ p ! P.authorId' .=. value (fromIntegral a :: Int32)) f.authorId
      mapM_
        ( \cid -> do
            ids <- queryList (postIdsInCategory (fromIntegral cid))
            wheres $ p ! P.postId' `in'` ids
        )
        f.categoryId
      pure (p, row)
    ordered (p, row) = do
      desc $ p ! P.updatedAt'
      desc $ p ! P.postId'
      pure (row >< totalCount (p ! P.postId'))
    searched ph = do
      (p, row) <- filtered
      wheres $ p ! P.title' `like'` (ph ! fst') `or'` p ! P.content' `like'` (ph ! snd')
      ordered (p, row)

-- | 部分一致の LIKE のパターン（SQL Server の LIKE で特別な % _ [ を [] で囲む）
likePattern :: Text -> Text
likePattern s = "%" <> T.concatMap esc s <> "%"
  where
    esc ch
      | ch `elem` ("%_[" :: String) = T.pack ['[', ch, ']']
      | otherwise = T.singleton ch

readPublishedPosts' :: Connection -> Maybe Text -> Int -> Int -> IO ([Post], Int)
readPublishedPosts' c categorySlug offset limit =
  case categorySlug of
    Nothing -> page c (relation (published >>= ordered)) () offset limit
    Just slug -> page c (relation' inCategory) slug offset limit
  where
    published = do
      (p, row) <- postsWithAuthor
      wheres $ isPublished p
      pure (p, row)
    ordered (p, row) = do
      desc $ p ! P.publishedAt'
      desc $ p ! P.postId'
      pure (row >< totalCount (p ! P.postId'))
    -- 部分問い合わせのプレースホルダー（slug）が、そのまま外側のクエリのものになる
    inCategory = do
      (p, row) <- published
      (ph, ids) <- queryList' postIdsInCategorySlug
      wheres $ p ! P.postId' `in'` ids
      r <- ordered (p, row)
      pure (ph, r)

-- | 1 ページ分の記事（総件数の列つき）を読み、カテゴリを付ける
page :: ToSql SqlValue p => Connection -> Relation p (PostRow, Int32) -> p -> Int -> Int -> IO ([Post], Int)
page c rel params offset limit = do
  rows <- runQuery' c (relationalQuery' rel (pageSuffix offset limit)) params
  let (postRows, total) = withTotal id rows
  posts' <- postsWithCategories c postRows
  pure (posts', total)

onePost :: Connection -> [PostRow] -> IO (Maybe Post)
onePost c rows = listToMaybe <$> postsWithCategories c rows

-- | 記事に名前順のカテゴリを付ける（記事の数によらず 1 本の SELECT。post_id IN (...)）
postsWithCategories :: Connection -> [PostRow] -> IO [Post]
postsWithCategories _ [] = pure []
postsWithCategories c rows = do
  refs <- runQuery' c (relationalQuery (categoriesOf [P.postId p | (p, _) <- rows])) ()
  let byPost = Map.fromListWith (flip (<>)) [(pid, [toCategoryRef cat]) | (pid, cat) <- refs]
  pure [toPost (Map.findWithDefault [] (P.postId p) byPost) row | row@(p, _) <- rows]
  where
    categoriesOf :: [Int32] -> Relation () (Int32, Categories)
    categoriesOf ids = relation $ do
      pc <- query postCategories
      cat <- query categories
      on $ cat ! C.categoryId' .=. pc ! PC.categoryId'
      wheres $ pc ! PC.postId' `in'` values ids
      asc $ cat ! C.name'
      asc $ cat ! C.categoryId'
      pure (pc ! PC.postId' >< cat)

------------------------------------------------------------------------------
-- HRR のレコードからモデルへ

utcTime :: LocalTime -> UTCTime
utcTime = localTimeToUTC utc

toUser :: Users -> User
toUser u =
  User
    { userId = fromIntegral (U.userId u)
    , loginName = U.loginName u
    , email = U.email u
    , displayName = U.displayName u
    , role = either error id (parseRole (U.role u))
    , isActive = U.isActive u
    , createdAt = utcTime (U.createdAt u)
    , updatedAt = utcTime (U.updatedAt u)
    }

toCategoryRef :: Categories -> CategoryRef
toCategoryRef cat =
  CategoryRef {categoryId = fromIntegral (C.categoryId cat), name = C.name cat, slug = C.slug cat}

toCategory :: Categories -> Category
toCategory cat =
  Category
    { categoryId = fromIntegral (C.categoryId cat)
    , name = C.name cat
    , slug = C.slug cat
    , description = C.description cat
    , createdAt = utcTime (C.createdAt cat)
    , updatedAt = utcTime (C.updatedAt cat)
    }

toStats :: (Categories, (Int32, Int32)) -> CategoryStats
toStats (cat, (postCount, publishedCount)) =
  CategoryStats
    { categoryId = fromIntegral (C.categoryId cat)
    , name = C.name cat
    , slug = C.slug cat
    , description = C.description cat
    , createdAt = utcTime (C.createdAt cat)
    , updatedAt = utcTime (C.updatedAt cat)
    , postCount = fromIntegral postCount
    , publishedPostCount = fromIntegral publishedCount
    }

toPost :: [CategoryRef] -> PostRow -> Post
toPost cats (p, authorName) =
  Post
    { postId = fromIntegral (P.postId p)
    , authorId = fromIntegral (P.authorId p)
    , authorDisplayName = authorName
    , title = P.title p
    , slug = P.slug p
    , excerpt = P.excerpt p
    , content = P.content p
    , status = either error id (parseStatus (P.status p))
    , publishedAt = utcTime <$> P.publishedAt p
    , createdAt = utcTime (P.createdAt p)
    , updatedAt = utcTime (P.updatedAt p)
    , categories = cats
    }

-- | 総件数の列（COUNT(*) OVER ()）の付いた行を、変換した行と総件数に分ける
withTotal :: (a -> b) -> [(a, Int32)] -> ([b], Int)
withTotal conv rows = (map (conv . fst) rows, maybe 0 (fromIntegral . snd) (listToMaybe rows))
