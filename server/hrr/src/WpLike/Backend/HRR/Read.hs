-- | Reads for the HRR (relational-query) backend: built from typed relations
--
-- * Builds 'Relation's from the table definitions in "WpLike.Backend.HRR.Table" and
--   runs them with 'runQuery''. Joins, aggregation, window functions and subqueries are also written with HRR operators.
-- * User-supplied strings (slug, search terms) are passed as placeholders, because HRR string literals
--   ('value') are not emitted as N'...', so Japanese text cannot be compared correctly with nvarchar.
--   Only numbers and ASCII constants (such as statuses) are literals.
-- * Pagination (OFFSET / FETCH) is added as a suffix clause of 'relationalQuery''.
module WpLike.Backend.HRR.Read
  ( hrrReads
    -- * Building blocks also used by writes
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
-- Common building blocks

-- | SYSUTCDATETIME() (HRR has no such function, so it is written as a SQL fragment)
sysUtcNow :: SqlContext c => Record c (Maybe LocalTime)
sysUtcNow = unsafeProjectSql "SYSUTCDATETIME()"

-- | bit 1 (an HRR Bool literal becomes (0=0), which cannot be compared with a bit column, so it is written as a SQL fragment)
bitTrue :: SqlContext c => Record c Bool
bitTrue = unsafeProjectSql "1"

-- | Published: status is published and the publication time is in the past
isPublished :: Record Flat Posts -> Predicate Flat
isPublished p = p ! P.status' .=. value "published" `and'` p ! P.publishedAt' .<=. sysUtcNow

-- | Total count of the result (COUNT(*) OVER (); the count before pagination)
totalCount :: Record Flat a -> Record Flat Int32
totalCount r = count r `over` pure ()

-- | OFFSET n ROWS FETCH NEXT m ROWS ONLY, appended after ORDER BY
pageSuffix :: Int -> Int -> [Keyword]
pageSuffix offset limit = [OFFSET, int offset, ROWS, FETCH, NEXT, int limit, ROWS, ONLY]
  where
    int = fromString . show

------------------------------------------------------------------------------
-- Users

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
-- Categories

categoryById :: Relation Int32 Categories
categoryById = relation' $ placeholder $ \cid -> do
  c <- query categories
  wheres $ c ! C.categoryId' .=. cid
  pure c

-- | Categories with post counts and published post counts (LEFT JOIN and GROUP BY)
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
-- Posts

-- | Posts with the author's display name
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

-- | IDs of posts with a given category (by id) (IN subquery)
postIdsInCategory :: Int32 -> Relation () Int32
postIdsInCategory cid = relation $ do
  pc <- query postCategories
  wheres $ pc ! PC.categoryId' .=. value cid
  pure (pc ! PC.postId')

-- | IDs of posts with a given category (by slug)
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
          -- The search term is turned into a LIKE pattern and passed as placeholders (two: one for the title, one for the body)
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

-- | LIKE pattern for substring match (wraps % _ [, which are special in SQL Server LIKE, in [])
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
    -- The subquery's placeholder (slug) becomes the outer query's placeholder as is
    inCategory = do
      (p, row) <- published
      (ph, ids) <- queryList' postIdsInCategorySlug
      wheres $ p ! P.postId' `in'` ids
      r <- ordered (p, row)
      pure (ph, r)

-- | Read one page of posts (with the total count column) and attach categories
page :: ToSql SqlValue p => Connection -> Relation p (PostRow, Int32) -> p -> Int -> Int -> IO ([Post], Int)
page c rel params offset limit = do
  rows <- runQuery' c (relationalQuery' rel (pageSuffix offset limit)) params
  let (postRows, total) = withTotal id rows
  posts' <- postsWithCategories c postRows
  pure (posts', total)

onePost :: Connection -> [PostRow] -> IO (Maybe Post)
onePost c rows = listToMaybe <$> postsWithCategories c rows

-- | Attach categories ordered by name to posts (a single SELECT regardless of the number of posts; post_id IN (...))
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
-- From HRR records to the model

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

-- | Split rows with a total count column (COUNT(*) OVER ()) into converted rows and the total count
withTotal :: (a -> b) -> [(a, Int32)] -> ([b], Int)
withTotal conv rows = (map (conv . fst) rows, maybe 0 (fromIntegral . snd) (listToMaybe rows))
